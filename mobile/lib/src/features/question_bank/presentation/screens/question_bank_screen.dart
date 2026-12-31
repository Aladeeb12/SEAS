import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/user_friendly_errors.dart';
import '../../../../core/widgets/seas_modern_ui.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';
import '../../../reports/data/exporters/offline_xlsx_gradebook_exporter.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';
import '../../data/repositories/drift_question_bank_repository.dart';
import '../../domain/entities/question_item_entity.dart';

/// Teacher & Subject-Scoped Question Bank Screen.
///
/// Strict Cohesive Linkage:
/// - Teachers ONLY view, create, edit, and import questions & question groups linked to their own account
///   and their actively assigned subjects & classes (`teacher_assignments`).
/// - Administrators & Exam Managers (`canViewAllTeachers = true`) can inspect & filter
///   across teachers and subjects with clear teacher attribution on every question.
class QuestionBankScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String userId;
  final bool canViewAllTeachers;
  final void Function({
    required String title,
    required String subjectName,
    String? academicUnitId,
    String? groupTopic,
  })? onCreateExamFromBank;

  const QuestionBankScreen({
    super.key,
    required this.institutionId,
    required this.userId,
    this.canViewAllTeachers = false,
    this.onCreateExamFromBank,
  });

  @override
  ConsumerState<QuestionBankScreen> createState() => _QuestionBankScreenState();
}

class _QuestionBankScreenState extends ConsumerState<QuestionBankScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  String _selectedSubject = 'الكل';
  String _selectedGroupTitle = 'ALL';
  String _selectedTeacherFilter = 'ALL';
  bool _importing = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openCreateOrEditQuestionGroupDialog({
    required List<SubjectEntity> allowedSubjects,
    required List<AcademicUnitEntity> allowedUnits,
    required List<TeacherProfileEntity> teachers,
    required TeacherProfileEntity? myTeacherProfile,
    QuestionGroupEntity? existing,
  }) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final instRepo = ref.read(institutionalRepositoryProvider);
    final s2Repo = ref.read(stage2IntegrationRepositoryProvider);
    final years = await instRepo.watchAcademicYears(widget.institutionId).first;
    if (!mounted) return;
    if (years.isEmpty || allowedSubjects.isEmpty) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(s.t(
            'لا توجد سنة دراسية أو مواد مكلّف بها حالياً لإنشاء مجموعة أسئلة.',
            'Add an academic year and at least one assigned subject first.',
          )),
        ),
      );
      return;
    }

    var yearId = existing?.academicYearId ??
        years.firstWhere((y) => y.isCurrent, orElse: () => years.first).id;
    var subjectId = (existing != null && allowedSubjects.any((sb) => sb.id == existing.subjectId))
        ? existing.subjectId
        : allowedSubjects.first.id;
    String? unitId = existing != null
        ? existing.academicUnitId
        : (allowedUnits.isNotEmpty ? allowedUnits.first.id : null);
    String? teacherProfileId = existing != null
        ? existing.teacherProfileId
        : (widget.canViewAllTeachers
            ? (teachers.isNotEmpty ? teachers.first.id : null)
            : myTeacherProfile?.id);
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final periodCtrl = TextEditingController(
      text: existing?.periodLabel ?? s.t('الشهر الأول', 'Month 1'),
    );
    var isSaving = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(
            existing == null
                ? s.t('إنشاء مجموعة أسئلة مرتبطة بالمادة والمعلم', 'Create Linked Question Group')
                : s.t('تعديل مجموعة الأسئلة', 'Edit Question Group'),
          ),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: titleCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('اسم المجموعة * (مثال: اختبار أكتوبر - الوحدة 1)', 'Group Title *'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: periodCtrl,
                    decoration: InputDecoration(labelText: s.t('الفترة / نوع الاختبار', 'Period / Exam Cycle')),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final preset in const [
                        'الشهر الأول',
                        'الشهر الثاني',
                        'الاختبار النصفي',
                        'نهاية الفصل الأول',
                        'نهاية الفصل الثاني',
                      ])
                        ActionChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(preset, style: const TextStyle(fontSize: 11)),
                          onPressed: () => setDlg(() => periodCtrl.text = preset),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SeasSearchableSelect<String>(
                    labelText: s.t('السنة الدراسية *', 'Academic Year *'),
                    value: years.any((y) => y.id == yearId) ? yearId : years.first.id,
                    options: [
                      for (final y in years) SeasSelectOption<String>(value: y.id, label: y.name),
                    ],
                    onChanged: (v) {
                      if (v != null) setDlg(() => yearId = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  SeasSearchableSelect<String>(
                    labelText: s.t('المادة الدراسية *', 'Subject *'),
                    value: subjectId,
                    options: [
                      for (final sb in allowedSubjects)
                        SeasSelectOption<String>(value: sb.id, label: sb.name),
                    ],
                    onChanged: (v) {
                      if (v != null) setDlg(() => subjectId = v);
                    },
                  ),
                  if (allowedUnits.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    SeasSearchableSelect<String?>(
                      labelText: s.t('الصف / الشعبة', 'Class / Section'),
                      value: allowedUnits.any((u) => u.id == unitId) ? unitId : null,
                      options: [
                        if (widget.canViewAllTeachers)
                          SeasSelectOption<String?>(value: null, label: s.t('عام', 'General')),
                        for (final u in allowedUnits)
                          SeasSelectOption<String?>(value: u.id, label: u.name),
                      ],
                      onChanged: (v) => setDlg(() => unitId = v),
                    ),
                  ],
                  if (widget.canViewAllTeachers && teachers.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    SeasSearchableSelect<String?>(
                      labelText: s.t('المعلم المسؤول', 'Responsible Teacher'),
                      value: teachers.any((t) => t.id == teacherProfileId) ? teacherProfileId : null,
                      options: [
                        SeasSelectOption<String?>(
                          value: null,
                          label: s.t('عام للمؤسسة', 'Institutional'),
                        ),
                        for (final t in teachers)
                          SeasSelectOption<String?>(value: t.id, label: t.fullName),
                      ],
                      onChanged: (v) => setDlg(() => teacherProfileId = v),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: isSaving ? null : () => Navigator.of(ctx).pop(),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: isSaving
                  ? null
                  : () async {
                      if (titleCtrl.text.trim().isEmpty) return;
                      setDlg(() => isSaving = true);
                      await s2Repo.createQuestionGroup(
                        id: existing?.id,
                        institutionId: widget.institutionId,
                        academicYearId: yearId,
                        academicUnitId: unitId,
                        subjectId: subjectId,
                        teacherProfileId: teacherProfileId,
                        title: titleCtrl.text.trim(),
                        periodLabel: periodCtrl.text.trim(),
                      );
                      if (ctx.mounted) Navigator.of(ctx).pop();
                      messenger.showSnackBar(
                        SnackBar(
                          content: Text(
                            existing == null
                                ? s.t('تم إنشاء مجموعة الأسئلة وربطها بالمادة والمعلم ✓',
                                    'Question group created and linked ✓')
                                : s.t('تم تحديث مجموعة الأسئلة بنجاح ✓', 'Question group updated ✓'),
                          ),
                        ),
                      );
                    },
              child: Text(
                existing == null
                    ? s.t('إنشاء المجموعة', 'Create Group')
                    : s.t('حفظ التعديلات', 'Save Changes'),
              ),
            ),
          ],
        ),
      ),
    );
    titleCtrl.dispose();
    periodCtrl.dispose();
  }

  Future<void> _openManualQuestionDialog({
    required List<SubjectEntity> allowedSubjects,
    List<QuestionGroupEntity> groups = const <QuestionGroupEntity>[],
    String? initialTopic,
    QuestionItemEntity? existing,
  }) async {
    final s = SeasStrings.of(context);
    final subjectNames = allowedSubjects.map((sb) => sb.name).toSet().toList();
    String? selectedSubjectName = existing?.subjectName;
    if (selectedSubjectName == null && subjectNames.isNotEmpty) {
      selectedSubjectName = subjectNames.first;
    } else if (selectedSubjectName != null &&
        subjectNames.isNotEmpty &&
        !subjectNames.contains(selectedSubjectName)) {
      subjectNames.insert(0, selectedSubjectName);
    }

    final subjectCtrl = TextEditingController(text: selectedSubjectName ?? '');
    final topicCtrl = TextEditingController(text: existing?.topic ?? initialTopic ?? '');
    final textCtrl = TextEditingController(text: existing?.questionText ?? '');
    final marksCtrl = TextEditingController(
      text: (existing?.marks ?? 1.0).toString().replaceAll(RegExp(r'\.0$'), ''),
    );
    final opt1Ctrl = TextEditingController(
      text: existing != null && existing.options.isNotEmpty ? existing.options[0] : '',
    );
    final opt2Ctrl = TextEditingController(
      text: existing != null && existing.options.length > 1 ? existing.options[1] : '',
    );
    final opt3Ctrl = TextEditingController(
      text: existing != null && existing.options.length > 2 ? existing.options[2] : '',
    );
    final opt4Ctrl = TextEditingController(
      text: existing != null && existing.options.length > 3 ? existing.options[3] : '',
    );

    var qType = existing?.questionType ?? OmrQuestionType.mcq;
    var correct = existing?.correctOption ?? '1';
    var marks = existing?.marks ?? 1.0;
    var difficulty = existing?.difficulty ?? 'medium';
    var isSaving = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null
              ? s.t('إضافة سؤال إلى بنك أسئلتك', 'Add Question to Your Bank')
              : s.t('تعديل السؤال', 'Edit Question')),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (subjectNames.isNotEmpty)
                    SeasSearchableSelect<String>(
                      labelText: widget.canViewAllTeachers
                          ? s.t('المادة الدراسية *', 'Subject *')
                          : s.t('المادة الدراسية (من موادك المكلّف بها) *', 'Assigned Subject *'),
                      value: selectedSubjectName,
                      options: [
                        for (final name in subjectNames)
                          SeasSelectOption<String>(value: name, label: name),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          setDialogState(() {
                            selectedSubjectName = v;
                            subjectCtrl.text = v;
                          });
                        }
                      },
                    )
                  else
                    TextField(
                      controller: subjectCtrl,
                      decoration: InputDecoration(labelText: s.t('المادة الدراسية *', 'Subject *')),
                    ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: topicCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('بنك الاختبار / الفترة / الوحدة (مثال: الشهر الأول)', 'Exam Bank / Period / Topic'),
                    ),
                  ),
                  if (groups.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (final g in groups.take(8))
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            avatar: const Icon(Icons.folder_outlined, size: 14),
                            label: Text(g.title, style: const TextStyle(fontSize: 11)),
                            onPressed: () => setDialogState(() => topicCtrl.text = g.title),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  SegmentedButton<OmrQuestionType>(
                    segments: [
                      ButtonSegment<OmrQuestionType>(
                        value: OmrQuestionType.mcq,
                        label: Text(s.t('اختيار من متعدد (4 خيارات)', 'Multiple Choice (4)')),
                      ),
                      ButtonSegment<OmrQuestionType>(
                        value: OmrQuestionType.trueFalse,
                        label: Text(s.t('صح / خطأ', 'True / False')),
                      ),
                    ],
                    selected: <OmrQuestionType>{qType},
                    onSelectionChanged: (sel) => setDialogState(() {
                      qType = sel.first;
                      correct = qType == OmrQuestionType.trueFalse ? 'T' : '1';
                    }),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: textCtrl,
                    maxLines: 3,
                    decoration: InputDecoration(labelText: s.t('نص السؤال *', 'Question Text *')),
                  ),
                  if (qType == OmrQuestionType.mcq) ...[
                    const SizedBox(height: 10),
                    TextField(controller: opt1Ctrl, decoration: InputDecoration(labelText: s.t('الخيار 1', 'Option 1'))),
                    const SizedBox(height: 6),
                    TextField(controller: opt2Ctrl, decoration: InputDecoration(labelText: s.t('الخيار 2', 'Option 2'))),
                    const SizedBox(height: 6),
                    TextField(controller: opt3Ctrl, decoration: InputDecoration(labelText: s.t('الخيار 3', 'Option 3'))),
                    const SizedBox(height: 6),
                    TextField(controller: opt4Ctrl, decoration: InputDecoration(labelText: s.t('الخيار 4', 'Option 4'))),
                  ],
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(s.t('الإجابة الصحيحة:', 'Correct Answer:'), style: const TextStyle(fontWeight: FontWeight.bold)),
                      for (final opt in (qType == OmrQuestionType.trueFalse
                          ? const [('T', 'صحيح (ص)'), ('F', 'خطأ (خ)')]
                          : const [('1', '1'), ('2', '2'), ('3', '3'), ('4', '4')]))
                        ChoiceChip(
                          label: Text(opt.$2),
                          selected: correct == opt.$1,
                          onSelected: (_) => setDialogState(() => correct = opt.$1),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      SizedBox(
                        width: 130,
                        child: TextField(
                          controller: marksCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: InputDecoration(
                            isDense: true,
                            labelText: s.t('درجة السؤال', 'Marks'),
                          ),
                          onChanged: (v) {
                            final parsed = double.tryParse(v.trim());
                            if (parsed != null && parsed > 0) {
                              setDialogState(() => marks = parsed);
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            for (final m in const [0.5, 1.0, 1.5, 2.0, 3.0, 5.0])
                              ChoiceChip(
                                visualDensity: VisualDensity.compact,
                                label: Text(m == m.roundToDouble() ? '${m.toInt()}' : '$m'),
                                selected: (marks - m).abs() < 0.001,
                                onSelected: (_) => setDialogState(() {
                                  marks = m;
                                  marksCtrl.text = m == m.roundToDouble() ? '${m.toInt()}' : '$m';
                                }),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(s.t('الصعوبة:', 'Difficulty:'), style: const TextStyle(fontWeight: FontWeight.bold)),
                      for (final d in const [('easy', 'سهل'), ('medium', 'متوسط'), ('hard', 'صعب')])
                        ChoiceChip(
                          label: Text(d.$2),
                          selected: difficulty == d.$1,
                          onSelected: (_) => setDialogState(() => difficulty = d.$1),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: isSaving ? null : () => Navigator.of(ctx).pop(false),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: isSaving
                  ? null
                  : () async {
                      if (subjectCtrl.text.trim().isEmpty || textCtrl.text.trim().isEmpty) return;
                      setDialogState(() => isSaving = true);
                      final parsedMarks = double.tryParse(marksCtrl.text.trim()) ?? marks;
                      await ref.read(questionBankRepositoryProvider).upsertQuestion(
                            id: existing?.id,
                            institutionId: widget.institutionId,
                            createdBy: existing?.createdBy ?? widget.userId,
                            subjectName: subjectCtrl.text.trim(),
                            topic: topicCtrl.text.trim(),
                            questionText: textCtrl.text.trim(),
                            questionType: qType,
                            options: qType == OmrQuestionType.trueFalse
                                ? const ['صحيح', 'خطأ']
                                : [opt1Ctrl.text, opt2Ctrl.text, opt3Ctrl.text, opt4Ctrl.text],
                            correctOption: correct,
                            marks: parsedMarks > 0 ? parsedMarks : 1.0,
                            difficulty: difficulty,
                          );
                      if (ctx.mounted) Navigator.of(ctx).pop(true);
                    },
              child: Text(s.t('حفظ السؤال', 'Save Question')),
            ),
          ],
        ),
      ),
    );

    subjectCtrl.dispose();
    topicCtrl.dispose();
    textCtrl.dispose();
    marksCtrl.dispose();
    opt1Ctrl.dispose();
    opt2Ctrl.dispose();
    opt3Ctrl.dispose();
    opt4Ctrl.dispose();

    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.t('تم حفظ السؤال في بنك الأسئلة بنجاح ✓', 'Question saved to Question Bank ✓'))),
      );
    }
  }

  Future<void> _downloadExcelTemplate() async {
    final s = SeasStrings.of(context);
    try {
      final bytes = OfflineXlsxGradebookExporter.exportQuestionBankTemplateXlsx();
      final savePath = await FilePicker.platform.saveFile(
        dialogTitle: s.t('حفظ قالب استيراد الأسئلة (Excel)', 'Save Question Bank Excel Template'),
        fileName: 'seas_question_bank_template.xlsx',
        bytes: bytes,
      );
      if (savePath != null && !Platform.isAndroid && !Platform.isIOS) {
        await File(savePath).writeAsBytes(bytes);
      }
      if (mounted && savePath != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.t('تم حفظ قالب Excel بنجاح ✓', 'Excel template saved ✓'))),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
        );
      }
    }
  }

  Future<void> _importQuestionsFile({required List<SubjectEntity> allowedSubjects}) async {
    final s = SeasStrings.of(context);
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx', 'csv', 'txt'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;

    setState(() => _importing = true);
    try {
      final pf = picked.files.single;
      Uint8List? bytes = pf.bytes;
      if (bytes == null && pf.path != null) {
        bytes = await File(pf.path!).readAsBytes();
      }
      if (bytes == null) return;

      var drafts = DriftQuestionBankRepository.parseQuestionsFile(bytes);

      // For Teachers with active subject assignments, ensure imported rows bind strictly to their assigned subjects!
      if (!widget.canViewAllTeachers && allowedSubjects.isNotEmpty) {
        final allowedLower = {
          for (final sb in allowedSubjects) sb.name.trim().toLowerCase(): sb.name,
        };
        final fallbackSubject = allowedSubjects.first.name;
        drafts = drafts.map((d) {
          final matchedName = allowedLower[d.subjectName.trim().toLowerCase()] ?? fallbackSubject;
          return ImportedQuestionDraft(
            subjectName: matchedName,
            topic: d.topic,
            questionText: d.questionText,
            questionType: d.questionType,
            options: d.options,
            correctOption: d.correctOption,
            marks: d.marks,
            difficulty: d.difficulty,
          );
        }).toList();
      }

      final imported = await ref.read(questionBankRepositoryProvider).importQuestionsBatch(
            institutionId: widget.institutionId,
            createdBy: widget.userId,
            drafts: drafts,
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.t(
              'تم استيراد $imported سؤالاً إلى بنك أسئلتك بنجاح ✓',
              'Imported $imported question(s) into your Question Bank ✓',
            )),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
        );
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final repo = ref.watch(questionBankRepositoryProvider);
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);

    return StreamBuilder<List<SubjectEntity>>(
      stream: instRepo.watchSubjects(widget.institutionId),
      builder: (context, subjSnap) {
        final allSubjects = subjSnap.data ?? const <SubjectEntity>[];
        return StreamBuilder<List<AcademicUnitEntity>>(
          stream: instRepo.watchAcademicUnits(widget.institutionId),
          builder: (context, unitSnap) {
            final allUnits = AcademicUnitSorter.sortUnits(
              unitSnap.data ?? const <AcademicUnitEntity>[],
            );
            return StreamBuilder<List<TeacherProfileEntity>>(
              stream: s2Repo.watchTeacherProfiles(widget.institutionId),
              builder: (context, profSnap) {
                final profiles = profSnap.data ?? const <TeacherProfileEntity>[];
                final myIds = <String>{widget.userId};
                TeacherProfileEntity? myProfile;
                final teacherNameById = <String, String>{};
                for (final tp in profiles) {
                  teacherNameById[tp.id] = tp.fullName;
                  if (tp.userId != null) teacherNameById[tp.userId!] = tp.fullName;
                  if (tp.userId == widget.userId || tp.id == widget.userId) {
                    myProfile = tp;
                    myIds.add(tp.id);
                    if (tp.userId != null) myIds.add(tp.userId!);
                  }
                }

                return StreamBuilder<List<TeacherAssignmentEntity>>(
                  stream: instRepo.watchTeacherAssignments(widget.institutionId),
                  builder: (context, assignSnap) {
                    final allAssigns = assignSnap.data ?? const <TeacherAssignmentEntity>[];
                    final myAssigns =
                        allAssigns.where((a) => a.isActive && myIds.contains(a.teacherId)).toList();
                    final mySubjectIds = myAssigns.map((a) => a.subjectId).toSet();
                    final myUnitIds = myAssigns.map((a) => a.academicUnitId).toSet();
                    final expandedMyUnitIds = AcademicUnitSorter.expandAssignedUnitIds(
                      directUnitIds: myUnitIds,
                      allUnits: allUnits,
                    );

                    // STRICT TEACHER ISOLATION:
                    // Teachers ONLY see subjects and classes they are actively assigned to!
                    final allowedSubjects = widget.canViewAllTeachers
                        ? allSubjects
                        : allSubjects.where((sb) => mySubjectIds.contains(sb.id)).toList();
                    final allowedUnits = widget.canViewAllTeachers
                        ? allUnits.where((u) => u.unitLevel != 'stage').toList()
                        : allUnits
                            .where((u) => u.unitLevel != 'stage' && expandedMyUnitIds.contains(u.id))
                            .toList();
                    final teacherUnassigned = !widget.canViewAllTeachers && allowedSubjects.isEmpty;

                    if (teacherUnassigned) {
                      return Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 460),
                          child: Card(
                            margin: const EdgeInsets.all(24),
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.lock_person_outlined, size: 48, color: tokens.primaryNavy),
                                  const SizedBox(height: 12),
                                  Text(
                                    s.t('لم يتم تكليفك بمواد دراسية بعد', 'No Assigned Subjects Yet'),
                                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    s.t(
                                      'حفاظاً على تنظيم بنوك الأسئلة، يظهر للمعلم فقط المواد والصفوف المكلّف بتدريسها. يرجى التواصل مع إدارة المدرسة لإسناد موادك وفصولك.',
                                      'To keep question banks properly scoped, teachers only access subjects assigned to them. Please ask school administration to assign your subjects and classes.',
                                    ),
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: tokens.textSecondary, fontSize: 13),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }

                    final scopedSubjectNames = widget.canViewAllTeachers
                        ? null
                        : allowedSubjects.map((sb) => sb.name).toSet();
                    final subjectById = <String, SubjectEntity>{
                      for (final sb in allSubjects) sb.id: sb,
                    };
                    final unitById = <String, AcademicUnitEntity>{
                      for (final u in allUnits) u.id: u,
                    };

                    return StreamBuilder<List<QuestionGroupEntity>>(
                      stream: s2Repo.watchQuestionGroups(widget.institutionId),
                      builder: (context, groupSnap) {
                        final allGroups = groupSnap.data ?? const <QuestionGroupEntity>[];
                        // Strict Teacher Isolation on QuestionGroups:
                        // A teacher ONLY sees groups in their assigned subjects that belong to them (or institutional shared groups for their assigned classes)!
                        final scopedGroups = widget.canViewAllTeachers
                            ? allGroups
                            : allGroups.where((g) {
                                if (!mySubjectIds.contains(g.subjectId)) return false;
                                if (g.teacherProfileId != null && !myIds.contains(g.teacherProfileId)) {
                                  return false;
                                }
                                if (g.academicUnitId != null &&
                                    !expandedMyUnitIds.contains(g.academicUnitId)) {
                                  return false;
                                }
                                return true;
                              }).toList();

                        return StreamBuilder<List<QuestionItemEntity>>(
                          stream: repo.watchQuestions(
                            widget.institutionId,
                            createdByIds: widget.canViewAllTeachers ? null : myIds,
                            allowedSubjectNames: scopedSubjectNames,
                          ),
                          builder: (context, snapshot) {
                            final all = snapshot.data ?? const <QuestionItemEntity>[];
                            final subjects = <String>{
                              'الكل',
                              ...allowedSubjects.map((sb) => sb.name),
                            }.toList();
                            final activeSubject =
                                subjects.contains(_selectedSubject) ? _selectedSubject : 'الكل';
                            final authorIds =
                                all.map((q) => q.createdBy).whereType<String>().toSet().toList();

                            final filtered = all.where((q) {
                              final subjectMatch =
                                  activeSubject == 'الكل' || q.subjectName == activeSubject;
                              if (!subjectMatch) return false;
                              if (_selectedGroupTitle != 'ALL' &&
                                  (q.topic?.trim() ?? '') != _selectedGroupTitle) {
                                return false;
                              }
                              if (widget.canViewAllTeachers &&
                                  _selectedTeacherFilter != 'ALL' &&
                                  q.createdBy != _selectedTeacherFilter) {
                                return false;
                              }
                              if (_query.isEmpty) return true;
                              final low = _query.toLowerCase();
                              return q.questionText.toLowerCase().contains(low) ||
                                    q.subjectName.toLowerCase().contains(low) ||
                                    (q.topic?.toLowerCase().contains(low) ?? false);
                            }).toList();

                            return Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    alignment: WrapAlignment.spaceBetween,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            widget.canViewAllTeachers
                                                ? s.t('بنوك الأسئلة المؤسسية (${filtered.length} سؤالاً)',
                                                    'Institutional Question Banks (${filtered.length})')
                                                : s.t('بنوك أسئلتي (${filtered.length} سؤالاً)',
                                                    'My Question Banks (${filtered.length})'),
                                            style: const TextStyle(
                                              fontSize: 17,
                                              fontWeight: FontWeight.bold,
                                              color: SeasTheme.navyPrimary,
                                            ),
                                          ),
                                          Text(
                                            widget.canViewAllTeachers
                                                ? s.t(
                                                    'منظمة حسب المادة والفترة (شهري / نصفي / نهائي) ومربوطة بتوليد الاختبارات.',
                                                    'Organized by subject & exam cycle and directly linked to exam generation.',
                                                  )
                                                : s.t(
                                                    'موادك المكلّف بها فقط: ${allowedSubjects.map((e) => e.name).join("، ")}',
                                                    'Your assigned subjects only: ${allowedSubjects.map((e) => e.name).join(", ")}',
                                                  ),
                                            style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                                          ),
                                        ],
                                      ),
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 8,
                                        children: [
                                          FilledButton.tonalIcon(
                                            onPressed: () => unawaited(
                                              _openCreateOrEditQuestionGroupDialog(
                                                allowedSubjects: allowedSubjects,
                                                allowedUnits: allowedUnits,
                                                teachers: profiles,
                                                myTeacherProfile: myProfile,
                                              ),
                                            ),
                                            icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                                            label: Text(s.t('بنك لاختبار/فترة', 'New Exam Bank')),
                                          ),
                                          OutlinedButton.icon(
                                            onPressed: () => unawaited(_downloadExcelTemplate()),
                                            icon: const Icon(Icons.download, size: 18),
                                            label: Text(s.t('قالب Excel', 'Excel Template')),
                                          ),
                                          OutlinedButton.icon(
                                            onPressed: _importing
                                                ? null
                                                : () => unawaited(
                                                      _importQuestionsFile(allowedSubjects: allowedSubjects),
                                                    ),
                                            icon: const Icon(Icons.upload_file, size: 18),
                                            label: Text(_importing
                                                ? s.t('جاري الاستيراد...', 'Importing...')
                                                : s.t('استيراد Excel / CSV', 'Import Excel / CSV')),
                                          ),
                                          FilledButton.icon(
                                            onPressed: () => unawaited(
                                              _openManualQuestionDialog(
                                                allowedSubjects: allowedSubjects,
                                                groups: scopedGroups,
                                                initialTopic:
                                                    _selectedGroupTitle == 'ALL' ? null : _selectedGroupTitle,
                                              ),
                                            ),
                                            icon: const Icon(Icons.add, size: 18),
                                            label: Text(s.t('إضافة سؤال', 'Add Question')),
                                            style: FilledButton.styleFrom(
                                              backgroundColor: SeasTheme.navyPrimary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                  // Period-Scoped Question Bank Groups Shelf (e.g. Month 1, Midterm, Final)
                                  if (scopedGroups.isNotEmpty) ...[
                                    const SizedBox(height: 10),
                                    SizedBox(
                                      height: 98,
                                      child: ListView.separated(
                                        scrollDirection: Axis.horizontal,
                                        itemCount: scopedGroups.length + 1,
                                        separatorBuilder: (_, __) => const SizedBox(width: 8),
                                        itemBuilder: (context, idx) {
                                          if (idx == 0) {
                                            final isAll = _selectedGroupTitle == 'ALL';
                                            return InkWell(
                                              onTap: () => setState(() => _selectedGroupTitle = 'ALL'),
                                              borderRadius: BorderRadius.circular(10),
                                              child: Container(
                                                width: 145,
                                                padding: const EdgeInsets.all(10),
                                                decoration: BoxDecoration(
                                                  color: isAll ? tokens.primaryNavy : tokens.cardSurface,
                                                  borderRadius: BorderRadius.circular(10),
                                                  border: Border.all(color: tokens.cardBorder),
                                                ),
                                                child: Column(
                                                  crossAxisAlignment: CrossAxisAlignment.start,
                                                  mainAxisAlignment: MainAxisAlignment.center,
                                                  children: [
                                                    Icon(
                                                      Icons.all_inbox_outlined,
                                                      size: 20,
                                                      color: isAll ? Colors.white : tokens.primaryNavy,
                                                    ),
                                                    const SizedBox(height: 4),
                                                    Text(
                                                      s.t('كل البنوك', 'All Banks'),
                                                      style: TextStyle(
                                                        fontWeight: FontWeight.bold,
                                                        fontSize: 13,
                                                        color: isAll ? Colors.white : tokens.primaryNavy,
                                                      ),
                                                    ),
                                                    Text(
                                                      '${all.length} ${s.t("سؤالاً", "Qs")}',
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        color: isAll ? Colors.white70 : tokens.textSecondary,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            );
                                          }
                                          final g = scopedGroups[idx - 1];
                                          final isSelected = _selectedGroupTitle == g.title;
                                          final subName = subjectById[g.subjectId]?.name ?? '';
                                          final unitName = g.academicUnitId != null
                                              ? unitById[g.academicUnitId!]?.name
                                              : null;
                                          final qInGroup =
                                              all.where((q) => (q.topic?.trim() ?? '') == g.title).length;

                                          return InkWell(
                                            onTap: () => setState(() {
                                              _selectedGroupTitle = isSelected ? 'ALL' : g.title;
                                              if (!isSelected && subName.isNotEmpty) {
                                                _selectedSubject = subName;
                                              }
                                            }),
                                            borderRadius: BorderRadius.circular(10),
                                            child: Container(
                                              width: 256,
                                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                              decoration: BoxDecoration(
                                                color: isSelected
                                                    ? tokens.tealAccent.withAlpha(30)
                                                    : tokens.cardSurface,
                                                borderRadius: BorderRadius.circular(10),
                                                border: Border.all(
                                                  color: isSelected ? tokens.tealAccent : tokens.cardBorder,
                                                  width: isSelected ? 1.5 : 1,
                                                ),
                                              ),
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                                children: [
                                                  Row(
                                                    children: [
                                                      Expanded(
                                                        child: Text(
                                                          g.title,
                                                          style: const TextStyle(
                                                            fontWeight: FontWeight.bold,
                                                            fontSize: 12.5,
                                                          ),
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                        ),
                                                      ),
                                                      if (g.periodLabel != null && g.periodLabel!.isNotEmpty)
                                                        Container(
                                                          padding: const EdgeInsets.symmetric(
                                                            horizontal: 6,
                                                            vertical: 1,
                                                          ),
                                                          decoration: BoxDecoration(
                                                            color: tokens.subtleSurface,
                                                            borderRadius: BorderRadius.circular(8),
                                                          ),
                                                          child: Text(
                                                            g.periodLabel!,
                                                            style: const TextStyle(
                                                              fontSize: 10,
                                                              fontWeight: FontWeight.w600,
                                                            ),
                                                          ),
                                                        ),
                                                      const SizedBox(width: 4),
                                                      InkWell(
                                                        onTap: () => unawaited(
                                                          _openCreateOrEditQuestionGroupDialog(
                                                            allowedSubjects: allowedSubjects,
                                                            allowedUnits: allowedUnits,
                                                            teachers: profiles,
                                                            myTeacherProfile: myProfile,
                                                            existing: g,
                                                          ),
                                                        ),
                                                        child: Icon(
                                                          Icons.edit_outlined,
                                                          size: 15,
                                                          color: tokens.primaryNavy,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                  Text(
                                                    '$subName${unitName != null ? " • $unitName" : ""} • $qInGroup ${s.t("سؤال", "Q")}',
                                                    style: TextStyle(fontSize: 11, color: tokens.textSecondary),
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                  ),
                                                  if (widget.onCreateExamFromBank != null)
                                                    Align(
                                                      alignment: AlignmentDirectional.centerEnd,
                                                      child: InkWell(
                                                        onTap: () => widget.onCreateExamFromBank!(
                                                          title: g.title,
                                                          subjectName: subName,
                                                          academicUnitId: g.academicUnitId,
                                                          groupTopic: g.title,
                                                        ),
                                                        child: Text(
                                                          s.t('← فتح / توليد الاختبار من هذا البنك',
                                                              'Open / Create Exam from Bank →'),
                                                          style: TextStyle(
                                                            fontSize: 11.5,
                                                            fontWeight: FontWeight.bold,
                                                            color: tokens.primaryNavy,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: _searchCtrl,
                                          decoration: InputDecoration(
                                            isDense: true,
                                            hintText: s.t(
                                              'ابحث في نص السؤال أو المادة أو الفترة...',
                                              'Search question text, subject, or period...',
                                            ),
                                            prefixIcon: const Icon(Icons.search),
                                          ),
                                          onChanged: (v) => setState(() => _query = v.trim()),
                                        ),
                                      ),
                                      if (widget.canViewAllTeachers && authorIds.isNotEmpty) ...[
                                        const SizedBox(width: 10),
                                        SizedBox(
                                          width: 230,
                                          child: SeasSearchableSelect<String>(
                                            isDense: true,
                                            labelText: s.t('تصفية حسب المعلم', 'Filter by Teacher'),
                                            value: (_selectedTeacherFilter == 'ALL' ||
                                                    authorIds.contains(_selectedTeacherFilter))
                                                ? _selectedTeacherFilter
                                                : 'ALL',
                                            options: [
                                              SeasSelectOption<String>(
                                                value: 'ALL',
                                                label: s.t('جميع المعلمين', 'All Teachers'),
                                              ),
                                              for (final aid in authorIds)
                                                SeasSelectOption<String>(
                                                  value: aid,
                                                  label: teacherNameById[aid] ?? s.t('معلم', 'Instructor'),
                                                ),
                                            ],
                                            onChanged: (v) {
                                              if (v != null) setState(() => _selectedTeacherFilter = v);
                                            },
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  if (subjects.length > 1) ...[
                                    const SizedBox(height: 8),
                                    SingleChildScrollView(
                                      scrollDirection: Axis.horizontal,
                                      child: Row(
                                        children: [
                                          for (final subj in subjects)
                                            Padding(
                                              padding: const EdgeInsetsDirectional.only(end: 6),
                                              child: ChoiceChip(
                                                label: Text(subj),
                                                selected: activeSubject == subj,
                                                onSelected: (_) => setState(() => _selectedSubject = subj),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 10),
                                  Expanded(
                                    child: filtered.isEmpty
                                        ? Center(
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                const Icon(
                                                  Icons.quiz_outlined,
                                                  size: 56,
                                                  color: SeasTheme.tealSecondary,
                                                ),
                                                const SizedBox(height: 10),
                                                Text(
                                                  s.t('لا توجد أسئلة مطابقة حالياً', 'No matching questions yet'),
                                                  style: const TextStyle(
                                                    fontSize: 16,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                                const SizedBox(height: 6),
                                                Text(
                                                  s.t(
                                                    'أنشئ بنكاً لاختبار محدد (مثلاً: الشهر الأول أو نهاية الفصل) وأضف أسئلتك يدوياً أو عبر Excel.',
                                                    'Create a period bank (e.g. Month 1 or Final) and add or import questions.',
                                                  ),
                                                  textAlign: TextAlign.center,
                                                  style: const TextStyle(color: Colors.black54),
                                                ),
                                              ],
                                            ),
                                          )
                                        : ListView.separated(
                                            itemCount: filtered.length,
                                            separatorBuilder: (_, __) => const SizedBox(height: 8),
                                            itemBuilder: (context, idx) {
                                              final q = filtered[idx];
                                              final authorLabel =
                                                  q.createdBy != null ? teacherNameById[q.createdBy!] : null;
                                              return Card(
                                                child: ListTile(
                                                  title: Text(
                                                    q.questionText,
                                                    style: const TextStyle(fontWeight: FontWeight.bold),
                                                  ),
                                                  subtitle: Text(
                                                    '${q.subjectName}'
                                                    '${q.topic != null && q.topic!.isNotEmpty ? " • ${q.topic}" : ""}'
                                                    '${authorLabel != null ? " • $authorLabel" : ""}'
                                                    ' • ${q.questionType == OmrQuestionType.trueFalse ? s.t("صح/خطأ", "T/F") : s.t("اختيار متعدد", "MCQ")}'
                                                    ' • ${s.t("الإجابة", "Ans")}: (${q.correctOption})'
                                                    ' • ${s.t("الدرجة", "Marks")}: ${q.marks}'
                                                    ' • ${q.difficultyLabelAr}',
                                                  ),
                                                  trailing: Wrap(
                                                    spacing: 2,
                                                    children: [
                                                      IconButton(
                                                        icon: const Icon(Icons.edit_outlined),
                                                        onPressed: () => unawaited(
                                                          _openManualQuestionDialog(
                                                            allowedSubjects: allowedSubjects,
                                                            groups: scopedGroups,
                                                            existing: q,
                                                          ),
                                                        ),
                                                      ),
                                                      IconButton(
                                                        icon: const Icon(
                                                          Icons.delete_outline,
                                                          color: SeasTheme.dangerRed,
                                                        ),
                                                        tooltip: s.t('حذف السؤال', 'Delete Question'),
                                                        onPressed: () async {
                                                          final confirmed = await showDialog<bool>(
                                                            context: context,
                                                            builder: (ctx) => AlertDialog(
                                                              title: Text(
                                                                s.t('تأكيد حذف السؤال', 'Confirm Delete Question'),
                                                              ),
                                                              content: Text(s.t(
                                                                'هل تريد حذف هذا السؤال من بنك الأسئلة؟',
                                                                'Are you sure you want to delete this question?',
                                                              )),
                                                              actions: [
                                                                TextButton(
                                                                  onPressed: () => Navigator.of(ctx).pop(false),
                                                                  child: Text(s.cancel),
                                                                ),
                                                                FilledButton(
                                                                  style: FilledButton.styleFrom(
                                                                    backgroundColor: SeasTheme.dangerRed,
                                                                  ),
                                                                  onPressed: () => Navigator.of(ctx).pop(true),
                                                                  child: Text(s.t('حذف', 'Delete')),
                                                                ),
                                                              ],
                                                            ),
                                                          );
                                                          if (confirmed == true) {
                                                            await repo.softDeleteQuestion(q.id);
                                                          }
                                                        },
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
                      },
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}
