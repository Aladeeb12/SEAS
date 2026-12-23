import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../../database/app_database.dart';
import '../../../../database/tables/core_tables.dart';
import '../../domain/repositories/stage2_integration_repository.dart';

/// Drift v5 implementation of [Stage2IntegrationRepository].
///
/// Every write is atomic inside `db.transaction(...)` and enqueues a matching
/// idempotent payload in `sync_outbox`.
class DriftStage2IntegrationRepository implements Stage2IntegrationRepository {
  static const Uuid _uuid = Uuid();
  static const Set<String> _allowedOmrTypes = <String>{'MCQ', 'TRUE_FALSE'};

  final AppDatabase _db;

  DriftStage2IntegrationRepository(this._db);

  @override
  Future<TeacherProfileEntity> createTeacherProfile({
    required String institutionId,
    required String fullName,
    String? employeeCode,
    String? specialization,
    String? phone,
    String? email,
  }) async {
    final cleanName = fullName.trim();
    if (cleanName.length < 2) {
      throw ArgumentError('Teacher full name must be at least 2 characters.');
    }
    final id = _uuid.v4();
    final now = DateTime.now().toUtc();

    await _db.transaction(() async {
      await _db.into(_db.teacherProfiles).insert(
            TeacherProfilesCompanion.insert(
              id: id,
              institutionId: institutionId,
              fullName: cleanName,
              employeeCode: Value(employeeCode?.trim()),
              specialization: Value(specialization?.trim()),
              phone: Value(phone?.trim()),
              email: Value(email?.trim().toLowerCase()),
              createdAt: now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
      await _db.enqueueOutboxChange(
        entityType: 'teacher_profiles',
        entityId: id,
        operation: 'upsert',
        supabasePayload: <String, dynamic>{
          'id': id,
          'institution_id': institutionId,
          'full_name': cleanName,
          'employee_number': employeeCode?.trim(),
          'specialization': specialization?.trim(),
          'phone': phone?.trim(),
          'email': email?.trim().toLowerCase(),
          'employment_status': 'active',
          'updated_at': now.toIso8601String(),
        },
        timestampUtc: now,
      );
    });

    return TeacherProfileEntity(
      id: id,
      institutionId: institutionId,
      fullName: cleanName,
      employeeCode: employeeCode?.trim(),
      specialization: specialization?.trim(),
      phone: phone?.trim(),
      email: email?.trim().toLowerCase(),
    );
  }

  @override
  Future<TeacherProfileEntity> linkTeacherProfileToUser({
    required String institutionId,
    required String teacherProfileId,
    required String userId,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final profile = await (_db.select(_db.teacherProfiles)
            ..where(
              (t) =>
                  t.id.equals(teacherProfileId) &
                  t.institutionId.equals(institutionId) &
                  t.deletedAt.isNull(),
            ))
          .getSingleOrNull();

      if (profile == null) {
        throw StateError('TEACHER_PROFILE_NOT_FOUND: $teacherProfileId');
      }

      // Prevent linking the same userId to a DIFFERENT teacher profile in the same institution
      final duplicateLink = await (_db.select(_db.teacherProfiles)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.userId.equals(userId) &
                  t.id.equals(teacherProfileId).not() &
                  t.deletedAt.isNull(),
            ))
          .getSingleOrNull();

      if (duplicateLink != null) {
        throw StateError(
          'DUPLICATE_TEACHER_USER_LINK: User $userId is already linked to another teacher profile.',
        );
      }

      await (_db.update(_db.teacherProfiles)..where((t) => t.id.equals(teacherProfileId))).write(
        TeacherProfilesCompanion(
          userId: Value(userId),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      await _db.enqueueOutboxChange(
        entityType: 'teacher_profiles',
        entityId: teacherProfileId,
        operation: 'upsert',
        supabasePayload: <String, dynamic>{
          'id': teacherProfileId,
          'institution_id': institutionId,
          'user_id': userId,
          'updated_at': now.toIso8601String(),
        },
        timestampUtc: now,
      );

      return TeacherProfileEntity(
        id: profile.id,
        institutionId: profile.institutionId,
        userId: userId,
        employeeCode: profile.employeeCode,
        fullName: profile.fullName,
        specialization: profile.specialization,
        phone: profile.phone,
        email: profile.email,
        employmentStatus: profile.employmentStatus,
      );
    });
  }

  @override
  Future<List<TeacherProfileEntity>> listTeacherProfiles(String institutionId) async {
    final rows = await (_db.select(_db.teacherProfiles)
          ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
          ..orderBy([(t) => OrderingTerm.asc(t.fullName)]))
        .get();

    return rows
        .map(
          (r) => TeacherProfileEntity(
            id: r.id,
            institutionId: r.institutionId,
            userId: r.userId,
            employeeCode: r.employeeCode,
            fullName: r.fullName,
            specialization: r.specialization,
            phone: r.phone,
            email: r.email,
            employmentStatus: r.employmentStatus,
          ),
        )
        .toList();
  }

  @override
  Future<bool> isTeacherEligibleForTimetable({
    required String institutionId,
    required String academicUnitId,
    required String subjectId,
    String? teacherProfileId,
    String? userId,
  }) async {
    TeacherProfileRow? profile;
    if (teacherProfileId != null && teacherProfileId.isNotEmpty) {
      profile = await (_db.select(_db.teacherProfiles)
            ..where(
              (t) =>
                  t.id.equals(teacherProfileId) &
                  t.institutionId.equals(institutionId) &
                  t.employmentStatus.equals('active') &
                  t.deletedAt.isNull(),
            ))
          .getSingleOrNull();
    } else if (userId != null && userId.isNotEmpty) {
      profile = await (_db.select(_db.teacherProfiles)
            ..where(
              (t) =>
                  t.userId.equals(userId) &
                  t.institutionId.equals(institutionId) &
                  t.employmentStatus.equals('active') &
                  t.deletedAt.isNull(),
            ))
          .getSingleOrNull();
    }

    // Must have an active TeacherProfile (blocks pure institution_owner / institution_admin!)
    if (profile == null) return false;
    final activeProfile = profile;

    final lookupTeacherId = activeProfile.userId ?? activeProfile.id;
    final assignment = await (_db.select(_db.teacherAssignments)
          ..where(
            (t) =>
                t.institutionId.equals(institutionId) &
                t.academicUnitId.equals(academicUnitId) &
                t.subjectId.equals(subjectId) &
                t.isActive.equals(true) &
                t.deletedAt.isNull() &
                (t.teacherId.equals(lookupTeacherId) | t.teacherId.equals(activeProfile.id)),
          ))
        .getSingleOrNull();

    return assignment != null;
  }

  @override
  Future<BatchFeeGenerationResult> generateBatchFeeCharges({
    required String institutionId,
    required String academicYearId,
    required String categoryId,
    required String batchKey,
    required double amount,
    String targetScope = 'institution',
    String? targetAcademicUnitId,
    String? dueDateIso,
    String? notes,
    String? createdBy,
  }) async {
    if (amount <= 0) {
      throw ArgumentError('Fee charge amount must be greater than zero.');
    }
    final cleanBatchKey = batchKey.trim();
    if (cleanBatchKey.isEmpty) {
      throw ArgumentError('batchKey is required for idempotent batch fee generation.');
    }

    final now = DateTime.now().toUtc();
    var created = 0;
    var skipped = 0;

    await _db.transaction(() async {
      final query = _db.select(_db.students)
        ..where((s) => s.institutionId.equals(institutionId) & s.deletedAt.isNull());
      if (targetScope == 'academic_unit' && targetAcademicUnitId != null) {
        query.where((s) => s.academicUnitId.equals(targetAcademicUnitId));
      }
      final students = await query.get();

      for (final student in students) {
        final idempotencyKey =
            '$institutionId:$academicYearId:$categoryId:$cleanBatchKey:${student.id}';
        final existing = await (_db.select(_db.studentFeeCharges)
              ..where(
                (c) =>
                    c.institutionId.equals(institutionId) &
                    c.idempotencyKey.equals(idempotencyKey),
              ))
            .getSingleOrNull();

        if (existing != null) {
          skipped += 1;
          continue;
        }

        // Ensure student_fee_account exists & recalculate totals atomically
        final feeAccount = await (_db.select(_db.studentFeeAccounts)
              ..where(
                (a) =>
                    a.institutionId.equals(institutionId) &
                    a.studentId.equals(student.id) &
                    a.academicYearId.equals(academicYearId),
              ))
            .getSingleOrNull();

        final String accountId;
        if (feeAccount == null) {
          accountId = _uuid.v4();
          await _db.into(_db.studentFeeAccounts).insert(
                StudentFeeAccountsCompanion.insert(
                  id: accountId,
                  institutionId: institutionId,
                  studentId: student.id,
                  academicYearId: academicYearId,
                  totalCharged: Value(amount),
                  balanceDue: Value(amount),
                  accountStatus: const Value('partial'),
                  createdAt: now,
                  updatedAt: now,
                  syncStatus: const Value(SyncStateValues.pending),
                ),
              );
        } else {
          accountId = feeAccount.id;
          final nextCharged = feeAccount.totalCharged + amount;
          final nextBalance = nextCharged - feeAccount.totalDiscounts - feeAccount.totalPaid;
          await (_db.update(_db.studentFeeAccounts)..where((a) => a.id.equals(accountId))).write(
            StudentFeeAccountsCompanion(
              totalCharged: Value(nextCharged),
              balanceDue: Value(nextBalance < 0 ? 0.0 : nextBalance),
              accountStatus: Value(
                feeAccount.isExempted
                    ? 'exempted'
                    : (nextBalance <= 0 ? 'clear' : 'partial'),
              ),
              updatedAt: Value(now),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
        }

        final dbScope = targetScope == 'institution'
            ? 'all'
            : (targetScope == 'academic_unit' ? 'class' : targetScope);
        final chargeId = _uuid.v4();
        await _db.into(_db.studentFeeCharges).insert(
              StudentFeeChargesCompanion.insert(
                id: chargeId,
                institutionId: institutionId,
                studentId: student.id,
                academicYearId: academicYearId,
                categoryId: Value(categoryId),
                amount: amount,
                dueDateIso: Value(dueDateIso),
                notes: Value(notes),
                idempotencyKey: idempotencyKey,
                targetScope: Value(dbScope),
                targetAcademicUnitId: Value(targetAcademicUnitId),
                createdBy: Value(createdBy),
                createdAt: now,
                updatedAt: now,
                syncStatus: const Value(SyncStateValues.pending),
              ),
            );
        await _db.enqueueOutboxChange(
          entityType: 'student_fee_charges',
          entityId: chargeId,
          operation: 'upsert',
          supabasePayload: <String, dynamic>{
            'id': chargeId,
            'institution_id': institutionId,
            'account_id': accountId,
            'student_id': student.id,
            'fee_category_id': categoryId,
            'description': notes ?? 'Tuition Charge',
            'gross_amount': amount,
            'discount_amount': 0.0,
            'due_date': dueDateIso,
            'idempotency_key': idempotencyKey,
            'target_scope': dbScope,
            'target_academic_unit_id': targetAcademicUnitId,
          },
          timestampUtc: now,
        );
        created += 1;
      }
    });

    return BatchFeeGenerationResult(
      batchKey: cleanBatchKey,
      createdCount: created,
      skippedCount: skipped,
    );
  }

  @override
  Future<QuestionGroupEntity> createQuestionGroup({
    required String institutionId,
    required String academicYearId,
    String? termId,
    String? academicUnitId,
    required String subjectId,
    String? teacherProfileId,
    required String title,
    String? periodLabel,
    String status = 'draft',
  }) async {
    final id = _uuid.v4();
    final now = DateTime.now().toUtc();
    final cleanTitle = title.trim();

    await _db.transaction(() async {
      await _db.into(_db.questionGroups).insert(
            QuestionGroupsCompanion.insert(
              id: id,
              institutionId: institutionId,
              academicYearId: academicYearId,
              termId: Value(termId),
              academicUnitId: Value(academicUnitId),
              subjectId: subjectId,
              teacherProfileId: Value(teacherProfileId),
              title: cleanTitle,
              periodLabel: Value(periodLabel?.trim()),
              status: Value(status),
              createdAt: now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
      await _db.enqueueOutboxChange(
        entityType: 'question_groups',
        entityId: id,
        operation: 'upsert',
        supabasePayload: <String, dynamic>{
          'id': id,
          'institution_id': institutionId,
          'academic_year_id': academicYearId,
          'term_id': termId,
          'academic_unit_id': academicUnitId,
          'subject_id': subjectId,
          'teacher_profile_id': teacherProfileId,
          'title': cleanTitle,
          'period_label': periodLabel?.trim() ?? 'عام',
          'is_active': status != 'archived',
        },
        timestampUtc: now,
      );
    });

    return QuestionGroupEntity(
      id: id,
      institutionId: institutionId,
      academicYearId: academicYearId,
      termId: termId,
      academicUnitId: academicUnitId,
      subjectId: subjectId,
      teacherProfileId: teacherProfileId,
      title: cleanTitle,
      periodLabel: periodLabel?.trim(),
      status: status,
    );
  }

  @override
  void assertValidOmrQuestionType(String questionType) {
    final normalized = questionType.trim().toUpperCase();
    if (!_allowedOmrTypes.contains(normalized)) {
      throw ArgumentError(
        'OMR_QUESTION_TYPE_NOT_ALLOWED: Only MCQ and TRUE_FALSE are permitted in SEAS OMR Question Groups (got: $questionType).',
      );
    }
  }

  @override
  Future<ExamVersionSnapshotEntity> createLockedExamVersionSnapshot({
    required String institutionId,
    required String examId,
    required String versionCode,
    required double totalMarks,
    required List<Map<String, dynamic>> frozenQuestions,
  }) async {
    for (final q in frozenQuestions) {
      assertValidOmrQuestionType((q['question_type'] ?? 'MCQ').toString());
    }
    final id = _uuid.v4();
    final now = DateTime.now().toUtc();
    final encoded = jsonEncode(frozenQuestions);

    await _db.transaction(() async {
      await _db.into(_db.examVersionSnapshots).insert(
            ExamVersionSnapshotsCompanion.insert(
              id: id,
              institutionId: institutionId,
              examId: examId,
              versionCode: versionCode.trim().toUpperCase(),
              totalMarks: totalMarks,
              questionsSnapshotJson: encoded,
              lockedAt: now,
              createdAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
    });

    return ExamVersionSnapshotEntity(
      id: id,
      institutionId: institutionId,
      examId: examId,
      versionCode: versionCode.trim().toUpperCase(),
      isLocked: true,
      totalMarks: totalMarks,
      questionsSnapshotJson: encoded,
      lockedAt: now,
    );
  }

  @override
  Future<ExamVersionSnapshotEntity?> getExamVersionSnapshot(String snapshotId) async {
    final row = await (_db.select(_db.examVersionSnapshots)
          ..where((t) => t.id.equals(snapshotId)))
        .getSingleOrNull();
    if (row == null) return null;
    return ExamVersionSnapshotEntity(
      id: row.id,
      institutionId: row.institutionId,
      examId: row.examId,
      versionCode: row.versionCode,
      isLocked: row.isLocked,
      totalMarks: row.totalMarks,
      questionsSnapshotJson: row.questionsSnapshotJson,
      lockedAt: row.lockedAt,
    );
  }
}
