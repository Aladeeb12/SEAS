import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/user_friendly_errors.dart';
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
/// - Teachers ONLY view, create, edit, and import questions linked to their own account
///   and their actively assigned subjects (`teacher_assignments`).
/// - Administrators & Exam Managers (`canViewAllTeachers = true`) can inspect & filter
///   across teachers and subjects with clear teacher attribution on every question.
class QuestionBankScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String userId;
  final bool canViewAllTeachers;

  const QuestionBankScreen({
    super.key,
    required this.institutionId,
    required this.userId,
    this.canViewAllTeachers = false,
  });

  @override
  ConsumerState<QuestionBankScreen> createState() => _QuestionBankScreenState();
}

class _QuestionBankScreenState extends ConsumerState<QuestionBankScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  String _selectedSubject = 'الكل';
  String _selectedTeacherFilter = 'ALL';
  bool _importing = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openCreateQuestionGroupDialog({
    required List<SubjectEntity> allowedSubjects,
    required List<AcademicUnitEntity> allowedUnits,
    required List<TeacherProfileEntity> teachers,
    required TeacherProfileEntity? myTeacherProfile,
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

    var yearId = years.firstWhere((y) => y.isCurrent, orElse: () => years.first).id;
    var subjectId = allowedSubjects.first.id;
    String? unitId = allowedUnits.isNotEmpty ? allowedUnits.first.id : null;
    String? teacherProfileId = widget.canViewAllTeachers
        ? (teachers.isNotEmpty ? teachers.first.id : null)
        : myTeacherProfile?.id;
    final titleCtrl = TextEditingController();
    final periodCtrl = TextEditingController(text: s.t('الشهر الأول', 'Month 1'));

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('إنشاء مجموعة أسئلة مرتبطة بالمادة والمعلم', 'Create Linked Question Group')),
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
                    decoration: InputDecoration(labelText: s.t('الفترة / الشهر', 'Period / Month')),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: yearId,
                    decoration: InputDecoration(labelText: s.t('السنة الدراسية *', 'Academic Year *')),
                    items: [for (final y in years) DropdownMenuItem<String>(value: y.id, child: Text(y.name))],
                    onChanged: (v) {
                      if (v != null) setDlg(() => yearId = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: subjectId,
                    decoration: InputDecoration(labelText: s.t('المادة الدراسية *', 'Subject *')),
                    items: [for (final sb in allowedSubjects) DropdownMenuItem<String>(value: sb.id, child: Text(sb.name))],
                    onChanged: (v) {
                      if (v != null) setDlg(() => subjectId = v);
                    },
                  ),
                  if (allowedUnits.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      value: allowedUnits.any((u) => u.id == unitId) ? unitId : null,
                      decoration: InputDecoration(labelText: s.t('الصف / الشعبة', 'Class / Section')),
                      items: [
                        DropdownMenuItem<String?>(value: null, child: Text(s.t('عام', 'General'))),
                        for (final u in allowedUnits) DropdownMenuItem<String?>(value: u.id, child: Text(u.name)),
                      ],
                      onChanged: (v) => setDlg(() => unitId = v),
                    ),
                  ],
                  if (widget.canViewAllTeachers && teachers.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      value: teachers.any((t) => t.id == teacherProfileId) ? teacherProfileId : null,
                      decoration: InputDecoration(labelText: s.t('المعلم المسؤول', 'Responsible Teacher')),
                      items: [
                        DropdownMenuItem<String?>(value: null, child: Text(s.t('عام للمؤسسة', 'Institutional'))),
                        for (final t in teachers) DropdownMenuItem<String?>(value: t.id, child: Text(t.fullName)),
                      ],
                      onChanged: (v) => setDlg(() => teacherProfileId = v),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                if (titleCtrl.text.trim().isEmpty) return;
                await s2Repo.createQuestionGroup(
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
                    content: Text(s.t(
                      'تم إنشاء مجموعة الأسئلة وربطها بالمادة والمعلم ✓',
                      'Question group created and linked ✓',
                    )),
                  ),
                );
              },
              child: Text(s.t('إنشاء المجموعة', 'Create Group')),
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
    final topicCtrl = TextEditingController(text: existing?.topic ?? '');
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
                    DropdownButtonFormField<String>(
                      value: selectedSubjectName,
                      decoration: InputDecoration(
                        labelText: widget.canViewAllTeachers
                            ? s.t('المادة الدراسية *', 'Subject *')
                            : s.t('المادة الدراسية (من موادك المكلّف بها) *', 'Assigned Subject *'),
                      ),
                      items: [
                        for (final name in subjectNames)
                          DropdownMenuItem<String>(value: name, child: Text(name)),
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
                    decoration: InputDecoration(labelText: s.t('الوحدة / الموضوع (اختياري)', 'Unit / Topic (optional)')),
                  ),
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
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: () async {
                if (subjectCtrl.text.trim().isEmpty || textCtrl.text.trim().isEmpty) return;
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
        final allowedLower = {for (final sb in allowedSubjects) sb.name.trim().toLowerCase(): sb.name};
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
            final allUnits = unitSnap.data ?? const <AcademicUnitEntity>[];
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

                    final allowedSubjects = (!widget.canViewAllTeachers && mySubjectIds.isNotEmpty)
                        ? allSubjects.where((sb) => mySubjectIds.contains(sb.id)).toList()
                        : allSubjects;
                    final allowedUnits = (!widget.canViewAllTeachers && myUnitIds.isNotEmpty)
                        ? allUnits.where((u) => myUnitIds.contains(u.id)).toList()
                        : allUnits.where((u) => u.unitLevel != 'stage').toList();

                    final scopedSubjectNames = (!widget.canViewAllTeachers && mySubjectIds.isNotEmpty)
                        ? allowedSubjects.map((sb) => sb.name).toSet()
                        : null;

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
                          ...all.map((q) => q.subjectName),
                        }.toList();
                        final authorIds = all.map((q) => q.createdBy).whereType<String>().toSet().toList();

                        final filtered = all.where((q) {
                          final subjectMatch = _selectedSubject == 'الكل' || q.subjectName == _selectedSubject;
                          if (!subjectMatch) return false;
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
                                            ? s.t('بنك الأسئلة المؤسسي (${filtered.length})',
                                                'Institutional Question Bank (${filtered.length})')
                                            : s.t('بنك أسئلتي (${filtered.length})',
                                                'My Question Bank (${filtered.length})'),
                                        style: const TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.bold,
                                          color: SeasTheme.navyPrimary,
                                        ),
                                      ),
                                      Text(
                                        widget.canViewAllTeachers
                                            ? s.t('مرتبط بالمعلمين والمواد الدراسية — يمكنك التصفية حسب المعلم أو المادة.',
                                                'Linked by teacher and subject — filter by instructor or subject.')
                                            : s.t(
                                                'خاص بك ومرتبط بموادك المكلّف بتدريسها (${allowedSubjects.map((e) => e.name).join("، ")}).',
                                                'Private to you & scoped to your assigned subjects.',
                                              ),
                                        style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                                      ),
                                    ],
                                  ),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      OutlinedButton.icon(
                                        onPressed: () => unawaited(_openCreateQuestionGroupDialog(
                                          allowedSubjects: allowedSubjects,
                                          allowedUnits: allowedUnits,
                                          teachers: profiles,
                                          myTeacherProfile: myProfile,
                                        )),
                                        icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                                        label: Text(s.t('مجموعة أسئلة', 'Question Group')),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: () => unawaited(_downloadExcelTemplate()),
                                        icon: const Icon(Icons.download, size: 18),
                                        label: Text(s.t('قالب Excel', 'Excel Template')),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: _importing
                                            ? null
                                            : () => unawaited(_importQuestionsFile(allowedSubjects: allowedSubjects)),
                                        icon: const Icon(Icons.upload_file, size: 18),
                                        label: Text(_importing
                                            ? s.t('جاري الاستيراد...', 'Importing...')
                                            : s.t('استيراد Excel / CSV', 'Import Excel / CSV')),
                                      ),
                                      FilledButton.icon(
                                        onPressed: () => unawaited(
                                          _openManualQuestionDialog(allowedSubjects: allowedSubjects),
                                        ),
                                        icon: const Icon(Icons.add, size: 18),
                                        label: Text(s.t('إضافة سؤال', 'Add Question')),
                                        style: FilledButton.styleFrom(backgroundColor: SeasTheme.navyPrimary),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: _searchCtrl,
                                      decoration: InputDecoration(
                                        isDense: true,
                                        hintText: s.t(
                                          'ابحث في نص السؤال أو المادة الدراسية...',
                                          'Search question text or subject...',
                                        ),
                                        prefixIcon: const Icon(Icons.search),
                                      ),
                                      onChanged: (v) => setState(() => _query = v.trim()),
                                    ),
                                  ),
                                  if (widget.canViewAllTeachers && authorIds.isNotEmpty) ...[
                                    const SizedBox(width: 10),
                                    SizedBox(
                                      width: 220,
                                      child: DropdownButtonFormField<String>(
                                        value: (_selectedTeacherFilter == 'ALL' ||
                                                authorIds.contains(_selectedTeacherFilter))
                                            ? _selectedTeacherFilter
                                            : 'ALL',
                                        decoration: InputDecoration(
                                          isDense: true,
                                          labelText: s.t('تصفية حسب المعلم', 'Filter by Teacher'),
                                        ),
                                        items: [
                                          DropdownMenuItem<String>(
                                            value: 'ALL',
                                            child: Text(s.t('جميع المعلمين', 'All Teachers')),
                                          ),
                                          for (final aid in authorIds)
                                            DropdownMenuItem<String>(
                                              value: aid,
                                              child: Text(teacherNameById[aid] ?? s.t('معلم', 'Instructor')),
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
                                            selected: _selectedSubject == subj,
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
                                            const Icon(Icons.quiz_outlined, size: 56, color: SeasTheme.tealSecondary),
                                            const SizedBox(height: 10),
                                            Text(
                                              s.t('لا توجد أسئلة مطابقة حالياً', 'No matching questions yet'),
                                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                                            ),
                                            const SizedBox(height: 6),
                                            Text(
                                              s.t(
                                                'أضف أسئلتك يدوياً أو استوردها من ملف Excel المرتبط بموادك لتوليد الاختبارات بضغطة زر.',
                                                'Add questions manually or import from Excel for your subjects to generate exams in one click.',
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
                                          final authorLabel = q.createdBy != null ? teacherNameById[q.createdBy!] : null;
                                          return Card(
                                            child: ListTile(
                                              title: Text(
                                                q.questionText,
                                                style: const TextStyle(fontWeight: FontWeight.bold),
                                              ),
                                              subtitle: Text(
                                                '${q.subjectName}'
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
                                                        existing: q,
                                                      ),
                                                    ),
                                                  ),
                                                  IconButton(
                                                    icon: const Icon(Icons.delete_outline, color: SeasTheme.dangerRed),
                                                    tooltip: s.t('حذف السؤال', 'Delete Question'),
                                                    onPressed: () async {
                                                      final confirmed = await showDialog<bool>(
                                                        context: context,
                                                        builder: (ctx) => AlertDialog(
                                                          title: Text(s.t('تأكيد حذف السؤال', 'Confirm Delete Question')),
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
  }
}
