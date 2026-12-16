import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../../database/app_database.dart';
import '../../../../database/tables/core_tables.dart';
import '../../domain/entities/student_entity.dart';
import '../../domain/repositories/student_repository.dart';

/// Offline-First Drift implementation of [StudentRepository].
/// Every mutation writes to SQLite + `sync_outbox` inside a single atomic transaction.
class DriftStudentRepository implements StudentRepository {
  final AppDatabase _db;
  static const Uuid _uuid = Uuid();

  const DriftStudentRepository(this._db);

  @override
  Future<InstitutionEntity> upsertInstitution({
    String? id,
    required String code,
    required String name,
    String institutionType = 'SCHOOL',
    String? academicYear,
    String? logoBase64,
    bool clearLogo = false,
    String? contactPhone,
    String? contactEmail,
    String? address,
    bool portalEnabled = true,
  }) async {
    final now = DateTime.now().toUtc();
    final cleanCode = code.trim().toLowerCase();

    return _db.transaction(() async {
      InstitutionRow? existing;
      if (id != null) {
        existing = await (_db.select(_db.institutions)..where((t) => t.id.equals(id))).getSingleOrNull();
      }
      existing ??=
          await (_db.select(_db.institutions)..where((t) => t.code.equals(cleanCode))).getSingleOrNull();

      final instId = existing?.id ?? id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;
      final resolvedLogo = clearLogo ? null : (logoBase64 ?? existing?.logoBase64);
      final resolvedYear = academicYear ?? existing?.academicYear;
      final resolvedPhone = contactPhone ?? existing?.contactPhone;
      final resolvedEmail = contactEmail ?? existing?.contactEmail;
      final resolvedAddress = address ?? existing?.address;

      await _db.into(_db.institutions).insertOnConflictUpdate(
            InstitutionsCompanion.insert(
              id: instId,
              code: cleanCode,
              name: name.trim(),
              institutionType: Value(institutionType),
              academicYear: Value(resolvedYear),
              logoBase64: Value(resolvedLogo),
              contactPhone: Value(resolvedPhone),
              contactEmail: Value(resolvedEmail),
              address: Value(resolvedAddress),
              portalEnabled: Value(portalEnabled),
              createdAt: createdAt,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      final entity = InstitutionEntity(
        id: instId,
        code: cleanCode,
        name: name.trim(),
        institutionType: institutionType,
        academicYear: resolvedYear,
        logoBase64: resolvedLogo,
        contactPhone: resolvedPhone,
        contactEmail: resolvedEmail,
        address: resolvedAddress,
        portalEnabled: portalEnabled,
        createdAtUtc: createdAt.toUtc(),
        updatedAtUtc: now,
        syncStatus: SyncStateValues.pending,
      );

      await _db.enqueueOutboxChange(
        entityType: 'institutions',
        entityId: instId,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: entity.toSupabaseJson(),
      );

      return entity;
    });
  }

  @override
  Stream<InstitutionEntity?> watchInstitution(String institutionId) {
    final query = _db.select(_db.institutions)
      ..where((t) => t.id.equals(institutionId) & t.deletedAt.isNull());
    return query.watchSingleOrNull().map((row) => row == null ? null : _mapInstitution(row));
  }

  @override
  Future<InstitutionEntity?> findInstitutionByCode(String code) async {
    final clean = code.trim().toLowerCase();
    final row = await (_db.select(_db.institutions)
          ..where((t) => t.code.equals(clean) & t.deletedAt.isNull()))
        .getSingleOrNull();
    return row == null ? null : _mapInstitution(row);
  }

  @override
  Future<List<InstitutionEntity>> listInstitutions() async {
    final rows = await (_db.select(_db.institutions)
          ..where((t) => t.deletedAt.isNull())
          ..orderBy([(t) => OrderingTerm.asc(t.name)]))
        .get();
    return rows.map(_mapInstitution).toList();
  }

  @override
  Stream<List<StudentEntity>> watchStudents(String institutionId) {
    final query = _db.select(_db.students)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.asc(t.academicNumber)]);
    return query.watch().map((rows) => rows.map(_mapRow).toList());
  }

  @override
  Future<StudentEntity?> findByAcademicNumber({
    required String institutionId,
    required String academicNumber,
  }) async {
    final row = await (_db.select(_db.students)
          ..where(
            (t) =>
                t.institutionId.equals(institutionId) &
                t.academicNumber.equals(academicNumber.trim()) &
                t.deletedAt.isNull(),
          ))
        .getSingleOrNull();
    return row == null ? null : _mapRow(row);
  }

  @override
  Future<StudentEntity> upsertStudent({
    String? id,
    required String institutionId,
    String? academicUnitId,
    required String academicNumber,
    required String fullName,
    String? classSection,
    String? guardianPhone,
  }) async {
    final now = DateTime.now().toUtc();
    final cleanCode = academicNumber.trim();
    final cleanName = fullName.trim();

    return _db.transaction(() async {
      StudentRow? existing;
      if (id != null) {
        existing = await (_db.select(_db.students)..where((t) => t.id.equals(id))).getSingleOrNull();
      }
      existing ??= await (_db.select(_db.students)
            ..where(
              (t) => t.institutionId.equals(institutionId) & t.academicNumber.equals(cleanCode),
            ))
          .getSingleOrNull();

      final studentId = existing?.id ?? id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;

      await _db.into(_db.students).insertOnConflictUpdate(
            StudentsCompanion.insert(
              id: studentId,
              institutionId: institutionId,
              academicUnitId: Value(academicUnitId),
              academicNumber: cleanCode,
              fullName: cleanName,
              classSection: Value(classSection),
              guardianPhone: Value(guardianPhone),
              createdAt: createdAt,
              updatedAt: now,
              deletedAt: const Value(null),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      final entity = StudentEntity(
        id: studentId,
        institutionId: institutionId,
        academicUnitId: academicUnitId,
        academicNumber: cleanCode,
        fullName: cleanName,
        classSection: classSection,
        guardianPhone: guardianPhone,
        createdAtUtc: createdAt.toUtc(),
        updatedAtUtc: now,
        syncStatus: SyncStateValues.pending,
      );

      await _db.enqueueOutboxChange(
        entityType: 'students',
        entityId: studentId,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: entity.toSupabaseJson(),
      );

      return entity;
    });
  }

  @override
  Future<void> softDeleteStudent(String studentId) async {
    final now = DateTime.now().toUtc();
    await _db.transaction<void>(() async {
      final existing =
          await (_db.select(_db.students)..where((t) => t.id.equals(studentId))).getSingleOrNull();
      if (existing == null) return;

      await (_db.update(_db.students)..where((t) => t.id.equals(studentId))).write(
        StudentsCompanion(
          deletedAt: Value(now),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      final updated = _mapRow(existing);
      await _db.enqueueOutboxChange(
        entityType: 'students',
        entityId: studentId,
        operation: 'DELETE',
        timestampUtc: now,
        supabasePayload: {
          ...updated.toSupabaseJson(),
          'updated_at': now.toIso8601String(),
          'deleted_at': now.toIso8601String(),
        },
      );
    });
  }

  InstitutionEntity _mapInstitution(InstitutionRow row) => InstitutionEntity(
        id: row.id,
        code: row.code,
        name: row.name,
        institutionType: row.institutionType,
        academicYear: row.academicYear,
        logoBase64: row.logoBase64,
        contactPhone: row.contactPhone,
        contactEmail: row.contactEmail,
        address: row.address,
        portalEnabled: row.portalEnabled,
        createdAtUtc: row.createdAt.toUtc(),
        updatedAtUtc: row.updatedAt.toUtc(),
        syncStatus: row.syncStatus,
      );

  StudentEntity _mapRow(StudentRow row) => StudentEntity(
        id: row.id,
        institutionId: row.institutionId,
        academicUnitId: row.academicUnitId,
        academicNumber: row.academicNumber,
        fullName: row.fullName,
        classSection: row.classSection,
        guardianPhone: row.guardianPhone,
        createdAtUtc: row.createdAt.toUtc(),
        updatedAtUtc: row.updatedAt.toUtc(),
        deletedAtUtc: row.deletedAt?.toUtc(),
        syncStatus: row.syncStatus,
      );
}
