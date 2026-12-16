import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/main.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/database/database_providers.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/auth_session.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/rbac_permissions.dart';
import 'package:seas_mobile/src/features/auth/presentation/screens/unified_login_screen.dart';
import 'package:seas_mobile/src/features/omr_grading/presentation/screens/sheet_studio_and_omr_lab_screen.dart';
import 'package:seas_mobile/src/features/shell/presentation/screens/seas_app_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('SeasApp renders UnifiedLoginScreen on first launch and RBAC SeasAppShell for staff', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final memoryDb = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(memoryDb.close);

    // 1. Unauthenticated launch -> UnifiedLoginScreen (Staff + Learner/Guardian portals)
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(memoryDb),
        ],
        child: const SeasApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byType(SeasApp), findsOneWidget);
    expect(find.byType(SeasAuthGate), findsOneWidget);
    expect(find.byType(UnifiedLoginScreen), findsOneWidget);

    // 2. Authenticated Admin -> SeasAppShell renders cleanly
    final adminSession = AuthSession(
      userId: 'admin-test-1',
      institutionId: 'inst-test-1',
      institutionCode: 'seas2026',
      institutionName: 'أكاديمية التميز',
      institutionType: 'ACADEMY',
      fullName: 'مسؤول النظام',
      email: 'admin',
      role: AppRole.admin.wireValue,
      permissions: UserPermissions.fullAdmin,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(memoryDb),
        ],
        child: MaterialApp(
          home: SeasAppShell(session: adminSession),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(SeasAppShell), findsOneWidget);

    // 3. OMR Studio Lab renders cleanly
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: SheetStudioAndOmrLabScreen(),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(SheetStudioAndOmrLabScreen), findsOneWidget);
  });
}
