import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:uuid/uuid.dart';

import 'tables/core_tables.dart';
import 'tables/institutional_tables.dart';
import 'tables/omr_tables.dart';
import 'tables/pilot_tables.dart';
import 'tables/stage2_integration_tables.dart';
import 'tables/sync_tables.dart';

part 'app_database.g.dart';

/// Unified Cross-Platform Local Persistence (Drift SQLite — Windows & Android).
///
/// Mirrors the verified **SEAS OMR Phase 2 Rev 5** Cloud SaaS schema for bounded
/// offline workflows, instant reactive streams, and idempotent outbox sync.
class SyncCursorPosition {
  final DateTime timestampUtc;
  final String timestampIso;
  final String? lastId;

  const SyncCursorPosition({
    required this.timestampUtc,
    required this.timestampIso,
    required this.lastId,
  });
}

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
    OmrAssignmentCache,
    PendingOmrScans,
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
  int get schemaVersion => 10;

  static QueryExecutor _openPersistentConnection() {
    // Keep the original on-disk identifier so existing v3 installations are reopened and migrated.
    // Changing this name silently creates a fresh empty database and strands unsynced local data.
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
        }
        if (from < 3) {
          await m.addColumn(institutions, institutions.primaryColor);
          await m.addColumn(institutions, institutions.secondaryColor);
          await m.addColumn(institutions, institutions.accentColor);
          await m.addColumn(institutions, institutions.defaultLocale);
          await m.addColumn(institutions, institutions.subscriptionStatus);

          await m.addColumn(appUsers, appUsers.phone);
          await m.addColumn(appUsers, appUsers.preferredLocale);

          await m.addColumn(academicUnits, academicUnits.academicYearId);
          await m.addColumn(academicUnits, academicUnits.code);
          await m.addColumn(academicUnits, academicUnits.displayOrder);

          await m.addColumn(students, students.userId);
          await m.addColumn(students, students.seatingNumber);
          await m.addColumn(students, students.enrollmentStatus);
          await m.addColumn(students, students.qrIdentityCode);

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
          await m.addColumn(syncCursors, syncCursors.lastPulledAtIso);
          await m.addColumn(syncCursors, syncCursors.lastPulledId);

          // Old cursors stored only millisecond timestamps. Reset ONLY the cursor
          // metadata once so the first v6 sync safely replays rows from the server.
          // Entity upserts are idempotent; no local or remote business data is deleted.
          await customStatement('DELETE FROM sync_cursors');
        }
        if (from < 7) {
          await m.addColumn(submissions, submissions.assignmentId);
          await m.addColumn(submissions, submissions.examVersionId);
          await m.addColumn(submissions, submissions.attemptNumber);
          await m.addColumn(submissions, submissions.tokenHash);
          await m.createTable(omrAssignmentCache);
          await m.createTable(pendingOmrScans);
        }
        if (from < 10) {
          // Fee controls are additive. Existing institutions retain the safe
          // default (fees disabled, unrestricted admission) and all local data.
          await m.addColumn(institutions, institutions.feesEnabled);
          await m.addColumn(institutions, institutions.feeAdmissionPolicy);
          // Preserve fee workflows already in use before the switch existed.
          await customStatement(
            "UPDATE institutions SET fees_enabled = 1 WHERE id IN (" +
                "SELECT institution_id FROM fee_categories WHERE deleted_at IS NULL " +
                "UNION SELECT institution_id FROM student_fee_accounts)",
          );
        }
        if (from < 9) {
          // Add per-charge discounts without rebuilding or dropping the existing
          // ledger. SQLite fills historical rows with 0.0; the next account edit
          // can reconcile any legacy aggregate-only totals into ledger entries.
          await m.addColumn(studentFeeCharges, studentFeeCharges.discountAmount);
        }
        if (from < 8) {
          // Rev7 enforced UNIQUE(exam_id, student_id), which blocked a student's
          // later authorised attempt. Rebuild the table without that legacy
          // uniqueness constraint while preserving every existing row/UUID.
          await customStatement('ALTER TABLE submissions RENAME TO submissions_v7_before_attempts');
          await m.createTable(submissions);
          await customStatement('''
            INSERT INTO submissions (
              id, institution_id, exam_id, student_id, graded_by, version_code,
              qr_payload, read_answers_json, final_score, total_marks,
              correct_count, wrong_count, blank_count, double_mark_count,
              requires_review, is_manual_override, local_sheet_image_path,
              remote_sheet_image_path, device_platform, scanned_at, created_at,
              updated_at, deleted_at, sync_status, assignment_id,
              exam_version_id, attempt_number, token_hash
            )
            SELECT
              id, institution_id, exam_id, student_id, graded_by, version_code,
              qr_payload, read_answers_json, final_score, total_marks,
              correct_count, wrong_count, blank_count, double_mark_count,
              requires_review, is_manual_override, local_sheet_image_path,
              remote_sheet_image_path, device_platform, scanned_at, created_at,
              updated_at, deleted_at, sync_status, assignment_id,
              exam_version_id, attempt_number, token_hash
            FROM submissions_v7_before_attempts
          ''');
          await customStatement('DROP TABLE submissions_v7_before_attempts');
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

  /// Reads the exact composite incremental watermark for a synced table.
  Future<SyncCursorPosition> getSyncCursorPosition(String tableNameKey) async {
    final row = await (select(syncCursors)..where((t) => t.tableNameKey.equals(tableNameKey)))
        .getSingleOrNull();
    final timestamp = row?.lastPulledAtIso == null
        ? (row?.lastPulledAtUtc ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)).toUtc()
        : DateTime.parse(row!.lastPulledAtIso!).toUtc();
    return SyncCursorPosition(
      timestampUtc: timestamp,
      timestampIso: row?.lastPulledAtIso ?? timestamp.toIso8601String(),
      lastId: row?.lastPulledId,
    );
  }

  /// Backwards-compatible timestamp accessor used by existing UI/tests.
  Future<DateTime> getSyncCursor(String tableNameKey) async {
    return (await getSyncCursorPosition(tableNameKey)).timestampUtc;
  }

  /// Advances the exact timestamp + stable id keyset after a page is committed locally.
  Future<void> setSyncCursorPosition({
    required String tableNameKey,
    required String timestampIso,
    required String lastId,
  }) async {
    final exactUtc = DateTime.parse(timestampIso).toUtc();
    await into(syncCursors).insertOnConflictUpdate(
      SyncCursorsCompanion.insert(
        tableNameKey: tableNameKey,
        lastPulledAtUtc: exactUtc,
        lastPulledAtIso: Value(timestampIso),
        lastPulledId: Value(lastId),
      ),
    );
  }

  /// Backwards-compatible timestamp setter. A null id uses the timestamp-only
  /// predicate until the first composite page is committed.
  Future<void> setSyncCursor(String tableNameKey, DateTime cursorUtc) async {
    final exact = cursorUtc.toUtc();
    await into(syncCursors).insertOnConflictUpdate(
      SyncCursorsCompanion.insert(
        tableNameKey: tableNameKey,
        lastPulledAtUtc: exact,
        lastPulledAtIso: Value(exact.toIso8601String()),
        lastPulledId: const Value(null),
      ),
    );
  }
}
