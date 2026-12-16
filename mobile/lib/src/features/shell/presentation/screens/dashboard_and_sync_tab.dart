import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../screens/login_screen.dart';
import '../../../../core/config/app_platform.dart';
import '../../../../core/config/institution_terminology.dart';
import '../../../../core/config/supabase_config.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/database_providers.dart';
import '../../../../database/repository_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../../exams/domain/entities/exam_entity.dart';
import '../../../omr_grading/presentation/screens/sheet_studio_and_omr_lab_screen.dart';
import '../../../question_bank/domain/entities/question_item_entity.dart';

/// Main Overview & Supabase Bidirectional Cloud Sync Console (RBAC & Institution-Aware).
class DashboardAndSyncTab extends ConsumerStatefulWidget {
  final AuthSession session;
  final InstitutionEntity? institution;
  final InstitutionTerminology terminology;
  final ValueChanged<String> onNavigateKey;

  const DashboardAndSyncTab({
    super.key,
    required this.session,
    required this.institution,
    required this.terminology,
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
    if (_emailCtrl.text.trim().isEmpty || _passwordCtrl.text.isEmpty) {
      setState(() => _authMessage = 'يرجى إدخال البريد الإلكتروني وكلمة المرور لحساب Supabase.');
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
        _authMessage = 'تعذر الاتصال بالسحابة: ${authState.error}';
      } else {
        _authMessage = 'تم ربط الحساب السحابي بنجاح — يمكنك المزامنة الآن مع Supabase ✓';
        _passwordCtrl.clear();
      }
    });
  }

  Future<void> _runSync() async {
    final report = await ref.read(syncControllerProvider.notifier).runSyncNow();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(report.summaryAr)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final studentRepo = ref.watch(studentRepositoryProvider);
    final examRepo = ref.watch(examRepositoryProvider);
    final qBankRepo = ref.watch(questionBankRepositoryProvider);
    final pendingAsync = ref.watch(pendingSyncCountProvider);
    final syncState = ref.watch(syncControllerProvider);

    final pendingCount = pendingAsync.valueOrNull ?? 0;
    final inst = widget.institution;
    final terms = widget.terminology;
    final p = widget.session.permissions;
    final logoBytes = inst?.logoBytes;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Welcome Header Card with Institution Logo & Public Portal Code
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
                  width: 62,
                  height: 62,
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
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            inst?.name ?? widget.session.institutionName,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 19,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        Chip(
                          avatar: Icon(
                            widget.session.hasCloudToken ? Icons.cloud_done : Icons.offline_bolt,
                            color: widget.session.hasCloudToken
                                ? SeasTheme.successGreen
                                : SeasTheme.warningAmber,
                            size: 18,
                          ),
                          label: Text(
                            widget.session.hasCloudToken ? 'متصل بالسحابة' : 'وضع أوفلاين نشط',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'مرحباً ${widget.session.fullName} (${widget.session.appRole.labelAr}) • '
                      'رمز البوابة: ${inst?.code ?? widget.session.institutionCode} • '
                      'نوع الجهة: ${terms.entityLabelAr}',
                      style: const TextStyle(color: Colors.white70, fontSize: 12.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Live KPI Strip
        StreamBuilder<List<StudentEntity>>(
          stream: studentRepo.watchStudents(widget.session.institutionId),
          builder: (context, stSnap) {
            final learnerCount = stSnap.data?.length ?? 0;
            return StreamBuilder<List<ExamEntity>>(
              stream: examRepo.watchExams(widget.session.institutionId),
              builder: (context, exSnap) {
                final examCount = exSnap.data?.length ?? 0;
                return StreamBuilder<List<QuestionItemEntity>>(
                  stream: qBankRepo.watchQuestions(widget.session.institutionId),
                  builder: (context, qbSnap) {
                    final qCount = qbSnap.data?.length ?? 0;
                    return Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        if (p.manageLearners)
                          _OverviewStatTile(
                            label: terms.learnerPluralAr,
                            value: '$learnerCount',
                            icon: Icons.groups,
                            color: SeasTheme.navyPrimary,
                            onTap: () => widget.onNavigateKey('learners'),
                          ),
                        if (p.manageQuestionBank)
                          _OverviewStatTile(
                            label: 'بنك الأسئلة',
                            value: '$qCount',
                            icon: Icons.quiz,
                            color: const Color(0xFF2563EB),
                            onTap: () => widget.onNavigateKey('qbank'),
                          ),
                        if (p.manageExams)
                          _OverviewStatTile(
                            label: 'الاختبارات المحفوظة',
                            value: '$examCount',
                            icon: Icons.assignment,
                            color: SeasTheme.tealSecondary,
                            onTap: () => widget.onNavigateKey('exams'),
                          ),
                        _OverviewStatTile(
                          label: 'بانتظار المزامنة',
                          value: '$pendingCount',
                          icon: Icons.sync,
                          color: pendingCount > 0 ? SeasTheme.warningAmber : SeasTheme.successGreen,
                          onTap: () => unawaited(_runSync()),
                        ),
                      ],
                    );
                  },
                );
              },
            );
          },
        ),
        const SizedBox(height: 16),

        // RBAC-Filtered Quick Actions Grid
        const Text(
          'الإجراءات المتاحة حسب صلاحياتك (تعمل 100% أوفلاين)',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: SeasTheme.navyPrimary),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            if (p.manageLearners)
              _QuickActionCard(
                title: 'إدارة ${terms.learnerPluralAr} (CSV)',
                subtitle: 'إضافة واستيراد السجلات محلياً',
                icon: Icons.person_add_alt_1,
                onTap: () => widget.onNavigateKey('learners'),
              ),
            if (p.manageQuestionBank)
              _QuickActionCard(
                title: 'بنك الأسئلة (يدوي وآلي)',
                subtitle: 'إدخال يدوي أو رفع آلي عبر CSV',
                icon: Icons.quiz_outlined,
                onTap: () => widget.onNavigateKey('qbank'),
              ),
            if (p.manageExams)
              _QuickActionCard(
                title: 'إنشاء اختبار وورقة A4',
                subtitle: 'طباعة أوراق الإجابة بالشعار و QR',
                icon: Icons.picture_as_pdf_outlined,
                onTap: () => widget.onNavigateKey('exams'),
              ),
            if (p.gradeSheets)
              _QuickActionCard(
                title: 'التصحيح البصري OMR',
                subtitle: 'تصحيح دفعي ومراجعة الشواذ',
                icon: Icons.document_scanner_outlined,
                onTap: () => widget.onNavigateKey('grading'),
              ),
            if (p.viewReports)
              _QuickActionCard(
                title: 'التقارير و Excel / PDF',
                subtitle: 'تحليل الصعوبة وتصدير الكشوف',
                icon: Icons.analytics_outlined,
                onTap: () => widget.onNavigateKey('reports'),
              ),
            if (p.manageInstitution)
              _QuickActionCard(
                title: 'المستخدمون والصلاحيات',
                subtitle: 'تحديد صلاحيات كل عضو في النظام',
                icon: Icons.manage_accounts_outlined,
                onTap: () => widget.onNavigateKey('users'),
              ),
            if (p.manageInstitution)
              _QuickActionCard(
                title: 'هوية وشعار المؤسسة',
                subtitle: 'الاسم والشعار ونوع الجهة والبوابة',
                icon: Icons.business_outlined,
                onTap: () => widget.onNavigateKey('settings'),
              ),
            if (p.gradeSheets || p.manageExams)
              _QuickActionCard(
                title: 'استوديو ومختبر OMR',
                subtitle: 'اختبار المحرك الفوري بالمحاكاة',
                icon: Icons.science_outlined,
                onTap: () {
                  unawaited(
                    Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(builder: (_) => const SheetStudioAndOmrLabScreen()),
                    ),
                  );
                },
              ),
            if (AppPlatform.supportsLiveCameraScanner && p.gradeSheets)
              _QuickActionCard(
                title: 'ماسح الكاميرا المباشر',
                subtitle: 'التقاط حي بالكاميرا على الجوال',
                icon: Icons.qr_code_scanner,
                onTap: () {
                  unawaited(
                    Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(builder: (_) => const LoginScreen()),
                    ),
                  );
                },
              ),
          ],
        ),
        const SizedBox(height: 18),

        // Supabase Cloud Sync & Auth Card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.cloud_sync, color: SeasTheme.navyPrimary),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'محرك المزامنة السحابية ثنائية الاتجاه (Supabase)',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: SeasTheme.navyPrimary,
                        ),
                      ),
                    ),
                    if (pendingCount > 0)
                      Chip(
                        label: Text('$pendingCount معلق'),
                        backgroundColor: const Color(0xFFFEF3C7),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  'الخادم السحابي المربوط: ${SupabaseEnvConfig.url} • سياسات RLS مفعّلة',
                  style: TextStyle(fontSize: 12, color: Colors.black54),
                ),
                const SizedBox(height: 12),
                if (widget.session.hasCloudToken) ...[
                  Text(
                    'مسجل الدخول سحابياً كـ: ${widget.session.email} (${widget.session.appRole.labelAr})',
                    style: const TextStyle(fontWeight: FontWeight.w600, color: SeasTheme.successGreen),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: syncState.isLoading ? null : () => unawaited(_runSync()),
                        icon: const Icon(Icons.sync),
                        label: Text(
                          syncState.isLoading
                              ? 'جاري المزامنة مع Supabase...'
                              : 'مزامنة الآن (Push & Pull)',
                        ),
                        style: FilledButton.styleFrom(backgroundColor: SeasTheme.tealSecondary),
                      ),
                      OutlinedButton.icon(
                        onPressed: () =>
                            unawaited(ref.read(authSessionProvider.notifier).signOutToOffline()),
                        icon: const Icon(Icons.offline_pin_outlined),
                        label: const Text('التحول للوضع الأوفلاين'),
                      ),
                    ],
                  ),
                ] else ...[
                  const Text(
                    'يعمل التطبيق بالكامل بدون إنترنت الآن. يمكنك ربط حساب Supabase السحابي لمزامنة البيانات مع بقية الأجهزة وبوابة المتعلّم:',
                    style: TextStyle(fontSize: 12.5, color: Colors.black87),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      SizedBox(
                        width: 260,
                        child: TextField(
                          controller: _emailCtrl,
                          decoration: const InputDecoration(
                            labelText: 'البريد الإلكتروني (Supabase Auth)',
                            prefixIcon: Icon(Icons.email_outlined),
                          ),
                          keyboardType: TextInputType.emailAddress,
                        ),
                      ),
                      SizedBox(
                        width: 240,
                        child: TextField(
                          controller: _passwordCtrl,
                          obscureText: true,
                          decoration: const InputDecoration(
                            labelText: 'كلمة المرور',
                            prefixIcon: Icon(Icons.lock_outline),
                          ),
                        ),
                      ),
                      FilledButton.icon(
                        onPressed: _signingIn ? null : () => unawaited(_signInCloud()),
                        icon: const Icon(Icons.cloud_upload),
                        label: Text(_signingIn ? 'جاري الاتصال...' : 'ربط ومزامنة مع Supabase'),
                        style: FilledButton.styleFrom(backgroundColor: SeasTheme.navyPrimary),
                      ),
                    ],
                  ),
                ],
                if (_authMessage != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _authMessage!,
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ],
                if (syncState.valueOrNull != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: syncState.valueOrNull!.hasErrors
                          ? const Color(0xFFFEF3C7)
                          : const Color(0xFFECFDF5),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      syncState.valueOrNull!.summaryAr,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _OverviewStatTile extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  const _OverviewStatTile({
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 215,
      child: Card(
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                CircleAvatar(
                  backgroundColor: color.withAlpha(30),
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
                        style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: color),
                      ),
                      Text(label, style: const TextStyle(fontSize: 12.5, color: Colors.black54)),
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

class _QuickActionCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback onTap;

  const _QuickActionCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 225,
      child: Card(
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, color: SeasTheme.tealSecondary, size: 28),
                const SizedBox(height: 8),
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: SeasTheme.navyPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(subtitle, style: const TextStyle(fontSize: 12, color: Colors.black54)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
