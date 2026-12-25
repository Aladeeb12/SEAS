import '../entities/institutional_entities.dart';

/// Pure domain contract for Phase 3 Institutional Management:
/// - Academic Years & Terms
/// - Educational Structure (Stages -> Levels -> Classes -> Sections)
/// - Subjects
/// - Guardians & Multi-Student Links
/// - Teacher Assignments (Teacher <-> Subject <-> Class <-> Academic Year)
/// - Announcements & Append-Only Audit Logs
abstract interface class InstitutionalRepository {
  // Academic Years & Terms
  Stream<List<AcademicYearEntity>> watchAcademicYears(String institutionId);
  Future<AcademicYearEntity> upsertAcademicYear({
    String? id,
    required String institutionId,
    required String name,
    required String startDateIso,
    required String endDateIso,
    bool isCurrent = false,
  });

  Stream<List<AcademicTermEntity>> watchTerms(String institutionId, {String? academicYearId});
  Future<AcademicTermEntity> upsertTerm({
    String? id,
    required String institutionId,
    required String academicYearId,
    required String name,
    int termOrder = 1,
    String? startDateIso,
    String? endDateIso,
    bool isCurrent = false,
  });

  // Educational Structure (Stages -> Levels -> Classes -> Sections)
  Stream<List<AcademicUnitEntity>> watchAcademicUnits(String institutionId);
  Future<AcademicUnitEntity> upsertAcademicUnit({
    String? id,
    required String institutionId,
    String? academicYearId,
    String? parentId,
    String? code,
    required String name,
    required String unitLevel,
    int displayOrder = 0,
  });

  /// Imports hierarchical stages/levels/classes/sections atomically.
  Future<int> importAcademicStructureBatch({
    required String institutionId,
    required String academicYearId,
    required List<AcademicStructureImportDraft> drafts,
  });
  Future<void> softDeleteAcademicUnit(String unitId);

  // Subjects
  Stream<List<SubjectEntity>> watchSubjects(String institutionId);
  Future<SubjectEntity> upsertSubject({
    String? id,
    required String institutionId,
    String? stageUnitId,
    required String code,
    required String name,
    String? nameEn,
    bool isActive = true,
  });

  /// Imports a subject directory atomically and resolves optional stage names.
  Future<int> importSubjectsBatch({
    required String institutionId,
    required List<SubjectImportDraft> drafts,
  });

  // Guardians & Multi-Student Links
  Stream<List<GuardianEntity>> watchGuardians(String institutionId);
  Future<GuardianEntity> upsertGuardian({
    String? id,
    required String institutionId,
    String? userId,
    required String fullName,
    String? phone,
    String? email,
    bool isActive = true,
  });

  Stream<List<StudentGuardianLinkEntity>> watchStudentGuardianLinks(String institutionId);
  Future<StudentGuardianLinkEntity> linkStudentToGuardian({
    String? id,
    required String institutionId,
    required String studentId,
    required String guardianId,
    String relationshipType = 'parent',
    bool canViewResults = true,
    bool canViewSchedule = true,
    bool canReceiveAnnouncements = true,
  });
  Future<void> removeStudentGuardianLink(String linkId);

  // Teacher Assignments (Explicit Relational Scope)
  Stream<List<TeacherAssignmentEntity>> watchTeacherAssignments(
    String institutionId, {
    String? teacherId,
  });
  Future<TeacherAssignmentEntity> upsertTeacherAssignment({
    String? id,
    required String institutionId,
    required String teacherId,
    required String subjectId,
    required String academicUnitId,
    required String academicYearId,
    String? termId,
    bool isActive = true,
  });
  Future<void> removeTeacherAssignment(String assignmentId);

  // Announcements & Immutable Audit Trail
  Stream<List<AnnouncementEntity>> watchAnnouncements(String institutionId);
  Future<AnnouncementEntity> publishAnnouncement({
    String? id,
    required String institutionId,
    String? targetAcademicUnitId,
    required String audience,
    required String title,
    required String body,
    String? createdBy,
    bool isPublished = true,
  });

  Stream<List<AuditLogEntity>> watchAuditLogs(String institutionId, {int limit = 100});
}
