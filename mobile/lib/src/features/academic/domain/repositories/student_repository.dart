import '../entities/student_entity.dart';

/// Pure domain contract for Offline-First Institution & Learner persistence.
abstract interface class StudentRepository {
  /// Ensures or updates an institution profile including branding, logo, and portal settings.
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
  });

  /// Reactive stream of the active institution profile & branding.
  Stream<InstitutionEntity?> watchInstitution(String institutionId);

  /// Finds an institution by its public code (used by Learner/Guardian offline portal login).
  Future<InstitutionEntity?> findInstitutionByCode(String code);

  /// Returns all local institutions for quick offline portal/login selection.
  Future<List<InstitutionEntity>> listInstitutions();

  /// Reactive stream of active (non-deleted) learners in an institution.
  Stream<List<StudentEntity>> watchStudents(String institutionId);

  /// Fast local lookup by shaded/QR academic number during offline grading.
  Future<StudentEntity?> findByAcademicNumber({
    required String institutionId,
    required String academicNumber,
  });

  /// Atomically saves a learner locally and enqueues an outbox change for Supabase sync.
  Future<StudentEntity> upsertStudent({
    String? id,
    required String institutionId,
    String? academicUnitId,
    required String academicNumber,
    required String fullName,
    String? classSection,
    String? guardianPhone,
  });

  /// Soft-deletes a learner (`deleted_at = UTC now`) so deletions propagate cleanly across devices.
  Future<void> softDeleteStudent(String studentId);
}
