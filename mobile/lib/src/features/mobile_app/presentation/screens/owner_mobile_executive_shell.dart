import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/app_preferences_providers.dart';
import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/user_friendly_errors.dart';
import '../../../../core/widgets/seas_brand_logo.dart';
import '../../../../core/widgets/seas_modern_ui.dart';
import '../../../../database/database_providers.dart';
import '../../../../database/repository_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../academic/domain/repositories/institutional_repository.dart';
import '../../../academic/presentation/screens/student_360_screen.dart';
import '../../../academic/presentation/screens/teacher_360_screen.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../../exams/domain/entities/exam_entity.dart';
import '../../../pilot_ops/domain/entities/pilot_entities.dart';
import '../../../pilot_ops/domain/repositories/pilot_operations_repository.dart';
import '../../../pilot_ops/presentation/screens/homework_screen.dart';
import '../../../pilot_ops/presentation/screens/notes_and_notifications_screen.dart';
import '../../../reports/presentation/screens/reports_screen.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';

/// Independent **Executive Android Mobile Companion** for Institution Owners & Principals.
///
/// Purpose-built for mobile (NOT a miniaturized Windows desktop admin screen!):
/// - Laser-focused on **Real-Time Monitoring, Executive Approvals, Financial Pulse, Reports & 360° Lookups**.
/// - Heavy setup/data-entry tasks (K-12 structure authoring, bulk Excel imports, 15-switch RBAC matrices,
///   WhatsApp gateway config) remain exclusively on the Windows Desktop Workstation.
class OwnerMobileExecutiveShell extends ConsumerStatefulWidget {
  final AuthSession session;
  final InstitutionEntity? institution;

  const OwnerMobileExecutiveShell({
    super.key,
    required this.session,
    required this.institution,
  });

  @override
  ConsumerState<OwnerMobileExecutiveShell> createState() => _OwnerMobileExecutiveShellState();
}

class _OwnerMobileExecutiveShellState extends ConsumerState<OwnerMobileExecutiveShell> {
  int _tabIndex = 0; // 0: Pulse, 1: Approvals & Oversight, 2: Reports, 3: Finance, 4: Directory & Broadcast
  int _oversightSegment = 0; // 0: Pending Approvals, 1: Homework Oversight
  int _directorySegment = 0; // 0: Students 360, 1: Teachers 360
  String _financeFilter = 'ALL'; // ALL | due | paid | exempted
  final TextEditingController _dirSearchCtrl = TextEditingController();
  String _dirQuery = '';

  @override
  void dispose() {
    _dirSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openProfileSheet(int pendingSync) async {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final session = widget.session;
    final instName = widget.institution?.name ?? session.institutionName;

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: tokens.cardSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: tokens.primaryNavy,
                    foregroundColor: Colors.white,
                    child: const Icon(Icons.admin_panel_settings_outlined, size: 26),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          session.fullName,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                        ),
                        Text(
                          '$instName • ${s.isArabic ? session.appRole.labelAr : session.appRole.labelEn}',
                          style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  SeasStatusPill(
                    label: session.hasCloudToken ? s.t('متصل', 'Online') : s.t('محلي', 'Offline'),
                    color: session.hasCloudToken ? tokens.success : tokens.warning,
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: tokens.subtleSurface,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    Icon(Icons.phone_android_rounded, size: 18, color: tokens.tealAccent),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        s.t(
                          'وضع الجوال التنفيذي: مخصّص للمراقبة والاعتمادات والتقارير السريعة. الإعدادات التفصيلية الكاملة متاحة على نسخة الكمبيوتر.',
                          'Executive Mobile Mode: tailored for monitoring, approvals & reports. Full setup tools live on Desktop.',
                        ),
                        style: TextStyle(fontSize: 11.8, color: tokens.textSecondary),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (session.memberships.length > 1 && session.hasCloudToken) ...[
                ListTile(
                  leading: const Icon(Icons.swap_horiz_rounded),
                  title: Text(s.t('تبديل المؤسسة النشطة', 'Switch Institution')),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    unawaited(_openInstitutionSwitcherDialog());
                  },
                ),
              ],
              ListTile(
                leading: Icon(session.hasCloudToken ? Icons.cloud_sync_outlined : Icons.sync_outlined),
                title: Text(s.t('مزامنة البيانات الآن', 'Sync Data Now')),
                trailing: pendingSync > 0
                    ? SeasStatusPill(label: '$pendingSync', color: tokens.warning)
                    : Icon(Icons.check_circle_outline, color: tokens.success, size: 20),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  final report = await ref.read(syncControllerProvider.notifier).runSyncNow();
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(report.summaryAr)));
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.translate_rounded),
                title: Text(s.switchLanguage),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(ref.read(appLocaleProvider.notifier).toggleLocale());
                },
              ),
              ListTile(
                leading: const Icon(Icons.brightness_6_outlined),
                title: Text(s.toggleTheme),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(ref.read(appThemeModeProvider.notifier).toggleThemeMode());
                },
              ),
              const Divider(height: 16),
              ListTile(
                leading: Icon(Icons.logout_rounded, color: tokens.danger),
                title: Text(s.signOut, style: TextStyle(color: tokens.danger, fontWeight: FontWeight.w700)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(ref.read(authSessionProvider.notifier).signOutCompletely());
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openInstitutionSwitcherDialog() async {
    final s = SeasStrings.of(context);
    final session = widget.session;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('تبديل المؤسسة النشطة', 'Switch Active Institution')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final m in session.memberships)
              ListTile(
                leading: Icon(
                  m.institutionId == session.institutionId
                      ? Icons.check_circle_rounded
                      : Icons.business_outlined,
                ),
                title: Text(m.institutionName),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  if (m.institutionId == session.institutionId) return;
                  try {
                    await ref.read(authSessionProvider.notifier).switchActiveInstitution(m.institutionId);
                  } catch (e) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
                      );
                    }
                  }
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openQuickBroadcastDialog() async {
    final s = SeasStrings.of(context);
    final titleCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();
    var audience = 'all';

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('إرسال إعلان وتعميم سريع', 'Quick School Broadcast')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  value: audience,
                  decoration: InputDecoration(labelText: s.t('الفئة المستهدفة', 'Audience')),
                  items: [
                    DropdownMenuItem<String>(value: 'all', child: Text(s.t('الجميع (معلمون وأولياء أمور وطلاب)', 'Everyone'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem<String>(value: 'students_guardians', child: Text(s.t('أولياء الأمور والطلاب', 'Guardians & Students'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem<String>(value: 'teachers', child: Text(s.t('الكادر التعليمي فقط', 'Teachers Only'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) {
                    if (v != null) setDlg(() => audience = v);
                  },
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: titleCtrl,
                  decoration: InputDecoration(labelText: s.t('عنوان الإعلان *', 'Title *')),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: bodyCtrl,
                  maxLines: 3,
                  decoration: InputDecoration(labelText: s.t('نص الرسالة *', 'Message *')),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton.icon(
              onPressed: () async {
                if (titleCtrl.text.trim().isEmpty || bodyCtrl.text.trim().isEmpty) return;
                await ref.read(institutionalRepositoryProvider).publishAnnouncement(
                      institutionId: widget.session.institutionId,
                      audience: audience,
                      title: titleCtrl.text.trim(),
                      body: bodyCtrl.text.trim(),
                      createdBy: widget.session.userId,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(s.t('تم نشر الإعلان بنجاح ✓', 'Announcement published ✓'))),
                  );
                }
              },
              icon: const Icon(Icons.send_rounded, size: 17),
              label: Text(s.t('إرسال الآن', 'Publish')),
            ),
          ],
        ),
      ),
    );
    titleCtrl.dispose();
    bodyCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final session = widget.session;
    final inst = widget.institution;
    final instName = inst?.name ?? session.institutionName;
    final logoBytes = inst?.logoBytes;

    final studentRepo = ref.watch(studentRepositoryProvider);
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);
    final examRepo = ref.watch(examRepositoryProvider);
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);
    final pendingSync =
        ref.watch(pendingSyncCountForInstitutionProvider(session.institutionId)).valueOrNull ?? 0;
    final todayIso = DateTime.now().toIso8601String().substring(0, 10);

    return StreamBuilder<List<StudentEntity>>(
      stream: studentRepo.watchStudents(session.institutionId, includeArchived: false),
      builder: (context, stuSnap) {
        final students = stuSnap.data ?? const <StudentEntity>[];
        final stuMap = <String, StudentEntity>{for (final st in students) st.id: st};
        return StreamBuilder<List<TeacherProfileEntity>>(
          stream: s2Repo.watchTeacherProfiles(session.institutionId),
          builder: (context, teachSnap) {
            final teachers = teachSnap.data ?? const <TeacherProfileEntity>[];
            return StreamBuilder<List<ExamEntity>>(
              stream: examRepo.watchExams(session.institutionId),
              builder: (context, examSnap) {
                final exams = examSnap.data ?? const <ExamEntity>[];
                return StreamBuilder<List<StudentFeeAccountEntity>>(
                  stream: pilotRepo.watchFeeAccounts(session.institutionId),
                  builder: (context, acctSnap) {
                    final feeAccounts = acctSnap.data ?? const <StudentFeeAccountEntity>[];
                    return StreamBuilder<List<StudentFeePaymentEntity>>(
                      stream: pilotRepo.watchFeePayments(session.institutionId),
                      builder: (context, paySnap) {
                        final payments = paySnap.data ?? const <StudentFeePaymentEntity>[];
                        return StreamBuilder<List<AttendanceSessionEntity>>(
                          stream: pilotRepo.watchAttendanceSessions(session.institutionId, dateIso: todayIso),
                          builder: (context, attSnap) {
                            final todayAttendance = attSnap.data ?? const <AttendanceSessionEntity>[];
                            final pendingPayments = payments
                                .where((p) => p.paymentStatus == 'pending' || p.paymentStatus == 'submitted')
                                .toList();
                            final pendingAttendance =
                                todayAttendance.where((a) => !a.isApproved).toList();
                            final totalPendingApprovals =
                                pendingPayments.length + pendingAttendance.length;

                            final dockItems = <SeasMobileDockItem>[
                              SeasMobileDockItem(
                                keyId: 'pulse',
                                label: s.t('النبض', 'Pulse'),
                                icon: Icons.insights_outlined,
                                selectedIcon: Icons.insights_rounded,
                              ),
                              SeasMobileDockItem(
                                keyId: 'approvals',
                                label: s.t('المتابعة', 'Oversight'),
                                icon: Icons.verified_outlined,
                                selectedIcon: Icons.verified_rounded,
                                badgeCount: totalPendingApprovals,
                              ),
                              SeasMobileDockItem(
                                keyId: 'reports',
                                label: s.t('التقارير', 'Reports'),
                                icon: Icons.analytics_outlined,
                                selectedIcon: Icons.analytics_rounded,
                              ),
                              SeasMobileDockItem(
                                keyId: 'finance',
                                label: s.t('المالية', 'Finance'),
                                icon: Icons.account_balance_wallet_outlined,
                                selectedIcon: Icons.account_balance_wallet_rounded,
                              ),
                              SeasMobileDockItem(
                                keyId: 'directory',
                                label: s.t('الدليل', 'Directory'),
                                icon: Icons.people_alt_outlined,
                                selectedIcon: Icons.people_alt_rounded,
                              ),
                            ];

                            return Scaffold(
                              backgroundColor: tokens.pageBackground,
                              body: SafeArea(
                                bottom: false,
                                child: Column(
                                  children: [
                                    // Sleek Native Mobile Executive Header (zero heavy desktop AppBar!)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                                      child: Row(
                                        children: [
                                          if (logoBytes != null)
                                            ClipRRect(
                                              borderRadius: BorderRadius.circular(11),
                                              child: Image.memory(
                                                logoBytes,
                                                width: 38,
                                                height: 38,
                                                fit: BoxFit.contain,
                                              ),
                                            )
                                          else
                                            const SeasBrandMark(size: 36),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  instName,
                                                  style: TextStyle(
                                                    fontSize: 15.5,
                                                    fontWeight: FontWeight.w800,
                                                    color: tokens.textPrimary,
                                                  ),
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                                Text(
                                                  s.t('لوحة المتابعة التنفيذية', 'Executive Companion'),
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.w600,
                                                    color: tokens.tealAccent,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          StreamBuilder<int>(
                                            stream: pilotRepo.watchUnreadNotificationsCount(
                                              session.institutionId,
                                              session.userId,
                                            ),
                                            builder: (context, unreadSnap) {
                                              final unread = unreadSnap.data ?? 0;
                                              return IconButton(
                                                onPressed: () => Navigator.of(context).push(
                                                  MaterialPageRoute<void>(
                                                    builder: (_) => Scaffold(
                                                      appBar: AppBar(
                                                        title: Text(s.t('مركز الإشعارات', 'Notifications')),
                                                      ),
                                                      body: NotesAndNotificationsScreen(
                                                        institutionId: session.institutionId,
                                                        currentUserId: session.userId,
                                                        canManageNotes: session.permissions.manageNotes,
                                                        canViewSensitiveNotes:
                                                            session.permissions.viewSensitiveNotes,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                icon: Badge(
                                                  isLabelVisible: unread > 0,
                                                  label: Text('$unread'),
                                                  child: Icon(
                                                    Icons.notifications_none_rounded,
                                                    color: tokens.textPrimary,
                                                  ),
                                                ),
                                              );
                                            },
                                          ),
                                          const SizedBox(width: 4),
                                          InkWell(
                                            onTap: () => unawaited(_openProfileSheet(pendingSync)),
                                            borderRadius: BorderRadius.circular(20),
                                            child: Container(
                                              padding: const EdgeInsets.all(2),
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                border: Border.all(color: tokens.tealAccent, width: 1.8),
                                              ),
                                              child: CircleAvatar(
                                                radius: 17,
                                                backgroundColor: tokens.primaryNavy,
                                                foregroundColor: Colors.white,
                                                child: Text(
                                                  session.fullName.isNotEmpty
                                                      ? session.fullName.characters.first
                                                      : 'م',
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w800,
                                                    fontSize: 14,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Expanded(
                                      child: switch (_tabIndex) {
                                        0 => _buildPulseTab(
                                            s,
                                            tokens,
                                            instName: instName,
                                            students: students,
                                            teachers: teachers,
                                            exams: exams,
                                            feeAccounts: feeAccounts,
                                            pendingPayments: pendingPayments,
                                            todayAttendance: todayAttendance,
                                            pendingAttendance: pendingAttendance,
                                            pendingSync: pendingSync,
                                          ),
                                        1 => _buildOversightTab(
                                            s,
                                            tokens,
                                            stuMap: stuMap,
                                            pendingPayments: pendingPayments,
                                            pendingAttendance: pendingAttendance,
                                            pilotRepo: pilotRepo,
                                            instRepo: instRepo,
                                          ),
                                        2 => ReportsScreen(
                                            institutionId: session.institutionId,
                                            institutionName: instName,
                                            institutionLogoBytes: logoBytes,
                                            canExportReports: session.permissions.exportReports,
                                          ),
                                        3 => (session.permissions.manageFees || session.permissions.approveFeePayments)
                                            ? _buildFinancePulseTab(
                                                s,
                                                tokens,
                                                feeAccounts: feeAccounts,
                                                stuMap: stuMap,
                                              )
                                            : Center(
                                                child: Padding(
                                                  padding: const EdgeInsets.all(24),
                                                  child: Text(
                                                    s.t(
                                                      'البيانات المالية محصورة بأصحاب صلاحية الرسوم والمالية فقط.',
                                                      'Financial data is restricted to authorized finance roles.',
                                                    ),
                                                    textAlign: TextAlign.center,
                                                  ),
                                                ),
                                              ),
                                        _ => _buildDirectoryAndBroadcastTab(
                                            s,
                                            tokens,
                                            students: students,
                                            teachers: teachers,
                                          ),
                                      },
                                    ),
                                  ],
                                ),
                              ),
                              bottomNavigationBar: SeasFloatingMobileDock(
                                items: dockItems,
                                selectedIndex: _tabIndex,
                                onSelect: (i) => setState(() => _tabIndex = i),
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

  Widget _buildPulseTab(
    SeasStrings s,
    SeasTokens tokens, {
    required String instName,
    required List<StudentEntity> students,
    required List<TeacherProfileEntity> teachers,
    required List<ExamEntity> exams,
    required List<StudentFeeAccountEntity> feeAccounts,
    required List<StudentFeePaymentEntity> pendingPayments,
    required List<AttendanceSessionEntity> todayAttendance,
    required List<AttendanceSessionEntity> pendingAttendance,
    required int pendingSync,
  }) {
    var totalCharged = 0.0;
    var totalPaid = 0.0;
    for (final a in feeAccounts) {
      totalCharged += a.totalCharged;
      totalPaid += a.totalPaid;
    }
    final collectionRatio = totalCharged > 0 ? (totalPaid / totalCharged).clamp(0.0, 1.0) : 0.0;
    final approvedAttCount = todayAttendance.where((a) => a.isApproved).length;
    final attendanceApprovalRatio = todayAttendance.isNotEmpty
        ? (approvedAttCount / todayAttendance.length).clamp(0.0, 1.0)
        : 0.0;
    final activeTeachers = teachers.where((t) => t.isActive).length;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
      children: [
        SeasHeroBanner(
          leading: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: Colors.white.withAlpha(28),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(Icons.auto_graph_rounded, color: Colors.white, size: 26),
          ),
          title: s.t('مرحباً، ${widget.session.fullName}', 'Welcome, ${widget.session.fullName}'),
          subtitle: s.t('ملخص الأداء الفوري لـ $instName', 'Live Executive Pulse — $instName'),
          accentNote: pendingSync > 0
              ? s.t('• $pendingSync تحديثات بانتظار المزامنة', '• $pendingSync pending updates')
              : s.t('• جميع مؤشرات المدرسة محدّثة ✓', '• All school metrics up to date ✓'),
          bottomContent: Row(
            children: [
              _heroMiniPill(s.t('الطلاب', 'Students'), '${students.length}'),
              const SizedBox(width: 8),
              _heroMiniPill(s.t('المعلمون', 'Teachers'), '$activeTeachers'),
              const SizedBox(width: 8),
              _heroMiniPill(s.t('الاختبارات', 'Exams'), '${exams.length}'),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Executive Circular Gauges Card
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SeasSectionHeader(
                  title: s.t('مؤشرات الأداء اليومية', 'Live Performance Gauges'),
                  subtitle: s.t('المالية والحضور في نظرة واحدة', 'Finance & Attendance at a glance'),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => setState(() => _tabIndex = 3),
                        borderRadius: BorderRadius.circular(14),
                        child: SeasCircularGauge(
                          progress: collectionRatio,
                          centerLabel: '${(collectionRatio * 100).toStringAsFixed(0)}%',
                          caption: s.t('تحصيل الرسوم', 'Fee Collection'),
                          color: tokens.tealAccent,
                          size: 86,
                        ),
                      ),
                    ),
                    Expanded(
                      child: InkWell(
                        onTap: () => setState(() => _tabIndex = 1),
                        borderRadius: BorderRadius.circular(14),
                        child: SeasCircularGauge(
                          progress: attendanceApprovalRatio,
                          centerLabel: '${(attendanceApprovalRatio * 100).toStringAsFixed(0)}%',
                          caption: s.t('اعتماد حضور اليوم', 'Today Attendance'),
                          color: tokens.info,
                          size: 86,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // Decisions Needed Now
        SeasSectionHeader(
          title: s.t('بنود تحتاج قرارك الآن', 'Pending Executive Decisions'),
          trailing: SeasStatusPill(
            label: '${pendingPayments.length + pendingAttendance.length}',
            color: (pendingPayments.length + pendingAttendance.length) > 0
                ? tokens.warning
                : tokens.success,
          ),
        ),
        const SizedBox(height: 10),
        if (pendingPayments.isEmpty && pendingAttendance.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: tokens.success.withAlpha(32),
                    foregroundColor: tokens.success,
                    child: const Icon(Icons.check_rounded),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      s.t('ممتاز! لا توجد اعتمادات معلقة حالياً — كل الأمور تسير بسلاسة.',
                          'All clear! No pending approvals at the moment.'),
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          )
        else ...[
          if (pendingPayments.isNotEmpty)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: tokens.warning.withAlpha(32),
                  foregroundColor: tokens.warning,
                  child: const Icon(Icons.payments_outlined),
                ),
                title: Text(
                  s.t('${pendingPayments.length} دفعات مالية بانتظار اعتمادك',
                      '${pendingPayments.length} tuition payment(s) awaiting approval'),
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                ),
                subtitle: Text(s.t('اضغط للمراجعة والاعتماد الفوري', 'Tap to review & verify')),
                trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 15),
                onTap: () => setState(() {
                  _oversightSegment = 0;
                  _tabIndex = 1;
                }),
              ),
            ),
          if (pendingAttendance.isNotEmpty)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: tokens.info.withAlpha(32),
                  foregroundColor: tokens.info,
                  child: const Icon(Icons.fact_check_outlined),
                ),
                title: Text(
                  s.t('${pendingAttendance.length} كشوف حضور اليوم بانتظار الاعتماد',
                      '${pendingAttendance.length} attendance sheet(s) awaiting approval'),
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                ),
                subtitle: Text(s.t('اعتماد الكشف يُفعّل إشعارات الغياب لأولياء الأمور',
                    'Approving dispatches absence alerts to guardians')),
                trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 15),
                onTap: () => setState(() {
                  _oversightSegment = 0;
                  _tabIndex = 1;
                }),
              ),
            ),
        ],
        const SizedBox(height: 16),

        // Quick Executive Actions Grid
        SeasSectionHeader(title: s.t('وصول تنفيذي سريع', 'Quick Executive Actions')),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: SeasMetricTile(
                label: s.t('التقارير والتحليلات', 'Reports'),
                value: '${exams.length}',
                sublabel: s.t('عرض ومشاركة PDF/Excel', 'View & Share'),
                icon: Icons.analytics_outlined,
                accentColor: tokens.tealAccent,
                onTap: () => setState(() => _tabIndex = 2),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SeasMetricTile(
                label: s.t('تعميم سريع', 'Broadcast'),
                value: s.t('إعلان', 'Notice'),
                sublabel: s.t('للمعلمين وأولياء الأمور', 'Staff & Parents'),
                icon: Icons.campaign_outlined,
                accentColor: tokens.goldAccent,
                onTap: () => unawaited(_openQuickBroadcastDialog()),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _heroMiniPill(String label, String value) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white.withAlpha(22),
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: Colors.white.withAlpha(35)),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 17,
                fontWeight: FontWeight.w800,
              ),
            ),
            Text(
              label,
              style: TextStyle(color: Colors.white.withAlpha(200), fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOversightTab(
    SeasStrings s,
    SeasTokens tokens, {
    required Map<String, StudentEntity> stuMap,
    required List<StudentFeePaymentEntity> pendingPayments,
    required List<AttendanceSessionEntity> pendingAttendance,
    required PilotOperationsRepository pilotRepo,
    required InstitutionalRepository instRepo,
  }) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: SegmentedButton<int>(
            segments: [
              ButtonSegment<int>(
                value: 0,
                icon: const Icon(Icons.verified_outlined, size: 17),
                label: Text(s.t('الاعتمادات (${pendingPayments.length + pendingAttendance.length})', 'Approvals')),
              ),
              ButtonSegment<int>(
                value: 1,
                icon: const Icon(Icons.menu_book_outlined, size: 17),
                label: Text(s.t('متابعة الواجبات', 'Homework')),
              ),
            ],
            selected: <int>{_oversightSegment},
            onSelectionChanged: (sel) => setState(() => _oversightSegment = sel.first),
          ),
        ),
        Expanded(
          child: _oversightSegment == 1
              ? HomeworkScreen(
                  institutionId: widget.session.institutionId,
                  currentUserId: widget.session.userId,
                  canManage: false,
                  canGrade: false,
                  isOversightOnly: true,
                )
              : StreamBuilder<List<AcademicUnitEntity>>(
                  stream: instRepo.watchAcademicUnits(widget.session.institutionId),
                  builder: (context, unitSnap) {
                    final units = unitSnap.data ?? const <AcademicUnitEntity>[];
                    final unitMap = {for (final u in units) u.id: u.name};
                    if (pendingPayments.isEmpty && pendingAttendance.isEmpty) {
                      return SeasModernEmptyState(
                        icon: Icons.verified_rounded,
                        title: s.t('لا توجد اعتمادات معلقة', 'No Pending Approvals'),
                        subtitle: s.t(
                          'جميع كشوف الحضور والدفعات المالية معتمدة ومحدّثة.',
                          'All attendance sheets and tuition payments are up to date.',
                        ),
                      );
                    }
                    return ListView(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                      children: [
                        if (pendingAttendance.isNotEmpty) ...[
                          SeasSectionHeader(
                            title: s.t('كشوف حضور اليوم بانتظار الاعتماد', 'Today Attendance Sheets'),
                          ),
                          const SizedBox(height: 8),
                          for (final att in pendingAttendance)
                            Card(
                              margin: const EdgeInsets.only(bottom: 10),
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Row(
                                  children: [
                                    CircleAvatar(
                                      backgroundColor: tokens.info.withAlpha(30),
                                      foregroundColor: tokens.info,
                                      child: const Icon(Icons.fact_check_outlined),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            unitMap[att.academicUnitId] ?? att.academicUnitId,
                                            style: const TextStyle(fontWeight: FontWeight.w800),
                                          ),
                                          Text(
                                            '${att.attendanceDateIso} • ${att.attendanceMode == "lesson" ? s.t("حضور حصة", "Lesson") : s.t("حضور يومي", "Daily")}',
                                            style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                                          ),
                                        ],
                                      ),
                                    ),
                                    FilledButton.tonalIcon(
                                      onPressed: () async {
                                        final messenger = ScaffoldMessenger.of(context);
                                        final notified = await pilotRepo.approveAttendanceSessionAndNotify(
                                          sessionId: att.id,
                                          approvedBy: widget.session.userId,
                                        );
                                        if (mounted) {
                                          messenger.showSnackBar(
                                            SnackBar(
                                              content: Text(s.t(
                                                'تم اعتماد الكشف وإرسال $notified إشعار غياب ✓',
                                                'Attendance approved ($notified alerts sent) ✓',
                                              )),
                                            ),
                                          );
                                        }
                                      },
                                      icon: const Icon(Icons.check_rounded, size: 17),
                                      label: Text(s.t('اعتماد', 'Approve')),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          const SizedBox(height: 12),
                        ],
                        if (pendingPayments.isNotEmpty &&
                            (widget.session.permissions.approveFeePayments ||
                                widget.session.permissions.manageFees)) ...[
                          SeasSectionHeader(
                            title: s.t('دفعات مالية بانتظار الاعتماد', 'Pending Tuition Payments'),
                          ),
                          const SizedBox(height: 8),
                          for (final pay in pendingPayments)
                            Card(
                              margin: const EdgeInsets.only(bottom: 10),
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            stuMap[pay.studentId]?.fullName ?? pay.studentId,
                                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5),
                                          ),
                                        ),
                                        SeasStatusPill(
                                          label: '${pay.amount.toStringAsFixed(0)} ${pay.currencyCode}',
                                          color: tokens.warning,
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '${pay.paymentMethod == "bank_transfer" ? s.t("تحويل بنكي", "Bank Transfer") : s.t("نقداً", "Cash")}'
                                      '${pay.transferReference != null ? " • ${pay.transferReference}" : ""}',
                                      style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                                    ),
                                    const SizedBox(height: 10),
                                    if (widget.session.permissions.approveFeePayments)
                                    Row(
                                      children: [
                                        Expanded(
                                          child: FilledButton.icon(
                                            onPressed: () async {
                                              final messenger = ScaffoldMessenger.of(context);
                                              try {
                                                await pilotRepo.verifyTuitionPayment(
                                                  paymentId: pay.id,
                                                  verifierUserId: widget.session.userId,
                                                  isInstitutionOwner:
                                                      widget.session.hasRole('institution_owner'),
                                                  approve: true,
                                                );
                                              } catch (e) {
                                                if (mounted) {
                                                  messenger.showSnackBar(
                                                    SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
                                                  );
                                                }
                                              }
                                            },
                                            icon: const Icon(Icons.check_circle_outline, size: 17),
                                            label: Text(s.t('اعتماد الدفعة', 'Verify')),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        OutlinedButton(
                                          onPressed: () async {
                                            final messenger = ScaffoldMessenger.of(context);
                                            try {
                                              await pilotRepo.verifyTuitionPayment(
                                                paymentId: pay.id,
                                                verifierUserId: widget.session.userId,
                                                isInstitutionOwner:
                                                    widget.session.hasRole('institution_owner'),
                                                approve: false,
                                                reason: s.t('رفض من الإدارة التنفيذية', 'Rejected by executive'),
                                              );
                                            } catch (e) {
                                              if (mounted) {
                                                messenger.showSnackBar(
                                                  SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
                                                );
                                              }
                                            }
                                          },
                                          child: Text(s.t('رفض', 'Reject'), style: TextStyle(color: tokens.danger)),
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
                ),
        ),
      ],
    );
  }

  Widget _buildFinancePulseTab(
    SeasStrings s,
    SeasTokens tokens, {
    required List<StudentFeeAccountEntity> feeAccounts,
    required Map<String, StudentEntity> stuMap,
  }) {
    var totalBilled = 0.0;
    var totalPaid = 0.0;
    var totalDue = 0.0;
    for (final a in feeAccounts) {
      totalBilled += a.totalCharged;
      totalPaid += a.totalPaid;
      totalDue += a.balanceDue;
    }
    final ratio = totalBilled > 0 ? (totalPaid / totalBilled).clamp(0.0, 1.0) : 0.0;
    final cur = feeAccounts.isNotEmpty ? feeAccounts.first.currencyCode : 'YER';

    final filtered = feeAccounts.where((a) {
      if (_financeFilter == 'due') return !a.isExempted && a.balanceDue > 0;
      if (_financeFilter == 'paid') return a.accountStatus == 'clear' || a.accountStatus == 'paid';
      if (_financeFilter == 'exempted') return a.isExempted;
      return true;
    }).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                SeasCircularGauge(
                  progress: ratio,
                  centerLabel: '${(ratio * 100).toStringAsFixed(0)}%',
                  caption: s.t('نسبة التحصيل', 'Collected'),
                  color: tokens.tealAccent,
                  size: 86,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _financeRow(s.t('إجمالي المستحق', 'Billed'), '${totalBilled.toStringAsFixed(0)} $cur', tokens.textPrimary),
                      const SizedBox(height: 6),
                      _financeRow(s.t('المحصّل فعلياً', 'Collected'), '${totalPaid.toStringAsFixed(0)} $cur', tokens.success),
                      const SizedBox(height: 6),
                      _financeRow(s.t('المتبقي', 'Outstanding'), '${totalDue.toStringAsFixed(0)} $cur', tokens.warning),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final f in <(String, String)>[
                ('ALL', s.t('الكل (${feeAccounts.length})', 'All')),
                ('due', s.t('متبقي عليهم', 'Outstanding')),
                ('paid', s.t('مسدّد بالكامل', 'Paid')),
                ('exempted', s.t('معفى', 'Exempted')),
              ]) ...[
                ChoiceChip(
                  label: Text(f.$2),
                  selected: _financeFilter == f.$1,
                  onSelected: (_) => setState(() => _financeFilter = f.$1),
                ),
                const SizedBox(width: 6),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (filtered.isEmpty)
          SeasModernEmptyState(
            icon: Icons.account_balance_wallet_outlined,
            title: s.t('لا توجد حسابات مطابقة', 'No Matching Accounts'),
            subtitle: s.t('تصدر الرسوم الدراسية الجماعية من نسخة الكمبيوتر وتتابعها هنا لحظياً.',
                'Generate tuition batches on Desktop and track collection live here.'),
          )
        else
          for (final a in filtered)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            stuMap[a.studentId]?.fullName ?? a.studentId,
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                        ),
                        SeasStatusPill(
                          label: a.isExempted
                              ? s.t('معفى', 'Exempt')
                              : (a.balanceDue <= 0 ? s.t('مسدّد', 'Clear') : '${a.balanceDue.toStringAsFixed(0)} ${a.currencyCode}'),
                          color: a.isExempted || a.balanceDue <= 0 ? tokens.success : tokens.warning,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: LinearProgressIndicator(
                        minHeight: 7,
                        value: a.totalCharged > 0 ? (a.totalPaid / a.totalCharged).clamp(0.0, 1.0) : 1.0,
                        backgroundColor: tokens.subtleSurface,
                        color: a.balanceDue <= 0 ? tokens.success : tokens.tealAccent,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${s.t("المدفوع", "Paid")}: ${a.totalPaid.toStringAsFixed(0)} / ${a.totalCharged.toStringAsFixed(0)} ${a.currencyCode}',
                      style: TextStyle(fontSize: 11.5, color: tokens.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  Widget _financeRow(String label, String val, Color color) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        Text(val, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: color)),
      ],
    );
  }

  Widget _buildDirectoryAndBroadcastTab(
    SeasStrings s,
    SeasTokens tokens, {
    required List<StudentEntity> students,
    required List<TeacherProfileEntity> teachers,
  }) {
    final q = _dirQuery.trim().toLowerCase();
    final filteredStudents = q.isEmpty
        ? students
        : students
            .where((st) =>
                st.fullName.toLowerCase().contains(q) ||
                st.academicNumber.toLowerCase().contains(q) ||
                (st.classSection ?? '').toLowerCase().contains(q))
            .toList();
    final filteredTeachers = q.isEmpty
        ? teachers
        : teachers
            .where((t) =>
                t.fullName.toLowerCase().contains(q) ||
                (t.specialization ?? '').toLowerCase().contains(q))
            .toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
      children: [
        FilledButton.icon(
          onPressed: () => unawaited(_openQuickBroadcastDialog()),
          icon: const Icon(Icons.campaign_rounded),
          label: Text(s.t('إرسال إعلان أو تعميم سريع للمدرسة', 'Send Quick School Announcement')),
        ),
        const SizedBox(height: 12),
        SegmentedButton<int>(
          segments: [
            ButtonSegment<int>(
              value: 0,
              icon: const Icon(Icons.school_outlined, size: 17),
              label: Text(s.t('الطلاب (${students.length})', 'Students (${students.length})')),
            ),
            ButtonSegment<int>(
              value: 1,
              icon: const Icon(Icons.assignment_ind_outlined, size: 17),
              label: Text(s.t('المعلمون (${teachers.length})', 'Teachers (${teachers.length})')),
            ),
          ],
          selected: <int>{_directorySegment},
          onSelectionChanged: (sel) => setState(() => _directorySegment = sel.first),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _dirSearchCtrl,
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.search_rounded),
            hintText: _directorySegment == 0
                ? s.t('ابحث باسم الطالب أو الرقم أو الصف لعرض ملفه 360°...', 'Search student for 360° profile...')
                : s.t('ابحث باسم المعلم أو تخصصه لعرض ملفه 360°...', 'Search teacher for 360° profile...'),
          ),
          onChanged: (v) => setState(() => _dirQuery = v),
        ),
        const SizedBox(height: 10),
        if (_directorySegment == 0)
          for (final st in filteredStudents.take(50))
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: tokens.primaryNavy.withAlpha(24),
                  foregroundColor: tokens.primaryNavy,
                  child: const Icon(Icons.person_outline_rounded),
                ),
                title: Text(st.fullName, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text('${st.academicNumber}${st.classSection != null ? " • ${st.classSection}" : ""}'),
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => Student360Screen(
                      institutionId: widget.session.institutionId,
                      student: st,
                    ),
                  ),
                ),
              ),
            )
        else
          for (final t in filteredTeachers.take(50))
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: tokens.tealAccent.withAlpha(30),
                  foregroundColor: tokens.primaryNavy,
                  child: const Icon(Icons.cast_for_education_rounded, size: 20),
                ),
                title: Text(t.fullName, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(t.specialization ?? s.t('معلم', 'Teacher')),
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => Teacher360Screen(
                      institutionId: widget.session.institutionId,
                      currentUserId: widget.session.userId,
                      teacher: t,
                      canManage: false,
                    ),
                  ),
                ),
              ),
            ),
      ],
    );
  }
}
