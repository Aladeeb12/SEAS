import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/app_preferences_providers.dart';
import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/widgets/seas_brand_logo.dart';
import '../../../../database/database_providers.dart';
import '../../../../database/repository_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../academic/presentation/screens/academic_structure_screen.dart';
import '../../../academic/presentation/screens/students_screen.dart';
import '../../../academic/presentation/screens/teachers_and_assignments_screen.dart';
import '../../../admin/presentation/screens/announcements_and_audit_screen.dart';
import '../../../admin/presentation/screens/institution_settings_screen.dart';
import '../../../admin/presentation/screens/users_and_permissions_screen.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../../auth/presentation/screens/unified_login_screen.dart';
import '../../../exams/presentation/screens/exams_screen.dart';
import '../../../omr_grading/presentation/screens/grading_hub_screen.dart';
import '../../../omr_grading/presentation/screens/sheet_studio_and_omr_lab_screen.dart';
import '../../../pilot_ops/presentation/screens/attendance_screen.dart';
import '../../../pilot_ops/presentation/screens/homework_screen.dart';
import '../../../pilot_ops/presentation/screens/notes_and_notifications_screen.dart';
import '../../../pilot_ops/presentation/screens/timetable_screen.dart';
import '../../../pilot_ops/presentation/screens/tuition_fees_and_policy_screen.dart';
import '../../../pilot_ops/presentation/screens/whatsapp_settings_screen.dart';
import '../../../portal/presentation/screens/student_guardian_portal_screen.dart';
import '../../../question_bank/presentation/screens/question_bank_screen.dart';
import '../../../reports/presentation/screens/reports_screen.dart';
import 'dashboard_and_sync_tab.dart';

/// Root Auth & Role Router for **SEAS OMR**:
/// - Unauthenticated -> [UnifiedLoginScreen]
/// - `student` / `guardian` -> Unified [StudentGuardianPortalScreen]
/// - `platform_admin` / `institution_admin` / `teacher` / `exam_officer` -> [SeasAppShell]
class SeasAuthGate extends ConsumerWidget {
  const SeasAuthGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sessionAsync = ref.watch(authSessionProvider);
    final s = SeasStrings.of(context);

    return sessionAsync.when(
      loading: () => Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SeasBrandMark(size: 56),
              const SizedBox(height: 14),
              const CircularProgressIndicator(color: SeasTheme.tealSecondary),
              const SizedBox(height: 12),
              Text(s.initializingSystem),
            ],
          ),
        ),
      ),
      error: (_, __) => const UnifiedLoginScreen(),
      data: (session) {
        if (session == null) {
          return const UnifiedLoginScreen();
        }
        if (session.isStudentOrGuardian) {
          return StudentGuardianPortalScreen(session: session);
        }
        return SeasAppShell(session: session);
      },
    );
  }
}

class _NavItem {
  final String keyId;
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final Widget Function() builder;

  const _NavItem({
    required this.keyId,
    required this.label,
    required this.icon,
    required this.selectedIcon,
    required this.builder,
  });
}

/// Adaptive Commercial Shell for Windows Desktop & Android Mobile with 6-Role RBAC Navigation.
class SeasAppShell extends ConsumerStatefulWidget {
  final AuthSession session;

  const SeasAppShell({super.key, required this.session});

  @override
  ConsumerState<SeasAppShell> createState() => _SeasAppShellState();
}

class _SeasAppShellState extends ConsumerState<SeasAppShell> {
  String _activeTabKey = 'dashboard';

  Future<void> _handleSyncBadgeTap(AuthSession session) async {
    final s = SeasStrings.of(context);
    if (!session.hasCloudToken) {
      setState(() => _activeTabKey = 'dashboard');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t(
            'التطبيق يعمل حالياً في الوضع المحلي المؤقت — سجّل الدخول السحابي للمزامنة مع Supabase.',
            'Currently in local cached mode — sign in via Cloud to sync with Supabase.',
          )),
        ),
      );
      return;
    }
    final report = await ref.read(syncControllerProvider.notifier).runSyncNow();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(report.summaryAr)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final session = widget.session;
    final pendingCount =
        ref.watch(pendingSyncCountForInstitutionProvider(session.institutionId)).valueOrNull ?? 0;
    final studentRepo = ref.watch(studentRepositoryProvider);

    return StreamBuilder<InstitutionEntity?>(
      stream: studentRepo.watchInstitution(session.institutionId),
      builder: (context, instSnap) {
        final inst = instSnap.data;
        final instName = inst?.name ?? session.institutionName;
        final logoBytes = inst?.logoBytes;
        final p = session.permissions;

        final navItems = <_NavItem>[
          _NavItem(
            keyId: 'dashboard',
            label: s.navDashboard,
            icon: Icons.dashboard_outlined,
            selectedIcon: Icons.dashboard,
            builder: () => DashboardAndSyncTab(
              session: session,
              institution: inst,
              onNavigateKey: (key) => setState(() => _activeTabKey = key),
            ),
          ),
          if (p.manageAcademicStructure || p.manageInstitution)
            _NavItem(
              keyId: 'structure',
              label: s.navStructure,
              icon: Icons.account_tree_outlined,
              selectedIcon: Icons.account_tree,
              builder: () => AcademicStructureScreen(institutionId: session.institutionId),
            ),
          if (p.manageStudents)
            _NavItem(
              keyId: 'students',
              label: s.navStudents,
              icon: Icons.groups_outlined,
              selectedIcon: Icons.groups,
              builder: () => StudentsScreen(institutionId: session.institutionId),
            ),
          if (p.manageTeachers || p.manageInstitution)
            _NavItem(
              keyId: 'teachers',
              label: s.navTeachers,
              icon: Icons.assignment_ind_outlined,
              selectedIcon: Icons.assignment_ind,
              builder: () => TeachersAndAssignmentsScreen(
                institutionId: session.institutionId,
                currentUserId: session.userId,
              ),
            ),
          if (p.manageTimetable || p.manageInstitution || session.hasRole('teacher'))
            _NavItem(
              keyId: 'timetable',
              label: s.t('الجدول الدراسي', 'Timetable'),
              icon: Icons.calendar_view_week_outlined,
              selectedIcon: Icons.calendar_view_week,
              builder: () => TimetableScreen(
                institutionId: session.institutionId,
                canManage: p.manageTimetable || p.manageInstitution,
                filterTeacherId: (!p.manageTimetable && session.hasRole('teacher')) ? session.userId : null,
              ),
            ),
          if (p.recordAttendance || p.approveAttendance)
            _NavItem(
              keyId: 'attendance',
              label: s.t('الحضور والغياب', 'Attendance'),
              icon: Icons.fact_check_outlined,
              selectedIcon: Icons.fact_check,
              builder: () => AttendanceScreen(
                institutionId: session.institutionId,
                currentUserId: session.userId,
                canApprove: p.approveAttendance,
                filterTeacherId: (!p.manageTimetable && session.hasRole('teacher')) ? session.userId : null,
              ),
            ),
          if (p.manageHomework || p.gradeHomework)
            _NavItem(
              keyId: 'homework',
              label: session.hasRole('teacher')
                  ? s.t('الواجبات والتمارين', 'Homework')
                  : s.t('نتائج ومتابعة الواجبات', 'Homework Oversight'),
              icon: Icons.menu_book_outlined,
              selectedIcon: Icons.menu_book,
              builder: () => HomeworkScreen(
                institutionId: session.institutionId,
                currentUserId: session.userId,
                // Logical RBAC: ONLY teachers create/grade homework; admins see oversight & results!
                canManage: session.hasRole('teacher') && p.manageHomework,
                canGrade: session.hasRole('teacher') && (p.gradeHomework || p.approveHomework),
                isOversightOnly: !session.hasRole('teacher'),
              ),
            ),
          if (p.manageFees || p.recordFeePayments || p.approveFeePayments || p.manageResultAccessPolicy)
            _NavItem(
              keyId: 'fees',
              label: s.t('الرسوم الدراسية', 'Tuition Fees'),
              icon: Icons.payments_outlined,
              selectedIcon: Icons.payments,
              builder: () => TuitionFeesAndPolicyScreen(
                institutionId: session.institutionId,
                currentUserId: session.userId,
                isInstitutionOwner: session.hasRole('institution_owner'),
                canManageFees: p.manageFees,
                canRecordPayments: p.recordFeePayments,
                canApprovePayments: p.approveFeePayments,
                canManageResultPolicy: p.manageResultAccessPolicy,
              ),
            ),
          if (p.manageNotes || p.manageNotifications || p.manageInstitution)
            _NavItem(
              keyId: 'notes_notifications',
              label: s.t('الإشعارات والملاحظات', 'Alerts & Notes'),
              icon: Icons.notifications_outlined,
              selectedIcon: Icons.notifications,
              builder: () => NotesAndNotificationsScreen(
                institutionId: session.institutionId,
                currentUserId: session.userId,
                canManageNotes: p.manageNotes,
                canViewSensitiveNotes: p.viewSensitiveNotes,
              ),
            ),
          if (p.manageQuestionBank)
            _NavItem(
              keyId: 'qbank',
              label: s.navQuestionBank,
              icon: Icons.quiz_outlined,
              selectedIcon: Icons.quiz,
              builder: () => QuestionBankScreen(
                institutionId: session.institutionId,
                userId: session.userId,
              ),
            ),
          if (p.manageExams)
            _NavItem(
              keyId: 'exams',
              label: s.navExams,
              icon: Icons.assignment_outlined,
              selectedIcon: Icons.assignment,
              builder: () => ExamsScreen(
                institutionId: session.institutionId,
                institutionName: instName,
                institutionLogoBytes: logoBytes,
                userId: session.userId,
              ),
            ),
          if (p.omrScan || p.omrReview || p.essayGrade || p.resultsApprove || p.resultsPublish)
            _NavItem(
              keyId: 'grading',
              label: s.navGrading,
              icon: Icons.document_scanner_outlined,
              selectedIcon: Icons.document_scanner,
              builder: () => GradingHubScreen(
                institutionId: session.institutionId,
                userId: session.userId,
                canManualOverride: p.omrReview,
                canApproveResults: p.resultsApprove,
                canPublishResults: p.resultsPublish,
              ),
            ),
          if (p.viewReports)
            _NavItem(
              keyId: 'reports',
              label: s.navReports,
              icon: Icons.analytics_outlined,
              selectedIcon: Icons.analytics,
              builder: () => ReportsScreen(
                institutionId: session.institutionId,
                institutionName: instName,
                institutionLogoBytes: logoBytes,
                canExportReports: p.exportReports,
              ),
            ),
          if (p.manageInstitution)
            _NavItem(
              keyId: 'users',
              label: s.navUsers,
              icon: Icons.manage_accounts_outlined,
              selectedIcon: Icons.manage_accounts,
              builder: () => UsersAndPermissionsScreen(
                institutionId: session.institutionId,
                currentUserId: session.userId,
              ),
            ),
          if (p.manageInstitution)
            _NavItem(
              keyId: 'announcements',
              label: s.navAnnouncements,
              icon: Icons.campaign_outlined,
              selectedIcon: Icons.campaign,
              builder: () => AnnouncementsAndAuditScreen(
                institutionId: session.institutionId,
                currentUserId: session.userId,
              ),
            ),
          if (p.manageWhatsapp || p.manageInstitution)
            _NavItem(
              keyId: 'whatsapp',
              label: s.t('تكامل واتساب', 'WhatsApp API'),
              icon: Icons.chat_outlined,
              selectedIcon: Icons.chat,
              builder: () => WhatsappSettingsScreen(institutionId: session.institutionId),
            ),
          if (p.manageInstitution)
            _NavItem(
              keyId: 'settings',
              label: s.navSettings,
              icon: Icons.business_outlined,
              selectedIcon: Icons.business,
              builder: () => InstitutionSettingsScreen(institutionId: session.institutionId),
            ),
        ];

        final selectedIdx = navItems.indexWhere((i) => i.keyId == _activeTabKey);
        final safeIdx = selectedIdx >= 0 ? selectedIdx : 0;
        final activeItem = navItems[safeIdx];

        return LayoutBuilder(
          builder: (context, constraints) {
            final isDesktopLayout = constraints.maxWidth >= 900;
            final isExtendedRail = constraints.maxWidth >= 1200;
            final bottomItems = navItems.length <= 5 ? navItems : navItems.take(5).toList();
            final drawerItems = navItems.length > 5 ? navItems : const <_NavItem>[];
            final bottomSelectedIdx = bottomItems.indexWhere((i) => i.keyId == activeItem.keyId);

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
                    ] else ...[
                      const SeasBrandMark(size: 28, variant: SeasLogoVariant.onDark),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: Text(
                        '$instName — ${activeItem.label}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                actions: [
                  if (session.memberships.length > 1 && session.hasCloudToken)
                    PopupMenuButton<String>(
                      tooltip: s.t('تبديل المؤسسة النشطة لهذه الجلسة', 'Switch Active Institution (Session-Scoped)'),
                      icon: const Icon(Icons.swap_horiz),
                      onSelected: (targetInstId) async {
                        if (targetInstId == session.institutionId) return;
                        final messenger = ScaffoldMessenger.of(context);
                        try {
                          await ref
                              .read(authSessionProvider.notifier)
                              .switchActiveInstitution(targetInstId);
                          messenger.showSnackBar(
                            SnackBar(
                              content: Text(s.t(
                                'تم تبديل المؤسسة النشطة لهذه الجلسة بنجاح ✓',
                                'Switched active institution for this session ✓',
                              )),
                            ),
                          );
                        } catch (e) {
                          messenger.showSnackBar(
                            SnackBar(content: Text('تعذر تبديل المؤسسة: $e')),
                          );
                        }
                      },
                      itemBuilder: (_) => [
                        for (final m in session.memberships)
                          PopupMenuItem<String>(
                            value: m.institutionId,
                            child: Row(
                              children: [
                                Icon(
                                  m.institutionId == session.institutionId
                                      ? Icons.check_circle
                                      : Icons.business_outlined,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Text(m.institutionName),
                              ],
                            ),
                          ),
                      ],
                    ),
                  StreamBuilder<int>(
                    stream: ref
                        .watch(pilotOperationsRepositoryProvider)
                        .watchUnreadNotificationsCount(session.institutionId, session.userId),
                    builder: (context, notifSnap) {
                      final unread = notifSnap.data ?? 0;
                      return IconButton(
                        tooltip: s.t('مركز الإشعارات', 'Notification Center'),
                        onPressed: () => setState(() => _activeTabKey = 'notes_notifications'),
                        icon: Badge(
                          isLabelVisible: unread > 0,
                          label: Text('$unread'),
                          child: const Icon(Icons.notifications_outlined),
                        ),
                      );
                    },
                  ),
                  IconButton(
                    tooltip: s.switchLanguage,
                    onPressed: () => unawaited(ref.read(appLocaleProvider.notifier).toggleLocale()),
                    icon: const Icon(Icons.translate),
                  ),
                  IconButton(
                    tooltip: s.toggleTheme,
                    onPressed: () =>
                        unawaited(ref.read(appThemeModeProvider.notifier).toggleThemeMode()),
                    icon: const Icon(Icons.brightness_6_outlined),
                  ),
                  IconButton(
                    tooltip: pendingCount > 0
                        ? s.t('مزامنة السحابة ($pendingCount معلقة)', 'Cloud Sync ($pendingCount pending)')
                        : s.t('جميع البيانات متزامنة', 'All synced'),
                    onPressed: () => unawaited(_handleSyncBadgeTap(session)),
                    icon: Badge(
                      isLabelVisible: pendingCount > 0,
                      label: Text('$pendingCount'),
                      child: Icon(session.hasCloudToken ? Icons.cloud_sync : Icons.sync),
                    ),
                  ),
                  if (p.omrScan || p.manageExams)
                    IconButton(
                      tooltip: s.t('مختبر OMR (قيد المعايرة الفيزيائية)', 'OMR Lab'),
                      onPressed: () {
                        unawaited(
                          Navigator.of(context).push<void>(
                            MaterialPageRoute<void>(
                              builder: (_) => const SheetStudioAndOmrLabScreen(),
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.science_outlined),
                    ),
                  IconButton(
                    tooltip: s.signOut,
                    onPressed: () =>
                        unawaited(ref.read(authSessionProvider.notifier).signOutCompletely()),
                    icon: const Icon(Icons.logout),
                  ),
                  const SizedBox(width: 4),
                ],
              ),
              drawer: (!isDesktopLayout && drawerItems.isNotEmpty)
                  ? Drawer(
                      child: ListView(
                        padding: EdgeInsets.zero,
                        children: [
                          DrawerHeader(
                            decoration: BoxDecoration(gradient: tokens.heroGradient),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                SeasBrandLockup(
                                  variant: SeasLogoVariant.onDark,
                                  compact: true,
                                  isArabic: s.isArabic,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  instName,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '${session.fullName} • ${s.isArabic ? session.appRole.labelAr : session.appRole.labelEn}',
                                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                          for (final item in drawerItems)
                            ListTile(
                              selected: item.keyId == activeItem.keyId,
                              leading: Icon(item.icon),
                              title: Text(item.label),
                              onTap: () {
                                setState(() => _activeTabKey = item.keyId);
                                Navigator.of(context).pop();
                              },
                            ),
                        ],
                      ),
                    )
                  : null,
              body: isDesktopLayout
                  ? Row(
                      children: [
                        SingleChildScrollView(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(minHeight: constraints.maxHeight - 64),
                            child: IntrinsicHeight(
                              child: NavigationRail(
                                selectedIndex: safeIdx,
                                extended: isExtendedRail,
                                onDestinationSelected: (i) =>
                                    setState(() => _activeTabKey = navItems[i].keyId),
                                backgroundColor: tokens.cardSurface,
                                selectedIconTheme: IconThemeData(color: tokens.tealAccent),
                                selectedLabelTextStyle: TextStyle(
                                  color: tokens.textPrimary,
                                  fontWeight: FontWeight.bold,
                                ),
                                destinations: [
                                  for (final d in navItems)
                                    NavigationRailDestination(
                                      icon: Icon(d.icon),
                                      selectedIcon: Icon(d.selectedIcon),
                                      label: Text(d.label),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(child: activeItem.builder()),
                      ],
                    )
                  : activeItem.builder(),
              bottomNavigationBar: isDesktopLayout || bottomItems.length < 2
                  ? null
                  : NavigationBar(
                      selectedIndex: bottomSelectedIdx >= 0 ? bottomSelectedIdx : 0,
                      onDestinationSelected: (i) =>
                          setState(() => _activeTabKey = bottomItems[i].keyId),
                      destinations: [
                        for (final d in bottomItems)
                          NavigationDestination(
                            icon: Icon(d.icon),
                            selectedIcon: Icon(d.selectedIcon),
                            label: d.label,
                          ),
                      ],
                    ),
            );
          },
        );
      },
    );
  }
}
