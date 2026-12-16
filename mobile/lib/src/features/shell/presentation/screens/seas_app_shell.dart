import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../screens/login_screen.dart';
import '../../../../core/config/app_platform.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/database_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../academic/presentation/screens/students_screen.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../../exams/presentation/screens/exams_screen.dart';
import '../../../omr_grading/presentation/screens/grading_hub_screen.dart';
import '../../../omr_grading/presentation/screens/sheet_studio_and_omr_lab_screen.dart';
import '../../../reports/presentation/screens/reports_screen.dart';
import 'dashboard_and_sync_tab.dart';

/// Unified Adaptive Cross-Platform RTL Shell (Desktop NavigationRail + Mobile NavigationBar).
class SeasAppShell extends ConsumerStatefulWidget {
  const SeasAppShell({super.key});

  @override
  ConsumerState<SeasAppShell> createState() => _SeasAppShellState();
}

class _SeasAppShellState extends ConsumerState<SeasAppShell> {
  int _selectedIndex = 0;

  static const List<({String label, IconData icon, IconData selectedIcon})> _destinations = [
    (label: 'الرئيسية', icon: Icons.dashboard_outlined, selectedIcon: Icons.dashboard),
    (label: 'الطلاب', icon: Icons.groups_outlined, selectedIcon: Icons.groups),
    (label: 'الاختبارات', icon: Icons.assignment_outlined, selectedIcon: Icons.assignment),
    (label: 'التصحيح', icon: Icons.document_scanner_outlined, selectedIcon: Icons.document_scanner),
    (label: 'التقارير', icon: Icons.analytics_outlined, selectedIcon: Icons.analytics),
  ];

  void _navigateTo(int index) {
    if (index >= 0 && index < _destinations.length) {
      setState(() => _selectedIndex = index);
    }
  }

  Future<void> _handleSyncBadgeTap(AuthSession session) async {
    if (!session.hasCloudToken) {
      _navigateTo(0);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('التطبيق يعمل أوفلاين — سجّل الدخول من بطاقة المزامنة لرفع التغييرات إلى Supabase.'),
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
    final sessionAsync = ref.watch(authSessionProvider);
    final pendingCount = ref.watch(pendingSyncCountProvider).valueOrNull ?? 0;

    return sessionAsync.when(
      loading: () => const Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: SeasTheme.navyPrimary),
              SizedBox(height: 12),
              Text('جاري تهيئة مساحة العمل المحلية SEAS OMR...'),
            ],
          ),
        ),
      ),
      error: (err, _) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 48, color: SeasTheme.dangerRed),
                const SizedBox(height: 10),
                Text('حدث خطأ أثناء تهيئة الجلسة: $err', textAlign: TextAlign.center),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () => ref.invalidate(authSessionProvider),
                  child: const Text('إعادة المحاولة'),
                ),
              ],
            ),
          ),
        ),
      ),
      data: (session) {
        final activeScreen = switch (_selectedIndex) {
          0 => DashboardAndSyncTab(session: session, onNavigateTab: _navigateTo),
          1 => StudentsScreen(institutionId: session.institutionId),
          2 => ExamsScreen(
              institutionId: session.institutionId,
              institutionName: session.institutionName,
              userId: session.userId,
            ),
          3 => GradingHubScreen(
              institutionId: session.institutionId,
              userId: session.userId,
            ),
          _ => ReportsScreen(
              institutionId: session.institutionId,
              institutionName: session.institutionName,
            ),
        };

        return LayoutBuilder(
          builder: (context, constraints) {
            final isDesktopLayout = constraints.maxWidth >= 900;
            final isExtendedRail = constraints.maxWidth >= 1150;

            return Scaffold(
              appBar: AppBar(
                title: Text('SEAS OMR — ${_destinations[_selectedIndex].label}'),
                actions: [
                  IconButton(
                    tooltip: pendingCount > 0
                        ? 'مزامنة السحابة ($pendingCount تغييرات معلقة)'
                        : 'جميع البيانات متزامنة',
                    onPressed: () => unawaited(_handleSyncBadgeTap(session)),
                    icon: Badge(
                      isLabelVisible: pendingCount > 0,
                      label: Text('$pendingCount'),
                      child: Icon(
                        session.hasCloudToken ? Icons.cloud_sync : Icons.sync,
                      ),
                    ),
                  ),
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
                  if (AppPlatform.supportsLiveCameraScanner)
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
                  const SizedBox(width: 6),
                ],
              ),
              body: isDesktopLayout
                  ? Row(
                      children: [
                        NavigationRail(
                          selectedIndex: _selectedIndex,
                          extended: isExtendedRail,
                          onDestinationSelected: _navigateTo,
                          backgroundColor: Colors.white,
                          selectedIconTheme: const IconThemeData(color: SeasTheme.navyPrimary),
                          selectedLabelTextStyle: const TextStyle(
                            color: SeasTheme.navyPrimary,
                            fontWeight: FontWeight.bold,
                          ),
                          destinations: [
                            for (final d in _destinations)
                              NavigationRailDestination(
                                icon: Icon(d.icon),
                                selectedIcon: Icon(d.selectedIcon),
                                label: Text(d.label),
                              ),
                          ],
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(child: activeScreen),
                      ],
                    )
                  : activeScreen,
              bottomNavigationBar: isDesktopLayout
                  ? null
                  : NavigationBar(
                      selectedIndex: _selectedIndex,
                      onDestinationSelected: _navigateTo,
                      destinations: [
                        for (final d in _destinations)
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
