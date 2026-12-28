import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/qr_payload_signer.dart';
import '../../../../core/utils/user_friendly_errors.dart';
import '../../../../database/repository_providers.dart';
import '../../../omr_grading/presentation/providers/omr_providers.dart';
import '../../../question_bank/presentation/screens/question_bank_screen.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';
import '../../domain/entities/exam_entity.dart';
import '../../domain/entities/exam_section_builder.dart';

/// Flexible Exams, Sections & Answer Key Manager:
/// - Custom sections (فقرات): any number of sections, any count (1..50 total), and custom marks per section (0.5, 1, 1.5, 2, ...).
/// - Per-question answer key & individual mark override for every question.
/// - Exam Date Picker, Edit Existing Exam, Teacher/Subject-Scoped Question Bank Import,
///   Locked Multi-Version (`A–D`) Generation, and Multi-Version A4 OMR PDF Printing.
class ExamsScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String institutionName;
  final Uint8List? institutionLogoBytes;
  final String userId;
  final bool canManageAllExams;
  final bool includeQuestionBankTab;
  final bool canViewAllQuestionBanks;
  final int initialTabIndex;

  const ExamsScreen({
    super.key,
    required this.institutionId,
    required this.institutionName,
    this.institutionLogoBytes,
    required this.userId,
    this.canManageAllExams = false,
    this.includeQuestionBankTab = false,
    this.canViewAllQuestionBanks = false,
    this.initialTabIndex = 0,
  });

  @override
  ConsumerState<ExamsScreen> createState() => _ExamsScreenState();
}

class _ExamsScreenState extends ConsumerState<ExamsScreen> with TickerProviderStateMixin {
  final TextEditingController _searchCtrl = TextEditingController();
  TabController? _hubTabCtrl;
  String _searchQuery = '';
  String _selectedSubjectFilter = 'الكل';
  bool _generatingPdf = false;

  @override
  void initState() {
    super.initState();
    if (widget.includeQuestionBankTab) {
      _hubTabCtrl = TabController(
        length: 2,
        vsync: this,
        initialIndex: widget.initialTabIndex.clamp(0, 1),
      );
    }
  }

  @override
  void didUpdateWidget(covariant ExamsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.includeQuestionBankTab && _hubTabCtrl != null && oldWidget.initialTabIndex != widget.initialTabIndex) {
      _hubTabCtrl!.animateTo(widget.initialTabIndex.clamp(0, 1));
    }
  }

  @override
  void dispose() {
    _hubTabCtrl?.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openCreateOrEditExamDialog({
    ExamEntity? existing,
    String? presetTitle,
    String? presetSubjectName,
    String? presetAcademicUnitId,
    String? presetGroupTopic,
  }) async {
    final s = SeasStrings.of(context);
    final instRepo = ref.read(institutionalRepositoryProvider);
    final s2Repo = ref.read(stage2IntegrationRepositoryProvider);

    final allSubjects = await instRepo.watchSubjects(widget.institutionId).first;
    final allUnits = await instRepo.watchAcademicUnits(widget.institutionId).first;
    final profiles = await s2Repo.watchTeacherProfiles(widget.institutionId).first;
    final allAssigns = await instRepo.watchTeacherAssignments(widget.institutionId).first;

    final myIds = <String>{widget.userId};
    for (final tp in profiles) {
      if (tp.userId == widget.userId || tp.id == widget.userId) {
        myIds.add(tp.id);
        if (tp.userId != null) myIds.add(tp.userId!);
      }
    }
    final myAssigns = allAssigns.where((a) => a.isActive && myIds.contains(a.teacherId)).toList();
    final mySubjectIds = myAssigns.map((a) => a.subjectId).toSet();
    final myUnitIds = myAssigns.map((a) => a.academicUnitId).toSet();

    // STRICT TEACHER ISOLATION: Teachers can ONLY create exams for subjects assigned to them!
    final allowedSubjects = widget.canManageAllExams
        ? allSubjects
        : allSubjects.where((sb) => mySubjectIds.contains(sb.id)).toList();
    final allowedUnits = widget.canManageAllExams
        ? allUnits.where((u) => u.unitLevel != 'stage').toList()
        : allUnits.where((u) => myUnitIds.contains(u.id)).toList();

    if (!widget.canManageAllExams && allowedSubjects.isEmpty && existing == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.t(
              'لم يتم تكليفك بمادة دراسية بعد — تواصل مع إدارة المدرسة لتحديد موادك وصفوفك.',
              'No subjects assigned to you yet — please contact school administration.',
            )),
          ),
        );
      }
      return;
    }

    final bankItems = await ref
        .read(questionBankRepositoryProvider)
        .watchQuestions(
          widget.institutionId,
          createdByIds: widget.canManageAllExams ? null : myIds,
          allowedSubjectNames: widget.canManageAllExams
              ? null
              : allowedSubjects.map((sb) => sb.name).toSet(),
        )
        .first;
    if (!mounted) return;

    final subjectNames = allowedSubjects.map((sb) => sb.name).toSet().toList();
    String? selectedSubjectName = existing?.subjectName ?? presetSubjectName;
    if (selectedSubjectName == null && subjectNames.isNotEmpty) {
      selectedSubjectName = subjectNames.first;
    } else if (selectedSubjectName != null &&
        subjectNames.isNotEmpty &&
        !subjectNames.contains(selectedSubjectName)) {
      subjectNames.insert(0, selectedSubjectName);
    }

    final titleCtrl = TextEditingController(
      text: existing?.title ?? presetTitle ?? s.t('الاختبار النصفي', 'Midterm Exam'),
    );
    final subjectCtrl = TextEditingController(
      text: selectedSubjectName ?? s.t('الرياضيات', 'Mathematics'),
    );
    final dateCtrl = TextEditingController(
      text: existing?.examDateIso ?? DateTime.now().toIso8601String().substring(0, 10),
    );
    final importCountCtrl = TextEditingController(text: '20');

    String? selectedUnitId = existing?.academicUnitId ?? presetAcademicUnitId;
    var identityMode = existing?.defaultIdentityMode ?? SheetIdentityMode.studentIdBubbleGrid;

    // If launched directly from a Period Question Bank group, pre-load matching bank questions!
    final presetMatchedBank = (existing == null && presetGroupTopic != null && presetGroupTopic.trim().isNotEmpty)
        ? bankItems
            .where((q) => (q.topic?.trim() ?? '') == presetGroupTopic.trim())
            .take(50)
            .toList()
        : bankItems.take(0).toList();

    final initialBuilt = existing != null
        ? ExamSectionBuilder.fromExistingSpecs(existing.answerKeyForVersion('A'))
        : (presetMatchedBank.isNotEmpty
            ? ExamSectionBuilder.fromExistingSpecs([
                for (var i = 0; i < presetMatchedBank.length; i++)
                  SheetQuestionSpec(
                    questionNumber: i + 1,
                    type: presetMatchedBank[i].questionType,
                    correctOption: presetMatchedBank[i].correctOption,
                    marks: presetMatchedBank[i].marks,
                  ),
              ])
            : (
                sections: ExamSectionBuilder.defaultSections(),
                rows: ExamSectionBuilder.synchronizeRows(
                  sections: ExamSectionBuilder.defaultSections(),
                  previousRows: const <ExamQuestionRowDraft>[],
                ),
              ));
    var sections = List<ExamSectionDraft>.from(initialBuilt.sections);
    var rows = List<ExamQuestionRowDraft>.from(initialBuilt.rows);
    String? bankImportNotice = presetMatchedBank.isNotEmpty
        ? s.t(
            'تم تحميل ${presetMatchedBank.length} سؤالاً تلقائياً من بنك «$presetGroupTopic» ✓',
            'Auto-loaded ${presetMatchedBank.length} question(s) from "$presetGroupTopic" ✓',
          )
        : null;

    String fmtNum(double v) => v == v.roundToDouble() ? '${v.toInt()}' : '$v';

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final totalQ = rows.length;
          final totalMarks = ExamSectionBuilder.computeTotalMarks(rows);
          final matchingBank = bankItems.where((q) {
            final subj = subjectCtrl.text.trim().toLowerCase();
            return subj.isEmpty || q.subjectName.trim().toLowerCase() == subj;
          }).toList();

          void syncFromSections() {
            rows = ExamSectionBuilder.synchronizeRows(
              sections: sections,
              previousRows: rows,
            );
          }

          return AlertDialog(
            title: Text(existing == null
                ? s.t('إنشاء اختبار مخصّص ومفتاح الإجابة', 'Create Custom Exam & Answer Key')
                : s.t('تعديل الاختبار ومفتاح الإجابة', 'Edit Exam & Answer Key')),
            content: SizedBox(
              width: 640,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Live Summary Pill
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: SeasTheme.navyPrimary.withAlpha(18),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            s.t('إجمالي الأسئلة: $totalQ / 50', 'Total Questions: $totalQ / 50'),
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                          Text(
                            s.t('الدرجة الكلية: ${fmtNum(totalMarks)} درجة', 'Total Marks: ${fmtNum(totalMarks)}'),
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                              color: SeasTheme.tealSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: titleCtrl,
                            decoration: InputDecoration(labelText: s.t('عنوان الاختبار *', 'Exam Title *')),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: dateCtrl,
                            readOnly: true,
                            decoration: InputDecoration(
                              labelText: s.t('تاريخ الاختبار', 'Exam Date'),
                              suffixIcon: const Icon(Icons.calendar_today_outlined, size: 17),
                            ),
                            onTap: () async {
                              final initial = DateTime.tryParse(dateCtrl.text) ?? DateTime.now();
                              final picked = await showDatePicker(
                                context: ctx,
                                initialDate: initial,
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2040),
                              );
                              if (picked != null) {
                                setDlg(() => dateCtrl.text = picked.toIso8601String().substring(0, 10));
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: subjectNames.isNotEmpty
                              ? DropdownButtonFormField<String>(
                                  isExpanded: true,
                                  value: selectedSubjectName,
                                  decoration: InputDecoration(labelText: s.t('المادة الدراسية *', 'Subject *')),
                                  items: [
                                    for (final name in subjectNames)
                                      DropdownMenuItem<String>(value: name, child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis)),
                                  ],
                                  onChanged: (v) {
                                    if (v != null) {
                                      setDlg(() {
                                        selectedSubjectName = v;
                                        subjectCtrl.text = v;
                                      });
                                    }
                                  },
                                )
                              : TextField(
                                  controller: subjectCtrl,
                                  decoration: InputDecoration(labelText: s.t('المادة الدراسية *', 'Subject *')),
                                ),
                        ),
                        if (allowedUnits.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Expanded(
                            child: DropdownButtonFormField<String?>(
                              isExpanded: true,
                              value: allowedUnits.any((u) => u.id == selectedUnitId) ? selectedUnitId : null,
                              decoration: InputDecoration(labelText: s.t('الصف / الشعبة', 'Class / Section')),
                              items: [
                                DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text(s.t('عام', 'General'), maxLines: 1, overflow: TextOverflow.ellipsis),
                                ),
                                for (final u in allowedUnits)
                                  DropdownMenuItem<String?>(value: u.id, child: Text(u.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
                              ],
                              onChanged: (v) => setDlg(() => selectedUnitId = v),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<SheetIdentityMode>(
                      segments: [
                        ButtonSegment<SheetIdentityMode>(
                          value: SheetIdentityMode.studentIdBubbleGrid,
                          label: Text(s.t('شبكة الرقم الأكاديمي', 'Student ID Grid')),
                          icon: const Icon(Icons.grid_on),
                        ),
                        ButtonSegment<SheetIdentityMode>(
                          value: SheetIdentityMode.qrCode,
                          label: Text(s.t('رمز QR مخصص', 'Personalized QR')),
                          icon: const Icon(Icons.qr_code_2),
                        ),
                      ],
                      selected: <SheetIdentityMode>{identityMode},
                      onSelectionChanged: (sel) => setDlg(() => identityMode = sel.first),
                    ),

                    // Scoped Smart Question Bank Import
                    if (matchingBank.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: SeasTheme.tealSecondary.withAlpha(20),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: SeasTheme.tealSecondary.withAlpha(70)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                bankImportNotice ??
                                    s.t(
                                      'لديك ${matchingBank.length} سؤالاً في بنك أسئلتك لهذه المادة:',
                                      '${matchingBank.length} question(s) in your bank for this subject:',
                                    ),
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                              ),
                            ),
                            SizedBox(
                              width: 70,
                              child: TextField(
                                controller: importCountCtrl,
                                keyboardType: TextInputType.number,
                                decoration: InputDecoration(
                                  isDense: true,
                                  labelText: s.t('العدد', 'Count'),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.tonalIcon(
                              onPressed: () {
                                final wanted = (int.tryParse(importCountCtrl.text.trim()) ?? 20).clamp(1, 50);
                                final picked = matchingBank.take(wanted).toList();
                                final specs = List<SheetQuestionSpec>.generate(
                                  picked.length,
                                  (i) => picked[i].toSheetQuestionSpec(i + 1),
                                );
                                final rebuilt = ExamSectionBuilder.fromExistingSpecs(specs);
                                setDlg(() {
                                  sections = List<ExamSectionDraft>.from(rebuilt.sections);
                                  rows = List<ExamQuestionRowDraft>.from(rebuilt.rows);
                                  bankImportNotice = s.t(
                                    'تم سحب ${rows.length} سؤالاً بدرجاتها من بنك أسئلتك ✓ (يمكنك التعديل أدناه)',
                                    'Imported ${rows.length} question(s) with marks ✓',
                                  );
                                });
                              },
                              icon: const Icon(Icons.auto_awesome, size: 16),
                              label: Text(s.t('سحب من البنك', 'Pull')),
                            ),
                          ],
                        ),
                      ),
                    ],

                    // Flexible Sections Builder ("فقرات الاختبار")
                    const Divider(height: 22),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            s.t('فقرات الاختبار (خصّص عدد الأسئلة والدرجة لكل فقرة):',
                                'Exam Sections (Custom count & marks per section):'),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton.icon(
                          onPressed: totalQ >= ExamSectionBuilder.maxOmrQuestions
                              ? null
                              : () {
                                  setDlg(() {
                                    final rem = ExamSectionBuilder.maxOmrQuestions - totalQ;
                                    sections.add(
                                      ExamSectionDraft(
                                        title: 'الفقرة ${sections.length + 1}',
                                        type: OmrQuestionType.mcq,
                                        questionCount: rem >= 5 ? 5 : rem,
                                        marksPerQuestion: 1.0,
                                      ),
                                    );
                                    syncFromSections();
                                  });
                                },
                          icon: const Icon(Icons.add_circle_outline, size: 18),
                          label: Text(s.t('إضافة فقرة', 'Add Section')),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    for (var sIdx = 0; sIdx < sections.length; sIdx++)
                      Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Chip(
                                visualDensity: VisualDensity.compact,
                                label: Text(
                                  s.t('الفقرة ${sIdx + 1}', 'Sec ${sIdx + 1}'),
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                                ),
                              ),
                              DropdownButton<OmrQuestionType>(
                                value: sections[sIdx].type,
                                underline: const SizedBox.shrink(),
                                items: [
                                  DropdownMenuItem<OmrQuestionType>(
                                    value: OmrQuestionType.trueFalse,
                                    child: Text(s.t('صح / خطأ', 'True / False'), maxLines: 1, overflow: TextOverflow.ellipsis),
                                  ),
                                  DropdownMenuItem<OmrQuestionType>(
                                    value: OmrQuestionType.mcq,
                                    child: Text(s.t('اختيار متعدد', 'MCQ (4)'), maxLines: 1, overflow: TextOverflow.ellipsis),
                                  ),
                                ],
                                onChanged: (v) {
                                  if (v == null) return;
                                  setDlg(() {
                                    sections[sIdx] = sections[sIdx].copyWith(type: v);
                                    syncFromSections();
                                  });
                                },
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(s.t('الأسئلة:', 'Qty:'), style: const TextStyle(fontSize: 12)),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(Icons.remove_circle_outline, size: 18),
                                    onPressed: sections[sIdx].questionCount <= 1
                                        ? null
                                        : () => setDlg(() {
                                              sections[sIdx] = sections[sIdx].copyWith(
                                                questionCount: sections[sIdx].questionCount - 1,
                                              );
                                              syncFromSections();
                                            }),
                                  ),
                                  Text(
                                    '${sections[sIdx].questionCount}',
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(Icons.add_circle_outline, size: 18),
                                    onPressed: totalQ >= ExamSectionBuilder.maxOmrQuestions
                                        ? null
                                        : () => setDlg(() {
                                              sections[sIdx] = sections[sIdx].copyWith(
                                                questionCount: sections[sIdx].questionCount + 1,
                                              );
                                              syncFromSections();
                                            }),
                                  ),
                                ],
                              ),
                              SizedBox(
                                width: 112,
                                child: TextFormField(
                                  key: ValueKey<String>('sec_mark_$sIdx'),
                                  initialValue: fmtNum(sections[sIdx].marksPerQuestion),
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                  decoration: InputDecoration(
                                    isDense: true,
                                    labelText: s.t('درجة السؤال', 'Mark/Q'),
                                  ),
                                  onChanged: (val) {
                                    final parsed = double.tryParse(val.trim());
                                    if (parsed != null && parsed > 0) {
                                      setDlg(() {
                                        sections[sIdx] = sections[sIdx].copyWith(marksPerQuestion: parsed);
                                        syncFromSections();
                                      });
                                    }
                                  },
                                ),
                              ),
                              Text(
                                '= ${fmtNum(sections[sIdx].questionCount * sections[sIdx].marksPerQuestion)}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                  color: SeasTheme.tealSecondary,
                                ),
                              ),
                              if (sections.length > 1)
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  tooltip: s.t('حذف الفقرة', 'Remove Section'),
                                  icon: const Icon(Icons.delete_outline, size: 18, color: SeasTheme.dangerRed),
                                  onPressed: () => setDlg(() {
                                    sections.removeAt(sIdx);
                                    syncFromSections();
                                  }),
                                ),
                            ],
                          ),
                        ),
                      ),

                    // Per-Question Answer Key & Individual Mark Override
                    const Divider(height: 20),
                    Text(
                      s.t(
                        'مفتاح الإجابة ودرجة كل سؤال (يمكنك تعديل درجة أي سؤال بشكل مستقل):',
                        'Answer Key & Per-Question Marks (editable per question):',
                      ),
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                    const SizedBox(height: 8),
                    for (var i = 0; i < rows.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 72,
                              child: Text(
                                'س ${(i + 1).toString().padLeft(2, '0')} (ف${rows[i].sectionIndex + 1})',
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                              ),
                            ),
                            Expanded(
                              child: Wrap(
                                spacing: 5,
                                children: [
                                  for (final opt in (rows[i].type == OmrQuestionType.trueFalse
                                      ? const [('T', 'ص'), ('F', 'خ')]
                                      : const [('1', '1'), ('2', '2'), ('3', '3'), ('4', '4')]))
                                    ChoiceChip(
                                      visualDensity: VisualDensity.compact,
                                      label: Text(opt.$2),
                                      selected: rows[i].correctOption == opt.$1,
                                      onSelected: (_) => setDlg(() {
                                        rows[i] = rows[i].copyWith(correctOption: opt.$1);
                                      }),
                                    ),
                                ],
                              ),
                            ),
                            SizedBox(
                              width: 78,
                              child: TextFormField(
                                key: ValueKey<String>(
                                  'q_mark_${rows[i].sectionIndex}_${rows[i].indexInSection}_${rows[i].hasCustomMark ? "custom" : sections[rows[i].sectionIndex].marksPerQuestion}',
                                ),
                                initialValue: fmtNum(rows[i].marks),
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: InputDecoration(
                                  isDense: true,
                                  labelText: s.t('درجة', 'Pts'),
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                ),
                                onChanged: (val) {
                                  final parsed = double.tryParse(val.trim());
                                  if (parsed != null && parsed > 0) {
                                    setDlg(() {
                                      rows[i] = rows[i].copyWith(marks: parsed, hasCustomMark: true);
                                    });
                                  }
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(s.cancel),
              ),
              FilledButton(
                onPressed: rows.isEmpty
                    ? null
                    : () async {
                        if (titleCtrl.text.trim().isEmpty || subjectCtrl.text.trim().isEmpty) return;
                        final keySpecs = ExamSectionBuilder.toSheetQuestionSpecs(rows);
                        // Preserve existing non-A versions (B/C/D) instead of wiping them on edit!
                        final mergedVersions = <String, List<SheetQuestionSpec>>{
                          if (existing != null) ...existing.answerKeysByVersion,
                          'A': keySpecs,
                        };
                        try {
                          await ref.read(examRepositoryProvider).upsertExam(
                                id: existing?.id,
                                institutionId: widget.institutionId,
                                academicUnitId: selectedUnitId,
                                createdBy: existing?.createdBy ?? widget.userId,
                                title: titleCtrl.text.trim(),
                                subjectName: subjectCtrl.text.trim(),
                                examDateIso: dateCtrl.text.trim().isEmpty
                                    ? DateTime.now().toIso8601String().substring(0, 10)
                                    : dateCtrl.text.trim(),
                                answerKeysByVersion: mergedVersions,
                                defaultIdentityMode: identityMode,
                              );
                          if (ctx.mounted) Navigator.of(ctx).pop(true);
                        } catch (e) {
                          if (ctx.mounted) {
                            ScaffoldMessenger.of(ctx).showSnackBar(
                              SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
                            );
                          }
                        }
                      },
                child: Text(s.t('حفظ الاختبار', 'Save Exam')),
              ),
            ],
          );
        },
      ),
    );

    titleCtrl.dispose();
    subjectCtrl.dispose();
    dateCtrl.dispose();
    importCountCtrl.dispose();

    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t('تم حفظ الاختبار ومفتاح الإجابة بنجاح ✓', 'Exam & answer key saved ✓')),
        ),
      );
    }
  }

  Future<void> _generateLockedVersionsDialog(ExamEntity exam) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    var versionCount = 2;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text('${s.t("توليد وتقفيل نماذج اختبار متعددة", "Generate Locked Exam Forms")} — ${exam.title}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                s.t(
                  'سيتم تثبيت ترتيب الأسئلة ودرجاتها ومفتاح إجابة كل نموذج كنسخة معتمدة لا تتأثر بأي تعديل لاحق.',
                  'Locks question order, marks, and answer key for each exam form.',
                ),
                style: const TextStyle(fontSize: 12.5),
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
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton.icon(
              onPressed: () async {
                try {
                  final baseKey = exam.answerKeyForVersion('A');
                  // Match subject questions from Question Bank when present so server-side
                  // `exam-create-version` receives authentic source_question_ids!
                  final bankItems = await ref
                      .read(questionBankRepositoryProvider)
                      .watchQuestions(
                        widget.institutionId,
                        allowedSubjectNames: <String>{exam.subjectName},
                      )
                      .first;
                  final sourceMaps = List<Map<String, dynamic>>.generate(baseKey.length, (i) {
                    final q = baseKey[i];
                    final bankMatch = i < bankItems.length ? bankItems[i] : null;
                    return <String, dynamic>{
                      if (bankMatch != null) 'source_question_id': bankMatch.id,
                      'question_number': q.questionNumber,
                      'canonical_question_number': q.questionNumber,
                      'question_type': q.type == OmrQuestionType.trueFalse ? 'TRUE_FALSE' : 'MCQ',
                      if (bankMatch != null) 'question_text': bankMatch.questionText,
                      'correct_answer': q.correctOption,
                      'max_marks': q.marks,
                    };
                  });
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
                        s.t(
                          'تم توليد وتثبيت ${created.length} نماذج (${created.map((v) => v.versionCode).join(", ")}) بنجاح ✓',
                          'Locked ${created.length} form(s) (${created.map((v) => v.versionCode).join(", ")}) ✓',
                        ),
                      ),
                    ),
                  );
                } catch (e) {
                  if (ctx.mounted) Navigator.of(ctx).pop();
                  messenger.showSnackBar(
                    SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
                  );
                }
              },
              icon: const Icon(Icons.lock_outline),
              label: Text(s.t('توليد وتثبيت النماذج', 'Generate & Lock Forms')),
            ),
          ],
        ),
      ),
    );
  }

  Future<Map<String, List<SheetQuestionSpec>>> _loadVersionKeys(ExamEntity exam) async {
    final map = <String, List<SheetQuestionSpec>>{
      for (final e in exam.answerKeysByVersion.entries) e.key.trim().toUpperCase(): e.value,
    };
    final locked = await ref
        .read(stage2IntegrationRepositoryProvider)
        .watchExamVersionSnapshots(widget.institutionId, examId: exam.id)
        .first;
    for (final snap in locked) {
      final specs = snap.toSheetQuestionSpecs();
      if (specs.isNotEmpty) {
        map[snap.versionCode.trim().toUpperCase()] = specs;
      }
    }
    if (map.isEmpty) {
      map['A'] = exam.answerKeyForVersion('A');
    }
    return map;
  }

  Future<void> _printGenericSheet(ExamEntity exam) async {
    setState(() => _generatingPdf = true);
    try {
      final versionKeys = await _loadVersionKeys(exam);
      final sortedCodes = versionKeys.keys.toList()..sort();
      final pages = <BubbleSheetPageData>[
        for (final verCode in sortedCodes)
          BubbleSheetPageData(
            institutionName: widget.institutionName,
            institutionLogoBytes: widget.institutionLogoBytes,
            examTitle: exam.title,
            subjectName: exam.subjectName,
            academicUnitName: 'عام',
            examDateIso: exam.examDateIso,
            versionCode: verCode,
            identityMode: SheetIdentityMode.studentIdBubbleGrid,
            questions: versionKeys[verCode]!,
          ),
      ];
      final safeTitle = exam.title.replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), '_');
      final pdfBytes = await ref.read(sheetPdfGeneratorProvider).generateBubbleSheetsPdf(
        pages: pages,
        documentTitle: 'SEAS_Sheet_$safeTitle',
      );
      await Printing.layoutPdf(
        name: 'SEAS_${safeTitle}_Forms_${sortedCodes.join("")}.pdf',
        onLayout: (_) async => pdfBytes,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, SeasStrings.of(context)))),
        );
      }
    } finally {
      if (mounted) setState(() => _generatingPdf = false);
    }
  }

  Future<void> _printBatchQrSheets(ExamEntity exam) async {
    setState(() => _generatingPdf = true);
    try {
      // Strictly active students only (exclude archived/graduated) and scoped to exam's class/section when set!
      final activeStudents = await ref
          .read(studentRepositoryProvider)
          .watchStudents(widget.institutionId, includeArchived: false)
          .first;
      final students = (exam.academicUnitId != null && exam.academicUnitId!.isNotEmpty)
          ? activeStudents.where((st) => st.academicUnitId == exam.academicUnitId).toList()
          : activeStudents;
      final versionKeys = await _loadVersionKeys(exam);
      final sortedCodes = versionKeys.keys.toList()..sort();

      final pages = students.isEmpty
          ? <BubbleSheetPageData>[
              for (final verCode in sortedCodes)
                BubbleSheetPageData(
                  institutionName: widget.institutionName,
                  institutionLogoBytes: widget.institutionLogoBytes,
                  examTitle: exam.title,
                  subjectName: exam.subjectName,
                  academicUnitName: 'نموذج عام',
                  examDateIso: exam.examDateIso,
                  versionCode: verCode,
                  identityMode: SheetIdentityMode.qrCode,
                  qrPayload: QrPayloadSigner.signV3(
                    examId: exam.id,
                    versionCode: verCode,
                    studentCode: '000001',
                  ),
                  studentName: 'نموذج اختبار ($verCode)',
                  studentCode: '000001',
                  questions: versionKeys[verCode]!,
                ),
            ]
          : List<BubbleSheetPageData>.generate(students.length, (idx) {
              final st = students[idx];
              final verCode = sortedCodes[idx % sortedCodes.length];
              return BubbleSheetPageData(
                institutionName: widget.institutionName,
                institutionLogoBytes: widget.institutionLogoBytes,
                examTitle: exam.title,
                subjectName: exam.subjectName,
                academicUnitName: st.classSection ?? '-',
                examDateIso: exam.examDateIso,
                versionCode: verCode,
                identityMode: SheetIdentityMode.qrCode,
                qrPayload: QrPayloadSigner.signV3(
                  examId: exam.id,
                  versionCode: verCode,
                  studentCode: st.academicNumber,
                ),
                studentName: st.fullName,
                studentCode: st.academicNumber,
                questions: versionKeys[verCode]!,
              );
            });

      final safeTitle = exam.title.replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), '_');
      final pdfBytes = await ref.read(sheetPdfGeneratorProvider).generateBubbleSheetsPdf(
            pages: pages,
            documentTitle: 'SEAS_QR_Batch_$safeTitle',
          );
      await Printing.layoutPdf(
        name: 'SEAS_${safeTitle}_QR_${pages.length}Sheets.pdf',
        onLayout: (_) async => pdfBytes,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, SeasStrings.of(context)))),
        );
      }
    } finally {
      if (mounted) setState(() => _generatingPdf = false);
    }
  }

  Future<void> _confirmDeleteExam(ExamEntity exam) async {
    final s = SeasStrings.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('تأكيد حذف الاختبار', 'Confirm Delete Exam')),
        content: Text(
          s.t(
            'هل أنت متأكد من حذف اختبار «${exam.title}»؟',
            'Are you sure you want to delete "${exam.title}"?',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(s.cancel)),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SeasTheme.dangerRed),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(s.t('حذف', 'Delete')),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(examRepositoryProvider).softDeleteExam(exam.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);

    if (!widget.includeQuestionBankTab || _hubTabCtrl == null) {
      return _buildExamsListTab(context, s);
    }

    return Column(
      children: [
        Material(
          color: tokens.cardSurface,
          child: TabBar(
            controller: _hubTabCtrl,
            tabs: [
              Tab(
                icon: const Icon(Icons.assignment_outlined),
                text: s.t('الاختبارات والنماذج', 'Examinations & Forms'),
              ),
              Tab(
                icon: const Icon(Icons.quiz_outlined),
                text: s.t('بنوك الأسئلة (حسب المادة والفترة)', 'Question Banks (By Subject & Cycle)'),
              ),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _hubTabCtrl,
            children: [
              _buildExamsListTab(context, s),
              QuestionBankScreen(
                institutionId: widget.institutionId,
                userId: widget.userId,
                canViewAllTeachers: widget.canViewAllQuestionBanks,
                onCreateExamFromBank: ({
                  required String title,
                  required String subjectName,
                  String? academicUnitId,
                  String? groupTopic,
                }) {
                  _hubTabCtrl?.animateTo(0);
                  unawaited(
                    _openCreateOrEditExamDialog(
                      presetTitle: title,
                      presetSubjectName: subjectName,
                      presetAcademicUnitId: academicUnitId,
                      presetGroupTopic: groupTopic,
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildExamsListTab(BuildContext context, SeasStrings s) {
    final repo = ref.watch(examRepositoryProvider);

    return StreamBuilder<List<ExamEntity>>(
      stream: repo.watchExams(widget.institutionId),
      builder: (context, snapshot) {
        final rawExams = snapshot.data ?? const <ExamEntity>[];
        // Teachers see their own created exams cleanly; Admins/Exam Managers see all institution exams.
        final scopedExams = widget.canManageAllExams
            ? rawExams
            : rawExams.where((e) => e.createdBy == widget.userId).toList();
        final examSubjects = <String>{'الكل', ...scopedExams.map((e) => e.subjectName)}.toList();
        final activeSubject =
            examSubjects.contains(_selectedSubjectFilter) ? _selectedSubjectFilter : 'الكل';
        final q = _searchQuery.trim().toLowerCase();
        final exams = scopedExams.where((e) {
          if (activeSubject != 'الكل' && e.subjectName != activeSubject) {
            return false;
          }
          if (q.isEmpty) return true;
          return e.title.toLowerCase().contains(q) || e.subjectName.toLowerCase().contains(q);
        }).toList();

        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    s.t('الاختبارات وأوراق الإجابة (${exams.length})', 'Exams & Answer Sheets (${exams.length})'),
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: SeasTheme.navyPrimary,
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: () => unawaited(_openCreateOrEditExamDialog()),
                    icon: const Icon(Icons.add_circle_outline),
                    label: Text(s.t('إنشاء اختبار جديد', 'New Exam')),
                    style: FilledButton.styleFrom(backgroundColor: SeasTheme.navyPrimary),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _searchCtrl,
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search),
                  hintText: s.t('ابحث بعنوان الاختبار أو المادة...', 'Search by exam title or subject...'),
                  suffixIcon: _searchQuery.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _searchQuery = '');
                          },
                        ),
                ),
                onChanged: (v) => setState(() => _searchQuery = v),
              ),
              if (examSubjects.length > 2) ...[
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final subj in examSubjects)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 6),
                          child: ChoiceChip(
                            label: Text(subj),
                            selected: activeSubject == subj,
                            onSelected: (_) => setState(() => _selectedSubjectFilter = subj),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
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
                            Text(
                              s.t('لا توجد اختبارات بعد', 'No exams yet'),
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              s.t(
                                'أنشئ اختبارك الأول بفقرات ودرجات مخصّصة لطباعة أوراق الإجابة القياسية A4.',
                                'Create your first exam with custom sections and marks to print standard A4 sheets.',
                              ),
                              style: const TextStyle(color: Colors.black54),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              onPressed: () => unawaited(_openCreateOrEditExamDialog()),
                              icon: const Icon(Icons.add),
                              label: Text(s.t('إنشاء أول اختبار', 'Create First Exam')),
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
                                              '${exam.subjectName} • ${exam.questionCount} ${s.t("سؤالاً", "Qs")} • '
                                              '${s.t("الدرجة الكلية", "Total")}: ${exam.totalMarks} • ${exam.examDateIso}',
                                              style: const TextStyle(fontSize: 12.5, color: Colors.black54),
                                            ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        icon: const Icon(Icons.edit_outlined, color: SeasTheme.navyPrimary),
                                        tooltip: s.t('تعديل الاختبار والدرجات', 'Edit Exam & Marks'),
                                        onPressed: () => unawaited(_openCreateOrEditExamDialog(existing: exam)),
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
                                        tooltip: s.t('حذف الاختبار', 'Delete Exam'),
                                        onPressed: () => unawaited(_confirmDeleteExam(exam)),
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
                                                avatar: Icon(
                                                  v.isLocked ? Icons.lock : Icons.hourglass_top,
                                                  size: 14,
                                                  color: v.isLocked ? SeasTheme.navyPrimary : SeasTheme.warningAmber,
                                                ),
                                                label: Text(
                                                  v.isLocked
                                                      ? s.t(
                                                          'نموذج ${v.versionCode} (${v.totalMarks.toStringAsFixed(0)} درجة)',
                                                          'Form ${v.versionCode} (${v.totalMarks.toStringAsFixed(0)} pts)',
                                                        )
                                                      : s.t(
                                                          'نموذج ${v.versionCode} — مسودة',
                                                          'Form ${v.versionCode} — Draft',
                                                        ),
                                                ),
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
                                        label: Text(s.t('توليد نماذج مقفلة (A–D)', 'Generate Forms (A–D)')),
                                      ),
                                      FilledButton.tonalIcon(
                                        onPressed: _generatingPdf ? null : () => unawaited(_printGenericSheet(exam)),
                                        icon: const Icon(Icons.grid_on, size: 18),
                                        label: Text(s.t('طباعة أوراق عامة (PDF)', 'Print Generic Sheets (PDF)')),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: _generatingPdf ? null : () => unawaited(_printBatchQrSheets(exam)),
                                        icon: const Icon(Icons.qr_code_2, size: 18),
                                        label: Text(s.t('طباعة دفعة QR للطلاب (PDF)', 'Print Student QR Batch (PDF)')),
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
