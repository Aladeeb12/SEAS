import '../entities/student_entity.dart';

/// Pure domain contract for Institution & Student persistence.
abstract interface class StudentRepository {
  /// Ensures or updates an institution profile including branding, logo, colors, and portal settings.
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
    bool feesEnabled = false,
    String feeAdmissionPolicy = 'allow',
  });

  /// Reactive stream of the active institution profile & branding.
  Stream<InstitutionEntity?> watchInstitution(String institutionId);

  /// Finds an institution by its unique code.
  Future<InstitutionEntity?> findInstitutionByCode(String code);

  /// Returns all local institutions.
  Future<List<InstitutionEntity>> listInstitutions();

  /// Reactive stream of non-deleted students in an institution (optionally including archived).
  Stream<List<StudentEntity>> watchStudents(
    String institutionId, {
    bool includeArchived = true,
  });

  /// Fast local lookup by academic number.
  Future<StudentEntity?> findByAcademicNumber({
    required String institutionId,
    required String academicNumber,
  });

  /// Atomically saves a student (with seating number, enrollment status & QR ID) and enqueues sync.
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
  });

  /// Inserts or updates a batch in one local transaction and one outbox transaction.
  /// If any row fails, every row in the batch is rolled back.
  Future<List<StudentEntity>> upsertStudentsBatch({
    required String institutionId,
    required List<StudentImportDraft> students,
  });

  /// Archives or restores a student without destroying historical exam records.
  Future<void> setStudentEnrollmentStatus({
    required String studentId,
    required String enrollmentStatus,
  });

  /// Soft-deletes a student (`deleted_at = UTC now`) so deletions propagate cleanly across devices.
  Future<void> softDeleteStudent(String studentId);
}
