// Pure domain entities and repository interface for SEAS OMR Stage 2 & Stage 3 Functional Workflows.
//
// Covers:
// 1. Decoupled Teacher Profiles (created before login account, linked/invited later without duplicates).
// 2. Multi-subject / multi-class / multi-section assignments (active / paused / ended) & timetable teacher eligibility.
// 3. Bell Schedule templates (Periods 1..7 + Breaks).
// 4. Centralized Students + Fee Categories + Idempotent Batch Fee Generation + Audited Payment Reversals.
// 5. Hierarchical OMR Question Groups (MCQ & TRUE_FALSE only) + Multi-Version Immutable Exam Snapshots.
// 6. Strict Results Review / Approve / Publish separation with immutable audit trails.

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
  bool get isActive => employmentStatus == 'active';
}

/// Teacher profile data staged from a validated workbook row.
class TeacherProfileImportDraft {
  final int sourceRow;
  final String fullName;
  final String? employeeCode;
  final String? specialization;
  final String? phone;
  final String? email;
  final String? validationError;

  const TeacherProfileImportDraft({
    this.sourceRow = 0,
    required this.fullName,
    this.employeeCode,
    this.specialization,
    this.phone,
    this.email,
    this.validationError,
  });
}

class TimetableBellScheduleEntity {
  final String id;
  final String institutionId;
  final String academicYearId;
  final int periodNumber;
  final String label;
  final String startTime;
  final String endTime;
  final bool isBreak;

  const TimetableBellScheduleEntity({
    required this.id,
    required this.institutionId,
    required this.academicYearId,
    required this.periodNumber,
    required this.label,
    required this.startTime,
    required this.endTime,
    this.isBreak = false,
  });
}

class FeeCategoryEntity {
  final String id;
  final String institutionId;
  final String name;
  final double defaultAmount;
  final String currencyCode;
  final bool isActive;

  const FeeCategoryEntity({
    required this.id,
    required this.institutionId,
    required this.name,
    required this.defaultAmount,
    this.currencyCode = 'YER',
    this.isActive = true,
  });
}

class StudentFeeChargeEntity {
  final String id;
  final String institutionId;
  final String studentId;
  final String academicYearId;
  final String? categoryId;
  final double amount;
  final double discountAmount;
  final String? dueDateIso;
  final String? notes;
  final String idempotencyKey;
  final String targetScope;
  final String? targetAcademicUnitId;
  final DateTime createdAt;

  const StudentFeeChargeEntity({
    required this.id,
    required this.institutionId,
    required this.studentId,
    required this.academicYearId,
    this.categoryId,
    required this.amount,
    this.discountAmount = 0.0,
    this.dueDateIso,
    this.notes,
    required this.idempotencyKey,
    this.targetScope = 'student',
    this.targetAcademicUnitId,
    required this.createdAt,
  });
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
  // 1. Teacher Profiles & Multi-Class Assignments
  Stream<List<TeacherProfileEntity>> watchTeacherProfiles(String institutionId);

  Future<TeacherProfileEntity> createTeacherProfile({
    required String institutionId,
    required String fullName,
    String? employeeCode,
    String? specialization,
    String? phone,
    String? email,
  });

  /// Creates all teacher profiles in one Drift transaction and matching outbox transaction.
  Future<List<TeacherProfileEntity>> createTeacherProfilesBatch({
    required String institutionId,
    required List<TeacherProfileImportDraft> drafts,
  });

  Future<TeacherProfileEntity> updateTeacherProfile({
    required String institutionId,
    required String teacherProfileId,
    required String fullName,
    String? employeeCode,
    String? specialization,
    String? phone,
    String? email,
    String? employmentStatus,
  });

  Future<TeacherProfileEntity> linkTeacherProfileToUser({
    required String institutionId,
    required String teacherProfileId,
    required String userId,
  });

  Future<List<TeacherProfileEntity>> listTeacherProfiles(String institutionId);

  Future<void> setTeacherAssignmentActiveState({
    required String institutionId,
    required String assignmentId,
    required bool isActive,
    required String actorUserId,
    String? reason,
  });

  /// Returns ONLY active teacher profiles with an active matching assignment for
  /// `(academicUnitId, subjectId, academicYearId)` — excludes owners/admins/unassigned users!
  Future<List<TeacherProfileEntity>> listEligibleTeachersForSlot({
    required String institutionId,
    required String academicUnitId,
    required String subjectId,
    required String academicYearId,
  });

  Future<bool> isTeacherEligibleForTimetable({
    required String institutionId,
    required String academicUnitId,
    required String subjectId,
    String? teacherProfileId,
    String? userId,
  });

  // 2. Bell Schedules (`Periods 1..7 + Breaks`)
  Stream<List<TimetableBellScheduleEntity>> watchBellSchedules(
    String institutionId, {
    String? academicYearId,
  });

  Future<TimetableBellScheduleEntity> upsertBellSchedule({
    String? id,
    required String institutionId,
    required String academicYearId,
    required int periodNumber,
    required String label,
    required String startTime,
    required String endTime,
    bool isBreak = false,
  });

  Future<void> seedDefaultSevenPeriodBellSchedule({
    required String institutionId,
    required String academicYearId,
  });

  // 3. Tuition Fee Categories, Idempotent Batch Charges & Audited Payment Reversals
  Stream<List<FeeCategoryEntity>> watchFeeCategories(String institutionId);

  Future<FeeCategoryEntity> upsertFeeCategory({
    String? id,
    required String institutionId,
    required String name,
    required double defaultAmount,
    String currencyCode = 'YER',
    bool isActive = true,
  });

  Future<void> seedDefaultFeeCategories({
    required String institutionId,
    String currencyCode = 'YER',
  });

  Stream<List<StudentFeeChargeEntity>> watchFeeCharges(
    String institutionId, {
    String? studentId,
  });

  Future<BatchFeeGenerationResult> generateBatchFeeCharges({
    required String institutionId,
    required String academicYearId,
    required String categoryId,
    required String batchKey,
    required double amount,
    String targetScope = 'institution',
    String? targetAcademicUnitId,
    String? studentId,
    String? dueDateIso,
    String? notes,
    String? createdBy,
  });

  /// Reverses a verified payment WITHOUT deleting it, recalculates `student_fee_accounts`,
  /// and writes an immutable entry in `audit_logs`.
  Future<void> reverseVerifiedTuitionPayment({
    required String institutionId,
    required String paymentId,
    required String actorUserId,
    required String reason,
  });

  // 4. Hierarchical Question Groups & Immutable Multi-Version Exam Snapshots
  Stream<List<QuestionGroupEntity>> watchQuestionGroups(
    String institutionId, {
    String? academicYearId,
    String? subjectId,
    String? academicUnitId,
    String? teacherProfileId,
  });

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

  void assertValidOmrQuestionType(String questionType);

  Stream<List<ExamVersionSnapshotEntity>> watchExamVersionSnapshots(
    String institutionId, {
    String? examId,
  });

  Future<ExamVersionSnapshotEntity> createLockedExamVersionSnapshot({
    required String institutionId,
    required String examId,
    required String versionCode,
    required double totalMarks,
    required List<Map<String, dynamic>> frozenQuestions,
  });

  /// Generates 1..4 locked versions (`A`, `B`, `C`, `D`) with deterministic shuffled
  /// order per version so later question bank edits NEVER affect locked exam versions.
  Future<List<ExamVersionSnapshotEntity>> generateMultipleLockedExamVersions({
    required String institutionId,
    required String examId,
    required List<Map<String, dynamic>> sourceQuestions,
    int versionCount = 2,
    required String actorUserId,
  });

  Future<ExamVersionSnapshotEntity?> getExamVersionSnapshot(String snapshotId);

  // 5. Results Separation (Review -> Approve -> Publish)
  Future<void> approveExamSubmission({
    required String institutionId,
    required String submissionId,
    required String actorUserId,
    String? reason,
  });

  Future<void> publishExamResults({
    required String institutionId,
    required String examId,
    required String actorUserId,
    String? reason,
  });
}
