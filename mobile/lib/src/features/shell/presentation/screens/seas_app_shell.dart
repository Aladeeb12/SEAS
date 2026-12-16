import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../screens/login_screen.dart';
import '../../../../core/config/app_platform.dart';
import '../../../../core/config/institution_terminology.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/database_providers.dart';
import '../../../../database/repository_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../academic/presentation/screens/students_screen.dart';
import '../../../admin/presentation/screens/institution_settings_screen.dart';
import '../../../admin/presentation/screens/users_and_permissions_screen.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../../auth/presentation/screens/unified_login_screen.dart';
import '../../../exams/presentation/screens/exams_screen.dart';
import '../../../omr_grading/presentation/screens/grading_hub_screen.dart';
import '../../../omr_grading/presentation/screens/sheet_studio_and_omr_lab_screen.dart';
import '../../../portal/presentation/screens/learner_guardian_portal_screen.dart';
import '../../../question_bank/presentation/screens/question_bank_screen.dart';
import '../../../reports/presentation/screens/reports_screen.dart';
import 'dashboard_and_sync_tab.dart';

/// Root Auth & Role Router:
/// - Unauthenticated -> UnifiedLoginScreen (Staff & Learner/Guardian portals)
/// - Learner / Guardian -> Strict Read-Only LearnerGuardianPortalScreen
/// - Admin / Instructor / Grader -> Granular RBAC-guarded SeasAppShell
class SeasAuthGate extends ConsumerWidget {
  const SeasAuthGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sessionAsync = ref.watch(authSessionProvider);

    return sessionAsync.when(
      loading: () => const Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: SeasTheme.navyPrimary),
              SizedBox(height: 12),
              Text('جاري تهيئة نظام SEAS OMR...'),
            ],
          ),
        ),
      ),
      error: (_, __) => const UnifiedLoginScreen(),
      data: (session) {
        if (session == null) {
          return const UnifiedLoginScreen();
        }
        if (session.isReadOnlyPortal) {
          return LearnerGuardianPortalScreen(session: session);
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

/// Unified Adaptive Cross-Platform RTL Shell enforcing Granular Admin RBAC Permissions.
class SeasAppShell extends ConsumerStatefulWidget {
  final AuthSession session;

  const SeasAppShell({super.key, required this.session});

  @override
  ConsumerState<SeasAppShell> createState() => _SeasAppShellState();
}

class _SeasAppShellState extends ConsumerState<SeasAppShell> {
  String _activeTabKey = 'dashboard';

  Future<void> _handleSyncBadgeTap(AuthSession session) async {
    if (!session.hasCloudToken) {
      setState(() => _activeTabKey = 'dashboard');
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'التطبيق يعمل أوفلاين — اربط حساب Supabase من لوحة الرئيسية لرفع التغييرات للسحابة.',
          ),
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
    final session = widget.session;
    final pendingCount = ref.watch(pendingSyncCountProvider).valueOrNull ?? 0;
    final studentRepo = ref.watch(studentRepositoryProvider);

    return StreamBuilder<InstitutionEntity?>(
      stream: studentRepo.watchInstitution(session.institutionId),
      builder: (context, instSnap) {
        final inst = instSnap.data;
        final instName = inst?.name ?? session.institutionName;
        final instType = inst?.institutionType ?? session.institutionType;
        final logoBytes = inst?.logoBytes;
        final terms = InstitutionTerminology.fromWire(instType);
        final p = session.permissions;

        final navItems = <_NavItem>[
          _NavItem(
            keyId: 'dashboard',
            label: 'الرئيسية',
            icon: Icons.dashboard_outlined,
            selectedIcon: Icons.dashboard,
            builder: () => DashboardAndSyncTab(
              session: session,
              institution: inst,
              terminology: terms,
              onNavigateKey: (key) => setState(() => _activeTabKey = key),
            ),
          ),
          if (p.manageLearners)
            _NavItem(
              keyId: 'learners',
              label: terms.learnerPluralAr,
              icon: Icons.groups_outlined,
              selectedIcon: Icons.groups,
              builder: () => StudentsScreen(
                institutionId: session.institutionId,
                terminology: terms,
              ),
            ),
          if (p.manageQuestionBank)
            _NavItem(
              keyId: 'qbank',
              label: 'بنك الأسئلة',
              icon: Icons.quiz_outlined,
              selectedIcon: Icons.quiz,
              builder: () => QuestionBankScreen(
                institutionId: session.institutionId,
                userId: session.userId,
                terminology: terms,
              ),
            ),
          if (p.manageExams)
            _NavItem(
              keyId: 'exams',
              label: 'الاختبارات',
              icon: Icons.assignment_outlined,
              selectedIcon: Icons.assignment,
              builder: () => ExamsScreen(
                institutionId: session.institutionId,
                institutionName: instName,
                institutionLogoBytes: logoBytes,
                userId: session.userId,
                terminology: terms,
              ),
            ),
          if (p.gradeSheets)
            _NavItem(
              keyId: 'grading',
              label: 'التصحيح',
              icon: Icons.document_scanner_outlined,
              selectedIcon: Icons.document_scanner,
              builder: () => GradingHubScreen(
                institutionId: session.institutionId,
                userId: session.userId,
                canManualOverride: p.manualOverride,
                terminology: terms,
              ),
            ),
          if (p.viewReports)
            _NavItem(
              keyId: 'reports',
              label: 'التقارير',
              icon: Icons.analytics_outlined,
              selectedIcon: Icons.analytics,
              builder: () => ReportsScreen(
                institutionId: session.institutionId,
                institutionName: instName,
                institutionLogoBytes: logoBytes,
                canExportReports: p.exportReports,
                terminology: terms,
              ),
            ),
          if (p.manageInstitution)
            _NavItem(
              keyId: 'users',
              label: 'الصلاحيات',
              icon: Icons.manage_accounts_outlined,
              selectedIcon: Icons.manage_accounts,
              builder: () => UsersAndPermissionsScreen(
                institutionId: session.institutionId,
                currentUserId: session.userId,
              ),
            ),
          if (p.manageInstitution)
            _NavItem(
              keyId: 'settings',
              label: 'المؤسسة',
              icon: Icons.business_outlined,
              selectedIcon: Icons.business,
              builder: () => InstitutionSettingsScreen(
                institutionId: session.institutionId,
              ),
            ),
        ];

        final selectedIdx = navItems.indexWhere((i) => i.keyId == _activeTabKey);
        final safeIdx = selectedIdx >= 0 ? selectedIdx : 0;
        final activeItem = navItems[safeIdx];

        return LayoutBuilder(
          builder: (context, constraints) {
            final isDesktopLayout = constraints.maxWidth >= 900;
            final isExtendedRail = constraints.maxWidth >= 1180;
            // On narrow mobile screens, keep top 5 primary items in NavigationBar and extra admin items in Drawer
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
                  IconButton(
                    tooltip: pendingCount > 0
                        ? 'مزامنة السحابة ($pendingCount تغييرات معلقة)'
                        : 'جميع البيانات متزامنة',
                    onPressed: () => unawaited(_handleSyncBadgeTap(session)),
                    icon: Badge(
                      isLabelVisible: pendingCount > 0,
                      label: Text('$pendingCount'),
                      child: Icon(session.hasCloudToken ? Icons.cloud_sync : Icons.sync),
                    ),
                  ),
                  if (p.gradeSheets || p.manageExams)
                    IconButton(
                      tooltip: 'استوديو ورقة الإجابة ومختبر OMR',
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
                  if (AppPlatform.supportsLiveCameraScanner && p.gradeSheets)
                    IconButton(
                      tooltip: 'ماسح الكاميرا الحي (جوال)',
                      onPressed: () {
                        unawaited(
                          Navigator.of(context).push<void>(
                            MaterialPageRoute<void>(builder: (_) => const LoginScreen()),
                          ),
                        );
                      },
                      icon: const Icon(Icons.qr_code_scanner),
                    ),
                  IconButton(
                    tooltip: 'تبديل الحساب / تسجيل الخروج',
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
                            decoration: const BoxDecoration(color: SeasTheme.navyPrimary),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                Text(
                                  instName,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '${session.fullName} • ${session.appRole.labelAr}',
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
                                backgroundColor: Colors.white,
                                selectedIconTheme:
                                    const IconThemeData(color: SeasTheme.navyPrimary),
                                selectedLabelTextStyle: const TextStyle(
                                  color: SeasTheme.navyPrimary,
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
