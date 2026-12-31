import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/backend/active_session_holder.dart';
import '../../../../core/backend/backend_gateway.dart';
import '../../../../database/app_database.dart';
import '../../../../database/tables/core_tables.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../domain/entities/pilot_entities.dart';
import '../../domain/repositories/pilot_operations_repository.dart';

/// Transactional Drift implementation of [PilotOperationsRepository] enforcing
/// all Rapid School Pilot & Stage 3 invariants locally + server-authoritative
/// Edge Functions + full tenant-scoped `sync_outbox` queuing.
class DriftPilotOperationsRepository implements PilotOperationsRepository {
  final AppDatabase _db;
  final BackendGateway? _gateway;
  final ActiveSessionHolder? _sessionHolder;
  static const Uuid _uuid = Uuid();

  const DriftPilotOperationsRepository(
    this._db, {
    BackendGateway? gateway,
    ActiveSessionHolder? sessionHolder,
  })  : _gateway = gateway,
        _sessionHolder = sessionHolder;

  AuthSession? get _activeSession => _sessionHolder?.current;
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

  /// Resolves active [TeacherProfileRow] and verifies an active teaching assignment
  /// for `(institutionId, academicYearId, academicUnitId, subjectId)`.
  Future<TeacherProfileRow?> _assertTeacherAssigned({
    required String institutionId,
    required String academicYearId,
    required String academicUnitId,
    required String subjectId,
    required String teacherIdOrUserId,
    String? teacherProfileId,
  }) async {
    TeacherProfileRow? profile;
    if (teacherProfileId != null && teacherProfileId.isNotEmpty) {
      profile = await (_db.select(_db.teacherProfiles)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.id.equals(teacherProfileId) &
                  t.deletedAt.isNull(),
            ))
          .getSingleOrNull();
    }
    profile ??= await (_db.select(_db.teacherProfiles)
          ..where(
            (t) =>
                t.institutionId.equals(institutionId) &
                (t.id.equals(teacherIdOrUserId) | t.userId.equals(teacherIdOrUserId)) &
                t.deletedAt.isNull(),
          ))
        .getSingleOrNull();

    if (profile != null && profile.employmentStatus != 'active') {
      throw StateError(
        'TEACHER_PROFILE_INACTIVE: ملف المعلم (${profile.fullName}) غير نشط ولا يمكن جدولة حصص أو واجبات له.',
      );
    }

    final candidateKeys = <String>{
      teacherIdOrUserId,
      if (teacherProfileId != null && teacherProfileId.isNotEmpty) teacherProfileId,
      if (profile != null) profile.id,
      if (profile?.userId != null) profile!.userId!,
    };

    // Allow Grade-level assignments (e.g. Homeroom teacher assigned to Grade 1) to cover
    // Grade 1's child Sections, while sibling Section assignments stay strictly isolated!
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
                a.academicYearId.equals(academicYearId) &
                a.academicUnitId.isIn(acceptableUnitIds.toList()) &
                a.subjectId.equals(subjectId) &
                a.isActive.equals(true) &
                a.deletedAt.isNull(),
          ))
        .get();

    final hasMatch = assignments.any((a) => candidateKeys.contains(a.teacherId));
    if (!hasMatch) {
      throw StateError(
        'TEACHER_NOT_ASSIGNED_TO_SUBJECT_CLASS: المعلم غير مكلّف بتكليف نشط لهذه المادة والفصل/الشعبة في العام الدراسي الحالي.',
      );
    }
    return profile;
  }

  static String _normPhone(String? raw) => (raw ?? '').replaceAll(RegExp(r'\s+'), '').trim().toLowerCase();

  // --------------------------------------------------------------------------
  // 1. Linked Accounts — Auto-Match Existing Guardian (Zero Duplication!)
  // --------------------------------------------------------------------------
  @override
  Future<({String guardianId, bool reused})> findOrCreateGuardianAndLink({
    required String institutionId,
    required String studentId,
    required String guardianFullName,
    String? guardianPhone,
    String? guardianEmail,
    String relationshipType = 'father',
  }) async {
    final now = DateTime.now().toUtc();
    final cleanPhone = _normPhone(guardianPhone);
    final cleanEmail = (guardianEmail ?? '').trim().toLowerCase();

    return _db.transaction(() async {
      final existingAll = await (_db.select(_db.guardians)
            ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull()))
          .get();

      GuardianRow? matched;
      for (final g in existingAll) {
        final gp = _normPhone(g.phone);
        final ge = (g.email ?? '').trim().toLowerCase();
        if ((cleanPhone.isNotEmpty && gp == cleanPhone) ||
            (cleanEmail.isNotEmpty && ge == cleanEmail)) {
          matched = g;
          break;
        }
      }

      late final String guardianId;
      final bool reused;
      if (matched != null) {
        guardianId = matched.id;
        reused = true;
      } else {
        guardianId = _uuid.v4();
        reused = false;
        await _db.into(_db.guardians).insert(
              GuardiansCompanion.insert(
                id: guardianId,
                institutionId: institutionId,
                fullName: guardianFullName.trim(),
                phone: Value(guardianPhone?.trim().isEmpty ?? true ? null : guardianPhone!.trim()),
                email: Value(cleanEmail.isEmpty ? null : cleanEmail),
                createdAt: now,
                updatedAt: now,
                syncStatus: const Value(SyncStateValues.pending),
              ),
            );
        await _db.enqueueOutboxChange(
          entityType: 'guardians',
          entityId: guardianId,
          operation: 'UPSERT',
          timestampUtc: now,
          supabasePayload: <String, dynamic>{
            'id': guardianId,
            'institution_id': institutionId,
            'full_name': guardianFullName.trim(),
            'phone': guardianPhone?.trim().isEmpty ?? true ? null : guardianPhone!.trim(),
            'email': cleanEmail.isEmpty ? null : cleanEmail,
            'is_active': true,
            'updated_at': now.toIso8601String(),
          },
        );
      }

      final existingLink = await (_db.select(_db.studentGuardians)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.studentId.equals(studentId) &
                  t.guardianId.equals(guardianId),
            ))
          .getSingleOrNull();

      final linkId = existingLink?.id ?? _uuid.v4();
      await _db.into(_db.studentGuardians).insertOnConflictUpdate(
            StudentGuardiansCompanion.insert(
              id: linkId,
              institutionId: institutionId,
              studentId: studentId,
              guardianId: guardianId,
              relationshipType: Value(relationshipType),
              canViewResults: const Value(true),
              canViewSchedule: const Value(true),
              canReceiveAnnouncements: const Value(true),
              createdAt: existingLink?.createdAt ?? now,
              updatedAt: now,
              deletedAt: const Value(null),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      await _db.enqueueOutboxChange(
        entityType: 'student_guardians',
        entityId: linkId,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': linkId,
          'institution_id': institutionId,
          'student_id': studentId,
          'guardian_id': guardianId,
          'relationship_type': relationshipType,
          'can_view_results': true,
          'can_view_schedule': true,
          'can_receive_announcements': true,
          'updated_at': now.toIso8601String(),
        },
      );

      return (guardianId: guardianId, reused: reused);
    });
  }

  // --------------------------------------------------------------------------
  // 2. Timetable Management (Conflict Prevention)
  // --------------------------------------------------------------------------
  @override
  Stream<List<TimetableSlotEntity>> watchTimetable(
    String institutionId, {
    String? academicUnitId,
    String? teacherId,
    Set<String>? teacherIds,
  }) {
    final q = _db.select(_db.timetableSlots)
      ..where((t) {
        Expression<bool> pred =
            t.institutionId.equals(institutionId) & t.isActive.equals(true) & t.deletedAt.isNull();
        if (academicUnitId != null) pred = pred & t.academicUnitId.equals(academicUnitId);
        if (teacherIds != null && teacherIds.isNotEmpty) {
          pred = pred & t.teacherId.isIn(teacherIds.toList());
        } else if (teacherId != null) {
          pred = pred & t.teacherId.equals(teacherId);
        }
        return pred;
      })
      ..orderBy([(t) => OrderingTerm.asc(t.dayOfWeek), (t) => OrderingTerm.asc(t.periodNumber)]);
    return q.watch().map((rows) => rows.map(_mapSlot).toList());
  }

  @override
  Future<TimetableSlotEntity> upsertTimetableSlot({
    String? id,
    required String institutionId,
    required String academicYearId,
    String? termId,
    required String academicUnitId,
    required String subjectId,
    required String teacherId,
    String? teacherProfileId,
    required int dayOfWeek,
    required int periodNumber,
    required String startTime,
    required String endTime,
    String? roomName,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      // B5 Server-Parity Guard: enforce active teacher profile & active assignment BEFORE saving!
      final profile = await _assertTeacherAssigned(
        institutionId: institutionId,
        academicYearId: academicYearId,
        academicUnitId: academicUnitId,
        subjectId: subjectId,
        teacherIdOrUserId: teacherId,
        teacherProfileId: teacherProfileId,
      );
      final resolvedTeacherId = profile?.userId ?? teacherId;
      final resolvedProfileId = teacherProfileId ?? profile?.id;

      final slotId = id ?? _uuid.v4();
      final existingSlots = await (_db.select(_db.timetableSlots)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.academicYearId.equals(academicYearId) &
                  t.dayOfWeek.equals(dayOfWeek) &
                  t.periodNumber.equals(periodNumber) &
                  t.isActive.equals(true) &
                  t.deletedAt.isNull(),
            ))
          .get();

      final teacherKeys = <String>{
        teacherId,
        resolvedTeacherId,
        if (resolvedProfileId != null) resolvedProfileId,
      };
      for (final s in existingSlots) {
        if (s.id == slotId) continue;
        if (s.academicUnitId == academicUnitId) {
          throw StateError('تعارض في الجدول: هذا الفصل لديه حصة أخرى مسجلة في نفس اليوم والحصة.');
        }
        if (teacherKeys.contains(s.teacherId)) {
          throw StateError('تعارض في الجدول: هذا المعلم مكلّف بحصة أخرى في نفس اليوم والوقت.');
        }
      }

      await _db.into(_db.timetableSlots).insertOnConflictUpdate(
            TimetableSlotsCompanion.insert(
              id: slotId,
              institutionId: institutionId,
              academicYearId: academicYearId,
              termId: Value(termId),
              academicUnitId: academicUnitId,
              subjectId: subjectId,
              teacherId: resolvedTeacherId,
              dayOfWeek: dayOfWeek,
              periodNumber: periodNumber,
              startTime: startTime,
              endTime: endTime,
              roomName: Value(roomName),
              createdAt: now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      await _db.enqueueOutboxChange(
        entityType: 'timetable_slots',
        entityId: slotId,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': slotId,
          'institution_id': institutionId,
          'academic_year_id': academicYearId,
          'term_id': termId,
          'academic_unit_id': academicUnitId,
          'subject_id': subjectId,
          if (profile?.userId != null) 'teacher_id': profile!.userId,
          if (resolvedProfileId != null) 'teacher_profile_id': resolvedProfileId,
          if (profile == null && resolvedProfileId == null) 'teacher_id': resolvedTeacherId,
          'day_of_week': dayOfWeek,
          'period_number': periodNumber,
          'start_time': startTime,
          'end_time': endTime,
          'room_name': roomName,
          'is_active': true,
          'updated_at': now.toIso8601String(),
        },
      );

      return TimetableSlotEntity(
        id: slotId,
        institutionId: institutionId,
        academicYearId: academicYearId,
        termId: termId,
        academicUnitId: academicUnitId,
        subjectId: subjectId,
        teacherId: resolvedTeacherId,
        dayOfWeek: dayOfWeek,
        periodNumber: periodNumber,
        startTime: startTime,
        endTime: endTime,
        roomName: roomName,
      );
    });
  }

  @override
  Future<void> deleteTimetableSlot(String slotId) async {
    final now = DateTime.now().toUtc();
    await _db.transaction<void>(() async {
      final existing = await (_db.select(_db.timetableSlots)..where((t) => t.id.equals(slotId)))
          .getSingleOrNull();
      if (existing == null) return;
      await (_db.update(_db.timetableSlots)..where((t) => t.id.equals(slotId))).write(
        TimetableSlotsCompanion(
          isActive: const Value(false),
          deletedAt: Value(now),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );
      await _db.enqueueOutboxChange(
        entityType: 'timetable_slots',
        entityId: slotId,
        operation: 'DELETE',
        institutionId: existing.institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': slotId,
          'institution_id': existing.institutionId,
          'academic_year_id': existing.academicYearId,
          'academic_unit_id': existing.academicUnitId,
          'subject_id': existing.subjectId,
          'teacher_id': existing.teacherId,
          'day_of_week': existing.dayOfWeek,
          'period_number': existing.periodNumber,
          'start_time': existing.startTime,
          'end_time': existing.endTime,
          'is_active': false,
          'deleted_at': now.toIso8601String(),
          'updated_at': now.toIso8601String(),
        },
      );
    });
  }

  // --------------------------------------------------------------------------
  // 3. Attendance (Daily & Lesson + Post-Approval Notification Dispatch ONLY)
  // --------------------------------------------------------------------------
  @override
  Stream<List<AttendanceSessionEntity>> watchAttendanceSessions(String institutionId, {String? dateIso}) {
    final q = _db.select(_db.attendanceSessions)
      ..where((t) {
        final base = t.institutionId.equals(institutionId);
        return dateIso == null ? base : (base & t.attendanceDateIso.equals(dateIso));
      })
      ..orderBy([(t) => OrderingTerm.desc(t.attendanceDateIso), (t) => OrderingTerm.desc(t.createdAt)]);
    return q.watch().map((rows) => rows.map(_mapSession).toList());
  }

  @override
  Stream<List<AttendanceEntryEntity>> watchAttendanceEntries(String sessionId) {
    final q = _db.select(_db.attendanceEntries)..where((t) => t.sessionId.equals(sessionId));
    return q.watch().map((rows) => rows.map(_mapEntry).toList());
  }

  @override
  Stream<List<AttendanceEntryEntity>> watchStudentApprovedAttendance(String institutionId, String studentId) {
    final q = _db.select(_db.attendanceEntries)
      ..where(
        (t) =>
            t.institutionId.equals(institutionId) &
            t.studentId.equals(studentId) &
            t.approvalStatus.equals('approved'),
      )
      ..orderBy([(t) => OrderingTerm.desc(t.attendanceDateIso)]);
    return q.watch().map((rows) => rows.map(_mapEntry).toList());
  }

  @override
  Future<AttendanceSessionEntity> createOrOpenAttendanceSession({
    required String institutionId,
    required String academicYearId,
    required String academicUnitId,
    required String attendanceMode,
    String? timetableSlotId,
    String? subjectId,
    String? teacherId,
    required String attendanceDateIso,
    required String recordedBy,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final existing = await (_db.select(_db.attendanceSessions)
            ..where((t) {
              var pred = t.institutionId.equals(institutionId) &
                  t.academicUnitId.equals(academicUnitId) &
                  t.attendanceMode.equals(attendanceMode) &
                  t.attendanceDateIso.equals(attendanceDateIso);
              if (timetableSlotId != null) {
                pred = pred & t.timetableSlotId.equals(timetableSlotId);
              }
              return pred;
            }))
          .getSingleOrNull();

      if (existing != null) return _mapSession(existing);

      final sessId = _uuid.v4();
      await _db.into(_db.attendanceSessions).insert(
            AttendanceSessionsCompanion.insert(
              id: sessId,
              institutionId: institutionId,
              academicYearId: academicYearId,
              academicUnitId: academicUnitId,
              attendanceMode: Value(attendanceMode),
              timetableSlotId: Value(timetableSlotId),
              subjectId: Value(subjectId),
              teacherId: Value(teacherId),
              attendanceDateIso: attendanceDateIso,
              recordedBy: recordedBy,
              createdAt: now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      await _db.enqueueOutboxChange(
        entityType: 'attendance_sessions',
        entityId: sessId,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': sessId,
          'institution_id': institutionId,
          'academic_year_id': academicYearId,
          'academic_unit_id': academicUnitId,
          'attendance_mode': attendanceMode,
          'timetable_slot_id': timetableSlotId,
          'subject_id': subjectId,
          'teacher_id': teacherId,
          'attendance_date': attendanceDateIso,
          'approval_status': 'draft',
          'recorded_by': recordedBy,
          'updated_at': now.toIso8601String(),
        },
      );

      // Pre-populate students of this class; if lesson mode and student is approved daily absent -> inherit absent!
      final classStudents = await (_db.select(_db.students)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.academicUnitId.equals(academicUnitId) &
                  t.enrollmentStatus.equals('active') &
                  t.deletedAt.isNull(),
            ))
          .get();

      for (final st in classStudents) {
        var initialStatus = 'present';
        var inherited = false;
        if (attendanceMode == 'lesson') {
          final dailyAbsent = await (_db.select(_db.attendanceEntries)
                ..where(
                  (t) =>
                      t.institutionId.equals(institutionId) &
                      t.studentId.equals(st.id) &
                      t.attendanceMode.equals('daily') &
                      t.attendanceDateIso.equals(attendanceDateIso) &
                      t.approvalStatus.equals('approved') &
                      t.status.equals('absent'),
                ))
              .getSingleOrNull();
          if (dailyAbsent != null) {
            initialStatus = 'absent';
            inherited = true;
          }
        }
        final entryId = _uuid.v4();
        await _db.into(_db.attendanceEntries).insert(
              AttendanceEntriesCompanion.insert(
                id: entryId,
                institutionId: institutionId,
                sessionId: sessId,
                attendanceMode: Value(attendanceMode),
                timetableSlotId: Value(timetableSlotId),
                studentId: st.id,
                academicUnitId: academicUnitId,
                attendanceDateIso: attendanceDateIso,
                status: Value(initialStatus),
                inheritedFromDaily: Value(inherited),
                recordedBy: recordedBy,
                createdAt: now,
                updatedAt: now,
                syncStatus: const Value(SyncStateValues.pending),
              ),
            );
        await _enqueueAttendanceEntryOutbox(
          entryId: entryId,
          institutionId: institutionId,
          sessionId: sessId,
          attendanceMode: attendanceMode,
          timetableSlotId: timetableSlotId,
          subjectId: subjectId,
          teacherId: teacherId,
          studentId: st.id,
          academicUnitId: academicUnitId,
          attendanceDateIso: attendanceDateIso,
          status: initialStatus,
          inheritedFromDaily: inherited,
          reason: null,
          recordedBy: recordedBy,
          approvalStatus: 'draft',
          now: now,
        );
      }

      return AttendanceSessionEntity(
        id: sessId,
        institutionId: institutionId,
        academicYearId: academicYearId,
        academicUnitId: academicUnitId,
        attendanceMode: attendanceMode,
        timetableSlotId: timetableSlotId,
        subjectId: subjectId,
        teacherId: teacherId,
        attendanceDateIso: attendanceDateIso,
        approvalStatus: 'draft',
        recordedBy: recordedBy,
      );
    });
  }

  @override
  Future<void> recordAttendanceStatus({
    required String institutionId,
    required String sessionId,
    required String attendanceMode,
    String? timetableSlotId,
    required String studentId,
    required String academicUnitId,
    required String attendanceDateIso,
    required String status,
    String? reason,
    required String recordedBy,
  }) async {
    final now = DateTime.now().toUtc();
    await _db.transaction<void>(() async {
      final existing = await (_db.select(_db.attendanceEntries)
            ..where((t) => t.sessionId.equals(sessionId) & t.studentId.equals(studentId)))
          .getSingleOrNull();

      final sess = await (_db.select(_db.attendanceSessions)..where((t) => t.id.equals(sessionId)))
          .getSingleOrNull();
      final entryId = existing?.id ?? _uuid.v4();
      final nextApproval = existing?.approvalStatus ?? 'draft';
      await _db.into(_db.attendanceEntries).insertOnConflictUpdate(
            AttendanceEntriesCompanion.insert(
              id: entryId,
              institutionId: institutionId,
              sessionId: sessionId,
              attendanceMode: Value(attendanceMode),
              timetableSlotId: Value(timetableSlotId),
              studentId: studentId,
              academicUnitId: academicUnitId,
              attendanceDateIso: attendanceDateIso,
              status: Value(status),
              reason: Value(reason),
              recordedBy: recordedBy,
              approvalStatus: Value(nextApproval),
              createdAt: existing?.createdAt ?? now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      await _enqueueAttendanceEntryOutbox(
        entryId: entryId,
        institutionId: institutionId,
        sessionId: sessionId,
        attendanceMode: attendanceMode,
        timetableSlotId: timetableSlotId ?? sess?.timetableSlotId,
        subjectId: sess?.subjectId,
        teacherId: sess?.teacherId ?? recordedBy,
        studentId: studentId,
        academicUnitId: academicUnitId,
        attendanceDateIso: attendanceDateIso,
        status: status,
        inheritedFromDaily: existing?.inheritedFromDaily ?? false,
        reason: reason,
        recordedBy: recordedBy,
        approvalStatus: nextApproval,
        now: now,
      );

      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: recordedBy,
        actorRole: 'teacher',
        action: 'ATTENDANCE_RECORDED',
        entityType: attendanceMode == 'daily' ? 'daily_attendance' : 'lesson_attendance',
        entityId: entryId,
        reason: reason,
        metadata: <String, dynamic>{
          'student_id': studentId,
          'old_status': existing?.status,
          'new_status': status,
        },
      );
    });
  }

  Future<void> _enqueueAttendanceEntryOutbox({
    required String entryId,
    required String institutionId,
    required String sessionId,
    required String attendanceMode,
    String? timetableSlotId,
    String? subjectId,
    String? teacherId,
    required String studentId,
    required String academicUnitId,
    required String attendanceDateIso,
    required String status,
    required bool inheritedFromDaily,
    String? reason,
    required String recordedBy,
    required String approvalStatus,
    required DateTime now,
  }) {
    if (attendanceMode == 'lesson' && timetableSlotId != null) {
      return _db.enqueueOutboxChange(
        entityType: 'lesson_attendance',
        entityId: entryId,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': entryId,
          'institution_id': institutionId,
          'session_id': sessionId,
          'timetable_slot_id': timetableSlotId,
          'student_id': studentId,
          'academic_unit_id': academicUnitId,
          if (subjectId != null) 'subject_id': subjectId,
          if (teacherId != null) 'teacher_id': teacherId,
          'attendance_date': attendanceDateIso,
          'status': status,
          'inherited_from_daily': inheritedFromDaily,
          'override_reason': reason,
          'recorded_by': recordedBy,
          'approval_status': approvalStatus,
          'updated_at': now.toIso8601String(),
        },
      );
    }
    return _db.enqueueOutboxChange(
      entityType: 'daily_attendance',
      entityId: entryId,
      operation: 'UPSERT',
      institutionId: institutionId,
      timestampUtc: now,
      supabasePayload: <String, dynamic>{
        'id': entryId,
        'institution_id': institutionId,
        'session_id': sessionId,
        'student_id': studentId,
        'academic_unit_id': academicUnitId,
        'attendance_date': attendanceDateIso,
        'status': status,
        'reason': reason,
        'recorded_by': recordedBy,
        'approval_status': approvalStatus,
        'updated_at': now.toIso8601String(),
      },
    );
  }

  @override
  Future<int> approveAttendanceSessionAndNotify({
    required String sessionId,
    required String approvedBy,
  }) async {
    final now = DateTime.now().toUtc();
    final sess = await (_db.select(_db.attendanceSessions)..where((t) => t.id.equals(sessionId)))
        .getSingleOrNull();
    if (sess == null) throw StateError('جلسة الحضور غير موجودة.');

    final commandPayload = <String, dynamic>{
      'institution_id': sess.institutionId,
      'session_id': sessionId,
      'idempotency_key': 'att-approve:$sessionId',
    };

    var serverConfirmed = false;
    int? serverNotifiedCount;
    final session = _activeSession;
    if (_gateway != null && session != null && session.hasCloudToken) {
      _bindSessionContext(session);
      try {
        final resp = await _gateway.workflows.invokeWorkflow(
          workflowName: 'attendance-approve',
          payload: commandPayload,
          accessToken: session.accessToken!,
        );
        serverConfirmed = true;
        final resObj = resp['result'];
        if (resObj is Map<String, dynamic>) {
          serverNotifiedCount =
              ((resObj['notified_count'] ?? resObj['notifications_sent']) as num?)?.toInt();
        }
      } catch (e) {
        if (!_isTransientNetworkError(e)) rethrow;
      }
    }

    // With cloud gateway configured but offline: mark `pending_server_approval` and queue command;
    // NEVER claim session approved or dispatch final notifications before server confirms!
    if (_hasCloudGateway && !serverConfirmed) {
      await _db.transaction<void>(() async {
        await (_db.update(_db.attendanceSessions)..where((t) => t.id.equals(sessionId))).write(
          AttendanceSessionsCompanion(
            approvalStatus: const Value('pending_server_approval'),
            updatedAt: Value(now),
            syncStatus: const Value(SyncStateValues.pending),
          ),
        );
        await _db.enqueueServerCommand(
          functionName: 'attendance-approve',
          requestId: 'att-approve:$sessionId',
          institutionId: sess.institutionId,
          body: commandPayload,
          timestampUtc: now,
        );
      });
      return 0;
    }

    final syncState = serverConfirmed ? SyncStateValues.synced : SyncStateValues.pending;
    return _db.transaction(() async {
      await (_db.update(_db.attendanceSessions)..where((t) => t.id.equals(sessionId))).write(
        AttendanceSessionsCompanion(
          approvalStatus: const Value('approved'),
          approvedBy: Value(approvedBy),
          approvedAt: Value(now),
          updatedAt: Value(now),
          syncStatus: Value(syncState),
        ),
      );

      await (_db.update(_db.attendanceEntries)..where((t) => t.sessionId.equals(sessionId))).write(
        AttendanceEntriesCompanion(
          approvalStatus: const Value('approved'),
          updatedAt: Value(now),
          syncStatus: Value(syncState),
        ),
      );

      final absentRows = await (_db.select(_db.attendanceEntries)
            ..where((t) => t.sessionId.equals(sessionId) & t.status.equals('absent')))
          .get();

      var notified = 0;
      for (final row in absentRows) {
        if (sess.attendanceMode == 'daily') {
          await (_db.update(_db.attendanceEntries)
                ..where(
                  (t) =>
                      t.institutionId.equals(sess.institutionId) &
                      t.studentId.equals(row.studentId) &
                      t.attendanceMode.equals('lesson') &
                      t.attendanceDateIso.equals(sess.attendanceDateIso) &
                      t.reason.isNull(),
                ))
              .write(
            AttendanceEntriesCompanion(
              status: const Value('absent'),
              inheritedFromDaily: const Value(true),
              updatedAt: Value(now),
            ),
          );
        }

        final st = await (_db.select(_db.students)..where((t) => t.id.equals(row.studentId)))
            .getSingleOrNull();
        final studentName = st?.fullName ?? row.studentId;
        final dedupKey = 'att_${sess.attendanceMode}_absent:${row.studentId}:${sess.attendanceDateIso}';

        final recipients = <String>{};
        if (st?.userId != null) recipients.add(st!.userId!);
        final links = await (_db.select(_db.studentGuardians)
              ..where(
                (t) =>
                    t.institutionId.equals(sess.institutionId) &
                    t.studentId.equals(row.studentId) &
                    t.canReceiveAnnouncements.equals(true) &
                    t.deletedAt.isNull(),
              ))
            .get();
        for (final lk in links) {
          final g = await (_db.select(_db.guardians)..where((t) => t.id.equals(lk.guardianId)))
              .getSingleOrNull();
          if (g?.userId != null) recipients.add(g!.userId!);
        }
        if (recipients.isEmpty) recipients.add(approvedBy);

        for (final uid in recipients) {
          final dup = await (_db.select(_db.appNotifications)
                ..where(
                  (t) =>
                      t.institutionId.equals(sess.institutionId) &
                      t.userId.equals(uid) &
                      t.dedupKey.equals(dedupKey),
                ))
              .getSingleOrNull();
          if (dup != null) continue;
          final notifId = _uuid.v4();
          final evType = 'attendance_absent_${sess.attendanceMode}';
          final nTitle = sess.attendanceMode == 'daily' ? 'إشعار غياب يومي معتمد' : 'إشعار غياب عن حصة';
          final nBody = 'تم اعتماد غياب الطالب $studentName بتاريخ ${sess.attendanceDateIso}.';
          await _db.into(_db.appNotifications).insert(
                AppNotificationsCompanion.insert(
                  id: notifId,
                  institutionId: sess.institutionId,
                  userId: uid,
                  studentId: Value(row.studentId),
                  eventType: evType,
                  title: nTitle,
                  body: nBody,
                  deepLinkRoute: const Value('/portal/attendance'),
                  dedupKey: Value(dedupKey),
                  createdAt: now,
                  syncStatus: Value(syncState),
                ),
              );
          if (!serverConfirmed) {
            await _db.enqueueOutboxChange(
              entityType: 'notifications',
              entityId: notifId,
              operation: 'UPSERT',
              institutionId: sess.institutionId,
              timestampUtc: now,
              supabasePayload: <String, dynamic>{
                'id': notifId,
                'institution_id': sess.institutionId,
                'user_id': uid,
                'student_id': row.studentId,
                'event_type': evType,
                'title': nTitle,
                'body': nBody,
                'deep_link_route': '/portal/attendance',
                'dedup_key': dedupKey,
                'is_read': false,
                'created_at': now.toIso8601String(),
              },
            );
          }
          notified++;
        }
      }

      if (!serverConfirmed) {
        await _db.enqueueServerCommand(
          functionName: 'attendance-approve',
          requestId: 'att-approve:$sessionId',
          institutionId: sess.institutionId,
          body: commandPayload,
          timestampUtc: now,
        );
      }

      await _db.appendAuditLog(
        institutionId: sess.institutionId,
        actorUserId: approvedBy,
        actorRole: 'teacher',
        action: 'ATTENDANCE_SESSION_APPROVED',
        entityType: 'attendance_sessions',
        entityId: sessionId,
        metadata: <String, dynamic>{
          'absent_count': absentRows.length,
          'notifications_sent': serverNotifiedCount ?? notified,
          'server_confirmed': serverConfirmed,
        },
      );
      return serverNotifiedCount ?? notified;
    });
  }

  // --------------------------------------------------------------------------
  // 4. Homework & Exercises (4 Types + Split Completion vs Grading + Auto-Grade)
  // --------------------------------------------------------------------------
  @override
  Stream<List<HomeworkAssignmentEntity>> watchHomeworkAssignments(
    String institutionId, {
    String? academicUnitId,
  }) {
    final q = _db.select(_db.homeworkAssignments)
      ..where((t) {
        var pred = t.institutionId.equals(institutionId) & t.deletedAt.isNull();
        if (academicUnitId != null) pred = pred & t.academicUnitId.equals(academicUnitId);
        return pred;
      })
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]);
    return q.watch().map((rows) => rows.map(_mapHw).toList());
  }

  @override
  Stream<List<HomeworkSubmissionEntity>> watchHomeworkSubmissions(String homeworkId) {
    final q = _db.select(_db.homeworkSubmissions)..where((t) => t.homeworkId.equals(homeworkId));
    return q.watch().map((rows) => rows.map(_mapHwSub).toList());
  }

  @override
  Stream<List<HomeworkSubmissionEntity>> watchStudentHomeworkSubmissions(String institutionId, String studentId) {
    final q = _db.select(_db.homeworkSubmissions)
      ..where((t) => t.institutionId.equals(institutionId) & t.studentId.equals(studentId));
    return q.watch().map((rows) => rows.map(_mapHwSub).toList());
  }

  @override
  Future<HomeworkAssignmentEntity> createHomeworkAssignment({
    required String institutionId,
    required String academicYearId,
    String? termId,
    required String academicUnitId,
    required String subjectId,
    required String teacherId,
    required String title,
    String? description,
    required String homeworkType,
    List<Map<String, dynamic>> questions = const <Map<String, dynamic>>[],
    double maxScore = 10.0,
    DateTime? dueAtUtc,
    bool requireGradeApproval = true,
    bool enforceTeacherScope = false,
  }) async {
    final now = DateTime.now().toUtc();
    final hwId = _uuid.v4();
    final activeSess = _activeSession;
    final mustEnforce = enforceTeacherScope ||
        (activeSess != null &&
            activeSess.hasRole('teacher') &&
            !activeSess.hasRole('institution_owner') &&
            !activeSess.hasRole('institution_admin') &&
            !activeSess.hasRole('academic_manager'));

    late final String resolvedTeacherId;
    await _db.transaction<void>(() async {
      if (mustEnforce) {
        final prof = await _assertTeacherAssigned(
          institutionId: institutionId,
          academicYearId: academicYearId,
          academicUnitId: academicUnitId,
          subjectId: subjectId,
          teacherIdOrUserId: teacherId,
        );
        resolvedTeacherId = prof?.userId ?? teacherId;
      } else {
        final prof = await (_db.select(_db.teacherProfiles)
              ..where(
                (t) =>
                    t.institutionId.equals(institutionId) &
                    (t.id.equals(teacherId) | t.userId.equals(teacherId)) &
                    t.deletedAt.isNull(),
              ))
            .getSingleOrNull();
        resolvedTeacherId = prof?.userId ?? teacherId;
      }

      await _db.into(_db.homeworkAssignments).insert(
            HomeworkAssignmentsCompanion.insert(
              id: hwId,
              institutionId: institutionId,
              academicYearId: academicYearId,
              termId: Value(termId),
              academicUnitId: academicUnitId,
              subjectId: subjectId,
              teacherId: resolvedTeacherId,
              title: title.trim(),
              description: Value(description?.trim()),
              homeworkType: Value(homeworkType),
              questionsJson: Value(jsonEncode(questions)),
              maxScore: Value(maxScore),
              dueAt: Value(dueAtUtc),
              requireGradeApproval: Value(requireGradeApproval),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await _db.enqueueOutboxChange(
        entityType: 'homework_assignments',
        entityId: hwId,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': hwId,
          'institution_id': institutionId,
          'academic_year_id': academicYearId,
          'term_id': termId,
          'academic_unit_id': academicUnitId,
          'subject_id': subjectId,
          'teacher_id': resolvedTeacherId,
          'title': title.trim(),
          'description': description?.trim(),
          'homework_type': homeworkType,
          'questions_json': questions,
          'max_score': maxScore,
          'due_at': dueAtUtc?.toIso8601String(),
          'require_grade_approval': requireGradeApproval,
          'is_published': true,
          'updated_at': now.toIso8601String(),
        },
      );
    });

    return HomeworkAssignmentEntity(
      id: hwId,
      institutionId: institutionId,
      academicYearId: academicYearId,
      termId: termId,
      academicUnitId: academicUnitId,
      subjectId: subjectId,
      teacherId: resolvedTeacherId,
      title: title.trim(),
      description: description?.trim(),
      homeworkType: homeworkType,
      questions: questions,
      maxScore: maxScore,
      dueAtUtc: dueAtUtc,
      requireGradeApproval: requireGradeApproval,
    );
  }

  @override
  Future<HomeworkSubmissionEntity> submitHomework({
    required String institutionId,
    required String homeworkId,
    required String studentId,
    required String completionStatus,
    Map<String, dynamic> answers = const <String, dynamic>{},
    String? attachmentPath,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final hw = await (_db.select(_db.homeworkAssignments)..where((t) => t.id.equals(homeworkId)))
          .getSingle();
      final existing = await (_db.select(_db.homeworkSubmissions)
            ..where((t) => t.homeworkId.equals(homeworkId) & t.studentId.equals(studentId)))
          .getSingleOrNull();

      // Auto-grade ONLY electronic objective MCQ/True-False questions when present;
      // NEVER auto-assign 0 to ungraded/paper/written submissions!
      double? autoScore;
      final questions = _decodeQuestions(hw.questionsJson);
      if (hw.homeworkType == 'electronic' && questions.isNotEmpty && answers.isNotEmpty) {
        double earned = 0;
        var hasObjective = false;
        for (var i = 0; i < questions.length; i++) {
          final q = questions[i];
          final correct = q['correct_option']?.toString().trim().toUpperCase();
          final marks = (q['marks'] as num?)?.toDouble() ?? (hw.maxScore / questions.length);
          if (correct != null && correct.isNotEmpty) {
            hasObjective = true;
            final given = answers['${i + 1}']?.toString().trim().toUpperCase();
            if (given == correct) earned += marks;
          }
        }
        if (hasObjective) {
          autoScore = earned.clamp(0.0, hw.maxScore);
        }
      }

      final subId = existing?.id ?? _uuid.v4();
      final resolvedAttachment = attachmentPath ?? existing?.attachmentPath;
      await _db.into(_db.homeworkSubmissions).insertOnConflictUpdate(
            HomeworkSubmissionsCompanion.insert(
              id: subId,
              institutionId: institutionId,
              homeworkId: homeworkId,
              studentId: studentId,
              completionStatus: Value(completionStatus),
              gradingStatus: const Value('pending_review'),
              answersJson: Value(jsonEncode(answers)),
              attachmentPath: Value(resolvedAttachment),
              submittedAt: Value(now),
              // Keep awardedScore NULL until teacher grades/approves!
              awardedScore: const Value(null),
              autoGradedScore: Value(autoScore),
              createdAt: existing?.createdAt ?? now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      await _db.enqueueOutboxChange(
        entityType: 'homework_submissions',
        entityId: subId,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': subId,
          'institution_id': institutionId,
          'homework_id': homeworkId,
          'student_id': studentId,
          'completion_status': completionStatus,
          'grading_status': 'pending_review',
          'answers_json': answers,
          'attachment_storage_path': resolvedAttachment,
          'submitted_at': now.toIso8601String(),
          'awarded_score': null,
          'auto_graded_score': autoScore,
          'updated_at': now.toIso8601String(),
        },
      );

      return HomeworkSubmissionEntity(
        id: subId,
        institutionId: institutionId,
        homeworkId: homeworkId,
        studentId: studentId,
        completionStatus: completionStatus,
        gradingStatus: 'pending_review',
        answers: answers,
        attachmentPath: resolvedAttachment,
        submittedAtUtc: now,
        awardedScore: null,
        autoGradedScore: autoScore,
      );
    });
  }

  @override
  Future<HomeworkSubmissionEntity> gradeHomeworkSubmission({
    required String submissionId,
    required double awardedScore,
    required String gradingStatus,
    String? teacherFeedback,
    required String actorUserId,
    bool enforceTeacherScope = false,
  }) async {
    final now = DateTime.now().toUtc();
    final activeSess = _activeSession;
    final mustEnforce = enforceTeacherScope ||
        (activeSess != null &&
            activeSess.hasRole('teacher') &&
            !activeSess.hasRole('institution_owner') &&
            !activeSess.hasRole('institution_admin') &&
            !activeSess.hasRole('academic_manager'));

    return _db.transaction(() async {
      final sub = await (_db.select(_db.homeworkSubmissions)..where((t) => t.id.equals(submissionId)))
          .getSingle();
      final hw = await (_db.select(_db.homeworkAssignments)..where((t) => t.id.equals(sub.homeworkId)))
          .getSingle();

      if (mustEnforce) {
        await _assertTeacherAssigned(
          institutionId: hw.institutionId,
          academicYearId: hw.academicYearId,
          academicUnitId: hw.academicUnitId,
          subjectId: hw.subjectId,
          teacherIdOrUserId: actorUserId,
        );
      }

      if (awardedScore < 0 || awardedScore > hw.maxScore) {
        throw RangeError('الدرجة ($awardedScore) يجب أن تكون بين 0 و ${hw.maxScore}.');
      }

      final isApproved = gradingStatus == 'approved';
      await (_db.update(_db.homeworkSubmissions)..where((t) => t.id.equals(submissionId))).write(
        HomeworkSubmissionsCompanion(
          awardedScore: Value(awardedScore),
          gradingStatus: Value(gradingStatus),
          teacherFeedback: Value(teacherFeedback),
          gradedBy: Value(actorUserId),
          gradedAt: Value(now),
          approvedBy: Value(isApproved ? actorUserId : sub.approvedBy),
          approvedAt: Value(isApproved ? now : sub.approvedAt),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      final updated = await (_db.select(_db.homeworkSubmissions)
            ..where((t) => t.id.equals(submissionId)))
          .getSingle();

      await _db.enqueueOutboxChange(
        entityType: 'homework_submissions',
        entityId: submissionId,
        operation: 'UPSERT',
        institutionId: updated.institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': updated.id,
          'institution_id': updated.institutionId,
          'homework_id': updated.homeworkId,
          'student_id': updated.studentId,
          'completion_status': updated.completionStatus,
          'grading_status': updated.gradingStatus,
          'awarded_score': updated.awardedScore,
          'auto_graded_score': updated.autoGradedScore,
          'teacher_feedback': updated.teacherFeedback,
          'graded_by': updated.gradedBy,
          'graded_at': updated.gradedAt?.toUtc().toIso8601String(),
          'approved_by': updated.approvedBy,
          'approved_at': updated.approvedAt?.toUtc().toIso8601String(),
          'updated_at': now.toIso8601String(),
        },
      );

      return _mapHwSub(updated);
    });
  }

  // --------------------------------------------------------------------------
  // 5. Student Notes (Privacy-Aware)
  // --------------------------------------------------------------------------
  @override
  Stream<List<StudentNoteEntity>> watchStudentNotes(
    String institutionId, {
    String? studentId,
    bool includeAdminOnly = false,
    bool guardianOrStudentOnly = false,
    bool isStudentRole = false,
  }) {
    final q = _db.select(_db.studentNotes)
      ..where((t) {
        var pred = t.institutionId.equals(institutionId) & t.deletedAt.isNull();
        if (studentId != null) pred = pred & t.studentId.equals(studentId);
        if (guardianOrStudentOnly) {
          if (isStudentRole) {
            pred = pred & t.privacyLevel.equals('student_and_guardian');
          } else {
            pred = pred &
                (t.privacyLevel.equals('guardian_visible') |
                    t.privacyLevel.equals('student_and_guardian'));
          }
        } else if (!includeAdminOnly) {
          pred = pred & t.privacyLevel.isNotValue('admin_only');
        }
        return pred;
      })
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]);
    return q.watch().map((rows) => rows.map(_mapNote).toList());
  }

  @override
  Future<StudentNoteEntity> addStudentNote({
    required String institutionId,
    required String studentId,
    required String authorUserId,
    required String noteType,
    required String privacyLevel,
    required String title,
    required String body,
  }) async {
    final now = DateTime.now().toUtc();
    final id = _uuid.v4();
    await _db.transaction<void>(() async {
      await _db.into(_db.studentNotes).insert(
            StudentNotesCompanion.insert(
              id: id,
              institutionId: institutionId,
              studentId: studentId,
              authorUserId: authorUserId,
              noteType: Value(noteType),
              privacyLevel: Value(privacyLevel),
              title: title.trim(),
              body: body.trim(),
              createdAt: now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
      await _db.enqueueOutboxChange(
        entityType: 'student_notes',
        entityId: id,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': id,
          'institution_id': institutionId,
          'student_id': studentId,
          'author_user_id': authorUserId,
          'note_type': noteType,
          'privacy_level': privacyLevel,
          'title': title.trim(),
          'body': body.trim(),
          'updated_at': now.toIso8601String(),
        },
      );
      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: authorUserId,
        actorRole: 'staff',
        action: 'STUDENT_NOTE_CREATED',
        entityType: 'student_notes',
        entityId: id,
        metadata: <String, dynamic>{'student_id': studentId, 'privacy_level': privacyLevel},
      );
    });
    return StudentNoteEntity(
      id: id,
      institutionId: institutionId,
      studentId: studentId,
      authorUserId: authorUserId,
      noteType: noteType,
      privacyLevel: privacyLevel,
      title: title.trim(),
      body: body.trim(),
      createdAtUtc: now,
    );
  }

  // --------------------------------------------------------------------------
  // 6. Central Notification Center
  // --------------------------------------------------------------------------
  @override
  Stream<List<AppNotificationEntity>> watchNotifications(String institutionId, String userId) {
    final q = _db.select(_db.appNotifications)
      ..where((t) => t.institutionId.equals(institutionId) & t.userId.equals(userId))
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]);
    return q.watch().map((rows) => rows.map(_mapNotif).toList());
  }

  @override
  Stream<int> watchUnreadNotificationsCount(String institutionId, String userId) {
    final countExp = _db.appNotifications.id.count();
    final q = _db.selectOnly(_db.appNotifications)
      ..addColumns([countExp])
      ..where(
        _db.appNotifications.institutionId.equals(institutionId) &
            _db.appNotifications.userId.equals(userId) &
            _db.appNotifications.isRead.equals(false),
      );
    return q.watchSingle().map((r) => r.read(countExp) ?? 0);
  }

  @override
  Future<void> markNotificationRead(String notificationId) async {
    final now = DateTime.now().toUtc();
    await _db.transaction<void>(() async {
      final row = await (_db.select(_db.appNotifications)
            ..where((t) => t.id.equals(notificationId)))
          .getSingleOrNull();
      if (row == null) return;
      await (_db.update(_db.appNotifications)..where((t) => t.id.equals(notificationId))).write(
        AppNotificationsCompanion(
          isRead: const Value(true),
          readAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );
      await _db.enqueueOutboxChange(
        entityType: 'notifications',
        entityId: notificationId,
        operation: 'UPSERT',
        institutionId: row.institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': row.id,
          'institution_id': row.institutionId,
          'user_id': row.userId,
          'student_id': row.studentId,
          'event_type': row.eventType,
          'title': row.title,
          'body': row.body,
          'deep_link_route': row.deepLinkRoute,
          'dedup_key': row.dedupKey,
          'is_read': true,
          'read_at': now.toIso8601String(),
          'created_at': row.createdAt.toUtc().toIso8601String(),
        },
      );
    });
  }

  @override
  Future<void> enqueueNotification({
    required String institutionId,
    required String userId,
    String? studentId,
    required String eventType,
    required String title,
    required String body,
    String? deepLinkRoute,
    String? dedupKey,
  }) async {
    final now = DateTime.now().toUtc();
    await _db.transaction<void>(() async {
      if (dedupKey != null) {
        final exists = await (_db.select(_db.appNotifications)
              ..where(
                (t) =>
                    t.institutionId.equals(institutionId) &
                    t.userId.equals(userId) &
                    t.dedupKey.equals(dedupKey),
              ))
            .getSingleOrNull();
        if (exists != null) return;
      }
      final notifId = _uuid.v4();
      await _db.into(_db.appNotifications).insert(
            AppNotificationsCompanion.insert(
              id: notifId,
              institutionId: institutionId,
              userId: userId,
              studentId: Value(studentId),
              eventType: eventType,
              title: title,
              body: body,
              deepLinkRoute: Value(deepLinkRoute),
              dedupKey: Value(dedupKey),
              createdAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
      await _db.enqueueOutboxChange(
        entityType: 'notifications',
        entityId: notifId,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': notifId,
          'institution_id': institutionId,
          'user_id': userId,
          'student_id': studentId,
          'event_type': eventType,
          'title': title,
          'body': body,
          'deep_link_route': deepLinkRoute,
          'dedup_key': dedupKey,
          'is_read': false,
          'created_at': now.toIso8601String(),
        },
      );
    });
  }

  // --------------------------------------------------------------------------
  // 7. Student Tuition Fees (Separated from SaaS Billing + Maker-Checker + Immutability)
  // --------------------------------------------------------------------------
  @override
  Stream<List<StudentFeeAccountEntity>> watchFeeAccounts(String institutionId) {
    final q = _db.select(_db.studentFeeAccounts)
      ..where((t) => t.institutionId.equals(institutionId))
      ..orderBy([(t) => OrderingTerm.desc(t.balanceDue)]);
    return q.watch().map((rows) => rows.map(_mapFeeAccount).toList());
  }

  @override
  Stream<List<StudentFeePaymentEntity>> watchFeePayments(String institutionId, {String? studentId}) {
    final q = _db.select(_db.studentFeePayments)
      ..where((t) {
        final base = t.institutionId.equals(institutionId);
        return studentId == null ? base : (base & t.studentId.equals(studentId));
      })
      ..orderBy([(t) => OrderingTerm.desc(t.paidAt)]);
    return q.watch().map((rows) => rows.map(_mapFeePayment).toList());
  }

  @override
  Future<StudentFeeAccountEntity> upsertStudentFeeAccount({
    required String institutionId,
    required String studentId,
    required String academicYearId,
    String currencyCode = 'YER',
    double addChargeAmount = 0.0,
    double addDiscountAmount = 0.0,
    bool? isExempted,
    String? exemptionReason,
    required String actorUserId,
  }) async {
    if (!addChargeAmount.isFinite || addChargeAmount < 0) {
      throw ArgumentError('مبلغ الرسوم المضافة يجب أن يكون صفراً أو موجباً.');
    }
    if (!addDiscountAmount.isFinite || addDiscountAmount < 0) {
      throw ArgumentError('مبلغ الخصم يجب أن يكون صفراً أو موجباً.');
    }
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final existing = await (_db.select(_db.studentFeeAccounts)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.studentId.equals(studentId) &
                  t.academicYearId.equals(academicYearId),
            ))
          .getSingleOrNull();

      final acctId = existing?.id ?? _uuid.v4();
      final totalCharged = (existing?.totalCharged ?? 0.0) + addChargeAmount;
      final totalDiscounts = (existing?.totalDiscounts ?? 0.0) + addDiscountAmount;
      final totalPaid = existing?.totalPaid ?? 0.0;
      final exempted = isExempted ?? existing?.isExempted ?? false;
      final balance = (totalCharged - totalDiscounts) - totalPaid;
      final status = exempted ? 'exempted' : (balance <= 0 ? 'clear' : 'partial');

      final resolvedExemptReason = exemptionReason ?? existing?.exemptionReason;
      await _db.into(_db.studentFeeAccounts).insertOnConflictUpdate(
            StudentFeeAccountsCompanion.insert(
              id: acctId,
              institutionId: institutionId,
              studentId: studentId,
              academicYearId: academicYearId,
              currencyCode: Value(currencyCode),
              totalCharged: Value(totalCharged),
              totalDiscounts: Value(totalDiscounts),
              totalPaid: Value(totalPaid),
              balanceDue: Value(balance),
              accountStatus: Value(status),
              isExempted: Value(exempted),
              exemptionReason: Value(resolvedExemptReason),
              createdAt: existing?.createdAt ?? now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      await _db.enqueueOutboxChange(
        entityType: 'student_fee_accounts',
        entityId: acctId,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': acctId,
          'institution_id': institutionId,
          'student_id': studentId,
          'academic_year_id': academicYearId,
          'currency_code': currencyCode,
          'total_charged': totalCharged,
          'total_discounts': totalDiscounts,
          'total_paid': totalPaid,
          'balance_due': balance,
          'account_status': status,
          'is_exempted': exempted,
          'exemption_reason': resolvedExemptReason,
          'updated_at': now.toIso8601String(),
        },
      );

      if (exempted || balance <= 0) {
        final activeHolds = await (_db.select(_db.studentResultHolds)
              ..where(
                (t) =>
                    t.institutionId.equals(institutionId) &
                    t.studentId.equals(studentId) &
                    t.holdStatus.equals('active'),
              ))
            .get();
        if (activeHolds.isNotEmpty) {
          await (_db.update(_db.studentResultHolds)
                ..where(
                  (t) =>
                      t.institutionId.equals(institutionId) &
                      t.studentId.equals(studentId) &
                      t.holdStatus.equals('active'),
                ))
              .write(
            StudentResultHoldsCompanion(
              holdStatus: const Value('released'),
              releasedBy: Value(actorUserId),
              releasedAt: Value(now),
              updatedAt: Value(now),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
          for (final h in activeHolds) {
            await _db.enqueueOutboxChange(
              entityType: 'student_result_holds',
              entityId: h.id,
              operation: 'UPSERT',
              institutionId: institutionId,
              timestampUtc: now,
              supabasePayload: <String, dynamic>{
                'id': h.id,
                'institution_id': institutionId,
                'student_id': studentId,
                'hold_status': 'released',
                'released_by': actorUserId,
                'released_at': now.toIso8601String(),
                'updated_at': now.toIso8601String(),
              },
            );
          }
        }
      }

      return StudentFeeAccountEntity(
        id: acctId,
        institutionId: institutionId,
        studentId: studentId,
        academicYearId: academicYearId,
        currencyCode: currencyCode,
        totalCharged: totalCharged,
        totalDiscounts: totalDiscounts,
        totalPaid: totalPaid,
        balanceDue: balance,
        accountStatus: status,
        isExempted: exempted,
        exemptionReason: exemptionReason ?? existing?.exemptionReason,
      );
    });
  }

  @override
  Future<StudentFeePaymentEntity> recordTuitionPayment({
    required String institutionId,
    required String accountId,
    required String studentId,
    required double amount,
    String currencyCode = 'YER',
    required String paymentMethod,
    String? bankName,
    String? transferReference,
    String? notes,
    required String recordedBy,
  }) async {
    if (!amount.isFinite || amount <= 0) throw ArgumentError('مبلغ الدفعة يجب أن يكون أكبر من صفر.');
    final now = DateTime.now().toUtc();
    final payId = _uuid.v4();
    await _db.transaction<void>(() async {
      final acctCheck = await (_db.select(_db.studentFeeAccounts)
            ..where(
              (t) =>
                  t.id.equals(accountId) &
                  t.institutionId.equals(institutionId) &
                  t.studentId.equals(studentId),
            ))
          .getSingleOrNull();
      if (acctCheck == null) {
        throw StateError('FEE_ACCOUNT_OWNERSHIP_MISMATCH: الحساب المالي لا يتطابق مع الطالب أو المؤسسة.');
      }
      final idemKey = 'pay_$payId';
      await _db.into(_db.studentFeePayments).insert(
            StudentFeePaymentsCompanion.insert(
              id: payId,
              institutionId: institutionId,
              accountId: accountId,
              studentId: studentId,
              amount: amount,
              currencyCode: Value(currencyCode),
              paymentMethod: Value(paymentMethod),
              paymentStatus: const Value('submitted'),
              bankName: Value(bankName),
              transferReference: Value(transferReference),
              recordedBy: recordedBy,
              idempotencyKey: Value(idemKey),
              notes: Value(notes),
              paidAt: now,
              createdAt: now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
      await _db.enqueueOutboxChange(
        entityType: 'student_fee_payments',
        entityId: payId,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': payId,
          'institution_id': institutionId,
          'account_id': accountId,
          'student_id': studentId,
          'amount': amount,
          'currency_code': currencyCode,
          'payment_method': paymentMethod,
          'payment_status': 'submitted',
          'bank_name': bankName,
          'transfer_reference': transferReference,
          'recorded_by': recordedBy,
          'idempotency_key': idemKey,
          'notes': notes,
          'paid_at': now.toIso8601String(),
          'updated_at': now.toIso8601String(),
        },
      );
      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: recordedBy,
        actorRole: 'accountant',
        action: 'TUITION_PAYMENT_RECORDED',
        entityType: 'student_fee_payments',
        entityId: payId,
        metadata: <String, dynamic>{'amount': amount, 'currency': currencyCode, 'method': paymentMethod},
      );
    });
    final row = await (_db.select(_db.studentFeePayments)..where((t) => t.id.equals(payId))).getSingle();
    return _mapFeePayment(row);
  }

  @override
  Future<StudentFeePaymentEntity> verifyTuitionPayment({
    required String paymentId,
    required String verifierUserId,
    required bool isInstitutionOwner,
    required bool approve,
    String? reason,
  }) async {
    final now = DateTime.now().toUtc();
    final pay = await (_db.select(_db.studentFeePayments)..where((t) => t.id.equals(paymentId)))
        .getSingle();
    if (pay.paymentStatus != 'pending' && pay.paymentStatus != 'submitted') {
      throw StateError('هذه الدفعة معتمدة أو مغلقة مسبقاً ولا يمكن تعديلها.');
    }
    if (approve && pay.recordedBy == verifierUserId && !isInstitutionOwner) {
      throw StateError('ضابط الفصل المالي (Maker-Checker): لا يمكن لمسجّل الدفعة اعتمادها بنفسه.');
    }

    final commandPayload = <String, dynamic>{
      'institution_id': pay.institutionId,
      'payment_id': paymentId,
      'approve': approve,
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
      'idempotency_key': 'verify:$paymentId:$approve',
    };

    var serverConfirmed = false;
    String? serverReceipt;
    final session = _activeSession;
    if (_gateway != null && session != null && session.hasCloudToken) {
      _bindSessionContext(session);
      try {
        final resp = await _gateway.workflows.invokeWorkflow(
          workflowName: 'tuition-verify-payment',
          payload: commandPayload,
          accessToken: session.accessToken!,
        );
        serverConfirmed = true;
        final resObj = resp['result'];
        if (resObj is Map<String, dynamic>) {
          serverReceipt = resObj['receipt_number']?.toString();
        }
      } catch (e) {
        if (!_isTransientNetworkError(e)) rethrow;
      }
    }

    // With cloud gateway configured but offline: NEVER issue final receipt or mutate balance!
    if (_hasCloudGateway && !serverConfirmed) {
      await _db.transaction<void>(() async {
        await (_db.update(_db.studentFeePayments)..where((t) => t.id.equals(paymentId))).write(
          StudentFeePaymentsCompanion(
            paymentStatus: Value(approve ? 'pending_server_verification' : 'pending_server_rejection'),
            rejectionReason: Value(approve ? null : reason),
            updatedAt: Value(now),
            syncStatus: const Value(SyncStateValues.pending),
          ),
        );
        await _db.enqueueServerCommand(
          functionName: 'tuition-verify-payment',
          requestId: 'verify:$paymentId',
          institutionId: pay.institutionId,
          body: commandPayload,
          timestampUtc: now,
        );
      });
      final queued = await (_db.select(_db.studentFeePayments)..where((t) => t.id.equals(paymentId)))
          .getSingle();
      return _mapFeePayment(queued);
    }

    final syncState = serverConfirmed ? SyncStateValues.synced : SyncStateValues.pending;
    return _db.transaction(() async {
      final receipt = approve
          ? (serverReceipt ??
              'RCP-${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}-${pay.id.substring(0, 6).toUpperCase()}')
          : null;

      await (_db.update(_db.studentFeePayments)..where((t) => t.id.equals(paymentId))).write(
        StudentFeePaymentsCompanion(
          paymentStatus: Value(approve ? 'verified' : 'rejected'),
          receiptNumber: Value(receipt),
          verifiedBy: Value(verifierUserId),
          verifiedAt: Value(now),
          rejectionReason: Value(approve ? null : reason),
          updatedAt: Value(now),
          syncStatus: Value(syncState),
        ),
      );

      if (approve) {
        final acct = await (_db.select(_db.studentFeeAccounts)..where((t) => t.id.equals(pay.accountId)))
            .getSingle();
        final newPaid = acct.totalPaid + pay.amount;
        final newBalance = (acct.totalCharged - acct.totalDiscounts) - newPaid;
        final nextStatus = acct.isExempted ? 'exempted' : (newBalance <= 0 ? 'clear' : 'partial');

        await (_db.update(_db.studentFeeAccounts)..where((t) => t.id.equals(acct.id))).write(
          StudentFeeAccountsCompanion(
            totalPaid: Value(newPaid),
            balanceDue: Value(newBalance),
            accountStatus: Value(nextStatus),
            updatedAt: Value(now),
            syncStatus: Value(syncState),
          ),
        );

        if (newBalance <= 0) {
          await (_db.update(_db.studentResultHolds)
                ..where(
                  (t) =>
                      t.institutionId.equals(pay.institutionId) &
                      t.studentId.equals(pay.studentId) &
                      t.holdStatus.equals('active'),
                ))
              .write(
            StudentResultHoldsCompanion(
              holdStatus: const Value('released'),
              releasedBy: Value(verifierUserId),
              releasedAt: Value(now),
              updatedAt: Value(now),
              syncStatus: Value(syncState),
            ),
          );
        }
      }

      if (!serverConfirmed) {
        await _db.enqueueServerCommand(
          functionName: 'tuition-verify-payment',
          requestId: 'verify:$paymentId',
          institutionId: pay.institutionId,
          body: commandPayload,
          timestampUtc: now,
        );
      }

      await _db.appendAuditLog(
        institutionId: pay.institutionId,
        actorUserId: verifierUserId,
        actorRole: isInstitutionOwner ? 'institution_owner' : 'accountant',
        action: approve ? 'TUITION_PAYMENT_VERIFIED' : 'TUITION_PAYMENT_REJECTED',
        entityType: 'student_fee_payments',
        entityId: paymentId,
        reason: reason,
        metadata: <String, dynamic>{
          'receipt_number': receipt,
          'amount': pay.amount,
          'server_confirmed': serverConfirmed,
        },
      );

      final updated = await (_db.select(_db.studentFeePayments)..where((t) => t.id.equals(paymentId)))
          .getSingle();
      return _mapFeePayment(updated);
    });
  }

  // --------------------------------------------------------------------------
  // 8. Optional Fee-Based Result Access Policy & Holds
  // --------------------------------------------------------------------------
  @override
  Stream<ResultAccessPolicyEntity?> watchResultAccessPolicy(String institutionId) {
    final q = _db.select(_db.resultAccessPolicies)
      ..where((t) => t.institutionId.equals(institutionId));
    return q.watchSingleOrNull().map((r) => r == null ? null : _mapPolicy(r));
  }

  @override
  Stream<List<StudentResultHoldEntity>> watchStudentResultHolds(String institutionId) {
    final q = _db.select(_db.studentResultHolds)
      ..where((t) => t.institutionId.equals(institutionId))
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]);
    return q.watch().map((rows) => rows.map(_mapHold).toList());
  }

  @override
  Future<ResultAccessPolicyEntity> saveResultAccessPolicy({
    required String institutionId,
    required String policyMode,
    required double minArrearsAmount,
    List<String> targetExamIds = const <String>[],
    required String bannerMessageAr,
    required String bannerMessageEn,
    required bool isActive,
    required String actorUserId,
  }) async {
    final now = DateTime.now().toUtc();
    final existing = await (_db.select(_db.resultAccessPolicies)
          ..where((t) => t.institutionId.equals(institutionId)))
        .getSingleOrNull();
    final id = existing?.id ?? _uuid.v4();
    await _db.transaction<void>(() async {
      await _db.into(_db.resultAccessPolicies).insertOnConflictUpdate(
            ResultAccessPoliciesCompanion.insert(
              id: id,
              institutionId: institutionId,
              policyMode: Value(policyMode),
              minArrearsAmount: Value(minArrearsAmount),
              targetExamIdsJson: Value(jsonEncode(targetExamIds)),
              bannerMessageAr: Value(bannerMessageAr),
              bannerMessageEn: Value(bannerMessageEn),
              isActive: Value(isActive),
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
      await _db.enqueueOutboxChange(
        entityType: 'result_access_policies',
        entityId: id,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': id,
          'institution_id': institutionId,
          'policy_mode': policyMode,
          'min_arrears_amount': minArrearsAmount,
          'target_exam_ids': targetExamIds,
          'banner_message_ar': bannerMessageAr,
          'banner_message_en': bannerMessageEn,
          'is_active': isActive,
          'updated_by': actorUserId,
          'updated_at': now.toIso8601String(),
        },
      );
      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: actorUserId,
        actorRole: 'institution_admin',
        action: 'RESULT_ACCESS_POLICY_UPDATED',
        entityType: 'result_access_policies',
        entityId: id,
        metadata: <String, dynamic>{'policy_mode': policyMode, 'is_active': isActive, 'threshold': minArrearsAmount},
      );
    });
    return ResultAccessPolicyEntity(
      id: id,
      institutionId: institutionId,
      policyMode: policyMode,
      minArrearsAmount: minArrearsAmount,
      targetExamIds: targetExamIds,
      bannerMessageAr: bannerMessageAr,
      bannerMessageEn: bannerMessageEn,
      isActive: isActive,
    );
  }

  @override
  Future<void> setStudentResultHoldStatus({
    required String institutionId,
    required String studentId,
    String? examId,
    required String holdStatus,
    required String reason,
    required String actorUserId,
  }) async {
    final now = DateTime.now().toUtc();
    final id = _uuid.v4();
    await _db.transaction<void>(() async {
      await _db.into(_db.studentResultHolds).insert(
            StudentResultHoldsCompanion.insert(
              id: id,
              institutionId: institutionId,
              studentId: studentId,
              examId: Value(examId),
              holdStatus: Value(holdStatus),
              reason: reason.trim(),
              createdBy: actorUserId,
              releasedBy: Value(holdStatus != 'active' ? actorUserId : null),
              releasedAt: Value(holdStatus != 'active' ? now : null),
              createdAt: now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
      await _db.enqueueOutboxChange(
        entityType: 'student_result_holds',
        entityId: id,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': id,
          'institution_id': institutionId,
          'student_id': studentId,
          'exam_id': examId,
          'hold_status': holdStatus,
          'reason': reason.trim(),
          'created_by': actorUserId,
          'released_by': holdStatus != 'active' ? actorUserId : null,
          'released_at': holdStatus != 'active' ? now.toIso8601String() : null,
          'updated_at': now.toIso8601String(),
        },
      );
      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: actorUserId,
        actorRole: 'institution_admin',
        action: 'STUDENT_RESULT_HOLD_${holdStatus.toUpperCase()}',
        entityType: 'student_result_holds',
        entityId: id,
        reason: reason,
        metadata: <String, dynamic>{'student_id': studentId, 'exam_id': examId},
      );
    });
  }

  @override
  Future<bool> isStudentResultHeld({
    required String institutionId,
    required String examId,
    required String studentId,
  }) async {
    final holds = await (_db.select(_db.studentResultHolds)
          ..where((t) => t.institutionId.equals(institutionId) & t.studentId.equals(studentId)))
        .get();

    if (holds.any((h) => h.holdStatus == 'exempted' && (h.examId == null || h.examId == examId))) {
      return false;
    }
    if (holds.any((h) => h.holdStatus == 'active' && (h.examId == null || h.examId == examId))) {
      return true;
    }

    final policy = await (_db.select(_db.resultAccessPolicies)
          ..where((t) => t.institutionId.equals(institutionId)))
        .getSingleOrNull();
    if (policy == null || !policy.isActive || policy.policyMode == 'unrestricted' || policy.policyMode == 'warning_banner') {
      return false;
    }

    final accounts = await (_db.select(_db.studentFeeAccounts)
          ..where((t) => t.institutionId.equals(institutionId) & t.studentId.equals(studentId)))
        .get();
    if (accounts.isEmpty || accounts.every((a) => a.isExempted)) return false;

    final totalDue = accounts.fold<double>(
      0.0,
      (sum, a) => sum + (a.isExempted ? 0.0 : (a.balanceDue > 0 ? a.balanceDue : 0.0)),
    );
    if (totalDue <= 0) return false;

    if (policy.policyMode == 'hold_specific_exams') {
      final targets = ResultAccessPolicyEntity.decodeExamIds(policy.targetExamIdsJson);
      return targets.contains(examId);
    }
    if (policy.policyMode == 'custom_threshold') {
      return policy.minArrearsAmount > 0 && totalDue >= policy.minArrearsAmount;
    }
    return false;
  }

  // --------------------------------------------------------------------------
  // 9. Periodic Student Report Summary (Real DB Aggregation)
  // --------------------------------------------------------------------------
  @override
  Future<StudentPeriodicReportSummary> buildStudentPeriodicSummary({
    required String institutionId,
    required String studentId,
  }) async {
    final stu = await (_db.select(_db.students)..where((t) => t.id.equals(studentId))).getSingleOrNull();
    final attRows = await (_db.select(_db.attendanceEntries)
          ..where(
            (t) =>
                t.institutionId.equals(institutionId) &
                t.studentId.equals(studentId) &
                t.approvalStatus.equals('approved'),
          ))
        .get();

    final hwSubs = await (_db.select(_db.homeworkSubmissions)
          ..where((t) => t.institutionId.equals(institutionId) & t.studentId.equals(studentId)))
        .get();
    final approvedGraded = hwSubs.where((s) => s.gradingStatus == 'approved' && s.awardedScore != null).toList();
    double? hwAvg;
    if (approvedGraded.isNotEmpty) {
      double pctSum = 0;
      for (final s in approvedGraded) {
        final hw = await (_db.select(_db.homeworkAssignments)..where((t) => t.id.equals(s.homeworkId)))
            .getSingleOrNull();
        final maxS = (hw?.maxScore ?? 10.0) > 0 ? (hw?.maxScore ?? 10.0) : 10.0;
        pctSum += ((s.awardedScore ?? 0.0) / maxS) * 100.0;
      }
      hwAvg = double.parse((pctSum / approvedGraded.length).toStringAsFixed(1));
    }

    final notes = await (_db.select(_db.studentNotes)
          ..where(
            (t) =>
                t.institutionId.equals(institutionId) &
                t.studentId.equals(studentId) &
                t.deletedAt.isNull() &
                (t.privacyLevel.equals('guardian_visible') | t.privacyLevel.equals('student_and_guardian')),
          ))
        .get();

    final feeAccts = await (_db.select(_db.studentFeeAccounts)
          ..where((t) => t.institutionId.equals(institutionId) & t.studentId.equals(studentId)))
        .get();
    final due = feeAccts.fold<double>(0.0, (sum, a) => sum + (a.isExempted ? 0.0 : a.balanceDue));

    return StudentPeriodicReportSummary(
      studentId: studentId,
      studentName: stu?.fullName ?? studentId,
      presentDays: attRows.where((r) => r.status == 'present').length,
      absentDays: attRows.where((r) => r.status == 'absent').length,
      lateDays: attRows.where((r) => r.status == 'late').length,
      excusedDays: attRows.where((r) => r.status == 'excused').length,
      homeworkAssigned: hwSubs.length,
      homeworkSubmitted: hwSubs.where((s) => s.completionStatus != 'not_started' && s.completionStatus != 'not_submitted').length,
      homeworkAveragePercent: hwAvg,
      visibleNotesCount: notes.length,
      feeBalanceDue: due,
    );
  }

  // --------------------------------------------------------------------------
  // 10. WhatsApp Settings (Public Metadata ONLY — ZERO secrets in Flutter!)
  // --------------------------------------------------------------------------
  @override
  Stream<WhatsappConfigEntity?> watchWhatsappConfig(String institutionId) {
    final q = _db.select(_db.whatsappConfigs)..where((t) => t.institutionId.equals(institutionId));
    return q.watchSingleOrNull().map((r) => r == null ? null : _mapWa(r));
  }

  @override
  Future<WhatsappConfigEntity> saveWhatsappConfig({
    required String institutionId,
    required String providerMode,
    String? phoneNumberId,
    String? wabaId,
    String? displayPhone,
    required bool isEnabled,
    int dailyRateLimit = 500,
  }) async {
    final now = DateTime.now().toUtc();
    final existing = await (_db.select(_db.whatsappConfigs)
          ..where((t) => t.institutionId.equals(institutionId)))
        .getSingleOrNull();
    final id = existing?.id ?? _uuid.v4();
    await _db.transaction<void>(() async {
      await _db.into(_db.whatsappConfigs).insertOnConflictUpdate(
            WhatsappConfigsCompanion.insert(
              id: id,
              institutionId: institutionId,
              providerMode: Value(providerMode),
              phoneNumberId: Value(phoneNumberId),
              wabaId: Value(wabaId),
              displayPhone: Value(displayPhone),
              isEnabled: Value(isEnabled),
              dailyRateLimit: Value(dailyRateLimit),
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
      await _db.enqueueOutboxChange(
        entityType: 'whatsapp_institution_configs',
        entityId: id,
        operation: 'UPSERT',
        institutionId: institutionId,
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': id,
          'institution_id': institutionId,
          'provider_mode': providerMode,
          'phone_number_id': phoneNumberId,
          'waba_id': wabaId,
          'display_phone': displayPhone,
          'is_enabled': isEnabled,
          'daily_rate_limit': dailyRateLimit,
          'updated_at': now.toIso8601String(),
        },
      );
    });
    return WhatsappConfigEntity(
      id: id,
      institutionId: institutionId,
      providerMode: providerMode,
      phoneNumberId: phoneNumberId,
      wabaId: wabaId,
      displayPhone: displayPhone,
      isEnabled: isEnabled,
      dailyRateLimit: dailyRateLimit,
    );
  }

  // Mappers
  TimetableSlotEntity _mapSlot(TimetableSlotRow r) => TimetableSlotEntity(
        id: r.id,
        institutionId: r.institutionId,
        academicYearId: r.academicYearId,
        termId: r.termId,
        academicUnitId: r.academicUnitId,
        subjectId: r.subjectId,
        teacherId: r.teacherId,
        dayOfWeek: r.dayOfWeek,
        periodNumber: r.periodNumber,
        startTime: r.startTime,
        endTime: r.endTime,
        roomName: r.roomName,
        isActive: r.isActive,
      );

  AttendanceSessionEntity _mapSession(AttendanceSessionRow r) => AttendanceSessionEntity(
        id: r.id,
        institutionId: r.institutionId,
        academicYearId: r.academicYearId,
        academicUnitId: r.academicUnitId,
        attendanceMode: r.attendanceMode,
        timetableSlotId: r.timetableSlotId,
        subjectId: r.subjectId,
        teacherId: r.teacherId,
        attendanceDateIso: r.attendanceDateIso,
        approvalStatus: r.approvalStatus,
        recordedBy: r.recordedBy,
        approvedBy: r.approvedBy,
        approvedAtUtc: r.approvedAt?.toUtc(),
        notes: r.notes,
      );

  AttendanceEntryEntity _mapEntry(AttendanceEntryRow r) => AttendanceEntryEntity(
        id: r.id,
        institutionId: r.institutionId,
        sessionId: r.sessionId,
        attendanceMode: r.attendanceMode,
        timetableSlotId: r.timetableSlotId,
        studentId: r.studentId,
        academicUnitId: r.academicUnitId,
        attendanceDateIso: r.attendanceDateIso,
        status: r.status,
        inheritedFromDaily: r.inheritedFromDaily,
        reason: r.reason,
        recordedBy: r.recordedBy,
        approvalStatus: r.approvalStatus,
      );

  static List<Map<String, dynamic>> _decodeQuestions(String raw) {
    try {
      final list = jsonDecode(raw);
      if (list is List) return list.whereType<Map<String, dynamic>>().toList();
    } catch (_) {}
    return const <Map<String, dynamic>>[];
  }

  static Map<String, dynamic> _decodeMap(String raw) {
    try {
      final m = jsonDecode(raw);
      if (m is Map<String, dynamic>) return m;
    } catch (_) {}
    return const <String, dynamic>{};
  }

  HomeworkAssignmentEntity _mapHw(HomeworkAssignmentRow r) => HomeworkAssignmentEntity(
        id: r.id,
        institutionId: r.institutionId,
        academicYearId: r.academicYearId,
        termId: r.termId,
        academicUnitId: r.academicUnitId,
        subjectId: r.subjectId,
        teacherId: r.teacherId,
        title: r.title,
        description: r.description,
        homeworkType: r.homeworkType,
        questions: _decodeQuestions(r.questionsJson),
        maxScore: r.maxScore,
        dueAtUtc: r.dueAt?.toUtc(),
        allowLateSubmission: r.allowLateSubmission,
        requireGradeApproval: r.requireGradeApproval,
        isPublished: r.isPublished,
      );

  HomeworkSubmissionEntity _mapHwSub(HomeworkSubmissionRow r) => HomeworkSubmissionEntity(
        id: r.id,
        institutionId: r.institutionId,
        homeworkId: r.homeworkId,
        studentId: r.studentId,
        completionStatus: r.completionStatus,
        gradingStatus: r.gradingStatus,
        answers: _decodeMap(r.answersJson),
        attachmentPath: r.attachmentPath,
        submittedAtUtc: r.submittedAt?.toUtc(),
        awardedScore: r.awardedScore,
        autoGradedScore: r.autoGradedScore,
        teacherFeedback: r.teacherFeedback,
        gradedBy: r.gradedBy,
        gradedAtUtc: r.gradedAt?.toUtc(),
        approvedBy: r.approvedBy,
        approvedAtUtc: r.approvedAt?.toUtc(),
      );

  StudentNoteEntity _mapNote(StudentNoteRow r) => StudentNoteEntity(
        id: r.id,
        institutionId: r.institutionId,
        studentId: r.studentId,
        authorUserId: r.authorUserId,
        noteType: r.noteType,
        privacyLevel: r.privacyLevel,
        title: r.title,
        body: r.body,
        createdAtUtc: r.createdAt.toUtc(),
      );

  AppNotificationEntity _mapNotif(AppNotificationRow r) => AppNotificationEntity(
        id: r.id,
        institutionId: r.institutionId,
        userId: r.userId,
        studentId: r.studentId,
        eventType: r.eventType,
        title: r.title,
        body: r.body,
        deepLinkRoute: r.deepLinkRoute,
        dedupKey: r.dedupKey,
        isRead: r.isRead,
        readAtUtc: r.readAt?.toUtc(),
        createdAtUtc: r.createdAt.toUtc(),
      );

  StudentFeeAccountEntity _mapFeeAccount(StudentFeeAccountRow r) => StudentFeeAccountEntity(
        id: r.id,
        institutionId: r.institutionId,
        studentId: r.studentId,
        academicYearId: r.academicYearId,
        currencyCode: r.currencyCode,
        totalCharged: r.totalCharged,
        totalDiscounts: r.totalDiscounts,
        totalPaid: r.totalPaid,
        balanceDue: r.balanceDue,
        accountStatus: r.accountStatus,
        isExempted: r.isExempted,
        exemptionReason: r.exemptionReason,
      );

  StudentFeePaymentEntity _mapFeePayment(StudentFeePaymentRow r) => StudentFeePaymentEntity(
        id: r.id,
        institutionId: r.institutionId,
        accountId: r.accountId,
        studentId: r.studentId,
        amount: r.amount,
        currencyCode: r.currencyCode,
        paymentMethod: r.paymentMethod,
        paymentStatus: r.paymentStatus,
        receiptNumber: r.receiptNumber,
        bankName: r.bankName,
        transferReference: r.transferReference,
        recordedBy: r.recordedBy,
        verifiedBy: r.verifiedBy,
        verifiedAtUtc: r.verifiedAt?.toUtc(),
        rejectionReason: r.rejectionReason,
        notes: r.notes,
        paidAtUtc: r.paidAt.toUtc(),
      );

  ResultAccessPolicyEntity _mapPolicy(ResultAccessPolicyRow r) => ResultAccessPolicyEntity(
        id: r.id,
        institutionId: r.institutionId,
        policyMode: r.policyMode,
        minArrearsAmount: r.minArrearsAmount,
        targetExamIds: ResultAccessPolicyEntity.decodeExamIds(r.targetExamIdsJson),
        bannerMessageAr: r.bannerMessageAr,
        bannerMessageEn: r.bannerMessageEn,
        isActive: r.isActive,
      );

  StudentResultHoldEntity _mapHold(StudentResultHoldRow r) => StudentResultHoldEntity(
        id: r.id,
        institutionId: r.institutionId,
        studentId: r.studentId,
        examId: r.examId,
        holdStatus: r.holdStatus,
        reason: r.reason,
        createdBy: r.createdBy,
        releasedBy: r.releasedBy,
        releasedAtUtc: r.releasedAt?.toUtc(),
      );

  WhatsappConfigEntity _mapWa(WhatsappConfigRow r) => WhatsappConfigEntity(
        id: r.id,
        institutionId: r.institutionId,
        providerMode: r.providerMode,
        phoneNumberId: r.phoneNumberId,
        wabaId: r.wabaId,
        displayPhone: r.displayPhone,
        isEnabled: r.isEnabled,
        dailyRateLimit: r.dailyRateLimit,
      );
}
