import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/widgets/seas_brand_logo.dart';
import '../../../../core/widgets/seas_modern_ui.dart';
import '../../../../database/database_providers.dart';
import '../../../../database/repository_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../../exams/domain/entities/exam_entity.dart';
import '../../../pilot_ops/domain/entities/pilot_entities.dart';
import '../../../question_bank/domain/entities/question_item_entity.dart';

/// Main Commercial Overview & Cloud SaaS Synchronization Dashboard for **SEAS OMR**.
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
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);
    final pendingCount = ref
            .watch(pendingSyncCountForInstitutionProvider(widget.session.institutionId))
            .valueOrNull ??
        0;
    final syncState = ref.watch(syncControllerProvider);

    final inst = widget.institution;
    final p = widget.session.permissions;
    final logoBytes = inst?.logoBytes;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        // Executive Hero Command Banner
        SeasHeroBanner(
          leading: logoBytes != null
              ? Container(
                  width: 58,
                  height: 58,
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Image.memory(logoBytes, fit: BoxFit.contain),
                )
              : const SeasBrandMark(size: 56, variant: SeasLogoVariant.onDark),
          title: inst?.name ?? widget.session.institutionName,
          subtitle:
              '${widget.session.fullName} • ${s.isArabic ? widget.session.appRole.labelAr : widget.session.appRole.labelEn}',
          accentNote: s.tagline,
          trailing: SeasStatusPill(
            icon: widget.session.hasCloudToken ? Icons.verified_outlined : Icons.offline_pin_outlined,
            label: widget.session.hasCloudToken
                ? s.t('متصل بالنظام', 'Online')
                : s.t('وضع العمل المحلي', 'Local Mode'),
            color: widget.session.hasCloudToken ? tokens.tealAccent : tokens.goldAccent,
          ),
        ),
        const SizedBox(height: 18),

        // Live KPI Cards (Strictly scoped for Teachers!)
        StreamBuilder<List<StudentEntity>>(
          stream: studentRepo.watchStudents(widget.session.institutionId, includeArchived: false),
          builder: (context, studentsSnap) {
            final canSeeAllBanks = p.manageInstitution ||
                widget.session.hasRole('exam_manager') ||
                widget.session.hasRole('academic_manager');
            final canSeeAllExams = p.manageInstitution || widget.session.hasRole('exam_manager');
            return StreamBuilder<List<SubjectEntity>>(
              stream: instRepo.watchSubjects(widget.session.institutionId),
              builder: (context, subjSnap) {
                return StreamBuilder<List<QuestionItemEntity>>(
                  stream: qBankRepo.watchQuestions(
                    widget.session.institutionId,
                    createdByIds: canSeeAllBanks ? null : <String>{widget.session.userId},
                  ),
                  builder: (context, qSnap) {
                    return StreamBuilder<List<ExamEntity>>(
                      stream: examRepo.watchExams(widget.session.institutionId),
                      builder: (context, examsSnap) {
                        final studentCount = studentsSnap.data?.length ?? 0;
                        final subjectCount = subjSnap.data?.length ?? 0;
                        final qCount = qSnap.data?.length ?? 0;
                        final rawExams = examsSnap.data ?? const <ExamEntity>[];
                        final examCount = canSeeAllExams
                            ? rawExams.length
                            : rawExams.where((e) => e.createdBy == widget.session.userId).length;
                        final showOnboarding = p.manageInstitution && (subjectCount == 0 || studentCount == 0);

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Wrap(
                              spacing: 12,
                              runSpacing: 12,
                              children: [
                                if (p.manageStudents || p.manageInstitution)
                                  _kpiCard(
                                    title: s.t('الطلاب النشطون', 'Active Students'),
                                    value: '$studentCount',
                                    icon: Icons.school_outlined,
                                    color: tokens.primaryNavy,
                                    onTap: p.manageStudents ? () => widget.onNavigateKey('students') : null,
                                  ),
                                if (p.manageAcademicStructure || p.manageInstitution)
                                  _kpiCard(
                                    title: s.t('المواد الدراسية', 'Subjects'),
                                    value: '$subjectCount',
                                    icon: Icons.menu_book_outlined,
                                    color: tokens.secondaryBlue,
                                    onTap: p.manageAcademicStructure
                                        ? () => widget.onNavigateKey('structure')
                                        : null,
                                  ),
                                if (p.manageQuestionBank)
                                  _kpiCard(
                                    title: canSeeAllBanks
                                        ? s.t('أسئلة البنك', 'Bank Questions')
                                        : s.t('أسئلة بنكي', 'My Bank Questions'),
                                    value: '$qCount',
                                    icon: Icons.quiz_outlined,
                                    color: tokens.tealAccent,
                                    onTap: () => widget.onNavigateKey('qbank'),
                                  ),
                                if (p.manageExams)
                                  _kpiCard(
                                    title: canSeeAllExams
                                        ? s.t('الاختبارات', 'Examinations')
                                        : s.t('اختباراتي', 'My Exams'),
                                    value: '$examCount',
                                    icon: Icons.assignment_outlined,
                                    color: tokens.goldAccent,
                                    onTap: () => widget.onNavigateKey('exams'),
                                  ),
                                _kpiCard(
                                  title: s.t('عمليات بانتظار المزامنة', 'Pending Sync'),
                                  value: '$pendingCount',
                                  icon: Icons.sync_problem_outlined,
                                  color: pendingCount > 0 ? tokens.warning : tokens.success,
                                  onTap: widget.session.hasCloudToken ? () => unawaited(_runSync()) : null,
                                ),
                              ],
                            ),
                            if (showOnboarding) ...[
                              const SizedBox(height: 14),
                              Card(
                                color: tokens.subtleSurface,
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Icon(Icons.rocket_launch_outlined, color: tokens.primaryNavy, size: 20),
                                          const SizedBox(width: 8),
                                          Text(
                                            s.t('دليل تهيئة المدرسة السريع (4 خطوات مترابطة)', 'Quick School Setup Checklist'),
                                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 8,
                                        children: [
                                          ActionChip(
                                            avatar: Icon(
                                              subjectCount > 0 ? Icons.check_circle : Icons.looks_one_outlined,
                                              size: 16,
                                              color: subjectCount > 0 ? tokens.success : tokens.primaryNavy,
                                            ),
                                            label: Text(s.t('1. تهيئة المراحل والصفوف والمواد', '1. Setup Structure & Subjects')),
                                            onPressed: () => widget.onNavigateKey('structure'),
                                          ),
                                          ActionChip(
                                            avatar: const Icon(Icons.looks_two_outlined, size: 16),
                                            label: Text(s.t('2. إضافة المعلمين وتكليفهم', '2. Add & Assign Teachers')),
                                            onPressed: () => widget.onNavigateKey('teachers'),
                                          ),
                                          ActionChip(
                                            avatar: Icon(
                                              studentCount > 0 ? Icons.check_circle : Icons.looks_3_outlined,
                                              size: 16,
                                              color: studentCount > 0 ? tokens.success : tokens.primaryNavy,
                                            ),
                                            label: Text(s.t('3. إضافة أو استيراد الطلاب', '3. Add / Import Students')),
                                            onPressed: () => widget.onNavigateKey('students'),
                                          ),
                                          ActionChip(
                                            avatar: Icon(
                                              examCount > 0 ? Icons.check_circle : Icons.looks_4_outlined,
                                              size: 16,
                                              color: examCount > 0 ? tokens.success : tokens.primaryNavy,
                                            ),
                                            label: Text(s.t('4. إنشاء الاختبارات وبنك الأسئلة', '4. Create Exams & Bank')),
                                            onPressed: () => widget.onNavigateKey('exams'),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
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
        ),
        const SizedBox(height: 16),

        if (p.manageFees || p.manageInstitution) ...[
          StreamBuilder<List<StudentFeeAccountEntity>>(
            stream: pilotRepo.watchFeeAccounts(widget.session.institutionId),
            builder: (context, acctSnap) {
              final feeAccounts = acctSnap.data ?? const <StudentFeeAccountEntity>[];
              if (feeAccounts.isEmpty) return const SizedBox.shrink();
              var billed = 0.0;
              var paid = 0.0;
              var due = 0.0;
              for (final a in feeAccounts) {
                billed += a.totalCharged;
                paid += a.totalPaid;
                due += a.balanceDue;
              }
              final ratio = billed > 0 ? (paid / billed).clamp(0.0, 1.0) : 0.0;
              final cur = feeAccounts.first.currencyCode;
              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Row(
                      children: [
                        SeasCircularGauge(
                          progress: ratio,
                          centerLabel: '${(ratio * 100).toStringAsFixed(0)}%',
                          caption: s.t('تحصيل الرسوم', 'Fee Collection'),
                          color: tokens.tealAccent,
                          size: 82,
                        ),
                        const SizedBox(width: 20),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SeasSectionHeader(
                                title: s.t('المؤشر المالي للمؤسسة', 'Institutional Tuition Overview'),
                                trailing: TextButton(
                                  onPressed: () => widget.onNavigateKey('fees'),
                                  child: Text(s.t('إدارة الرسوم', 'Manage Fees')),
                                ),
                              ),
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 18,
                                runSpacing: 8,
                                children: [
                                  SeasStatusPill(
                                    label: '${s.t("المستحق", "Billed")}: ${billed.toStringAsFixed(0)} $cur',
                                    color: tokens.primaryNavy,
                                  ),
                                  SeasStatusPill(
                                    label: '${s.t("المحصّل", "Collected")}: ${paid.toStringAsFixed(0)} $cur',
                                    color: tokens.success,
                                  ),
                                  SeasStatusPill(
                                    label: '${s.t("المتبقي", "Due")}: ${due.toStringAsFixed(0)} $cur',
                                    color: due > 0 ? tokens.warning : tokens.success,
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ],

        // Quick Actions Card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SeasSectionHeader(
                  title: s.t('الوصول السريع للوحدات المؤسسية', 'Quick Institutional Workflows'),
                ),
                const SizedBox(height: 12),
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

        // Connection & Data Sync Status Panel (Clean Commercial UI — zero internal URLs)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      widget.session.hasCloudToken ? Icons.cloud_done_outlined : Icons.sync_outlined,
                      color: tokens.tealAccent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        s.t('حالة الاتصال وحفظ البيانات', 'Connection & Data Sync'),
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  widget.session.hasCloudToken
                      ? (pendingCount > 0
                          ? s.t(
                              'لديك $pendingCount تحديثات بانتظار المزامنة مع حساب المدرسة.',
                              'You have $pendingCount pending update(s) ready to sync.',
                            )
                          : s.t(
                              'جميع بيانات المدرسة محدثة ومتزامنة بأمان ✓',
                              'All school records are safely up to date ✓',
                            ))
                      : s.t(
                          'تعمل حالياً على البيانات المحفوظة على هذا الجهاز — ستُحفظ تغييراتك وتُرفع تلقائياً عند تسجيل الدخول بالإنترنت.',
                          'Working on local device data — changes will sync automatically when you sign in online.',
                        ),
                  style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                ),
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
                                ? s.t('جاري التحديث...', 'Syncing...')
                                : s.syncNow,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      OutlinedButton.icon(
                        onPressed: () =>
                            unawaited(ref.read(authSessionProvider.notifier).signOutToOffline()),
                        icon: const Icon(Icons.wifi_off_outlined),
                        label: Text(s.t('العمل بدون إنترنت', 'Work Offline')),
                      ),
                    ],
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
    return SeasMetricTile(
      width: 215,
      label: title,
      value: value,
      icon: icon,
      accentColor: color,
      onTap: onTap,
    );
  }
}
