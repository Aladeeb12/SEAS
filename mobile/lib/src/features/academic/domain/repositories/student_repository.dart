import '../entities/student_entity.dart';

/// Pure domain contract for Offline-First Institution & Student persistence.
abstract interface class StudentRepository {
  /// Ensures a local institution record exists before creating offline exams/students.
  Future<InstitutionEntity> upsertInstitution({
    String? id,
    required String code,
    required String name,
    String institutionType = 'SCHOOL',
    String? academicYear,
  });

  /// Reactive stream of active (non-deleted) students in an institution.
  Stream<List<StudentEntity>> watchStudents(String institutionId);

  /// Fast local lookup by shaded/QR academic number during offline grading.
  Future<StudentEntity?> findByAcademicNumber({
    required String institutionId,
    required String academicNumber,
  });

  /// Atomically saves a student locally and enqueues an outbox change for Supabase sync.
  Future<StudentEntity> upsertStudent({
    String? id,
    required String institutionId,
    String? academicUnitId,
    required String academicNumber,
    required String fullName,
    String? classSection,
    String? guardianPhone,
  });

  /// Soft-deletes a student (`deleted_at = UTC now`) so deletions propagate cleanly across devices.
  Future<void> softDeleteStudent(String studentId);
}
