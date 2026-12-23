/// Pure domain entities and repository interface for **Stage 2 Core Data & Identity Integration**.
///
/// Covers:
/// 1. Decoupled Teacher Profiles (created before login account, linked later without duplicates).
/// 2. Multi-subject / multi-class / multi-section assignments & timetable teacher eligibility.
/// 3. Centralized Students + idempotent batch tuition fee generation.
/// 4. Hierarchical OMR Question Groups (MCQ & TRUE_FALSE only) + immutable Exam Version snapshots.
/// 5. Multi-institution memberships cache.

class TeacherProfileEntity {
  final String id;
  final String institutionId;
  final String? userId;
  final String? employeeCode;
  final String fullName;
  final String? specialization;
  final String? phone;
  final String? email;
  final String employmentStatus;

  const TeacherProfileEntity({
    required this.id,
    required this.institutionId,
    this.userId,
    this.employeeCode,
    required this.fullName,
    this.specialization,
    this.phone,
    this.email,
    this.employmentStatus = 'active',
  });

  bool get hasLinkedAccount => userId != null && userId!.trim().isNotEmpty;
}

class BatchFeeGenerationResult {
  final String batchKey;
  final int createdCount;
  final int skippedCount;

  const BatchFeeGenerationResult({
    required this.batchKey,
    required this.createdCount,
    required this.skippedCount,
  });
}

class QuestionGroupEntity {
  final String id;
  final String institutionId;
  final String academicYearId;
  final String? termId;
  final String? academicUnitId;
  final String subjectId;
  final String? teacherProfileId;
  final String title;
  final String? periodLabel;
  final String status;

  const QuestionGroupEntity({
    required this.id,
    required this.institutionId,
    required this.academicYearId,
    this.termId,
    this.academicUnitId,
    required this.subjectId,
    this.teacherProfileId,
    required this.title,
    this.periodLabel,
    this.status = 'draft',
  });
}

class ExamVersionSnapshotEntity {
  final String id;
  final String institutionId;
  final String examId;
  final String versionCode;
  final bool isLocked;
  final double totalMarks;
  final String questionsSnapshotJson;
  final DateTime lockedAt;

  const ExamVersionSnapshotEntity({
    required this.id,
    required this.institutionId,
    required this.examId,
    required this.versionCode,
    required this.isLocked,
    required this.totalMarks,
    required this.questionsSnapshotJson,
    required this.lockedAt,
  });
}

abstract interface class Stage2IntegrationRepository {
  /// Creates a teacher profile WITHOUT requiring an existing auth/user account.
  Future<TeacherProfileEntity> createTeacherProfile({
    required String institutionId,
    required String fullName,
    String? employeeCode,
    String? specialization,
    String? phone,
    String? email,
  });

  /// Links an existing `userId` to a decoupled teacher profile (blocks duplicate links).
  Future<TeacherProfileEntity> linkTeacherProfileToUser({
    required String institutionId,
    required String teacherProfileId,
    required String userId,
  });

  Future<List<TeacherProfileEntity>> listTeacherProfiles(String institutionId);

  /// Validates whether a teacher (by `teacherProfileId` or `userId`) is eligible
  /// to be scheduled for `(academicUnitId, subjectId)` — blocks owners/admins without
  /// an active teacher profile & matching assignment!
  Future<bool> isTeacherEligibleForTimetable({
    required String institutionId,
    required String academicUnitId,
    required String subjectId,
    String? teacherProfileId,
    String? userId,
  });

  /// Idempotently generates tuition fee charges for all targeted students using a
  /// deterministic `idempotencyKey` (`institution:year:category:batchKey:student`).
  Future<BatchFeeGenerationResult> generateBatchFeeCharges({
    required String institutionId,
    required String academicYearId,
    required String categoryId,
    required String batchKey,
    required double amount,
    String targetScope = 'institution',
    String? targetAcademicUnitId,
    String? dueDateIso,
    String? notes,
    String? createdBy,
  });

  /// Creates a hierarchical OMR Question Group linked to Year, Term, Class, Subject & Teacher.
  Future<QuestionGroupEntity> createQuestionGroup({
    required String institutionId,
    required String academicYearId,
    String? termId,
    String? academicUnitId,
    required String subjectId,
    String? teacherProfileId,
    required String title,
    String? periodLabel,
    String status = 'draft',
  });

  /// Validates strict SEAS OMR question type policy (`MCQ` & `TRUE_FALSE` only).
  void assertValidOmrQuestionType(String questionType);

  /// Locks an immutable Exam Version Snapshot so later question bank edits NEVER affect it.
  Future<ExamVersionSnapshotEntity> createLockedExamVersionSnapshot({
    required String institutionId,
    required String examId,
    required String versionCode,
    required double totalMarks,
    required List<Map<String, dynamic>> frozenQuestions,
  });

  Future<ExamVersionSnapshotEntity?> getExamVersionSnapshot(String snapshotId);
}
