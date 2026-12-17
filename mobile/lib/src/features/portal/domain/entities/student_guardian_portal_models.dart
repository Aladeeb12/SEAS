import 'dart:convert';
import 'dart:typed_data';

/// Linked Student profile shown inside the unified **Student & Guardian** experience.
class PortalStudentProfile {
  final String studentId;
  final String academicNumber;
  final String? seatingNumber;
  final String fullName;
  final String? classSection;
  final String enrollmentStatus;
  final String? relationshipLabel; // e.g., father / mother / parent (Guardian view only)
  final bool canViewResults;
  final bool canViewSchedule;
  final bool canReceiveAnnouncements;

  const PortalStudentProfile({
    required this.studentId,
    required this.academicNumber,
    this.seatingNumber,
    required this.fullName,
    this.classSection,
    this.enrollmentStatus = 'active',
    this.relationshipLabel,
    this.canViewResults = true,
    this.canViewSchedule = true,
    this.canReceiveAnnouncements = true,
  });
}

/// Permitted examination schedule item for the selected student.
class PortalExamSchedule {
  final String examId;
  final String examTitle;
  final String subjectName;
  final String examDateIso;
  final int durationMinutes;
  final int attemptNumber;
  final String assignmentStatus;

  const PortalExamSchedule({
    required this.examId,
    required this.examTitle,
    required this.subjectName,
    required this.examDateIso,
    this.durationMinutes = 60,
    this.attemptNumber = 1,
    this.assignmentStatus = 'assigned',
  });
}

/// Published & server-approved official exam result (`student_exam_results`).
/// Never includes unpublished, unapproved, or publish-excluded records.
class PortalPublishedResult {
  final String resultId;
  final String examId;
  final String examTitle;
  final String subjectName;
  final String examDateIso;
  final String scoringPolicyUsed;
  final int approvedAttemptsCount;
  final double officialScore;
  final double officialTotalMarks;
  final double officialPercentage;
  final bool usedPercentageNormalization;

  const PortalPublishedResult({
    required this.resultId,
    required this.examId,
    required this.examTitle,
    required this.subjectName,
    required this.examDateIso,
    this.scoringPolicyUsed = 'HIGHEST_APPROVED',
    this.approvedAttemptsCount = 1,
    required this.officialScore,
    required this.officialTotalMarks,
    required this.officialPercentage,
    this.usedPercentageNormalization = false,
  });

  bool get isPassed => officialPercentage >= 50.0;

  String gradeLabel({required bool isArabic}) {
    if (officialPercentage >= 90) return isArabic ? 'ممتاز' : 'Excellent';
    if (officialPercentage >= 80) return isArabic ? 'جيد جداً' : 'Very Good';
    if (officialPercentage >= 70) return isArabic ? 'جيد' : 'Good';
    if (officialPercentage >= 50) return isArabic ? 'مقبول' : 'Pass';
    return isArabic ? 'راسب' : 'Needs Review';
  }
}

/// Authorized announcement visible to Students & Guardians.
class PortalAnnouncement {
  final String id;
  final String title;
  final String body;
  final DateTime publishedAtUtc;

  const PortalAnnouncement({
    required this.id,
    required this.title,
    required this.body,
    required this.publishedAtUtc,
  });
}

/// Unified state snapshot for the authenticated **Student & Guardian** experience.
class StudentGuardianPortalSnapshot {
  final String institutionId;
  final String institutionCode;
  final String institutionName;
  final String? logoBase64;
  final bool isGuardianView;
  final List<PortalStudentProfile> linkedStudents;
  final String? selectedStudentId;
  final List<PortalExamSchedule> schedules;
  final List<PortalPublishedResult> publishedResults;
  final List<PortalAnnouncement> announcements;
  final bool isFromCloud;

  const StudentGuardianPortalSnapshot({
    required this.institutionId,
    required this.institutionCode,
    required this.institutionName,
    this.logoBase64,
    required this.isGuardianView,
    required this.linkedStudents,
    this.selectedStudentId,
    required this.schedules,
    required this.publishedResults,
    required this.announcements,
    this.isFromCloud = true,
  });

  PortalStudentProfile? get selectedStudent {
    if (linkedStudents.isEmpty) return null;
    if (selectedStudentId == null) return linkedStudents.first;
    for (final s in linkedStudents) {
      if (s.studentId == selectedStudentId) return s;
    }
    return linkedStudents.first;
  }

  Uint8List? get logoBytes {
    if (logoBase64 == null || logoBase64!.trim().isEmpty) return null;
    try {
      return base64Decode(logoBase64!);
    } catch (_) {
      return null;
    }
  }

  double get averagePercent {
    if (publishedResults.isEmpty) return 0.0;
    final sum = publishedResults.fold<double>(0.0, (acc, r) => acc + r.officialPercentage);
    return double.parse((sum / publishedResults.length).toStringAsFixed(1));
  }
}
