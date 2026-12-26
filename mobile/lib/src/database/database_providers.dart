import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_database.dart';

/// Singleton Riverpod provider for the local Drift SQLite database (SSOT).
/// Can be overridden in tests with `AppDatabase.forTesting(NativeDatabase.memory())`.
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

/// Live stream of the number of local offline changes waiting to sync with Supabase.
final pendingSyncCountProvider = StreamProvider<int>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return db.watchPendingOutboxCount();
});

/// Live stream of pending outbox entries strictly scoped to the active institution.
final pendingSyncCountForInstitutionProvider = StreamProvider.family<int, String>((ref, institutionId) {
  final db = ref.watch(appDatabaseProvider);
  return db.watchPendingOutboxCountForInstitution(institutionId);
});

/// Live stream of dead-lettered (permanent-failure) sync outbox rows for the active institution.
final deadSyncOutboxCountProvider = StreamProvider.family<int, String>((ref, institutionId) {
  final db = ref.watch(appDatabaseProvider);
  return db.watchDeadOutboxEntries(institutionId).map((rows) => rows.length);
});
