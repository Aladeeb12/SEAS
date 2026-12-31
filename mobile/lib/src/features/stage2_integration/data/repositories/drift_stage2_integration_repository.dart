import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/backend/active_session_holder.dart';
import '../../../../core/backend/backend_gateway.dart';
import '../../../../core/security/password_kdf.dart';
import '../../../../database/app_database.dart';
import '../../../../database/tables/core_tables.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../../auth/domain/entities/rbac_permissions.dart';
import '../../domain/repositories/stage2_integration_repository.dart';

/// Complete Drift v6 implementation of [Stage2IntegrationRepository] powering
/// Stage 2 & Stage 3 functional workflows with server-authoritative Edge Function
/// execution via [BackendGateway], atomic transactions, strict idempotency,
/// immutable audit trails, and tenant-scoped `sync_outbox` queuing.
class DriftStage2IntegrationRepository implements Stage2IntegrationRepository {
  static const Uuid _uuid = Uuid();
  static const Set<String> _allowedOmrTypes = <String>{'MCQ', 'TRUE_FALSE'};

  final AppDatabase _db;
  final BackendGateway? _gateway;
  final ActiveSessionHolder? _sessionHolder;

  DriftStage2IntegrationRepository(
    this._db, {
    BackendGateway? gateway,
    ActiveSessionHolder? sessionHolder,
  })  : _gateway = gateway,
        _sessionHolder = sessionHolder;

  AuthSession? get _activeSession => _sessionHolder?.current;

  /// Pure local offline workspaces (`isOfflineMode == true && !hasCloudToken`) finalize
  /// workflows locally without trapping in `pending_server_*`, while Cloud SaaS sessions
  /// strictly enforce server-authoritative Edge Function confirmation!
  bool get _hasCloudGateway {
    if (_gateway == null) return false;
    final s = _activeSession;
    if (s != null && !s.hasCloudToken && s.isOfflineMode) return false;
    return true;
  }

  bool _isTransientNetworkError(Object err) {
    if (err is SocketException || err is TimeoutException || err is HandshakeException) {
      return true;
    }
    final msg = err.toString().toLowerCase();
    return msg.contains('socketexception') ||
        msg.contains('timeout') ||
        msg.contains('failed host lookup') ||
        msg.contains('connection refused') ||
        msg.contains('connection closed') ||
        msg.contains('network is unreachable') ||
        msg.contains('[500]') ||
        msg.contains('[502]') ||
        msg.contains('[503]') ||
        msg.contains('[504]') ||
        msg.contains('[429]');
  }

  void _bindSessionContext(AuthSession session) {
    _gateway?.auth.setSessionContext(
      sessionKey: session.sessionKey,
      activeInstitutionId: session.institutionId.isEmpty ? null : session.institutionId,
    );
  }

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

      // Keep existing timetable slots & teacher assignments unified with the linked userId!
      await (_db.update(_db.timetableSlots)
            ..where((t) => t.institutionId.equals(institutionId) & t.teacherId.equals(teacherProfileId)))
          .write(
        TimetableSlotsCompanion(
          teacherId: Value(userId),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );
      await (_db.update(_db.teacherAssignments)
            ..where((t) => t.institutionId.equals(institutionId) & t.teacherId.equals(teacherProfileId)))
          .write(
        TeacherAssignmentsCompanion(
          teacherId: Value(userId),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      await _db.enqueueOutboxChange(
        entityType: 'teacher_profiles',
        entityId: teacherProfileId,
        operation: 'upsert',
        institutionId: institutionId,
        supabasePayload: <String, dynamic>{
          'id': teacherProfileId,
          'institution_id': institutionId,
          'user_id': userId,
          'full_name': profile.fullName,
          'employee_number': profile.employeeCode,
          'specialization': profile.specialization,
          'phone': profile.phone,
          'email': profile.email,
          'employment_status': profile.employmentStatus,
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
      final existingAssign = await (_db.select(_db.teacherAssignments)
            ..where((t) => t.id.equals(assignmentId) & t.institutionId.equals(institutionId)))
          .getSingleOrNull();
      await (_db.update(_db.teacherAssignments)
            ..where((t) => t.id.equals(assignmentId) & t.institutionId.equals(institutionId)))
          .write(
        TeacherAssignmentsCompanion(
          isActive: Value(isActive),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );
      if (existingAssign != null) {
        final decoupledProfile = await (_db.select(_db.teacherProfiles)
              ..where((t) => t.id.equals(existingAssign.teacherId) & t.userId.isNull()))
            .getSingleOrNull();
        await _db.enqueueOutboxChange(
          entityType: 'teacher_assignments',
          entityId: assignmentId,
          operation: 'upsert',
          institutionId: institutionId,
          supabasePayload: <String, dynamic>{
            'id': assignmentId,
            'institution_id': institutionId,
            if (decoupledProfile != null) ...<String, dynamic>{
              'teacher_id': null,
              'teacher_profile_id': decoupledProfile.id,
            } else
              'teacher_id': existingAssign.teacherId,
            'subject_id': existingAssign.subjectId,
            'academic_unit_id': existingAssign.academicUnitId,
            'academic_year_id': existingAssign.academicYearId,
            'term_id': existingAssign.termId,
            'is_active': isActive,
            'assignment_status': isActive ? 'active' : 'paused',
            'updated_at': now.toIso8601String(),
          },
          timestampUtc: now,
        );
      }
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

    // Resolve parent Grade ID (if academicUnitId is a Section) so Grade-level assignments
    // (e.g. Homeroom teacher assigned to Grade 1) are eligible for Grade 1's child Sections,
    // while sibling Section assignments NEVER cross-leak!
    final targetUnit = await (_db.select(_db.academicUnits)
          ..where((u) => u.id.equals(academicUnitId) & u.institutionId.equals(institutionId)))
        .getSingleOrNull();
    final acceptableUnitIds = <String>{
      academicUnitId,
      if (targetUnit?.parentId != null) targetUnit!.parentId!,
    };

    final assignments = await (_db.select(_db.teacherAssignments)
          ..where(
            (a) =>
                a.institutionId.equals(institutionId) &
                a.academicUnitId.isIn(acceptableUnitIds.toList()) &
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

    final targetUnit = await (_db.select(_db.academicUnits)
          ..where((u) => u.id.equals(academicUnitId) & u.institutionId.equals(institutionId)))
        .getSingleOrNull();
    final acceptableUnitIds = <String>{
      academicUnitId,
      if (targetUnit?.parentId != null) targetUnit!.parentId!,
    };

    final lookupTeacherId = activeProfile.userId ?? activeProfile.id;
    final assignments = await (_db.select(_db.teacherAssignments)
          ..where(
            (t) =>
                t.institutionId.equals(institutionId) &
                t.academicUnitId.isIn(acceptableUnitIds.toList()) &
                t.subjectId.equals(subjectId) &
                t.isActive.equals(true) &
                t.deletedAt.isNull() &
                (t.teacherId.equals(lookupTeacherId) | t.teacherId.equals(activeProfile.id)),
          )
          ..limit(1))
        .get();

    return assignments.isNotEmpty;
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

    final now = DateTime.now().toUtc();
    final dbScope = targetScope == 'institution'
        ? 'all'
        : (targetScope == 'academic_unit' ? 'class' : targetScope);
    final session = _activeSession;
    var serverConfirmed = false;
    final serverChargesByStudent = <String, Map<String, String>>{};

    // Online-first server-authoritative batch charge generation via Edge Function
    if (_gateway != null && session != null && session.hasCloudToken) {
      _bindSessionContext(session);
      try {
        final resp = await _gateway.workflows.invokeWorkflow(
          workflowName: 'fees-generate-batch-charges',
          payload: <String, dynamic>{
            'institution_id': institutionId,
            'academic_year_id': academicYearId,
            'category_id': categoryId,
            'batch_key': cleanBatchKey,
            'gross_amount': amount,
            'discount_amount': 0.0,
            'target_scope': dbScope,
            'target_academic_unit_id': targetAcademicUnitId,
            if (studentId != null) 'student_id': studentId,
            'due_date': dueDateIso,
            'description': notes ?? 'Tuition Charge',
          },
          accessToken: session.accessToken!,
        );
        final rawCharges = resp['created_charges'];
        if (rawCharges is List<dynamic>) {
          for (final item in rawCharges.whereType<Map<String, dynamic>>()) {
            final sId = item['student_id']?.toString();
            final cId = item['charge_id']?.toString();
            final aId = item['account_id']?.toString();
            if (sId != null && cId != null && aId != null) {
              serverChargesByStudent[sId] = <String, String>{
                'charge_id': cId,
                'account_id': aId,
              };
            }
          }
        }
        serverConfirmed = true;
      } catch (e) {
        if (!_isTransientNetworkError(e)) rethrow;
      }
    }

    var created = 0;
    var skipped = 0;

    await _db.transaction(() async {
      final catRow = await (_db.select(_db.feeCategories)
            ..where((c) => c.id.equals(categoryId) & c.institutionId.equals(institutionId)))
          .getSingleOrNull();
      final currencyCode = catRow?.currencyCode ?? 'YER';
      final syncState = serverConfirmed ? SyncStateValues.synced : SyncStateValues.pending;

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
        final double nextCharged;
        final double nextDiscounts;
        final double nextPaid;
        final double nextBalance;
        final bool nextExempted;
        final String nextStatus;

        final serverMatch = serverChargesByStudent[student.id];
        if (feeAccount == null) {
          accountId = serverMatch?['account_id'] ?? _uuid.v4();
          nextCharged = amount;
          nextDiscounts = 0.0;
          nextPaid = 0.0;
          nextBalance = amount;
          nextExempted = false;
          nextStatus = 'partial';
          await _db.into(_db.studentFeeAccounts).insertOnConflictUpdate(
                StudentFeeAccountsCompanion.insert(
                  id: accountId,
                  institutionId: institutionId,
                  studentId: student.id,
                  academicYearId: academicYearId,
                  currencyCode: Value(currencyCode),
                  totalCharged: Value(nextCharged),
                  balanceDue: Value(nextBalance),
                  accountStatus: Value(nextStatus),
                  createdAt: now,
                  updatedAt: now,
                  syncStatus: Value(syncState),
                ),
              );
        } else {
          accountId = feeAccount.id;
          nextCharged = feeAccount.totalCharged + amount;
          nextDiscounts = feeAccount.totalDiscounts;
          nextPaid = feeAccount.totalPaid;
          final rawBal = nextCharged - nextDiscounts - nextPaid;
          nextBalance = rawBal < 0 ? 0.0 : rawBal;
          nextExempted = feeAccount.isExempted;
          nextStatus = nextExempted ? 'exempted' : (nextBalance <= 0 ? 'clear' : 'partial');
          await (_db.update(_db.studentFeeAccounts)..where((a) => a.id.equals(accountId))).write(
            StudentFeeAccountsCompanion(
              totalCharged: Value(nextCharged),
              balanceDue: Value(nextBalance),
              accountStatus: Value(nextStatus),
              updatedAt: Value(now),
              syncStatus: Value(syncState),
            ),
          );
        }

        final chargeId = serverMatch?['charge_id'] ?? _uuid.v4();
        await _db.into(_db.studentFeeCharges).insertOnConflictUpdate(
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
                syncStatus: Value(syncState),
              ),
            );

        if (!serverConfirmed) {
          // Ensure parent `student_fee_accounts` row is queued BEFORE child `student_fee_charges`!
          await _db.enqueueOutboxChange(
            entityType: 'student_fee_accounts',
            entityId: accountId,
            operation: 'UPSERT',
            institutionId: institutionId,
            supabasePayload: <String, dynamic>{
              'id': accountId,
              'institution_id': institutionId,
              'student_id': student.id,
              'academic_year_id': academicYearId,
              'currency_code': currencyCode,
              'total_charged': nextCharged,
              'total_discounts': nextDiscounts,
              'total_paid': nextPaid,
              'balance_due': nextBalance,
              'account_status': nextStatus,
              'is_exempted': nextExempted,
              'updated_at': now.toIso8601String(),
            },
            timestampUtc: now,
          );
          await _db.enqueueOutboxChange(
            entityType: 'student_fee_charges',
            entityId: chargeId,
            operation: 'UPSERT',
            institutionId: institutionId,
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
              'updated_at': now.toIso8601String(),
            },
            timestampUtc: now,
          );
        }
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
    final payment = await (_db.select(_db.studentFeePayments)
          ..where((p) => p.id.equals(paymentId) & p.institutionId.equals(institutionId)))
        .getSingleOrNull();
    if (payment == null) {
      throw StateError('PAYMENT_NOT_FOUND: $paymentId');
    }
    if (payment.paymentStatus != 'verified') {
      throw StateError('ONLY_VERIFIED_PAYMENTS_CAN_BE_REVERSED: الحالة الحالية ${payment.paymentStatus}.');
    }

    final commandPayload = <String, dynamic>{
      'institution_id': institutionId,
      'payment_id': paymentId,
      'reason': cleanReason,
      'idempotency_key': 'reverse:$paymentId',
    };

    var serverConfirmed = false;
    final session = _activeSession;
    if (_gateway != null && session != null && session.hasCloudToken) {
      _bindSessionContext(session);
      try {
        await _gateway.workflows.invokeWorkflow(
          workflowName: 'tuition-reverse-payment',
          payload: commandPayload,
          accessToken: session.accessToken!,
        );
        serverConfirmed = true;
      } catch (e) {
        if (!_isTransientNetworkError(e)) rethrow;
      }
    }

    // When a cloud gateway is configured but we are offline / hit transient network error:
    // NEVER finalize `reversed` or alter balance before server confirmation!
    if (_hasCloudGateway && !serverConfirmed) {
      await _db.transaction(() async {
        await (_db.update(_db.studentFeePayments)..where((p) => p.id.equals(paymentId))).write(
          StudentFeePaymentsCompanion(
            paymentStatus: const Value('pending_server_reversal'),
            rejectionReason: Value(cleanReason),
            updatedAt: Value(now),
            syncStatus: const Value(SyncStateValues.pending),
          ),
        );
        await _db.enqueueServerCommand(
          functionName: 'tuition-reverse-payment',
          requestId: 'reverse:$paymentId',
          institutionId: institutionId,
          body: commandPayload,
          timestampUtc: now,
        );
      });
      return;
    }

    await _db.transaction(() async {
      // Mark payment reversed (NEVER delete verified payment!)
      await (_db.update(_db.studentFeePayments)..where((p) => p.id.equals(paymentId))).write(
        StudentFeePaymentsCompanion(
          paymentStatus: const Value('reversed'),
          rejectionReason: Value(cleanReason),
          updatedAt: Value(now),
          syncStatus: Value(serverConfirmed ? SyncStateValues.synced : SyncStateValues.pending),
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
            syncStatus: Value(serverConfirmed ? SyncStateValues.synced : SyncStateValues.pending),
          ),
        );
      }

      if (!serverConfirmed) {
        await _db.enqueueServerCommand(
          functionName: 'tuition-reverse-payment',
          requestId: 'reverse:$paymentId',
          institutionId: institutionId,
          body: commandPayload,
          timestampUtc: now,
        );
      }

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
          'server_confirmed': serverConfirmed,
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
    String? id,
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
    final rowId = id ?? _uuid.v4();
    final now = DateTime.now().toUtc();
    final cleanTitle = title.trim();

    await _db.transaction(() async {
      await _db.into(_db.questionGroups).insertOnConflictUpdate(
            QuestionGroupsCompanion.insert(
              id: rowId,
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
        entityId: rowId,
        operation: 'upsert',
        supabasePayload: <String, dynamic>{
          'id': rowId,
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
      id: rowId,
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
                  serverConfirmed: r.serverConfirmed,
                  totalMarks: r.totalMarks,
                  questionsSnapshotJson: r.questionsSnapshotJson,
                  snapshotHash: r.snapshotHash,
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
    final cleanCode = versionCode.trim().toUpperCase();
    final now = DateTime.now().toUtc();
    final encoded = jsonEncode(frozenQuestions);
    final hash = ExamVersionSnapshotEntity.computeSnapshotHash(frozenQuestions);
    final questionIds = frozenQuestions
        .map((q) => (q['id'] ?? q['source_question_id'] ?? '').toString().trim())
        .where((id) => id.isNotEmpty)
        .toList();

    // Reuse existing snapshot ID for (institutionId, examId, cleanCode) to prevent
    // duplicate version rows on re-lock or exam edit!
    final existingLocalSnap = await (_db.select(_db.examVersionSnapshots)
          ..where(
            (t) =>
                t.institutionId.equals(institutionId) &
                t.examId.equals(examId) &
                t.versionCode.equals(cleanCode),
          )
          ..limit(1))
        .get();

    var versionId = existingLocalSnap.isNotEmpty ? existingLocalSnap.first.id : _uuid.v4();
    var resolvedTotal = totalMarks;
    var serverConfirmed = false;
    final commandPayload = <String, dynamic>{
      'institution_id': institutionId,
      'exam_id': examId,
      'version_code': cleanCode,
      'question_ids': questionIds,
      'idempotency_key': 'exam-ver:$examId:$cleanCode',
    };

    final session = _activeSession;
    if (_gateway != null && session != null && session.hasCloudToken) {
      _bindSessionContext(session);
      try {
        final resp = await _gateway.workflows.invokeWorkflow(
          workflowName: 'exam-create-version',
          payload: commandPayload,
          accessToken: session.accessToken!,
        );
        final serverId = resp['exam_version_id']?.toString();
        if (serverId != null && serverId.isNotEmpty) {
          versionId = serverId;
        }
        final serverMarks = (resp['total_marks'] as num?)?.toDouble();
        if (serverMarks != null && serverMarks > 0) {
          resolvedTotal = serverMarks;
        }
        serverConfirmed = true;
      } catch (e) {
        if (!_isTransientNetworkError(e)) rethrow;
      }
    }

    // With a cloud gateway configured, NEVER present an unconfirmed offline version as locked!
    final effectiveLocked = _hasCloudGateway ? serverConfirmed : true;
    final syncState = serverConfirmed ? SyncStateValues.synced : SyncStateValues.pending;

    await _db.transaction(() async {
      // Remove any stale duplicate rows for this same (institutionId, examId, cleanCode) with a different id
      await (_db.delete(_db.examVersionSnapshots)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.examId.equals(examId) &
                  t.versionCode.equals(cleanCode) &
                  t.id.equals(versionId).not(),
            ))
          .go();
      await _db.into(_db.examVersionSnapshots).insertOnConflictUpdate(
            ExamVersionSnapshotsCompanion.insert(
              id: versionId,
              institutionId: institutionId,
              examId: examId,
              versionCode: cleanCode,
              isLocked: Value(effectiveLocked),
              serverConfirmed: Value(serverConfirmed),
              totalMarks: resolvedTotal,
              questionsSnapshotJson: encoded,
              snapshotHash: Value(hash),
              lockedAt: now,
              createdAt: now,
              syncStatus: Value(syncState),
            ),
          );
      if (!serverConfirmed) {
        await _db.enqueueServerCommand(
          functionName: 'exam-create-version',
          requestId: 'exam-ver:$examId:$cleanCode',
          institutionId: institutionId,
          body: <String, dynamic>{...commandPayload, 'local_snapshot_id': versionId},
          timestampUtc: now,
        );
      }
    });

    return ExamVersionSnapshotEntity(
      id: versionId,
      institutionId: institutionId,
      examId: examId,
      versionCode: cleanCode,
      isLocked: effectiveLocked,
      serverConfirmed: serverConfirmed,
      totalMarks: resolvedTotal,
      questionsSnapshotJson: encoded,
      snapshotHash: hash,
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
      final copy = List<Map<String, dynamic>>.generate(sourceQuestions.length, (qIdx) {
        final m = Map<String, dynamic>.from(sourceQuestions[qIdx]);
        // Stamp canonical Form-A question number BEFORE shuffling so multi-version analytics stay aligned!
        m['canonical_question_number'] =
            (m['canonical_question_number'] as num?)?.toInt() ??
            (m['question_number'] as num?)?.toInt() ??
            (qIdx + 1);
        return m;
      });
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

    // Clean up any leftover versions outside the requested 1..clampedCount range (e.g. C/D when reduced to A/B)
    final activeCodes = results.map((r) => r.versionCode).toList();
    await (_db.delete(_db.examVersionSnapshots)
          ..where(
            (t) =>
                t.institutionId.equals(institutionId) &
                t.examId.equals(examId) &
                t.versionCode.isNotIn(activeCodes),
          ))
        .go();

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
      serverConfirmed: row.serverConfirmed,
      totalMarks: row.totalMarks,
      questionsSnapshotJson: row.questionsSnapshotJson,
      snapshotHash: row.snapshotHash,
      lockedAt: row.lockedAt,
    );
  }

  @override
  Future<bool> verifyExamVersionSnapshotIntegrity(String snapshotId) async {
    final entity = await getExamVersionSnapshot(snapshotId);
    if (entity == null) return false;
    return entity.verifySnapshotIntegrity();
  }

  // --------------------------------------------------------------------------
  // 5. Results Separation (Review -> Approve -> Publish) — Server-Authoritative
  // --------------------------------------------------------------------------

  @override
  Future<void> approveExamSubmission({
    required String institutionId,
    required String submissionId,
    required String actorUserId,
    String? reason,
  }) async {
    final now = DateTime.now().toUtc();
    final sub = await (_db.select(_db.submissions)
          ..where((s) => s.id.equals(submissionId) & s.institutionId.equals(institutionId)))
        .getSingleOrNull();
    if (sub == null) throw StateError('SUBMISSION_NOT_FOUND: $submissionId');
    if (sub.requiresReview) {
      throw StateError(
        'REVIEW_REQUIRED_BEFORE_APPROVAL: لا يمكن اعتماد ورقة ما زالت تحتوي حالات غامضة تتطلب مراجعة بشرية.',
      );
    }

    final commandPayload = <String, dynamic>{
      'action': 'approve_sheet',
      'institution_id': institutionId,
      'sheet_id': submissionId,
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
      'idempotency_key': 'approve:$submissionId',
    };

    var serverConfirmed = false;
    final session = _activeSession;
    if (_gateway != null && session != null && session.hasCloudToken) {
      _bindSessionContext(session);
      try {
        await _gateway.workflows.invokeWorkflow(
          workflowName: 'results-approve-and-publish',
          payload: commandPayload,
          accessToken: session.accessToken!,
        );
        serverConfirmed = true;
      } catch (e) {
        if (!_isTransientNetworkError(e)) rethrow;
      }
    }

    final nextApprovalStatus =
        (_hasCloudGateway && !serverConfirmed) ? 'pending_server_approval' : 'approved';
    final syncState = serverConfirmed ? SyncStateValues.synced : SyncStateValues.pending;

    await _db.transaction(() async {
      await (_db.update(_db.submissions)..where((s) => s.id.equals(submissionId))).write(
        SubmissionsCompanion(
          approvalStatus: Value(nextApprovalStatus),
          updatedAt: Value(now),
          syncStatus: Value(syncState),
        ),
      );

      if (!serverConfirmed) {
        await _db.enqueueServerCommand(
          functionName: 'results-approve-and-publish',
          requestId: 'approve:$submissionId',
          institutionId: institutionId,
          body: commandPayload,
          timestampUtc: now,
        );
      }

      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: actorUserId,
        actorRole: 'results_approver',
        action: serverConfirmed ? 'SUBMISSION_APPROVED' : 'SUBMISSION_APPROVAL_QUEUED',
        entityType: 'submissions',
        entityId: submissionId,
        reason: reason,
        metadata: <String, dynamic>{
          'exam_id': sub.examId,
          'student_id': sub.studentId,
          'final_score': sub.finalScore,
          'approval_status': nextApprovalStatus,
          'server_confirmed': serverConfirmed,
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

    final commandPayload = <String, dynamic>{
      'action': 'publish_exam',
      'institution_id': institutionId,
      'exam_id': examId,
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
      'idempotency_key': 'publish:$examId',
    };

    var serverConfirmed = false;
    final session = _activeSession;
    if (_gateway != null && session != null && session.hasCloudToken) {
      _bindSessionContext(session);
      try {
        await _gateway.workflows.invokeWorkflow(
          workflowName: 'results-approve-and-publish',
          payload: commandPayload,
          accessToken: session.accessToken!,
        );
        serverConfirmed = true;
      } catch (e) {
        if (!_isTransientNetworkError(e)) rethrow;
      }
    }

    final nextExamStatus =
        (_hasCloudGateway && !serverConfirmed) ? 'pending_server_publish' : 'published';
    final syncState = serverConfirmed ? SyncStateValues.synced : SyncStateValues.pending;

    await _db.transaction(() async {
      await (_db.update(_db.exams)
            ..where((e) => e.id.equals(examId) & e.institutionId.equals(institutionId)))
          .write(
        ExamsCompanion(
          status: Value(nextExamStatus),
          updatedAt: Value(now),
          syncStatus: Value(syncState),
        ),
      );

      if (!serverConfirmed) {
        await _db.enqueueServerCommand(
          functionName: 'results-approve-and-publish',
          requestId: 'publish:$examId',
          institutionId: institutionId,
          body: commandPayload,
          timestampUtc: now,
        );
      }

      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: actorUserId,
        actorRole: 'results_approver',
        action: serverConfirmed ? 'EXAM_RESULTS_PUBLISHED' : 'EXAM_RESULTS_PUBLISH_QUEUED',
        entityType: 'exams',
        entityId: examId,
        reason: reason,
        metadata: <String, dynamic>{
          'status': nextExamStatus,
          'server_confirmed': serverConfirmed,
        },
      );
    });
  }

  // --------------------------------------------------------------------------
  // 6. Smart Cohesiveness Workflows (Auto-Account, Bulk Import, Rollover, Quick Setup)
  // --------------------------------------------------------------------------

  String _generateDefaultPin(String _) {
    final rng = Random.secure();
    final numVal = 100000 + rng.nextInt(900000);
    return '$numVal';
  }

  @override
  Future<ProvisionedTeacherResult> createTeacherProfileWithAutoAccount({
    required String institutionId,
    required String fullName,
    String? employeeCode,
    String? specialization,
    String? phone,
    String? email,
    bool autoCreateAccount = true,
    String? initialPin,
    String? actorUserId,
  }) async {
    final cleanName = fullName.trim();
    if (cleanName.length < 2) {
      throw ArgumentError('اسم المعلم يجب أن يتكون من حرفين على الأقل.');
    }
    final cleanEmp = employeeCode?.trim();
    final cleanEmail = email?.trim().toLowerCase();
    final cleanPhone = phone?.trim();
    final now = DateTime.now().toUtc();
    final profileId = _uuid.v4();

    return _db.transaction(() async {
      // Duplicate employee number or email check inside institution
      if (cleanEmp != null && cleanEmp.isNotEmpty) {
        final dupEmp = await (_db.select(_db.teacherProfiles)
              ..where(
                (t) =>
                    t.institutionId.equals(institutionId) &
                    t.employeeCode.equals(cleanEmp) &
                    t.deletedAt.isNull(),
              ))
            .getSingleOrNull();
        if (dupEmp != null) {
          throw StateError('الرقم الوظيفي "$cleanEmp" مسجل مسبقاً لمعلم آخر.');
        }
      }
      if (cleanEmail != null && cleanEmail.isNotEmpty) {
        final dupEmail = await (_db.select(_db.teacherProfiles)
              ..where(
                (t) =>
                    t.institutionId.equals(institutionId) &
                    t.email.equals(cleanEmail) &
                    t.deletedAt.isNull(),
              ))
            .getSingleOrNull();
        if (dupEmail != null) {
          throw StateError('البريد الإلكتروني "$cleanEmail" مسجل مسبقاً لمعلم آخر.');
        }
      }

      String? linkedUserId;
      String? loginId;
      String? resolvedPin;
      var accountCreated = false;

      if (autoCreateAccount) {
        final digitsOnly = (cleanPhone ?? '').replaceAll(RegExp(r'\D'), '');
        if (cleanEmail != null && cleanEmail.isNotEmpty) {
          loginId = cleanEmail;
        } else if (cleanEmp != null && cleanEmp.isNotEmpty) {
          loginId = cleanEmp.toLowerCase();
        } else if (digitsOnly.length >= 7) {
          loginId = digitsOnly;
        } else {
          loginId = 't_${profileId.substring(0, 8)}@seas.local';
        }

        // Reuse existing user account if login already exists in this institution; otherwise auto-create!
        final existingUser = await (_db.select(_db.appUsers)
              ..where(
                (u) =>
                    u.institutionId.equals(institutionId) &
                    u.emailOrUsername.equals(loginId!) &
                    u.deletedAt.isNull(),
              ))
            .getSingleOrNull();

        if (existingUser != null) {
          linkedUserId = existingUser.id;
        } else {
          linkedUserId = _uuid.v4();
          resolvedPin = (initialPin != null && initialPin.trim().length >= 4)
              ? initialPin.trim()
              : _generateDefaultPin('$cleanName:$loginId');
          final perms = UserPermissions.defaultsForRole(AppRole.teacher);

          await _db.into(_db.appUsers).insert(
                AppUsersCompanion.insert(
                  id: linkedUserId,
                  institutionId: institutionId,
                  fullName: cleanName,
                  emailOrUsername: loginId,
                  phone: Value(cleanPhone == null || cleanPhone.isEmpty ? null : cleanPhone),
                  role: const Value('teacher'),
                  permissionsJson: Value(perms.toJsonString()),
                  localPinHash: Value(PasswordKdf.hashSecret(resolvedPin)),
                  isActive: const Value(true),
                  createdAt: now,
                  updatedAt: now,
                  syncStatus: const Value(SyncStateValues.pending),
                ),
              );

          final membershipId = _uuid.v4();
          final instRow = await (_db.select(_db.institutions)
                ..where((i) => i.id.equals(institutionId)))
              .getSingleOrNull();
          await _db.into(_db.institutionMemberships).insert(
                InstitutionMembershipsCompanion.insert(
                  id: membershipId,
                  userId: linkedUserId,
                  institutionId: institutionId,
                  institutionCode: Value(instRow?.code ?? 'seas'),
                  institutionName: Value(instRow?.name ?? 'SEAS OMR'),
                  membershipStatus: const Value('active'),
                  isDefault: const Value(true),
                  joinedAt: now,
                  createdAt: now,
                  updatedAt: now,
                  syncStatus: const Value(SyncStateValues.pending),
                ),
              );
          accountCreated = true;
        }
      }

      await _db.into(_db.teacherProfiles).insert(
            TeacherProfilesCompanion.insert(
              id: profileId,
              institutionId: institutionId,
              userId: Value(linkedUserId),
              employeeCode: Value(cleanEmp == null || cleanEmp.isEmpty ? null : cleanEmp),
              fullName: cleanName,
              specialization: Value(
                specialization == null || specialization.trim().isEmpty ? null : specialization.trim(),
              ),
              phone: Value(cleanPhone == null || cleanPhone.isEmpty ? null : cleanPhone),
              email: Value(cleanEmail == null || cleanEmail.isEmpty ? null : cleanEmail),
              employmentStatus: const Value('active'),
              createdAt: now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      // Note: Do NOT push a brand-new local-only `appUsers` UUID into cloud `teacher_profiles.user_id`
      // until provisioned in Supabase `auth.users` (avoids PostgreSQL FK 23503 dead-letter!).
      await _db.enqueueOutboxChange(
        entityType: 'teacher_profiles',
        entityId: profileId,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': profileId,
          'institution_id': institutionId,
          if (linkedUserId != null && !accountCreated) 'user_id': linkedUserId,
          'employee_number': cleanEmp == null || cleanEmp.isEmpty ? null : cleanEmp,
          'full_name': cleanName,
          'specialization':
              specialization == null || specialization.trim().isEmpty ? null : specialization.trim(),
          'phone': cleanPhone == null || cleanPhone.isEmpty ? null : cleanPhone,
          'email': cleanEmail == null || cleanEmail.isEmpty ? null : cleanEmail,
          'employment_status': 'active',
          'updated_at': now.toIso8601String(),
        },
      );

      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: actorUserId,
        actorRole: 'institution_admin',
        action: accountCreated ? 'TEACHER_PROFILE_AND_ACCOUNT_AUTO_CREATED' : 'TEACHER_PROFILE_CREATED',
        entityType: 'teacher_profiles',
        entityId: profileId,
        metadata: <String, dynamic>{
          'full_name': cleanName,
          'employee_code': cleanEmp,
          'account_created': accountCreated,
          'linked_user_id': linkedUserId,
        },
      );

      return ProvisionedTeacherResult(
        profile: TeacherProfileEntity(
          id: profileId,
          institutionId: institutionId,
          userId: linkedUserId,
          employeeCode: cleanEmp == null || cleanEmp.isEmpty ? null : cleanEmp,
          fullName: cleanName,
          specialization:
              specialization == null || specialization.trim().isEmpty ? null : specialization.trim(),
          phone: cleanPhone == null || cleanPhone.isEmpty ? null : cleanPhone,
          email: cleanEmail == null || cleanEmail.isEmpty ? null : cleanEmail,
          employmentStatus: 'active',
        ),
        accountCreated: accountCreated,
        loginIdentifier: loginId,
        initialPin: resolvedPin,
      );
    });
  }

  @override
  Future<TeacherBulkImportResult> importTeachersBulk({
    required String institutionId,
    required List<Map<String, String?>> rows,
    bool autoCreateAccounts = true,
    String? defaultPin,
    String? actorUserId,
  }) async {
    var createdProfiles = 0;
    var createdAccounts = 0;
    var skipped = 0;
    final provisioned = <ProvisionedTeacherResult>[];

    for (final row in rows) {
      final name = (row['full_name'] ?? '').trim();
      if (name.length < 2) {
        skipped++;
        continue;
      }
      try {
        final res = await createTeacherProfileWithAutoAccount(
          institutionId: institutionId,
          fullName: name,
          employeeCode: row['employee_code'],
          specialization: row['specialization'],
          phone: row['phone'],
          email: row['email'],
          autoCreateAccount: autoCreateAccounts,
          initialPin: defaultPin,
          actorUserId: actorUserId,
        );
        createdProfiles++;
        if (res.accountCreated) createdAccounts++;
        provisioned.add(res);
      } catch (_) {
        skipped++;
      }
    }

    return TeacherBulkImportResult(
      createdProfilesCount: createdProfiles,
      createdAccountsCount: createdAccounts,
      skippedCount: skipped,
      provisioned: provisioned,
    );
  }

  @override
  Future<AcademicRolloverSummary> executeAcademicYearRollover({
    required String institutionId,
    required String sourceAcademicYearId,
    required String newYearName,
    required String newStartDateIso,
    required String newEndDateIso,
    Map<String, String>? customPromotionMap,
    Set<String> retainedStudentIds = const <String>{},
    bool copyBellSchedule = true,
    bool copyTeacherAssignments = true,
    required String actorUserId,
  }) async {
    final cleanName = newYearName.trim();
    if (cleanName.isEmpty) {
      throw ArgumentError('يجب إدخال اسم العام الدراسي الجديد.');
    }
    final now = DateTime.now().toUtc();
    final newYearId = _uuid.v4();

    return _db.transaction(() async {
      // 1. Deactivate old current year(s) and create the new current Academic Year + 2 default Terms
      await (_db.update(_db.academicYears)
            ..where((y) => y.institutionId.equals(institutionId) & y.isCurrent.equals(true)))
          .write(
        AcademicYearsCompanion(
          isCurrent: const Value(false),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      await _db.into(_db.academicYears).insert(
            AcademicYearsCompanion.insert(
              id: newYearId,
              institutionId: institutionId,
              name: cleanName,
              startDateIso: newStartDateIso.trim(),
              endDateIso: newEndDateIso.trim(),
              isCurrent: const Value(true),
              createdAt: now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
      await _db.enqueueOutboxChange(
        entityType: 'academic_years',
        entityId: newYearId,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': newYearId,
          'institution_id': institutionId,
          'name': cleanName,
          'start_date': newStartDateIso.trim(),
          'end_date': newEndDateIso.trim(),
          'is_current': true,
          'updated_at': now.toIso8601String(),
        },
      );

      for (final termSpec in const <(int, String, bool)>[(1, 'الفصل الدراسي الأول', true), (2, 'الفصل الدراسي الثاني', false)]) {
        final tId = _uuid.v4();
        await _db.into(_db.academicTerms).insert(
              AcademicTermsCompanion.insert(
                id: tId,
                institutionId: institutionId,
                academicYearId: newYearId,
                name: termSpec.$2,
                termOrder: Value(termSpec.$1),
                isCurrent: Value(termSpec.$3),
                createdAt: now,
                updatedAt: now,
                syncStatus: const Value(SyncStateValues.pending),
              ),
            );
        await _db.enqueueOutboxChange(
          entityType: 'terms',
          entityId: tId,
          operation: 'UPSERT',
          institutionId: institutionId,
          timestampUtc: now,
          supabasePayload: <String, dynamic>{
            'id': tId,
            'institution_id': institutionId,
            'academic_year_id': newYearId,
            'name': termSpec.$2,
            'term_order': termSpec.$1,
            'is_current': termSpec.$3,
            'updated_at': now.toIso8601String(),
          },
        );
      }

      // 2. Clone Academic Units (topological parent-first order preserving full hierarchy)
      final sourceUnits = await (_db.select(_db.academicUnits)
            ..where(
              (u) =>
                  u.institutionId.equals(institutionId) &
                  (u.academicYearId.equals(sourceAcademicYearId) | u.academicYearId.isNull()) &
                  u.deletedAt.isNull(),
            )
            ..orderBy([(u) => OrderingTerm.asc(u.displayOrder), (u) => OrderingTerm.asc(u.name)]))
          .get();

      final oldToNewUnit = <String, String>{};
      final newUnitNameById = <String, String>{};
      final remaining = List<AcademicUnitRow>.from(sourceUnits);
      var guard = 0;
      while (remaining.isNotEmpty && guard < 10) {
        guard++;
        final nextRound = <AcademicUnitRow>[];
        for (final u in remaining) {
          final hasUnmappedParent =
              u.parentId != null && sourceUnits.any((p) => p.id == u.parentId) && !oldToNewUnit.containsKey(u.parentId);
          if (hasUnmappedParent) {
            nextRound.add(u);
            continue;
          }
          final newUnitId = _uuid.v4();
          final mappedParentId = u.parentId == null ? null : oldToNewUnit[u.parentId];
          oldToNewUnit[u.id] = newUnitId;
          newUnitNameById[newUnitId] = u.name;

          await _db.into(_db.academicUnits).insert(
                AcademicUnitsCompanion.insert(
                  id: newUnitId,
                  institutionId: institutionId,
                  academicYearId: Value(newYearId),
                  parentId: Value(mappedParentId),
                  code: Value(u.code),
                  name: u.name,
                  unitLevel: Value(u.unitLevel),
                  displayOrder: Value(u.displayOrder),
                  createdAt: now,
                  updatedAt: now,
                  syncStatus: const Value(SyncStateValues.pending),
                ),
              );
          await _db.enqueueOutboxChange(
            entityType: 'academic_units',
            entityId: newUnitId,
            operation: 'UPSERT',
            institutionId: institutionId,
            timestampUtc: now,
            supabasePayload: <String, dynamic>{
              'id': newUnitId,
              'institution_id': institutionId,
              'academic_year_id': newYearId,
              'parent_id': mappedParentId,
              'code': u.code,
              'name': u.name,
              'unit_level': u.unitLevel,
              'display_order': u.displayOrder,
              'updated_at': now.toIso8601String(),
            },
          );
        }
        if (nextRound.length == remaining.length) break;
        remaining
          ..clear()
          ..addAll(nextRound);
      }

      // 3. Build Smart Automatic Grade Progression Map (if customPromotionMap not explicitly provided)
      final effectiveMap = <String, String>{...?customPromotionMap};
      if (effectiveMap.isEmpty && sourceUnits.isNotEmpty) {
        // Identify leaf classes/sections sorted by displayOrder
        final parentIds = sourceUnits.map((u) => u.parentId).whereType<String>().toSet();
        final leaves = sourceUnits.where((u) => !parentIds.contains(u.id)).toList()
          ..sort((a, b) => a.displayOrder != b.displayOrder
              ? a.displayOrder.compareTo(b.displayOrder)
              : a.name.compareTo(b.name));

        // Group leaf units by class-parent or promote linearly by displayOrder
        final classesOnly = sourceUnits.where((u) => u.unitLevel == 'class').toList()
          ..sort((a, b) => a.displayOrder.compareTo(b.displayOrder));
        if (classesOnly.length >= 2) {
          for (var i = 0; i < classesOnly.length; i++) {
            final curClass = classesOnly[i];
            final nextClass = (i + 1 < classesOnly.length) ? classesOnly[i + 1] : null;
            // Always map the class unit itself so students enrolled directly on a class also promote/graduate cleanly.
            effectiveMap[curClass.id] = nextClass?.id ?? 'GRADUATE';
            final curSections = sourceUnits.where((u) => u.parentId == curClass.id).toList()
              ..sort((a, b) => a.displayOrder.compareTo(b.displayOrder));
            if (curSections.isEmpty) {
              continue;
            } else if (nextClass == null) {
              for (final sec in curSections) {
                effectiveMap[sec.id] = 'GRADUATE';
              }
            } else {
              final nextSections = sourceUnits.where((u) => u.parentId == nextClass.id).toList()
                ..sort((a, b) => a.displayOrder.compareTo(b.displayOrder));
              for (var sIdx = 0; sIdx < curSections.length; sIdx++) {
                final targetSec = nextSections.isEmpty
                    ? nextClass.id
                    : nextSections[min(sIdx, nextSections.length - 1)].id;
                effectiveMap[curSections[sIdx].id] = targetSec;
              }
            }
          }
        } else {
          for (var i = 0; i < leaves.length; i++) {
            effectiveMap[leaves[i].id] = (i + 1 < leaves.length) ? leaves[i + 1].id : 'GRADUATE';
          }
        }
      }

      // 4. Automatically Promote Active Students (ZERO re-entry — preserves ID, guardians, history!)
      final activeStudents = await (_db.select(_db.students)
            ..where(
              (s) =>
                  s.institutionId.equals(institutionId) &
                  s.enrollmentStatus.equals('active') &
                  s.deletedAt.isNull(),
            ))
          .get();

      var promoted = 0;
      var graduated = 0;
      var retained = 0;

      for (final st in activeStudents) {
        final curUnit = st.academicUnitId;
        if (curUnit == null) continue;

        final isRetained = retainedStudentIds.contains(st.id) || effectiveMap[curUnit] == 'RETAIN';
        final targetRule = isRetained ? curUnit : (effectiveMap[curUnit] ?? curUnit);

        if (targetRule == 'GRADUATE') {
          await (_db.update(_db.students)..where((t) => t.id.equals(st.id))).write(
            StudentsCompanion(
              enrollmentStatus: const Value('graduated'),
              updatedAt: Value(now),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
          await _db.enqueueOutboxChange(
            entityType: 'students',
            entityId: st.id,
            operation: 'UPSERT',
            institutionId: institutionId,
            timestampUtc: now,
            supabasePayload: <String, dynamic>{
              'id': st.id,
              'institution_id': institutionId,
              'academic_number': st.academicNumber,
              'full_name': st.fullName,
              'academic_unit_id': st.academicUnitId,
              'class_section': st.classSection,
              'enrollment_status': 'graduated',
              'updated_at': now.toIso8601String(),
            },
          );
          graduated++;
        } else {
          final targetNewUnitId = oldToNewUnit[targetRule] ?? targetRule;
          final targetName = newUnitNameById[targetNewUnitId] ?? st.classSection;
          await (_db.update(_db.students)..where((t) => t.id.equals(st.id))).write(
            StudentsCompanion(
              academicUnitId: Value(targetNewUnitId),
              classSection: Value(targetName),
              updatedAt: Value(now),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
          await _db.enqueueOutboxChange(
            entityType: 'students',
            entityId: st.id,
            operation: 'UPSERT',
            institutionId: institutionId,
            timestampUtc: now,
            supabasePayload: <String, dynamic>{
              'id': st.id,
              'institution_id': institutionId,
              'academic_number': st.academicNumber,
              'full_name': st.fullName,
              'academic_unit_id': targetNewUnitId,
              'class_section': targetName,
              'enrollment_status': 'active',
              'updated_at': now.toIso8601String(),
            },
          );
          if (isRetained) {
            retained++;
          } else {
            promoted++;
          }
        }
      }

      // 5. Clone Bell Schedule (optional)
      var clonedBells = 0;
      if (copyBellSchedule) {
        final oldBells = await (_db.select(_db.timetableBellSchedules)
              ..where(
                (b) =>
                    b.institutionId.equals(institutionId) &
                    b.academicYearId.equals(sourceAcademicYearId) &
                    b.deletedAt.isNull(),
              ))
            .get();
        for (final b in oldBells) {
          final nbId = _uuid.v4();
          await _db.into(_db.timetableBellSchedules).insert(
                TimetableBellSchedulesCompanion.insert(
                  id: nbId,
                  institutionId: institutionId,
                  academicYearId: newYearId,
                  periodNumber: b.periodNumber,
                  label: b.label,
                  startTime: b.startTime,
                  endTime: b.endTime,
                  isBreak: Value(b.isBreak),
                  createdAt: now,
                  updatedAt: now,
                  syncStatus: const Value(SyncStateValues.pending),
                ),
              );
          clonedBells++;
        }
      }

      // 6. Clone Active Teacher Assignments (optional)
      var clonedAssignments = 0;
      if (copyTeacherAssignments) {
        final oldAssigns = await (_db.select(_db.teacherAssignments)
              ..where(
                (a) =>
                    a.institutionId.equals(institutionId) &
                    a.academicYearId.equals(sourceAcademicYearId) &
                    a.isActive.equals(true) &
                    a.deletedAt.isNull(),
              ))
            .get();
        for (final a in oldAssigns) {
          final mappedUnit = oldToNewUnit[a.academicUnitId];
          if (mappedUnit == null) continue;
          final naId = _uuid.v4();
          await _db.into(_db.teacherAssignments).insert(
                TeacherAssignmentsCompanion.insert(
                  id: naId,
                  institutionId: institutionId,
                  teacherId: a.teacherId,
                  subjectId: a.subjectId,
                  academicUnitId: mappedUnit,
                  academicYearId: newYearId,
                  isActive: const Value(true),
                  createdAt: now,
                  updatedAt: now,
                  syncStatus: const Value(SyncStateValues.pending),
                ),
              );
          await _db.enqueueOutboxChange(
            entityType: 'teacher_assignments',
            entityId: naId,
            operation: 'UPSERT',
            institutionId: institutionId,
            timestampUtc: now,
            supabasePayload: <String, dynamic>{
              'id': naId,
              'institution_id': institutionId,
              'teacher_id': a.teacherId,
              'subject_id': a.subjectId,
              'academic_unit_id': mappedUnit,
              'academic_year_id': newYearId,
              'is_active': true,
              'updated_at': now.toIso8601String(),
            },
          );
          clonedAssignments++;
        }
      }

      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: actorUserId,
        actorRole: 'institution_admin',
        action: 'ACADEMIC_YEAR_ROLLOVER_COMPLETED',
        entityType: 'academic_years',
        entityId: newYearId,
        metadata: <String, dynamic>{
          'source_year_id': sourceAcademicYearId,
          'new_year_name': cleanName,
          'cloned_units': oldToNewUnit.length,
          'promoted_students': promoted,
          'graduated_students': graduated,
          'retained_students': retained,
          'cloned_assignments': clonedAssignments,
        },
      );

      return AcademicRolloverSummary(
        newYearId: newYearId,
        newYearName: cleanName,
        clonedUnitsCount: oldToNewUnit.length,
        promotedStudentsCount: promoted,
        graduatedStudentsCount: graduated,
        retainedStudentsCount: retained,
        clonedAssignmentsCount: clonedAssignments,
        clonedBellsCount: clonedBells,
      );
    });
  }

  @override
  Future<QuickSchoolTemplateResult> seedQuickSchoolTemplate({
    required String institutionId,
    required String templateType,
    required String academicYearName,
    String startDateIso = '2026-09-01',
    String endDateIso = '2027-06-30',
  }) async {
    final now = DateTime.now().toUtc();
    var unitsCreated = 0;
    var subjectsCreated = 0;
    var bellsCreated = 0;

    final yearId = await _db.transaction(() async {
      final existingYears = await (_db.select(_db.academicYears)
            ..where((y) => y.institutionId.equals(institutionId) & y.deletedAt.isNull()))
          .get();
      String activeYearId;
      if (existingYears.isNotEmpty) {
        final cur = existingYears.where((y) => y.isCurrent);
        activeYearId = cur.isNotEmpty ? cur.first.id : existingYears.first.id;
      } else {
        activeYearId = _uuid.v4();
        await _db.into(_db.academicYears).insert(
              AcademicYearsCompanion.insert(
                id: activeYearId,
                institutionId: institutionId,
                name: academicYearName.trim(),
                startDateIso: startDateIso,
                endDateIso: endDateIso,
                isCurrent: const Value(true),
                createdAt: now,
                updatedAt: now,
                syncStatus: const Value(SyncStateValues.pending),
              ),
            );
        await _db.enqueueOutboxChange(
          entityType: 'academic_years',
          entityId: activeYearId,
          operation: 'UPSERT',
          institutionId: institutionId,
          timestampUtc: now,
          supabasePayload: <String, dynamic>{
            'id': activeYearId,
            'institution_id': institutionId,
            'name': academicYearName.trim(),
            'start_date': startDateIso,
            'end_date': endDateIso,
            'is_current': true,
            'updated_at': now.toIso8601String(),
          },
        );
        for (final t in const <(int, String, bool)>[(1, 'الفصل الدراسي الأول', true), (2, 'الفصل الدراسي الثاني', false)]) {
          final tid = _uuid.v4();
          await _db.into(_db.academicTerms).insert(
                AcademicTermsCompanion.insert(
                  id: tid,
                  institutionId: institutionId,
                  academicYearId: activeYearId,
                  name: t.$2,
                  termOrder: Value(t.$1),
                  isCurrent: Value(t.$3),
                  createdAt: now,
                  updatedAt: now,
                  syncStatus: const Value(SyncStateValues.pending),
                ),
              );
          await _db.enqueueOutboxChange(
            entityType: 'terms',
            entityId: tid,
            operation: 'UPSERT',
            institutionId: institutionId,
            timestampUtc: now,
            supabasePayload: <String, dynamic>{
              'id': tid,
              'institution_id': institutionId,
              'academic_year_id': activeYearId,
              'name': t.$2,
              'term_order': t.$1,
              'is_current': t.$3,
              'updated_at': now.toIso8601String(),
            },
          );
        }
      }

      // Hierarchical multi-stage school blueprints:
      // Stage -> Grades (class) -> Sections (أ، ب) + Stage-specific Subjects.
      final stagePlans = switch (templateType) {
        'primary_1_6' => const <(String, String, List<String>, List<(String, String, String)>)>[
            (
              'STG-PRI',
              'المرحلة الابتدائية',
              ['الصف الأول الابتدائي', 'الصف الثاني الابتدائي', 'الصف الثالث الابتدائي', 'الصف الرابع الابتدائي', 'الصف الخامس الابتدائي', 'الصف السادس الابتدائي'],
              [
                ('PRI-QRN', 'القرآن الكريم والتربية الإسلامية', 'Islamic Studies'),
                ('PRI-ARB', 'اللغة العربية', 'Arabic Language'),
                ('PRI-MTH', 'الرياضيات', 'Mathematics'),
                ('PRI-SCI', 'العلوم', 'Science'),
                ('PRI-ENG', 'اللغة الإنجليزية', 'English Language'),
                ('PRI-SOC', 'الاجتماعيات', 'Social Studies'),
              ],
            ),
          ],
        'preparatory_7_9' => const <(String, String, List<String>, List<(String, String, String)>)>[
            (
              'STG-PREP',
              'المرحلة الإعدادية',
              ['الأول الإعدادي (السابع)', 'الثاني الإعدادي (الثامن)', 'الثالث الإعدادي (التاسع)'],
              [
                ('PRP-QRN', 'القرآن الكريم والتربية الإسلامية', 'Islamic Studies'),
                ('PRP-ARB', 'اللغة العربية', 'Arabic Language'),
                ('PRP-MTH', 'الرياضيات', 'Mathematics'),
                ('PRP-SCI', 'العلوم', 'Science'),
                ('PRP-ENG', 'اللغة الإنجليزية', 'English Language'),
                ('PRP-SOC', 'الاجتماعيات', 'Social Studies'),
                ('PRP-ICT', 'الحاسوب', 'Computer Science'),
              ],
            ),
          ],
        'secondary_10_12' => const <(String, String, List<String>, List<(String, String, String)>)>[
            (
              'STG-SEC',
              'المرحلة الثانوية',
              ['الأول الثانوي', 'الثاني الثانوي', 'الثالث الثانوي'],
              [
                ('SEC-QRN', 'القرآن الكريم والتربية الإسلامية', 'Islamic Studies'),
                ('SEC-ARB', 'اللغة العربية', 'Arabic Language'),
                ('SEC-ENG', 'اللغة الإنجليزية', 'English Language'),
                ('SEC-MTH', 'الرياضيات', 'Mathematics'),
                ('SEC-PHY', 'الفيزياء', 'Physics'),
                ('SEC-CHM', 'الكيمياء', 'Chemistry'),
                ('SEC-BIO', 'الأحياء', 'Biology'),
              ],
            ),
          ],
        'basic_1_9' => const <(String, String, List<String>, List<(String, String, String)>)>[
            (
              'STG-PRI',
              'المرحلة الابتدائية',
              ['الصف الأول الابتدائي', 'الصف الثاني الابتدائي', 'الصف الثالث الابتدائي', 'الصف الرابع الابتدائي', 'الصف الخامس الابتدائي', 'الصف السادس الابتدائي'],
              [
                ('PRI-QRN', 'القرآن الكريم والتربية الإسلامية', 'Islamic Studies'),
                ('PRI-ARB', 'اللغة العربية', 'Arabic Language'),
                ('PRI-MTH', 'الرياضيات', 'Mathematics'),
                ('PRI-SCI', 'العلوم', 'Science'),
                ('PRI-ENG', 'اللغة الإنجليزية', 'English Language'),
                ('PRI-SOC', 'الاجتماعيات', 'Social Studies'),
              ],
            ),
            (
              'STG-PREP',
              'المرحلة الإعدادية',
              ['الأول الإعدادي (السابع)', 'الثاني الإعدادي (الثامن)', 'الثالث الإعدادي (التاسع)'],
              [
                ('PRP-QRN', 'القرآن الكريم والتربية الإسلامية', 'Islamic Studies'),
                ('PRP-ARB', 'اللغة العربية', 'Arabic Language'),
                ('PRP-MTH', 'الرياضيات', 'Mathematics'),
                ('PRP-SCI', 'العلوم', 'Science'),
                ('PRP-ENG', 'اللغة الإنجليزية', 'English Language'),
                ('PRP-SOC', 'الاجتماعيات', 'Social Studies'),
              ],
            ),
          ],
        'institute_levels' => const <(String, String, List<String>, List<(String, String, String)>)>[
            (
              'STG-INST',
              'المستويات التدريبية',
              ['المستوى الأول', 'المستوى الثاني', 'المستوى الثالث', 'المستوى الرابع'],
              [
                ('INS-ENG', 'اللغة الإنجليزية', 'English Language'),
                ('INS-ICT', 'مهارات الحاسوب', 'Computer Skills'),
                ('INS-MGT', 'الإدارة والمحاسبة', 'Management & Accounting'),
              ],
            ),
          ],
        _ => const <(String, String, List<String>, List<(String, String, String)>)>[
            // Full 3-Stage K-12 School (ابتدائي 1-6 + إعدادي 7-9 + ثانوي 10-12)
            (
              'STG-PRI',
              'المرحلة الابتدائية',
              ['الصف الأول الابتدائي', 'الصف الثاني الابتدائي', 'الصف الثالث الابتدائي', 'الصف الرابع الابتدائي', 'الصف الخامس الابتدائي', 'الصف السادس الابتدائي'],
              [
                ('PRI-QRN', 'القرآن الكريم والتربية الإسلامية', 'Islamic Studies'),
                ('PRI-ARB', 'اللغة العربية', 'Arabic Language'),
                ('PRI-MTH', 'الرياضيات', 'Mathematics'),
                ('PRI-SCI', 'العلوم', 'Science'),
                ('PRI-ENG', 'اللغة الإنجليزية', 'English Language'),
                ('PRI-SOC', 'الاجتماعيات', 'Social Studies'),
              ],
            ),
            (
              'STG-PREP',
              'المرحلة الإعدادية',
              ['الأول الإعدادي (السابع)', 'الثاني الإعدادي (الثامن)', 'الثالث الإعدادي (التاسع)'],
              [
                ('PRP-QRN', 'القرآن الكريم والتربية الإسلامية', 'Islamic Studies'),
                ('PRP-ARB', 'اللغة العربية', 'Arabic Language'),
                ('PRP-MTH', 'الرياضيات', 'Mathematics'),
                ('PRP-SCI', 'العلوم', 'Science'),
                ('PRP-ENG', 'اللغة الإنجليزية', 'English Language'),
                ('PRP-SOC', 'الاجتماعيات', 'Social Studies'),
              ],
            ),
            (
              'STG-SEC',
              'المرحلة الثانوية',
              ['الأول الثانوي', 'الثاني الثانوي', 'الثالث الثانوي'],
              [
                ('SEC-QRN', 'القرآن الكريم والتربية الإسلامية', 'Islamic Studies'),
                ('SEC-ARB', 'اللغة العربية', 'Arabic Language'),
                ('SEC-ENG', 'اللغة الإنجليزية', 'English Language'),
                ('SEC-MTH', 'الرياضيات', 'Mathematics'),
                ('SEC-PHY', 'الفيزياء', 'Physics'),
                ('SEC-CHM', 'الكيمياء', 'Chemistry'),
                ('SEC-BIO', 'الأحياء', 'Biology'),
              ],
            ),
          ],
      };

      var globalGradeOrder = 0;
      for (var stIdx = 0; stIdx < stagePlans.length; stIdx++) {
        final plan = stagePlans[stIdx];
        final stageId = _uuid.v4();
        await _db.into(_db.academicUnits).insert(
              AcademicUnitsCompanion.insert(
                id: stageId,
                institutionId: institutionId,
                academicYearId: Value(activeYearId),
                code: Value(plan.$1),
                name: plan.$2,
                unitLevel: const Value('stage'),
                displayOrder: Value(stIdx + 1),
                createdAt: now,
                updatedAt: now,
                syncStatus: const Value(SyncStateValues.pending),
              ),
            );
        await _db.enqueueOutboxChange(
          entityType: 'academic_units',
          entityId: stageId,
          operation: 'UPSERT',
          institutionId: institutionId,
          timestampUtc: now,
          supabasePayload: <String, dynamic>{
            'id': stageId,
            'institution_id': institutionId,
            'academic_year_id': activeYearId,
            'code': plan.$1,
            'name': plan.$2,
            'unit_level': 'stage',
            'display_order': stIdx + 1,
            'updated_at': now.toIso8601String(),
          },
        );
        unitsCreated++;

        for (final gradeName in plan.$3) {
          globalGradeOrder++;
          final classId = _uuid.v4();
          await _db.into(_db.academicUnits).insert(
                AcademicUnitsCompanion.insert(
                  id: classId,
                  institutionId: institutionId,
                  academicYearId: Value(activeYearId),
                  parentId: Value(stageId),
                  name: gradeName,
                  unitLevel: const Value('class'),
                  displayOrder: Value(globalGradeOrder),
                  createdAt: now,
                  updatedAt: now,
                  syncStatus: const Value(SyncStateValues.pending),
                ),
              );
          await _db.enqueueOutboxChange(
            entityType: 'academic_units',
            entityId: classId,
            operation: 'UPSERT',
            institutionId: institutionId,
            timestampUtc: now,
            supabasePayload: <String, dynamic>{
              'id': classId,
              'institution_id': institutionId,
              'academic_year_id': activeYearId,
              'parent_id': stageId,
              'name': gradeName,
              'unit_level': 'class',
              'display_order': globalGradeOrder,
              'updated_at': now.toIso8601String(),
            },
          );
          unitsCreated++;

          for (var sIdx = 0; sIdx < 2; sIdx++) {
            final secLabel = sIdx == 0 ? 'أ' : 'ب';
            final secId = _uuid.v4();
            final secName = '$gradeName - شعبة $secLabel';
            await _db.into(_db.academicUnits).insert(
                  AcademicUnitsCompanion.insert(
                    id: secId,
                    institutionId: institutionId,
                    academicYearId: Value(activeYearId),
                    parentId: Value(classId),
                    name: secName,
                    unitLevel: const Value('section'),
                    displayOrder: Value(globalGradeOrder * 10 + sIdx + 1),
                    createdAt: now,
                    updatedAt: now,
                    syncStatus: const Value(SyncStateValues.pending),
                  ),
                );
            await _db.enqueueOutboxChange(
              entityType: 'academic_units',
              entityId: secId,
              operation: 'UPSERT',
              institutionId: institutionId,
              timestampUtc: now,
              supabasePayload: <String, dynamic>{
                'id': secId,
                'institution_id': institutionId,
                'academic_year_id': activeYearId,
                'parent_id': classId,
                'name': secName,
                'unit_level': 'section',
                'display_order': globalGradeOrder * 10 + sIdx + 1,
                'updated_at': now.toIso8601String(),
              },
            );
            unitsCreated++;
          }
        }

        // Seed stage-linked subjects idempotently
        for (final sub in plan.$4) {
          final exists = await (_db.select(_db.subjects)
                ..where((s) => s.institutionId.equals(institutionId) & s.code.equals(sub.$1)))
              .getSingleOrNull();
          if (exists != null) continue;
          final subId = _uuid.v4();
          await _db.into(_db.subjects).insert(
                SubjectsCompanion.insert(
                  id: subId,
                  institutionId: institutionId,
                  stageUnitId: Value(stageId),
                  code: sub.$1,
                  name: sub.$2,
                  nameEn: Value(sub.$3),
                  createdAt: now,
                  updatedAt: now,
                  syncStatus: const Value(SyncStateValues.pending),
                ),
              );
          await _db.enqueueOutboxChange(
            entityType: 'subjects',
            entityId: subId,
            operation: 'UPSERT',
            institutionId: institutionId,
            timestampUtc: now,
            supabasePayload: <String, dynamic>{
              'id': subId,
              'institution_id': institutionId,
              'stage_unit_id': stageId,
              'code': sub.$1,
              'name': sub.$2,
              'name_en': sub.$3,
              'is_active': true,
              'updated_at': now.toIso8601String(),
            },
          );
          subjectsCreated++;
        }
      }

      return activeYearId;
    });

    final beforeBells = await watchBellSchedules(institutionId, academicYearId: yearId).first;
    if (beforeBells.isEmpty) {
      await seedDefaultSevenPeriodBellSchedule(institutionId: institutionId, academicYearId: yearId);
      bellsCreated = 8;
    }

    return QuickSchoolTemplateResult(
      academicYearId: yearId,
      unitsCreated: unitsCreated,
      subjectsCreated: subjectsCreated,
      bellsCreated: bellsCreated,
    );
  }

  // --------------------------------------------------------------------------
  // 7. Customizable Grading Schemes & Unified Manual / Coursework / OMR Gradebook
  // --------------------------------------------------------------------------

  GradingSchemeEntity _mapGradingScheme(GradingSchemeRow r) {
    return GradingSchemeEntity(
      id: r.id,
      institutionId: r.institutionId,
      academicYearId: r.academicYearId,
      termId: r.termId,
      name: r.name,
      homeworkLabel: r.homeworkLabel,
      homeworkMax: r.homeworkMax,
      courseworkLabel: r.courseworkLabel,
      courseworkMax: r.courseworkMax,
      examLabel: r.examLabel,
      examMax: r.examMax,
      passPercentage: r.passPercentage,
      isDefault: r.isDefault,
      updatedAtUtc: r.updatedAt.toUtc(),
    );
  }

  StudentSubjectGradeEntity _mapSubjectGrade(StudentSubjectGradeRow r) {
    return StudentSubjectGradeEntity(
      id: r.id,
      institutionId: r.institutionId,
      academicYearId: r.academicYearId,
      termId: r.termId,
      academicUnitId: r.academicUnitId,
      subjectId: r.subjectId,
      studentId: r.studentId,
      teacherId: r.teacherId,
      homeworkScore: r.homeworkScore,
      homeworkMax: r.homeworkMax,
      courseworkScore: r.courseworkScore,
      courseworkMax: r.courseworkMax,
      examScore: r.examScore,
      examMax: r.examMax,
      examSource: r.examSource,
      linkedExamId: r.linkedExamId,
      totalScore: r.totalScore,
      maxTotalScore: r.maxTotalScore,
      approvalStatus: r.approvalStatus,
      notes: r.notes,
      updatedAtUtc: r.updatedAt.toUtc(),
    );
  }

  @override
  Stream<GradingSchemeEntity> watchActiveGradingScheme(
    String institutionId, {
    String? academicYearId,
    String? termId,
  }) {
    final q = _db.select(_db.gradingSchemes)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]);

    return q.watch().map((rows) {
      if (rows.isEmpty) {
        return GradingSchemeEntity.defaultFor(
          institutionId,
          academicYearId: academicYearId,
          termId: termId,
        );
      }
      if (termId != null) {
        for (final r in rows) {
          if (r.termId == termId) return _mapGradingScheme(r);
        }
      }
      if (academicYearId != null) {
        for (final r in rows) {
          if (r.academicYearId == academicYearId && r.termId == null) return _mapGradingScheme(r);
        }
      }
      return _mapGradingScheme(rows.first);
    });
  }

  @override
  Future<GradingSchemeEntity> upsertGradingScheme({
    String? id,
    required String institutionId,
    String? academicYearId,
    String? termId,
    String name = 'نظام التقييم المعتمد',
    required String homeworkLabel,
    required double homeworkMax,
    required String courseworkLabel,
    required double courseworkMax,
    required String examLabel,
    required double examMax,
    double passPercentage = 50.0,
  }) async {
    final now = DateTime.now().toUtc();
    final safeHwMax = homeworkMax < 0 ? 0.0 : homeworkMax;
    final safeCwMax = courseworkMax < 0 ? 0.0 : courseworkMax;
    final safeExMax = examMax < 0 ? 0.0 : examMax;
    final safePass = passPercentage.clamp(1.0, 100.0);

    return _db.transaction(() async {
      GradingSchemeRow? existing;
      if (id != null && !id.startsWith('default-')) {
        existing = await (_db.select(_db.gradingSchemes)..where((t) => t.id.equals(id))).getSingleOrNull();
      }
      if (existing == null) {
        final candidates = await (_db.select(_db.gradingSchemes)
              ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull()))
            .get();
        for (final c in candidates) {
          if (c.academicYearId == academicYearId && c.termId == termId) {
            existing = c;
            break;
          }
        }
      }

      final schemeId = existing?.id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;
      final cleanHw = homeworkLabel.trim().isEmpty ? 'واجبات' : homeworkLabel.trim();
      final cleanCw = courseworkLabel.trim().isEmpty ? 'أعمال الفصل / الشهر' : courseworkLabel.trim();
      final cleanEx = examLabel.trim().isEmpty ? 'اختبار' : examLabel.trim();
      final cleanName = name.trim().isEmpty ? 'نظام التقييم المعتمد' : name.trim();

      await _db.into(_db.gradingSchemes).insertOnConflictUpdate(
            GradingSchemesCompanion.insert(
              id: schemeId,
              institutionId: institutionId,
              academicYearId: Value(academicYearId),
              termId: Value(termId),
              name: Value(cleanName),
              homeworkLabel: Value(cleanHw),
              homeworkMax: Value(safeHwMax),
              courseworkLabel: Value(cleanCw),
              courseworkMax: Value(safeCwMax),
              examLabel: Value(cleanEx),
              examMax: Value(safeExMax),
              passPercentage: Value(safePass),
              isDefault: const Value(true),
              createdAt: createdAt,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      await _db.enqueueOutboxChange(
        entityType: 'grading_schemes',
        entityId: schemeId,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': schemeId,
          'institution_id': institutionId,
          'academic_year_id': academicYearId,
          'term_id': termId,
          'name': cleanName,
          'homework_label': cleanHw,
          'homework_max': safeHwMax,
          'coursework_label': cleanCw,
          'coursework_max': safeCwMax,
          'exam_label': cleanEx,
          'exam_max': safeExMax,
          'pass_percentage': safePass,
          'is_default': true,
          'created_at': createdAt.toUtc().toIso8601String(),
          'updated_at': now.toIso8601String(),
          'deleted_at': null,
        },
      );

      return GradingSchemeEntity(
        id: schemeId,
        institutionId: institutionId,
        academicYearId: academicYearId,
        termId: termId,
        name: cleanName,
        homeworkLabel: cleanHw,
        homeworkMax: safeHwMax,
        courseworkLabel: cleanCw,
        courseworkMax: safeCwMax,
        examLabel: cleanEx,
        examMax: safeExMax,
        passPercentage: safePass,
        isDefault: true,
        updatedAtUtc: now,
      );
    });
  }

  @override
  Stream<List<StudentSubjectGradeEntity>> watchStudentSubjectGrades(
    String institutionId, {
    String? academicYearId,
    String? termId,
    String? academicUnitId,
    String? subjectId,
    String? studentId,
  }) {
    final q = _db.select(_db.studentSubjectGrades)
      ..where((t) {
        var pred = t.institutionId.equals(institutionId) & t.deletedAt.isNull();
        if (academicYearId != null) pred = pred & t.academicYearId.equals(academicYearId);
        if (termId != null) pred = pred & t.termId.equals(termId);
        if (academicUnitId != null) pred = pred & t.academicUnitId.equals(academicUnitId);
        if (subjectId != null) pred = pred & t.subjectId.equals(subjectId);
        if (studentId != null) pred = pred & t.studentId.equals(studentId);
        return pred;
      });
    return q.watch().map((rows) => rows.map(_mapSubjectGrade).toList());
  }

  @override
  Future<StudentSubjectGradeEntity> upsertStudentSubjectGrade({
    String? id,
    required String institutionId,
    required String academicYearId,
    String? termId,
    required String academicUnitId,
    required String subjectId,
    required String studentId,
    String? teacherId,
    required double homeworkScore,
    required double homeworkMax,
    required double courseworkScore,
    required double courseworkMax,
    required double examScore,
    required double examMax,
    String examSource = 'manual',
    String? linkedExamId,
    String approvalStatus = 'approved',
    String? notes,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      return _upsertSingleGradeInTx(
        id: id,
        institutionId: institutionId,
        academicYearId: academicYearId,
        termId: termId,
        academicUnitId: academicUnitId,
        subjectId: subjectId,
        studentId: studentId,
        teacherId: teacherId,
        homeworkScore: homeworkScore,
        homeworkMax: homeworkMax,
        courseworkScore: courseworkScore,
        courseworkMax: courseworkMax,
        examScore: examScore,
        examMax: examMax,
        examSource: examSource,
        linkedExamId: linkedExamId,
        approvalStatus: approvalStatus,
        notes: notes,
        now: now,
      );
    });
  }

  @override
  Future<int> saveStudentSubjectGradesBatch({
    required String institutionId,
    required String academicYearId,
    String? termId,
    required String academicUnitId,
    required String subjectId,
    String? teacherId,
    required GradingSchemeEntity scheme,
    required List<
            ({
              String studentId,
              double homeworkScore,
              double courseworkScore,
              double examScore,
              String examSource,
              String? linkedExamId,
              String? notes,
            })>
        entries,
    String approvalStatus = 'approved',
  }) async {
    if (entries.isEmpty) return 0;
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      var saved = 0;
      for (final item in entries) {
        await _upsertSingleGradeInTx(
          institutionId: institutionId,
          academicYearId: academicYearId,
          termId: termId,
          academicUnitId: academicUnitId,
          subjectId: subjectId,
          studentId: item.studentId,
          teacherId: teacherId,
          homeworkScore: item.homeworkScore,
          homeworkMax: scheme.homeworkMax,
          courseworkScore: item.courseworkScore,
          courseworkMax: scheme.courseworkMax,
          examScore: item.examScore,
          examMax: scheme.examMax,
          examSource: item.examSource,
          linkedExamId: item.linkedExamId,
          approvalStatus: approvalStatus,
          notes: item.notes,
          now: now,
        );
        saved++;
      }
      return saved;
    });
  }

  Future<StudentSubjectGradeEntity> _upsertSingleGradeInTx({
    String? id,
    required String institutionId,
    required String academicYearId,
    required String? termId,
    required String academicUnitId,
    required String subjectId,
    required String studentId,
    required String? teacherId,
    required double homeworkScore,
    required double homeworkMax,
    required double courseworkScore,
    required double courseworkMax,
    required double examScore,
    required double examMax,
    required String examSource,
    required String? linkedExamId,
    required String approvalStatus,
    required String? notes,
    required DateTime now,
  }) async {
    StudentSubjectGradeRow? existing;
    if (id != null) {
      existing = await (_db.select(_db.studentSubjectGrades)..where((t) => t.id.equals(id))).getSingleOrNull();
    }
    if (existing == null) {
      final matches = await (_db.select(_db.studentSubjectGrades)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.academicYearId.equals(academicYearId) &
                  t.subjectId.equals(subjectId) &
                  t.studentId.equals(studentId) &
                  t.deletedAt.isNull(),
            ))
          .get();
      for (final m in matches) {
        if (m.termId == termId) {
          existing = m;
          break;
        }
      }
    }

    final gradeId = existing?.id ?? id ?? _uuid.v4();
    final createdAt = existing?.createdAt ?? now;
    final safeHwMax = homeworkMax < 0 ? 0.0 : homeworkMax;
    final safeCwMax = courseworkMax < 0 ? 0.0 : courseworkMax;
    final safeExMax = examMax < 0 ? 0.0 : examMax;
    final safeHw = homeworkScore.clamp(0.0, safeHwMax > 0 ? safeHwMax : 1000.0);
    final safeCw = courseworkScore.clamp(0.0, safeCwMax > 0 ? safeCwMax : 1000.0);
    final safeEx = examScore.clamp(0.0, safeExMax > 0 ? safeExMax : 1000.0);
    final total = double.parse((safeHw + safeCw + safeEx).toStringAsFixed(2));
    final maxTotalRaw = safeHwMax + safeCwMax + safeExMax;
    final maxTotal = maxTotalRaw > 0 ? double.parse(maxTotalRaw.toStringAsFixed(2)) : 100.0;
    final safeSource = examSource == 'omr' ? 'omr' : 'manual';
    final safeApproval = approvalStatus == 'draft' ? 'draft' : 'approved';
    final cleanNotes = (notes == null || notes.trim().isEmpty) ? null : notes.trim();

    await _db.into(_db.studentSubjectGrades).insertOnConflictUpdate(
          StudentSubjectGradesCompanion.insert(
            id: gradeId,
            institutionId: institutionId,
            academicYearId: academicYearId,
            termId: Value(termId),
            academicUnitId: academicUnitId,
            subjectId: subjectId,
            studentId: studentId,
            teacherId: Value(teacherId),
            homeworkScore: Value(safeHw),
            homeworkMax: Value(safeHwMax),
            courseworkScore: Value(safeCw),
            courseworkMax: Value(safeCwMax),
            examScore: Value(safeEx),
            examMax: Value(safeExMax),
            examSource: Value(safeSource),
            linkedExamId: Value(linkedExamId),
            totalScore: Value(total),
            maxTotalScore: Value(maxTotal),
            approvalStatus: Value(safeApproval),
            notes: Value(cleanNotes),
            createdAt: createdAt,
            updatedAt: now,
            syncStatus: const Value(SyncStateValues.pending),
          ),
        );

    await _db.enqueueOutboxChange(
      entityType: 'student_subject_grades',
      entityId: gradeId,
      operation: 'UPSERT',
      institutionId: institutionId,
      timestampUtc: now,
      supabasePayload: <String, dynamic>{
        'id': gradeId,
        'institution_id': institutionId,
        'academic_year_id': academicYearId,
        'term_id': termId,
        'academic_unit_id': academicUnitId,
        'subject_id': subjectId,
        'student_id': studentId,
        'teacher_id': teacherId,
        'homework_score': safeHw,
        'homework_max': safeHwMax,
        'coursework_score': safeCw,
        'coursework_max': safeCwMax,
        'exam_score': safeEx,
        'exam_max': safeExMax,
        'exam_source': safeSource,
        'linked_exam_id': linkedExamId,
        'total_score': total,
        'max_total_score': maxTotal,
        'approval_status': safeApproval,
        'notes': cleanNotes,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': now.toIso8601String(),
        'deleted_at': null,
      },
    );

    return StudentSubjectGradeEntity(
      id: gradeId,
      institutionId: institutionId,
      academicYearId: academicYearId,
      termId: termId,
      academicUnitId: academicUnitId,
      subjectId: subjectId,
      studentId: studentId,
      teacherId: teacherId,
      homeworkScore: safeHw,
      homeworkMax: safeHwMax,
      courseworkScore: safeCw,
      courseworkMax: safeCwMax,
      examScore: safeEx,
      examMax: safeExMax,
      examSource: safeSource,
      linkedExamId: linkedExamId,
      totalScore: total,
      maxTotalScore: maxTotal,
      approvalStatus: safeApproval,
      notes: cleanNotes,
      updatedAtUtc: now,
    );
  }
}
