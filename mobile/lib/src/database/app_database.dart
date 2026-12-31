import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:uuid/uuid.dart';

import 'tables/core_tables.dart';
import 'tables/institutional_tables.dart';
import 'tables/pilot_tables.dart';
import 'tables/stage2_integration_tables.dart';
import 'tables/sync_tables.dart';

part 'app_database.g.dart';

/// Unified Cross-Platform Local Persistence (Drift SQLite — Windows & Android).
///
/// Mirrors the verified **SEAS OMR Phase 2 Rev 5** Cloud SaaS schema for bounded
/// offline workflows, instant reactive streams, and idempotent outbox sync.
@DriftDatabase(
  tables: [
    Institutions,
    AppUsers,
    AcademicYears,
    AcademicTerms,
    AcademicUnits,
    Subjects,
    Students,
    Guardians,
    StudentGuardians,
    TeacherAssignments,
    QuestionBankItems,
    Exams,
    Submissions,
    Announcements,
    LocalAuditLogs,
    TimetableSlots,
    AttendanceSessions,
    AttendanceEntries,
    HomeworkAssignments,
    HomeworkSubmissions,
    StudentNotes,
    AppNotifications,
    StudentFeeAccounts,
    StudentFeePayments,
    ResultAccessPolicies,
    StudentResultHolds,
    WhatsappConfigs,
    InstitutionMemberships,
    TeacherProfiles,
    TimetableBellSchedules,
    FeeCategories,
    StudentFeeCharges,
    QuestionGroups,
    ExamVersionSnapshots,
    GradingSchemes,
    StudentSubjectGrades,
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

  /// Deterministic constructor for in-memory unit & widget tests (`NativeDatabase.memory()`).
  AppDatabase.forTesting(super.executor);

  @override
  int get schemaVersion => 7;

  static QueryExecutor _openPersistentConnection() {
    return driftDatabase(name: 'seas_omr_enterprise_v4');
  }

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        await m.createAll();
        await _createPerformanceIndexes();
      },
      onUpgrade: (Migrator m, int from, int to) async {
        Future<void> addColIfMissing(
          String table,
          String colName,
          Future<void> Function() addFn,
        ) async {
          final cols = await customSelect("PRAGMA table_info('$table')").get();
          final exists = cols.any((r) => (r.data['name'] as String?) == colName);
          if (!exists) {
            await addFn();
          }
        }

        if (from < 2) {
          await addColIfMissing('institutions', 'logo_base64', () => m.addColumn(institutions, institutions.logoBase64));
          await addColIfMissing('institutions', 'contact_phone', () => m.addColumn(institutions, institutions.contactPhone));
          await addColIfMissing('institutions', 'contact_email', () => m.addColumn(institutions, institutions.contactEmail));
          await addColIfMissing('institutions', 'address', () => m.addColumn(institutions, institutions.address));
          await addColIfMissing('institutions', 'portal_enabled', () => m.addColumn(institutions, institutions.portalEnabled));
          await addColIfMissing('users', 'linked_student_id', () => m.addColumn(appUsers, appUsers.linkedStudentId));
          await addColIfMissing('users', 'local_pin_hash', () => m.addColumn(appUsers, appUsers.localPinHash));
          await m.createTable(questionBankItems);
        }
        if (from < 3) {
          await addColIfMissing('institutions', 'primary_color', () => m.addColumn(institutions, institutions.primaryColor));
          await addColIfMissing('institutions', 'secondary_color', () => m.addColumn(institutions, institutions.secondaryColor));
          await addColIfMissing('institutions', 'accent_color', () => m.addColumn(institutions, institutions.accentColor));
          await addColIfMissing('institutions', 'default_locale', () => m.addColumn(institutions, institutions.defaultLocale));
          await addColIfMissing('institutions', 'subscription_status', () => m.addColumn(institutions, institutions.subscriptionStatus));

          await addColIfMissing('users', 'phone', () => m.addColumn(appUsers, appUsers.phone));
          await addColIfMissing('users', 'preferred_locale', () => m.addColumn(appUsers, appUsers.preferredLocale));

          await addColIfMissing('academic_units', 'academic_year_id', () => m.addColumn(academicUnits, academicUnits.academicYearId));
          await addColIfMissing('academic_units', 'code', () => m.addColumn(academicUnits, academicUnits.code));
          await addColIfMissing('academic_units', 'display_order', () => m.addColumn(academicUnits, academicUnits.displayOrder));

          await addColIfMissing('students', 'user_id', () => m.addColumn(students, students.userId));
          await addColIfMissing('students', 'seating_number', () => m.addColumn(students, students.seatingNumber));
          await addColIfMissing('students', 'enrollment_status', () => m.addColumn(students, students.enrollmentStatus));
          await addColIfMissing('students', 'qr_identity_code', () => m.addColumn(students, students.qrIdentityCode));

          await m.createTable(academicYears);
          await m.createTable(academicTerms);
          await m.createTable(subjects);
          await m.createTable(guardians);
          await m.createTable(studentGuardians);
          await m.createTable(teacherAssignments);
          await m.createTable(announcements);
          await m.createTable(localAuditLogs);
        }
        if (from < 4) {
          await m.createTable(timetableSlots);
          await m.createTable(attendanceSessions);
          await m.createTable(attendanceEntries);
          await m.createTable(homeworkAssignments);
          await m.createTable(homeworkSubmissions);
          await m.createTable(studentNotes);
          await m.createTable(appNotifications);
          await m.createTable(studentFeeAccounts);
          await m.createTable(studentFeePayments);
          await m.createTable(resultAccessPolicies);
          await m.createTable(studentResultHolds);
          await m.createTable(whatsappConfigs);
        }
        if (from < 5) {
          await m.createTable(institutionMemberships);
          await m.createTable(teacherProfiles);
          await m.createTable(timetableBellSchedules);
          await m.createTable(feeCategories);
          await m.createTable(studentFeeCharges);
          await m.createTable(questionGroups);
          await m.createTable(examVersionSnapshots);
        }
        if (from < 6) {
          await addColIfMissing('sync_outbox', 'institution_id', () => m.addColumn(syncOutboxEntries, syncOutboxEntries.institutionId));
          await addColIfMissing('sync_outbox', 'status', () => m.addColumn(syncOutboxEntries, syncOutboxEntries.status));
          await addColIfMissing('sync_outbox', 'next_retry_at', () => m.addColumn(syncOutboxEntries, syncOutboxEntries.nextRetryAt));
          await addColIfMissing('sync_outbox', 'error_class', () => m.addColumn(syncOutboxEntries, syncOutboxEntries.errorClass));
          await addColIfMissing('submissions', 'approval_status', () => m.addColumn(submissions, submissions.approvalStatus));
          await addColIfMissing('exam_version_snapshots', 'server_confirmed', () => m.addColumn(examVersionSnapshots, examVersionSnapshots.serverConfirmed));
          await addColIfMissing('exam_version_snapshots', 'snapshot_hash', () => m.addColumn(examVersionSnapshots, examVersionSnapshots.snapshotHash));
          // Backfill tenant ownership of legacy rows from their own payload.
          await customStatement(
            "UPDATE sync_outbox SET institution_id = json_extract(payload_json, '\$.institution_id') WHERE institution_id IS NULL",
          );
        }
        if (from < 7) {
          await m.createTable(gradingSchemes);
          await m.createTable(studentSubjectGrades);
        }
        await _createPerformanceIndexes();
      },
      beforeOpen: (OpeningDetails details) async {
        await customStatement('PRAGMA foreign_keys = ON');
        await customStatement('PRAGMA journal_mode = WAL');
      },
    );
  }

  Future<void> _createPerformanceIndexes() async {
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_years_inst ON academic_years(institution_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_terms_year ON terms(institution_id, academic_year_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_units_parent ON academic_units(institution_id, parent_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_subjects_inst ON subjects(institution_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_students_inst_updated ON students(institution_id, updated_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_guardians_inst ON guardians(institution_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_sg_guardian ON student_guardians(institution_id, guardian_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_ta_teacher ON teacher_assignments(institution_id, teacher_id)',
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
      'CREATE INDEX IF NOT EXISTS idx_local_announcements_inst ON announcements(institution_id, published_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_audit_inst ON audit_logs(institution_id, created_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_outbox_entity ON sync_outbox(entity_type, entity_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_memberships_user ON institution_memberships(user_id, institution_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_teacher_profiles_inst ON teacher_profiles(institution_id, user_id)',
    );
    await customStatement(
      'CREATE UNIQUE INDEX IF NOT EXISTS uq_local_fee_charges_idempotency ON student_fee_charges(institution_id, idempotency_key)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_question_groups_scope ON question_groups(institution_id, academic_year_id, subject_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_grading_schemes_inst ON grading_schemes(institution_id, updated_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_subject_grades_unit ON student_subject_grades(institution_id, academic_unit_id, subject_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_subject_grades_student ON student_subject_grades(institution_id, student_id)',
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
    String? institutionId,
  }) async {
    final now = (timestampUtc ?? DateTime.now()).toUtc();
    final encoded = jsonEncode(supabasePayload);
    // Tenant ownership of the row is captured at creation time, never at push time.
    final ownerInstitutionId = institutionId ??
        (entityType == 'institutions'
            ? supabasePayload['id'] as String?
            : supabasePayload['institution_id'] as String?);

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
          institutionId: Value(ownerInstitutionId),
          status: const Value('pending'),
          nextRetryAt: const Value(null),
          errorClass: const Value(null),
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
        institutionId: Value(ownerInstitutionId),
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  /// Queues a server-authoritative command (Edge Function) that MUST be confirmed by the
  /// backend before any local state is finalized. Stored in the same transactional outbox
  /// (`entity_type = 'fn:<function-name>'`, `operation = 'RPC'`) so it survives restarts.
  Future<void> enqueueServerCommand({
    required String functionName,
    required String requestId,
    required String institutionId,
    required Map<String, dynamic> body,
    DateTime? timestampUtc,
  }) {
    return enqueueOutboxChange(
      entityType: 'fn:$functionName',
      entityId: requestId,
      operation: 'RPC',
      institutionId: institutionId,
      supabasePayload: <String, dynamic>{...body, 'institution_id': institutionId},
      timestampUtc: timestampUtc,
    );
  }

  /// `true` when a not-yet-confirmed server command of [functionName] targets [targetKey].
  Future<bool> hasPendingServerCommand({
    required String functionName,
    required String targetKey,
  }) async {
    final rows = await (select(syncOutboxEntries)
          ..where((t) => t.entityType.equals('fn:$functionName') & t.payloadJson.contains(targetKey)))
        .get();
    return rows.isNotEmpty;
  }

  /// Records a local immutable audit trail entry mirroring `public.audit_logs`.
  Future<void> appendAuditLog({
    String? institutionId,
    String? actorUserId,
    required String actorRole,
    required String action,
    required String entityType,
    String? entityId,
    String? reason,
    Map<String, dynamic> metadata = const <String, dynamic>{},
  }) async {
    await into(localAuditLogs).insert(
      LocalAuditLogsCompanion.insert(
        id: _uuid.v4(),
        institutionId: Value(institutionId),
        actorUserId: Value(actorUserId),
        actorRole: actorRole,
        action: action,
        entityType: entityType,
        entityId: Value(entityId),
        reason: Value(reason),
        metadataJson: Value(jsonEncode(metadata)),
        createdAt: DateTime.now().toUtc(),
      ),
    );
  }

  /// Watches the total count of unsynced changes waiting in `sync_outbox`.
  Stream<int> watchPendingOutboxCount() {
    final countExp = syncOutboxEntries.id.count();
    final query = selectOnly(syncOutboxEntries)..addColumns([countExp]);
    return query.watchSingle().map((row) => row.read(countExp) ?? 0);
  }

  /// Watches pending (non-dead) outbox count strictly scoped to [institutionId].
  Stream<int> watchPendingOutboxCountForInstitution(String institutionId) {
    final countExp = syncOutboxEntries.id.count();
    final query = selectOnly(syncOutboxEntries)
      ..addColumns([countExp])
      ..where(
        syncOutboxEntries.institutionId.equals(institutionId) &
            syncOutboxEntries.status.equals('pending'),
      );
    return query.watchSingle().map((row) => row.read(countExp) ?? 0);
  }

  /// Counts pending (non-dead) outbox rows strictly scoped to [institutionId].
  Future<int> countPendingOutboxForInstitution(String institutionId) async {
    final rows = await (select(syncOutboxEntries)
          ..where(
            (t) => t.institutionId.equals(institutionId) & t.status.equals('pending'),
          ))
        .get();
    return rows.length;
  }

  /// Watches dead-lettered outbox rows requiring operator intervention (data preserved).
  Stream<List<SyncOutboxRow>> watchDeadOutboxEntries(String institutionId) {
    return (select(syncOutboxEntries)
          ..where((t) => t.institutionId.equals(institutionId) & t.status.equals('dead'))
          ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
        .watch();
  }

  /// Re-arms a dead-lettered outbox row for retry once the operator resolved the root cause.
  Future<void> retryDeadOutboxEntry(String outboxId) async {
    await (update(syncOutboxEntries)..where((t) => t.id.equals(outboxId))).write(
      const SyncOutboxEntriesCompanion(
        status: Value('pending'),
        retryCount: Value(0),
        nextRetryAt: Value(null),
        errorClass: Value(null),
      ),
    );
  }

  /// Reads the incremental pull watermark (`last_pulled_at`) for a synced table.
  Future<DateTime> getSyncCursor(String tableNameKey) async {
    final row = await (select(syncCursors)..where((t) => t.tableNameKey.equals(tableNameKey)))
        .getSingleOrNull();
    return row?.lastPulledAtUtc ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  }

  /// Tenant-scoped incremental pull watermark so switching institutions NEVER skips remote changes.
  Future<DateTime> getSyncCursorForInstitution(String institutionId, String tableNameKey) {
    return getSyncCursor('$institutionId::$tableNameKey');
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

  /// Tenant-scoped incremental pull watermark setter.
  Future<void> setSyncCursorForInstitution(
    String institutionId,
    String tableNameKey,
    DateTime cursorUtc,
  ) {
    return setSyncCursor('$institutionId::$tableNameKey', cursorUtc);
  }
}
