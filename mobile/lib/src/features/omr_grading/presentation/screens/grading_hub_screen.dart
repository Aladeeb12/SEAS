import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide Column;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../../core/config/app_platform.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/secure_assignment_qr.dart';
import '../../../../database/database_providers.dart';
import '../../../../database/repository_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../../exams/domain/entities/exam_entity.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../data/engine/synthetic_sheet_renderer.dart';
import '../../domain/entities/omr_grading_models.dart';
import '../../domain/entities/submission_entity.dart';
import '../providers/omr_providers.dart';
import 'secure_omr_camera_capture_screen.dart';
import 'sheet_studio_and_omr_lab_screen.dart';

/// Unified Offline-First OMR Grading Hub (Batch Desktop Scanner + Mobile Review + Manual Override).
class GradingHubScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String userId;
  final bool canManualOverride;
  final bool canApproveResults;
  final bool canPublishResults;
  final AuthSession? session;

  const GradingHubScreen({
    super.key,
    required this.institutionId,
    required this.userId,
    this.canManualOverride = true,
    this.canApproveResults = false,
    this.canPublishResults = false,
    this.session,
  });

  @override
  ConsumerState<GradingHubScreen> createState() => _GradingHubScreenState();
}

class _GradingHubScreenState extends ConsumerState<GradingHubScreen> {
  String? _selectedExamId;
  String _filter = 'all'; // all | review | clean
  bool _grading = false;
  int _batchDone = 0;
  int _batchTotal = 0;
  String? _bannerMsg;
  Uint8List? _selectedAuditPreviewBytes;
  String? _selectedSubmissionId;

  Future<String> _persistAuditImage({
    required String examId,
    required String studentId,
    String? assignmentId,
    required Uint8List bytes,
  }) async {
    final supportDirectory = await getApplicationSupportDirectory();
    final safeExamId = examId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final safeStudentId = studentId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final safeAssignmentId = (assignmentId ?? 'legacy-${DateTime.now().microsecondsSinceEpoch}')
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final auditDirectory = Directory(
      p.join(
        supportDirectory.path,
        'seas_omr',
        'audit',
        widget.institutionId,
        safeExamId,
      ),
    );
    await auditDirectory.create(recursive: true);
    // Keep every authorised attempt's evidence separate; student-only names overwrite prior scans.
    final auditFile = File(p.join(auditDirectory.path, '$safeStudentId-$safeAssignmentId.jpg'));
    await auditFile.writeAsBytes(bytes, flush: true);
    return auditFile.path;
  }

  Future<void> _processSecureAssignmentImage({
    required ExamEntity exam,
    required Uint8List imageBytes,
    String? qrPayload,
  }) async {
    final rawQr = qrPayload ?? const SecureOmrQrImageDecoder().decode(imageBytes);
    final parsed = SecureAssignmentQrPayload.parse(rawQr);
    final db = ref.read(appDatabaseProvider);
    final cached = await (db.select(db.omrAssignmentCache)
          ..where((t) =>
              t.id.equals(parsed.assignmentId) &
              t.institutionId.equals(widget.institutionId)))
        .getSingleOrNull();
    if (cached == null) {
      throw StateError('هذا الرمز غير موجود في سجل التعيينات المحفوظ على هذا الجهاز.');
    }
    if (cached.examId != exam.id ||
        cached.examVersionId != parsed.examVersionId ||
        cached.tokenHash != parsed.tokenHash) {
      throw StateError('رمز QR لا يطابق الطالب أو الاختبار أو النسخة المقفلة المخزنة محلياً.');
    }
    if (cached.assignmentStatus == 'graded' ||
        cached.assignmentStatus == 'queued' ||
        cached.assignmentStatus == 'conflict' ||
        cached.assignmentStatus == 'cancelled') {
      throw StateError('هذا التعيين سبق استخدامه أو إلغاؤه على هذا الجهاز.');
    }

    final snapshot = await (db.select(db.examVersionSnapshots)
          ..where((t) =>
              t.id.equals(cached.examVersionId) &
              t.institutionId.equals(widget.institutionId) &
              t.examId.equals(exam.id)))
        .getSingleOrNull();
    if (snapshot == null || !snapshot.isLocked) {
      throw StateError('النسخة المقفلة غير موجودة محلياً. لا يمكن التصحيح باستخدام مفتاح غير موثّق.');
    }

    final rawQuestions = jsonDecode(snapshot.questionsSnapshotJson);
    if (rawQuestions is! List || rawQuestions.isEmpty) {
      throw StateError('Snapshot الأسئلة المقفلة غير صالح.');
    }
    final questions = rawQuestions.map((raw) {
      final row = Map<String, dynamic>.from(raw as Map);
      return SheetQuestionSpec(
        questionNumber: (row['question_order'] as num).toInt(),
        type: OmrQuestionType.fromWire(row['section_type'] as String),
        correctOption: row['mapped_correct_option'] as String,
        marks: (row['marks'] as num).toDouble(),
      );
    }).toList(growable: false);

    final student = await ref.read(studentRepositoryProvider).findByAcademicNumber(
          institutionId: widget.institutionId,
          academicNumber: cached.academicNumber,
        );
    if (student == null || student.id != cached.studentId) {
      throw StateError('تعذر مطابقة الطالب المحلي مع التعيين المطبوع. لم تُنشأ أي نتيجة.');
    }

    final spec = OmrSheetLayoutSpec.forQuestionCount(
      questions.length,
      identityMode: SheetIdentityMode.qrCode,
    );
    final result = await ref.read(omrEngineProvider).gradeSheet(
          OmrGradingInput(
            imageBytes: imageBytes,
            layoutSpec: spec,
            answerKey: questions,
            studentCodeHint: cached.academicNumber,
            versionCodeHint: cached.versionCode,
            // The plaintext SEAS4 token is never copied into a grading record.
            qrPayload: null,
          ),
        );

    String? auditPath;
    if (result.annotatedAuditImageJpeg != null) {
      auditPath = await _persistAuditImage(
        examId: exam.id,
        studentId: student.id,
        assignmentId: cached.id,
        bytes: result.annotatedAuditImageJpeg!,
      );
    }
    final platform = AppPlatform.platformCode == 'android' ? 'android' : 'windows';
    final saved = await ref.read(submissionRepositoryProvider).saveGradingResult(
          institutionId: widget.institutionId,
          examId: exam.id,
          studentId: student.id,
          gradedBy: widget.userId,
          gradingResult: result,
          localSheetImagePath: auditPath,
          devicePlatform: platform,
          assignmentId: cached.id,
          examVersionId: cached.examVersionId,
          attemptNumber: cached.attemptNumber,
          tokenHash: cached.tokenHash,
        );

    _selectedSubmissionId = saved.id;
    _selectedAuditPreviewBytes = result.annotatedAuditImageJpeg;
  }

  Future<void> _runBatchImageGrading(ExamEntity exam) async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: true,
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;

    setState(() {
      _grading = true;
      _batchDone = 0;
      _batchTotal = picked.files.length;
      _bannerMsg = 'جاري قراءة رموز التعيين وتصحيح ${picked.files.length} ورقة...';
    });

    var succeeded = 0;
    var failed = 0;
    String? firstError;
    try {
      for (var i = 0; i < picked.files.length; i++) {
        final file = picked.files[i];
        try {
          Uint8List? bytes = file.bytes;
          if (bytes == null && file.path != null) {
            bytes = await File(file.path!).readAsBytes();
          }
          if (bytes == null) throw StateError('تعذر قراءة ملف الصورة.');
          await _processSecureAssignmentImage(exam: exam, imageBytes: bytes);
          succeeded++;
        } catch (e) {
          failed++;
          firstError ??= e.toString().replaceFirst('Bad state: ', '');
        }
        if (mounted) setState(() => _batchDone = i + 1);
      }
      if (mounted) {
        setState(() {
          _bannerMsg = 'اكتمل المسح: حُفظت $succeeded ورقة في الطابور الآمن، وتم رفض $failed ورقة غير المطابقة.'
              '${firstError == null ? '' : ' أول سبب: $firstError'}';
        });
      }
    } finally {
      if (mounted) setState(() => _grading = false);
    }
  }

  Future<void> _captureSecureSheetFromCamera(ExamEntity exam) async {
    final capture = await Navigator.of(context).push<SecureOmrCameraCapture>(
      MaterialPageRoute<SecureOmrCameraCapture>(
        builder: (_) => const SecureOmrCameraCaptureScreen(),
      ),
    );
    if (capture == null || !mounted) return;
    setState(() {
      _grading = true;
      _bannerMsg = 'جاري تصحيح الورقة والتحقق من تعيينها...';
    });
    try {
      await _processSecureAssignmentImage(
        exam: exam,
        imageBytes: capture.imageBytes,
        qrPayload: capture.qrPayload,
      );
      if (mounted) {
        setState(() => _bannerMsg = 'تم تصحيح الورقة وحفظها محلياً في طابور المزامنة الآمن.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _bannerMsg = 'تعذر تصحيح الورقة: ${e.toString().replaceFirst('Bad state: ', '')}');
      }
    } finally {
      if (mounted) setState(() => _grading = false);
    }
  }

  Future<void> _gradeSyntheticDemoForExam(ExamEntity exam) async {
    setState(() {
      _grading = true;
      _bannerMsg = 'جاري محاكاة ورقة طالب مائلة وبظل يد وتصحيحها وحفظها في Drift...';
    });

    try {
      final studentRepo = ref.read(studentRepositoryProvider);
      final subRepo = ref.read(submissionRepositoryProvider);
      final existingStudents = await studentRepo.watchStudents(widget.institutionId).first;
      final demoCode = existingStudents.isNotEmpty
          ? existingStudents.first.academicNumber
          : '${240900 + (DateTime.now().second % 89)}';
      final student = existingStudents.isNotEmpty
          ? existingStudents.first
          : await studentRepo.upsertStudent(
              institutionId: widget.institutionId,
              academicNumber: demoCode,
              fullName: 'أحمد محمد العتيبي',
              classSection: 'الثالث الثانوي - أ',
            );

      final key = exam.answerKeyForVersion('A');
      final spec = OmrSheetLayoutSpec.forQuestionCount(
        key.length,
        identityMode: SheetIdentityMode.studentIdBubbleGrid,
      );

      final marks = <int, List<String>>{
        for (final q in key) q.questionNumber: [q.correctOption],
      };
      if (key.length >= 2) {
        marks[key.last.questionNumber] = const []; // BLANK anomaly for live review demo
        marks[key[key.length - 2].questionNumber] =
            key[key.length - 2].type == OmrQuestionType.trueFalse ? const ['T', 'F'] : const ['1', '3'];
      }

      final cleanSixDigit = student.academicNumber.replaceAll(RegExp(r'[^0-9]'), '').padLeft(6, '0').substring(0, 6);
      final png = await SyntheticSheetRenderer.renderPngAsync(
        SyntheticSheetOptions(
          layoutSpec: spec,
          questions: key,
          markedAnswers: marks,
          shadedStudentId: cleanSixDigit,
          shadedVersionCode: 'A',
          applyPerspectiveSkew: true,
          applyHandShadow: true,
        ),
      );

      final result = await ref.read(omrEngineProvider).gradeSheet(
            OmrGradingInput(imageBytes: png, layoutSpec: spec, answerKey: key),
          );

      String? localAuditPath;
      if (result.annotatedAuditImageJpeg != null) {
        localAuditPath = await _persistAuditImage(
          examId: exam.id,
          studentId: student.id,
          bytes: result.annotatedAuditImageJpeg!,
        );
      }

      final saved = await subRepo.saveGradingResult(
        institutionId: widget.institutionId,
        examId: exam.id,
        studentId: student.id,
        gradedBy: widget.userId,
        gradingResult: result,
        localSheetImagePath: localAuditPath,
        devicePlatform: AppPlatform.platformCode,
      );

      if (mounted) {
        setState(() {
          _selectedAuditPreviewBytes = result.annotatedAuditImageJpeg;
          _selectedSubmissionId = saved.id;
          _bannerMsg =
              'تم تصحيح ورقة (${student.fullName}) خلال ${result.processingMs.toStringAsFixed(0)}ms وحفظها في Drift '
              '(الدرجة: ${saved.finalScore}/${saved.totalMarks} — جرّب تعديل الحالات البرتقالية أدناه!).';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _bannerMsg = 'تعذر التصحيح التجريبي: $e');
    } finally {
      if (mounted) setState(() => _grading = false);
    }
  }

  Future<void> _approveSubmission(SubmissionEntity sub) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (sub.assignmentId != null) {
        final initialSession = widget.session;
        if (initialSession == null || !initialSession.hasCloudToken) {
          throw StateError('يلزم الاتصال بالحساب السحابي لاعتماد ورقة مرتبطة بتعيين رسمي.');
        }
        final syncReport = await ref.read(syncControllerProvider.notifier).runSyncNow();
        if (syncReport.hasErrors) {
          throw StateError('يجب مزامنة المسح والمراجعة أولاً: ${syncReport.errorMessage}');
        }
        final session = await ref.read(supabaseAuthServiceProvider).refreshIfNeeded(initialSession);
        await ref.read(omrServerWorkflowClientProvider).invoke(
          session: session,
          workflowName: 'results-approve-and-publish',
          payload: <String, dynamic>{
            'action': 'approve_sheet',
            'sheet_id': sub.id,
            'reason': 'Approved via SEAS OMR Grading Hub',
          },
        );
      } else {
        // Backward-compatible local-only approval is retained for old legacy sheets.
        await ref.read(stage2IntegrationRepositoryProvider).approveExamSubmission(
              institutionId: widget.institutionId,
              submissionId: sub.id,
              actorUserId: widget.userId,
              reason: 'Approved via OMR Grading Hub',
            );
      }
      messenger.showSnackBar(
        const SnackBar(content: Text('تم اعتماد الورقة وتسجيل القرار في سجل الخادم ✓')),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Bad state: ', ''))),
      );
    }
  }

  Future<void> _publishExamResults(ExamEntity exam) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final initialSession = widget.session;
      if (initialSession == null || !initialSession.hasCloudToken) {
        throw StateError('نشر النتائج الرسمية يتطلب الاتصال بالخادم السحابي.');
      }
      final syncReport = await ref.read(syncControllerProvider.notifier).runSyncNow();
      if (syncReport.hasErrors) {
        throw StateError('تعذرت مزامنة الأوراق والمراجعات قبل النشر: ${syncReport.errorMessage}');
      }
      final session = await ref.read(supabaseAuthServiceProvider).refreshIfNeeded(initialSession);
      final response = await ref.read(omrServerWorkflowClientProvider).invoke(
        session: session,
        workflowName: 'results-approve-and-publish',
        payload: <String, dynamic>{
          'action': 'publish_exam',
          'exam_id': exam.id,
          'reason': 'Official exam results published from SEAS OMR.',
        },
      );
      final published = response['published'] == true ||
          response['status']?.toString() == 'published';
      if (!published) throw StateError('الخادم لم يؤكد نشر النتائج رسمياً.');
      messenger.showSnackBar(
        SnackBar(content: Text('تم نشر نتائج «${exam.title}» للطلاب وأولياء الأمور من الخادم ✓')),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Bad state: ', ''))),
      );
    }
  }

  Future<void> _overrideFlaggedQuestion(SubmissionEntity sub, int qNo, String newOpt) async {
    await ref.read(submissionRepositoryProvider).applyManualOverride(
          submissionId: sub.id,
          questionNumber: qNo,
          newOption: newOpt,
        );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تم اعتماد الإجابة ($newOpt) للسؤال $qNo وتحديث الدرجة وطابور المزامنة ✓')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final examRepo = ref.watch(examRepositoryProvider);
    final studentRepo = ref.watch(studentRepositoryProvider);
    final subRepo = ref.watch(submissionRepositoryProvider);

    return StreamBuilder<List<ExamEntity>>(
      stream: examRepo.watchExams(widget.institutionId),
      builder: (context, examSnap) {
        final exams = examSnap.data ?? const <ExamEntity>[];
        if (exams.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.document_scanner_outlined, size: 60, color: SeasTheme.tealSecondary),
                  const SizedBox(height: 10),
                  const Text(
                    'أنشئ اختباراً أولاً من تبويب "الاختبارات" لبدء التصحيح وحفظ الدرجات',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () {
                      unawaited(
                        Navigator.of(context).push<void>(
                          MaterialPageRoute<void>(builder: (_) => const SheetStudioAndOmrLabScreen()),
                        ),
                      );
                    },
                    icon: const Icon(Icons.science),
                    label: const Text('فتح مختبر OMR السريع (بدون اختبار محفوظ)'),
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
                              value: selectedExam.id,
                              decoration: const InputDecoration(labelText: 'الاختبار النشط'),
                              items: [
                                for (final ex in exams)
                                  DropdownMenuItem<String>(
                                    value: ex.id,
                                    child: Text('${ex.title} (${ex.questionCount} س)'),
                                  ),
                              ],
                              onChanged: (v) => setState(() {
                                _selectedExamId = v;
                                _selectedSubmissionId = null;
                                _selectedAuditPreviewBytes = null;
                              }),
                            ),
                          ),
                          FilledButton.icon(
                            onPressed: _grading ? null : () => unawaited(_runBatchImageGrading(selectedExam)),
                            icon: const Icon(Icons.burst_mode),
                            label: const Text('تصحيح دفعي لأوراق QR الآمنة'),
                            style: FilledButton.styleFrom(backgroundColor: SeasTheme.navyPrimary),
                          ),
                          if (AppPlatform.platformCode == 'android')
                            OutlinedButton.icon(
                              onPressed: _grading ? null : () => unawaited(_captureSecureSheetFromCamera(selectedExam)),
                              icon: const Icon(Icons.camera_alt_outlined),
                              label: const Text('مسح بالكاميرا'),
                            ),
                          FilledButton.tonalIcon(
                            onPressed: _grading ? null : () => unawaited(_gradeSyntheticDemoForExam(selectedExam)),
                            icon: const Icon(Icons.auto_fix_high),
                            label: const Text('تصحيح ورقة تجريبية وحفظها'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () {
                              unawaited(
                                Navigator.of(context).push<void>(
                                  MaterialPageRoute<void>(builder: (_) => const SheetStudioAndOmrLabScreen()),
                                ),
                              );
                            },
                            icon: const Icon(Icons.tune),
                            label: const Text('استوديو الورقة'),
                          ),
                          if (widget.canApproveResults && activeSub != null)
                            FilledButton.tonalIcon(
                              onPressed: activeSub.requiresReview
                                  ? null
                                  : () => unawaited(_approveSubmission(activeSub)),
                              icon: const Icon(Icons.verified_outlined, size: 18),
                              label: const Text('اعتماد الورقة'),
                            ),
                          if (widget.canPublishResults)
                            FilledButton.icon(
                              onPressed: () => unawaited(_publishExamResults(selectedExam)),
                              icon: const Icon(Icons.publish, size: 18),
                              label: const Text('نشر نتائج الاختبار'),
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
                            ? const Center(
                                child: Text(
                                  'لم تُصحح أوراق لهذا الاختبار بعد — ارفع صور السكانر أو اضغط "تصحيح ورقة تجريبية".',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: Colors.black54),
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
                                          onTap: () => setState(() => _selectedSubmissionId = sub.id),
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
                                            'رقم: ${st?.academicNumber ?? '-'} • '
                                            'صحيح: ${sub.correctCount} | خطأ: ${sub.wrongCount} | '
                                            'فارغ: ${sub.blankCount} | مزدوج: ${sub.doubleMarkCount}',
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
                                      : _buildReviewDetailCard(activeSub, studentsById[activeSub.studentId]);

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

  Widget _buildReviewDetailCard(SubmissionEntity sub, StudentEntity? student) {
    final flagged = sub.questionGrades
        .where((g) =>
            g.flag == OmrAnswerFlag.blank ||
            g.flag == OmrAnswerFlag.doubleMark ||
            g.flag == OmrAnswerFlag.weakMark)
        .toList();

    return Card(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'مراجعة ورقة: ${student?.fullName ?? '-'} (${sub.finalScore} / ${sub.totalMarks})',
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 15,
                color: SeasTheme.navyPrimary,
              ),
            ),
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
                        'س ${item.questionNumber} (${switch (item.flag) {
                          OmrAnswerFlag.doubleMark => 'مزدوج',
                          OmrAnswerFlag.weakMark => 'علامة ضعيفة',
                          _ => 'فارغ',
                        }}):',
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
