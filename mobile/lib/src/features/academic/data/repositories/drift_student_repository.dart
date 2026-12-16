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
  }) async {
    final now = DateTime.now().toUtc();
    final instId = id ?? _uuid.v4();

    return _db.transaction(() async {
      final existing = await (_db.select(_db.institutions)..where((t) => t.id.equals(instId)))
          .getSingleOrNull();
      final createdAt = existing?.createdAt ?? now;

      await _db.into(_db.institutions).insertOnConflictUpdate(
            InstitutionsCompanion.insert(
              id: instId,
              code: code.trim().toLowerCase(),
              name: name.trim(),
              institutionType: Value(institutionType),
              academicYear: Value(academicYear),
              createdAt: createdAt,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      await _db.enqueueOutboxChange(
        entityType: 'institutions',
        entityId: instId,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: {
          'id': instId,
          'code': code.trim().toLowerCase(),
          'name': name.trim(),
          'institution_type': institutionType,
          'academic_year': academicYear,
          'created_at': createdAt.toUtc().toIso8601String(),
          'updated_at': now.toIso8601String(),
          'deleted_at': null,
        },
      );

      return InstitutionEntity(
        id: instId,
        code: code.trim().toLowerCase(),
        name: name.trim(),
        institutionType: institutionType,
        academicYear: academicYear,
        createdAtUtc: createdAt,
        updatedAtUtc: now,
        syncStatus: SyncStateValues.pending,
      );
    });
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
      // Idempotency: preserve existing UUID if same (institutionId, academicNumber) exists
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
        createdAtUtc: createdAt,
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
