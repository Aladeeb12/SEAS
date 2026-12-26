import 'package:drift/drift.dart';

/// Local-Only Transactional Outbox Queue (`sync_outbox`).
/// Guarantees zero data loss when mutations happen offline on Mobile or Desktop.
@DataClassName('SyncOutboxRow')
class SyncOutboxEntries extends Table {
  @override
  String get tableName => 'sync_outbox';

  TextColumn get id => text()(); // UUID v4
  TextColumn get entityType => text()(); // institutions | students | ... | `fn:<edge-function>` for server commands
  TextColumn get entityId => text()(); // UUID of the modified entity (or request id for server commands)
  TextColumn get operation => text()(); // UPSERT | DELETE | RPC
  TextColumn get payloadJson => text()(); // Ready-to-upsert Supabase JSON payload
  IntColumn get retryCount => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();

  /// Tenant that owned the session when the mutation was created. Rows are only pushed
  /// while the SAME institution is active, so a session switch can never leak or mis-attribute them.
  TextColumn get institutionId => text().nullable()();

  /// `pending` (eligible for push) | `dead` (permanent failure, needs human action; data is kept).
  TextColumn get status => text().withDefault(const Constant('pending'))();

  /// Exponential-backoff gate: the row is skipped until this UTC instant.
  DateTimeColumn get nextRetryAt => dateTime().nullable()();

  /// `transient` | `permanent` | `duplicate` classification of the last failure.
  TextColumn get errorClass => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Separate background queue for annotated OMR JPEG uploads to Supabase Storage (`exam-sheets`).
/// Decoupled from `sync_outbox` so numeric grades sync instantly even on slow cellular connections.
@DataClassName('MediaUploadRow')
class MediaUploadQueue extends Table {
  @override
  String get tableName => 'media_upload_queue';

  TextColumn get submissionId => text()(); // Matches Submissions.id
  TextColumn get localFilePath => text()();
  TextColumn get remoteStoragePath => text()(); // <institution_id>/<exam_id>/<submission_id>.jpg
  TextColumn get uploadStatus => text().withDefault(const Constant('pending'))(); // pending | uploaded | failed
  IntColumn get retryCount => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {submissionId};
}

/// Stores last successful incremental pull timestamp (`updated_at > last_pulled_at`) per table.
@DataClassName('SyncCursorRow')
class SyncCursors extends Table {
  @override
  String get tableName => 'sync_cursors';

  TextColumn get tableNameKey => text().named('table_name')();
  DateTimeColumn get lastPulledAtUtc => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {tableNameKey};
}

/// Audit log preserving both local and remote snapshots whenever an offline sync conflict is resolved.
@DataClassName('SyncConflictRow')
class SyncConflictsLog extends Table {
  @override
  String get tableName => 'sync_conflicts_log';

  TextColumn get id => text()(); // UUID v4
  TextColumn get entityType => text()();
  TextColumn get entityId => text()();
  TextColumn get localPayloadJson => text()();
  TextColumn get remotePayloadJson => text()();
  TextColumn get resolution => text()(); // LOCAL_WON | REMOTE_WON
  DateTimeColumn get occurredAtUtc => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}
