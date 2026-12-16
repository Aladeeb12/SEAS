import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:uuid/uuid.dart';

import 'tables/core_tables.dart';
import 'tables/sync_tables.dart';

part 'app_database.g.dart';

/// Unified Cross-Platform Offline-First SQLite Database (Single Source of Truth).
///
/// Runs identically on Android, iOS, Windows, and Linux via `drift_flutter` + `sqlite3_flutter_libs`,
/// and supports zero-disk `NativeDatabase.memory()` execution inside unit tests.
@DriftDatabase(
  tables: [
    Institutions,
    AppUsers,
    AcademicUnits,
    Students,
    QuestionBankItems,
    Exams,
    Submissions,
    SyncOutboxEntries,
    MediaUploadQueue,
    SyncCursors,
    SyncConflictsLog,
  ],
)
class AppDatabase extends _$AppDatabase {
  static const Uuid _uuid = Uuid();

  /// Production constructor using cross-platform persistent SQLite storage.
  AppDatabase() : super(_openPersistentConnection());

  /// Deterministic constructor for in-memory unit tests (`NativeDatabase.memory()`).
  AppDatabase.forTesting(super.executor);

  @override
  int get schemaVersion => 2;

  static QueryExecutor _openPersistentConnection() {
    return driftDatabase(name: 'seas_omr_offline_v3');
  }

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        await m.createAll();
        await _createPerformanceIndexes();
      },
      onUpgrade: (Migrator m, int from, int to) async {
        if (from < 2) {
          await m.addColumn(institutions, institutions.logoBase64);
          await m.addColumn(institutions, institutions.contactPhone);
          await m.addColumn(institutions, institutions.contactEmail);
          await m.addColumn(institutions, institutions.address);
          await m.addColumn(institutions, institutions.portalEnabled);
          await m.addColumn(appUsers, appUsers.linkedStudentId);
          await m.addColumn(appUsers, appUsers.localPinHash);
          await m.createTable(questionBankItems);
          await _createPerformanceIndexes();
        }
      },
      beforeOpen: (OpeningDetails details) async {
        // Enforce relational foreign keys and WAL concurrency on every connection open.
        await customStatement('PRAGMA foreign_keys = ON');
        await customStatement('PRAGMA journal_mode = WAL');
      },
    );
  }

  Future<void> _createPerformanceIndexes() async {
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_students_inst_updated ON students(institution_id, updated_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_exams_inst_updated ON exams(institution_id, updated_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_qbank_inst_subject ON question_bank(institution_id, subject_name)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_submissions_exam ON submissions(exam_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_outbox_entity ON sync_outbox(entity_type, entity_id)',
    );
  }

  /// Coalesces and enqueues a pending mutation into `sync_outbox`.
  /// MUST be called inside the same `transaction(...)` as the entity table write!
  Future<void> enqueueOutboxChange({
    required String entityType,
    required String entityId,
    required String operation,
    required Map<String, dynamic> supabasePayload,
    DateTime? timestampUtc,
  }) async {
    final now = (timestampUtc ?? DateTime.now()).toUtc();
    final encoded = jsonEncode(supabasePayload);

    final existing = await (select(syncOutboxEntries)
          ..where((t) => t.entityType.equals(entityType) & t.entityId.equals(entityId)))
        .getSingleOrNull();

    if (existing != null) {
      await (update(syncOutboxEntries)..where((t) => t.id.equals(existing.id))).write(
        SyncOutboxEntriesCompanion(
          operation: Value(operation),
          payloadJson: Value(encoded),
          retryCount: const Value(0),
          lastError: const Value(null),
          updatedAt: Value(now),
        ),
      );
      return;
    }

    await into(syncOutboxEntries).insert(
      SyncOutboxEntriesCompanion.insert(
        id: _uuid.v4(),
        entityType: entityType,
        entityId: entityId,
        operation: operation,
        payloadJson: encoded,
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  /// Watches the total count of unsynced changes waiting in `sync_outbox` (for UI Pending Sync Badge).
  Stream<int> watchPendingOutboxCount() {
    final countExp = syncOutboxEntries.id.count();
    final query = selectOnly(syncOutboxEntries)..addColumns([countExp]);
    return query.watchSingle().map((row) => row.read(countExp) ?? 0);
  }

  /// Reads the incremental pull watermark (`last_pulled_at`) for a synced table.
  Future<DateTime> getSyncCursor(String tableNameKey) async {
    final row = await (select(syncCursors)..where((t) => t.tableNameKey.equals(tableNameKey)))
        .getSingleOrNull();
    return row?.lastPulledAtUtc ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  }

  /// Advances the incremental pull watermark (`last_pulled_at`) for a synced table.
  Future<void> setSyncCursor(String tableNameKey, DateTime cursorUtc) async {
    await into(syncCursors).insertOnConflictUpdate(
      SyncCursorsCompanion.insert(
        tableNameKey: tableNameKey,
        lastPulledAtUtc: cursorUtc.toUtc(),
      ),
    );
  }
}
