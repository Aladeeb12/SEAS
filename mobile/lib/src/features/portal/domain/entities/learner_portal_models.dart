import 'dart:convert';
import 'dart:typed_data';

/// Strict Read-Only Exam Result item displayed in the Learner / Guardian Portal.
class LearnerPortalExamResult {
  final String submissionId;
  final String examId;
  final String examTitle;
  final String subjectName;
  final String examDateIso;
  final String versionCode;
  final double finalScore;
  final double totalMarks;
  final int correctCount;
  final int wrongCount;
  final int blankCount;
  final int doubleMarkCount;
  final bool requiresReview;
  final DateTime scannedAtUtc;

  const LearnerPortalExamResult({
    required this.submissionId,
    required this.examId,
    required this.examTitle,
    required this.subjectName,
    required this.examDateIso,
    required this.versionCode,
    required this.finalScore,
    required this.totalMarks,
    required this.correctCount,
    required this.wrongCount,
    required this.blankCount,
    required this.doubleMarkCount,
    required this.requiresReview,
    required this.scannedAtUtc,
  });

  double get percentage => totalMarks > 0
      ? double.parse(((finalScore / totalMarks) * 100.0).toStringAsFixed(1))
      : 0.0;

  bool get isPassed => percentage >= 50.0;

  String get gradeLabelAr {
    final p = percentage;
    if (p >= 90.0) return 'ممتاز';
    if (p >= 80.0) return 'جيد جداً';
    if (p >= 70.0) return 'جيد';
    if (p >= 50.0) return 'مقبول';
    return 'يحتاج تحسين';
  }
}

/// Complete Read-Only Portal payload for a single Learner or their Guardian.
class LearnerPortalSnapshot {
  final String institutionId;
  final String institutionCode;
  final String institutionName;
  final String institutionType;
  final String? academicYear;
  final String? logoBase64;
  final String? contactPhone;
  final String learnerId;
  final String academicNumber;
  final String learnerName;
  final String? classSection;
  final List<LearnerPortalExamResult> results;
  final bool isFromCloud;

  const LearnerPortalSnapshot({
    required this.institutionId,
    required this.institutionCode,
    required this.institutionName,
    required this.institutionType,
    this.academicYear,
    this.logoBase64,
    this.contactPhone,
    required this.learnerId,
    required this.academicNumber,
    required this.learnerName,
    this.classSection,
    required this.results,
    this.isFromCloud = false,
  });

  Uint8List? get logoBytes {
    if (logoBase64 == null || logoBase64!.trim().isEmpty) return null;
    try {
      return base64Decode(logoBase64!);
    } catch (_) {
      return null;
    }
  }

  double get averagePercent {
    if (results.isEmpty) return 0.0;
    final sum = results.fold<double>(0.0, (acc, r) => acc + r.percentage);
    return double.parse((sum / results.length).toStringAsFixed(1));
  }

  int get passedCount => results.where((r) => r.isPassed).length;

  String get overallGradeLabelAr {
    if (results.isEmpty) return 'لا توجد نتائج بعد';
    final avg = averagePercent;
    if (avg >= 90.0) return 'ممتاز';
    if (avg >= 80.0) return 'جيد جداً';
    if (avg >= 70.0) return 'جيد';
    if (avg >= 50.0) return 'مقبول';
    return 'يحتاج متابعة';
  }
}
