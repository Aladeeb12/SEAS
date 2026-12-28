import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/config/app_platform.dart';
import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/user_friendly_errors.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../exams/domain/entities/exam_entity.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../domain/entities/omr_grading_models.dart';
import '../../domain/entities/submission_entity.dart';
import '../providers/omr_providers.dart';
import 'live_camera_omr_scanner_screen.dart';
import 'sheet_studio_and_omr_lab_screen.dart';

/// Unified Offline-First OMR Grading Hub (Batch Desktop Scanner + Android Live Camera + Review + Manual Override).
class GradingHubScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String? institutionName;
  final String userId;
  final String? filterTeacherId;
  final bool canManualOverride;
  final bool canApproveResults;
  final bool canPublishResults;

  const GradingHubScreen({
    super.key,
    required this.institutionId,
    this.institutionName,
    required this.userId,
    this.filterTeacherId,
    this.canManualOverride = true,
    this.canApproveResults = false,
    this.canPublishResults = false,
  });

  @override
  ConsumerState<GradingHubScreen> createState() => _GradingHubScreenState();
}

class _GradingHubScreenState extends ConsumerState<GradingHubScreen> {
  static const Uuid _uuid = Uuid();

  String? _selectedExamId;
  String _filter = 'all'; // all | review | clean
  SheetIdentityMode? _overrideIdentityMode; // null => auto use exam.defaultIdentityMode
  bool _grading = false;
  int _batchDone = 0;
  int _batchTotal = 0;
  String? _bannerMsg;
  Uint8List? _selectedAuditPreviewBytes;
  String? _selectedSubmissionId;
  String? _loadedAuditPath;

  Future<Map<String, List<SheetQuestionSpec>>> _loadExamVersionKeys(ExamEntity exam) async {
    final versionKeys = <String, List<SheetQuestionSpec>>{
      for (final e in exam.answerKeysByVersion.entries) e.key.trim().toUpperCase(): e.value,
    };
    final lockedSnapshots = await ref
        .read(stage2IntegrationRepositoryProvider)
        .watchExamVersionSnapshots(widget.institutionId, examId: exam.id)
        .first;
    for (final snap in lockedSnapshots) {
      final specs = snap.toSheetQuestionSpecs();
      if (specs.isNotEmpty) {
        versionKeys[snap.versionCode.trim().toUpperCase()] = specs;
      }
    }
    return versionKeys;
  }

  Future<void> _openLiveCameraScanner(ExamEntity exam) async {
    final s = SeasStrings.of(context);
    final versionKeys = await _loadExamVersionKeys(exam);
    if (!mounted) return;
    final gradedCount = await Navigator.of(context).push<int>(
      MaterialPageRoute<int>(
        builder: (_) => LiveCameraOmrScannerScreen(
          institutionId: widget.institutionId,
          userId: widget.userId,
          exam: exam,
          versionKeys: versionKeys,
        ),
      ),
    );
    if (mounted && gradedCount != null && gradedCount > 0) {
      setState(() {
        _bannerMsg = s.t(
          'تم تصحيح وحفظ $gradedCount ورقة بالكاميرا بنجاح ✓',
          'Graded and saved $gradedCount sheet(s) via live camera ✓',
        );
      });
    }
  }

  Future<void> _loadAuditPreviewFromDisk(SubmissionEntity sub) async {
    final path = sub.localSheetImagePath;
    if (path == null || path.isEmpty) {
      if (mounted) {
        setState(() {
          _loadedAuditPath = null;
          _selectedAuditPreviewBytes = null;
        });
      }
      return;
    }
    if (_loadedAuditPath == path && _selectedAuditPreviewBytes != null) return;
    try {
      final f = File(path);
      if (await f.exists()) {
        final bytes = await f.readAsBytes();
        if (mounted && _selectedSubmissionId == sub.id) {
          setState(() {
            _loadedAuditPath = path;
            _selectedAuditPreviewBytes = bytes;
          });
        }
        return;
      }
    } catch (_) {}
    if (mounted && _selectedSubmissionId == sub.id) {
      setState(() {
        _loadedAuditPath = null;
        _selectedAuditPreviewBytes = null;
      });
    }
  }

  Future<void> _runBatchImageGrading(ExamEntity exam) async {
    final s = SeasStrings.of(context);
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const <String>['jpg', 'jpeg', 'png', 'pdf'],
      allowMultiple: true,
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;

    setState(() {
      _grading = true;
      _batchDone = 0;
      _batchTotal = picked.files.length;
      _bannerMsg = s.t(
        'جاري تجهيز وتصحيح أوراق الإجابة (صور وملفات PDF)...',
        'Preparing & grading answer sheets (images & PDF pages)...',
      );
    });

    var succeeded = 0;
    var unmatched = 0;
    var failed = 0;
    final failureReasons = <String>[];
    final versionsGraded = <String>{};

    try {
      final versionKeys = await _loadExamVersionKeys(exam);
      final primaryKey = versionKeys['A'] ?? exam.answerKeyForVersion('A');
      final activeIdentityMode = _overrideIdentityMode ?? exam.defaultIdentityMode;
      final spec = OmrSheetLayoutSpec.forQuestionCount(
        primaryKey.length,
        identityMode: activeIdentityMode,
      );

      final engine = ref.read(omrEngineProvider);
      final studentRepo = ref.read(studentRepositoryProvider);
      final subRepo = ref.read(submissionRepositoryProvider);
      final auditDir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}seas_omr_audit');
      if (!await auditDir.exists()) {
        await auditDir.create(recursive: true);
      }

      // Bounded chunks of 8 pages graded concurrently in background Isolates (prevents RAM spikes!)
      const chunkLimit = 8;
      final pendingChunk = <({String label, OmrGradingInput input})>[];
      var processedTotal = 0;

      Future<void> flushChunk() async {
        if (pendingChunk.isEmpty) return;
        final chunkCopy = List<({String label, OmrGradingInput input})>.from(pendingChunk);
        pendingChunk.clear();

        final results = await Future.wait<({String label, OmrSheetGradingResult? res, Object? err})>(
          chunkCopy.map((item) async {
            try {
              final r = await engine.gradeSheet(item.input);
              return (label: item.label, res: r, err: null);
            } catch (e) {
              return (label: item.label, res: null, err: e);
            }
          }),
        );

        for (final entry in results) {
          processedTotal++;
          if (entry.err != null || entry.res == null) {
            failed++;
            final reason = entry.err is OmrGradingException
                ? (entry.err! as OmrGradingException).messageAr
                : UserFriendlyErrors.formatFor(entry.err ?? 'Unreadable sheet', s);
            if (failureReasons.length < 3) {
              failureReasons.add('${entry.label}: $reason');
            }
          } else {
            final result = entry.res!;
            if (result.resolvedVersionCode != null && result.resolvedVersionCode!.isNotEmpty) {
              versionsGraded.add(result.resolvedVersionCode!.toUpperCase());
            }
            final studentCode =
                (result.resolvedStudentCode != null && !result.resolvedStudentCode!.contains('?'))
                    ? result.resolvedStudentCode!.trim()
                    : null;

            StudentEntity? matchedStudent;
            if (studentCode != null && studentCode.isNotEmpty) {
              matchedStudent = await studentRepo.findByAcademicNumber(
                institutionId: widget.institutionId,
                academicNumber: studentCode,
              );
            }

            final targetStudentId = matchedStudent?.id ??
                'UNMATCHED:${DateTime.now().millisecondsSinceEpoch}_${_uuid.v4().substring(0, 6)}';
            if (matchedStudent == null) unmatched++;

            String? localAuditPath;
            if (result.annotatedAuditImageJpeg != null) {
              final auditFile = File(
                '${auditDir.path}${Platform.pathSeparator}audit_${_uuid.v4()}.jpg',
              );
              await auditFile.writeAsBytes(result.annotatedAuditImageJpeg!);
              localAuditPath = auditFile.path;
              _loadedAuditPath = localAuditPath;
              _selectedAuditPreviewBytes = result.annotatedAuditImageJpeg;
            }

            final saved = await subRepo.saveGradingResult(
              institutionId: widget.institutionId,
              examId: exam.id,
              studentId: targetStudentId,
              gradedBy: widget.userId,
              gradingResult: result,
              localSheetImagePath: localAuditPath,
              devicePlatform: AppPlatform.platformCode,
            );
            _selectedSubmissionId = saved.id;
            succeeded++;
          }
          if (mounted) {
            setState(() {
              _batchDone = processedTotal;
              if (processedTotal > _batchTotal) _batchTotal = processedTotal;
            });
          }
        }
      }

      for (final pf in picked.files) {
        Uint8List? bytes = pf.bytes;
        if (bytes == null && pf.path != null) {
          bytes = await File(pf.path!).readAsBytes();
        }
        if (bytes == null || bytes.isEmpty) continue;

        final isPdf = pf.name.toLowerCase().endsWith('.pdf') ||
            (bytes.length >= 4 &&
                bytes[0] == 0x25 &&
                bytes[1] == 0x50 &&
                bytes[2] == 0x44 &&
                bytes[3] == 0x46);
        if (isPdf) {
          var pageIdx = 0;
          await for (final pdfPage in Printing.raster(bytes, dpi: 200)) {
            pageIdx++;
            final pagePng = await pdfPage.toPng();
            pendingChunk.add((
              label: '${pf.name} #$pageIdx',
              input: OmrGradingInput(
                imageBytes: pagePng,
                layoutSpec: spec,
                answerKey: primaryKey,
                answerKeysByVersion: versionKeys,
              ),
            ));
            if (pendingChunk.length >= chunkLimit) {
              await flushChunk();
            }
          }
        } else {
          pendingChunk.add((
            label: pf.name,
            input: OmrGradingInput(
              imageBytes: bytes,
              layoutSpec: spec,
              answerKey: primaryKey,
              answerKeysByVersion: versionKeys,
            ),
          ));
          if (pendingChunk.length >= chunkLimit) {
            await flushChunk();
          }
        }
      }

      await flushChunk();

      if (mounted) {
        setState(() {
          final verNote = versionsGraded.isNotEmpty
              ? s.t(' • النماذج: ${(versionsGraded.toList()..sort()).join(", ")}',
                  ' • Forms: ${(versionsGraded.toList()..sort()).join(", ")}')
              : '';
          final unmatchedNote = unmatched > 0
              ? s.t(' (منها $unmatched بانتظار ربطها بطالب)', ' ($unmatched awaiting student match)')
              : '';
          final failedNote = failed > 0
              ? s.t(' وتعذرت قراءة $failed ورقة', ' and $failed unreadable')
              : '';
          final reasonDetail = failureReasons.isNotEmpty ? '\n${failureReasons.join("\n")}' : '';
          _bannerMsg = s.t(
            'اكتمل التصحيح: تم حفظ $succeeded ورقة$verNote$unmatchedNote$failedNote ✓$reasonDetail',
            'Grading complete: saved $succeeded sheet(s)$verNote$unmatchedNote$failedNote ✓$reasonDetail',
          );
        });
      }
    } finally {
      if (mounted) setState(() => _grading = false);
    }
  }

  Future<void> _linkUnmatchedStudent(SubmissionEntity sub, String newStudentId) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(submissionRepositoryProvider).reassignStudent(
            submissionId: sub.id,
            newStudentId: newStudentId,
          );
      messenger.showSnackBar(
        SnackBar(content: Text(s.t('تم ربط الورقة بالطالب بنجاح ✓', 'Sheet linked to student ✓'))),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))));
    }
  }

  Future<void> _approveSubmission(SubmissionEntity sub) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(stage2IntegrationRepositoryProvider).approveExamSubmission(
            institutionId: widget.institutionId,
            submissionId: sub.id,
            actorUserId: widget.userId,
            reason: 'Approved via Grading Hub',
          );
      messenger.showSnackBar(
        SnackBar(content: Text(s.t('تم اعتماد نتيجة الورقة بنجاح ✓', 'Sheet result approved ✓'))),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
      );
    }
  }

  Future<void> _publishExamResults(ExamEntity exam) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(stage2IntegrationRepositoryProvider).publishExamResults(
            institutionId: widget.institutionId,
            examId: exam.id,
            actorUserId: widget.userId,
            reason: 'Official exam results published',
          );
      messenger.showSnackBar(
        SnackBar(
          content: Text(s.t(
            'تم نشر نتائج «${exam.title}» للطلاب وأولياء الأمور ✓',
            'Published results for "${exam.title}" ✓',
          )),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
      );
    }
  }

  Future<void> _overrideFlaggedQuestion(SubmissionEntity sub, int qNo, String newOpt) async {
    final s = SeasStrings.of(context);
    await ref.read(submissionRepositoryProvider).applyManualOverride(
          submissionId: sub.id,
          questionNumber: qNo,
          newOption: newOpt,
        );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t(
            'تم اعتماد الإجابة ($newOpt) للسؤال $qNo وتحديث الدرجة ✓',
            'Saved answer ($newOpt) for Q$qNo and updated score ✓',
          )),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final examRepo = ref.watch(examRepositoryProvider);
    final studentRepo = ref.watch(studentRepositoryProvider);
    final subRepo = ref.watch(submissionRepositoryProvider);

    return StreamBuilder<List<ExamEntity>>(
      stream: examRepo.watchExams(widget.institutionId),
      builder: (context, examSnap) {
        final rawExams = examSnap.data ?? const <ExamEntity>[];
        final exams = (widget.filterTeacherId != null && widget.filterTeacherId!.isNotEmpty)
            ? rawExams.where((e) => e.createdBy == widget.filterTeacherId).toList()
            : rawExams;
        if (exams.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.document_scanner_outlined, size: 60, color: SeasTheme.tealSecondary),
                  const SizedBox(height: 10),
                  Text(
                    s.t(
                      'أنشئ اختباراً أولاً من قسم "الاختبارات" لبدء التصحيح وحفظ الدرجات',
                      'Create an exam first under "Examinations" to start grading answer sheets.',
                    ),
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () {
                      unawaited(
                        Navigator.of(context).push<void>(
                          MaterialPageRoute<void>(
                            builder: (_) => SheetStudioAndOmrLabScreen(
                              initialInstitutionName: widget.institutionName,
                            ),
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.print_outlined),
                    label: Text(s.t('تصميم وطباعة ورقة إجابة قياسية', 'Design & Print Answer Sheet')),
                  ),
                ],
              ),
            ),
          );
        }

        final selectedExam = exams.firstWhere(
          (e) => e.id == _selectedExamId,
          orElse: () => exams.first,
        );

        return StreamBuilder<List<StudentEntity>>(
          stream: studentRepo.watchStudents(widget.institutionId),
          builder: (context, stSnap) {
            final studentsById = {
              for (final s in (stSnap.data ?? const <StudentEntity>[])) s.id: s,
            };

            return StreamBuilder<List<SubmissionEntity>>(
              stream: subRepo.watchExamSubmissions(selectedExam.id),
              builder: (context, subSnap) {
                final allSubs = subSnap.data ?? const <SubmissionEntity>[];
                final filteredSubs = switch (_filter) {
                  'review' => allSubs.where((s) => s.requiresReview).toList(),
                  'clean' => allSubs.where((s) => !s.requiresReview).toList(),
                  _ => allSubs,
                };

                final activeSub = filteredSubs.isEmpty
                    ? null
                    : filteredSubs.firstWhere(
                        (s) => s.id == _selectedSubmissionId,
                        orElse: () => filteredSubs.first,
                      );

                return Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SizedBox(
                            width: 280,
                            child: DropdownButtonFormField<String>(
                              isExpanded: true,
                              value: selectedExam.id,
                              decoration: const InputDecoration(labelText: 'الاختبار النشط'),
                              items: [
                                for (final ex in exams)
                                  DropdownMenuItem<String>(
                                    value: ex.id,
                                    child: Text('${ex.title} (${ex.questionCount} س)', maxLines: 1, overflow: TextOverflow.ellipsis),
                                  ),
                              ],
                              onChanged: (v) => setState(() {
                                _selectedExamId = v;
                                _selectedSubmissionId = null;
                                _loadedAuditPath = null;
                                _selectedAuditPreviewBytes = null;
                              }),
                            ),
                          ),
                          SizedBox(
                            width: 195,
                            child: DropdownButtonFormField<SheetIdentityMode?>(
                              isExpanded: true,
                              value: _overrideIdentityMode,
                              decoration: InputDecoration(
                                labelText: s.t('نوع الورقة عند المسح', 'Sheet Scan Mode'),
                              ),
                              items: [
                                DropdownMenuItem<SheetIdentityMode?>(
                                  value: null,
                                  child: Text(
                                    s.t('افتراضي للاختبار', 'Exam Default'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                DropdownMenuItem<SheetIdentityMode?>(
                                  value: SheetIdentityMode.qrCode,
                                  child: Text(
                                    s.t('أوراق QR-H', 'QR-H Sheets'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                DropdownMenuItem<SheetIdentityMode?>(
                                  value: SheetIdentityMode.studentIdBubbleGrid,
                                  child: Text(
                                    s.t('شبكة الرقم الأكاديمي', 'Student ID Grid'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                              onChanged: (v) => setState(() => _overrideIdentityMode = v),
                            ),
                          ),
                          if (AppPlatform.supportsLiveCameraScanner)
                            FilledButton.icon(
                              onPressed: _grading ? null : () => unawaited(_openLiveCameraScanner(selectedExam)),
                              icon: const Icon(Icons.camera_alt_rounded),
                              label: Text(s.t('تصحيح فوري بالكاميرا', 'Live Camera Scan')),
                              style: FilledButton.styleFrom(backgroundColor: SeasTheme.tealSecondary),
                            ),
                          FilledButton.icon(
                            onPressed: _grading ? null : () => unawaited(_runBatchImageGrading(selectedExam)),
                            icon: const Icon(Icons.document_scanner_outlined),
                            label: Text(s.t('استيراد صور / PDF وتصحيح الأوراق', 'Import Images / PDF & Grade')),
                            style: FilledButton.styleFrom(backgroundColor: SeasTheme.navyPrimary),
                          ),
                          OutlinedButton.icon(
                            onPressed: () {
                              unawaited(
                                Navigator.of(context).push<void>(
                                  MaterialPageRoute<void>(
                                    builder: (_) => SheetStudioAndOmrLabScreen(
                                      initialInstitutionName: widget.institutionName,
                                      initialExamTitle: selectedExam.title,
                                      initialSubjectName: selectedExam.subjectName,
                                      initialQuestionCount: selectedExam.questionCount,
                                    ),
                                  ),
                                ),
                              );
                            },
                            icon: const Icon(Icons.print_outlined),
                            label: Text(s.t('قالب ورقة الإجابة', 'Sheet Designer')),
                          ),
                          if (widget.canApproveResults && activeSub != null)
                            FilledButton.tonalIcon(
                              onPressed: activeSub.requiresReview
                                  ? null
                                  : () => unawaited(_approveSubmission(activeSub)),
                              icon: const Icon(Icons.verified_outlined, size: 18),
                              label: Text(s.t('اعتماد الورقة', 'Approve Sheet')),
                            ),
                          if (widget.canPublishResults)
                            FilledButton.icon(
                              onPressed: () => unawaited(_publishExamResults(selectedExam)),
                              icon: const Icon(Icons.publish, size: 18),
                              label: Text(s.t('نشر نتائج الاختبار', 'Publish Exam Results')),
                              style: FilledButton.styleFrom(backgroundColor: SeasTheme.tealSecondary),
                            ),
                        ],
                      ),
                      if (_grading) ...[
                        const SizedBox(height: 10),
                        LinearProgressIndicator(
                          value: _batchTotal > 0 ? _batchDone / _batchTotal : null,
                        ),
                      ],
                      if (_bannerMsg != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE0F2FE),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: SeasTheme.tealSecondary),
                          ),
                          child: Text(
                            _bannerMsg!,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        children: [
                          ChoiceChip(
                            label: Text('الكل (${allSubs.length})'),
                            selected: _filter == 'all',
                            onSelected: (_) => setState(() => _filter = 'all'),
                          ),
                          ChoiceChip(
                            label: Text(
                              'تحتاج مراجعة (${allSubs.where((s) => s.requiresReview).length})',
                            ),
                            selected: _filter == 'review',
                            onSelected: (_) => setState(() => _filter = 'review'),
                          ),
                          ChoiceChip(
                            label: Text('سليمة (${allSubs.where((s) => !s.requiresReview).length})'),
                            selected: _filter == 'clean',
                            onSelected: (_) => setState(() => _filter = 'clean'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        child: filteredSubs.isEmpty
                            ? Center(
                                child: Text(
                                  s.t(
                                    'لم تُصحح أوراق لهذا الاختبار بعد — اضغط "استيراد وتصحيح أوراق الإجابة" للبدء.',
                                    'No sheets graded yet — click "Import & Grade Answer Sheets" to begin.',
                                  ),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: Colors.black54),
                                ),
                              )
                            : LayoutBuilder(
                                builder: (context, constraints) {
                                  final split = constraints.maxWidth >= 860;
                                  final listWidget = ListView.separated(
                                    itemCount: filteredSubs.length,
                                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                                    itemBuilder: (context, i) {
                                      final sub = filteredSubs[i];
                                      final st = studentsById[sub.studentId];
                                      final selected = activeSub?.id == sub.id;
                                      return Card(
                                        color: selected ? const Color(0xFFF0FDFA) : Colors.white,
                                        child: ListTile(
                                          selected: selected,
                                          onTap: () {
                                            setState(() => _selectedSubmissionId = sub.id);
                                            unawaited(_loadAuditPreviewFromDisk(sub));
                                          },
                                          leading: CircleAvatar(
                                            backgroundColor: sub.requiresReview
                                                ? SeasTheme.warningAmber
                                                : SeasTheme.successGreen,
                                            foregroundColor: Colors.white,
                                            child: Icon(
                                              sub.requiresReview ? Icons.warning_amber : Icons.check,
                                              size: 18,
                                            ),
                                          ),
                                          title: Text(
                                            st?.fullName ?? 'طالب غير مسجل',
                                            style: const TextStyle(fontWeight: FontWeight.bold),
                                          ),
                                          subtitle: Text(
                                            '${s.t("نموذج", "Form")} ${sub.versionCode} • '
                                            '${s.t("رقم", "ID")}: ${st?.academicNumber ?? s.t("غير مربوط", "Unmatched")} • '
                                            '${s.t("صحيح", "OK")}: ${sub.correctCount} | ${s.t("خطأ", "Wrong")}: ${sub.wrongCount} | '
                                            '${s.t("فارغ", "Blank")}: ${sub.blankCount} | ${s.t("مزدوج", "Multi")}: ${sub.doubleMarkCount}',
                                          ),
                                          trailing: Text(
                                            '${sub.finalScore}/${sub.totalMarks}',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 15,
                                              color: SeasTheme.navyPrimary,
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  );

                                  final detailWidget = activeSub == null
                                      ? const SizedBox.shrink()
                                      : _buildReviewDetailCard(
                                          s,
                                          activeSub,
                                          studentsById[activeSub.studentId],
                                          stSnap.data ?? const <StudentEntity>[],
                                        );

                                  if (split) {
                                    return Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Expanded(flex: 5, child: listWidget),
                                        const SizedBox(width: 14),
                                        Expanded(flex: 6, child: detailWidget),
                                      ],
                                    );
                                  }
                                  return Column(
                                    children: [
                                      Expanded(child: listWidget),
                                      if (activeSub != null) ...[
                                        const SizedBox(height: 10),
                                        SizedBox(height: 280, child: detailWidget),
                                      ],
                                    ],
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildReviewDetailCard(
    SeasStrings s,
    SubmissionEntity sub,
    StudentEntity? student,
    List<StudentEntity> allStudents,
  ) {
    final flagged = sub.questionGrades
        .where((g) => g.flag == OmrAnswerFlag.blank || g.flag == OmrAnswerFlag.doubleMark)
        .toList();
    final isUnmatched = student == null || sub.studentId.startsWith('UNMATCHED:');

    return Card(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${s.t("مراجعة ورقة", "Review Sheet")}: '
              '${student?.fullName ?? s.t("ورقة غير مربوطة بطالب", "Unmatched Sheet")} '
              '• ${s.t("نموذج", "Form")} ${sub.versionCode} '
              '(${sub.finalScore} / ${sub.totalMarks})',
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 15,
                color: SeasTheme.navyPrimary,
              ),
            ),
            if (isUnmatched && allStudents.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: SeasTheme.warningAmber.withAlpha(28),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: SeasTheme.warningAmber),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      s.t(
                        'لم يتم التعرف تلقائياً على الرقم الأكاديمي في هذه الورقة — اختر الطالب المسجّل لربطها:',
                        'Student ID could not be matched automatically — select the enrolled student to link:',
                      ),
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: s.t('اختر الطالب المسجّل', 'Select Enrolled Student'),
                      ),
                      items: [
                        for (final st in allStudents)
                          DropdownMenuItem<String>(
                            value: st.id,
                            child: Text('${st.fullName} (${st.academicNumber})', maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: widget.canManualOverride
                          ? (chosenId) {
                              if (chosenId != null) {
                                unawaited(_linkUnmatchedStudent(sub, chosenId));
                              }
                            }
                          : null,
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 8),
            if (_selectedAuditPreviewBytes != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  constraints: const BoxConstraints(maxHeight: 260),
                  color: const Color(0xFF0F172A),
                  child: InteractiveViewer(
                    child: Image.memory(_selectedAuditPreviewBytes!, fit: BoxFit.contain),
                  ),
                ),
              ),
            if (flagged.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                'حالات تتطلب اعتماداً يدوياً سريعاً (${flagged.length}):',
                style: const TextStyle(fontWeight: FontWeight.bold, color: SeasTheme.warningAmber),
              ),
              const SizedBox(height: 6),
              for (final item in flagged)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Wrap(
                    spacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'س ${item.questionNumber} (${item.flag == OmrAnswerFlag.doubleMark ? 'مزدوج' : 'فارغ'}):',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      for (final opt in item.questionType.optionKeys)
                        ActionChip(
                          label: Text(opt == 'T' ? 'ص' : (opt == 'F' ? 'خ' : opt)),
                          onPressed: widget.canManualOverride
                              ? () => unawaited(_overrideFlaggedQuestion(sub, item.questionNumber, opt))
                              : null,
                        ),
                    ],
                  ),
                ),
            ] else ...[
              const SizedBox(height: 10),
              const Text(
                'جميع الأسئلة معتمدة بدون حالات شاذة ✓',
                style: TextStyle(color: SeasTheme.successGreen, fontWeight: FontWeight.bold),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
