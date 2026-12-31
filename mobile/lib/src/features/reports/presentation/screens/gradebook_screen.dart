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
import '../../../academic/domain/entities/student_entity.dart';
import '../../../exams/domain/entities/exam_entity.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';
import '../../data/exporters/offline_xlsx_gradebook_exporter.dart';

/// Unified Manual Grade Upload, Customizable Coursework ("أعمال الشهر / الفصل"),
/// Homework Auto-Pull & OMR Exam Score Integration Screen (`رصد الدرجات وأعمال الفصل`).
class GradebookScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String currentUserId;
  final bool canCustomizeScheme;
  final String? filterTeacherId;

  const GradebookScreen({
    super.key,
    required this.institutionId,
    required this.currentUserId,
    this.canCustomizeScheme = false,
    this.filterTeacherId,
  });

  @override
  ConsumerState<GradebookScreen> createState() => _GradebookScreenState();
}

class _DraftRowValues {
  double hw;
  double cw;
  double ex;
  String examSource;
  String? linkedExamId;
  String? notes;

  _DraftRowValues({
    required this.hw,
    required this.cw,
    required this.ex,
    this.examSource = 'manual',
    this.linkedExamId,
    this.notes,
  });
}

class _GradebookScreenState extends ConsumerState<GradebookScreen> {
  String? _selectedYearId;
  String? _selectedTermId;
  String? _selectedUnitId;
  String? _selectedSubjectId;
  String _searchQuery = '';
  bool _saving = false;
  bool _dirty = false;
  int _inputEpoch = 0;

  final Map<String, _DraftRowValues> _draftByStudentId = <String, _DraftRowValues>{};

  static String _fmt(double v) =>
      (v - v.roundToDouble()).abs() < 0.01 ? v.round().toString() : v.toStringAsFixed(1);

  void _resetScopeDrafts() {
    _draftByStudentId.clear();
    _dirty = false;
    _inputEpoch++;
  }

  Future<void> _openCustomizeSchemeDialog({
    required GradingSchemeEntity current,
    required String? yearId,
    required String? termId,
  }) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final hwLabelCtrl = TextEditingController(text: current.homeworkLabel);
    final hwMaxCtrl = TextEditingController(text: _fmt(current.homeworkMax));
    final cwLabelCtrl = TextEditingController(text: current.courseworkLabel);
    final cwMaxCtrl = TextEditingController(text: _fmt(current.courseworkMax));
    final exLabelCtrl = TextEditingController(text: current.examLabel);
    final exMaxCtrl = TextEditingController(text: _fmt(current.examMax));
    final passCtrl = TextEditingController(text: _fmt(current.passPercentage));

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          s.t('تخصيص تسميات ودرجات أعمدة التقييم في المدرسة', 'Customize School Grading Columns & Weights'),
        ),
        content: SizedBox(
          width: 500,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  s.t(
                    'يمكنك تسمية أعمدة الواجبات وأعمال الشهر/الفصل والاختبار وتحديد النهاية العظمى لكل عمود كما يناسب نظام مدرستك:',
                    'Customize column titles and maximum marks to match your school grading system:',
                  ),
                  style: const TextStyle(fontSize: 12.5),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: hwLabelCtrl,
                        decoration: InputDecoration(labelText: s.t('اسم عمود الواجبات', 'Homework Column Title')),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: hwMaxCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(labelText: s.t('الدرجة القصوى', 'Max Marks')),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: cwLabelCtrl,
                        decoration: InputDecoration(
                          labelText: s.t('اسم عمود الأعمال (أعمال الشهر / الفصل / مشاركة)', 'Coursework Title'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: cwMaxCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(labelText: s.t('الدرجة القصوى', 'Max Marks')),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: exLabelCtrl,
                        decoration: InputDecoration(labelText: s.t('اسم عمود الاختبار', 'Exam Column Title')),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: exMaxCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(labelText: s.t('الدرجة القصوى', 'Max Marks')),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: passCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: s.t('نسبة النجاح الصغرى (%)', 'Minimum Pass %')),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
          FilledButton(
            onPressed: () async {
              await ref.read(stage2IntegrationRepositoryProvider).upsertGradingScheme(
                    id: current.id,
                    institutionId: widget.institutionId,
                    academicYearId: yearId,
                    termId: termId,
                    homeworkLabel: hwLabelCtrl.text.trim(),
                    homeworkMax: double.tryParse(hwMaxCtrl.text.trim()) ?? 20.0,
                    courseworkLabel: cwLabelCtrl.text.trim(),
                    courseworkMax: double.tryParse(cwMaxCtrl.text.trim()) ?? 30.0,
                    examLabel: exLabelCtrl.text.trim(),
                    examMax: double.tryParse(exMaxCtrl.text.trim()) ?? 50.0,
                    passPercentage: double.tryParse(passCtrl.text.trim()) ?? 50.0,
                  );
              if (ctx.mounted) Navigator.of(ctx).pop();
              messenger.showSnackBar(
                SnackBar(
                  content: Text(
                    s.t('تم تحديث أعمدة وأوزان التقييم للمدرسة بنجاح ✓', 'Grading scheme updated ✓'),
                  ),
                ),
              );
            },
            child: Text(s.save),
          ),
        ],
      ),
    );

    hwLabelCtrl.dispose();
    hwMaxCtrl.dispose();
    cwLabelCtrl.dispose();
    cwMaxCtrl.dispose();
    exLabelCtrl.dispose();
    exMaxCtrl.dispose();
    passCtrl.dispose();
  }

  Future<void> _pullApprovedHomeworkScores({
    required String unitId,
    required List<AcademicUnitEntity> allUnits,
    required String subjectId,
    required List<StudentEntity> classStudents,
    required GradingSchemeEntity scheme,
  }) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final pilotRepo = ref.read(pilotOperationsRepositoryProvider);
    final expandedUnits = AcademicUnitSorter.expandAssignedUnitIds(
      directUnitIds: <String>{unitId},
      allUnits: allUnits,
    );
    final allHomeworks = await pilotRepo.watchHomeworkAssignments(widget.institutionId).first;
    final matchingHw = allHomeworks
        .where((h) => h.subjectId == subjectId && expandedUnits.contains(h.academicUnitId))
        .toList();

    if (matchingHw.isEmpty) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            s.t('لا توجد واجبات مسجلة لهذه المادة وهذا الصف بعد.', 'No homework found for this subject/class.'),
          ),
        ),
      );
      return;
    }

    final earnedByStudent = <String, double>{};
    final maxByStudent = <String, double>{};
    for (final hw in matchingHw) {
      final subs = await pilotRepo.watchHomeworkSubmissions(hw.id).first;
      for (final sub in subs) {
        if (sub.awardedScore != null &&
            (sub.gradingStatus == 'approved' || sub.gradingStatus == 'graded')) {
          earnedByStudent[sub.studentId] = (earnedByStudent[sub.studentId] ?? 0.0) + sub.awardedScore!;
          maxByStudent[sub.studentId] = (maxByStudent[sub.studentId] ?? 0.0) + hw.maxScore;
        }
      }
    }

    var updated = 0;
    setState(() {
      for (final st in classStudents) {
        final maxPts = maxByStudent[st.id] ?? 0.0;
        if (maxPts > 0) {
          final earned = earnedByStudent[st.id] ?? 0.0;
          final scaled = double.parse(((earned / maxPts) * scheme.homeworkMax).toStringAsFixed(1));
          final draft = _draftByStudentId.putIfAbsent(
            st.id,
            () => _DraftRowValues(hw: 0, cw: 0, ex: 0),
          );
          draft.hw = scaled.clamp(0.0, scheme.homeworkMax);
          updated++;
        }
      }
      if (updated > 0) {
        _dirty = true;
        _inputEpoch++;
      }
    });

    messenger.showSnackBar(
      SnackBar(
        content: Text(
          updated > 0
              ? s.t('تم سحب ومعادلة درجات الواجبات لـ $updated طالب بنجاح — اضغط «حفظ الكشف» للاعتماد ✓',
                  'Pulled homework scores for $updated student(s) ✓')
              : s.t('لا توجد تسليمات واجبات مقيّمة للطلاب في هذا الفصل بعد.',
                  'No graded homework submissions found yet.'),
        ),
      ),
    );
  }

  Future<void> _pullOmrExamScores({
    required SubjectEntity subject,
    required List<StudentEntity> classStudents,
    required GradingSchemeEntity scheme,
  }) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final allExams = await ref.read(examRepositoryProvider).watchExams(widget.institutionId).first;
    final subjectNorm = AcademicUnitSorter.normalizeArabic(subject.name);
    final matchingExams = allExams
        .where((ex) => AcademicUnitSorter.normalizeArabic(ex.subjectName) == subjectNorm)
        .toList();

    if (matchingExams.isEmpty) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            s.t('لا توجد اختبارات أتمتة مسجلة لمادة «${subject.name}» — يمكنك إدخال درجة الاختبار يدوياً مباشرة.',
                'No OMR exams found for "${subject.name}" — enter exam scores manually directly.'),
          ),
        ),
      );
      return;
    }
    if (!mounted) return;

    ExamEntity? chosenExam = matchingExams.first;
    if (matchingExams.length > 1) {
      chosenExam = await showDialog<ExamEntity>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(s.t('اختر اختبار الأتمتة لسحب درجاته', 'Select OMR Exam to Pull Scores')),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final ex in matchingExams)
                  ListTile(
                    leading: const Icon(Icons.document_scanner_outlined),
                    title: Text(ex.title, style: const TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Text('${ex.examDateIso} • ${ex.totalMarks} ${s.t("درجة", "pts")}'),
                    onTap: () => Navigator.of(ctx).pop(ex),
                  ),
              ],
            ),
          ),
        ),
      );
    }
    if (chosenExam == null) return;

    final subs = await ref.read(submissionRepositoryProvider).watchExamSubmissions(chosenExam.id).first;
    final subByStudent = <String, double>{};
    final maxByStudent = <String, double>{};
    for (final sub in subs) {
      if (!sub.studentId.startsWith('UNMATCHED:')) {
        subByStudent[sub.studentId] = sub.finalScore;
        maxByStudent[sub.studentId] = sub.totalMarks > 0 ? sub.totalMarks : chosenExam.totalMarks;
      }
    }

    var updated = 0;
    setState(() {
      for (final st in classStudents) {
        if (subByStudent.containsKey(st.id)) {
          final rawScore = subByStudent[st.id]!;
          final rawMax = maxByStudent[st.id] ?? 100.0;
          final scaled = rawMax > 0
              ? double.parse(((rawScore / rawMax) * scheme.examMax).toStringAsFixed(1))
              : rawScore;
          final draft = _draftByStudentId.putIfAbsent(
            st.id,
            () => _DraftRowValues(hw: 0, cw: 0, ex: 0),
          );
          draft
            ..ex = scaled.clamp(0.0, scheme.examMax)
            ..examSource = 'omr'
            ..linkedExamId = chosenExam!.id;
          updated++;
        }
      }
      if (updated > 0) {
        _dirty = true;
        _inputEpoch++;
      }
    });

    messenger.showSnackBar(
      SnackBar(
        content: Text(
          updated > 0
              ? s.t('تم سحب درجات اختبار «${chosenExam.title}» لـ $updated طالب — اضغط «حفظ الكشف» للاعتماد ✓',
                  'Pulled OMR scores for $updated student(s) ✓')
              : s.t('لا توجد أوراق مصححة مربوطة بطلاب هذا الفصل في الاختبار المحدد.',
                  'No matched OMR submissions found for students in this class.'),
        ),
      ),
    );
  }

  Future<void> _exportExcelTemplate({
    required SubjectEntity subject,
    required GradingSchemeEntity scheme,
    required List<StudentEntity> classStudents,
  }) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final bytes = OfflineXlsxGradebookExporter.exportManualGradebookTemplateXlsx(
        subjectName: subject.name,
        homeworkLabel: scheme.homeworkLabel,
        homeworkMax: scheme.homeworkMax,
        courseworkLabel: scheme.courseworkLabel,
        courseworkMax: scheme.courseworkMax,
        examLabel: scheme.examLabel,
        examMax: scheme.examMax,
        students: [
          for (final st in classStudents)
            (
              academicNumber: st.academicNumber,
              fullName: st.fullName,
              hw: _draftByStudentId[st.id]?.hw ?? 0.0,
              cw: _draftByStudentId[st.id]?.cw ?? 0.0,
              ex: _draftByStudentId[st.id]?.ex ?? 0.0,
              notes: _draftByStudentId[st.id]?.notes,
            ),
        ],
      );
      final safeSub = subject.name.replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), '_');
      final savePath = await FilePicker.platform.saveFile(
        dialogTitle: s.t('حفظ قالب كشف رصد الدرجات (.xlsx)', 'Save Gradebook Excel Template (.xlsx)'),
        fileName: 'SEAS_Gradebook_$safeSub.xlsx',
        bytes: bytes,
      );
      if (savePath != null && !Platform.isAndroid && !Platform.isIOS) {
        final normalized = savePath.toLowerCase().endsWith('.xlsx') ? savePath : '$savePath.xlsx';
        await File(normalized).writeAsBytes(bytes);
      }
      if (savePath != null) {
        messenger.showSnackBar(
          SnackBar(content: Text(s.t('تم تصدير قالب رصد الدرجات Excel بنجاح ✓', 'Gradebook Excel exported ✓'))),
        );
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))));
    }
  }

  Future<void> _importFromExcel({
    required List<StudentEntity> classStudents,
    required GradingSchemeEntity scheme,
  }) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const <String>['xlsx', 'csv', 'txt'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;

    try {
      final pf = picked.files.single;
      Uint8List? bytes = pf.bytes;
      if (bytes == null && pf.path != null) {
        bytes = await File(pf.path!).readAsBytes();
      }
      if (bytes == null) return;

      final imported = OfflineXlsxGradebookExporter.parseManualGradesFile(bytes);
      final byCode = <String, StudentEntity>{
        for (final st in classStudents) st.academicNumber.trim(): st,
      };

      var matched = 0;
      setState(() {
        for (final row in imported) {
          final st = byCode[row.academicNumber.trim()];
          if (st == null) continue;
          final draft = _draftByStudentId.putIfAbsent(
            st.id,
            () => _DraftRowValues(hw: 0, cw: 0, ex: 0),
          );
          if (row.homeworkScore != null) {
            draft.hw = row.homeworkScore!.clamp(0.0, scheme.homeworkMax);
          }
          if (row.courseworkScore != null) {
            draft.cw = row.courseworkScore!.clamp(0.0, scheme.courseworkMax);
          }
          if (row.examScore != null) {
            draft
              ..ex = row.examScore!.clamp(0.0, scheme.examMax)
              ..examSource = 'manual';
          }
          if (row.notes != null) draft.notes = row.notes;
          matched++;
        }
        if (matched > 0) {
          _dirty = true;
          _inputEpoch++;
        }
      });

      messenger.showSnackBar(
        SnackBar(
          content: Text(
            s.t('تم استيراد درجات $matched طالب من الملف — اضغط «حفظ واعتماد الكشف» للحفظ ✓',
                'Imported grades for $matched student(s) — click Save ✓'),
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))));
    }
  }

  Future<void> _saveBatchGrades({
    required String yearId,
    required String? termId,
    required String unitId,
    required String subjectId,
    required GradingSchemeEntity scheme,
    required List<StudentEntity> classStudents,
  }) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _saving = true);
    try {
      final entries = [
        for (final st in classStudents)
          (
            studentId: st.id,
            homeworkScore: _draftByStudentId[st.id]?.hw ?? 0.0,
            courseworkScore: _draftByStudentId[st.id]?.cw ?? 0.0,
            examScore: _draftByStudentId[st.id]?.ex ?? 0.0,
            examSource: _draftByStudentId[st.id]?.examSource ?? 'manual',
            linkedExamId: _draftByStudentId[st.id]?.linkedExamId,
            notes: _draftByStudentId[st.id]?.notes,
          ),
      ];
      final count = await ref.read(stage2IntegrationRepositoryProvider).saveStudentSubjectGradesBatch(
            institutionId: widget.institutionId,
            academicYearId: yearId,
            termId: termId,
            academicUnitId: unitId,
            subjectId: subjectId,
            teacherId: widget.currentUserId,
            scheme: scheme,
            entries: entries,
          );
      if (mounted) setState(() => _dirty = false);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            s.t('تم حفظ واعتماد درجات $count طالب في الكشف بنجاح ✓', 'Saved grades for $count student(s) ✓'),
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);
    final stuRepo = ref.watch(studentRepositoryProvider);

    return StreamBuilder<List<AcademicYearEntity>>(
      stream: instRepo.watchAcademicYears(widget.institutionId),
      builder: (context, yearSnap) {
        final years = yearSnap.data ?? const <AcademicYearEntity>[];
        final activeYear = years.isEmpty
            ? null
            : years.firstWhere(
                (y) => y.id == _selectedYearId,
                orElse: () => years.firstWhere((y) => y.isCurrent, orElse: () => years.first),
              );

        return StreamBuilder<List<AcademicTermEntity>>(
          stream: instRepo.watchTerms(widget.institutionId, academicYearId: activeYear?.id),
          builder: (context, termSnap) {
            final terms = termSnap.data ?? const <AcademicTermEntity>[];
            final activeTermId = terms.any((t) => t.id == _selectedTermId)
                ? _selectedTermId
                : (terms.isNotEmpty ? terms.first.id : null);

            return StreamBuilder<List<AcademicUnitEntity>>(
              stream: instRepo.watchAcademicUnits(widget.institutionId),
              builder: (context, unitSnap) {
                final allUnits = unitSnap.data ?? const <AcademicUnitEntity>[];
                final unitById = <String, AcademicUnitEntity>{for (final u in allUnits) u.id: u};
                return StreamBuilder<List<SubjectEntity>>(
                  stream: instRepo.watchSubjects(widget.institutionId),
                  builder: (context, subSnap) {
                    final allSubjects = subSnap.data ?? const <SubjectEntity>[];
                    return StreamBuilder<List<TeacherProfileEntity>>(
                      stream: s2Repo.watchTeacherProfiles(widget.institutionId),
                      builder: (context, profSnap) {
                        final profiles = profSnap.data ?? const <TeacherProfileEntity>[];
                        return StreamBuilder<List<TeacherAssignmentEntity>>(
                          stream: instRepo.watchTeacherAssignments(widget.institutionId),
                          builder: (context, assignSnap) {
                            final assignments = assignSnap.data ?? const <TeacherAssignmentEntity>[];

                            List<AcademicUnitEntity> allowedUnits =
                                allUnits.where((u) => u.unitLevel != 'stage').toList();
                            List<TeacherAssignmentEntity> myAssigns = const <TeacherAssignmentEntity>[];

                            if (widget.filterTeacherId != null && widget.filterTeacherId!.isNotEmpty) {
                              final myKeys = <String>{widget.filterTeacherId!};
                              for (final tp in profiles) {
                                if (tp.userId == widget.filterTeacherId || tp.id == widget.filterTeacherId) {
                                  myKeys.add(tp.id);
                                  if (tp.userId != null) myKeys.add(tp.userId!);
                                }
                              }
                              myAssigns = assignments
                                  .where((a) => a.isActive && myKeys.contains(a.teacherId))
                                  .toList();
                              final expandedIds = AcademicUnitSorter.expandAssignedUnitIds(
                                directUnitIds: myAssigns.map((a) => a.academicUnitId),
                                allUnits: allUnits,
                              );
                              allowedUnits = allowedUnits.where((u) => expandedIds.contains(u.id)).toList();
                            }

                            final activeUnit = allowedUnits.any((u) => u.id == _selectedUnitId)
                                ? allowedUnits.firstWhere((u) => u.id == _selectedUnitId)
                                : (allowedUnits.isNotEmpty ? allowedUnits.first : null);

                            List<SubjectEntity> allowedSubjects = activeUnit == null
                                ? const <SubjectEntity>[]
                                : AcademicUnitSorter.subjectsForUnit(
                                    unitId: activeUnit.id,
                                    allUnits: allUnits,
                                    allSubjects: allSubjects,
                                    deduplicateByName: true,
                                  );
                            if (allowedSubjects.isEmpty) {
                              allowedSubjects = allSubjects;
                            }
                            if (widget.filterTeacherId != null && activeUnit != null) {
                              final mySubIdsForUnit = myAssigns
                                  .where(
                                    (a) => AcademicUnitSorter.assignmentCoversUnit(
                                      assignedUnitId: a.academicUnitId,
                                      targetUnitId: activeUnit.id,
                                      unitById: unitById,
                                    ),
                                  )
                                  .map((a) => a.subjectId)
                                  .toSet();
                              final mySubNormNames = allSubjects
                                  .where((sb) => mySubIdsForUnit.contains(sb.id))
                                  .map((sb) => AcademicUnitSorter.normalizeArabic(sb.name))
                                  .toSet();
                              allowedSubjects = allowedSubjects
                                  .where(
                                    (sb) =>
                                        mySubIdsForUnit.contains(sb.id) ||
                                        mySubNormNames.contains(AcademicUnitSorter.normalizeArabic(sb.name)),
                                  )
                                  .toList();
                            }

                            final activeSubject = allowedSubjects.any((sb) => sb.id == _selectedSubjectId)
                                ? allowedSubjects.firstWhere((sb) => sb.id == _selectedSubjectId)
                                : (allowedSubjects.isNotEmpty ? allowedSubjects.first : null);

                            if (activeYear == null || activeUnit == null || activeSubject == null) {
                              return SeasModernEmptyState(
                                icon: Icons.grading_rounded,
                                title: s.t('لا توجد صفوف أو مواد متاحة لرصد الدرجات حالياً',
                                    'No assigned classes or subjects available for grade entry'),
                                subtitle: widget.filterTeacherId != null
                                    ? s.t('تظهر هنا تلقائياً الفصول والمواد المكلّف بتدريسها.',
                                        'Your assigned classes and subjects appear here automatically.')
                                    : s.t('أضف العام الدراسي والصفوف والمواد من الهيكل التعليمي للبدء.',
                                        'Configure academic year, classes, and subjects first.'),
                              );
                            }

                            return StreamBuilder<GradingSchemeEntity>(
                              stream: s2Repo.watchActiveGradingScheme(
                                widget.institutionId,
                                academicYearId: activeYear.id,
                                termId: activeTermId,
                              ),
                              builder: (context, schemeSnap) {
                                final scheme = schemeSnap.data ??
                                    GradingSchemeEntity.defaultFor(
                                      widget.institutionId,
                                      academicYearId: activeYear.id,
                                      termId: activeTermId,
                                    );

                                return StreamBuilder<List<StudentEntity>>(
                                  stream: stuRepo.watchStudents(widget.institutionId, includeArchived: false),
                                  builder: (context, stuSnap) {
                                    final allStudents = stuSnap.data ?? const <StudentEntity>[];
                                    final targetUnitIds = AcademicUnitSorter.expandAssignedUnitIds(
                                      directUnitIds: <String>{activeUnit.id},
                                      allUnits: allUnits,
                                    );
                                    final classStudents = allStudents
                                        .where(
                                          (st) =>
                                              st.academicUnitId != null &&
                                              targetUnitIds.contains(st.academicUnitId!),
                                        )
                                        .toList();

                                    return StreamBuilder<List<StudentSubjectGradeEntity>>(
                                      stream: s2Repo.watchStudentSubjectGrades(
                                        widget.institutionId,
                                        academicYearId: activeYear.id,
                                        termId: activeTermId,
                                        subjectId: activeSubject.id,
                                      ),
                                      builder: (context, gradesSnap) {
                                        final savedGrades =
                                            gradesSnap.data ?? const <StudentSubjectGradeEntity>[];
                                        for (final g in savedGrades) {
                                          if (!_dirty || !_draftByStudentId.containsKey(g.studentId)) {
                                            _draftByStudentId[g.studentId] = _DraftRowValues(
                                              hw: g.homeworkScore,
                                              cw: g.courseworkScore,
                                              ex: g.examScore,
                                              examSource: g.examSource,
                                              linkedExamId: g.linkedExamId,
                                              notes: g.notes,
                                            );
                                          }
                                        }
                                        for (final st in classStudents) {
                                          _draftByStudentId.putIfAbsent(
                                            st.id,
                                            () => _DraftRowValues(hw: 0, cw: 0, ex: 0),
                                          );
                                        }

                                        final visibleStudents = _searchQuery.trim().isEmpty
                                            ? classStudents
                                            : classStudents.where((st) {
                                                final q = AcademicUnitSorter.normalizeArabic(_searchQuery);
                                                return AcademicUnitSorter.normalizeArabic(st.fullName)
                                                        .contains(q) ||
                                                    st.academicNumber.toLowerCase().contains(q);
                                              }).toList();

                                        return Padding(
                                          padding: const EdgeInsets.all(16),
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.stretch,
                                            children: [
                                              // Top Toolbar
                                              Wrap(
                                                spacing: 10,
                                                runSpacing: 8,
                                                alignment: WrapAlignment.spaceBetween,
                                                crossAxisAlignment: WrapCrossAlignment.center,
                                                children: [
                                                  Text(
                                                    s.t('سجل رصد الدرجات اليدوي وأعمال الشهر والفصل',
                                                        'Manual Gradebook & Coursework Register'),
                                                    style: const TextStyle(
                                                      fontSize: 17,
                                                      fontWeight: FontWeight.w800,
                                                    ),
                                                  ),
                                                  Wrap(
                                                    spacing: 8,
                                                    runSpacing: 6,
                                                    children: [
                                                      if (widget.canCustomizeScheme)
                                                        OutlinedButton.icon(
                                                          onPressed: () => unawaited(
                                                            _openCustomizeSchemeDialog(
                                                              current: scheme,
                                                              yearId: activeYear.id,
                                                              termId: activeTermId,
                                                            ),
                                                          ),
                                                          icon: const Icon(Icons.tune_rounded, size: 17),
                                                          label: Text(
                                                            s.t('تسمية وتوزيع الدرجات', 'Customize Columns'),
                                                          ),
                                                        ),
                                                      OutlinedButton.icon(
                                                        onPressed: classStudents.isEmpty
                                                            ? null
                                                            : () => unawaited(
                                                                  _pullApprovedHomeworkScores(
                                                                    unitId: activeUnit.id,
                                                                    allUnits: allUnits,
                                                                    subjectId: activeSubject.id,
                                                                    classStudents: classStudents,
                                                                    scheme: scheme,
                                                                  ),
                                                                ),
                                                        icon: const Icon(Icons.menu_book_outlined, size: 17),
                                                        label: Text(s.t('سحب الواجبات', 'Pull Homework')),
                                                      ),
                                                      OutlinedButton.icon(
                                                        onPressed: classStudents.isEmpty
                                                            ? null
                                                            : () => unawaited(
                                                                  _pullOmrExamScores(
                                                                    subject: activeSubject,
                                                                    classStudents: classStudents,
                                                                    scheme: scheme,
                                                                  ),
                                                                ),
                                                        icon: const Icon(Icons.document_scanner_outlined, size: 17),
                                                        label: Text(s.t('سحب اختبار OMR', 'Pull OMR Exam')),
                                                      ),
                                                      OutlinedButton.icon(
                                                        onPressed: classStudents.isEmpty
                                                            ? null
                                                            : () => unawaited(
                                                                  _exportExcelTemplate(
                                                                    subject: activeSubject,
                                                                    scheme: scheme,
                                                                    classStudents: classStudents,
                                                                  ),
                                                                ),
                                                        icon: const Icon(Icons.download_outlined, size: 17),
                                                        label: Text(s.t('تصدير Excel', 'Export Excel')),
                                                      ),
                                                      FilledButton.tonalIcon(
                                                        onPressed: classStudents.isEmpty
                                                            ? null
                                                            : () => unawaited(
                                                                  _importFromExcel(
                                                                    classStudents: classStudents,
                                                                    scheme: scheme,
                                                                  ),
                                                                ),
                                                        icon: const Icon(Icons.upload_file_outlined, size: 17),
                                                        label: Text(s.t('رفع من Excel', 'Upload Excel')),
                                                      ),
                                                      FilledButton.icon(
                                                        onPressed: _saving || classStudents.isEmpty
                                                            ? null
                                                            : () => unawaited(
                                                                  _saveBatchGrades(
                                                                    yearId: activeYear.id,
                                                                    termId: activeTermId,
                                                                    unitId: activeUnit.id,
                                                                    subjectId: activeSubject.id,
                                                                    scheme: scheme,
                                                                    classStudents: classStudents,
                                                                  ),
                                                                ),
                                                        icon: const Icon(Icons.save_outlined, size: 18),
                                                        label: Text(
                                                          _dirty
                                                              ? s.t('حفظ واعتماد الكشف *', 'Save Register *')
                                                              : s.t('حفظ واعتماد الكشف', 'Save Register'),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ],
                                              ),
                                              const SizedBox(height: 12),

                                              // Cascading Filters + Search
                                              Wrap(
                                                spacing: 10,
                                                runSpacing: 8,
                                                children: [
                                                  SizedBox(
                                                    width: 170,
                                                    child: DropdownButtonFormField<String>(
                                                      isExpanded: true,
                                                      isDense: true,
                                                      value: activeYear.id,
                                                      decoration: InputDecoration(
                                                        labelText: s.t('العام الدراسي', 'Academic Year'),
                                                      ),
                                                      items: [
                                                        for (final y in years)
                                                          DropdownMenuItem<String>(
                                                            value: y.id,
                                                            child: Text(
                                                              y.name,
                                                              maxLines: 1,
                                                              overflow: TextOverflow.ellipsis,
                                                            ),
                                                          ),
                                                      ],
                                                      onChanged: (v) => setState(() {
                                                        _selectedYearId = v;
                                                        _selectedTermId = null;
                                                        _resetScopeDrafts();
                                                      }),
                                                    ),
                                                  ),
                                                  if (terms.isNotEmpty && activeTermId != null)
                                                    SizedBox(
                                                      width: 185,
                                                      child: DropdownButtonFormField<String>(
                                                        isExpanded: true,
                                                        isDense: true,
                                                        value: activeTermId,
                                                        decoration: InputDecoration(
                                                          labelText: s.t('الفصل الدراسي', 'Term'),
                                                        ),
                                                        items: [
                                                          for (final t in terms)
                                                            DropdownMenuItem<String>(
                                                              value: t.id,
                                                              child: Text(
                                                                t.name,
                                                                maxLines: 1,
                                                                overflow: TextOverflow.ellipsis,
                                                              ),
                                                            ),
                                                        ],
                                                        onChanged: (v) => setState(() {
                                                          _selectedTermId = v;
                                                          _resetScopeDrafts();
                                                        }),
                                                      ),
                                                    ),
                                                  SizedBox(
                                                    width: 220,
                                                    child: SeasSearchableSelect<String>(
                                                      isDense: true,
                                                      labelText: s.t('الصف / الشعبة', 'Class / Section'),
                                                      value: activeUnit.id,
                                                      options: [
                                                        for (final u in allowedUnits)
                                                          SeasSelectOption<String>(
                                                            value: u.id,
                                                            label: u.name,
                                                            subtitle: u.levelLabelAr,
                                                          ),
                                                      ],
                                                      onChanged: (v) => setState(() {
                                                        _selectedUnitId = v;
                                                        _resetScopeDrafts();
                                                      }),
                                                    ),
                                                  ),
                                                  SizedBox(
                                                    width: 210,
                                                    child: SeasSearchableSelect<String>(
                                                      isDense: true,
                                                      labelText: s.t('المادة الدراسية', 'Subject'),
                                                      value: activeSubject.id,
                                                      options: [
                                                        for (final sb in allowedSubjects)
                                                          SeasSelectOption<String>(
                                                            value: sb.id,
                                                            label: sb.name,
                                                            subtitle: sb.code,
                                                          ),
                                                      ],
                                                      onChanged: (v) => setState(() {
                                                        _selectedSubjectId = v;
                                                        _resetScopeDrafts();
                                                      }),
                                                    ),
                                                  ),
                                                  SizedBox(
                                                    width: 220,
                                                    child: TextField(
                                                      decoration: InputDecoration(
                                                        isDense: true,
                                                        prefixIcon: const Icon(Icons.search, size: 18),
                                                        hintText: s.t('ابحث باسم الطالب أو رقمه...', 'Search student...'),
                                                      ),
                                                      onChanged: (v) => setState(() => _searchQuery = v),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              const SizedBox(height: 12),

                                              // Gradebook Grid
                                              Expanded(
                                                child: classStudents.isEmpty
                                                    ? Center(
                                                        child: Text(
                                                          s.t('لا يوجد طلاب مسجلون في «${activeUnit.name}» بعد.',
                                                              'No students enrolled in "${activeUnit.name}" yet.'),
                                                          style: TextStyle(color: tokens.textSecondary),
                                                        ),
                                                      )
                                                    : Card(
                                                        child: ListView.separated(
                                                          padding: const EdgeInsets.all(12),
                                                          itemCount: visibleStudents.length + 1,
                                                          separatorBuilder: (_, __) => const Divider(height: 10),
                                                          itemBuilder: (context, idx) {
                                                            if (idx == 0) {
                                                              return Container(
                                                                padding: const EdgeInsets.symmetric(
                                                                    horizontal: 10, vertical: 8),
                                                                decoration: BoxDecoration(
                                                                  color: tokens.primaryNavy.withAlpha(20),
                                                                  borderRadius: BorderRadius.circular(8),
                                                                ),
                                                                child: Row(
                                                                  children: [
                                                                    Expanded(
                                                                      flex: 4,
                                                                      child: Text(
                                                                        s.t('الطالب (${visibleStudents.length})',
                                                                            'Student (${visibleStudents.length})'),
                                                                        style: const TextStyle(
                                                                            fontWeight: FontWeight.w800, fontSize: 12.5),
                                                                      ),
                                                                    ),
                                                                    Expanded(
                                                                      flex: 2,
                                                                      child: Text(
                                                                        '${scheme.homeworkLabel}\n(${_fmt(scheme.homeworkMax)})',
                                                                        textAlign: TextAlign.center,
                                                                        style: const TextStyle(
                                                                            fontWeight: FontWeight.w800, fontSize: 11.8),
                                                                      ),
                                                                    ),
                                                                    const SizedBox(width: 8),
                                                                    Expanded(
                                                                      flex: 2,
                                                                      child: Text(
                                                                        '${scheme.courseworkLabel}\n(${_fmt(scheme.courseworkMax)})',
                                                                        textAlign: TextAlign.center,
                                                                        style: const TextStyle(
                                                                            fontWeight: FontWeight.w800, fontSize: 11.8),
                                                                      ),
                                                                    ),
                                                                    const SizedBox(width: 8),
                                                                    Expanded(
                                                                      flex: 2,
                                                                      child: Text(
                                                                        '${scheme.examLabel}\n(${_fmt(scheme.examMax)})',
                                                                        textAlign: TextAlign.center,
                                                                        style: const TextStyle(
                                                                            fontWeight: FontWeight.w800, fontSize: 11.8),
                                                                      ),
                                                                    ),
                                                                    const SizedBox(width: 8),
                                                                    Expanded(
                                                                      flex: 2,
                                                                      child: Text(
                                                                        '${s.t("المجموع", "Total")}\n(${_fmt(scheme.maxTotalScore)})',
                                                                        textAlign: TextAlign.center,
                                                                        style: const TextStyle(
                                                                            fontWeight: FontWeight.w800, fontSize: 11.8),
                                                                      ),
                                                                    ),
                                                                  ],
                                                                ),
                                                              );
                                                            }

                                                            final st = visibleStudents[idx - 1];
                                                            final draft = _draftByStudentId[st.id]!;
                                                            final total = draft.hw + draft.cw + draft.ex;
                                                            final pct = scheme.maxTotalScore <= 0
                                                                ? 0.0
                                                                : (total / scheme.maxTotalScore) * 100.0;
                                                            final passed = pct >= scheme.passPercentage;

                                                            return Row(
                                                              children: [
                                                                Expanded(
                                                                  flex: 4,
                                                                  child: Column(
                                                                    crossAxisAlignment: CrossAxisAlignment.start,
                                                                    children: [
                                                                      Text(
                                                                        st.fullName,
                                                                        style: const TextStyle(
                                                                            fontWeight: FontWeight.w700, fontSize: 13.2),
                                                                      ),
                                                                      Text(
                                                                        '${st.academicNumber}'
                                                                        '${draft.examSource == "omr" ? " • OMR ✓" : ""}',
                                                                        style: TextStyle(
                                                                          fontSize: 11.2,
                                                                          color: draft.examSource == 'omr'
                                                                              ? tokens.tealAccent
                                                                              : tokens.textSecondary,
                                                                        ),
                                                                      ),
                                                                    ],
                                                                  ),
                                                                ),
                                                                Expanded(
                                                                  flex: 2,
                                                                  child: TextFormField(
                                                                    key: ValueKey<String>(
                                                                        'hw_${st.id}_$_inputEpoch'),
                                                                    initialValue: _fmt(draft.hw),
                                                                    textAlign: TextAlign.center,
                                                                    keyboardType:
                                                                        const TextInputType.numberWithOptions(
                                                                            decimal: true),
                                                                    decoration: const InputDecoration(
                                                                      isDense: true,
                                                                      contentPadding: EdgeInsets.symmetric(
                                                                          horizontal: 6, vertical: 8),
                                                                    ),
                                                                    onChanged: (v) {
                                                                      final p = double.tryParse(v.trim()) ?? 0.0;
                                                                      setState(() {
                                                                        draft.hw = p.clamp(0.0, scheme.homeworkMax);
                                                                        _dirty = true;
                                                                      });
                                                                    },
                                                                  ),
                                                                ),
                                                                const SizedBox(width: 8),
                                                                Expanded(
                                                                  flex: 2,
                                                                  child: TextFormField(
                                                                    key: ValueKey<String>(
                                                                        'cw_${st.id}_$_inputEpoch'),
                                                                    initialValue: _fmt(draft.cw),
                                                                    textAlign: TextAlign.center,
                                                                    keyboardType:
                                                                        const TextInputType.numberWithOptions(
                                                                            decimal: true),
                                                                    decoration: const InputDecoration(
                                                                      isDense: true,
                                                                      contentPadding: EdgeInsets.symmetric(
                                                                          horizontal: 6, vertical: 8),
                                                                    ),
                                                                    onChanged: (v) {
                                                                      final p = double.tryParse(v.trim()) ?? 0.0;
                                                                      setState(() {
                                                                        draft.cw = p.clamp(0.0, scheme.courseworkMax);
                                                                        _dirty = true;
                                                                      });
                                                                    },
                                                                  ),
                                                                ),
                                                                const SizedBox(width: 8),
                                                                Expanded(
                                                                  flex: 2,
                                                                  child: TextFormField(
                                                                    key: ValueKey<String>(
                                                                        'ex_${st.id}_$_inputEpoch'),
                                                                    initialValue: _fmt(draft.ex),
                                                                    textAlign: TextAlign.center,
                                                                    keyboardType:
                                                                        const TextInputType.numberWithOptions(
                                                                            decimal: true),
                                                                    decoration: const InputDecoration(
                                                                      isDense: true,
                                                                      contentPadding: EdgeInsets.symmetric(
                                                                          horizontal: 6, vertical: 8),
                                                                    ),
                                                                    onChanged: (v) {
                                                                      final p = double.tryParse(v.trim()) ?? 0.0;
                                                                      setState(() {
                                                                        draft
                                                                          ..ex = p.clamp(0.0, scheme.examMax)
                                                                          ..examSource = 'manual';
                                                                        _dirty = true;
                                                                      });
                                                                    },
                                                                  ),
                                                                ),
                                                                const SizedBox(width: 8),
                                                                Expanded(
                                                                  flex: 2,
                                                                  child: Column(
                                                                    children: [
                                                                      Text(
                                                                        _fmt(total),
                                                                        style: TextStyle(
                                                                          fontWeight: FontWeight.w800,
                                                                          fontSize: 13.5,
                                                                          color: passed ? tokens.success : tokens.danger,
                                                                        ),
                                                                      ),
                                                                      Text(
                                                                        '${pct.toStringAsFixed(0)}%',
                                                                        style: TextStyle(
                                                                          fontSize: 10.8,
                                                                          color: tokens.textSecondary,
                                                                        ),
                                                                      ),
                                                                    ],
                                                                  ),
                                                                ),
                                                              ],
                                                            );
                                                          },
                                                        ),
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
              },
            );
          },
        );
      },
    );
  }
}
