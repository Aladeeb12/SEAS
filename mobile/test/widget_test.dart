import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/main.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/database/database_providers.dart';
import 'package:seas_mobile/src/features/omr_grading/presentation/screens/sheet_studio_and_omr_lab_screen.dart';
import 'package:seas_mobile/src/features/shell/presentation/screens/seas_app_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('SeasApp renders unified offline-first SeasAppShell cleanly with in-memory Drift DB', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final memoryDb = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(memoryDb.close);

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
    expect(find.byType(SeasAppShell), findsOneWidget);
    expect(find.textContaining('SEAS OMR'), findsOneWidget);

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
