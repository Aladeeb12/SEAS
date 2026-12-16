import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../../core/config/institution_terminology.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/qr_payload_signer.dart';
import '../../../../database/repository_providers.dart';
import '../../../omr_grading/presentation/providers/omr_providers.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../domain/entities/exam_entity.dart';

/// Offline-First Exams & Answer Key Manager + Question Bank Import + One-Click A4 OMR PDF Printing.
class ExamsScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String institutionName;
  final Uint8List? institutionLogoBytes;
  final String userId;
  final InstitutionTerminology terminology;

  const ExamsScreen({
    super.key,
    required this.institutionId,
    required this.institutionName,
    this.institutionLogoBytes,
    required this.userId,
    this.terminology = const InstitutionTerminology(InstitutionCategory.school),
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
                    decoration: InputDecoration(labelText: widget.terminology.subjectLabelAr),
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
                    segments: [
                      ButtonSegment<SheetIdentityMode>(
                        value: SheetIdentityMode.studentIdBubbleGrid,
                        label: Text('شبكة ${widget.terminology.idNumberLabelAr}'),
                        icon: const Icon(Icons.grid_on),
                      ),
                      const ButtonSegment<SheetIdentityMode>(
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

  Future<void> _printBatchQrSheets(ExamEntity exam) async {
    setState(() => _generatingPdf = true);
    try {
      final students = await ref.read(studentRepositoryProvider).watchStudents(widget.institutionId).first;
      final questions = exam.answerKeyForVersion('A');
      final pages = students.isEmpty
          ? [
              BubbleSheetPageData(
                institutionName: widget.institutionName,
                institutionLogoBytes: widget.institutionLogoBytes,
                examTitle: exam.title,
                subjectName: exam.subjectName,
                academicUnitName: 'نموذج تجريبي',
                examDateIso: exam.examDateIso,
                versionCode: 'A',
                identityMode: SheetIdentityMode.qrCode,
                qrPayload: QrPayloadSigner.signV3(
                  examId: exam.id,
                  versionCode: 'A',
                  studentCode: '000001',
                ),
                studentName: 'نموذج اختبار تجريبي',
                studentCode: '000001',
                questions: questions,
              ),
            ]
          : students
              .map(
                (st) => BubbleSheetPageData(
                  institutionName: widget.institutionName,
                  institutionLogoBytes: widget.institutionLogoBytes,
                  examTitle: exam.title,
                  subjectName: exam.subjectName,
                  academicUnitName: st.classSection ?? '-',
                  examDateIso: exam.examDateIso,
                  versionCode: 'A',
                  identityMode: SheetIdentityMode.qrCode,
                  qrPayload: QrPayloadSigner.signV3(
                    examId: exam.id,
                    versionCode: 'A',
                    studentCode: st.academicNumber,
                  ),
                  studentName: st.fullName,
                  studentCode: st.academicNumber,
                  questions: questions,
                ),
              )
              .toList();

      final pdfBytes = await ref.read(sheetPdfGeneratorProvider).generateBubbleSheetsPdf(
            pages: pages,
            documentTitle: 'SEAS_QR_Batch_${exam.title}',
          );
      await Printing.layoutPdf(
        name: 'SEAS_${exam.title}_QR_${pages.length}Sheets.pdf',
        onLayout: (_) async => pdfBytes,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل توليد دفعة QR: $e')));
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
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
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
