import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/secure_assignment_qr.dart';
import '../../../../database/app_database.dart';
import '../../../../database/database_providers.dart';
import '../../../../database/repository_providers.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../omr_grading/presentation/providers/omr_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';
import '../../domain/entities/exam_entity.dart';

/// Offline-First Exams & Answer Key Manager + Question Bank Import + One-Click A4 OMR PDF Printing.
class ExamsScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String institutionName;
  final Uint8List? institutionLogoBytes;
  final String userId;
  final AuthSession? session;

  const ExamsScreen({
    super.key,
    required this.institutionId,
    required this.institutionName,
    this.institutionLogoBytes,
    required this.userId,
    this.session,
  });

  @override
  ConsumerState<ExamsScreen> createState() => _ExamsScreenState();
}

class _ExamsScreenState extends ConsumerState<ExamsScreen> {
  bool _generatingPdf = false;

  Future<void> _openCreateExamDialog() async {
    final titleCtrl = TextEditingController(text: 'الاختبار النصفي');
    final subjectCtrl = TextEditingController(text: 'الرياضيات');
    final bankItems =
        await ref.read(questionBankRepositoryProvider).watchQuestions(widget.institutionId).first;
    if (!mounted) {
      titleCtrl.dispose();
      subjectCtrl.dispose();
      return;
    }

    var qCount = 20;
    var tfCount = 5;
    var marksPerQ = 1.0;
    var identityMode = SheetIdentityMode.studentIdBubbleGrid;
    var answers = _defaultAnswers(qCount, tfCount);
    List<SheetQuestionSpec>? importedFromBank;

    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('إنشاء اختبار جديد ومفتاح الإجابة (أوفلاين)'),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: titleCtrl,
                    decoration: const InputDecoration(labelText: 'عنوان الاختبار'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: subjectCtrl,
                    decoration: const InputDecoration(labelText: 'المادة الدراسية'),
                  ),
                  if (bankItems.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    FilledButton.tonalIcon(
                      onPressed: () {
                        final subj = subjectCtrl.text.trim().toLowerCase();
                        final matching = subj.isEmpty
                            ? bankItems
                            : bankItems
                                .where((q) => q.subjectName.toLowerCase().contains(subj))
                                .toList();
                        final pool = matching.isNotEmpty ? matching : bankItems;
                        final selected = pool.take(50).toList();
                        setDialogState(() {
                          importedFromBank = List<SheetQuestionSpec>.generate(
                            selected.length,
                            (idx) => selected[idx].toSheetQuestionSpec(idx + 1),
                          );
                          qCount = selected.length;
                          if (selected.isNotEmpty && subjectCtrl.text.trim().isEmpty) {
                            subjectCtrl.text = selected.first.subjectName;
                          }
                        });
                      },
                      icon: const Icon(Icons.auto_awesome),
                      label: Text(
                        importedFromBank != null
                            ? 'تم سحب ${importedFromBank!.length} سؤالاً من بنك الأسئلة ✓ (اضغط للتحديث)'
                            : 'استيراد الأسئلة ومفتاح الإجابة تلقائياً من بنك الأسئلة (${bankItems.length})',
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  const Text('نمط ورقة الإجابة:', style: TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  SegmentedButton<SheetIdentityMode>(
                    segments: const [
                      ButtonSegment<SheetIdentityMode>(
                        value: SheetIdentityMode.studentIdBubbleGrid,
                        label: Text('شبكة الرقم الأكاديمي'),
                        icon: Icon(Icons.grid_on),
                      ),
                      ButtonSegment<SheetIdentityMode>(
                        value: SheetIdentityMode.qrCode,
                        label: Text('رمز QR مخصص'),
                        icon: Icon(Icons.qr_code_2),
                      ),
                    ],
                    selected: <SheetIdentityMode>{identityMode},
                    onSelectionChanged: (s) => setDialogState(() => identityMode = s.first),
                  ),
                  const SizedBox(height: 12),
                  if (importedFromBank != null)
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFECFDF5),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'سيتم إنشاء الاختبار من ${importedFromBank!.length} سؤالاً مسحوبة من بنك الأسئلة مع درجاتها وإجاباتها الصحيحة.',
                              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                            ),
                          ),
                          TextButton(
                            onPressed: () => setDialogState(() => importedFromBank = null),
                            child: const Text('تعديل يدوي'),
                          ),
                        ],
                      ),
                    )
                  else ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Text('عدد الأسئلة:', style: TextStyle(fontWeight: FontWeight.bold)),
                      for (final count in const [10, 20, 30, 50])
                        ChoiceChip(
                          label: Text('$count'),
                          selected: qCount == count,
                          onSelected: (_) => setDialogState(() {
                            qCount = count;
                            if (tfCount > qCount) tfCount = 4;
                            answers = _defaultAnswers(qCount, tfCount);
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Text('أسئلة صح/خطأ:', style: TextStyle(fontWeight: FontWeight.bold)),
                      for (final tf in const [0, 4, 5, 10])
                        if (tf <= qCount)
                          ChoiceChip(
                            label: Text('$tf'),
                            selected: tfCount == tf,
                            onSelected: (_) => setDialogState(() {
                              tfCount = tf;
                              answers = _defaultAnswers(qCount, tfCount);
                            }),
                          ),
                      const Text('درجة السؤال:'),
                      for (final m in const [1.0, 2.0])
                        ChoiceChip(
                          label: Text('${m.toInt()}'),
                          selected: marksPerQ == m,
                          onSelected: (_) => setDialogState(() => marksPerQ = m),
                        ),
                    ],
                  ),
                  const Divider(height: 22),
                  const Text(
                    'مفتاح الإجابة الصحيح (نموذج أ — اضغط لاختيار الإجابة الصحيحة لكل سؤال):',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                  const SizedBox(height: 8),
                  for (var i = 0; i < qCount; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 48,
                            child: Text(
                              'س ${(i + 1).toString().padLeft(2, '0')}',
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          Expanded(
                            child: Wrap(
                              spacing: 6,
                              children: [
                                for (final opt in (i < tfCount
                                    ? const [('T', 'ص'), ('F', 'خ')]
                                    : const [('1', '1'), ('2', '2'), ('3', '3'), ('4', '4')]))
                                  ChoiceChip(
                                    label: Text(opt.$2),
                                    selected: answers[i] == opt.$1,
                                    onSelected: (_) => setDialogState(() => answers[i] = opt.$1),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () async {
                if (titleCtrl.text.trim().isEmpty || subjectCtrl.text.trim().isEmpty) return;
                final keySpecs = importedFromBank ??
                    List<SheetQuestionSpec>.generate(
                      qCount,
                      (i) => SheetQuestionSpec(
                        questionNumber: i + 1,
                        type: i < tfCount ? OmrQuestionType.trueFalse : OmrQuestionType.mcq,
                        correctOption: answers[i],
                        marks: marksPerQ,
                      ),
                    );
                await ref.read(examRepositoryProvider).upsertExam(
                      institutionId: widget.institutionId,
                      createdBy: widget.userId,
                      title: titleCtrl.text.trim(),
                      subjectName: subjectCtrl.text.trim(),
                      examDateIso: DateTime.now().toIso8601String().substring(0, 10),
                      answerKeysByVersion: {'A': keySpecs},
                      defaultIdentityMode: identityMode,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop(true);
              },
              child: const Text('حفظ الاختبار'),
            ),
          ],
        ),
      ),
    );

    titleCtrl.dispose();
    subjectCtrl.dispose();

    if (created == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حفظ الاختبار ومفتاح الإجابة محلياً في Drift وجدولته للمزامنة ✓')),
      );
    }
  }

  List<String> _defaultAnswers(int qCount, int tfCount) {
    return List<String>.generate(
      qCount,
      (i) => i < tfCount ? (i.isEven ? 'T' : 'F') : '${(i % 4) + 1}',
    );
  }

  Future<void> _generateLockedVersionsDialog(ExamEntity exam) async {
    final messenger = ScaffoldMessenger.of(context);
    var versionCount = 2;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text('توليد وتقفيل نسخ اختبار متعددة — ${exam.title}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'سيتم تثبيت نص الأسئلة والخيارات وترتيبها ومفتاح إجابة كل نسخة كـ Snapshot مقفل لا يتأثر بأي تعديل لاحق في بنك الأسئلة.',
                style: TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment<int>(value: 1, label: Text('A')),
                  ButtonSegment<int>(value: 2, label: Text('A, B')),
                  ButtonSegment<int>(value: 3, label: Text('A, B, C')),
                  ButtonSegment<int>(value: 4, label: Text('A–D')),
                ],
                selected: <int>{versionCount},
                onSelectionChanged: (sel) => setDlg(() => versionCount = sel.first),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء')),
            FilledButton.icon(
              onPressed: () async {
                final baseKey = exam.answerKeyForVersion('A');
                final sourceMaps = baseKey
                    .map(
                      (q) => <String, dynamic>{
                        'question_number': q.questionNumber,
                        'question_type': q.type == OmrQuestionType.trueFalse ? 'TRUE_FALSE' : 'MCQ',
                        'correct_answer': q.correctOption,
                        'max_marks': q.marks,
                      },
                    )
                    .toList();
                final created = await ref
                    .read(stage2IntegrationRepositoryProvider)
                    .generateMultipleLockedExamVersions(
                      institutionId: widget.institutionId,
                      examId: exam.id,
                      sourceQuestions: sourceMaps,
                      versionCount: versionCount,
                      actorUserId: widget.userId,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
                messenger.showSnackBar(
                  SnackBar(
                    content: Text(
                      'تم توليد وتقفيل ${created.length} نسخة (${created.map((v) => v.versionCode).join(", ")}) كـ Snapshots ثابتة ✓',
                    ),
                  ),
                );
              },
              icon: const Icon(Icons.lock_outline),
              label: const Text('توليد وتقفيل النسخ'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _printGenericSheet(ExamEntity exam) async {
    setState(() => _generatingPdf = true);
    try {
      final questions = exam.answerKeyForVersion('A');
      final pdfBytes = await ref.read(sheetPdfGeneratorProvider).generateBubbleSheetsPdf(
        pages: [
          BubbleSheetPageData(
            institutionName: widget.institutionName,
            institutionLogoBytes: widget.institutionLogoBytes,
            examTitle: exam.title,
            subjectName: exam.subjectName,
            academicUnitName: 'عام',
            examDateIso: exam.examDateIso,
            versionCode: 'A',
            identityMode: SheetIdentityMode.studentIdBubbleGrid,
            questions: questions,
          ),
        ],
        documentTitle: 'SEAS_Sheet_${exam.title}',
      );
      await Printing.layoutPdf(
        name: 'SEAS_${exam.title}_IDGrid.pdf',
        onLayout: (_) async => pdfBytes,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل توليد الورقة: $e')));
      }
    } finally {
      if (mounted) setState(() => _generatingPdf = false);
    }
  }

  Future<AuthSession> _requireCloudSession() async {
    final initial = widget.session;
    if (initial == null || !initial.hasCloudToken) {
      throw StateError('طباعة أوراق QR الرسمية تتطلب تسجيل الدخول السحابي أولاً.');
    }
    return ref.read(supabaseAuthServiceProvider).refreshIfNeeded(initial);
  }

  Future<List<ExamVersionSnapshotEntity>> _ensureLocalLockedVersions(ExamEntity exam) async {
    final stage2 = ref.read(stage2IntegrationRepositoryProvider);
    var versions = await stage2
        .watchExamVersionSnapshots(widget.institutionId, examId: exam.id)
        .first;
    if (versions.isEmpty) {
      final base = exam.answerKeyForVersion('A');
      if (base.isEmpty) throw StateError('لا يوجد مفتاح إجابة صالح لهذا الاختبار.');
      await stage2.generateMultipleLockedExamVersions(
        institutionId: widget.institutionId,
        examId: exam.id,
        sourceQuestions: base
            .map((q) => <String, dynamic>{
                  'question_number': q.questionNumber,
                  'question_type': q.type.wireValue,
                  'correct_answer': q.correctOption,
                  'max_marks': q.marks,
                })
            .toList(),
        versionCount: 4,
        actorUserId: widget.userId,
      );
      versions = await stage2
          .watchExamVersionSnapshots(widget.institutionId, examId: exam.id)
          .first;
    }
    final byCode = <String, ExamVersionSnapshotEntity>{};
    for (final version in versions.where((v) => v.isLocked)) {
      byCode[version.versionCode] = version;
    }
    final sorted = byCode.values.toList()
      ..sort((a, b) => a.versionCode.compareTo(b.versionCode));
    if (sorted.isEmpty || !sorted.any((v) => v.versionCode == 'A')) {
      throw StateError('يجب إنشاء النسخة الأساسية A وقفلها قبل إصدار أوراق الطلاب.');
    }
    return sorted;
  }

  Future<Map<String, dynamic>> _lockServerVersion({
    required AuthSession session,
    required ExamEntity exam,
    required ExamVersionSnapshotEntity localVersion,
  }) async {
    final rawRows = jsonDecode(localVersion.questionsSnapshotJson);
    if (rawRows is! List || rawRows.isEmpty) {
      throw StateError('نسخة ${localVersion.versionCode} المحلية لا تحتوي Snapshot صالحاً.');
    }
    final questions = rawRows.map((raw) {
      final q = Map<String, dynamic>.from(raw as Map);
      return <String, dynamic>{
        'question_type': q['section_type'] ?? q['question_type'] ?? 'MCQ',
        'question_text': q['question_text_snapshot'] ?? q['question_text'] ?? '',
        'correct_answer': q['mapped_correct_option'] ?? q['correct_answer'] ?? q['correct'],
        'max_marks': q['marks'] ?? q['max_marks'],
        'option_label_style': q['option_label_style_snapshot'] ?? q['option_label_style'] ?? '1234',
        'options': q['options_snapshot_json'] ?? q['options'] ?? const <dynamic>[],
      };
    }).toList();

    final response = await ref.read(omrServerWorkflowClientProvider).invoke(
      session: session,
      workflowName: 'exam-lock-version',
      payload: <String, dynamic>{
        'exam_id': exam.id,
        'version_code': localVersion.versionCode,
        'questions': questions,
      },
    );
    final versionId = (response['exam_version_id'] ?? '').toString();
    final remoteQuestions = response['questions'];
    if (versionId.isEmpty || remoteQuestions is! List || remoteQuestions.isEmpty) {
      throw StateError('لم يرجع الخادم نسخة امتحان مقفلة صالحة.');
    }

    final now = DateTime.now().toUtc();
    final db = ref.read(appDatabaseProvider);
    await db.transaction(() async {
      await (db.delete(db.examVersionSnapshots)
            ..where((t) =>
                t.institutionId.equals(widget.institutionId) &
                t.examId.equals(exam.id) &
                t.versionCode.equals(localVersion.versionCode)))
          .go();
      await db.into(db.examVersionSnapshots).insert(
            ExamVersionSnapshotsCompanion.insert(
              id: versionId,
              institutionId: widget.institutionId,
              examId: exam.id,
              versionCode: localVersion.versionCode,
              totalMarks: (response['total_marks'] as num).toDouble(),
              questionsSnapshotJson: jsonEncode(remoteQuestions),
              lockedAt: now,
              createdAt: now,
              isLocked: const Value(true),
              syncStatus: const Value('synced'),
            ),
          );
    });
    return response;
  }

  List<SheetQuestionSpec> _sheetQuestionsFromServerSnapshot(List<dynamic> rows) {
    return rows.map((raw) {
      final row = Map<String, dynamic>.from(raw as Map);
      return SheetQuestionSpec(
        questionNumber: (row['question_order'] as num).toInt(),
        type: OmrQuestionType.fromWire(row['section_type'] as String),
        correctOption: row['mapped_correct_option'] as String,
        marks: (row['marks'] as num).toDouble(),
      );
    }).toList(growable: false);
  }

  Future<void> _cacheIssuedAssignments({
    required String examId,
    required List<dynamic> rows,
    required Map<String, StudentEntity> studentById,
  }) async {
    final db = ref.read(appDatabaseProvider);
    final now = DateTime.now().toUtc();
    await db.transaction(() async {
      for (final raw in rows) {
        final row = Map<String, dynamic>.from(raw as Map);
        final studentId = row['student_id'].toString();
        final student = studentById[studentId];
        if (student == null) throw StateError('تعذر مطابقة التعيين مع سجل الطالب محلياً.');
        final assignmentId = row['assignment_id'].toString();
        final tokenHash = row['token_hash'].toString();
        final tokenId = row['token_id'].toString();
        if (assignmentId.isEmpty || tokenId.isEmpty || !RegExp(r'^[a-f0-9]{64}$').hasMatch(tokenHash)) {
          throw StateError('استجابة إصدار رمز QR غير مكتملة.');
        }
        await db.into(db.omrAssignmentCache).insertOnConflictUpdate(
              OmrAssignmentCacheCompanion.insert(
                id: assignmentId,
                institutionId: widget.institutionId,
                examId: examId,
                examVersionId: row['exam_version_id'].toString(),
                versionCode: row['version_code'].toString(),
                studentId: student.id,
                studentName: student.fullName,
                academicNumber: student.academicNumber,
                classSection: Value(student.classSection),
                attemptNumber: Value((row['attempt_number'] as num).toInt()),
                tokenId: tokenId,
                tokenHash: tokenHash,
                tokenRevision: Value((row['token_revision'] as num).toInt()),
                tokenExpiresAt: DateTime.parse(row['token_expires_at'].toString()).toUtc(),
                assignmentStatus: const Value('printed'),
                createdAt: now,
                updatedAt: now,
              ),
            );
      }
    });
  }

  Future<void> _printBatchQrSheets(ExamEntity exam) async {
    setState(() => _generatingPdf = true);
    try {
      final session = await _requireCloudSession();
      final syncReport = await ref.read(syncControllerProvider.notifier).runSyncNow();
      if (syncReport.hasErrors) {
        throw StateError('تعذرت مزامنة الاختبار والطلاب قبل إصدار التعيينات: ${syncReport.errorMessage}');
      }

      final studentRepo = ref.read(studentRepositoryProvider);
      final students = (await studentRepo.watchStudents(widget.institutionId).first)
          .where((student) =>
              student.deletedAtUtc == null &&
              student.enrollmentStatus == 'active' &&
              (exam.academicUnitId == null || student.academicUnitId == exam.academicUnitId))
          .toList();
      if (students.isEmpty) {
        throw StateError('لا يوجد طلاب نشطون ضمن نطاق هذا الاختبار لإصدار أوراق لهم.');
      }
      final notSynced = students.where((student) => student.syncStatus != 'synced').length;
      if (notSynced > 0) {
        throw StateError('هناك $notSynced طالباً لم تتم مزامنته بعد. لن نطبع أوراقاً بلا تعيينات خادمية.');
      }

      final localVersions = await _ensureLocalLockedVersions(exam);
      final serverVersions = <Map<String, dynamic>>[];
      for (final localVersion in localVersions) {
        serverVersions.add(await _lockServerVersion(
          session: session,
          exam: exam,
          localVersion: localVersion,
        ));
      }

      // Assign each student to exactly one locked version for this attempt.
      final groups = List<List<StudentEntity>>.generate(serverVersions.length, (_) => <StudentEntity>[]);
      for (var i = 0; i < students.length; i++) {
        groups[i % groups.length].add(students[i]);
      }

      final pages = <BubbleSheetPageData>[];
      for (var versionIndex = 0; versionIndex < serverVersions.length; versionIndex++) {
        final serverVersion = serverVersions[versionIndex];
        final versionId = serverVersion['exam_version_id'].toString();
        final versionCode = serverVersion['version_code'].toString();
        final sheetQuestions = _sheetQuestionsFromServerSnapshot(
          serverVersion['questions'] as List<dynamic>,
        );
        for (var offset = 0; offset < groups[versionIndex].length; offset += 500) {
          final chunk = groups[versionIndex].skip(offset).take(500).toList();
          if (chunk.isEmpty) continue;
          final issued = await ref.read(omrServerWorkflowClientProvider).invoke(
            session: session,
            workflowName: 'exam-issue-assignment-tokens',
            payload: <String, dynamic>{
              'exam_id': exam.id,
              'exam_version_id': versionId,
              'attempt_number': 1,
              'student_ids': chunk.map((s) => s.id).toList(),
            },
          );
          final assignments = issued['assignments'];
          if (assignments is! List || assignments.length != chunk.length) {
            throw StateError('لم يصدر الخادم تعييناً ورمزاً لكل طالب في الدفعة.');
          }
          final byStudent = <String, StudentEntity>{for (final student in chunk) student.id: student};
          await _cacheIssuedAssignments(
            examId: exam.id,
            rows: assignments,
            studentById: byStudent,
          );

          for (final raw in assignments) {
            final assignment = Map<String, dynamic>.from(raw as Map);
            final student = byStudent[assignment['student_id'].toString()];
            if (student == null) throw StateError('تعيين طالب غير موجود في الدفعة الحالية.');
            final rawToken = assignment['raw_token']?.toString() ?? '';
            if (rawToken.length != 64) {
              throw StateError('الخادم لم يُرجع رمز الطباعة المؤقت للطالب.');
            }
            final qrPayload = SecureAssignmentQrPayload.compose(
              assignmentId: assignment['assignment_id'].toString(),
              examVersionId: versionId,
              rawToken: rawToken,
            );
            pages.add(
              BubbleSheetPageData(
                institutionName: widget.institutionName,
                institutionLogoBytes: widget.institutionLogoBytes,
                examTitle: exam.title,
                subjectName: exam.subjectName,
                academicUnitName: student.classSection ?? '-',
                examDateIso: exam.examDateIso,
                versionCode: versionCode,
                identityMode: SheetIdentityMode.qrCode,
                qrPayload: qrPayload,
                studentName: student.fullName,
                studentCode: student.academicNumber,
                questions: sheetQuestions,
              ),
            );
          }
        }
      }

      if (pages.length != students.length) {
        throw StateError('عدد الأوراق المولّدة لا يطابق عدد الطلاب المخصصين.');
      }
      final pdfBytes = await ref.read(sheetPdfGeneratorProvider).generateBubbleSheetsPdf(
            pages: pages,
            documentTitle: 'SEAS_Secure_Assignments_${exam.title}',
          );
      await Printing.layoutPdf(
        name: 'SEAS_${exam.title}_Secure_QR_${pages.length}Sheets.pdf',
        onLayout: (_) async => pdfBytes,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تم تجهيز ${pages.length} ورقة برموز تعيين آمنة ونسخ امتحان مقفلة.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر إصدار أوراق QR الآمنة: ${e.toString().replaceFirst('Bad state: ', '')}')),
        );
      }
    } finally {
      if (mounted) setState(() => _generatingPdf = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(examRepositoryProvider);

    return StreamBuilder<List<ExamEntity>>(
      stream: repo.watchExams(widget.institutionId),
      builder: (context, snapshot) {
        final exams = snapshot.data ?? const <ExamEntity>[];

        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'الاختبارات وأوراق الإجابة (${exams.length})',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: SeasTheme.navyPrimary,
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: () => unawaited(_openCreateExamDialog()),
                    icon: const Icon(Icons.add_circle_outline),
                    label: const Text('إنشاء اختبار جديد'),
                    style: FilledButton.styleFrom(backgroundColor: SeasTheme.navyPrimary),
                  ),
                ],
              ),
              if (_generatingPdf) ...[
                const SizedBox(height: 10),
                const LinearProgressIndicator(),
              ],
              const SizedBox(height: 12),
              Expanded(
                child: exams.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.assignment_outlined, size: 56, color: SeasTheme.tealSecondary),
                            const SizedBox(height: 10),
                            const Text(
                              'لا توجد اختبارات بعد',
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'أنشئ اختبارك الأول وأدخل نموذج الإجابة لتوليد ورقة A4 القياسية أوفلاين.',
                              style: TextStyle(color: Colors.black54),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              onPressed: () => unawaited(_openCreateExamDialog()),
                              icon: const Icon(Icons.add),
                              label: const Text('إنشاء أول اختبار'),
                            ),
                          ],
                        ),
                      )
                    : ListView.separated(
                        itemCount: exams.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, idx) {
                          final exam = exams[idx];
                          return Card(
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              exam.title,
                                              style: const TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.bold,
                                                color: SeasTheme.navyPrimary,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              '${exam.subjectName} • ${exam.questionCount} سؤالاً • '
                                              'الدرجة الكلية: ${exam.totalMarks} • التاريخ: ${exam.examDateIso}',
                                              style: const TextStyle(fontSize: 12.5, color: Colors.black54),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Icon(
                                        exam.syncStatus == 'synced'
                                            ? Icons.cloud_done
                                            : Icons.cloud_upload_outlined,
                                        color: exam.syncStatus == 'synced'
                                            ? SeasTheme.successGreen
                                            : SeasTheme.warningAmber,
                                        size: 20,
                                      ),
                                      IconButton(
                                        icon: const Icon(Icons.delete_outline, color: SeasTheme.dangerRed),
                                        tooltip: 'حذف الاختبار',
                                        onPressed: () => unawaited(repo.softDeleteExam(exam.id)),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  StreamBuilder<List<ExamVersionSnapshotEntity>>(
                                    stream: ref
                                        .watch(stage2IntegrationRepositoryProvider)
                                        .watchExamVersionSnapshots(widget.institutionId, examId: exam.id),
                                    builder: (context, verSnap) {
                                      final versions = verSnap.data ?? const <ExamVersionSnapshotEntity>[];
                                      if (versions.isEmpty) return const SizedBox.shrink();
                                      return Padding(
                                        padding: const EdgeInsets.only(bottom: 8),
                                        child: Wrap(
                                          spacing: 6,
                                          children: [
                                            for (final v in versions)
                                              Chip(
                                                visualDensity: VisualDensity.compact,
                                                avatar: const Icon(Icons.lock, size: 14),
                                                label: Text('نسخة ${v.versionCode} (${v.totalMarks.toStringAsFixed(0)} درجة)'),
                                              ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      FilledButton.icon(
                                        onPressed: () => unawaited(_generateLockedVersionsDialog(exam)),
                                        icon: const Icon(Icons.layers, size: 18),
                                        label: const Text('توليد نسخ مقفلة (A–D)'),
                                      ),
                                      FilledButton.tonalIcon(
                                        onPressed: _generatingPdf ? null : () => unawaited(_printGenericSheet(exam)),
                                        icon: const Icon(Icons.grid_on, size: 18),
                                        label: const Text('طباعة ورقة عامة (ID Grid PDF)'),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: _generatingPdf ? null : () => unawaited(_printBatchQrSheets(exam)),
                                        icon: const Icon(Icons.qr_code_2, size: 18),
                                        label: const Text('طباعة دفعة QR للطلاب (PDF)'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}
