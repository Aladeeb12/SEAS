import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/config/app_platform.dart';
import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/widgets/seas_brand_logo.dart';
import '../../../../database/database_providers.dart';
import '../../../../database/repository_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../../exams/domain/entities/exam_entity.dart';
import '../../../question_bank/domain/entities/question_item_entity.dart';

/// Main Commercial Overview and Data Synchronization Dashboard for **SEAS OMR**.
class DashboardAndSyncTab extends ConsumerStatefulWidget {
  final AuthSession session;
  final InstitutionEntity? institution;
  final ValueChanged<String> onNavigateKey;

  const DashboardAndSyncTab({
    super.key,
    required this.session,
    required this.institution,
    required this.onNavigateKey,
  });

  @override
  ConsumerState<DashboardAndSyncTab> createState() => _DashboardAndSyncTabState();
}

class _DashboardAndSyncTabState extends ConsumerState<DashboardAndSyncTab> {
  Future<void> _runSync() async {
    final report = await ref.read(syncControllerProvider.notifier).runSyncNow();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(report.summaryAr)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final studentRepo = ref.watch(studentRepositoryProvider);
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final examRepo = ref.watch(examRepositoryProvider);
    final qBankRepo = ref.watch(questionBankRepositoryProvider);
    final pendingCount = ref.watch(pendingSyncCountProvider).valueOrNull ?? 0;
    final syncState = ref.watch(syncControllerProvider);

    final inst = widget.institution;
    final p = widget.session.permissions;
    final logoBytes = inst?.logoBytes;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Brand Hero Banner
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            gradient: tokens.heroGradient,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Wrap(
            alignment: WrapAlignment.start,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 14,
            runSpacing: 12,
            children: [
              if (logoBytes != null)
                Container(
                  width: 58,
                  height: 58,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.memory(logoBytes, fit: BoxFit.contain),
                  ),
                )
              else
                const SeasBrandMark(size: 58, variant: SeasLogoVariant.onDark),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      inst?.name ?? widget.session.institutionName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 19,
                        height: 1.25,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '${widget.session.fullName} • ${s.isArabic ? widget.session.appRole.labelAr : widget.session.appRole.labelEn}'
                      ' • ${AppPlatform.platformCode.toUpperCase()}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70, fontSize: 12.5),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      s.tagline,
                      style: const TextStyle(
                        color: SeasTheme.goldAccent,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Chip(
                avatar: Icon(
                  widget.session.hasCloudToken ? Icons.cloud_done : Icons.offline_bolt,
                  size: 16,
                  color: SeasTheme.navyPrimary,
                ),
                label: Text(
                  widget.session.hasCloudToken
                      ? s.t('متصل', 'Connected')
                      : s.t('يعمل دون اتصال', 'Working Offline'),
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Live KPI Cards
        StreamBuilder<List<StudentEntity>>(
          stream: studentRepo.watchStudents(widget.session.institutionId, includeArchived: false),
          builder: (context, studentsSnap) {
            return StreamBuilder<List<SubjectEntity>>(
              stream: instRepo.watchSubjects(widget.session.institutionId),
              builder: (context, subjSnap) {
                return StreamBuilder<List<QuestionItemEntity>>(
                  stream: qBankRepo.watchQuestions(widget.session.institutionId),
                  builder: (context, qSnap) {
                    return StreamBuilder<List<ExamEntity>>(
                      stream: examRepo.watchExams(widget.session.institutionId),
                      builder: (context, examsSnap) {
                        final studentCount = studentsSnap.data?.length ?? 0;
                        final subjectCount = subjSnap.data?.length ?? 0;
                        final qCount = qSnap.data?.length ?? 0;
                        final examCount = examsSnap.data?.length ?? 0;

                        return Wrap(
                          spacing: 12,
                          runSpacing: 12,
                          children: [
                            _kpiCard(
                              title: s.t('الطلاب النشطون', 'Active Students'),
                              value: '$studentCount',
                              icon: Icons.school_outlined,
                              color: tokens.primaryNavy,
                              onTap: p.manageStudents ? () => widget.onNavigateKey('students') : null,
                            ),
                            _kpiCard(
                              title: s.t('المواد الدراسية', 'Subjects'),
                              value: '$subjectCount',
                              icon: Icons.menu_book_outlined,
                              color: tokens.secondaryBlue,
                              onTap: p.manageAcademicStructure
                                  ? () => widget.onNavigateKey('structure')
                                  : null,
                            ),
                            _kpiCard(
                              title: s.t('أسئلة البنك', 'Bank Questions'),
                              value: '$qCount',
                              icon: Icons.quiz_outlined,
                              color: tokens.tealAccent,
                              onTap:
                                  p.manageQuestionBank ? () => widget.onNavigateKey('qbank') : null,
                            ),
                            _kpiCard(
                              title: s.t('الاختبارات', 'Examinations'),
                              value: '$examCount',
                              icon: Icons.assignment_outlined,
                              color: tokens.goldAccent,
                              onTap: p.manageExams ? () => widget.onNavigateKey('exams') : null,
                            ),
                            _kpiCard(
                              title: s.t('عمليات بانتظار المزامنة', 'Pending Sync'),
                              value: '$pendingCount',
                              icon: Icons.sync_problem_outlined,
                              color: pendingCount > 0 ? tokens.warning : tokens.success,
                              onTap: widget.session.hasCloudToken ? () => unawaited(_runSync()) : null,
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
        ),
        const SizedBox(height: 16),

        // Quick Actions Card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.t('الوصول السريع للوحدات المؤسسية', 'Quick Institutional Workflows'),
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (p.manageAcademicStructure || p.manageInstitution)
                      FilledButton.tonalIcon(
                        onPressed: () => widget.onNavigateKey('structure'),
                        icon: const Icon(Icons.account_tree_outlined),
                        label: Text(s.navStructure),
                      ),
                    if (p.manageStudents)
                      FilledButton.tonalIcon(
                        onPressed: () => widget.onNavigateKey('students'),
                        icon: const Icon(Icons.groups_outlined),
                        label: Text(s.navStudents),
                      ),
                    if (p.manageTeachers || p.manageInstitution)
                      FilledButton.tonalIcon(
                        onPressed: () => widget.onNavigateKey('teachers'),
                        icon: const Icon(Icons.assignment_ind_outlined),
                        label: Text(s.navTeachers),
                      ),
                    if (p.manageInstitution)
                      FilledButton.tonalIcon(
                        onPressed: () => widget.onNavigateKey('users'),
                        icon: const Icon(Icons.manage_accounts_outlined),
                        label: Text(s.navUsers),
                      ),
                    if (p.manageTimetable || p.manageInstitution)
                      FilledButton.tonalIcon(
                        onPressed: () => widget.onNavigateKey('timetable'),
                        icon: const Icon(Icons.calendar_view_week_outlined),
                        label: Text(s.t('الجدول الدراسي', 'Timetable')),
                      ),
                    if (p.recordAttendance || p.approveAttendance)
                      FilledButton.tonalIcon(
                        onPressed: () => widget.onNavigateKey('attendance'),
                        icon: const Icon(Icons.fact_check_outlined),
                        label: Text(s.t('الحضور والغياب', 'Attendance')),
                      ),
                    if (p.manageHomework || p.gradeHomework)
                      FilledButton.tonalIcon(
                        onPressed: () => widget.onNavigateKey('homework'),
                        icon: const Icon(Icons.menu_book_outlined),
                        label: Text(s.t('الواجبات والتمارين', 'Homework')),
                      ),
                    if (p.manageFees || p.recordFeePayments || p.manageResultAccessPolicy)
                      FilledButton.tonalIcon(
                        onPressed: () => widget.onNavigateKey('fees'),
                        icon: const Icon(Icons.payments_outlined),
                        label: Text(s.t('الرسوم الدراسية', 'Tuition Fees')),
                      ),
                    if (p.manageInstitution)
                      FilledButton.tonalIcon(
                        onPressed: () => widget.onNavigateKey('announcements'),
                        icon: const Icon(Icons.campaign_outlined),
                        label: Text(s.navAnnouncements),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // Connection and Synchronization Panel
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.cloud_sync_outlined, color: tokens.tealAccent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        s.t('حالة الاتصال والمزامنة', 'Connection & Sync Status'),
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                const SizedBox(height: 12),
                if (widget.session.hasCloudToken) ...[
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: syncState.isLoading ? null : () => unawaited(_runSync()),
                          icon: const Icon(Icons.sync),
                          label: Text(
                            syncState.isLoading
                                ? s.t('جاري المزامنة...', 'Synchronizing...')
                                : s.syncNow,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      OutlinedButton.icon(
                        onPressed: () =>
                            unawaited(ref.read(authSessionProvider.notifier).signOutToOffline()),
                        icon: const Icon(Icons.cloud_off_outlined),
                        label: Text(s.t('العمل دون اتصال', 'Continue Offline')),
                      ),
                    ],
                  ),
                ] else ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: tokens.subtleSurface,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      s.t(
                        'الجلسة الحالية محلية مؤقتة — للربط والمزامنة السحابية الآمنة، سجّل الخروج ثم سجّل الدخول السحابي من شاشة الدخول الموحّدة.',
                        'Currently running in local cached mode. Sign out and sign in via Cloud Auth to synchronize.',
                      ),
                      style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                    ),
                  ),
                ],
                if (syncState.valueOrNull != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    syncState.valueOrNull!.summaryAr,
                    style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _kpiCard({
    required String title,
    required String value,
    required IconData icon,
    required Color color,
    VoidCallback? onTap,
  }) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final cardWidth = screenWidth < 480
        ? ((screenWidth - 56) / 2).clamp(142.0, 210.0).toDouble()
        : 210.0;
    return SizedBox(
      width: cardWidth,
      child: Card(
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                CircleAvatar(
                  backgroundColor: color.withAlpha(32),
                  foregroundColor: color,
                  child: Icon(icon),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        value,
                        style: TextStyle(
                          fontFamily: 'Inter',
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: color,
                        ),
                      ),
                      Text(title, style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
