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
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../exams/domain/entities/exam_entity.dart';
import '../../../omr_grading/domain/entities/submission_entity.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';
import '../../domain/entities/exam_analytics.dart';
import '../providers/reports_providers.dart';

/// Offline-First Psychometric Analytics & Official Arabic RTL PDF / Excel (.xlsx) Export Screen.
class ReportsScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String institutionName;
  final Uint8List? institutionLogoBytes;
  final bool canExportReports;
  final String? filterTeacherId;

  const ReportsScreen({
    super.key,
    required this.institutionId,
    required this.institutionName,
    this.institutionLogoBytes,
    this.canExportReports = true,
    this.filterTeacherId,
  });

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  String? _selectedExamId;
  bool _exporting = false;

  Future<void> _exportExcel(ExamFullAnalyticsReport report) async {
    setState(() => _exporting = true);
    try {
      final bytes = await ref.read(xlsxGradebookExporterProvider).exportGradebookXlsx(report);
      final safeTitle = report.exam.title.replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), '_');
      final savePath = await FilePicker.platform.saveFile(
        dialogTitle: 'حفظ كشف الدرجات بصيغة Excel (.xlsx)',
        fileName: 'SEAS_${safeTitle}_Gradebook.xlsx',
        bytes: bytes,
      );
      if (savePath != null && !Platform.isAndroid && !Platform.isIOS) {
        final normalizedPath = savePath.toLowerCase().endsWith('.xlsx') ? savePath : '$savePath.xlsx';
        await File(normalizedPath).writeAsBytes(bytes);
      }
      if (mounted && savePath != null) {
        final s = SeasStrings.of(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.t('تم تصدير كشف الدرجات بصيغة Excel بنجاح ✓', 'Excel gradebook exported ✓'))),
        );
      }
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

  Future<void> _exportPdf(ExamFullAnalyticsReport report) async {
    setState(() => _exporting = true);
    try {
      final safeTitle = report.exam.title.replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), '_');
      final pdfBytes = await ref.read(pdfGradebookExporterProvider).exportGradebookPdf(report);
      await Printing.layoutPdf(
        name: 'SEAS_Report_$safeTitle.pdf',
        onLayout: (_) async => pdfBytes,
      );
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

  Future<void> _saveOrSharePdf(ExamFullAnalyticsReport report) async {
    setState(() => _exporting = true);
    try {
      final safeTitle = report.exam.title.replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), '_');
      final fileName = 'SEAS_Report_$safeTitle.pdf';
      final pdfBytes = await ref.read(pdfGradebookExporterProvider).exportGradebookPdf(report);
      if (AppPlatform.isMobile) {
        await Printing.sharePdf(bytes: pdfBytes, filename: fileName);
      } else {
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
            SnackBar(content: Text(s.t('تم حفظ التقرير بصيغة PDF بنجاح ✓', 'PDF report saved ✓'))),
          );
        }
      }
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

  @override
  Widget build(BuildContext context) {
    final l10n = SeasStrings.of(context);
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
                  const Icon(Icons.analytics_outlined, size: 60, color: SeasTheme.tealSecondary),
                  const SizedBox(height: 10),
                  Text(
                    l10n.t(
                      'لا توجد تقارير بعد — أنشئ اختباراً وصحّح أوراقه أولاً',
                      'No reports yet — create an exam and grade sheets first.',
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
              stream: ref
                  .watch(stage2IntegrationRepositoryProvider)
                  .watchExamVersionSnapshots(widget.institutionId, examId: selectedExam.id),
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
                              width: 290,
                              child: DropdownButtonFormField<String>(
                                isExpanded: true,
                                value: selectedExam.id,
                                decoration: InputDecoration(labelText: l10n.t('اختر الاختبار للتحليل', 'Select Exam')),
                                items: [
                                  for (final ex in exams)
                                    DropdownMenuItem<String>(
                                      value: ex.id,
                                      child: Text('${ex.title} — ${ex.subjectName}', maxLines: 1, overflow: TextOverflow.ellipsis),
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
                                    : () => unawaited(_saveOrSharePdf(report)),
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
                                    : () => unawaited(_exportPdf(report)),
                                icon: const Icon(Icons.print_outlined),
                                label: Text(l10n.t('طباعة PDF', 'Print PDF')),
                              ),
                            ],
                          ],
                        ),
                    if (_exporting) ...[
                      const SizedBox(height: 10),
                      const LinearProgressIndicator(),
                    ],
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
                          subtitle: s.needsReviewCount == 0 ? 'جميع الأوراق معتمدة ✓' : 'فارغ / تظليل مزدوج',
                          color: s.needsReviewCount > 0 ? SeasTheme.warningAmber : SeasTheme.successGreen,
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
                  backgroundColor: report.gradeRows[i].isPassed
                      ? SeasTheme.navyPrimary
                      : SeasTheme.dangerRed,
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
