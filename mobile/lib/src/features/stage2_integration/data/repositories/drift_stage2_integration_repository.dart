import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../../database/app_database.dart';
import '../../../../database/tables/core_tables.dart';
import '../../domain/repositories/stage2_integration_repository.dart';

/// Complete Drift v5 implementation of [Stage2IntegrationRepository] powering
/// Stage 2 & Stage 3 functional workflows with atomic transactions, strict
/// idempotency, immutable audit trails, and `sync_outbox` queuing.
class DriftStage2IntegrationRepository implements Stage2IntegrationRepository {
  static const Uuid _uuid = Uuid();
  static const Set<String> _allowedOmrTypes = <String>{'MCQ', 'TRUE_FALSE'};

  final AppDatabase _db;

  DriftStage2IntegrationRepository(this._db);

  TeacherProfileEntity _mapTeacher(TeacherProfileRow r) => TeacherProfileEntity(
        id: r.id,
        institutionId: r.institutionId,
        userId: r.userId,
        employeeCode: r.employeeCode,
        fullName: r.fullName,
        specialization: r.specialization,
        phone: r.phone,
        email: r.email,
        employmentStatus: r.employmentStatus,
      );

  // --------------------------------------------------------------------------
  // 1. Teacher Profiles & Multi-Class Assignments
  // --------------------------------------------------------------------------

  @override
  Stream<List<TeacherProfileEntity>> watchTeacherProfiles(String institutionId) {
    final q = _db.select(_db.teacherProfiles)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.asc(t.fullName)]);
    return q.watch().map((rows) => rows.map(_mapTeacher).toList());
  }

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
    final cleanCode = employeeCode?.trim();
    final cleanPhone = phone?.trim();
    final cleanEmail = email?.trim().toLowerCase();
    final id = _uuid.v4();
    final now = DateTime.now().toUtc();

    await _db.transaction(() async {
      // Prevent duplicate teacher profiles by employee number, email, or normalized phone
      final existingAll = await (_db.select(_db.teacherProfiles)
            ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull()))
          .get();
      final normPhone = (cleanPhone ?? '').replaceAll(RegExp(r'\s+'), '').toLowerCase();
      for (final ex in existingAll) {
        if (cleanCode != null &&
            cleanCode.isNotEmpty &&
            (ex.employeeCode ?? '').trim().toLowerCase() == cleanCode.toLowerCase()) {
          throw StateError('DUPLICATE_TEACHER_EMPLOYEE_NUMBER: الرقم الوظيفي مسجل مسبقاً لمعلم آخر.');
        }
        if (cleanEmail != null &&
            cleanEmail.isNotEmpty &&
            (ex.email ?? '').trim().toLowerCase() == cleanEmail) {
          throw StateError('DUPLICATE_TEACHER_EMAIL: البريد الإلكتروني مسجل مسبقاً لمعلم آخر.');
        }
        if (normPhone.isNotEmpty &&
            (ex.phone ?? '').replaceAll(RegExp(r'\s+'), '').toLowerCase() == normPhone) {
          throw StateError('DUPLICATE_TEACHER_PHONE: رقم الهاتف مسجل مسبقاً لمعلم آخر.');
        }
      }

      await _db.into(_db.teacherProfiles).insert(
            TeacherProfilesCompanion.insert(
              id: id,
              institutionId: institutionId,
              fullName: cleanName,
              employeeCode: Value(cleanCode?.isEmpty ?? true ? null : cleanCode),
              specialization: Value(specialization?.trim().isEmpty ?? true ? null : specialization!.trim()),
              phone: Value(cleanPhone?.isEmpty ?? true ? null : cleanPhone),
              email: Value(cleanEmail?.isEmpty ?? true ? null : cleanEmail),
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
          'employee_number': cleanCode?.isEmpty ?? true ? null : cleanCode,
          'specialization': specialization?.trim().isEmpty ?? true ? null : specialization!.trim(),
          'phone': cleanPhone?.isEmpty ?? true ? null : cleanPhone,
          'email': cleanEmail?.isEmpty ?? true ? null : cleanEmail,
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
      employeeCode: cleanCode?.isEmpty ?? true ? null : cleanCode,
      specialization: specialization?.trim().isEmpty ?? true ? null : specialization!.trim(),
      phone: cleanPhone?.isEmpty ?? true ? null : cleanPhone,
      email: cleanEmail?.isEmpty ?? true ? null : cleanEmail,
    );
  }

  @override
  Future<List<TeacherProfileEntity>> createTeacherProfilesBatch({
    required String institutionId,
    required List<TeacherProfileImportDraft> drafts,
  }) async {
    if (drafts.isEmpty) return const <TeacherProfileEntity>[];

    final seenEmployeeCodes = <String>{};
    final seenEmails = <String>{};
    final seenPhones = <String>{};
    for (var index = 0; index < drafts.length; index++) {
      final draft = drafts[index];
      final rowNumber = draft.sourceRow == 0 ? index + 1 : draft.sourceRow;
      if (draft.validationError != null) {
        throw FormatException('صف المعلم $rowNumber: ${draft.validationError}');
      }
      if (draft.fullName.trim().length < 2) {
        throw FormatException('اسم المعلم غير مكتمل في الصف $rowNumber.');
      }
      final code = (draft.employeeCode ?? '').trim().toLowerCase();
      final email = (draft.email ?? '').trim().toLowerCase();
      final phone = (draft.phone ?? '').replaceAll(RegExp(r'\s+'), '').trim().toLowerCase();
      if (code.isNotEmpty && !seenEmployeeCodes.add(code)) {
        throw FormatException('الرقم الوظيفي $code مكرر داخل ملف الاستيراد.');
      }
      if (email.isNotEmpty && !seenEmails.add(email)) {
        throw FormatException('البريد $email مكرر داخل ملف الاستيراد.');
      }
      if (phone.isNotEmpty && !seenPhones.add(phone)) {
        throw FormatException('الهاتف $phone مكرر داخل ملف الاستيراد.');
      }
    }

    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final existing = await (_db.select(_db.teacherProfiles)
            ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull()))
          .get();
      final existingCodes = existing
          .map((row) => (row.employeeCode ?? '').trim().toLowerCase())
          .where((value) => value.isNotEmpty)
          .toSet();
      final existingEmails = existing
          .map((row) => (row.email ?? '').trim().toLowerCase())
          .where((value) => value.isNotEmpty)
          .toSet();
      final existingPhones = existing
          .map((row) => (row.phone ?? '').replaceAll(RegExp(r'\s+'), '').trim().toLowerCase())
          .where((value) => value.isNotEmpty)
          .toSet();

      // Validate the whole batch against the current institution before inserting anything.
      for (final draft in drafts) {
        final code = (draft.employeeCode ?? '').trim().toLowerCase();
        final email = (draft.email ?? '').trim().toLowerCase();
        final phone = (draft.phone ?? '').replaceAll(RegExp(r'\s+'), '').trim().toLowerCase();
        if (code.isNotEmpty && existingCodes.contains(code)) {
          throw FormatException('الرقم الوظيفي $code مسجل مسبقاً لمعلم آخر.');
        }
        if (email.isNotEmpty && existingEmails.contains(email)) {
          throw FormatException('البريد $email مسجل مسبقاً لمعلم آخر.');
        }
        if (phone.isNotEmpty && existingPhones.contains(phone)) {
          throw FormatException('رقم الهاتف $phone مسجل مسبقاً لمعلم آخر.');
        }
      }

      final saved = <TeacherProfileEntity>[];
      for (final draft in drafts) {
        final id = _uuid.v4();
        final name = draft.fullName.trim();
        final code = draft.employeeCode?.trim().isEmpty ?? true ? null : draft.employeeCode!.trim();
        final specialization = draft.specialization?.trim().isEmpty ?? true
            ? null : draft.specialization!.trim();
        final phone = draft.phone?.trim().isEmpty ?? true ? null : draft.phone!.trim();
        final email = draft.email?.trim().isEmpty ?? true ? null : draft.email!.trim().toLowerCase();

        await _db.into(_db.teacherProfiles).insert(
          TeacherProfilesCompanion.insert(
            id: id,
            institutionId: institutionId,
            fullName: name,
            employeeCode: Value(code),
            specialization: Value(specialization),
            phone: Value(phone),
            email: Value(email),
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
            'full_name': name,
            'employee_number': code,
            'specialization': specialization,
            'phone': phone,
            'email': email,
            'employment_status': 'active',
            'updated_at': now.toIso8601String(),
          },
          timestampUtc: now,
        );
        saved.add(TeacherProfileEntity(
          id: id,
          institutionId: institutionId,
          employeeCode: code,
          fullName: name,
          specialization: specialization,
          phone: phone,
          email: email,
          employmentStatus: 'active',
        ));
        if (code != null) existingCodes.add(code.toLowerCase());
        if (email != null) existingEmails.add(email.toLowerCase());
        if (phone != null) existingPhones.add(phone.replaceAll(RegExp(r'\s+'), '').toLowerCase());
      }
      return saved;
    });
  }

  @override
  Future<TeacherProfileEntity> updateTeacherProfile({
    required String institutionId,
    required String teacherProfileId,
    required String fullName,
    String? employeeCode,
    String? specialization,
    String? phone,
    String? email,
    String? employmentStatus,
  }) async {
    final cleanName = fullName.trim();
    if (cleanName.length < 2) {
      throw ArgumentError('Teacher full name must be at least 2 characters.');
    }
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final existing = await (_db.select(_db.teacherProfiles)
            ..where(
              (t) =>
                  t.id.equals(teacherProfileId) &
                  t.institutionId.equals(institutionId) &
                  t.deletedAt.isNull(),
            ))
          .getSingleOrNull();
      if (existing == null) {
        throw StateError('TEACHER_PROFILE_NOT_FOUND: $teacherProfileId');
      }

      final nextStatus = employmentStatus ?? existing.employmentStatus;
      await (_db.update(_db.teacherProfiles)..where((t) => t.id.equals(teacherProfileId))).write(
        TeacherProfilesCompanion(
          fullName: Value(cleanName),
          employeeCode: Value(employeeCode?.trim()),
          specialization: Value(specialization?.trim()),
          phone: Value(phone?.trim()),
          email: Value(email?.trim().toLowerCase()),
          employmentStatus: Value(nextStatus),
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
          'full_name': cleanName,
          'employee_number': employeeCode?.trim(),
          'specialization': specialization?.trim(),
          'phone': phone?.trim(),
          'email': email?.trim().toLowerCase(),
          'employment_status': nextStatus,
          'updated_at': now.toIso8601String(),
        },
        timestampUtc: now,
      );

      return TeacherProfileEntity(
        id: existing.id,
        institutionId: existing.institutionId,
        userId: existing.userId,
        employeeCode: employeeCode?.trim(),
        fullName: cleanName,
        specialization: specialization?.trim(),
        phone: phone?.trim(),
        email: email?.trim().toLowerCase(),
        employmentStatus: nextStatus,
      );
    });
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

      // Local accounts are institution-scoped and have a single local role.
      // Only an active teacher account in the same institution can be linked.
      // This prevents an offline link from silently attaching a student,
      // platform identity, suspended account, or another institution's user.
      final targetUser = await (_db.select(_db.appUsers)
            ..where(
              (t) =>
                  t.id.equals(userId) &
                  t.institutionId.equals(institutionId) &
                  t.isActive.equals(true) &
                  t.deletedAt.isNull(),
            ))
          .getSingleOrNull();

      if (targetUser == null) {
        throw StateError(
          'TEACHER_LINK_USER_NOT_FOUND_OR_CROSS_TENANT: The account is not an active user of this institution.',
        );
      }
      if (targetUser.role != 'teacher') {
        throw StateError(
          'TEACHER_LINK_REQUIRES_TEACHER_ROLE: Only an active teacher login account can be linked locally.',
        );
      }

      if (profile.userId != null && profile.userId != userId) {
        throw StateError(
          'TEACHER_PROFILE_ALREADY_LINKED: This teacher profile is already linked to another account.',
        );
      }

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

      // Do not return early when the same account is already linked.
      // Older offline clients may have persisted profile.user_id before
      // updating assignment/timetable teacher_id values. Replaying this
      // operation repairs those relationships idempotently.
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

      // Re-key offline assignments from the temporary profile identifier to
      // the real login user ID. The outbox payload carries BOTH relational
      // keys, so the cloud stores teacher_id -> users.id and
      // teacher_profile_id -> teacher_profiles.id without fake user IDs.
      final assignments = await (_db.select(_db.teacherAssignments)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.teacherId.equals(teacherProfileId) &
                  t.deletedAt.isNull(),
            ))
          .get();

      for (final assignment in assignments) {
        await (_db.update(_db.teacherAssignments)
              ..where((t) => t.id.equals(assignment.id)))
            .write(
          TeacherAssignmentsCompanion(
            teacherId: Value(userId),
            updatedAt: Value(now),
            syncStatus: const Value(SyncStateValues.pending),
          ),
        );
        await _db.enqueueOutboxChange(
          entityType: 'teacher_assignments',
          entityId: assignment.id,
          operation: 'UPSERT',
          timestampUtc: now,
          supabasePayload: <String, dynamic>{
            'id': assignment.id,
            'institution_id': institutionId,
            'teacher_id': userId,
            'teacher_profile_id': teacherProfileId,
            'subject_id': assignment.subjectId,
            'academic_unit_id': assignment.academicUnitId,
            'academic_year_id': assignment.academicYearId,
            'term_id': assignment.termId,
            'is_active': assignment.isActive,
            'assignment_status': assignment.isActive ? 'active' : 'ended',
            'created_at': assignment.createdAt.toIso8601String(),
            'updated_at': now.toIso8601String(),
            'deleted_at': null,
          },
        );
      }

      // Apply the same relationship repair to existing offline timetable slots.
      final slots = await (_db.select(_db.timetableSlots)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.teacherId.equals(teacherProfileId) &
                  t.deletedAt.isNull(),
            ))
          .get();

      for (final slot in slots) {
        await (_db.update(_db.timetableSlots)..where((t) => t.id.equals(slot.id))).write(
          TimetableSlotsCompanion(
            teacherId: Value(userId),
            updatedAt: Value(now),
            syncStatus: const Value(SyncStateValues.pending),
          ),
        );
        await _db.enqueueOutboxChange(
          entityType: 'timetable_slots',
          entityId: slot.id,
          operation: 'UPSERT',
          timestampUtc: now,
          supabasePayload: <String, dynamic>{
            'id': slot.id,
            'institution_id': institutionId,
            'academic_year_id': slot.academicYearId,
            'term_id': slot.termId,
            'academic_unit_id': slot.academicUnitId,
            'subject_id': slot.subjectId,
            'teacher_id': userId,
            'teacher_profile_id': teacherProfileId,
            'day_of_week': slot.dayOfWeek,
            'period_number': slot.periodNumber,
            'start_time': slot.startTime,
            'end_time': slot.endTime,
            'room_name': slot.roomName,
            'is_active': slot.isActive,
            'created_at': slot.createdAt.toIso8601String(),
            'updated_at': now.toIso8601String(),
            'deleted_at': null,
          },
        );
      }

      await _db.appendAuditLog(
        institutionId: institutionId,
        actorRole: 'institution_admin',
        action: 'teacher_profile_linked_to_user',
        entityType: 'teacher_profiles',
        entityId: teacherProfileId,
        metadata: <String, dynamic>{'linked_user_id': userId},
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
    return rows.map(_mapTeacher).toList();
  }

  @override
  Future<void> setTeacherAssignmentActiveState({
    required String institutionId,
    required String assignmentId,
    required bool isActive,
    required String actorUserId,
    String? reason,
  }) async {
    final now = DateTime.now().toUtc();
    await _db.transaction(() async {
      await (_db.update(_db.teacherAssignments)
            ..where((t) => t.id.equals(assignmentId) & t.institutionId.equals(institutionId)))
          .write(
        TeacherAssignmentsCompanion(
          isActive: Value(isActive),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );
      await _db.enqueueOutboxChange(
        entityType: 'teacher_assignments',
        entityId: assignmentId,
        operation: 'upsert',
        supabasePayload: <String, dynamic>{
          'id': assignmentId,
          'institution_id': institutionId,
          'is_active': isActive,
          'assignment_status': isActive ? 'active' : 'paused',
          'updated_at': now.toIso8601String(),
        },
        timestampUtc: now,
      );
      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: actorUserId,
        actorRole: 'institution_admin',
        action: isActive ? 'TEACHER_ASSIGNMENT_ACTIVATED' : 'TEACHER_ASSIGNMENT_PAUSED',
        entityType: 'teacher_assignments',
        entityId: assignmentId,
        reason: reason,
      );
    });
  }

  @override
  Future<List<TeacherProfileEntity>> listEligibleTeachersForSlot({
    required String institutionId,
    required String academicUnitId,
    required String subjectId,
    required String academicYearId,
  }) async {
    final profiles = await (_db.select(_db.teacherProfiles)
          ..where(
            (t) =>
                t.institutionId.equals(institutionId) &
                t.employmentStatus.equals('active') &
                t.deletedAt.isNull(),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.fullName)]))
        .get();

    final assignments = await (_db.select(_db.teacherAssignments)
          ..where(
            (a) =>
                a.institutionId.equals(institutionId) &
                a.academicUnitId.equals(academicUnitId) &
                a.subjectId.equals(subjectId) &
                a.academicYearId.equals(academicYearId) &
                a.isActive.equals(true) &
                a.deletedAt.isNull(),
          ))
        .get();

    final assignedTeacherKeys = <String>{for (final a in assignments) a.teacherId};
    final eligible = <TeacherProfileEntity>[];
    for (final p in profiles) {
      if (assignedTeacherKeys.contains(p.id) ||
          (p.userId != null && assignedTeacherKeys.contains(p.userId!))) {
        eligible.add(_mapTeacher(p));
      }
    }
    return eligible;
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

  // --------------------------------------------------------------------------
  // 2. Bell Schedules (`Periods 1..7 + Breaks`)
  // --------------------------------------------------------------------------

  @override
  Stream<List<TimetableBellScheduleEntity>> watchBellSchedules(
    String institutionId, {
    String? academicYearId,
  }) {
    final q = _db.select(_db.timetableBellSchedules)
      ..where((t) {
        var pred = t.institutionId.equals(institutionId) & t.deletedAt.isNull();
        if (academicYearId != null) pred = pred & t.academicYearId.equals(academicYearId);
        return pred;
      })
      ..orderBy([(t) => OrderingTerm.asc(t.periodNumber), (t) => OrderingTerm.asc(t.startTime)]);

    return q.watch().map(
          (rows) => rows
              .map(
                (r) => TimetableBellScheduleEntity(
                  id: r.id,
                  institutionId: r.institutionId,
                  academicYearId: r.academicYearId,
                  periodNumber: r.periodNumber,
                  label: r.label,
                  startTime: r.startTime,
                  endTime: r.endTime,
                  isBreak: r.isBreak,
                ),
              )
              .toList(),
        );
  }

  @override
  Future<TimetableBellScheduleEntity> upsertBellSchedule({
    String? id,
    required String institutionId,
    required String academicYearId,
    required int periodNumber,
    required String label,
    required String startTime,
    required String endTime,
    bool isBreak = false,
  }) async {
    final now = DateTime.now().toUtc();
    final rowId = id ?? _uuid.v4();
    await _db.transaction(() async {
      await _db.into(_db.timetableBellSchedules).insertOnConflictUpdate(
            TimetableBellSchedulesCompanion.insert(
              id: rowId,
              institutionId: institutionId,
              academicYearId: academicYearId,
              periodNumber: periodNumber,
              label: label.trim(),
              startTime: startTime.trim(),
              endTime: endTime.trim(),
              isBreak: Value(isBreak),
              createdAt: now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
      await _db.enqueueOutboxChange(
        entityType: 'timetable_bell_schedules',
        entityId: rowId,
        operation: 'upsert',
        supabasePayload: <String, dynamic>{
          'id': rowId,
          'institution_id': institutionId,
          'academic_year_id': academicYearId,
          'period_number': periodNumber,
          'label_ar': label.trim(),
          'label_en': label.trim(),
          'start_time': startTime.trim(),
          'end_time': endTime.trim(),
          'is_break': isBreak,
          'updated_at': now.toIso8601String(),
        },
        timestampUtc: now,
      );
    });
    return TimetableBellScheduleEntity(
      id: rowId,
      institutionId: institutionId,
      academicYearId: academicYearId,
      periodNumber: periodNumber,
      label: label.trim(),
      startTime: startTime.trim(),
      endTime: endTime.trim(),
      isBreak: isBreak,
    );
  }

  @override
  Future<void> seedDefaultSevenPeriodBellSchedule({
    required String institutionId,
    required String academicYearId,
  }) async {
    final existing = await (_db.select(_db.timetableBellSchedules)
          ..where(
            (t) =>
                t.institutionId.equals(institutionId) &
                t.academicYearId.equals(academicYearId) &
                t.deletedAt.isNull(),
          ))
        .get();
    if (existing.isNotEmpty) return;

    const defaults = <(int, String, String, String, bool)>[
      (1, 'الحصة 1', '07:45', '08:30', false),
      (2, 'الحصة 2', '08:30', '09:15', false),
      (3, 'الحصة 3', '09:15', '10:00', false),
      (3, 'الاستراحة', '10:00', '10:25', true),
      (4, 'الحصة 4', '10:25', '11:10', false),
      (5, 'الحصة 5', '11:10', '11:55', false),
      (6, 'الحصة 6', '11:55', '12:40', false),
      (7, 'الحصة 7', '12:40', '13:25', false),
    ];

    for (final item in defaults) {
      await upsertBellSchedule(
        institutionId: institutionId,
        academicYearId: academicYearId,
        periodNumber: item.$1,
        label: item.$2,
        startTime: item.$3,
        endTime: item.$4,
        isBreak: item.$5,
      );
    }
  }

  // --------------------------------------------------------------------------
  // 3. Tuition Fee Categories, Idempotent Batch Charges & Audited Reversals
  // --------------------------------------------------------------------------

  @override
  Stream<List<FeeCategoryEntity>> watchFeeCategories(String institutionId) {
    final q = _db.select(_db.feeCategories)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.asc(t.name)]);
    return q.watch().map(
          (rows) => rows
              .map(
                (r) => FeeCategoryEntity(
                  id: r.id,
                  institutionId: r.institutionId,
                  name: r.name,
                  defaultAmount: r.defaultAmount,
                  currencyCode: r.currencyCode,
                  isActive: r.isActive,
                ),
              )
              .toList(),
        );
  }

  @override
  Future<FeeCategoryEntity> upsertFeeCategory({
    String? id,
    required String institutionId,
    required String name,
    required double defaultAmount,
    String currencyCode = 'YER',
    bool isActive = true,
  }) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('Fee category name is required.');
    if (defaultAmount < 0) throw ArgumentError('Default fee amount cannot be negative.');
    final now = DateTime.now().toUtc();
    final catId = id ?? _uuid.v4();

    await _db.transaction(() async {
      await _db.into(_db.feeCategories).insertOnConflictUpdate(
            FeeCategoriesCompanion.insert(
              id: catId,
              institutionId: institutionId,
              name: cleanName,
              defaultAmount: Value(defaultAmount),
              currencyCode: Value(currencyCode),
              isActive: Value(isActive),
              createdAt: now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
      await _db.enqueueOutboxChange(
        entityType: 'fee_categories',
        entityId: catId,
        operation: 'upsert',
        supabasePayload: <String, dynamic>{
          'id': catId,
          'institution_id': institutionId,
          'code': 'CAT-${catId.substring(0, 6).toUpperCase()}',
          'name_ar': cleanName,
          'name_en': cleanName,
          'default_amount': defaultAmount,
          'currency_code': currencyCode,
          'is_active': isActive,
          'updated_at': now.toIso8601String(),
        },
        timestampUtc: now,
      );
    });

    return FeeCategoryEntity(
      id: catId,
      institutionId: institutionId,
      name: cleanName,
      defaultAmount: defaultAmount,
      currencyCode: currencyCode,
      isActive: isActive,
    );
  }

  @override
  Future<void> seedDefaultFeeCategories({
    required String institutionId,
    String currencyCode = 'YER',
  }) async {
    final existing = await (_db.select(_db.feeCategories)
          ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull()))
        .get();
    if (existing.isNotEmpty) return;

    const defaults = <(String, double)>[
      ('رسوم التسجيل', 15000),
      ('الرسوم الدراسية السنوية', 120000),
      ('رسوم الكتب والمقررات', 20000),
      ('رسوم المواصلات', 35000),
      ('رسوم الأنشطة المدرسية', 10000),
    ];
    for (final item in defaults) {
      await upsertFeeCategory(
        institutionId: institutionId,
        name: item.$1,
        defaultAmount: item.$2,
        currencyCode: currencyCode,
      );
    }
  }

  @override
  Stream<List<StudentFeeChargeEntity>> watchFeeCharges(
    String institutionId, {
    String? studentId,
  }) {
    final q = _db.select(_db.studentFeeCharges)
      ..where((t) {
        var pred = t.institutionId.equals(institutionId) & t.deletedAt.isNull();
        if (studentId != null) pred = pred & t.studentId.equals(studentId);
        return pred;
      })
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]);

    return q.watch().map(
          (rows) => rows
              .map(
                (r) => StudentFeeChargeEntity(
                  id: r.id,
                  institutionId: r.institutionId,
                  studentId: r.studentId,
                  academicYearId: r.academicYearId,
                  categoryId: r.categoryId,
                  amount: r.amount,
                  discountAmount: r.discountAmount,
                  dueDateIso: r.dueDateIso,
                  notes: r.notes,
                  idempotencyKey: r.idempotencyKey,
                  targetScope: r.targetScope,
                  targetAcademicUnitId: r.targetAcademicUnitId,
                  createdAt: r.createdAt,
                ),
              )
              .toList(),
        );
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
    String? studentId,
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

    final institutionSettings = await (_db.select(_db.institutions)
          ..where((t) => t.id.equals(institutionId) & t.deletedAt.isNull()))
        .getSingleOrNull();
    if (institutionSettings == null) {
      throw StateError('INSTITUTION_NOT_FOUND: تعذر تحميل إعدادات المؤسسة.');
    }
    if (!institutionSettings.feesEnabled) {
      throw StateError('FEES_DISABLED: فعّل الرسوم الدراسية قبل إنشاء رسوم جماعية.');
    }

    final now = DateTime.now().toUtc();
    var created = 0;
    var skipped = 0;

    await _db.transaction(() async {
      final query = _db.select(_db.students)
        ..where((s) => s.institutionId.equals(institutionId) & s.deletedAt.isNull());
      if (targetScope == 'student' && studentId != null && studentId.isNotEmpty) {
        query.where((s) => s.id.equals(studentId));
      } else if ((targetScope == 'academic_unit' ||
              targetScope == 'class' ||
              targetScope == 'section') &&
          targetAcademicUnitId != null &&
          targetAcademicUnitId.isNotEmpty) {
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
                feeAccount.isExempted ? 'exempted' : (nextBalance <= 0 ? 'clear' : 'partial'),
              ),
              updatedAt: Value(now),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
        }

        // Parent account must reach Supabase before its child fee charge.
        // This keeps a batch generated offline valid when the FK is enforced
        // during the later ordered sync push.
        final accountForSync = await (_db.select(_db.studentFeeAccounts)
              ..where((a) => a.id.equals(accountId)))
            .getSingle();
        await _db.enqueueOutboxChange(
          entityType: 'student_fee_accounts',
          entityId: accountId,
          operation: 'upsert',
          timestampUtc: now,
          supabasePayload: <String, dynamic>{
            'id': accountId,
            'institution_id': institutionId,
            'student_id': student.id,
            'academic_year_id': academicYearId,
            'currency_code': accountForSync.currencyCode,
            'total_charged': accountForSync.totalCharged,
            'total_discounts': accountForSync.totalDiscounts,
            'total_paid': accountForSync.totalPaid,
            'balance_due': accountForSync.balanceDue,
            'account_status': accountForSync.accountStatus,
            'is_exempted': accountForSync.isExempted,
            'exemption_reason': accountForSync.exemptionReason,
            'updated_at': now.toIso8601String(),
          },
        );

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
  Future<void> reverseVerifiedTuitionPayment({
    required String institutionId,
    required String paymentId,
    required String actorUserId,
    required String reason,
  }) async {
    final cleanReason = reason.trim();
    if (cleanReason.length < 4) {
      throw ArgumentError('REVERSAL_REASON_REQUIRED: يجب إدخال سبب واضح لعكس الدفعة (4 أحرف على الأقل).');
    }
    final now = DateTime.now().toUtc();

    await _db.transaction(() async {
      final payment = await (_db.select(_db.studentFeePayments)
            ..where((p) => p.id.equals(paymentId) & p.institutionId.equals(institutionId)))
          .getSingleOrNull();
      if (payment == null) {
        throw StateError('PAYMENT_NOT_FOUND: $paymentId');
      }
      if (payment.paymentStatus != 'verified') {
        throw StateError('ONLY_VERIFIED_PAYMENTS_CAN_BE_REVERSED: الحالة الحالية ${payment.paymentStatus}.');
      }

      // Mark payment reversed (NEVER delete verified payment!)
      await (_db.update(_db.studentFeePayments)..where((p) => p.id.equals(paymentId))).write(
        StudentFeePaymentsCompanion(
          paymentStatus: const Value('reversed'),
          rejectionReason: Value(cleanReason),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      // Recompute account balance strictly from remaining verified payments
      final verifiedPayments = await (_db.select(_db.studentFeePayments)
            ..where(
              (p) =>
                  p.institutionId.equals(institutionId) &
                  p.accountId.equals(payment.accountId) &
                  p.paymentStatus.equals('verified'),
            ))
          .get();
      final totalPaid = verifiedPayments.fold<double>(0.0, (sum, p) => sum + p.amount);

      final acct = await (_db.select(_db.studentFeeAccounts)
            ..where((a) => a.id.equals(payment.accountId)))
          .getSingleOrNull();
      if (acct != null) {
        final rawBal = acct.totalCharged - acct.totalDiscounts - totalPaid;
        final balanceDue = rawBal < 0 ? 0.0 : rawBal;
        final nextStatus = acct.isExempted ? 'exempted' : (balanceDue <= 0 ? 'clear' : 'partial');
        await (_db.update(_db.studentFeeAccounts)..where((a) => a.id.equals(acct.id))).write(
          StudentFeeAccountsCompanion(
            totalPaid: Value(totalPaid),
            balanceDue: Value(balanceDue),
            accountStatus: Value(nextStatus),
            updatedAt: Value(now),
            syncStatus: const Value(SyncStateValues.pending),
          ),
        );
      }

      // Do not REST-upsert a verified payment: server immutability triggers
      // intentionally reject that. Queue a dedicated command for the atomic
      // reverse_tuition_payment_atomic RPC instead.
      await _db.enqueueOutboxChange(
        entityType: 'fee_payment_reversals',
        entityId: paymentId,
        operation: 'invoke',
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'institution_id': institutionId,
          'payment_id': paymentId,
          'reason': cleanReason,
          'requesting_user_id': actorUserId,
          'requested_at': now.toIso8601String(),
        },
      );

      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: actorUserId,
        actorRole: 'accountant',
        action: 'TUITION_PAYMENT_REVERSED',
        entityType: 'student_fee_payments',
        entityId: paymentId,
        reason: cleanReason,
        metadata: <String, dynamic>{
          'student_id': payment.studentId,
          'account_id': payment.accountId,
          'reversed_amount': payment.amount,
          'receipt_number': payment.receiptNumber,
        },
      );
    });
  }

  // --------------------------------------------------------------------------
  // 4. Hierarchical Question Groups & Immutable Multi-Version Exam Snapshots
  // --------------------------------------------------------------------------

  @override
  Stream<List<QuestionGroupEntity>> watchQuestionGroups(
    String institutionId, {
    String? academicYearId,
    String? subjectId,
    String? academicUnitId,
    String? teacherProfileId,
  }) {
    final q = _db.select(_db.questionGroups)
      ..where((t) {
        var pred = t.institutionId.equals(institutionId) & t.deletedAt.isNull();
        if (academicYearId != null) pred = pred & t.academicYearId.equals(academicYearId);
        if (subjectId != null) pred = pred & t.subjectId.equals(subjectId);
        if (academicUnitId != null) pred = pred & t.academicUnitId.equals(academicUnitId);
        if (teacherProfileId != null) pred = pred & t.teacherProfileId.equals(teacherProfileId);
        return pred;
      })
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]);

    return q.watch().map(
          (rows) => rows
              .map(
                (r) => QuestionGroupEntity(
                  id: r.id,
                  institutionId: r.institutionId,
                  academicYearId: r.academicYearId,
                  termId: r.termId,
                  academicUnitId: r.academicUnitId,
                  subjectId: r.subjectId,
                  teacherProfileId: r.teacherProfileId,
                  title: r.title,
                  periodLabel: r.periodLabel,
                  status: r.status,
                ),
              )
              .toList(),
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
  Stream<List<ExamVersionSnapshotEntity>> watchExamVersionSnapshots(
    String institutionId, {
    String? examId,
  }) {
    final q = _db.select(_db.examVersionSnapshots)
      ..where((t) {
        var pred = t.institutionId.equals(institutionId);
        if (examId != null) pred = pred & t.examId.equals(examId);
        return pred;
      })
      ..orderBy([(t) => OrderingTerm.asc(t.versionCode)]);

    return q.watch().map(
          (rows) => rows
              .map(
                (r) => ExamVersionSnapshotEntity(
                  id: r.id,
                  institutionId: r.institutionId,
                  examId: r.examId,
                  versionCode: r.versionCode,
                  isLocked: r.isLocked,
                  totalMarks: r.totalMarks,
                  questionsSnapshotJson: r.questionsSnapshotJson,
                  lockedAt: r.lockedAt,
                ),
              )
              .toList(),
        );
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
  Future<List<ExamVersionSnapshotEntity>> generateMultipleLockedExamVersions({
    required String institutionId,
    required String examId,
    required List<Map<String, dynamic>> sourceQuestions,
    int versionCount = 2,
    required String actorUserId,
  }) async {
    if (sourceQuestions.isEmpty) {
      throw ArgumentError('At least one OMR question is required to generate exam versions.');
    }
    final clampedCount = versionCount.clamp(1, 4);
    const codes = <String>['A', 'B', 'C', 'D'];
    final results = <ExamVersionSnapshotEntity>[];

    for (var idx = 0; idx < clampedCount; idx++) {
      final copy = List<Map<String, dynamic>>.from(
        sourceQuestions.map((m) => Map<String, dynamic>.from(m)),
      );
      if (idx > 0 && copy.length > 1) {
        copy.shuffle(Random(examId.hashCode ^ (idx * 7919)));
      }
      var totalMarks = 0.0;
      for (var qIdx = 0; qIdx < copy.length; qIdx++) {
        assertValidOmrQuestionType((copy[qIdx]['question_type'] ?? 'MCQ').toString());
        copy[qIdx]['question_number'] = qIdx + 1;
        totalMarks += (copy[qIdx]['max_marks'] as num?)?.toDouble() ?? 1.0;
      }

      final snap = await createLockedExamVersionSnapshot(
        institutionId: institutionId,
        examId: examId,
        versionCode: codes[idx],
        totalMarks: totalMarks,
        frozenQuestions: copy,
      );
      results.add(snap);
    }

    await _db.appendAuditLog(
      institutionId: institutionId,
      actorUserId: actorUserId,
      actorRole: 'exam_manager',
      action: 'EXAM_VERSIONS_LOCKED',
      entityType: 'exams',
      entityId: examId,
      metadata: <String, dynamic>{
        'version_count': results.length,
        'versions': results.map((v) => v.versionCode).toList(),
      },
    );

    return results;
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

  // --------------------------------------------------------------------------
  // 5. Results Separation (Review -> Approve -> Publish)
  // --------------------------------------------------------------------------

  @override
  Future<void> approveExamSubmission({
    required String institutionId,
    required String submissionId,
    required String actorUserId,
    String? reason,
  }) async {
    final now = DateTime.now().toUtc();
    await _db.transaction(() async {
      final sub = await (_db.select(_db.submissions)
            ..where((s) => s.id.equals(submissionId) & s.institutionId.equals(institutionId)))
          .getSingleOrNull();
      if (sub == null) throw StateError('SUBMISSION_NOT_FOUND: $submissionId');
      if (sub.requiresReview) {
        throw StateError(
          'REVIEW_REQUIRED_BEFORE_APPROVAL: لا يمكن اعتماد ورقة ما زالت تحتوي حالات غامضة تتطلب مراجعة بشرية.',
        );
      }

      await (_db.update(_db.submissions)..where((s) => s.id.equals(submissionId))).write(
        SubmissionsCompanion(
          isManualOverride: const Value(true),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: actorUserId,
        actorRole: 'results_approver',
        action: 'SUBMISSION_APPROVED',
        entityType: 'submissions',
        entityId: submissionId,
        reason: reason,
        metadata: <String, dynamic>{
          'exam_id': sub.examId,
          'student_id': sub.studentId,
          'final_score': sub.finalScore,
        },
      );
    });
  }

  @override
  Future<void> publishExamResults({
    required String institutionId,
    required String examId,
    required String actorUserId,
    String? reason,
  }) async {
    final now = DateTime.now().toUtc();
    await _db.transaction(() async {
      final unresolved = await (_db.select(_db.submissions)
            ..where(
              (s) =>
                  s.institutionId.equals(institutionId) &
                  s.examId.equals(examId) &
                  s.requiresReview.equals(true) &
                  s.deletedAt.isNull(),
            ))
          .get();
      if (unresolved.isNotEmpty) {
        throw StateError(
          'UNRESOLVED_REVIEWS_EXIST: يوجد ${unresolved.length} ورقة لم تُراجع بشرياً بعد — أكمل المراجعة قبل نشر النتائج.',
        );
      }

      await (_db.update(_db.exams)
            ..where((e) => e.id.equals(examId) & e.institutionId.equals(institutionId)))
          .write(
        ExamsCompanion(
          status: const Value('published'),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      await _db.enqueueOutboxChange(
        entityType: 'exams',
        entityId: examId,
        operation: 'upsert',
        supabasePayload: <String, dynamic>{
          'id': examId,
          'institution_id': institutionId,
          'status': 'published',
          'results_published_at': now.toIso8601String(),
          'updated_at': now.toIso8601String(),
        },
        timestampUtc: now,
      );

      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: actorUserId,
        actorRole: 'results_approver',
        action: 'EXAM_RESULTS_PUBLISHED',
        entityType: 'exams',
        entityId: examId,
        reason: reason,
      );
    });
  }
}
