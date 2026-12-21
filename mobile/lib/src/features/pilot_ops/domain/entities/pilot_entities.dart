import 'dart:convert';

/// 1. Timetable Slot Entity (prevents class & teacher period conflicts).
class TimetableSlotEntity {
  final String id;
  final String institutionId;
  final String academicYearId;
  final String? termId;
  final String academicUnitId;
  final String subjectId;
  final String teacherId;
  final int dayOfWeek; // 0=Sat, 1=Sun, 2=Mon, 3=Tue, 4=Wed, 5=Thu, 6=Fri
  final int periodNumber;
  final String startTime;
  final String endTime;
  final String? roomName;
  final bool isActive;

  const TimetableSlotEntity({
    required this.id,
    required this.institutionId,
    required this.academicYearId,
    this.termId,
    required this.academicUnitId,
    required this.subjectId,
    required this.teacherId,
    required this.dayOfWeek,
    required this.periodNumber,
    required this.startTime,
    required this.endTime,
    this.roomName,
    this.isActive = true,
  });

  static String dayLabelAr(int day) => switch (day) {
        0 => 'السبت',
        1 => 'الأحد',
        2 => 'الإثنين',
        3 => 'الثلاثاء',
        4 => 'الأربعاء',
        5 => 'الخميس',
        _ => 'الجمعة',
      };

  static String dayLabelEn(int day) => switch (day) {
        0 => 'Sat',
        1 => 'Sun',
        2 => 'Mon',
        3 => 'Tue',
        4 => 'Wed',
        5 => 'Thu',
        _ => 'Fri',
      };
}

/// 2. Attendance Session & Entry Entities (BOTH Daily and Lesson modes).
class AttendanceSessionEntity {
  final String id;
  final String institutionId;
  final String academicYearId;
  final String academicUnitId;
  final String attendanceMode; // daily | lesson
  final String? timetableSlotId;
  final String? subjectId;
  final String? teacherId;
  final String attendanceDateIso;
  final String approvalStatus; // draft | approved
  final String recordedBy;
  final String? approvedBy;
  final DateTime? approvedAtUtc;
  final String? notes;

  const AttendanceSessionEntity({
    required this.id,
    required this.institutionId,
    required this.academicYearId,
    required this.academicUnitId,
    required this.attendanceMode,
    this.timetableSlotId,
    this.subjectId,
    this.teacherId,
    required this.attendanceDateIso,
    required this.approvalStatus,
    required this.recordedBy,
    this.approvedBy,
    this.approvedAtUtc,
    this.notes,
  });

  bool get isApproved => approvalStatus == 'approved';
}

class AttendanceEntryEntity {
  final String id;
  final String institutionId;
  final String sessionId;
  final String attendanceMode;
  final String? timetableSlotId;
  final String studentId;
  final String academicUnitId;
  final String attendanceDateIso;
  final String status; // present | absent | late | excused
  final bool inheritedFromDaily;
  final String? reason;
  final String recordedBy;
  final String approvalStatus;

  const AttendanceEntryEntity({
    required this.id,
    required this.institutionId,
    required this.sessionId,
    required this.attendanceMode,
    this.timetableSlotId,
    required this.studentId,
    required this.academicUnitId,
    required this.attendanceDateIso,
    required this.status,
    this.inheritedFromDaily = false,
    this.reason,
    required this.recordedBy,
    required this.approvalStatus,
  });
}

/// 3. Homework Assignment & Submission Entities (4 Types + Split Completion vs Grading).
class HomeworkAssignmentEntity {
  final String id;
  final String institutionId;
  final String academicYearId;
  final String? termId;
  final String academicUnitId;
  final String subjectId;
  final String teacherId;
  final String title;
  final String? description;
  final String homeworkType; // electronic | paper | paper_photo | practical_oral
  final List<Map<String, dynamic>> questions;
  final double maxScore;
  final DateTime? dueAtUtc;
  final bool allowLateSubmission;
  final bool requireGradeApproval;
  final bool isPublished;

  const HomeworkAssignmentEntity({
    required this.id,
    required this.institutionId,
    required this.academicYearId,
    this.termId,
    required this.academicUnitId,
    required this.subjectId,
    required this.teacherId,
    required this.title,
    this.description,
    required this.homeworkType,
    this.questions = const <Map<String, dynamic>>[],
    this.maxScore = 10.0,
    this.dueAtUtc,
    this.allowLateSubmission = true,
    this.requireGradeApproval = true,
    this.isPublished = true,
  });

  static String typeLabelAr(String t) => switch (t) {
        'electronic' => 'إلكتروني (تصحيح آلي/يدوي)',
        'paper' => 'ورقي / صفي',
        'paper_photo' => 'ورقي مع رفع صورة',
        'practical_oral' => 'عملي / شفهي',
        _ => t,
      };

  static String typeLabelEn(String t) => switch (t) {
        'electronic' => 'Electronic',
        'paper' => 'Paper / In-Class',
        'paper_photo' => 'Paper + Photo Upload',
        'practical_oral' => 'Practical / Oral',
        _ => t,
      };
}

class HomeworkSubmissionEntity {
  final String id;
  final String institutionId;
  final String homeworkId;
  final String studentId;
  final String completionStatus; // not_started|in_progress|submitted|late_submission|not_submitted|completed_in_class
  final String gradingStatus; // pending_review|needs_revision|graded|approved
  final Map<String, dynamic> answers;
  final String? attachmentPath;
  final DateTime? submittedAtUtc;
  final double? awardedScore; // NULLABLE — NEVER auto-assigned 0 before grading!
  final double? autoGradedScore;
  final String? teacherFeedback;
  final String? gradedBy;
  final DateTime? gradedAtUtc;
  final String? approvedBy;
  final DateTime? approvedAtUtc;

  const HomeworkSubmissionEntity({
    required this.id,
    required this.institutionId,
    required this.homeworkId,
    required this.studentId,
    required this.completionStatus,
    required this.gradingStatus,
    this.answers = const <String, dynamic>{},
    this.attachmentPath,
    this.submittedAtUtc,
    this.awardedScore,
    this.autoGradedScore,
    this.teacherFeedback,
    this.gradedBy,
    this.gradedAtUtc,
    this.approvedBy,
    this.approvedAtUtc,
  });

  bool get isGradeApproved => gradingStatus == 'approved';
}

/// 4. Student Note Entity (with strict privacy levels).
class StudentNoteEntity {
  final String id;
  final String institutionId;
  final String studentId;
  final String authorUserId;
  final String noteType; // educational | behavioral | general
  final String privacyLevel; // staff_only | admin_only | guardian_visible | student_and_guardian
  final String title;
  final String body;
  final DateTime createdAtUtc;

  const StudentNoteEntity({
    required this.id,
    required this.institutionId,
    required this.studentId,
    required this.authorUserId,
    required this.noteType,
    required this.privacyLevel,
    required this.title,
    required this.body,
    required this.createdAtUtc,
  });
}

/// 5. Central Notification Entity.
class AppNotificationEntity {
  final String id;
  final String institutionId;
  final String userId;
  final String? studentId;
  final String eventType;
  final String title;
  final String body;
  final String? deepLinkRoute;
  final String? dedupKey;
  final bool isRead;
  final DateTime? readAtUtc;
  final DateTime createdAtUtc;

  const AppNotificationEntity({
    required this.id,
    required this.institutionId,
    required this.userId,
    this.studentId,
    required this.eventType,
    required this.title,
    required this.body,
    this.deepLinkRoute,
    this.dedupKey,
    this.isRead = false,
    this.readAtUtc,
    required this.createdAtUtc,
  });
}

/// 6. Student Tuition Fees (STRICTLY SEPARATED from SEAS OMR SaaS Billing!).
class StudentFeeAccountEntity {
  final String id;
  final String institutionId;
  final String studentId;
  final String academicYearId;
  final String currencyCode;
  final double totalCharged;
  final double totalDiscounts;
  final double totalPaid;
  final double balanceDue;
  final String accountStatus; // clear | partial | overdue | exempted
  final bool isExempted;
  final String? exemptionReason;

  const StudentFeeAccountEntity({
    required this.id,
    required this.institutionId,
    required this.studentId,
    required this.academicYearId,
    this.currencyCode = 'YER',
    required this.totalCharged,
    required this.totalDiscounts,
    required this.totalPaid,
    required this.balanceDue,
    required this.accountStatus,
    this.isExempted = false,
    this.exemptionReason,
  });
}

class StudentFeePaymentEntity {
  final String id;
  final String institutionId;
  final String accountId;
  final String studentId;
  final double amount;
  final String currencyCode;
  final String paymentMethod; // cash | bank_transfer
  final String paymentStatus; // pending | submitted | verified | rejected | reversed
  final String? receiptNumber;
  final String? bankName;
  final String? transferReference;
  final String recordedBy;
  final String? verifiedBy;
  final DateTime? verifiedAtUtc;
  final String? rejectionReason;
  final String? notes;
  final DateTime paidAtUtc;

  const StudentFeePaymentEntity({
    required this.id,
    required this.institutionId,
    required this.accountId,
    required this.studentId,
    required this.amount,
    this.currencyCode = 'YER',
    required this.paymentMethod,
    required this.paymentStatus,
    this.receiptNumber,
    this.bankName,
    this.transferReference,
    required this.recordedBy,
    this.verifiedBy,
    this.verifiedAtUtc,
    this.rejectionReason,
    this.notes,
    required this.paidAtUtc,
  });
}

/// 7. Optional Fee-Based Result Access Policy & Per-Student Holds.
class ResultAccessPolicyEntity {
  final String id;
  final String institutionId;
  final String policyMode; // unrestricted | warning_banner | hold_specific_exams | custom_threshold
  final double minArrearsAmount;
  final List<String> targetExamIds;
  final String bannerMessageAr;
  final String bannerMessageEn;
  final bool isActive;

  const ResultAccessPolicyEntity({
    required this.id,
    required this.institutionId,
    required this.policyMode,
    required this.minArrearsAmount,
    required this.targetExamIds,
    required this.bannerMessageAr,
    required this.bannerMessageEn,
    required this.isActive,
  });

  static List<String> decodeExamIds(String rawJson) {
    try {
      final list = jsonDecode(rawJson);
      if (list is List) return list.map((e) => e.toString()).toList();
    } catch (_) {}
    return const <String>[];
  }
}

class StudentResultHoldEntity {
  final String id;
  final String institutionId;
  final String studentId;
  final String? examId;
  final String holdStatus; // active | exempted | released
  final String reason;
  final String createdBy;
  final String? releasedBy;
  final DateTime? releasedAtUtc;

  const StudentResultHoldEntity({
    required this.id,
    required this.institutionId,
    required this.studentId,
    this.examId,
    required this.holdStatus,
    required this.reason,
    required this.createdBy,
    this.releasedBy,
    this.releasedAtUtc,
  });
}

/// 8. WhatsApp Business Cloud API Config (Public Metadata ONLY — ZERO secrets in Flutter!).
class WhatsappConfigEntity {
  final String id;
  final String institutionId;
  final String providerMode; // disabled | meta_cloud_api | mock_testing
  final String? phoneNumberId;
  final String? wabaId;
  final String? displayPhone;
  final bool isEnabled;
  final int dailyRateLimit;

  const WhatsappConfigEntity({
    required this.id,
    required this.institutionId,
    required this.providerMode,
    this.phoneNumberId,
    this.wabaId,
    this.displayPhone,
    required this.isEnabled,
    this.dailyRateLimit = 500,
  });
}

/// 9. Periodic Student Summary (Real DB Aggregation — ZERO hardcoded mock numbers).
class StudentPeriodicReportSummary {
  final String studentId;
  final String studentName;
  final int presentDays;
  final int absentDays;
  final int lateDays;
  final int excusedDays;
  final int homeworkAssigned;
  final int homeworkSubmitted;
  final double? homeworkAveragePercent;
  final int visibleNotesCount;
  final double feeBalanceDue;

  const StudentPeriodicReportSummary({
    required this.studentId,
    required this.studentName,
    required this.presentDays,
    required this.absentDays,
    required this.lateDays,
    required this.excusedDays,
    required this.homeworkAssigned,
    required this.homeworkSubmitted,
    this.homeworkAveragePercent,
    required this.visibleNotesCount,
    required this.feeBalanceDue,
  });
}
