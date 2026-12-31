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
import '../../../mobile_app/presentation/screens/owner_mobile_executive_shell.dart';
import '../../../mobile_app/presentation/screens/teacher_mobile_companion_shell.dart';
import '../../../omr_grading/presentation/screens/grading_hub_screen.dart';
import '../../../pilot_ops/presentation/screens/attendance_screen.dart';
import '../../../pilot_ops/presentation/screens/homework_screen.dart';
import '../../../pilot_ops/presentation/screens/notes_and_notifications_screen.dart';
import '../../../pilot_ops/presentation/screens/timetable_screen.dart';
import '../../../pilot_ops/presentation/screens/tuition_fees_and_policy_screen.dart';
import '../../../pilot_ops/presentation/screens/whatsapp_settings_screen.dart';
import '../../../portal/presentation/screens/student_guardian_portal_screen.dart';
import '../../../reports/presentation/screens/gradebook_screen.dart';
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
  final String groupId;
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final Widget Function() builder;

  const _NavItem({
    required this.keyId,
    required this.groupId,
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
  int _examsInitialTab = 0;

  void _navigateToKey(String key) {
    if (key == 'qbank') {
      setState(() {
        _examsInitialTab = 1;
        _activeTabKey = 'exams';
      });
    } else if (key == 'exams') {
      setState(() {
        _examsInitialTab = 0;
        _activeTabKey = 'exams';
      });
    } else {
      setState(() => _activeTabKey = key);
    }
  }

  Future<void> _handleSyncBadgeTap(AuthSession session) async {
    final s = SeasStrings.of(context);
    if (!session.hasCloudToken) {
      setState(() => _activeTabKey = 'dashboard');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t(
            'التطبيق يعمل حالياً في الوضع المحلي — سجّل الدخول بالإنترنت لمزامنة التحديثات.',
            'Currently in offline mode — sign in online to synchronize your updates.',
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
            groupId: 'school',
            label: s.navDashboard,
            icon: Icons.dashboard_outlined,
            selectedIcon: Icons.dashboard,
            builder: () => DashboardAndSyncTab(
              session: session,
              institution: inst,
              onNavigateKey: _navigateToKey,
            ),
          ),
          if (p.manageAcademicStructure || p.manageInstitution)
            _NavItem(
              keyId: 'structure',
              groupId: 'school',
              label: s.navStructure,
              icon: Icons.account_tree_outlined,
              selectedIcon: Icons.account_tree,
              builder: () => AcademicStructureScreen(institutionId: session.institutionId),
            ),
          if (p.manageStudents)
            _NavItem(
              keyId: 'students',
              groupId: 'school',
              label: s.navStudents,
              icon: Icons.groups_outlined,
              selectedIcon: Icons.groups,
              builder: () => StudentsScreen(institutionId: session.institutionId),
            ),
          if (p.manageTeachers || p.manageInstitution)
            _NavItem(
              keyId: 'teachers',
              groupId: 'school',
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
              groupId: 'school',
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
              groupId: 'daily',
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
              groupId: 'daily',
              label: session.hasRole('teacher')
                  ? s.t('الواجبات والتمارين', 'Homework')
                  : s.t('نتائج ومتابعة الواجبات', 'Homework Oversight'),
              icon: Icons.menu_book_outlined,
              selectedIcon: Icons.menu_book,
              builder: () => HomeworkScreen(
                institutionId: session.institutionId,
                currentUserId: session.userId,
                canManage: session.hasRole('teacher') && p.manageHomework,
                canGrade: session.hasRole('teacher') && (p.gradeHomework || p.approveHomework),
                isOversightOnly: !session.hasRole('teacher'),
              ),
            ),
          if (p.manageFees || p.recordFeePayments || p.approveFeePayments || p.manageResultAccessPolicy)
            _NavItem(
              keyId: 'fees',
              groupId: 'daily',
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
              groupId: 'daily',
              label: s.t('الإشعارات والملاحظات', 'Alerts & Notes'),
              icon: Icons.notifications_outlined,
              selectedIcon: Icons.notifications,
              builder: () => NotesAndNotificationsScreen(
                institutionId: session.institutionId,
                currentUserId: session.userId,
                filterTeacherId: (!p.manageInstitution &&
                        !p.manageStudents &&
                        !p.viewSensitiveNotes &&
                        session.hasRole('teacher'))
                    ? session.userId
                    : null,
                canManageNotes: p.manageNotes,
                canViewSensitiveNotes: p.viewSensitiveNotes,
                canViewFinancialSummary: p.manageFees || p.recordFeePayments || p.approveFeePayments,
              ),
            ),
          if (p.manageExams ||
              p.resultsApprove ||
              p.resultsPublish ||
              p.manageAcademicStructure ||
              session.hasRole('teacher'))
            _NavItem(
              keyId: 'gradebook',
              groupId: 'exams',
              label: s.t('رصد الدرجات وأعمال الفصل', 'Gradebook & Coursework'),
              icon: Icons.grading_outlined,
              selectedIcon: Icons.grading_rounded,
              builder: () => GradebookScreen(
                institutionId: session.institutionId,
                currentUserId: session.userId,
                canCustomizeScheme: p.manageInstitution ||
                    p.manageAcademicStructure ||
                    session.hasRole('academic_manager') ||
                    session.hasRole('exam_manager'),
                filterTeacherId: (!p.manageInstitution &&
                        !p.manageAcademicStructure &&
                        !session.hasRole('academic_manager') &&
                        !session.hasRole('exam_manager') &&
                        !session.hasRole('results_approver') &&
                        session.hasRole('teacher'))
                    ? session.userId
                    : null,
              ),
            ),
          if (p.manageExams || p.manageQuestionBank)
            _NavItem(
              keyId: 'exams',
              groupId: 'exams',
              label: s.t('الاختبارات وبنك الأسئلة', 'Exams & Question Bank'),
              icon: Icons.assignment_outlined,
              selectedIcon: Icons.assignment,
              builder: () => ExamsScreen(
                institutionId: session.institutionId,
                institutionName: instName,
                institutionLogoBytes: logoBytes,
                userId: session.userId,
                canManageAllExams: p.manageInstitution || session.hasRole('exam_manager'),
                includeQuestionBankTab: p.manageQuestionBank,
                canViewAllQuestionBanks: p.manageInstitution ||
                    session.hasRole('exam_manager') ||
                    session.hasRole('academic_manager'),
                initialTabIndex: p.manageExams ? _examsInitialTab : 1,
              ),
            ),
          if (p.omrScan || p.omrReview || p.essayGrade || p.resultsApprove || p.resultsPublish)
            _NavItem(
              keyId: 'grading',
              groupId: 'exams',
              label: s.navGrading,
              icon: Icons.document_scanner_outlined,
              selectedIcon: Icons.document_scanner,
              builder: () => GradingHubScreen(
                institutionId: session.institutionId,
                institutionName: instName,
                userId: session.userId,
                filterTeacherId: (!p.manageInstitution &&
                        !session.hasRole('exam_manager') &&
                        !session.hasRole('omr_operator') &&
                        !session.hasRole('answer_reviewer') &&
                        !session.hasRole('results_approver') &&
                        session.hasRole('teacher'))
                    ? session.userId
                    : null,
                canManualOverride: p.omrReview,
                canApproveResults: p.resultsApprove,
                canPublishResults: p.resultsPublish,
              ),
            ),
          if (p.viewReports)
            _NavItem(
              keyId: 'reports',
              groupId: 'exams',
              label: s.navReports,
              icon: Icons.analytics_outlined,
              selectedIcon: Icons.analytics,
              builder: () {
                final isPureAccountant = session.hasRole('accountant') &&
                    !p.manageInstitution &&
                    !p.resultsApprove &&
                    !session.hasRole('teacher') &&
                    !session.hasRole('exam_manager') &&
                    !session.hasRole('academic_manager');
                return ReportsScreen(
                  institutionId: session.institutionId,
                  institutionName: instName,
                  institutionLogoBytes: logoBytes,
                  canExportReports: p.exportReports,
                  canViewAcademicReports: !isPureAccountant,
                  canViewFinancialReports:
                      p.manageFees || p.recordFeePayments || p.approveFeePayments || p.manageInstitution,
                  filterTeacherId: (!p.manageInstitution &&
                          !session.hasRole('academic_manager') &&
                          !session.hasRole('exam_manager') &&
                          !session.hasRole('results_approver') &&
                          !session.hasRole('accountant') &&
                          session.hasRole('teacher'))
                      ? session.userId
                      : null,
                );
              },
            ),
          if (p.manageInstitution)
            _NavItem(
              keyId: 'users',
              groupId: 'settings',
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
              groupId: 'settings',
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
              groupId: 'settings',
              label: s.t('إشعارات واتساب', 'WhatsApp Alerts'),
              icon: Icons.chat_outlined,
              selectedIcon: Icons.chat,
              builder: () => WhatsappSettingsScreen(institutionId: session.institutionId),
            ),
          if (p.manageInstitution)
            _NavItem(
              keyId: 'settings',
              groupId: 'settings',
              label: s.navSettings,
              icon: Icons.business_outlined,
              selectedIcon: Icons.business,
              builder: () => InstitutionSettingsScreen(institutionId: session.institutionId),
            ),
        ];

        final selectedIdx = navItems.indexWhere((i) => i.keyId == _activeTabKey);
        final safeIdx = selectedIdx >= 0 ? selectedIdx : 0;
        final activeItem = navItems[safeIdx];

        const groupOrder = <(String, String, String)>[
          ('school', 'الإدارة المدرسية', 'School Management'),
          ('daily', 'المتابعة والمالية', 'Daily Ops & Finance'),
          ('exams', 'الاختبارات والتصحيح', 'Exams & Grading'),
          ('settings', 'إعدادات المدرسة', 'School Settings'),
        ];

        // Role-smart mobile bottom bar destinations (max 5 most frequently used)
        final preferredBottomKeys = session.hasRole('teacher') && !p.manageInstitution
            ? const <String>['dashboard', 'timetable', 'attendance', 'homework', 'grading']
            : const <String>['dashboard', 'students', 'attendance', 'grading', 'reports'];
        final bottomItems = <_NavItem>[];
        for (final k in preferredBottomKeys) {
          for (final item in navItems) {
            if (item.keyId == k && bottomItems.length < 5) bottomItems.add(item);
          }
        }
        for (final item in navItems) {
          if (bottomItems.length >= 5) break;
          if (!bottomItems.any((b) => b.keyId == item.keyId)) bottomItems.add(item);
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final isDesktopLayout = constraints.maxWidth >= 860;
            final isExtendedRail = constraints.maxWidth >= 1100;

            // INDEPENDENT NATIVE ANDROID / MOBILE EXPERIENCES (NOT a miniaturized desktop app!):
            if (!isDesktopLayout) {
              if (p.manageInstitution ||
                  session.hasRole('institution_owner') ||
                  session.hasRole('institution_admin') ||
                  session.hasRole('academic_manager')) {
                return OwnerMobileExecutiveShell(
                  session: session,
                  institution: inst,
                );
              }
              if (session.hasRole('teacher')) {
                return TeacherMobileCompanionShell(
                  session: session,
                  institution: inst,
                );
              }

              // Other specialized mobile roles (Accountant / Exam Officer / Grader):
              // Modern clean mobile companion with floating curved dock.
              final bottomSelectedIdx = bottomItems.indexWhere((i) => i.keyId == activeItem.keyId);
              return Scaffold(
                backgroundColor: tokens.pageBackground,
                appBar: AppBar(
                  title: Text(activeItem.label),
                  actions: [
                    IconButton(
                      tooltip: s.switchLanguage,
                      onPressed: () => unawaited(ref.read(appLocaleProvider.notifier).toggleLocale()),
                      icon: const Icon(Icons.translate_rounded),
                    ),
                    IconButton(
                      tooltip: s.toggleTheme,
                      onPressed: () => unawaited(ref.read(appThemeModeProvider.notifier).toggleThemeMode()),
                      icon: const Icon(Icons.brightness_6_outlined),
                    ),
                    IconButton(
                      tooltip: s.signOut,
                      onPressed: () => unawaited(ref.read(authSessionProvider.notifier).signOutCompletely()),
                      icon: const Icon(Icons.logout_rounded),
                    ),
                  ],
                ),
                body: activeItem.builder(),
                bottomNavigationBar: bottomItems.length < 2
                    ? null
                    : SeasFloatingMobileDock(
                        selectedIndex: bottomSelectedIdx >= 0 ? bottomSelectedIdx : 0,
                        onSelect: (i) => setState(() => _activeTabKey = bottomItems[i].keyId),
                        items: [
                          for (final d in bottomItems)
                            SeasMobileDockItem(
                              keyId: d.keyId,
                              label: d.label,
                              icon: d.icon,
                              selectedIcon: d.selectedIcon,
                            ),
                        ],
                      ),
              );
            }

            // ULTRA-MODERN WINDOWS DESKTOP EXECUTIVE WORKSTATION SHELL:
            // Deep obsidian-navy command sidebar + crisp floating white/surface top header bar!
            final isDark = Theme.of(context).brightness == Brightness.dark;
            return Scaffold(
              backgroundColor: tokens.pageBackground,
              body: Row(
                children: [
                  // Executive Dark Navigation Rail / Sidebar
                  Container(
                    width: isExtendedRail ? 256 : 76,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: isDark
                            ? const [Color(0xFF071320), Color(0xFF0A1B2E)]
                            : const [Color(0xFF0B1F33), Color(0xFF102A44)],
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withAlpha(32),
                          blurRadius: 18,
                          offset: const Offset(2, 0),
                        ),
                      ],
                    ),
                    child: Column(
                      children: [
                        // Brand & School Identity Header
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            isExtendedRail ? 18 : 12,
                            18,
                            isExtendedRail ? 18 : 12,
                            14,
                          ),
                          child: Row(
                            mainAxisAlignment: isExtendedRail
                                ? MainAxisAlignment.start
                                : MainAxisAlignment.center,
                            children: [
                              if (logoBytes != null)
                                Container(
                                  width: 38,
                                  height: 38,
                                  padding: const EdgeInsets.all(3),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(11),
                                  ),
                                  child: Image.memory(logoBytes, fit: BoxFit.contain),
                                )
                              else
                                const SeasBrandMark(size: 38, variant: SeasLogoVariant.onDark),
                              if (isExtendedRail) ...[
                                const SizedBox(width: 11),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        instName,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w800,
                                          fontSize: 14.5,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      Text(
                                        'SEAS OMR',
                                        style: TextStyle(
                                          color: tokens.tealAccent,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: 0.6,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        Divider(color: Colors.white.withAlpha(22), height: 1),
                        // Categorized Navigation Items
                        Expanded(
                          child: ListView(
                            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
                            children: [
                              for (final grp in groupOrder) ...[
                                if (navItems.any((i) => i.groupId == grp.$1)) ...[
                                  if (isExtendedRail)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 5),
                                      child: Text(
                                        s.t(grp.$2, grp.$3),
                                        style: TextStyle(
                                          fontSize: 10.8,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.white.withAlpha(115),
                                          letterSpacing: 0.3,
                                        ),
                                      ),
                                    )
                                  else
                                    Divider(color: Colors.white.withAlpha(20), height: 14),
                                  for (final item in navItems.where((i) => i.groupId == grp.$1)) ...[
                                    Padding(
                                      padding: const EdgeInsets.symmetric(vertical: 2),
                                      child: _DesktopSidebarItem(
                                        label: item.label,
                                        icon: item.icon,
                                        selectedIcon: item.selectedIcon,
                                        selected: item.keyId == activeItem.keyId,
                                        extended: isExtendedRail,
                                        accentColor: tokens.tealAccent,
                                        onTap: () => setState(() => _activeTabKey = item.keyId),
                                      ),
                                    ),
                                  ],
                                ],
                              ],
                            ],
                          ),
                        ),
                        // User Profile Footer inside Dark Sidebar
                        Container(
                          margin: const EdgeInsets.all(10),
                          padding: EdgeInsets.all(isExtendedRail ? 10 : 8),
                          decoration: BoxDecoration(
                            color: Colors.white.withAlpha(14),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: Colors.white.withAlpha(22)),
                          ),
                          child: Row(
                            mainAxisAlignment: isExtendedRail
                                ? MainAxisAlignment.start
                                : MainAxisAlignment.center,
                            children: [
                              CircleAvatar(
                                radius: 17,
                                backgroundColor: tokens.tealAccent,
                                foregroundColor: tokens.primaryNavy,
                                child: Text(
                                  session.fullName.isNotEmpty ? session.fullName.characters.first : 'م',
                                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                                ),
                              ),
                              if (isExtendedRail) ...[
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        session.fullName,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12.5,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      Text(
                                        s.isArabic ? session.appRole.labelAr : session.appRole.labelEn,
                                        style: TextStyle(
                                          color: Colors.white.withAlpha(165),
                                          fontSize: 11,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: s.signOut,
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(Icons.logout_rounded, color: Colors.white.withAlpha(200), size: 18),
                                  onPressed: () => unawaited(
                                    ref.read(authSessionProvider.notifier).signOutCompletely(),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Crisp Top Command Bar + Active Workspace Canvas
                  Expanded(
                    child: Column(
                      children: [
                        Container(
                          height: 62,
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          decoration: BoxDecoration(
                            color: tokens.cardSurface,
                            border: Border(bottom: BorderSide(color: tokens.cardBorder)),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                  color: tokens.tealAccent.withAlpha(28),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Icon(activeItem.selectedIcon, color: tokens.tealAccent, size: 20),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      activeItem.label,
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w800,
                                        color: tokens.textPrimary,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      '$instName  •  ${s.t("رمز المدرسة", "School Code")}: ${inst?.code ?? session.institutionCode}',
                                      style: TextStyle(fontSize: 11.5, color: tokens.textSecondary),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              if (session.memberships.length > 1)
                                PopupMenuButton<String>(
                                  tooltip: s.t('تبديل المدرسة النشطة', 'Switch Active School'),
                                  icon: Icon(Icons.swap_horiz_rounded, color: tokens.textPrimary),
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
                                            'تم تبديل المدرسة النشطة لهذه الجلسة بنجاح ✓',
                                            'Switched active school ✓',
                                          )),
                                        ),
                                      );
                                    } catch (e) {
                                      messenger.showSnackBar(
                                        SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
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
                                                  ? Icons.check_circle_rounded
                                                  : Icons.business_outlined,
                                              size: 18,
                                            ),
                                            const SizedBox(width: 8),
                                            Text('${m.institutionName} (${m.institutionCode})'),
                                          ],
                                        ),
                                      ),
                                  ],
                                ),
                              const SizedBox(width: 6),
                              InkWell(
                                onTap: () => unawaited(_handleSyncBadgeTap(session)),
                                borderRadius: BorderRadius.circular(20),
                                child: SeasStatusPill(
                                  icon: session.hasCloudToken ? Icons.cloud_done_outlined : Icons.sync_rounded,
                                  label: pendingCount > 0
                                      ? s.t('$pendingCount للمزامنة', '$pendingCount pending')
                                      : (session.hasCloudToken
                                          ? s.t('متزامن', 'Synced')
                                          : s.t('محلي', 'Local')),
                                  color: pendingCount > 0
                                      ? tokens.warning
                                      : (session.hasCloudToken ? tokens.success : tokens.info),
                                ),
                              ),
                              const SizedBox(width: 6),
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
                                      child: Icon(Icons.notifications_none_rounded, color: tokens.textPrimary),
                                    ),
                                  );
                                },
                              ),
                              IconButton(
                                tooltip: s.switchLanguage,
                                onPressed: () => unawaited(ref.read(appLocaleProvider.notifier).toggleLocale()),
                                icon: Icon(Icons.translate_rounded, color: tokens.textPrimary, size: 20),
                              ),
                              IconButton(
                                tooltip: s.toggleTheme,
                                onPressed: () =>
                                    unawaited(ref.read(appThemeModeProvider.notifier).toggleThemeMode()),
                                icon: Icon(
                                  isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
                                  color: tokens.textPrimary,
                                  size: 20,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(child: activeItem.builder()),
                      ],
                    ),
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

class _DesktopSidebarItem extends StatelessWidget {
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final bool selected;
  final bool extended;
  final Color accentColor;
  final VoidCallback onTap;

  const _DesktopSidebarItem({
    required this.label,
    required this.icon,
    required this.selectedIcon,
    required this.selected,
    required this.extended,
    required this.accentColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? accentColor.withAlpha(38) : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        hoverColor: Colors.white.withAlpha(14),
        onTap: onTap,
        child: Tooltip(
          message: extended ? '' : label,
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: extended ? 12 : 0,
              vertical: 10,
            ),
            decoration: selected
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: accentColor.withAlpha(90)),
                  )
                : null,
            child: extended
                ? Row(
                    children: [
                      Icon(
                        selected ? selectedIcon : icon,
                        size: 19,
                        color: selected ? accentColor : Colors.white.withAlpha(175),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Text(
                          label,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            color: selected ? Colors.white : Colors.white.withAlpha(195),
                          ),
                        ),
                      ),
                    ],
                  )
                : Center(
                    child: Icon(
                      selected ? selectedIcon : icon,
                      size: 21,
                      color: selected ? accentColor : Colors.white.withAlpha(185),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
