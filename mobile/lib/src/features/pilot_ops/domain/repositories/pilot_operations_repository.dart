import '../entities/pilot_entities.dart';

/// Pure domain contract for Rapid School Pilot Operations:
/// Timetable, Daily & Lesson Attendance, 4-Type Homework, Student Notes,
/// Central Notification Center, Student Tuition Fees (separated from SaaS),
/// Optional Result Access Hold Policy, Periodic Reports, and WhatsApp Settings.
abstract interface class PilotOperationsRepository {
  // 1. Linked Accounts — Find or Create Guardian without Duplication
  Future<({String guardianId, bool reused})> findOrCreateGuardianAndLink({
    required String institutionId,
    required String studentId,
    required String guardianFullName,
    String? guardianPhone,
    String? guardianEmail,
    String relationshipType = 'father',
  });

  // 2. Timetable Management (with Teacher & Class Conflict Guard)
  Stream<List<TimetableSlotEntity>> watchTimetable(
    String institutionId, {
    String? academicUnitId,
    String? teacherId,
    Set<String>? teacherIds,
  });
  Future<TimetableSlotEntity> upsertTimetableSlot({
    String? id,
    required String institutionId,
    required String academicYearId,
    String? termId,
    required String academicUnitId,
    required String subjectId,
    required String teacherId,
    String? teacherProfileId,
    required int dayOfWeek,
    required int periodNumber,
    required String startTime,
    required String endTime,
    String? roomName,
  });
  Future<void> deleteTimetableSlot(String slotId);

  // 3. Attendance (Daily & Lesson + Approval + Post-Approval Notifications ONLY)
  Stream<List<AttendanceSessionEntity>> watchAttendanceSessions(String institutionId, {String? dateIso});
  Stream<List<AttendanceEntryEntity>> watchAttendanceEntries(String sessionId);
  Stream<List<AttendanceEntryEntity>> watchStudentApprovedAttendance(String institutionId, String studentId);
  Future<AttendanceSessionEntity> createOrOpenAttendanceSession({
    required String institutionId,
    required String academicYearId,
    required String academicUnitId,
    required String attendanceMode,
    String? timetableSlotId,
    String? subjectId,
    String? teacherId,
    required String attendanceDateIso,
    required String recordedBy,
  });
  Future<void> recordAttendanceStatus({
    required String institutionId,
    required String sessionId,
    required String attendanceMode,
    String? timetableSlotId,
    required String studentId,
    required String academicUnitId,
    required String attendanceDateIso,
    required String status,
    String? reason,
    required String recordedBy,
  });
  Future<int> approveAttendanceSessionAndNotify({
    required String sessionId,
    required String approvedBy,
  });

  // 4. Homework & Exercises (4 Types + Split Completion vs Grading + Auto-Grade MCQ/TF)
  Stream<List<HomeworkAssignmentEntity>> watchHomeworkAssignments(String institutionId, {String? academicUnitId});
  Stream<List<HomeworkSubmissionEntity>> watchHomeworkSubmissions(String homeworkId);
  Stream<List<HomeworkSubmissionEntity>> watchStudentHomeworkSubmissions(String institutionId, String studentId);
  Future<HomeworkAssignmentEntity> createHomeworkAssignment({
    required String institutionId,
    required String academicYearId,
    String? termId,
    required String academicUnitId,
    required String subjectId,
    required String teacherId,
    required String title,
    String? description,
    required String homeworkType,
    List<Map<String, dynamic>> questions = const <Map<String, dynamic>>[],
    double maxScore = 10.0,
    DateTime? dueAtUtc,
    bool requireGradeApproval = true,
    bool enforceTeacherScope = false,
  });
  Future<HomeworkSubmissionEntity> submitHomework({
    required String institutionId,
    required String homeworkId,
    required String studentId,
    required String completionStatus,
    Map<String, dynamic> answers = const <String, dynamic>{},
    String? attachmentPath,
  });
  Future<HomeworkSubmissionEntity> gradeHomeworkSubmission({
    required String submissionId,
    required double awardedScore,
    required String gradingStatus, // graded | approved | needs_revision
    String? teacherFeedback,
    required String actorUserId,
    bool enforceTeacherScope = false,
  });

  // 5. Student Notes (with strict privacy levels)
  Stream<List<StudentNoteEntity>> watchStudentNotes(
    String institutionId, {
    String? studentId,
    bool includeAdminOnly = false,
    bool guardianOrStudentOnly = false,
    bool isStudentRole = false,
  });
  Future<StudentNoteEntity> addStudentNote({
    required String institutionId,
    required String studentId,
    required String authorUserId,
    required String noteType,
    required String privacyLevel,
    required String title,
    required String body,
  });

  // 6. Central Notification Center (Deduplicated)
  Stream<List<AppNotificationEntity>> watchNotifications(String institutionId, String userId);
  Stream<int> watchUnreadNotificationsCount(String institutionId, String userId);
  Future<void> markNotificationRead(String notificationId);
  Future<void> enqueueNotification({
    required String institutionId,
    required String userId,
    String? studentId,
    required String eventType,
    required String title,
    required String body,
    String? deepLinkRoute,
    String? dedupKey,
  });

  // 7. Student Tuition Fees (Strictly Separated from SEAS OMR SaaS Billing!)
  Stream<List<StudentFeeAccountEntity>> watchFeeAccounts(String institutionId);
  Stream<List<StudentFeePaymentEntity>> watchFeePayments(String institutionId, {String? studentId});
  Future<StudentFeeAccountEntity> upsertStudentFeeAccount({
    required String institutionId,
    required String studentId,
    required String academicYearId,
    String currencyCode = 'YER',
    double addChargeAmount = 0.0,
    double addDiscountAmount = 0.0,
    bool? isExempted,
    String? exemptionReason,
    required String actorUserId,
  });
  Future<StudentFeePaymentEntity> recordTuitionPayment({
    required String institutionId,
    required String accountId,
    required String studentId,
    required double amount,
    String currencyCode = 'YER',
    required String paymentMethod, // cash | bank_transfer
    String? bankName,
    String? transferReference,
    String? notes,
    required String recordedBy,
  });
  Future<StudentFeePaymentEntity> verifyTuitionPayment({
    required String paymentId,
    required String verifierUserId,
    required bool isInstitutionOwner,
    required bool approve,
    String? reason,
  });

  // 8. Optional Fee-Based Result Access Policy & Per-Student Holds
  Stream<ResultAccessPolicyEntity?> watchResultAccessPolicy(String institutionId);
  Stream<List<StudentResultHoldEntity>> watchStudentResultHolds(String institutionId);
  Future<ResultAccessPolicyEntity> saveResultAccessPolicy({
    required String institutionId,
    required String policyMode,
    required double minArrearsAmount,
    List<String> targetExamIds = const <String>[],
    required String bannerMessageAr,
    required String bannerMessageEn,
    required bool isActive,
    required String actorUserId,
  });
  Future<void> setStudentResultHoldStatus({
    required String institutionId,
    required String studentId,
    String? examId,
    required String holdStatus, // active | exempted | released
    required String reason,
    required String actorUserId,
  });
  Future<bool> isStudentResultHeld({
    required String institutionId,
    required String examId,
    required String studentId,
  });

  // 9. Periodic Student Report Summary (Real DB Aggregation)
  Future<StudentPeriodicReportSummary> buildStudentPeriodicSummary({
    required String institutionId,
    required String studentId,
  });

  // 10. WhatsApp Business Cloud API Settings (Public Metadata ONLY — ZERO secrets in Flutter!)
  Stream<WhatsappConfigEntity?> watchWhatsappConfig(String institutionId);
  Future<WhatsappConfigEntity> saveWhatsappConfig({
    required String institutionId,
    required String providerMode,
    String? phoneNumberId,
    String? wabaId,
    String? displayPhone,
    required bool isEnabled,
    int dailyRateLimit = 500,
  });
}
