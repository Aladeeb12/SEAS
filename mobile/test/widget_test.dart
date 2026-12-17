import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/main.dart';
import 'package:seas_mobile/src/core/l10n/seas_strings.dart';
import 'package:seas_mobile/src/core/security/secure_token_store.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/database/database_providers.dart';
import 'package:seas_mobile/src/database/repository_providers.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/auth_session.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/rbac_permissions.dart';
import 'package:seas_mobile/src/features/auth/presentation/screens/unified_login_screen.dart';
import 'package:seas_mobile/src/features/omr_grading/presentation/screens/sheet_studio_and_omr_lab_screen.dart';
import 'package:seas_mobile/src/features/portal/presentation/screens/student_guardian_portal_screen.dart';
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

Widget _wrapTestApp(Widget home) {
  return MaterialApp(
    locale: const Locale('ar'),
    supportedLocales: const <Locale>[Locale('ar'), Locale('en')],
    localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
      SeasStrings.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: home,
  );
}

void main() {
  testWidgets('SeasApp renders UnifiedLoginScreen on fresh unauthenticated launch', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final memoryDb = _openTestMemoryDb();
    final secureStore = InMemorySecureTokenStore();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(memoryDb),
          secureTokenStoreProvider.overrideWithValue(secureStore),
        ],
        child: const SeasApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(find.byType(SeasApp), findsOneWidget);
    expect(find.byType(SeasAuthGate), findsOneWidget);
    expect(find.byType(UnifiedLoginScreen), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(memoryDb.close);
  });

  testWidgets('SeasAppShell renders cleanly for authenticated Institution Admin session', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final memoryDb = _openTestMemoryDb();
    final secureStore = InMemorySecureTokenStore();
    final adminSession = AuthSession(
      userId: 'admin-test-1',
      institutionId: 'inst-test-1',
      institutionCode: 'seas2026',
      institutionName: 'أكاديمية التميز',
      institutionType: 'ACADEMY',
      fullName: 'مدير المؤسسة',
      email: 'admin@seas.edu',
      role: AppRole.institutionAdmin.wireValue,
      permissions: UserPermissions.fullAdmin,
      isOfflineMode: true,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(memoryDb),
          secureTokenStoreProvider.overrideWithValue(secureStore),
        ],
        child: _wrapTestApp(SeasAppShell(session: adminSession)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(find.byType(SeasAppShell), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(memoryDb.close);
  });

  testWidgets('StudentGuardianPortalScreen renders cleanly for authenticated Guardian session', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final memoryDb = _openTestMemoryDb();
    final secureStore = InMemorySecureTokenStore();
    final guardianSession = AuthSession(
      userId: 'guardian-test-1',
      institutionId: 'inst-test-1',
      institutionCode: 'seas2026',
      institutionName: 'أكاديمية التميز',
      institutionType: 'SCHOOL',
      fullName: 'ولي أمر طالب',
      email: 'guardian@seas.edu',
      role: AppRole.guardian.wireValue,
      permissions: UserPermissions.readOnlyPortal,
      isOfflineMode: true,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(memoryDb),
          secureTokenStoreProvider.overrideWithValue(secureStore),
        ],
        child: _wrapTestApp(StudentGuardianPortalScreen(session: guardianSession)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(find.byType(StudentGuardianPortalScreen), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(memoryDb.close);
  });

  testWidgets('SheetStudioAndOmrLabScreen renders cleanly inside ProviderScope', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: _wrapTestApp(const SheetStudioAndOmrLabScreen()),
      ),
    );
    await tester.pump();

    expect(find.byType(SheetStudioAndOmrLabScreen), findsOneWidget);
  });
}
