import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/config/institution_terminology.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../domain/entities/learner_portal_models.dart';

/// Strict Read-Only Results Portal for Learners & Guardians (`عرض الدرجات فقط`).
/// Zero write, grading, question-bank, or cross-learner access is exposed here.
class LearnerGuardianPortalScreen extends ConsumerStatefulWidget {
  final AuthSession session;

  const LearnerGuardianPortalScreen({super.key, required this.session});

  @override
  ConsumerState<LearnerGuardianPortalScreen> createState() => _LearnerGuardianPortalScreenState();
}

class _LearnerGuardianPortalScreenState extends ConsumerState<LearnerGuardianPortalScreen> {
  bool _refreshing = false;
  String? _statusMsg;

  @override
  void initState() {
    super.initState();
    if (ref.read(activeLearnerPortalSnapshotProvider) == null) {
      unawaited(_refreshResults());
    }
  }

  Future<void> _refreshResults() async {
    setState(() {
      _refreshing = true;
      _statusMsg = null;
    });
    try {
      final academicNo = widget.session.linkedAcademicNumber ?? widget.session.email;
      final snapshot = await ref.read(learnerPortalServiceProvider).fetchLearnerResults(
            institutionCode: widget.session.institutionCode,
            academicNumber: academicNo,
          );
      ref.read(activeLearnerPortalSnapshotProvider.notifier).state = snapshot;
    } catch (e) {
      if (mounted) {
        setState(() => _statusMsg = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = ref.watch(activeLearnerPortalSnapshotProvider);
    final terms = InstitutionTerminology.fromWire(
      snapshot?.institutionType ?? widget.session.institutionType,
    );
    final logoBytes = snapshot?.logoBytes;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            if (logoBytes != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Image.memory(logoBytes, width: 28, height: 28, fit: BoxFit.contain),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Text(
                'بوابة ${terms.learnerSingularAr} / ولي الأمر — نتائج الاختبارات',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'تحديث النتائج',
            onPressed: _refreshing ? null : () => unawaited(_refreshResults()),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'تسجيل الخروج',
            onPressed: () => unawaited(ref.read(authSessionProvider.notifier).signOutCompletely()),
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: snapshot == null
          ? Center(
              child: _refreshing
                  ? const CircularProgressIndicator(color: SeasTheme.navyPrimary)
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.school_outlined, size: 52, color: SeasTheme.tealSecondary),
                        const SizedBox(height: 10),
                        Text(_statusMsg ?? 'جاري تحميل سجل النتائج...'),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: () => unawaited(_refreshResults()),
                          icon: const Icon(Icons.refresh),
                          label: const Text('إعادة التحميل'),
                        ),
                      ],
                    ),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // Institution & Learner Identity Card
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [SeasTheme.navyPrimary, Color(0xFF0F4C5C)],
                      begin: Alignment.topRight,
                      end: Alignment.bottomLeft,
                    ),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    children: [
                      if (logoBytes != null) ...[
                        Container(
                          width: 60,
                          height: 60,
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Image.memory(logoBytes, fit: BoxFit.contain),
                        ),
                        const SizedBox(width: 14),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              snapshot.institutionName,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              snapshot.learnerName,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 20,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${terms.idNumberLabelAr}: ${snapshot.academicNumber}'
                              '${snapshot.classSection != null ? ' • ${terms.unitLabelAr}: ${snapshot.classSection}' : ''}'
                              '${snapshot.academicYear != null ? ' • ${snapshot.academicYear}' : ''}',
                              style: const TextStyle(color: Colors.white70, fontSize: 12.5),
                            ),
                          ],
                        ),
                      ),
                      Chip(
                        avatar: const Icon(Icons.visibility, size: 16, color: SeasTheme.navyPrimary),
                        label: const Text(
                          'عرض فقط',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // Performance Summary KPIs
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    _PortalKpiTile(
                      title: 'الاختبارات المنشورة',
                      value: '${snapshot.results.length}',
                      color: SeasTheme.navyPrimary,
                      icon: Icons.assignment_turned_in_outlined,
                    ),
                    _PortalKpiTile(
                      title: 'المعدل العام',
                      value: '${snapshot.averagePercent}%',
                      color: SeasTheme.tealSecondary,
                      icon: Icons.analytics_outlined,
                    ),
                    _PortalKpiTile(
                      title: 'التقدير العام',
                      value: snapshot.overallGradeLabelAr,
                      color: snapshot.averagePercent >= 50.0
                          ? SeasTheme.successGreen
                          : SeasTheme.warningAmber,
                      icon: Icons.workspace_premium_outlined,
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                const Text(
                  'سجل درجات الاختبارات',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: SeasTheme.navyPrimary,
                  ),
                ),
                const SizedBox(height: 8),

                if (snapshot.results.isEmpty)
                  const Card(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(
                        child: Text(
                          'لا توجد درجات منشورة بعد لهذا السجل.',
                          style: TextStyle(color: Colors.black54),
                        ),
                      ),
                    ),
                  )
                else
                  for (final res in snapshot.results) _buildResultCard(res, terms),
              ],
            ),
    );
  }

  Widget _buildResultCard(LearnerPortalExamResult res, InstitutionTerminology terms) {
    final color = res.isPassed ? SeasTheme.successGreen : SeasTheme.dangerRed;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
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
                        res.examTitle,
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.bold,
                          color: SeasTheme.navyPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${terms.subjectLabelAr}: ${res.subjectName} • التاريخ: ${res.examDateIso}',
                        style: const TextStyle(fontSize: 12.5, color: Colors.black54),
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '${res.finalScore} / ${res.totalMarks}',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: color),
                    ),
                    Text(
                      '${res.percentage}% (${res.gradeLabelAr})',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: LinearProgressIndicator(
                minHeight: 8,
                value: (res.percentage / 100.0).clamp(0.0, 1.0),
                color: color,
                backgroundColor: const Color(0xFFE2E8F0),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(
                  'إجابات صحيحة: ${res.correctCount}',
                  style: const TextStyle(fontSize: 12, color: SeasTheme.successGreen, fontWeight: FontWeight.w600),
                ),
                Text(
                  'خاطئة: ${res.wrongCount}',
                  style: const TextStyle(fontSize: 12, color: SeasTheme.dangerRed),
                ),
                if (res.blankCount > 0)
                  Text('فارغة: ${res.blankCount}', style: const TextStyle(fontSize: 12, color: Colors.black54)),
                if (res.doubleMarkCount > 0)
                  Text(
                    'تظليل مزدوج: ${res.doubleMarkCount}',
                    style: const TextStyle(fontSize: 12, color: SeasTheme.warningAmber),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PortalKpiTile extends StatelessWidget {
  final String title;
  final String value;
  final Color color;
  final IconData icon;

  const _PortalKpiTile({
    required this.title,
    required this.value,
    required this.color,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 210,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              CircleAvatar(
                backgroundColor: color.withAlpha(30),
                foregroundColor: color,
                child: Icon(icon),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      value,
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: color),
                    ),
                    Text(title, style: const TextStyle(fontSize: 12, color: Colors.black54)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
