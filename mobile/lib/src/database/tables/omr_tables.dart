import 'package:drift/drift.dart';

/// Cached server-issued assignment metadata. Only the SHA-256 token hash is stored;
/// the printable raw token is returned once and never persisted on the device.
@DataClassName('OmrAssignmentCacheRow')
class OmrAssignmentCache extends Table {
  @override
  String get tableName => 'omr_assignment_cache';

  TextColumn get id => text()();
  TextColumn get institutionId => text()();
  TextColumn get examId => text()();
  TextColumn get examVersionId => text()();
  TextColumn get versionCode => text()();
  TextColumn get studentId => text()();
  TextColumn get studentName => text()();
  TextColumn get academicNumber => text()();
  TextColumn get classSection => text().nullable()();
  IntColumn get attemptNumber => integer().withDefault(const Constant(1))();
  TextColumn get tokenId => text()();
  TextColumn get tokenHash => text().unique()();
  IntColumn get tokenRevision => integer().withDefault(const Constant(1))();
  DateTimeColumn get tokenExpiresAt => dateTime()();
  TextColumn get assignmentStatus => text().withDefault(const Constant('printed'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
        {institutionId, examId, studentId, attemptNumber},
      ];
}

/// Durable offline queue for a secure assignment scan or a later human review.
/// Raw QR tokens are intentionally absent; the hash is safe to retain and retry.
@DataClassName('PendingOmrScanRow')
class PendingOmrScans extends Table {
  @override
  String get tableName => 'pending_omr_scans';

  TextColumn get id => text()(); // Same stable UUID as local submission / server answer_sheets.id.
  TextColumn get institutionId => text()();
  TextColumn get examId => text()();
  TextColumn get assignmentId => text()();
  TextColumn get examVersionId => text()();
  TextColumn get studentId => text()();
  IntColumn get attemptNumber => integer().withDefault(const Constant(1))();
  TextColumn get tokenHash => text()();
  TextColumn get operationType => text().withDefault(const Constant('scan'))(); // scan | review
  TextColumn get sourceType => text()();
  TextColumn get devicePlatform => text()();
  TextColumn get deviceId => text()();
  RealColumn get confidenceScore => real().withDefault(const Constant(1.0))();
  TextColumn get answersJson => text()();
  TextColumn get annotatedImagePath => text().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant('pending'))();
  IntColumn get retryCount => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}
