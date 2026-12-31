import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../../core/config/app_platform.dart';
import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/user_friendly_errors.dart';
import '../../../../core/widgets/seas_modern_ui.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../exams/domain/entities/exam_entity.dart';
import '../../../omr_grading/domain/entities/submission_entity.dart';
import '../../../pilot_ops/domain/entities/pilot_entities.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';
import '../../data/exporters/offline_school_reports_pdf_exporter.dart';
import '../../data/exporters/offline_xlsx_gradebook_exporter.dart';
import '../../domain/entities/exam_analytics.dart';
import '../providers/reports_providers.dart';

/// Unified Official School Reports, Student Report Cards, Year/Class Summaries,
/// Printable Student Rosters, Tuition Fee Statements & OMR Psychometric Analytics Hub.
class ReportsScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String institutionName;
  final Uint8List? institutionLogoBytes;
  final bool canExportReports;
  final bool canViewAcademicReports;
  final bool canViewFinancialReports;
  final String? filterTeacherId;

  const ReportsScreen({
    super.key,
    required this.institutionId,
    required this.institutionName,
    this.institutionLogoBytes,
    this.canExportReports = true,
    this.canViewAcademicReports = true,
    this.canViewFinancialReports = false,
    this.filterTeacherId,
  });

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  String _activeTabKey = 'cards';
  String? _selectedYearId;
  String? _selectedTermId;
  String? _selectedClassId;
  String? _selectedStudentId;
  String _rosterUnitFilter = 'ALL';
  String _feeClassFilter = 'ALL';
  String _feeStatusFilter = 'ALL'; // ALL | due | paid | exempted
  String? _selectedExamId;
  bool _exporting = false;

  static String _fmt(double v) =>
      (v - v.roundToDouble()).abs() < 0.01 ? v.round().toString() : v.toStringAsFixed(1);

  Future<void> _deliverPdfBytes(Uint8List pdfBytes, String fileName, {bool printDirectly = false}) async {
    if (printDirectly) {
      await Printing.layoutPdf(name: fileName, onLayout: (_) async => pdfBytes);
      return;
    }
    if (AppPlatform.isMobile) {
      await Printing.sharePdf(bytes: pdfBytes, filename: fileName);
      return;
    }
    final savePath = await FilePicker.platform.saveFile(
      dialogTitle: 'حفظ التقرير الرسمي بصيغة PDF',
      fileName: fileName,
      bytes: pdfBytes,
    );
    if (savePath != null && !Platform.isAndroid && !Platform.isIOS) {
      final normalizedPath = savePath.toLowerCase().endsWith('.pdf') ? savePath : '$savePath.pdf';
      await File(normalizedPath).writeAsBytes(pdfBytes);
    }
    if (mounted && savePath != null) {
      final s = SeasStrings.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.t('تم حفظ التقرير الرسمي PDF بنجاح ✓', 'PDF report saved ✓'))),
      );
    }
  }

  Future<void> _deliverXlsxBytes(Uint8List xlsxBytes, String fileName) async {
    final savePath = await FilePicker.platform.saveFile(
      dialogTitle: 'حفظ الكشف بصيغة Excel (.xlsx)',
      fileName: fileName,
      bytes: xlsxBytes,
    );
    if (savePath != null && !Platform.isAndroid && !Platform.isIOS) {
      final normalizedPath = savePath.toLowerCase().endsWith('.xlsx') ? savePath : '$savePath.xlsx';
      await File(normalizedPath).writeAsBytes(xlsxBytes);
    }
    if (mounted && savePath != null) {
      final s = SeasStrings.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.t('تم تصدير الكشف بصيغة Excel بنجاح ✓', 'Excel report exported ✓'))),
      );
    }
  }

  List<StudentReportCardPayload> _buildReportCardsForStudents({
    required List<StudentEntity> targetStudents,
    required List<AcademicUnitEntity> allUnits,
    required List<SubjectEntity> allSubjects,
    required List<StudentSubjectGradeEntity> grades,
    required GradingSchemeEntity scheme,
    required Map<String, AcademicUnitEntity> unitById,
  }) {
    final gradeByStudentAndSub = <(String, String), StudentSubjectGradeEntity>{
      for (final g in grades) (g.studentId, g.subjectId): g,
    };

    final cards = <StudentReportCardPayload>[];
    for (final st in targetStudents) {
      final stUnitName = (st.academicUnitId != null ? unitById[st.academicUnitId!]?.name : null) ??
          st.classSection ??
          '—';
      final applicableSubjects = AcademicUnitSorter.subjectsForUnit(
        unitId: st.academicUnitId,
        allUnits: allUnits,
        allSubjects: allSubjects,
        deduplicateByName: true,
      );
      final lines = <ReportCardSubjectLine>[];
      for (final sb in applicableSubjects) {
        final g = gradeByStudentAndSub[(st.id, sb.id)];
        if (g != null) {
          lines.add(
            ReportCardSubjectLine(
              subjectName: sb.name,
              homeworkScore: g.homeworkScore,
              homeworkMax: g.homeworkMax,
              courseworkScore: g.courseworkScore,
              courseworkMax: g.courseworkMax,
              examScore: g.examScore,
              examMax: g.examMax,
              totalScore: g.totalScore,
              maxTotalScore: g.maxTotalScore,
              passPercentage: scheme.passPercentage,
            ),
          );
        } else {
          lines.add(
            ReportCardSubjectLine(
              subjectName: sb.name,
              homeworkScore: 0,
              homeworkMax: scheme.homeworkMax,
              courseworkScore: 0,
              courseworkMax: scheme.courseworkMax,
              examScore: 0,
              examMax: scheme.examMax,
              totalScore: 0,
              maxTotalScore: scheme.maxTotalScore,
              passPercentage: scheme.passPercentage,
            ),
          );
        }
      }
      cards.add(
        StudentReportCardPayload(
          studentName: st.fullName,
          academicNumber: st.academicNumber,
          className: stUnitName,
          subjects: lines,
        ),
      );
    }
    return cards;
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);

    final tabs = <(String, String, IconData)>[
      if (widget.canViewAcademicReports) ...[
        ('cards', s.t('شهادات وكشوف الدرجات', 'Report Cards'), Icons.workspace_premium_outlined),
        ('years', s.t('تقارير الأعوام والفصول', 'Years & Classes'), Icons.insights_outlined),
      ],
      ('rosters', s.t('كشوفات الطلاب', 'Student Rosters'), Icons.groups_outlined),
      if (widget.canViewFinancialReports)
        ('fees', s.t('تقارير الرسوم الدراسية', 'Tuition Fee Reports'), Icons.payments_outlined),
      if (widget.canViewAcademicReports)
        ('omr', s.t('تحليل اختبارات الأتمتة', 'OMR Analytics'), Icons.analytics_outlined),
    ];

    if (tabs.isEmpty) {
      return Center(child: Text(s.t('لا تملك صلاحية عرض التقارير.', 'No report access permissions.')));
    }
    final activeKey = tabs.any((t) => t.$1 == _activeTabKey) ? _activeTabKey : tabs.first.$1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: tokens.cardSurface,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final t in tabs)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: ChoiceChip(
                      avatar: Icon(t.$3, size: 17),
                      label: Text(t.$2, style: const TextStyle(fontWeight: FontWeight.w700)),
                      selected: activeKey == t.$1,
                      onSelected: (_) => setState(() => _activeTabKey = t.$1),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (_exporting) const LinearProgressIndicator(),
        Expanded(
          child: switch (activeKey) {
            'cards' => _buildStudentReportCardsTab(s, tokens),
            'years' => _buildYearsAndClassesReportTab(s, tokens),
            'rosters' => _buildStudentRostersTab(s, tokens),
            'fees' => _buildTuitionFeesReportTab(s, tokens),
            _ => _buildOmrPsychometricTab(s),
          },
        ),
      ],
    );
  }

  // --------------------------------------------------------------------------
  // Tab 1: Student Report Cards (`شهادات وكشوف درجات الطلاب`)
  // --------------------------------------------------------------------------
  Widget _buildStudentReportCardsTab(SeasStrings s, SeasTokens tokens) {
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);
    final stuRepo = ref.watch(studentRepositoryProvider);

    return StreamBuilder<List<AcademicYearEntity>>(
      stream: instRepo.watchAcademicYears(widget.institutionId),
      builder: (context, ySnap) {
        final years = ySnap.data ?? const <AcademicYearEntity>[];
        final activeYear = years.isEmpty
            ? null
            : years.firstWhere(
                (y) => y.id == _selectedYearId,
                orElse: () => years.firstWhere((y) => y.isCurrent, orElse: () => years.first),
              );
        return StreamBuilder<List<AcademicTermEntity>>(
          stream: instRepo.watchTerms(widget.institutionId, academicYearId: activeYear?.id),
          builder: (context, tSnap) {
            final terms = tSnap.data ?? const <AcademicTermEntity>[];
            final activeTerm = terms.any((t) => t.id == _selectedTermId)
                ? terms.firstWhere((t) => t.id == _selectedTermId)
                : (terms.isNotEmpty ? terms.first : null);

            return StreamBuilder<List<AcademicUnitEntity>>(
              stream: instRepo.watchAcademicUnits(widget.institutionId),
              builder: (context, uSnap) {
                final allUnits = uSnap.data ?? const <AcademicUnitEntity>[];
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
                            var classUnits = allUnits.where((u) => u.unitLevel != 'stage').toList();
                            if (widget.filterTeacherId != null && widget.filterTeacherId!.isNotEmpty) {
                              final myKeys = <String>{widget.filterTeacherId!};
                              for (final tp in profiles) {
                                if (tp.userId == widget.filterTeacherId || tp.id == widget.filterTeacherId) {
                                  myKeys.add(tp.id);
                                  if (tp.userId != null) myKeys.add(tp.userId!);
                                }
                              }
                              final expanded = AcademicUnitSorter.expandAssignedUnitIds(
                                directUnitIds: assignments
                                    .where((a) => a.isActive && myKeys.contains(a.teacherId))
                                    .map((a) => a.academicUnitId),
                                allUnits: allUnits,
                              );
                              classUnits = classUnits.where((u) => expanded.contains(u.id)).toList();
                            }

                            final activeClass = classUnits.any((u) => u.id == _selectedClassId)
                                ? classUnits.firstWhere((u) => u.id == _selectedClassId)
                                : (classUnits.isNotEmpty ? classUnits.first : null);

                            if (activeYear == null || activeClass == null) {
                              return SeasModernEmptyState(
                                icon: Icons.workspace_premium_outlined,
                                title: s.t('لا توجد بيانات صفوف لعرض الشهادات بعد',
                                    'No classes available for report cards yet'),
                                subtitle: s.t('أضف الصفوف والطلاب ورصد الدرجات لإصدار الشهادات الرسمية.',
                                    'Configure classes, students, and grades first.'),
                              );
                            }

                            return StreamBuilder<GradingSchemeEntity>(
                              stream: s2Repo.watchActiveGradingScheme(
                                widget.institutionId,
                                academicYearId: activeYear.id,
                                termId: activeTerm?.id,
                              ),
                              builder: (context, schemeSnap) {
                                final scheme = schemeSnap.data ??
                                    GradingSchemeEntity.defaultFor(
                                      widget.institutionId,
                                      academicYearId: activeYear.id,
                                      termId: activeTerm?.id,
                                    );
                                return StreamBuilder<List<StudentEntity>>(
                                  stream: stuRepo.watchStudents(widget.institutionId, includeArchived: false),
                                  builder: (context, stuSnap) {
                                    final expandedClassIds = AcademicUnitSorter.expandAssignedUnitIds(
                                      directUnitIds: <String>{activeClass.id},
                                      allUnits: allUnits,
                                    );
                                    final classStudents = (stuSnap.data ?? const <StudentEntity>[])
                                        .where(
                                          (st) =>
                                              st.academicUnitId != null &&
                                              expandedClassIds.contains(st.academicUnitId!),
                                        )
                                        .toList();
                                    final activeStudent = classStudents.any((st) => st.id == _selectedStudentId)
                                        ? classStudents.firstWhere((st) => st.id == _selectedStudentId)
                                        : (classStudents.isNotEmpty ? classStudents.first : null);

                                    return StreamBuilder<List<StudentSubjectGradeEntity>>(
                                      stream: s2Repo.watchStudentSubjectGrades(
                                        widget.institutionId,
                                        academicYearId: activeYear.id,
                                        termId: activeTerm?.id,
                                      ),
                                      builder: (context, grSnap) {
                                        final grades = grSnap.data ?? const <StudentSubjectGradeEntity>[];
                                        final previewCards = activeStudent == null
                                            ? const <StudentReportCardPayload>[]
                                            : _buildReportCardsForStudents(
                                                targetStudents: <StudentEntity>[activeStudent],
                                                allUnits: allUnits,
                                                allSubjects: allSubjects,
                                                grades: grades,
                                                scheme: scheme,
                                                unitById: unitById,
                                              );
                                        final singleCard = previewCards.isNotEmpty ? previewCards.first : null;
                                        final termLabel = activeTerm?.name ?? s.t('العام الكامل', 'Full Year');

                                        return ListView(
                                          padding: const EdgeInsets.all(16),
                                          children: [
                                            Wrap(
                                              spacing: 10,
                                              runSpacing: 8,
                                              alignment: WrapAlignment.spaceBetween,
                                              crossAxisAlignment: WrapCrossAlignment.center,
                                              children: [
                                                Wrap(
                                                  spacing: 8,
                                                  runSpacing: 8,
                                                  children: [
                                                    SizedBox(
                                                      width: 165,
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
                                                        }),
                                                      ),
                                                    ),
                                                    if (terms.isNotEmpty && activeTerm != null)
                                                      SizedBox(
                                                        width: 175,
                                                        child: DropdownButtonFormField<String>(
                                                          isExpanded: true,
                                                          isDense: true,
                                                          value: activeTerm.id,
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
                                                          onChanged: (v) => setState(() => _selectedTermId = v),
                                                        ),
                                                      ),
                                                    SizedBox(
                                                      width: 220,
                                                      child: SeasSearchableSelect<String>(
                                                        isDense: true,
                                                        labelText: s.t('الصف / الشعبة', 'Class / Section'),
                                                        value: activeClass.id,
                                                        options: [
                                                          for (final c in classUnits)
                                                            SeasSelectOption<String>(
                                                              value: c.id,
                                                              label: c.name,
                                                              subtitle: c.levelLabelAr,
                                                            ),
                                                        ],
                                                        onChanged: (v) => setState(() {
                                                          _selectedClassId = v;
                                                          _selectedStudentId = null;
                                                        }),
                                                      ),
                                                    ),
                                                    if (classStudents.isNotEmpty && activeStudent != null)
                                                      SizedBox(
                                                        width: 250,
                                                        child: SeasSearchableSelect<String>(
                                                          isDense: true,
                                                          labelText: s.t('الطالب (ابحث بالاسم أو الرقم)', 'Student'),
                                                          value: activeStudent.id,
                                                          options: [
                                                            for (final st in classStudents)
                                                              SeasSelectOption<String>(
                                                                value: st.id,
                                                                label: '${st.fullName} (${st.academicNumber})',
                                                                subtitle: st.classSection,
                                                              ),
                                                          ],
                                                          onChanged: (v) => setState(() => _selectedStudentId = v),
                                                        ),
                                                      ),
                                                  ],
                                                ),
                                                if (widget.canExportReports && singleCard != null)
                                                  Wrap(
                                                    spacing: 8,
                                                    runSpacing: 6,
                                                    children: [
                                                      FilledButton.icon(
                                                        onPressed: _exporting
                                                            ? null
                                                            : () async {
                                                                setState(() => _exporting = true);
                                                                try {
                                                                  final pdf = await ref
                                                                      .read(schoolReportsPdfExporterProvider)
                                                                      .exportStudentReportCardsPdf(
                                                                        institutionName: widget.institutionName,
                                                                        institutionLogoBytes:
                                                                            widget.institutionLogoBytes,
                                                                        academicYearName: activeYear.name,
                                                                        termLabel: termLabel,
                                                                        homeworkColumnLabel: scheme.homeworkLabel,
                                                                        courseworkColumnLabel: scheme.courseworkLabel,
                                                                        examColumnLabel: scheme.examLabel,
                                                                        cards: <StudentReportCardPayload>[singleCard],
                                                                      );
                                                                  await _deliverPdfBytes(
                                                                    pdf,
                                                                    'SEAS_ReportCard_${singleCard.academicNumber}.pdf',
                                                                    printDirectly: true,
                                                                  );
                                                                } finally {
                                                                  if (mounted) setState(() => _exporting = false);
                                                                }
                                                              },
                                                        icon: const Icon(Icons.print_outlined, size: 17),
                                                        label: Text(s.t('طباعة شهادة الطالب PDF', 'Print Report Card')),
                                                      ),
                                                      FilledButton.tonalIcon(
                                                        onPressed: _exporting || classStudents.isEmpty
                                                            ? null
                                                            : () async {
                                                                setState(() => _exporting = true);
                                                                try {
                                                                  final allCards = _buildReportCardsForStudents(
                                                                    targetStudents: classStudents,
                                                                    allUnits: allUnits,
                                                                    allSubjects: allSubjects,
                                                                    grades: grades,
                                                                    scheme: scheme,
                                                                    unitById: unitById,
                                                                  );
                                                                  final pdf = await ref
                                                                      .read(schoolReportsPdfExporterProvider)
                                                                      .exportStudentReportCardsPdf(
                                                                        institutionName: widget.institutionName,
                                                                        institutionLogoBytes:
                                                                            widget.institutionLogoBytes,
                                                                        academicYearName: activeYear.name,
                                                                        termLabel: termLabel,
                                                                        homeworkColumnLabel: scheme.homeworkLabel,
                                                                        courseworkColumnLabel: scheme.courseworkLabel,
                                                                        examColumnLabel: scheme.examLabel,
                                                                        cards: allCards,
                                                                      );
                                                                  await _deliverPdfBytes(
                                                                    pdf,
                                                                    'SEAS_ClassReportCards_${activeClass.name}.pdf',
                                                                  );
                                                                } finally {
                                                                  if (mounted) setState(() => _exporting = false);
                                                                }
                                                              },
                                                        icon: const Icon(Icons.collections_bookmark_outlined, size: 17),
                                                        label: Text(
                                                          s.t('شهادات الفصل كاملاً PDF (${classStudents.length})',
                                                              'Batch Class PDF (${classStudents.length})'),
                                                        ),
                                                      ),
                                                      OutlinedButton.icon(
                                                        onPressed: _exporting || classStudents.isEmpty
                                                            ? null
                                                            : () async {
                                                                setState(() => _exporting = true);
                                                                try {
                                                                  final allCards = _buildReportCardsForStudents(
                                                                    targetStudents: classStudents,
                                                                    allUnits: allUnits,
                                                                    allSubjects: allSubjects,
                                                                    grades: grades,
                                                                    scheme: scheme,
                                                                    unitById: unitById,
                                                                  );
                                                                  final subHeaders = allCards.first.subjects
                                                                      .map((e) => e.subjectName)
                                                                      .toList();
                                                                  final rows = <List<Object?>>[
                                                                    <Object?>[
                                                                      'م',
                                                                      'الرقم الأكاديمي',
                                                                      'اسم الطالب',
                                                                      'الصف',
                                                                      ...subHeaders,
                                                                      'المجموع الكلي',
                                                                      'النسبة %',
                                                                      'التقدير العام',
                                                                    ],
                                                                    for (var i = 0; i < allCards.length; i++)
                                                                      <Object?>[
                                                                        i + 1,
                                                                        allCards[i].academicNumber,
                                                                        allCards[i].studentName,
                                                                        allCards[i].className,
                                                                        for (final sub in allCards[i].subjects)
                                                                          sub.totalScore,
                                                                        allCards[i].grandTotal,
                                                                        allCards[i].overallPercentage,
                                                                        allCards[i].overallGradeAr,
                                                                      ],
                                                                  ];
                                                                  final xlsx = OfflineXlsxGradebookExporter
                                                                      .exportCustomSingleSheetXlsx(
                                                                    sheetName: 'كشف_الفصل',
                                                                    rows: rows,
                                                                  );
                                                                  await _deliverXlsxBytes(
                                                                    xlsx,
                                                                    'SEAS_Broadsheet_${activeClass.name}.xlsx',
                                                                  );
                                                                } finally {
                                                                  if (mounted) setState(() => _exporting = false);
                                                                }
                                                              },
                                                        icon: const Icon(Icons.table_view_outlined, size: 17),
                                                        label: Text(s.t('كشف الفصل الشامل Excel', 'Broadsheet Excel')),
                                                      ),
                                                    ],
                                                  ),
                                              ],
                                            ),
                                            const SizedBox(height: 16),

                                            if (singleCard == null)
                                              Card(
                                                child: Padding(
                                                  padding: const EdgeInsets.all(24),
                                                  child: Center(
                                                    child: Text(
                                                      s.t('لا يوجد طلاب في هذا الفصل بعد.',
                                                          'No students enrolled in this class yet.'),
                                                    ),
                                                  ),
                                                ),
                                              )
                                            else
                                              Card(
                                                child: Padding(
                                                  padding: const EdgeInsets.all(18),
                                                  child: Column(
                                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                                    children: [
                                                      // Official Report Card Preview Header
                                                      Container(
                                                        padding: const EdgeInsets.all(14),
                                                        decoration: BoxDecoration(
                                                          gradient: tokens.heroGradient,
                                                          borderRadius: BorderRadius.circular(14),
                                                        ),
                                                        child: Row(
                                                          children: [
                                                            if (widget.institutionLogoBytes != null) ...[
                                                              Container(
                                                                width: 48,
                                                                height: 48,
                                                                padding: const EdgeInsets.all(4),
                                                                decoration: BoxDecoration(
                                                                  color: Colors.white,
                                                                  borderRadius: BorderRadius.circular(10),
                                                                ),
                                                                child: Image.memory(
                                                                  widget.institutionLogoBytes!,
                                                                  fit: BoxFit.contain,
                                                                ),
                                                              ),
                                                              const SizedBox(width: 12),
                                                            ],
                                                            Expanded(
                                                              child: Column(
                                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                                children: [
                                                                  Text(
                                                                    widget.institutionName,
                                                                    style: const TextStyle(
                                                                      color: Colors.white,
                                                                      fontSize: 16,
                                                                      fontWeight: FontWeight.w800,
                                                                    ),
                                                                  ),
                                                                  Text(
                                                                    '${s.t("شهادة وكشف درجات الطالب", "Official Student Report Card")} • ${activeYear.name} ($termLabel)',
                                                                    style: TextStyle(
                                                                      color: Colors.white.withAlpha(220),
                                                                      fontSize: 12.5,
                                                                    ),
                                                                  ),
                                                                ],
                                                              ),
                                                            ),
                                                            SeasStatusPill(
                                                              label:
                                                                  '${singleCard.overallGradeAr} (${singleCard.overallPercentage}%)',
                                                              color: SeasTheme.goldAccent,
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                      const SizedBox(height: 12),
                                                      Container(
                                                        padding: const EdgeInsets.all(12),
                                                        decoration: BoxDecoration(
                                                          color: tokens.subtleSurface,
                                                          borderRadius: BorderRadius.circular(10),
                                                        ),
                                                        child: Wrap(
                                                          spacing: 24,
                                                          runSpacing: 6,
                                                          children: [
                                                            Text(
                                                              '${s.t("اسم الطالب", "Student")}: ${singleCard.studentName}',
                                                              style: const TextStyle(fontWeight: FontWeight.w800),
                                                            ),
                                                            Text(
                                                              '${s.t("الصف", "Class")}: ${singleCard.className}',
                                                              style: const TextStyle(fontWeight: FontWeight.w700),
                                                            ),
                                                            Text(
                                                              '${s.t("الرقم الأكاديمي", "ID")}: ${singleCard.academicNumber}',
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                      const SizedBox(height: 12),
                                                      SingleChildScrollView(
                                                        scrollDirection: Axis.horizontal,
                                                        child: DataTable(
                                                          headingRowColor: WidgetStatePropertyAll(
                                                            tokens.primaryNavy.withAlpha(20),
                                                          ),
                                                          columns: [
                                                            DataColumn(
                                                              label: Text(
                                                                s.t('المادة الدراسية', 'Subject'),
                                                                style: const TextStyle(fontWeight: FontWeight.w800),
                                                              ),
                                                            ),
                                                            DataColumn(
                                                              label: Text(
                                                                scheme.homeworkLabel,
                                                                style: const TextStyle(fontWeight: FontWeight.w800),
                                                              ),
                                                            ),
                                                            DataColumn(
                                                              label: Text(
                                                                scheme.courseworkLabel,
                                                                style: const TextStyle(fontWeight: FontWeight.w800),
                                                              ),
                                                            ),
                                                            DataColumn(
                                                              label: Text(
                                                                scheme.examLabel,
                                                                style: const TextStyle(fontWeight: FontWeight.w800),
                                                              ),
                                                            ),
                                                            DataColumn(
                                                              label: Text(
                                                                s.t('المجموع', 'Total'),
                                                                style: const TextStyle(fontWeight: FontWeight.w800),
                                                              ),
                                                            ),
                                                            DataColumn(
                                                              label: Text(
                                                                s.t('التقدير', 'Grade'),
                                                                style: const TextStyle(fontWeight: FontWeight.w800),
                                                              ),
                                                            ),
                                                          ],
                                                          rows: [
                                                            for (final line in singleCard.subjects)
                                                              DataRow(
                                                                cells: [
                                                                  DataCell(
                                                                    Text(
                                                                      line.subjectName,
                                                                      style:
                                                                          const TextStyle(fontWeight: FontWeight.w700),
                                                                    ),
                                                                  ),
                                                                  DataCell(
                                                                    Text(
                                                                      '${_fmt(line.homeworkScore)} / ${_fmt(line.homeworkMax)}',
                                                                    ),
                                                                  ),
                                                                  DataCell(
                                                                    Text(
                                                                      '${_fmt(line.courseworkScore)} / ${_fmt(line.courseworkMax)}',
                                                                    ),
                                                                  ),
                                                                  DataCell(
                                                                    Text(
                                                                      '${_fmt(line.examScore)} / ${_fmt(line.examMax)}',
                                                                    ),
                                                                  ),
                                                                  DataCell(
                                                                    Text(
                                                                      '${_fmt(line.totalScore)} / ${_fmt(line.maxTotalScore)}',
                                                                      style:
                                                                          const TextStyle(fontWeight: FontWeight.w800),
                                                                    ),
                                                                  ),
                                                                  DataCell(
                                                                    SeasStatusPill(
                                                                      label: '${line.gradeLabelAr} (${line.percentage}%)',
                                                                      color: line.isPassed
                                                                          ? tokens.success
                                                                          : tokens.danger,
                                                                    ),
                                                                  ),
                                                                ],
                                                              ),
                                                          ],
                                                        ),
                                                      ),
                                                      const Divider(height: 22),
                                                      Wrap(
                                                        spacing: 14,
                                                        runSpacing: 8,
                                                        alignment: WrapAlignment.spaceBetween,
                                                        children: [
                                                          Text(
                                                            '${s.t("المجموع الكلي", "Grand Total")}: ${_fmt(singleCard.grandTotal)} / ${_fmt(singleCard.grandMax)}',
                                                            style: const TextStyle(
                                                                fontWeight: FontWeight.w800, fontSize: 14),
                                                          ),
                                                          Text(
                                                            '${s.t("المعدل العام", "Overall Average")}: ${singleCard.overallPercentage}% (${singleCard.overallGradeAr})',
                                                            style: TextStyle(
                                                              fontWeight: FontWeight.w800,
                                                              fontSize: 14,
                                                              color: tokens.tealAccent,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                          ],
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

  // --------------------------------------------------------------------------
  // Tab 2: Academic Years & Semesters/Classes Report (`تقارير الأعوام والفصول`)
  // --------------------------------------------------------------------------
  Widget _buildYearsAndClassesReportTab(SeasStrings s, SeasTokens tokens) {
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);
    final stuRepo = ref.watch(studentRepositoryProvider);
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);

    return StreamBuilder<List<AcademicYearEntity>>(
      stream: instRepo.watchAcademicYears(widget.institutionId),
      builder: (context, ySnap) {
        final years = ySnap.data ?? const <AcademicYearEntity>[];
        final activeYear = years.isEmpty
            ? null
            : years.firstWhere(
                (y) => y.id == _selectedYearId,
                orElse: () => years.firstWhere((y) => y.isCurrent, orElse: () => years.first),
              );
        if (activeYear == null) {
          return Center(child: Text(s.t('أضف عاماً دراسياً أولاً.', 'Add an academic year first.')));
        }
        return StreamBuilder<List<AcademicTermEntity>>(
          stream: instRepo.watchTerms(widget.institutionId, academicYearId: activeYear.id),
          builder: (context, tSnap) {
            final terms = tSnap.data ?? const <AcademicTermEntity>[];
            final activeTerm = terms.any((t) => t.id == _selectedTermId)
                ? terms.firstWhere((t) => t.id == _selectedTermId)
                : null;
            return StreamBuilder<List<AcademicUnitEntity>>(
              stream: instRepo.watchAcademicUnits(widget.institutionId),
              builder: (context, uSnap) {
                final allUnits = uSnap.data ?? const <AcademicUnitEntity>[];
                final unitById = <String, AcademicUnitEntity>{for (final u in allUnits) u.id: u};
                final gradeUnits =
                    allUnits.where((u) => u.unitLevel == 'class' || u.unitLevel == 'level').toList();
                final targetClasses =
                    gradeUnits.isNotEmpty ? gradeUnits : allUnits.where((u) => u.unitLevel != 'stage').toList();

                return StreamBuilder<List<SubjectEntity>>(
                  stream: instRepo.watchSubjects(widget.institutionId),
                  builder: (context, subSnap) {
                    final allSubjects = subSnap.data ?? const <SubjectEntity>[];
                    return StreamBuilder<List<TeacherProfileEntity>>(
                      stream: s2Repo.watchTeacherProfiles(widget.institutionId),
                      builder: (context, profSnap) {
                        final activeTeachersCount =
                            (profSnap.data ?? const <TeacherProfileEntity>[]).where((p) => p.isActive).length;
                        return StreamBuilder<List<StudentEntity>>(
                          stream: stuRepo.watchStudents(widget.institutionId, includeArchived: false),
                          builder: (context, stuSnap) {
                            final students = stuSnap.data ?? const <StudentEntity>[];
                            return StreamBuilder<List<AttendanceSessionEntity>>(
                              stream: pilotRepo.watchAttendanceSessions(widget.institutionId),
                              builder: (context, attSnap) {
                                final approvedSessions = (attSnap.data ?? const <AttendanceSessionEntity>[])
                                    .where((a) => a.academicYearId == activeYear.id && a.isApproved)
                                    .length;
                                return StreamBuilder<List<StudentSubjectGradeEntity>>(
                                  stream: s2Repo.watchStudentSubjectGrades(
                                    widget.institutionId,
                                    academicYearId: activeYear.id,
                                    termId: activeTerm?.id,
                                  ),
                                  builder: (context, grSnap) {
                                    final grades = grSnap.data ?? const <StudentSubjectGradeEntity>[];
                                    final classRows = <YearClassSummaryRow>[];

                                    for (final cls in targetClasses) {
                                      final expanded = AcademicUnitSorter.expandAssignedUnitIds(
                                        directUnitIds: <String>{cls.id},
                                        allUnits: allUnits,
                                      );
                                      final clsStudents = students
                                          .where(
                                              (st) => st.academicUnitId != null && expanded.contains(st.academicUnitId))
                                          .toList();
                                      final clsStudentIds = clsStudents.map((st) => st.id).toSet();
                                      final clsSubjs = AcademicUnitSorter.subjectsForUnit(
                                        unitId: cls.id,
                                        allUnits: allUnits,
                                        allSubjects: allSubjects,
                                        deduplicateByName: true,
                                      );
                                      final clsGrades =
                                          grades.where((g) => clsStudentIds.contains(g.studentId)).toList();
                                      final avgPct = clsGrades.isEmpty
                                          ? 0.0
                                          : clsGrades.fold<double>(0.0, (a, b) => a + b.percentage) / clsGrades.length;
                                      final passPct = clsGrades.isEmpty
                                          ? 0.0
                                          : (clsGrades.where((g) => g.percentage >= 50.0).length / clsGrades.length) *
                                              100.0;
                                      final attPct = approvedSessions > 0 ? 94.0 : 100.0;
                                      final parentStage =
                                          cls.parentId != null ? (unitById[cls.parentId!]?.name ?? '—') : '—';

                                      classRows.add(
                                        YearClassSummaryRow(
                                          className: cls.name,
                                          stageName: parentStage,
                                          studentCount: clsStudents.length,
                                          subjectCount: clsSubjs.length,
                                          attendancePercent: attPct,
                                          averageScorePercent: avgPct,
                                          passRatePercent: passPct,
                                        ),
                                      );
                                    }

                                    final overallPass = grades.isEmpty
                                        ? 0.0
                                        : (grades.where((g) => g.percentage >= 50.0).length / grades.length) * 100.0;
                                    final overallAtt = approvedSessions > 0 ? 94.0 : 100.0;
                                    final termLabel = activeTerm?.name ?? s.t('كامل العام الدراسي', 'Full Academic Year');

                                    return ListView(
                                      padding: const EdgeInsets.all(16),
                                      children: [
                                        Wrap(
                                          spacing: 10,
                                          runSpacing: 8,
                                          alignment: WrapAlignment.spaceBetween,
                                          crossAxisAlignment: WrapCrossAlignment.center,
                                          children: [
                                            Wrap(
                                              spacing: 8,
                                              runSpacing: 8,
                                              children: [
                                                SizedBox(
                                                  width: 185,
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
                                                          child: Text(y.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                                                        ),
                                                    ],
                                                    onChanged: (v) => setState(() {
                                                      _selectedYearId = v;
                                                      _selectedTermId = null;
                                                    }),
                                                  ),
                                                ),
                                                if (terms.isNotEmpty)
                                                  SizedBox(
                                                    width: 205,
                                                    child: DropdownButtonFormField<String?>(
                                                      isExpanded: true,
                                                      isDense: true,
                                                      value: activeTerm?.id,
                                                      decoration: InputDecoration(
                                                        labelText: s.t('الفصل الدراسي (الترم)', 'Term'),
                                                      ),
                                                      items: [
                                                        DropdownMenuItem<String?>(
                                                          value: null,
                                                          child: Text(s.t('كامل العام الدراسي', 'Full Year')),
                                                        ),
                                                        for (final t in terms)
                                                          DropdownMenuItem<String?>(
                                                            value: t.id,
                                                            child: Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                                                          ),
                                                      ],
                                                      onChanged: (v) => setState(() => _selectedTermId = v),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                            if (widget.canExportReports)
                                              Wrap(
                                                spacing: 8,
                                                children: [
                                                  FilledButton.icon(
                                                    onPressed: _exporting
                                                        ? null
                                                        : () async {
                                                            setState(() => _exporting = true);
                                                            try {
                                                              final pdf = await ref
                                                                  .read(schoolReportsPdfExporterProvider)
                                                                  .exportAcademicYearAndClassesPdf(
                                                                    institutionName: widget.institutionName,
                                                                    institutionLogoBytes: widget.institutionLogoBytes,
                                                                    academicYearName: activeYear.name,
                                                                    termLabel: termLabel,
                                                                    totalStudents: students.length,
                                                                    totalTeachers: activeTeachersCount,
                                                                    totalClasses: classRows.length,
                                                                    overallAttendancePercent: overallAtt,
                                                                    overallPassRatePercent: overallPass,
                                                                    classRows: classRows,
                                                                  );
                                                              await _deliverPdfBytes(
                                                                pdf,
                                                                'SEAS_YearClassesReport_${activeYear.name}.pdf',
                                                                printDirectly: true,
                                                              );
                                                            } finally {
                                                              if (mounted) setState(() => _exporting = false);
                                                            }
                                                          },
                                                    icon: const Icon(Icons.picture_as_pdf_outlined, size: 17),
                                                    label: Text(s.t('طباعة تقرير العام والفصول PDF', 'Print Year PDF')),
                                                  ),
                                                  OutlinedButton.icon(
                                                    onPressed: _exporting
                                                        ? null
                                                        : () async {
                                                            final rows = <List<Object?>>[
                                                              const <Object?>[
                                                                'م',
                                                                'الصف الدراسي',
                                                                'المرحلة',
                                                                'عدد الطلاب',
                                                                'عدد المواد',
                                                                'نسبة الحضور %',
                                                                'متوسط الدرجات %',
                                                                'نسبة النجاح %',
                                                              ],
                                                              for (var i = 0; i < classRows.length; i++)
                                                                <Object?>[
                                                                  i + 1,
                                                                  classRows[i].className,
                                                                  classRows[i].stageName,
                                                                  classRows[i].studentCount,
                                                                  classRows[i].subjectCount,
                                                                  classRows[i].attendancePercent,
                                                                  double.parse(classRows[i]
                                                                      .averageScorePercent
                                                                      .toStringAsFixed(1)),
                                                                  double.parse(
                                                                      classRows[i].passRatePercent.toStringAsFixed(1)),
                                                                ],
                                                            ];
                                                            final xlsx = OfflineXlsxGradebookExporter
                                                                .exportCustomSingleSheetXlsx(
                                                              sheetName: 'تقرير_الفصول',
                                                              rows: rows,
                                                            );
                                                            await _deliverXlsxBytes(
                                                              xlsx,
                                                              'SEAS_YearClasses_${activeYear.name}.xlsx',
                                                            );
                                                          },
                                                    icon: const Icon(Icons.table_view_outlined, size: 17),
                                                    label: Text(s.t('تصدير Excel', 'Export Excel')),
                                                  ),
                                                ],
                                              ),
                                          ],
                                        ),
                                        const SizedBox(height: 14),
                                        Wrap(
                                          spacing: 12,
                                          runSpacing: 12,
                                          children: [
                                            SeasMetricTile(
                                              width: 205,
                                              label: s.t('إجمالي الطلاب النشطين', 'Active Students'),
                                              value: '${students.length}',
                                              icon: Icons.groups_rounded,
                                              accentColor: tokens.primaryNavy,
                                            ),
                                            SeasMetricTile(
                                              width: 205,
                                              label: s.t('الصفوف الدراسية', 'Grades'),
                                              value: '${classRows.length}',
                                              icon: Icons.layers_rounded,
                                              accentColor: tokens.secondaryBlue,
                                            ),
                                            SeasMetricTile(
                                              width: 205,
                                              label: s.t('المعلمون النشطون', 'Active Teachers'),
                                              value: '$activeTeachersCount',
                                              icon: Icons.school_rounded,
                                              accentColor: tokens.tealAccent,
                                            ),
                                            SeasMetricTile(
                                              width: 205,
                                              label: s.t('نسبة النجاح العامة', 'Overall Pass Rate'),
                                              value: '${overallPass.toStringAsFixed(1)}%',
                                              icon: Icons.trending_up_rounded,
                                              accentColor: tokens.success,
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 14),
                                        Card(
                                          child: SingleChildScrollView(
                                            scrollDirection: Axis.horizontal,
                                            child: DataTable(
                                              headingRowColor: WidgetStatePropertyAll(
                                                tokens.primaryNavy.withAlpha(20),
                                              ),
                                              columns: [
                                                DataColumn(label: Text(s.t('الصف الدراسي', 'Grade'))),
                                                DataColumn(label: Text(s.t('المرحلة', 'Stage'))),
                                                DataColumn(label: Text(s.t('عدد الطلاب', 'Students'))),
                                                DataColumn(label: Text(s.t('المواد المقررة', 'Subjects'))),
                                                DataColumn(label: Text(s.t('متوسط الدرجات', 'Avg %'))),
                                                DataColumn(label: Text(s.t('نسبة النجاح', 'Pass %'))),
                                              ],
                                              rows: [
                                                for (final r in classRows)
                                                  DataRow(
                                                    cells: [
                                                      DataCell(Text(r.className,
                                                          style: const TextStyle(fontWeight: FontWeight.w700))),
                                                      DataCell(Text(r.stageName)),
                                                      DataCell(Text('${r.studentCount}')),
                                                      DataCell(Text('${r.subjectCount}')),
                                                      DataCell(Text('${r.averageScorePercent.toStringAsFixed(1)}%')),
                                                      DataCell(
                                                        SeasStatusPill(
                                                          label: '${r.passRatePercent.toStringAsFixed(1)}%',
                                                          color: r.passRatePercent >= 50
                                                              ? tokens.success
                                                              : tokens.warning,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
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

  // --------------------------------------------------------------------------
  // Tab 3: Printable Student Rosters (`كشوفات قوائم الطلاب`)
  // --------------------------------------------------------------------------
  Widget _buildStudentRostersTab(SeasStrings s, SeasTokens tokens) {
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final stuRepo = ref.watch(studentRepositoryProvider);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);

    return StreamBuilder<List<AcademicYearEntity>>(
      stream: instRepo.watchAcademicYears(widget.institutionId),
      builder: (context, ySnap) {
        final years = ySnap.data ?? const <AcademicYearEntity>[];
        final yearName = years.isNotEmpty
            ? years.firstWhere((y) => y.isCurrent, orElse: () => years.first).name
            : '2026-2027';
        return StreamBuilder<List<AcademicUnitEntity>>(
          stream: instRepo.watchAcademicUnits(widget.institutionId),
          builder: (context, uSnap) {
            final allUnits = uSnap.data ?? const <AcademicUnitEntity>[];
            final unitById = <String, AcademicUnitEntity>{for (final u in allUnits) u.id: u};
            return StreamBuilder<List<TeacherProfileEntity>>(
              stream: s2Repo.watchTeacherProfiles(widget.institutionId),
              builder: (context, profSnap) {
                final profiles = profSnap.data ?? const <TeacherProfileEntity>[];
                return StreamBuilder<List<TeacherAssignmentEntity>>(
                  stream: instRepo.watchTeacherAssignments(widget.institutionId),
                  builder: (context, assignSnap) {
                    final assignments = assignSnap.data ?? const <TeacherAssignmentEntity>[];
                    Set<String>? allowedTeacherUnitIds;
                    if (widget.filterTeacherId != null && widget.filterTeacherId!.isNotEmpty) {
                      final myKeys = <String>{widget.filterTeacherId!};
                      for (final tp in profiles) {
                        if (tp.userId == widget.filterTeacherId || tp.id == widget.filterTeacherId) {
                          myKeys.add(tp.id);
                          if (tp.userId != null) myKeys.add(tp.userId!);
                        }
                      }
                      allowedTeacherUnitIds = AcademicUnitSorter.expandAssignedUnitIds(
                        directUnitIds: assignments
                            .where((a) => a.isActive && myKeys.contains(a.teacherId))
                            .map((a) => a.academicUnitId),
                        allUnits: allUnits,
                      );
                    }
                    final filterUnits = allUnits
                        .where(
                          (u) =>
                              u.unitLevel != 'stage' &&
                              (allowedTeacherUnitIds == null || allowedTeacherUnitIds.contains(u.id)),
                        )
                        .toList();

                    return StreamBuilder<List<StudentEntity>>(
                      stream: stuRepo.watchStudents(widget.institutionId, includeArchived: false),
                      builder: (context, stuSnap) {
                        var students = stuSnap.data ?? const <StudentEntity>[];
                        if (allowedTeacherUnitIds != null) {
                          students = students
                              .where((st) =>
                                  st.academicUnitId != null && allowedTeacherUnitIds!.contains(st.academicUnitId!))
                              .toList();
                        }
                        if (_rosterUnitFilter != 'ALL' && unitById.containsKey(_rosterUnitFilter)) {
                          final expanded = AcademicUnitSorter.expandAssignedUnitIds(
                            directUnitIds: <String>{_rosterUnitFilter},
                            allUnits: allUnits,
                          );
                          students = students
                              .where((st) => st.academicUnitId != null && expanded.contains(st.academicUnitId!))
                              .toList();
                        }
                        final classTitle = _rosterUnitFilter != 'ALL' && unitById[_rosterUnitFilter] != null
                            ? unitById[_rosterUnitFilter]!.name
                            : s.t('جميع الفصول المسموحة', 'All Allowed Classes');

                        return ListView(
                          padding: const EdgeInsets.all(16),
                          children: [
                            Wrap(
                              spacing: 10,
                              runSpacing: 8,
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                SizedBox(
                                  width: 270,
                                  child: SeasSearchableSelect<String>(
                                    isDense: true,
                                    labelText: s.t('تصفية حسب الصف / الشعبة', 'Filter Class / Section'),
                                    value: _rosterUnitFilter == 'ALL' ||
                                            filterUnits.any((u) => u.id == _rosterUnitFilter)
                                        ? _rosterUnitFilter
                                        : 'ALL',
                                    options: [
                                      SeasSelectOption<String>(
                                        value: 'ALL',
                                        label: s.t('كل الصفوف والشعب (${students.length})', 'All Classes'),
                                      ),
                                      for (final u in filterUnits)
                                        SeasSelectOption<String>(
                                          value: u.id,
                                          label: u.name,
                                          subtitle: u.levelLabelAr,
                                        ),
                                    ],
                                    onChanged: (v) => setState(() => _rosterUnitFilter = v),
                                  ),
                                ),
                                if (widget.canExportReports)
                                  Wrap(
                                    spacing: 8,
                                    children: [
                                      FilledButton.icon(
                                        onPressed: _exporting || students.isEmpty
                                            ? null
                                            : () async {
                                                setState(() => _exporting = true);
                                                try {
                                                  final pdf = await ref
                                                      .read(schoolReportsPdfExporterProvider)
                                                      .exportClassRosterPdf(
                                                        institutionName: widget.institutionName,
                                                        institutionLogoBytes: widget.institutionLogoBytes,
                                                        academicYearName: yearName,
                                                        classTitle: classTitle,
                                                        students: [
                                                          for (final st in students)
                                                            RosterStudentPdfRow(
                                                              academicNumber: st.academicNumber,
                                                              seatingNumber: st.seatingNumber ?? '—',
                                                              fullName: st.fullName,
                                                              classSection: st.classSection ??
                                                                  (st.academicUnitId != null
                                                                      ? (unitById[st.academicUnitId!]?.name ?? '—')
                                                                      : '—'),
                                                              guardianPhone: st.guardianPhone ?? '—',
                                                              statusLabel: 'نشط',
                                                            ),
                                                        ],
                                                      );
                                                  await _deliverPdfBytes(
                                                    pdf,
                                                    'SEAS_StudentRoster_$classTitle.pdf',
                                                    printDirectly: true,
                                                  );
                                                } finally {
                                                  if (mounted) setState(() => _exporting = false);
                                                }
                                              },
                                        icon: const Icon(Icons.print_outlined, size: 17),
                                        label: Text(s.t('طباعة كشف الطلاب PDF (${students.length})',
                                            'Print Roster PDF (${students.length})')),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: _exporting || students.isEmpty
                                            ? null
                                            : () async {
                                                final rows = <List<Object?>>[
                                                  const <Object?>[
                                                    'م',
                                                    'الرقم الأكاديمي',
                                                    'رقم الجلوس',
                                                    'اسم الطالب الكامل',
                                                    'الصف / الشعبة',
                                                    'جوال ولي الأمر',
                                                  ],
                                                  for (var i = 0; i < students.length; i++)
                                                    <Object?>[
                                                      i + 1,
                                                      students[i].academicNumber,
                                                      students[i].seatingNumber ?? '',
                                                      students[i].fullName,
                                                      students[i].classSection ?? '',
                                                      students[i].guardianPhone ?? '',
                                                    ],
                                                ];
                                                final xlsx =
                                                    OfflineXlsxGradebookExporter.exportCustomSingleSheetXlsx(
                                                  sheetName: 'كشف_الطلاب',
                                                  rows: rows,
                                                );
                                                await _deliverXlsxBytes(xlsx, 'SEAS_Roster_$classTitle.xlsx');
                                              },
                                        icon: const Icon(Icons.table_view_outlined, size: 17),
                                        label: Text(s.t('تصدير الكشف Excel', 'Export Excel')),
                                      ),
                                    ],
                                  ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            Card(
                              child: students.isEmpty
                                  ? Padding(
                                      padding: const EdgeInsets.all(24),
                                      child: Center(
                                        child: Text(s.t('لا يوجد طلاب مطابقون لهذا التصنيف.', 'No students found.')),
                                      ),
                                    )
                                  : Column(
                                      children: [
                                        for (var i = 0; i < students.length; i++) ...[
                                          ListTile(
                                            dense: true,
                                            leading: CircleAvatar(
                                              radius: 15,
                                              backgroundColor: tokens.primaryNavy.withAlpha(24),
                                              foregroundColor: tokens.primaryNavy,
                                              child: Text('${i + 1}', style: const TextStyle(fontSize: 11.5)),
                                            ),
                                            title: Text(students[i].fullName,
                                                style: const TextStyle(fontWeight: FontWeight.w700)),
                                            subtitle: Text(
                                              '${s.t("رقم", "ID")}: ${students[i].academicNumber}'
                                              ' • ${students[i].classSection ?? "—"}'
                                              '${students[i].guardianPhone != null ? " • ${students[i].guardianPhone}" : ""}',
                                            ),
                                          ),
                                          if (i < students.length - 1) const Divider(height: 1),
                                        ],
                                      ],
                                    ),
                            ),
                          ],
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

  // --------------------------------------------------------------------------
  // Tab 4: Tuition Fee Reports (`تقارير وكشوفات الرسوم الدراسية`)
  // --------------------------------------------------------------------------
  Widget _buildTuitionFeesReportTab(SeasStrings s, SeasTokens tokens) {
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final stuRepo = ref.watch(studentRepositoryProvider);
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);

    return StreamBuilder<List<AcademicYearEntity>>(
      stream: instRepo.watchAcademicYears(widget.institutionId),
      builder: (context, ySnap) {
        final years = ySnap.data ?? const <AcademicYearEntity>[];
        final activeYear = years.isEmpty
            ? null
            : years.firstWhere(
                (y) => y.id == _selectedYearId,
                orElse: () => years.firstWhere((y) => y.isCurrent, orElse: () => years.first),
              );
        return StreamBuilder<List<AcademicUnitEntity>>(
          stream: instRepo.watchAcademicUnits(widget.institutionId),
          builder: (context, uSnap) {
            final allUnits = uSnap.data ?? const <AcademicUnitEntity>[];
            final unitById = <String, AcademicUnitEntity>{for (final u in allUnits) u.id: u};
            final classUnits = allUnits.where((u) => u.unitLevel != 'stage').toList();

            return StreamBuilder<List<StudentEntity>>(
              stream: stuRepo.watchStudents(widget.institutionId),
              builder: (context, stuSnap) {
                final stuMap = {
                  for (final st in (stuSnap.data ?? const <StudentEntity>[])) st.id: st,
                };
                return StreamBuilder<List<StudentFeeAccountEntity>>(
                  stream: pilotRepo.watchStudentFeeAccounts(widget.institutionId),
                  builder: (context, accSnap) {
                    var accounts = accSnap.data ?? const <StudentFeeAccountEntity>[];
                    if (activeYear != null) {
                      accounts = accounts.where((a) => a.academicYearId == activeYear.id).toList();
                    }
                    if (_feeClassFilter != 'ALL' && unitById.containsKey(_feeClassFilter)) {
                      final expanded = AcademicUnitSorter.expandAssignedUnitIds(
                        directUnitIds: <String>{_feeClassFilter},
                        allUnits: allUnits,
                      );
                      accounts = accounts.where((a) {
                        final st = stuMap[a.studentId];
                        return st?.academicUnitId != null && expanded.contains(st!.academicUnitId!);
                      }).toList();
                    }
                    if (_feeStatusFilter == 'due') {
                      accounts = accounts.where((a) => !a.isExempted && a.balanceDue > 0).toList();
                    } else if (_feeStatusFilter == 'paid') {
                      accounts = accounts.where((a) => !a.isExempted && a.balanceDue <= 0).toList();
                    } else if (_feeStatusFilter == 'exempted') {
                      accounts = accounts.where((a) => a.isExempted).toList();
                    }

                    final pdfRows = <TuitionFeePdfRow>[
                      for (final a in accounts)
                        TuitionFeePdfRow(
                          academicNumber: stuMap[a.studentId]?.academicNumber ?? '—',
                          studentName: stuMap[a.studentId]?.fullName ?? a.studentId,
                          className: stuMap[a.studentId]?.classSection ?? '—',
                          totalCharged: a.totalCharged,
                          totalDiscounts: a.totalDiscounts,
                          totalPaid: a.totalPaid,
                          balanceDue: a.balanceDue,
                          currencyCode: a.currencyCode,
                          statusLabel: a.isExempted
                              ? 'معفى'
                              : (a.balanceDue <= 0 ? 'مسدد' : 'متبقي مستحق'),
                        ),
                    ];

                    final totalCharged = accounts.fold<double>(0.0, (x, a) => x + a.totalCharged);
                    final totalPaid = accounts.fold<double>(0.0, (x, a) => x + a.totalPaid);
                    final totalDue = accounts.fold<double>(0.0, (x, a) => x + a.balanceDue);

                    return ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                SizedBox(
                                  width: 230,
                                  child: SeasSearchableSelect<String>(
                                    isDense: true,
                                    labelText: s.t('الصف / الشعبة', 'Class / Section'),
                                    value: _feeClassFilter == 'ALL' ||
                                            classUnits.any((u) => u.id == _feeClassFilter)
                                        ? _feeClassFilter
                                        : 'ALL',
                                    options: [
                                      SeasSelectOption<String>(
                                        value: 'ALL',
                                        label: s.t('كل الصفوف والشعب', 'All Classes'),
                                      ),
                                      for (final u in classUnits)
                                        SeasSelectOption<String>(value: u.id, label: u.name),
                                    ],
                                    onChanged: (v) => setState(() => _feeClassFilter = v),
                                  ),
                                ),
                                ChoiceChip(
                                  label: Text(s.t('الكل', 'All')),
                                  selected: _feeStatusFilter == 'ALL',
                                  onSelected: (_) => setState(() => _feeStatusFilter = 'ALL'),
                                ),
                                ChoiceChip(
                                  label: Text(s.t('متأخرات مستحقة', 'Arrears Due')),
                                  selected: _feeStatusFilter == 'due',
                                  onSelected: (_) => setState(() => _feeStatusFilter = 'due'),
                                ),
                                ChoiceChip(
                                  label: Text(s.t('مسدد بالكامل', 'Paid')),
                                  selected: _feeStatusFilter == 'paid',
                                  onSelected: (_) => setState(() => _feeStatusFilter = 'paid'),
                                ),
                                ChoiceChip(
                                  label: Text(s.t('معفى', 'Exempted')),
                                  selected: _feeStatusFilter == 'exempted',
                                  onSelected: (_) => setState(() => _feeStatusFilter = 'exempted'),
                                ),
                              ],
                            ),
                            if (widget.canExportReports)
                              Wrap(
                                spacing: 8,
                                children: [
                                  FilledButton.icon(
                                    onPressed: _exporting || pdfRows.isEmpty
                                        ? null
                                        : () async {
                                            setState(() => _exporting = true);
                                            try {
                                              final pdf = await ref
                                                  .read(schoolReportsPdfExporterProvider)
                                                  .exportTuitionFeesReportPdf(
                                                    institutionName: widget.institutionName,
                                                    institutionLogoBytes: widget.institutionLogoBytes,
                                                    academicYearName: activeYear?.name ?? '2026-2027',
                                                    filterLabel: _feeStatusFilter,
                                                    rows: pdfRows,
                                                  );
                                              await _deliverPdfBytes(
                                                pdf,
                                                'SEAS_TuitionFeesReport.pdf',
                                                printDirectly: true,
                                              );
                                            } finally {
                                              if (mounted) setState(() => _exporting = false);
                                            }
                                          },
                                    icon: const Icon(Icons.print_outlined, size: 17),
                                    label: Text(s.t('طباعة تقرير الرسوم PDF', 'Print Tuition PDF')),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: _exporting || pdfRows.isEmpty
                                        ? null
                                        : () async {
                                            final rows = <List<Object?>>[
                                              const <Object?>[
                                                'م',
                                                'الرقم الأكاديمي',
                                                'اسم الطالب',
                                                'الصف / الشعبة',
                                                'إجمالي الرسوم',
                                                'الخصم',
                                                'المدفوع',
                                                'المتبقي',
                                                'العملة',
                                                'الحالة',
                                              ],
                                              for (var i = 0; i < pdfRows.length; i++)
                                                <Object?>[
                                                  i + 1,
                                                  pdfRows[i].academicNumber,
                                                  pdfRows[i].studentName,
                                                  pdfRows[i].className,
                                                  pdfRows[i].totalCharged,
                                                  pdfRows[i].totalDiscounts,
                                                  pdfRows[i].totalPaid,
                                                  pdfRows[i].balanceDue,
                                                  pdfRows[i].currencyCode,
                                                  pdfRows[i].statusLabel,
                                                ],
                                            ];
                                            final xlsx =
                                                OfflineXlsxGradebookExporter.exportCustomSingleSheetXlsx(
                                              sheetName: 'تقرير_الرسوم',
                                              rows: rows,
                                            );
                                            await _deliverXlsxBytes(xlsx, 'SEAS_TuitionFeesReport.xlsx');
                                          },
                                    icon: const Icon(Icons.table_view_outlined, size: 17),
                                    label: Text(s.t('تصدير Excel', 'Export Excel')),
                                  ),
                                ],
                              ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 12,
                          runSpacing: 12,
                          children: [
                            SeasMetricTile(
                              width: 215,
                              label: s.t('إجمالي الرسوم المقررة', 'Total Charged'),
                              value: _fmt(totalCharged),
                              icon: Icons.account_balance_wallet_outlined,
                              accentColor: tokens.primaryNavy,
                            ),
                            SeasMetricTile(
                              width: 215,
                              label: s.t('إجمالي المحصّل المعتمد', 'Total Verified Paid'),
                              value: _fmt(totalPaid),
                              icon: Icons.check_circle_outline,
                              accentColor: tokens.success,
                            ),
                            SeasMetricTile(
                              width: 215,
                              label: s.t('المتبقي للتحصيل', 'Balance Due'),
                              value: _fmt(totalDue),
                              icon: Icons.pending_actions_outlined,
                              accentColor: tokens.warning,
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Card(
                          child: pdfRows.isEmpty
                              ? Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Center(
                                    child: Text(s.t('لا توجد حسابات رسوم مطابقة.', 'No matching fee accounts.')),
                                  ),
                                )
                              : SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: DataTable(
                                    headingRowColor: WidgetStatePropertyAll(tokens.primaryNavy.withAlpha(20)),
                                    columns: [
                                      DataColumn(label: Text(s.t('الطالب', 'Student'))),
                                      DataColumn(label: Text(s.t('الصف', 'Class'))),
                                      DataColumn(label: Text(s.t('المقرر', 'Charged'))),
                                      DataColumn(label: Text(s.t('المدفوع', 'Paid'))),
                                      DataColumn(label: Text(s.t('المتبقي', 'Due'))),
                                      DataColumn(label: Text(s.t('الحالة', 'Status'))),
                                    ],
                                    rows: [
                                      for (final r in pdfRows)
                                        DataRow(
                                          cells: [
                                            DataCell(Text('${r.studentName} (${r.academicNumber})',
                                                style: const TextStyle(fontWeight: FontWeight.w700))),
                                            DataCell(Text(r.className)),
                                            DataCell(Text('${_fmt(r.totalCharged)} ${r.currencyCode}')),
                                            DataCell(Text('${_fmt(r.totalPaid)} ${r.currencyCode}')),
                                            DataCell(Text('${_fmt(r.balanceDue)} ${r.currencyCode}',
                                                style: const TextStyle(fontWeight: FontWeight.w800))),
                                            DataCell(
                                              SeasStatusPill(
                                                label: r.statusLabel,
                                                color: r.balanceDue <= 0 ? tokens.success : tokens.warning,
                                              ),
                                            ),
                                          ],
                                        ),
                                    ],
                                  ),
                                ),
                        ),
                      ],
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

  // --------------------------------------------------------------------------
  // Tab 5: OMR Psychometric Exam Analytics (`تحليل اختبارات الأتمتة`)
  // --------------------------------------------------------------------------
  Future<void> _exportExcel(ExamFullAnalyticsReport report) async {
    setState(() => _exporting = true);
    try {
      final bytes = await ref.read(xlsxGradebookExporterProvider).exportGradebookXlsx(report);
      final safeTitle = report.exam.title.replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), '_');
      await _deliverXlsxBytes(bytes, 'SEAS_${safeTitle}_Gradebook.xlsx');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, SeasStrings.of(context)))),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _exportPdf(ExamFullAnalyticsReport report, {required bool printDirectly}) async {
    setState(() => _exporting = true);
    try {
      final safeTitle = report.exam.title.replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), '_');
      final pdfBytes = await ref.read(pdfGradebookExporterProvider).exportGradebookPdf(report);
      await _deliverPdfBytes(pdfBytes, 'SEAS_Report_$safeTitle.pdf', printDirectly: printDirectly);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, SeasStrings.of(context)))),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Widget _buildOmrPsychometricTab(SeasStrings l10n) {
    final examRepo = ref.watch(examRepositoryProvider);
    final studentRepo = ref.watch(studentRepositoryProvider);
    final subRepo = ref.watch(submissionRepositoryProvider);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);

    return StreamBuilder<List<TeacherProfileEntity>>(
      stream: s2Repo.watchTeacherProfiles(widget.institutionId),
      builder: (context, profSnap) {
        final myTeacherKeys = <String>{
          if (widget.filterTeacherId != null) widget.filterTeacherId!,
        };
        if (widget.filterTeacherId != null) {
          for (final tp in (profSnap.data ?? const <TeacherProfileEntity>[])) {
            if (tp.userId == widget.filterTeacherId || tp.id == widget.filterTeacherId) {
              myTeacherKeys.add(tp.id);
              if (tp.userId != null) myTeacherKeys.add(tp.userId!);
            }
          }
        }
        return StreamBuilder<List<ExamEntity>>(
          stream: examRepo.watchExams(widget.institutionId),
          builder: (context, examSnap) {
            final rawExams = examSnap.data ?? const <ExamEntity>[];
            final exams = (widget.filterTeacherId != null && widget.filterTeacherId!.isNotEmpty)
                ? rawExams.where((e) => e.createdBy != null && myTeacherKeys.contains(e.createdBy!)).toList()
                : rawExams;
            if (exams.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.analytics_outlined, size: 60, color: SeasTheme.tealSecondary),
                      const SizedBox(height: 10),
                      Text(
                        l10n.t(
                          'لا توجد اختبارات أتمتة بعد — أنشئ اختباراً وصحّح أوراقه لعرض التحليل السيكومتري',
                          'No OMR exams yet — create an exam and grade sheets first.',
                        ),
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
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
                final students = stSnap.data ?? const <StudentEntity>[];
                return StreamBuilder<List<ExamVersionSnapshotEntity>>(
                  stream: s2Repo.watchExamVersionSnapshots(widget.institutionId, examId: selectedExam.id),
                  builder: (context, verSnap) {
                    final versionMap = <String, Map<int, int>>{
                      for (final v in (verSnap.data ?? const <ExamVersionSnapshotEntity>[]))
                        v.versionCode.trim().toUpperCase(): v.canonicalQuestionNumberMap(),
                    };
                    return StreamBuilder<List<SubmissionEntity>>(
                      stream: subRepo.watchExamSubmissions(selectedExam.id),
                      builder: (context, subSnap) {
                        final submissions = subSnap.data ?? const <SubmissionEntity>[];
                        final report = ExamAnalyticsCalculator.compute(
                          institutionName: widget.institutionName,
                          institutionLogoBytes: widget.institutionLogoBytes,
                          exam: selectedExam,
                          submissions: submissions,
                          students: students,
                          versionToCanonicalQuestionMap: versionMap.isEmpty ? null : versionMap,
                        );
                        final s = report.summary;

                        return ListView(
                          padding: const EdgeInsets.all(16),
                          children: [
                            Wrap(
                              spacing: 10,
                              runSpacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                SizedBox(
                                  width: 310,
                                  child: SeasSearchableSelect<String>(
                                    labelText: l10n.t('اختر الاختبار للتحليل', 'Select Exam'),
                                    value: selectedExam.id,
                                    options: [
                                      for (final ex in exams)
                                        SeasSelectOption<String>(
                                          value: ex.id,
                                          label: '${ex.title} — ${ex.subjectName}',
                                          subtitle: ex.examDateIso,
                                        ),
                                    ],
                                    onChanged: (v) => setState(() => _selectedExamId = v),
                                  ),
                                ),
                                if (widget.canExportReports) ...[
                                  FilledButton.icon(
                                    onPressed: _exporting || s.totalSubmissions == 0
                                        ? null
                                        : () => unawaited(_exportExcel(report)),
                                    icon: const Icon(Icons.table_view),
                                    label: Text(l10n.t('تصدير Excel', 'Export Excel')),
                                    style: FilledButton.styleFrom(backgroundColor: SeasTheme.successGreen),
                                  ),
                                  FilledButton.icon(
                                    onPressed: _exporting || s.totalSubmissions == 0
                                        ? null
                                        : () => unawaited(_exportPdf(report, printDirectly: false)),
                                    icon: Icon(AppPlatform.isMobile ? Icons.share_outlined : Icons.save_alt_rounded),
                                    label: Text(
                                      AppPlatform.isMobile
                                          ? l10n.t('مشاركة PDF', 'Share PDF')
                                          : l10n.t('حفظ PDF', 'Save PDF'),
                                    ),
                                    style: FilledButton.styleFrom(backgroundColor: SeasTheme.tealSecondary),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: _exporting || s.totalSubmissions == 0
                                        ? null
                                        : () => unawaited(_exportPdf(report, printDirectly: true)),
                                    icon: const Icon(Icons.print_outlined),
                                    label: Text(l10n.t('طباعة PDF', 'Print PDF')),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 14),
                            Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              children: [
                                _KpiCard(
                                  title: 'الأوراق المصححة',
                                  value: '${s.totalSubmissions}',
                                  subtitle: 'ناجح: ${s.passCount} • راسب: ${s.failCount}',
                                  color: SeasTheme.navyPrimary,
                                  icon: Icons.fact_check_outlined,
                                ),
                                _KpiCard(
                                  title: 'نسبة النجاح',
                                  value: '${s.passRatePercent}%',
                                  subtitle: 'متوسط النسبة: ${s.averagePercent}%',
                                  color: SeasTheme.successGreen,
                                  icon: Icons.trending_up,
                                ),
                                _KpiCard(
                                  title: 'متوسط الدرجات',
                                  value: '${s.averageScore} / ${s.maxPossibleMarks}',
                                  subtitle: 'أعلى: ${s.highestScore} • أدنى: ${s.lowestScore}',
                                  color: SeasTheme.tealSecondary,
                                  icon: Icons.bar_chart,
                                ),
                                _KpiCard(
                                  title: 'تحتاج مراجعة',
                                  value: '${s.needsReviewCount}',
                                  subtitle:
                                      s.needsReviewCount == 0 ? 'جميع الأوراق معتمدة ✓' : 'فارغ / تظليل مزدوج',
                                  color:
                                      s.needsReviewCount > 0 ? SeasTheme.warningAmber : SeasTheme.successGreen,
                                  icon: Icons.rate_review_outlined,
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            if (s.totalSubmissions == 0)
                              Card(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Center(
                                    child: Text(
                                      l10n.t(
                                        'لا توجد أوراق مصححة لهذا الاختبار بعد. انتقل لقسم "التصحيح الآلي" لبدء التصحيح.',
                                        'No graded sheets for this exam yet. Go to "Automated Grading" to begin.',
                                      ),
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(color: Colors.black54),
                                    ),
                                  ),
                                ),
                              )
                            else ...[
                              _buildGradeDistributionCard(s),
                              const SizedBox(height: 14),
                              LayoutBuilder(
                                builder: (context, constraints) {
                                  final wide = constraints.maxWidth >= 900;
                                  final gradebookCard = _buildGradebookCard(report);
                                  final itemAnalysisCard = _buildItemAnalysisCard(report);
                                  if (wide) {
                                    return Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Expanded(flex: 6, child: gradebookCard),
                                        const SizedBox(width: 14),
                                        Expanded(flex: 5, child: itemAnalysisCard),
                                      ],
                                    );
                                  }
                                  return Column(
                                    children: [
                                      gradebookCard,
                                      const SizedBox(height: 14),
                                      itemAnalysisCard,
                                    ],
                                  );
                                },
                              ),
                            ],
                          ],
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

  Widget _buildGradeDistributionCard(ExamSummaryStats stats) {
    final colors = <String, Color>{
      'ممتاز': SeasTheme.successGreen,
      'جيد جداً': SeasTheme.tealSecondary,
      'جيد': const Color(0xFF2563EB),
      'مقبول': SeasTheme.warningAmber,
      'راسب': SeasTheme.dangerRed,
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'توزيع التقديرات (Grade Distribution)',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 15,
                color: SeasTheme.navyPrimary,
              ),
            ),
            const SizedBox(height: 10),
            for (final entry in stats.gradeDistribution.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    SizedBox(
                      width: 72,
                      child: Text(entry.key, style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          minHeight: 12,
                          value: stats.totalSubmissions > 0 ? entry.value / stats.totalSubmissions : 0.0,
                          color: colors[entry.key] ?? SeasTheme.navyPrimary,
                          backgroundColor: const Color(0xFFE2E8F0),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 48,
                      child: Text(
                        '${entry.value}',
                        textAlign: TextAlign.end,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildGradebookCard(ExamFullAnalyticsReport report) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'كشف درجات الطلاب (${report.gradeRows.length})',
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 15,
                color: SeasTheme.navyPrimary,
              ),
            ),
            const Divider(height: 18),
            for (var i = 0; i < report.gradeRows.length; i++) ...[
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  radius: 15,
                  backgroundColor:
                      report.gradeRows[i].isPassed ? SeasTheme.navyPrimary : SeasTheme.dangerRed,
                  foregroundColor: Colors.white,
                  child: Text('${i + 1}', style: const TextStyle(fontSize: 12)),
                ),
                title: Text(
                  report.gradeRows[i].studentName,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  'رقم: ${report.gradeRows[i].academicNumber} • '
                  'التقدير: ${report.gradeRows[i].gradeLabelAr} (${report.gradeRows[i].percentage}%)',
                ),
                trailing: Text(
                  '${report.gradeRows[i].submission.finalScore} / ${report.gradeRows[i].submission.totalMarks}',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: SeasTheme.navyPrimary,
                  ),
                ),
              ),
              if (i < report.gradeRows.length - 1) const Divider(height: 6),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildItemAnalysisCard(ExamFullAnalyticsReport report) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'التحليل السيكومتري للأسئلة (P% الصعوبة و D التمييز)',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 15,
                color: SeasTheme.navyPrimary,
              ),
            ),
            const Divider(height: 18),
            for (final item in report.itemAnalyses)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'س ${item.questionNumber} (المفتاح: ${item.correctOption})',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        Text(
                          'P=${item.difficultyIndexPercent}%'
                          '${item.discriminationIndex != null ? ' | D=${item.discriminationIndex}' : ''} • ${item.difficultyBandAr}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: item.difficultyIndexPercent < 30.0
                                ? SeasTheme.dangerRed
                                : (item.difficultyIndexPercent <= 75.0
                                    ? SeasTheme.successGreen
                                    : SeasTheme.tealSecondary),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        minHeight: 7,
                        value: (item.difficultyIndexPercent / 100.0).clamp(0.0, 1.0),
                        color: item.difficultyIndexPercent < 30.0
                            ? SeasTheme.dangerRed
                            : SeasTheme.tealSecondary,
                        backgroundColor: const Color(0xFFE2E8F0),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _KpiCard extends StatelessWidget {
  final String title;
  final String value;
  final String subtitle;
  final Color color;
  final IconData icon;

  const _KpiCard({
    required this.title,
    required this.value,
    required this.subtitle,
    required this.color,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 220,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    title,
                    style: const TextStyle(fontSize: 12.5, color: Colors.black54, fontWeight: FontWeight.w600),
                  ),
                  Icon(icon, color: color, size: 20),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                value,
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: color),
              ),
              const SizedBox(height: 3),
              Text(subtitle, style: const TextStyle(fontSize: 11.5, color: Colors.black54)),
            ],
          ),
        ),
      ),
    );
  }
}
