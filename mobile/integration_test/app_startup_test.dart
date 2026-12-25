import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:seas_mobile/main.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/database/database_providers.dart';
import 'package:seas_mobile/src/features/auth/presentation/screens/unified_login_screen.dart';
import 'package:seas_mobile/src/features/shell/presentation/screens/seas_app_shell.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('cold Android launch opens real Drift schema and unified login gate', (
    WidgetTester tester,
  ) async {
    final database = AppDatabase();
    try {
      // A real query forces Drift's lazy native connection to create/migrate
      // the device-local database before the application reads it.
      await database.customSelect('SELECT 1 AS ready').getSingle();

      final documents = await getApplicationDocumentsDirectory();
      final databaseFile = File(p.join(documents.path, 'seas_omr_offline_v3.sqlite'));
      expect(await databaseFile.exists(), isTrue);

      final versionRow = await database.customSelect('PRAGMA user_version').getSingle();
      expect(versionRow.data['user_version'], 10);

      final requiredTables = await database.customSelect(
        "SELECT COUNT(*) AS table_count FROM sqlite_master "
        "WHERE type = 'table' AND name IN ('institutions', 'students', 'sync_outbox', 'media_upload_queue')",
      ).getSingle();
      expect(requiredTables.data['table_count'], 4);

      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appDatabaseProvider.overrideWithValue(database),
          ],
          child: const SeasApp(),
        ),
      );

      for (var attempt = 0;
          attempt < 40 && find.byType(UnifiedLoginScreen).evaluate().isEmpty;
          attempt++) {
        await tester.pump(const Duration(milliseconds: 250));
      }

      expect(find.byType(SeasAuthGate), findsOneWidget);
      expect(find.byType(UnifiedLoginScreen), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await database.close();
    }
  });
}
