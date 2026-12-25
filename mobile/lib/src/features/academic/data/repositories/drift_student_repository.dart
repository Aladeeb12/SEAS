import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../../database/app_database.dart';
import '../../../../database/tables/core_tables.dart';
import '../../domain/entities/student_entity.dart';
import '../../domain/repositories/student_repository.dart';

/// Offline-First Drift implementation of [StudentRepository] (aligned with Rev 5).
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
    String? primaryColor,
    String? secondaryColor,
    String? accentColor,
    String? defaultLocale,
    String? contactPhone,
    String? contactEmail,
    String? address,
    bool portalEnabled = true,
    bool? feesEnabled,
    String? feeAdmissionPolicy,
  }) async {
    final now = DateTime.now().toUtc();
    final cleanCode = code.trim().toLowerCase();

    return _db.transaction(() async {
      InstitutionRow? existing;
      if (id != null) {
        existing =
            await (_db.select(_db.institutions)..where((t) => t.id.equals(id))).getSingleOrNull();
      }
      existing ??= await (_db.select(_db.institutions)..where((t) => t.code.equals(cleanCode)))
          .getSingleOrNull();

      final instId = existing?.id ?? id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;
      final resolvedLogo = clearLogo ? null : (logoBase64 ?? existing?.logoBase64);
      final resolvedYear = academicYear ?? existing?.academicYear;
      final resolvedPhone = contactPhone ?? existing?.contactPhone;
      final resolvedEmail = contactEmail ?? existing?.contactEmail;
      final resolvedAddress = address ?? existing?.address;
      final resolvedPrimary = primaryColor ?? existing?.primaryColor ?? '#10283F';
      final resolvedSecondary = secondaryColor ?? existing?.secondaryColor ?? '#1C4963';
      final resolvedAccent = accentColor ?? existing?.accentColor ?? '#20B89A';
      final resolvedLocale = defaultLocale ?? existing?.defaultLocale ?? 'ar';
      final resolvedSubStatus = existing?.subscriptionStatus ?? 'active';
      final resolvedFeesEnabled = feesEnabled ?? existing?.feesEnabled ?? false;
      final requestedFeePolicy =
          feeAdmissionPolicy ?? existing?.feeAdmissionPolicy ?? 'allow';
      if (!const {'allow', 'require_fee_setup', 'block_unpaid_entry'}.contains(requestedFeePolicy)) {
        throw ArgumentError('FEE_ADMISSION_POLICY_INVALID: $requestedFeePolicy');
      }
      final resolvedFeePolicy = resolvedFeesEnabled ? requestedFeePolicy : 'allow';

      await _db.into(_db.institutions).insertOnConflictUpdate(
            InstitutionsCompanion.insert(
              id: instId,
              code: cleanCode,
              name: name.trim(),
              institutionType: Value(institutionType),
              academicYear: Value(resolvedYear),
              logoBase64: Value(resolvedLogo),
              primaryColor: Value(resolvedPrimary),
              secondaryColor: Value(resolvedSecondary),
              accentColor: Value(resolvedAccent),
              defaultLocale: Value(resolvedLocale),
              subscriptionStatus: Value(resolvedSubStatus),
              contactPhone: Value(resolvedPhone),
              contactEmail: Value(resolvedEmail),
              address: Value(resolvedAddress),
              portalEnabled: Value(portalEnabled),
              feesEnabled: Value(resolvedFeesEnabled),
              feeAdmissionPolicy: Value(resolvedFeePolicy),
              createdAt: createdAt,
              updatedAt: now,
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      if (!resolvedFeesEnabled || resolvedFeePolicy != 'require_fee_setup') {
        final feePendingStudents = await (_db.select(_db.students)
              ..where(
                (t) =>
                    t.institutionId.equals(instId) &
                    t.enrollmentStatus.equals('pending_fee') &
                    t.deletedAt.isNull(),
              ))
            .get();
        for (final student in feePendingStudents) {
          await (_db.update(_db.students)..where((t) => t.id.equals(student.id))).write(
            StudentsCompanion(
              enrollmentStatus: const Value('active'),
              updatedAt: Value(now),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
          final mapped = _mapRow(student);
          await _db.enqueueOutboxChange(
            entityType: 'students',
            entityId: student.id,
            operation: 'UPSERT',
            timestampUtc: now,
            supabasePayload: <String, dynamic>{
              ...mapped.toSupabaseJson(),
              'enrollment_status': 'active',
              'updated_at': now.toIso8601String(),
            },
          );
        }
      }
 else {
        final activeStudents = await (_db.select(_db.students)
              ..where(
                (t) =>
                    t.institutionId.equals(instId) &
                    t.enrollmentStatus.equals('active') &
                    t.deletedAt.isNull(),
              ))
            .get();
        for (final student in activeStudents) {
          final hasFeeSetup = await (_db.select(_db.studentFeeAccounts)
                ..where(
                  (t) =>
                      t.institutionId.equals(instId) &
                      t.studentId.equals(student.id) &
                      (t.isExempted.equals(true) | t.totalCharged.isBiggerThanValue(0)),
                ))
              .getSingleOrNull();
          if (hasFeeSetup != null) continue;

          await (_db.update(_db.students)..where((t) => t.id.equals(student.id))).write(
            StudentsCompanion(
              enrollmentStatus: const Value('pending_fee'),
              updatedAt: Value(now),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );
          final mapped = _mapRow(student);
          await _db.enqueueOutboxChange(
            entityType: 'students',
            entityId: student.id,
            operation: 'UPSERT',
            timestampUtc: now,
            supabasePayload: <String, dynamic>{
              ...mapped.toSupabaseJson(),
              'enrollment_status': 'pending_fee',
              'updated_at': now.toIso8601String(),
            },
          );
        }
      }

      final entity = InstitutionEntity(
        id: instId,
        code: cleanCode,
        name: name.trim(),
        institutionType: institutionType,
        academicYear: resolvedYear,
        logoBase64: resolvedLogo,
        primaryColor: resolvedPrimary,
        secondaryColor: resolvedSecondary,
        accentColor: resolvedAccent,
        defaultLocale: resolvedLocale,
        subscriptionStatus: resolvedSubStatus,
        contactPhone: resolvedPhone,
        contactEmail: resolvedEmail,
        address: resolvedAddress,
        portalEnabled: portalEnabled,
        feesEnabled: resolvedFeesEnabled,
        feeAdmissionPolicy: resolvedFeePolicy,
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
  Stream<List<StudentEntity>> watchStudents(
    String institutionId, {
    bool includeArchived = true,
  }) {
    final query = _db.select(_db.students)
      ..where((t) {
        final base = t.institutionId.equals(institutionId) & t.deletedAt.isNull();
        return includeArchived ? base : (base & t.enrollmentStatus.equals('active'));
      })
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
    String? userId,
    required String academicNumber,
    String? seatingNumber,
    required String fullName,
    String? classSection,
    String? guardianPhone,
    String enrollmentStatus = 'active',
    String? qrIdentityCode,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() => _upsertStudentInTransaction(
          id: id,
          institutionId: institutionId,
          academicUnitId: academicUnitId,
          userId: userId,
          academicNumber: academicNumber,
          seatingNumber: seatingNumber,
          fullName: fullName,
          classSection: classSection,
          guardianPhone: guardianPhone,
          enrollmentStatus: enrollmentStatus,
          qrIdentityCode: qrIdentityCode,
          now: now,
        ));
  }

  @override
  Future<List<StudentEntity>> upsertStudentsBatch({
    required String institutionId,
    required List<StudentImportDraft> students,
  }) async {
    if (students.isEmpty) return const <StudentEntity>[];

    // Preflight the complete batch before opening a transaction. This prevents
    // a caller (not only the UI preview) from turning a duplicate spreadsheet
    // row into an unintended overwrite or accepting an incomplete student.
    final seenAcademicNumbers = <String>{};
    for (var index = 0; index < students.length; index++) {
      final draft = students[index];
      final academicNumber = draft.academicNumber.trim().toLowerCase();
      if (academicNumber.isEmpty) {
        throw FormatException('الرقم الأكاديمي مطلوب في صف الاستيراد ${index + 1}.');
      }
      if (draft.fullName.trim().isEmpty) {
        throw FormatException('اسم الطالب مطلوب في صف الاستيراد ${index + 1}.');
      }
      if (!seenAcademicNumbers.add(academicNumber)) {
        throw FormatException('الرقم الأكاديمي ${draft.academicNumber.trim()} مكرر داخل دفعة الاستيراد.');
      }
    }

    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final saved = <StudentEntity>[];
      for (final draft in students) {
        saved.add(await _upsertStudentInTransaction(
          institutionId: institutionId,
          academicUnitId: draft.academicUnitId,
          academicNumber: draft.academicNumber,
          seatingNumber: draft.seatingNumber,
          fullName: draft.fullName,
          classSection: draft.classSection,
          guardianPhone: draft.guardianPhone,
          now: now,
        ));
      }
      return saved;
    });
  }

  Future<StudentEntity> _upsertStudentInTransaction({
    String? id,
    required String institutionId,
    String? academicUnitId,
    String? userId,
    required String academicNumber,
    String? seatingNumber,
    required String fullName,
    String? classSection,
    String? guardianPhone,
    String enrollmentStatus = 'active',
    String? qrIdentityCode,
    required DateTime now,
  }) async {
    final cleanCode = academicNumber.trim();
    final cleanName = fullName.trim();
    final cleanSeat = seatingNumber?.trim().isEmpty ?? true ? null : seatingNumber!.trim();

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

    var effectiveEnrollmentStatus = enrollmentStatus;
    final institution = await (_db.select(_db.institutions)
          ..where((t) => t.id.equals(institutionId) & t.deletedAt.isNull()))
        .getSingleOrNull();
    if (institution?.feesEnabled == true &&
        institution?.feeAdmissionPolicy == 'require_fee_setup' &&
        enrollmentStatus == 'active') {
      final configuredFee = await (_db.select(_db.studentFeeAccounts)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.studentId.equals(studentId) &
                  (t.isExempted.equals(true) | t.totalCharged.isBiggerThanValue(0)),
            ))
          .getSingleOrNull();
      if (configuredFee == null) effectiveEnrollmentStatus = 'pending_fee';
    }

    final resolvedQr = qrIdentityCode ??
        existing?.qrIdentityCode ??
        'SEAS-STU-${studentId.substring(0, 8).toUpperCase()}';

    await _db.into(_db.students).insertOnConflictUpdate(
          StudentsCompanion.insert(
            id: studentId,
            institutionId: institutionId,
            academicUnitId: Value(academicUnitId ?? existing?.academicUnitId),
            userId: Value(userId ?? existing?.userId),
            academicNumber: cleanCode,
            seatingNumber: Value(cleanSeat ?? existing?.seatingNumber),
            fullName: cleanName,
            classSection: Value(classSection ?? existing?.classSection),
            guardianPhone: Value(guardianPhone ?? existing?.guardianPhone),
            enrollmentStatus: Value(effectiveEnrollmentStatus),
            qrIdentityCode: Value(resolvedQr),
            createdAt: createdAt,
            updatedAt: now,
            deletedAt: const Value(null),
            syncStatus: const Value(SyncStateValues.pending),
          ),
        );

    final entity = StudentEntity(
      id: studentId,
      institutionId: institutionId,
      academicUnitId: academicUnitId ?? existing?.academicUnitId,
      userId: userId ?? existing?.userId,
      academicNumber: cleanCode,
      seatingNumber: cleanSeat ?? existing?.seatingNumber,
      fullName: cleanName,
      classSection: classSection ?? existing?.classSection,
      guardianPhone: guardianPhone ?? existing?.guardianPhone,
      enrollmentStatus: effectiveEnrollmentStatus,
      qrIdentityCode: resolvedQr,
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
  }

  @override
  Future<void> setStudentEnrollmentStatus({
    required String studentId,
    required String enrollmentStatus,
  }) async {
    final now = DateTime.now().toUtc();
    await _db.transaction<void>(() async {
      final existing =
          await (_db.select(_db.students)..where((t) => t.id.equals(studentId))).getSingleOrNull();
      if (existing == null) return;

      if (enrollmentStatus == 'active') {
        final institution = await (_db.select(_db.institutions)
              ..where((t) => t.id.equals(existing.institutionId) & t.deletedAt.isNull()))
            .getSingleOrNull();
        if (institution?.feesEnabled == true &&
            institution?.feeAdmissionPolicy == 'require_fee_setup') {
          final configuredFee = await (_db.select(_db.studentFeeAccounts)
                ..where(
                  (t) =>
                      t.institutionId.equals(existing.institutionId) &
                      t.studentId.equals(studentId) &
                      (t.isExempted.equals(true) | t.totalCharged.isBiggerThanValue(0)),
                ))
              .getSingleOrNull();
          if (configuredFee == null) {
            throw StateError(
              'FEE_SETUP_REQUIRED: لا يمكن تفعيل قيد الطالب قبل تسجيل رسومه أو إعفائه.',
            );
          }
        }
      }

      await (_db.update(_db.students)..where((t) => t.id.equals(studentId))).write(
        StudentsCompanion(
          enrollmentStatus: Value(enrollmentStatus),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      final mapped = _mapRow(existing);
      await _db.enqueueOutboxChange(
        entityType: 'students',
        entityId: studentId,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          ...mapped.toSupabaseJson(),
          'enrollment_status': enrollmentStatus,
          'updated_at': now.toIso8601String(),
        },
      );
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
        supabasePayload: <String, dynamic>{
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
        primaryColor: row.primaryColor,
        secondaryColor: row.secondaryColor,
        accentColor: row.accentColor,
        defaultLocale: row.defaultLocale,
        subscriptionStatus: row.subscriptionStatus,
        contactPhone: row.contactPhone,
        contactEmail: row.contactEmail,
        address: row.address,
        portalEnabled: row.portalEnabled,
        feesEnabled: row.feesEnabled,
        feeAdmissionPolicy: row.feeAdmissionPolicy,
        createdAtUtc: row.createdAt.toUtc(),
        updatedAtUtc: row.updatedAt.toUtc(),
        syncStatus: row.syncStatus,
      );

  StudentEntity _mapRow(StudentRow row) => StudentEntity(
        id: row.id,
        institutionId: row.institutionId,
        academicUnitId: row.academicUnitId,
        userId: row.userId,
        academicNumber: row.academicNumber,
        seatingNumber: row.seatingNumber,
        fullName: row.fullName,
        classSection: row.classSection,
        guardianPhone: row.guardianPhone,
        enrollmentStatus: row.enrollmentStatus,
        qrIdentityCode: row.qrIdentityCode,
        createdAtUtc: row.createdAt.toUtc(),
        updatedAtUtc: row.updatedAt.toUtc(),
        deletedAtUtc: row.deletedAt?.toUtc(),
        syncStatus: row.syncStatus,
      );
}
