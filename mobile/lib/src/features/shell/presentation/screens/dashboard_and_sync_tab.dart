import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/config/app_platform.dart';
import '../../../../core/config/supabase_config.dart';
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
  final TextEditingController _emailCtrl = TextEditingController();
  final TextEditingController _passwordCtrl = TextEditingController();
  bool _signingIn = false;
  String? _authMessage;

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _signInCloud() async {
    final s = SeasStrings.of(context);
    if (_emailCtrl.text.trim().isEmpty || _passwordCtrl.text.isEmpty) {
      setState(() {
        _authMessage = s.t(
          'يرجى إدخال البريد الإلكتروني وكلمة المرور لحساب Supabase.',
          'Please enter your cloud email and password.',
        );
      });
      return;
    }
    setState(() {
      _signingIn = true;
      _authMessage = null;
    });

    await ref.read(authSessionProvider.notifier).signInWithCloud(
          email: _emailCtrl.text.trim(),
          password: _passwordCtrl.text,
        );

    if (!mounted) return;
    final authState = ref.read(authSessionProvider);
    setState(() {
      _signingIn = false;
      if (authState.hasError) {
        _authMessage = '${s.t("تعذر الاتصال بالسحابة", "Cloud connection failed")}: ${authState.error}';
      } else {
        _authMessage = s.t(
          'تم ربط الحساب السحابي بنجاح — يمكنك المزامنة الآن مع SEAS OMR Cloud ✓',
          'Cloud account connected — ready to synchronize ✓',
        );
        _passwordCtrl.clear();
      }
    });
  }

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
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              if (logoBytes != null) ...[
                Container(
                  width: 58,
                  height: 58,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Image.memory(logoBytes, fit: BoxFit.contain),
                ),
                const SizedBox(width: 14),
              ] else ...[
                const SeasBrandMark(size: 54, variant: SeasLogoVariant.onDark),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      inst?.name ?? widget.session.institutionName,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 19,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${widget.session.fullName} • ${s.isArabic ? widget.session.appRole.labelAr : widget.session.appRole.labelEn}'
                      ' • ${AppPlatform.platformCode.toUpperCase()}',
                      style: const TextStyle(color: Colors.white70, fontSize: 12.5),
                    ),
                    const SizedBox(height: 4),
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
                      ? s.t('سحابة SEAS متصلة', 'Cloud Connected')
                      : s.t('وضع محلي مؤقت', 'Local Cache'),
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

        // Cloud SaaS Sync Panel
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
                        s.t('المزامنة السحابية الآمنة (SEAS OMR Cloud SaaS)', 'SEAS OMR Cloud Sync'),
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  SupabaseEnvConfig.url,
                  style: TextStyle(fontSize: 11.5, color: tokens.textSecondary, fontFamily: 'Inter'),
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
                        label: Text(s.t('فصل السحابة مؤقتاً', 'Disconnect Cloud')),
                      ),
                    ],
                  ),
                ] else ...[
                  TextField(
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: s.emailLabel,
                      prefixIcon: const Icon(Icons.email_outlined),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _passwordCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: s.passwordLabel,
                      prefixIcon: const Icon(Icons.lock_outline),
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _signingIn ? null : () => unawaited(_signInCloud()),
                    icon: const Icon(Icons.cloud_done_outlined),
                    label: Text(_signingIn ? '...' : s.signInCloud),
                  ),
                ],
                if (_authMessage != null) ...[
                  const SizedBox(height: 10),
                  Text(_authMessage!, style: const TextStyle(fontSize: 12.5)),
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
    return SizedBox(
      width: 210,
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
