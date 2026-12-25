import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../../database/app_database.dart';
import '../../../../database/tables/core_tables.dart';
import '../../domain/entities/institutional_entities.dart';
import '../../domain/repositories/institutional_repository.dart';

/// Transactional Drift implementation of [InstitutionalRepository] with outbox enqueueing & audit logging.
class DriftInstitutionalRepository implements InstitutionalRepository {
  final AppDatabase _db;
  static const Uuid _uuid = Uuid();

  const DriftInstitutionalRepository(this._db);

  // --------------------------------------------------------------------------
  // Academic Years & Terms
  // --------------------------------------------------------------------------

  @override
  Stream<List<AcademicYearEntity>> watchAcademicYears(String institutionId) {
    final q = _db.select(_db.academicYears)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.desc(t.isCurrent), (t) => OrderingTerm.desc(t.startDateIso)]);
    return q.watch().map((rows) => rows.map(_mapYear).toList());
  }

  @override
  Future<AcademicYearEntity> upsertAcademicYear({
    String? id,
    required String institutionId,
    required String name,
    required String startDateIso,
    required String endDateIso,
    bool isCurrent = false,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      if (isCurrent) {
        await (_db.update(_db.academicYears)
              ..where((t) => t.institutionId.equals(institutionId) & t.isCurrent.equals(true)))
            .write(AcademicYearsCompanion(isCurrent: const Value(false), updatedAt: Value(now)));
      }
      final existing = id == null
          ? null
          : await (_db.select(_db.academicYears)..where((t) => t.id.equals(id))).getSingleOrNull();
      final yearId = existing?.id ?? id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;

      await _db.into(_db.academicYears).insertOnConflictUpdate(
            AcademicYearsCompanion.insert(
              id: yearId,
              institutionId: institutionId,
              name: name.trim(),
              startDateIso: startDateIso.trim(),
              endDateIso: endDateIso.trim(),
              isCurrent: Value(isCurrent),
              createdAt: createdAt,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      final entity = AcademicYearEntity(
        id: yearId,
        institutionId: institutionId,
        name: name.trim(),
        startDateIso: startDateIso.trim(),
        endDateIso: endDateIso.trim(),
        isCurrent: isCurrent,
        createdAtUtc: createdAt.toUtc(),
        updatedAtUtc: now,
      );

      await _db.enqueueOutboxChange(
        entityType: 'academic_years',
        entityId: yearId,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: entity.toSupabaseJson(),
      );
      return entity;
    });
  }

  @override
  Stream<List<AcademicTermEntity>> watchTerms(String institutionId, {String? academicYearId}) {
    final q = _db.select(_db.academicTerms)
      ..where((t) {
        final base = t.institutionId.equals(institutionId) & t.deletedAt.isNull();
        return academicYearId == null ? base : (base & t.academicYearId.equals(academicYearId));
      })
      ..orderBy([(t) => OrderingTerm.asc(t.termOrder)]);
    return q.watch().map((rows) => rows.map(_mapTerm).toList());
  }

  @override
  Future<AcademicTermEntity> upsertTerm({
    String? id,
    required String institutionId,
    required String academicYearId,
    required String name,
    int termOrder = 1,
    String? startDateIso,
    String? endDateIso,
    bool isCurrent = false,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final existing = id == null
          ? null
          : await (_db.select(_db.academicTerms)..where((t) => t.id.equals(id))).getSingleOrNull();
      final termId = existing?.id ?? id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;

      await _db.into(_db.academicTerms).insertOnConflictUpdate(
            AcademicTermsCompanion.insert(
              id: termId,
              institutionId: institutionId,
              academicYearId: academicYearId,
              name: name.trim(),
              termOrder: Value(termOrder),
              startDateIso: Value(startDateIso),
              endDateIso: Value(endDateIso),
              isCurrent: Value(isCurrent),
              createdAt: createdAt,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      final entity = AcademicTermEntity(
        id: termId,
        institutionId: institutionId,
        academicYearId: academicYearId,
        name: name.trim(),
        termOrder: termOrder,
        startDateIso: startDateIso,
        endDateIso: endDateIso,
        isCurrent: isCurrent,
        createdAtUtc: createdAt.toUtc(),
        updatedAtUtc: now,
      );

      await _db.enqueueOutboxChange(
        entityType: 'terms',
        entityId: termId,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: entity.toSupabaseJson(),
      );
      return entity;
    });
  }

  // --------------------------------------------------------------------------
  // Educational Structure (Stages -> Levels -> Classes -> Sections)
  // --------------------------------------------------------------------------

  @override
  Stream<List<AcademicUnitEntity>> watchAcademicUnits(String institutionId) {
    final q = _db.select(_db.academicUnits)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.asc(t.displayOrder), (t) => OrderingTerm.asc(t.name)]);
    return q.watch().map((rows) => rows.map(_mapUnit).toList());
  }

  @override
  Future<AcademicUnitEntity> upsertAcademicUnit({
    String? id,
    required String institutionId,
    String? academicYearId,
    String? parentId,
    String? code,
    required String name,
    required String unitLevel,
    int displayOrder = 0,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final existing = id == null
          ? null
          : await (_db.select(_db.academicUnits)..where((t) => t.id.equals(id))).getSingleOrNull();
      final unitId = existing?.id ?? id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;

      await _db.into(_db.academicUnits).insertOnConflictUpdate(
            AcademicUnitsCompanion.insert(
              id: unitId,
              institutionId: institutionId,
              academicYearId: Value(academicYearId),
              parentId: Value(parentId),
              code: Value(code),
              name: name.trim(),
              unitLevel: Value(unitLevel),
              displayOrder: Value(displayOrder),
              createdAt: createdAt,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      final entity = AcademicUnitEntity(
        id: unitId,
        institutionId: institutionId,
        academicYearId: academicYearId,
        parentId: parentId,
        code: code,
        name: name.trim(),
        unitLevel: unitLevel,
        displayOrder: displayOrder,
        createdAtUtc: createdAt.toUtc(),
        updatedAtUtc: now,
      );

      await _db.enqueueOutboxChange(
        entityType: 'academic_units',
        entityId: unitId,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: entity.toSupabaseJson(),
      );
      return entity;
    });
  }

  @override
  Future<int> importAcademicStructureBatch({
    required String institutionId,
    required String academicYearId,
    required List<AcademicStructureImportDraft> drafts,
  }) async {
    if (drafts.isEmpty) return 0;

    for (var i = 0; i < drafts.length; i++) {
      final draft = drafts[i];
      final row = draft.sourceRow == 0 ? i + 1 : draft.sourceRow;
      if (draft.validationError != null) {
        throw FormatException('صف الهيكل $row: ${draft.validationError}');
      }
      final stage = draft.stageName?.trim() ?? '';
      final level = draft.levelName?.trim() ?? '';
      final className = draft.className?.trim() ?? '';
      final section = draft.sectionName?.trim() ?? '';
      if ([stage, level, className, section].every((value) => value.isEmpty)) {
        throw FormatException('صف الهيكل $row فارغ.');
      }
      if (level.isNotEmpty && stage.isEmpty) throw FormatException('أدخل المرحلة قبل الصف في الصف $row.');
      if (className.isNotEmpty && level.isEmpty) throw FormatException('أدخل الصف/المستوى قبل الفصل في الصف $row.');
      if (section.isNotEmpty && className.isEmpty) throw FormatException('أدخل الفصل قبل الشعبة في الصف $row.');
    }

    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final year = await (_db.select(_db.academicYears)
            ..where((t) => t.id.equals(academicYearId) &
                t.institutionId.equals(institutionId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();
      if (year == null) throw StateError('العام الدراسي المحدد غير موجود في هذه المؤسسة.');

      String makeKey(String? parentId, String unitLevel, String name, String? scopedYear) =>
          '${parentId ?? "ROOT"}|${unitLevel.toLowerCase()}|${name.trim().toLowerCase()}|${scopedYear ?? "SHARED"}';

      final existingRows = await (_db.select(_db.academicUnits)
            ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull()))
          .get();
      final idsByKey = <String, String>{};
      for (final row in existingRows) {
        final scopedYear = row.unitLevel == 'class' || row.unitLevel == 'section'
            ? row.academicYearId
            : null;
        idsByKey[makeKey(row.parentId, row.unitLevel, row.name, scopedYear)] = row.id;
      }

      var createdCount = 0;
      Future<String?> ensureUnit({
        required String? rawName,
        required String unitLevel,
        required String? parentId,
      }) async {
        final name = rawName?.trim() ?? '';
        if (name.isEmpty) return null;
        final scopedYear = unitLevel == 'class' || unitLevel == 'section'
            ? academicYearId
            : null;
        final key = makeKey(parentId, unitLevel, name, scopedYear);
        final existingId = idsByKey[key];
        if (existingId != null) return existingId;

        final id = _uuid.v4();
        final entity = AcademicUnitEntity(
          id: id,
          institutionId: institutionId,
          academicYearId: scopedYear,
          parentId: parentId,
          name: name,
          unitLevel: unitLevel,
          displayOrder: 0,
          createdAtUtc: now,
          updatedAtUtc: now,
        );
        await _db.into(_db.academicUnits).insert(
          AcademicUnitsCompanion.insert(
            id: id,
            institutionId: institutionId,
            academicYearId: Value(scopedYear),
            parentId: Value(parentId),
            code: const Value(null),
            name: name,
            unitLevel: Value(unitLevel),
            displayOrder: const Value(0),
            createdAt: now,
            updatedAt: now,
            syncStatus: const Value(SyncStateValues.pending),
          ),
        );
        await _db.enqueueOutboxChange(
          entityType: 'academic_units',
          entityId: id,
          operation: 'UPSERT',
          timestampUtc: now,
          supabasePayload: entity.toSupabaseJson(),
        );
        idsByKey[key] = id;
        createdCount++;
        return id;
      }

      for (final draft in drafts) {
        final stageId = await ensureUnit(
          rawName: draft.stageName,
          unitLevel: 'stage',
          parentId: null,
        );
        final levelId = await ensureUnit(
          rawName: draft.levelName,
          unitLevel: 'level',
          parentId: stageId,
        );
        final classId = await ensureUnit(
          rawName: draft.className,
          unitLevel: 'class',
          parentId: levelId,
        );
        await ensureUnit(
          rawName: draft.sectionName,
          unitLevel: 'section',
          parentId: classId,
        );
      }
      return createdCount;
    });
  }

  @override
  Future<void> softDeleteAcademicUnit(String unitId) async {
    final now = DateTime.now().toUtc();
    await _db.transaction<void>(() async {
      final existing =
          await (_db.select(_db.academicUnits)..where((t) => t.id.equals(unitId))).getSingleOrNull();
      if (existing == null) return;
      await (_db.update(_db.academicUnits)..where((t) => t.id.equals(unitId))).write(
        AcademicUnitsCompanion(
          deletedAt: Value(now),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );
      await _db.enqueueOutboxChange(
        entityType: 'academic_units',
        entityId: unitId,
        operation: 'DELETE',
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          ..._mapUnit(existing).toSupabaseJson(),
          'deleted_at': now.toIso8601String(),
          'updated_at': now.toIso8601String(),
        },
      );
    });
  }

  // --------------------------------------------------------------------------
  // Subjects
  // --------------------------------------------------------------------------

  @override
  Stream<List<SubjectEntity>> watchSubjects(String institutionId) {
    final q = _db.select(_db.subjects)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.asc(t.name)]);
    return q.watch().map((rows) => rows.map(_mapSubject).toList());
  }

  @override
  Future<SubjectEntity> upsertSubject({
    String? id,
    required String institutionId,
    String? stageUnitId,
    required String code,
    required String name,
    String? nameEn,
    bool isActive = true,
  }) async {
    final now = DateTime.now().toUtc();
    final cleanCode = code.trim().toUpperCase();
    return _db.transaction(() async {
      SubjectRow? existing;
      if (id != null) {
        existing = await (_db.select(_db.subjects)..where((t) => t.id.equals(id))).getSingleOrNull();
      }
      existing ??= await (_db.select(_db.subjects)
            ..where((t) => t.institutionId.equals(institutionId) & t.code.equals(cleanCode)))
          .getSingleOrNull();

      final subjId = existing?.id ?? id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;

      await _db.into(_db.subjects).insertOnConflictUpdate(
            SubjectsCompanion.insert(
              id: subjId,
              institutionId: institutionId,
              stageUnitId: Value(stageUnitId),
              code: cleanCode,
              name: name.trim(),
              nameEn: Value(nameEn?.trim().isEmpty ?? true ? null : nameEn!.trim()),
              isActive: Value(isActive),
              createdAt: createdAt,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      final entity = SubjectEntity(
        id: subjId,
        institutionId: institutionId,
        stageUnitId: stageUnitId,
        code: cleanCode,
        name: name.trim(),
        nameEn: nameEn?.trim().isEmpty ?? true ? null : nameEn!.trim(),
        isActive: isActive,
        createdAtUtc: createdAt.toUtc(),
        updatedAtUtc: now,
      );

      await _db.enqueueOutboxChange(
        entityType: 'subjects',
        entityId: subjId,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: entity.toSupabaseJson(),
      );
      return entity;
    });
  }

  @override
  Future<int> importSubjectsBatch({
    required String institutionId,
    required List<SubjectImportDraft> drafts,
  }) async {
    if (drafts.isEmpty) return 0;
    final seenCodes = <String>{};

    for (var i = 0; i < drafts.length; i++) {
      final draft = drafts[i];
      final row = draft.sourceRow == 0 ? i + 1 : draft.sourceRow;
      if (draft.validationError != null) throw FormatException('صف المادة $row: ${draft.validationError}');
      final code = draft.code.trim().toUpperCase();
      if (code.isEmpty || draft.name.trim().isEmpty) {
        throw FormatException('رمز المادة واسمها مطلوبان في الصف $row.');
      }
      if (!seenCodes.add(code)) throw FormatException('رمز المادة $code مكرر داخل ملف الاستيراد.');
    }

    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final existingRows = await (_db.select(_db.subjects)
            ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull()))
          .get();
      final codes = existingRows.map((row) => row.code.trim().toUpperCase()).toSet();

      final stages = await (_db.select(_db.academicUnits)
            ..where((t) => t.institutionId.equals(institutionId) &
                t.unitLevel.equals('stage') &
                t.deletedAt.isNull()))
          .get();
      final stageByName = <String, String>{
        for (final stage in stages) stage.name.trim().toLowerCase(): stage.id,
      };

      final pending = <({SubjectImportDraft draft, String? stageId})>[];
      for (final draft in drafts) {
        final code = draft.code.trim().toUpperCase();
        if (codes.contains(code)) throw FormatException('رمز المادة $code مسجل مسبقاً.');
        codes.add(code);
        final stageName = draft.stageName?.trim() ?? '';
        final stageId = stageName.isEmpty ? null : stageByName[stageName.toLowerCase()];
        if (stageName.isNotEmpty && stageId == null) {
          throw FormatException('المرحلة «$stageName» غير موجودة في الهيكل التعليمي.');
        }
        pending.add((draft: draft, stageId: stageId));
      }

      for (final item in pending) {
        final id = _uuid.v4();
        final code = item.draft.code.trim().toUpperCase();
        final name = item.draft.name.trim();
        final nameEn = item.draft.nameEn?.trim().isEmpty ?? true
            ? null
            : item.draft.nameEn!.trim();
        final entity = SubjectEntity(
          id: id,
          institutionId: institutionId,
          stageUnitId: item.stageId,
          code: code,
          name: name,
          nameEn: nameEn,
          isActive: true,
          createdAtUtc: now,
          updatedAtUtc: now,
        );
        await _db.into(_db.subjects).insert(
          SubjectsCompanion.insert(
            id: id,
            institutionId: institutionId,
            stageUnitId: Value(item.stageId),
            code: code,
            name: name,
            nameEn: Value(nameEn),
            isActive: const Value(true),
            createdAt: now,
            updatedAt: now,
            syncStatus: const Value(SyncStateValues.pending),
          ),
        );
        await _db.enqueueOutboxChange(
          entityType: 'subjects',
          entityId: id,
          operation: 'UPSERT',
          timestampUtc: now,
          supabasePayload: entity.toSupabaseJson(),
        );
      }
      return pending.length;
    });
  }

  // --------------------------------------------------------------------------
  // Guardians & Multi-Student Links
  // --------------------------------------------------------------------------

  @override
  Stream<List<GuardianEntity>> watchGuardians(String institutionId) {
    final q = _db.select(_db.guardians)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.asc(t.fullName)]);
    return q.watch().map((rows) => rows.map(_mapGuardian).toList());
  }

  @override
  Future<GuardianEntity> upsertGuardian({
    String? id,
    required String institutionId,
    String? userId,
    required String fullName,
    String? phone,
    String? email,
    bool isActive = true,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final existing = id == null
          ? null
          : await (_db.select(_db.guardians)..where((t) => t.id.equals(id))).getSingleOrNull();
      final guardianId = existing?.id ?? id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;

      await _db.into(_db.guardians).insertOnConflictUpdate(
            GuardiansCompanion.insert(
              id: guardianId,
              institutionId: institutionId,
              userId: Value(userId ?? existing?.userId),
              fullName: fullName.trim(),
              phone: Value(phone?.trim().isEmpty ?? true ? null : phone!.trim()),
              email: Value(email?.trim().isEmpty ?? true ? null : email!.trim().toLowerCase()),
              isActive: Value(isActive),
              createdAt: createdAt,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      final entity = GuardianEntity(
        id: guardianId,
        institutionId: institutionId,
        userId: userId ?? existing?.userId,
        fullName: fullName.trim(),
        phone: phone?.trim().isEmpty ?? true ? null : phone!.trim(),
        email: email?.trim().isEmpty ?? true ? null : email!.trim().toLowerCase(),
        isActive: isActive,
        createdAtUtc: createdAt.toUtc(),
        updatedAtUtc: now,
      );

      await _db.enqueueOutboxChange(
        entityType: 'guardians',
        entityId: guardianId,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: entity.toSupabaseJson(),
      );
      return entity;
    });
  }

  @override
  Stream<List<StudentGuardianLinkEntity>> watchStudentGuardianLinks(String institutionId) {
    final q = _db.select(_db.studentGuardians)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull());
    return q.watch().map((rows) => rows.map(_mapLink).toList());
  }

  @override
  Future<StudentGuardianLinkEntity> linkStudentToGuardian({
    String? id,
    required String institutionId,
    required String studentId,
    required String guardianId,
    String relationshipType = 'parent',
    bool canViewResults = true,
    bool canViewSchedule = true,
    bool canReceiveAnnouncements = true,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final existing = await (_db.select(_db.studentGuardians)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.studentId.equals(studentId) &
                  t.guardianId.equals(guardianId),
            ))
          .getSingleOrNull();

      final linkId = existing?.id ?? id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;

      await _db.into(_db.studentGuardians).insertOnConflictUpdate(
            StudentGuardiansCompanion.insert(
              id: linkId,
              institutionId: institutionId,
              studentId: studentId,
              guardianId: guardianId,
              relationshipType: Value(relationshipType),
              canViewResults: Value(canViewResults),
              canViewSchedule: Value(canViewSchedule),
              canReceiveAnnouncements: Value(canReceiveAnnouncements),
              createdAt: createdAt,
              updatedAt: now,
              deletedAt: const Value(null),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      final entity = StudentGuardianLinkEntity(
        id: linkId,
        institutionId: institutionId,
        studentId: studentId,
        guardianId: guardianId,
        relationshipType: relationshipType,
        canViewResults: canViewResults,
        canViewSchedule: canViewSchedule,
        canReceiveAnnouncements: canReceiveAnnouncements,
        createdAtUtc: createdAt.toUtc(),
        updatedAtUtc: now,
      );

      await _db.enqueueOutboxChange(
        entityType: 'student_guardians',
        entityId: linkId,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: entity.toSupabaseJson(),
      );
      return entity;
    });
  }

  @override
  Future<void> removeStudentGuardianLink(String linkId) async {
    final now = DateTime.now().toUtc();
    await _db.transaction<void>(() async {
      await (_db.update(_db.studentGuardians)..where((t) => t.id.equals(linkId))).write(
        StudentGuardiansCompanion(
          deletedAt: Value(now),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );
    });
  }

  // --------------------------------------------------------------------------
  // Teacher Assignments
  // --------------------------------------------------------------------------

  @override
  Stream<List<TeacherAssignmentEntity>> watchTeacherAssignments(
    String institutionId, {
    String? teacherId,
  }) {
    final q = _db.select(_db.teacherAssignments)
      ..where((t) {
        final base = t.institutionId.equals(institutionId) & t.deletedAt.isNull();
        return teacherId == null ? base : (base & t.teacherId.equals(teacherId));
      });
    return q.watch().map((rows) => rows.map(_mapTeacherAssignment).toList());
  }

  @override
  Future<TeacherAssignmentEntity> upsertTeacherAssignment({
    String? id,
    required String institutionId,
    required String teacherId,
    required String subjectId,
    required String academicUnitId,
    required String academicYearId,
    String? termId,
    bool isActive = true,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final existing = await (_db.select(_db.teacherAssignments)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.teacherId.equals(teacherId) &
                  t.subjectId.equals(subjectId) &
                  t.academicUnitId.equals(academicUnitId) &
                  t.academicYearId.equals(academicYearId),
            ))
          .getSingleOrNull();

      final assignId = existing?.id ?? id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;

      await _db.into(_db.teacherAssignments).insertOnConflictUpdate(
            TeacherAssignmentsCompanion.insert(
              id: assignId,
              institutionId: institutionId,
              teacherId: teacherId,
              subjectId: subjectId,
              academicUnitId: academicUnitId,
              academicYearId: academicYearId,
              termId: Value(termId),
              isActive: Value(isActive),
              createdAt: createdAt,
              updatedAt: now,
              deletedAt: const Value(null),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      final entity = TeacherAssignmentEntity(
        id: assignId,
        institutionId: institutionId,
        teacherId: teacherId,
        subjectId: subjectId,
        academicUnitId: academicUnitId,
        academicYearId: academicYearId,
        termId: termId,
        isActive: isActive,
        createdAtUtc: createdAt.toUtc(),
        updatedAtUtc: now,
      );

      // Resolve local teacher profile IDs to the correct cloud relationship.
      // A profile without a login account is stored as teacher_profile_id with
      // teacher_id = NULL; once linked, teacher_id contains the real users.id.
      final teacherProfile = await (_db.select(_db.teacherProfiles)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.deletedAt.isNull() &
                  (t.id.equals(teacherId) | t.userId.equals(teacherId)),
            ))
          .getSingleOrNull();

      final payload = entity.toSupabaseJson()
        ..['teacher_id'] = teacherProfile == null ? teacherId : teacherProfile.userId
        ..['teacher_profile_id'] = teacherProfile?.id
        ..['assignment_status'] = isActive ? 'active' : 'ended';

      await _db.enqueueOutboxChange(
        entityType: 'teacher_assignments',
        entityId: assignId,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: payload,
      );

      await _db.appendAuditLog(
        institutionId: institutionId,
        actorRole: 'institution_admin',
        action: 'teacher_assigned',
        entityType: 'teacher_assignments',
        entityId: assignId,
        metadata: <String, dynamic>{
          'teacher_id': teacherId,
          'subject_id': subjectId,
          'academic_unit_id': academicUnitId,
          'academic_year_id': academicYearId,
        },
      );
      return entity;
    });
  }

  @override
  Future<void> removeTeacherAssignment(String assignmentId) async {
    final now = DateTime.now().toUtc();
    await _db.transaction<void>(() async {
      await (_db.update(_db.teacherAssignments)..where((t) => t.id.equals(assignmentId))).write(
        TeacherAssignmentsCompanion(
          deletedAt: Value(now),
          isActive: const Value(false),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );
    });
  }

  // --------------------------------------------------------------------------
  // Announcements & Append-Only Audit Logs
  // --------------------------------------------------------------------------

  @override
  Stream<List<AnnouncementEntity>> watchAnnouncements(String institutionId) {
    final q = _db.select(_db.announcements)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.desc(t.publishedAt)]);
    return q.watch().map((rows) => rows.map(_mapAnnouncement).toList());
  }

  @override
  Future<AnnouncementEntity> publishAnnouncement({
    String? id,
    required String institutionId,
    String? targetAcademicUnitId,
    required String audience,
    required String title,
    required String body,
    String? createdBy,
    bool isPublished = true,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final annId = id ?? _uuid.v4();
      await _db.into(_db.announcements).insertOnConflictUpdate(
            AnnouncementsCompanion.insert(
              id: annId,
              institutionId: institutionId,
              targetAcademicUnitId: Value(targetAcademicUnitId),
              audience: Value(audience),
              title: title.trim(),
              body: body.trim(),
              isPublished: Value(isPublished),
              publishedAt: now,
              createdBy: Value(createdBy),
              createdAt: now,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      final entity = AnnouncementEntity(
        id: annId,
        institutionId: institutionId,
        targetAcademicUnitId: targetAcademicUnitId,
        audience: audience,
        title: title.trim(),
        body: body.trim(),
        isPublished: isPublished,
        publishedAtUtc: now,
        createdBy: createdBy,
        createdAtUtc: now,
        updatedAtUtc: now,
      );

      await _db.enqueueOutboxChange(
        entityType: 'announcements',
        entityId: annId,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: entity.toSupabaseJson(),
      );
      return entity;
    });
  }

  @override
  Stream<List<AuditLogEntity>> watchAuditLogs(String institutionId, {int limit = 100}) {
    final q = _db.select(_db.localAuditLogs)
      ..where((t) => t.institutionId.equals(institutionId))
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
      ..limit(limit);
    return q.watch().map((rows) => rows.map(_mapAudit).toList());
  }

  // Row Mappers
  AcademicYearEntity _mapYear(AcademicYearRow r) => AcademicYearEntity(
        id: r.id,
        institutionId: r.institutionId,
        name: r.name,
        startDateIso: r.startDateIso,
        endDateIso: r.endDateIso,
        isCurrent: r.isCurrent,
        createdAtUtc: r.createdAt.toUtc(),
        updatedAtUtc: r.updatedAt.toUtc(),
        syncStatus: r.syncStatus,
      );

  AcademicTermEntity _mapTerm(AcademicTermRow r) => AcademicTermEntity(
        id: r.id,
        institutionId: r.institutionId,
        academicYearId: r.academicYearId,
        name: r.name,
        termOrder: r.termOrder,
        startDateIso: r.startDateIso,
        endDateIso: r.endDateIso,
        isCurrent: r.isCurrent,
        createdAtUtc: r.createdAt.toUtc(),
        updatedAtUtc: r.updatedAt.toUtc(),
      );

  AcademicUnitEntity _mapUnit(AcademicUnitRow r) => AcademicUnitEntity(
        id: r.id,
        institutionId: r.institutionId,
        academicYearId: r.academicYearId,
        parentId: r.parentId,
        code: r.code,
        name: r.name,
        unitLevel: r.unitLevel,
        displayOrder: r.displayOrder,
        createdAtUtc: r.createdAt.toUtc(),
        updatedAtUtc: r.updatedAt.toUtc(),
      );

  SubjectEntity _mapSubject(SubjectRow r) => SubjectEntity(
        id: r.id,
        institutionId: r.institutionId,
        stageUnitId: r.stageUnitId,
        code: r.code,
        name: r.name,
        nameEn: r.nameEn,
        isActive: r.isActive,
        createdAtUtc: r.createdAt.toUtc(),
        updatedAtUtc: r.updatedAt.toUtc(),
      );

  GuardianEntity _mapGuardian(GuardianRow r) => GuardianEntity(
        id: r.id,
        institutionId: r.institutionId,
        userId: r.userId,
        fullName: r.fullName,
        phone: r.phone,
        email: r.email,
        isActive: r.isActive,
        createdAtUtc: r.createdAt.toUtc(),
        updatedAtUtc: r.updatedAt.toUtc(),
      );

  StudentGuardianLinkEntity _mapLink(StudentGuardianRow r) => StudentGuardianLinkEntity(
        id: r.id,
        institutionId: r.institutionId,
        studentId: r.studentId,
        guardianId: r.guardianId,
        relationshipType: r.relationshipType,
        canViewResults: r.canViewResults,
        canViewSchedule: r.canViewSchedule,
        canReceiveAnnouncements: r.canReceiveAnnouncements,
        createdAtUtc: r.createdAt.toUtc(),
        updatedAtUtc: r.updatedAt.toUtc(),
      );

  TeacherAssignmentEntity _mapTeacherAssignment(TeacherAssignmentRow r) => TeacherAssignmentEntity(
        id: r.id,
        institutionId: r.institutionId,
        teacherId: r.teacherId,
        subjectId: r.subjectId,
        academicUnitId: r.academicUnitId,
        academicYearId: r.academicYearId,
        termId: r.termId,
        isActive: r.isActive,
        createdAtUtc: r.createdAt.toUtc(),
        updatedAtUtc: r.updatedAt.toUtc(),
      );

  AnnouncementEntity _mapAnnouncement(AnnouncementRow r) => AnnouncementEntity(
        id: r.id,
        institutionId: r.institutionId,
        targetAcademicUnitId: r.targetAcademicUnitId,
        audience: r.audience,
        title: r.title,
        body: r.body,
        isPublished: r.isPublished,
        publishedAtUtc: r.publishedAt.toUtc(),
        createdBy: r.createdBy,
        createdAtUtc: r.createdAt.toUtc(),
        updatedAtUtc: r.updatedAt.toUtc(),
      );

  AuditLogEntity _mapAudit(AuditLogRow r) => AuditLogEntity(
        id: r.id,
        institutionId: r.institutionId,
        actorUserId: r.actorUserId,
        actorRole: r.actorRole,
        action: r.action,
        entityType: r.entityType,
        entityId: r.entityId,
        reason: r.reason,
        metadataJson: r.metadataJson,
        createdAtUtc: r.createdAt.toUtc(),
      );
}
