import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';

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

class ProvisionedTeacherResult {
  final TeacherProfileEntity profile;
  final bool accountCreated;
  final String? loginIdentifier;
  final String? initialPin;

  const ProvisionedTeacherResult({
    required this.profile,
    required this.accountCreated,
    this.loginIdentifier,
    this.initialPin,
  });
}

class TeacherBulkImportResult {
  final int createdProfilesCount;
  final int createdAccountsCount;
  final int skippedCount;
  final List<ProvisionedTeacherResult> provisioned;

  const TeacherBulkImportResult({
    required this.createdProfilesCount,
    required this.createdAccountsCount,
    required this.skippedCount,
    required this.provisioned,
  });
}

class AcademicRolloverSummary {
  final String newYearId;
  final String newYearName;
  final int clonedUnitsCount;
  final int promotedStudentsCount;
  final int graduatedStudentsCount;
  final int retainedStudentsCount;
  final int clonedAssignmentsCount;
  final int clonedBellsCount;

  const AcademicRolloverSummary({
    required this.newYearId,
    required this.newYearName,
    required this.clonedUnitsCount,
    required this.promotedStudentsCount,
    required this.graduatedStudentsCount,
    required this.retainedStudentsCount,
    required this.clonedAssignmentsCount,
    required this.clonedBellsCount,
  });
}

class QuickSchoolTemplateResult {
  final String academicYearId;
  final int unitsCreated;
  final int subjectsCreated;
  final int bellsCreated;

  const QuickSchoolTemplateResult({
    required this.academicYearId,
    required this.unitsCreated,
    required this.subjectsCreated,
    required this.bellsCreated,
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
  final bool serverConfirmed;
  final double totalMarks;
  final String questionsSnapshotJson;
  final String? snapshotHash;
  final DateTime lockedAt;

  const ExamVersionSnapshotEntity({
    required this.id,
    required this.institutionId,
    required this.examId,
    required this.versionCode,
    required this.isLocked,
    this.serverConfirmed = false,
    required this.totalMarks,
    required this.questionsSnapshotJson,
    this.snapshotHash,
    required this.lockedAt,
  });

  /// Canonical SHA-256 hash over frozen version questions (order, text, answer, marks, options).
  static String computeSnapshotHash(List<Map<String, dynamic>> frozenQuestions) {
    final canonical = frozenQuestions
        .map(
          (q) => <String, dynamic>{
            'id': (q['id'] ?? q['source_question_id'] ?? '').toString(),
            'question_number': q['question_number'],
            'question_type': (q['question_type'] ?? 'MCQ').toString().toUpperCase(),
            'question_text': (q['question_text'] ?? '').toString(),
            'correct_answer': (q['correct_answer'] ?? '').toString(),
            'max_marks': (q['max_marks'] as num?)?.toDouble() ?? 1.0,
            'options': q['options'] ?? const <dynamic>[],
          },
        )
        .toList();
    return sha256.convert(utf8.encode(jsonEncode(canonical))).toString();
  }

  /// Verifies that [questionsSnapshotJson] still matches [snapshotHash] bit-for-bit.
  bool verifySnapshotIntegrity() {
    if (snapshotHash == null || snapshotHash!.isEmpty) return false;
    try {
      final decoded = (jsonDecode(questionsSnapshotJson) as List<dynamic>)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      return computeSnapshotHash(decoded) == snapshotHash;
    } catch (_) {
      return false;
    }
  }

  /// Parses this locked exam version snapshot into ordered [SheetQuestionSpec] items
  /// ready for both multi-version sheet printing and automatic A/B/C/D OMR grading.
  List<SheetQuestionSpec> toSheetQuestionSpecs() {
    try {
      final raw = jsonDecode(questionsSnapshotJson) as List<dynamic>;
      final specs = <SheetQuestionSpec>[];
      for (var i = 0; i < raw.length; i++) {
        final m = Map<String, dynamic>.from(raw[i] as Map);
        final qNo = (m['question_number'] as num?)?.toInt() ?? (i + 1);
        final qType = OmrQuestionType.fromWire((m['question_type'] ?? 'MCQ').toString());
        final correct = (m['correct_answer'] ??
                m['correct_option'] ??
                (qType == OmrQuestionType.trueFalse ? 'T' : '1'))
            .toString();
        final marks = ((m['max_marks'] ?? m['marks']) as num?)?.toDouble() ?? 1.0;
        final rawOpts = m['options'];
        final parsedOpts = rawOpts is List<dynamic>
            ? rawOpts.map((e) => e.toString()).toList()
            : const <String>[];
        specs.add(
          SheetQuestionSpec(
            questionNumber: qNo,
            type: qType,
            correctOption: correct,
            marks: marks > 0 ? marks : 1.0,
            questionText: ((m['question_text'] ?? m['text']) as String?) ?? '',
            options: parsedOpts,
            sourceQuestionId: (m['source_question_id'] ?? m['id'])?.toString(),
          ),
        );
      }
      specs.sort((a, b) => a.questionNumber.compareTo(b.questionNumber));
      return specs;
    } catch (_) {
      return const <SheetQuestionSpec>[];
    }
  }

  /// Maps each version-local `question_number` in this shuffled form back to its
  /// canonical `question_number` in Form A (`canonical_question_number`), ensuring
  /// multi-version (A/B/C/D) psychometric item analysis compares identical questions!
  Map<int, int> canonicalQuestionNumberMap() {
    final map = <int, int>{};
    try {
      final raw = jsonDecode(questionsSnapshotJson) as List<dynamic>;
      for (var i = 0; i < raw.length; i++) {
        final m = Map<String, dynamic>.from(raw[i] as Map);
        final localNo = (m['question_number'] as num?)?.toInt() ?? (i + 1);
        final canonicalNo = (m['canonical_question_number'] as num?)?.toInt() ?? localNo;
        map[localNo] = canonicalNo;
      }
    } catch (_) {}
    return map;
  }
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
    String? id,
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

  /// Recomputes SHA-256 over the stored snapshot payload and verifies it matches `snapshotHash`.
  Future<bool> verifyExamVersionSnapshotIntegrity(String snapshotId);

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

  // 6. Smart Cohesiveness Workflows (Zero Double Entry + Automatic Rollover + Quick School Setup)

  /// Creates a teacher profile AND optionally auto-creates & activates a linked `teacher`
  /// login account in a single atomic transaction (eliminating double entry in Users screen).
  Future<ProvisionedTeacherResult> createTeacherProfileWithAutoAccount({
    required String institutionId,
    required String fullName,
    String? employeeCode,
    String? specialization,
    String? phone,
    String? email,
    bool autoCreateAccount = true,
    String? initialPin,
    String? actorUserId,
  });

  /// Imports teachers in bulk from Excel/CSV rows with optional automatic login activation.
  Future<TeacherBulkImportResult> importTeachersBulk({
    required String institutionId,
    required List<Map<String, String?>> rows,
    bool autoCreateAccounts = true,
    String? defaultPin,
    String? actorUserId,
  });

  /// Rolls over to a new Academic Year automatically: clones hierarchy, promotes active
  /// students (preserving history, guardians, and accounts), marks final-grade students
  /// as graduated (with optional per-student retention overrides), and optionally copies
  /// bell schedules & teacher assignments.
  Future<AcademicRolloverSummary> executeAcademicYearRollover({
    required String institutionId,
    required String sourceAcademicYearId,
    required String newYearName,
    required String newStartDateIso,
    required String newEndDateIso,
    Map<String, String>? customPromotionMap,
    Set<String> retainedStudentIds = const <String>{},
    bool copyBellSchedule = true,
    bool copyTeacherAssignments = true,
    required String actorUserId,
  });

  /// Seeds a ready-to-use school/institute structure (Academic Year, Terms, Grades,
  /// Sections, Core Subjects, and 7-Period Bell Schedule) in one click.
  Future<QuickSchoolTemplateResult> seedQuickSchoolTemplate({
    required String institutionId,
    required String templateType,
    required String academicYearName,
    String startDateIso = '2026-09-01',
    String endDateIso = '2027-06-30',
  });

  // 7. Customizable Grading Schemes & Manual / Coursework / OMR Unified Gradebook
  Stream<GradingSchemeEntity> watchActiveGradingScheme(
    String institutionId, {
    String? academicYearId,
    String? termId,
  });

  Future<GradingSchemeEntity> upsertGradingScheme({
    String? id,
    required String institutionId,
    String? academicYearId,
    String? termId,
    String name = 'نظام التقييم المعتمد',
    required String homeworkLabel,
    required double homeworkMax,
    required String courseworkLabel,
    required double courseworkMax,
    required String examLabel,
    required double examMax,
    double passPercentage = 50.0,
  });

  Stream<List<StudentSubjectGradeEntity>> watchStudentSubjectGrades(
    String institutionId, {
    String? academicYearId,
    String? termId,
    String? academicUnitId,
    String? subjectId,
    String? studentId,
  });

  Future<StudentSubjectGradeEntity> upsertStudentSubjectGrade({
    String? id,
    required String institutionId,
    required String academicYearId,
    String? termId,
    required String academicUnitId,
    required String subjectId,
    required String studentId,
    String? teacherId,
    required double homeworkScore,
    required double homeworkMax,
    required double courseworkScore,
    required double courseworkMax,
    required double examScore,
    required double examMax,
    String examSource = 'manual',
    String? linkedExamId,
    String approvalStatus = 'approved',
    String? notes,
  });

  Future<int> saveStudentSubjectGradesBatch({
    required String institutionId,
    required String academicYearId,
    String? termId,
    required String academicUnitId,
    required String subjectId,
    String? teacherId,
    required GradingSchemeEntity scheme,
    required List<
            ({
              String studentId,
              double homeworkScore,
              double courseworkScore,
              double examScore,
              String examSource,
              String? linkedExamId,
              String? notes,
            })>
        entries,
    String approvalStatus = 'approved',
  });
}

/// Customizable school grading scheme (`واجبات | أعمال الشهر/الفصل | اختبار`).
class GradingSchemeEntity {
  final String id;
  final String institutionId;
  final String? academicYearId;
  final String? termId;
  final String name;
  final String homeworkLabel;
  final double homeworkMax;
  final String courseworkLabel;
  final double courseworkMax;
  final String examLabel;
  final double examMax;
  final double passPercentage;
  final bool isDefault;
  final DateTime updatedAtUtc;

  const GradingSchemeEntity({
    required this.id,
    required this.institutionId,
    this.academicYearId,
    this.termId,
    this.name = 'نظام التقييم المعتمد',
    this.homeworkLabel = 'واجبات',
    this.homeworkMax = 20.0,
    this.courseworkLabel = 'أعمال الفصل / الشهر',
    this.courseworkMax = 30.0,
    this.examLabel = 'اختبار',
    this.examMax = 50.0,
    this.passPercentage = 50.0,
    this.isDefault = true,
    required this.updatedAtUtc,
  });

  double get maxTotalScore {
    final sum = homeworkMax + courseworkMax + examMax;
    return sum > 0 ? sum : 100.0;
  }

  static GradingSchemeEntity defaultFor(String institutionId, {String? academicYearId, String? termId}) {
    return GradingSchemeEntity(
      id: 'default-$institutionId',
      institutionId: institutionId,
      academicYearId: academicYearId,
      termId: termId,
      updatedAtUtc: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }
}

/// Unified student subject grade combining Homework, Coursework/Monthly, and Manual/OMR Exam scores.
class StudentSubjectGradeEntity {
  final String id;
  final String institutionId;
  final String academicYearId;
  final String? termId;
  final String academicUnitId;
  final String subjectId;
  final String studentId;
  final String? teacherId;
  final double homeworkScore;
  final double homeworkMax;
  final double courseworkScore;
  final double courseworkMax;
  final double examScore;
  final double examMax;
  final String examSource; // 'manual' | 'omr'
  final String? linkedExamId;
  final double totalScore;
  final double maxTotalScore;
  final String approvalStatus; // 'draft' | 'approved'
  final String? notes;
  final DateTime updatedAtUtc;

  const StudentSubjectGradeEntity({
    required this.id,
    required this.institutionId,
    required this.academicYearId,
    this.termId,
    required this.academicUnitId,
    required this.subjectId,
    required this.studentId,
    this.teacherId,
    required this.homeworkScore,
    required this.homeworkMax,
    required this.courseworkScore,
    required this.courseworkMax,
    required this.examScore,
    required this.examMax,
    this.examSource = 'manual',
    this.linkedExamId,
    required this.totalScore,
    required this.maxTotalScore,
    this.approvalStatus = 'approved',
    this.notes,
    required this.updatedAtUtc,
  });

  double get percentage =>
      maxTotalScore <= 0 ? 0.0 : double.parse(((totalScore / maxTotalScore) * 100.0).toStringAsFixed(1));
}
