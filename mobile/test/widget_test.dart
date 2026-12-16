import 'package:drift/drift.dart' show DatabaseConnection;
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

AppDatabase _openTestMemoryDb() {
  return AppDatabase.forTesting(
    DatabaseConnection(
      NativeDatabase.memory(),
      closeStreamsSynchronously: true,
    ),
  );
}

void main() {
  testWidgets('SeasApp renders UnifiedLoginScreen on first unauthenticated launch', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final memoryDb = _openTestMemoryDb();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(memoryDb),
        ],
        child: const SeasApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byType(SeasApp), findsOneWidget);
    expect(find.byType(SeasAuthGate), findsOneWidget);
    expect(find.byType(UnifiedLoginScreen), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(memoryDb.close);
  });

  testWidgets('SeasAppShell renders cleanly for authenticated Admin session', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final memoryDb = _openTestMemoryDb();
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

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(memoryDb.close);
  });

  testWidgets('SheetStudioAndOmrLabScreen renders cleanly inside ProviderScope', (
    WidgetTester tester,
  ) async {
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
