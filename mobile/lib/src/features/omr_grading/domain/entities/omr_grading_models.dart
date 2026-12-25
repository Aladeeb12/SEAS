import 'dart:typed_data';

import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';

/// Anomaly & grading state per question.
enum OmrAnswerFlag {
  ok('OK'),
  blank('BLANK'),
  doubleMark('DOUBLE_MARK'),
  weakMark('WEAK_MARK'),
  manualOverride('MANUAL_OVERRIDE');

  final String wireValue;
  const OmrAnswerFlag(this.wireValue);
}

/// Calibration parameters for the offline OMR computer vision pipeline.
class OmrEngineConfig {
  /// Minimum fraction of dark pixels inside the inner circle (76% radius) to count as shaded.
  final double fillThreshold;

  /// Minimum brightness drop below the local adaptive mean to classify a pixel as dark ink.
  final double adaptiveDarkDelta;

  /// Whether to reject images when any of the 4 corner fiducial markers cannot be reliably located.
  final bool requireAllFourFiducials;

  /// Whether to render and return an annotated JPEG overlay for fast teacher visual audit.
  final bool generateVisualAuditOverlay;

  /// JPEG quality (0..100) for the compressed visual audit overlay image.
  final int overlayJpegQuality;

  /// Maximum working image width in pixels for fast <400ms grading.
  final int maxWorkingWidthPx;

  const OmrEngineConfig({
    this.fillThreshold = 0.45,
    this.adaptiveDarkDelta = 14.0,
    this.requireAllFourFiducials = true,
    this.generateVisualAuditOverlay = true,
    this.overlayJpegQuality = 75,
    this.maxWorkingWidthPx = 1000,
  });
}

/// Result of reading the Generic Student Academic ID Bubble Grid + Version Selector row.
class StudentIdReadResult {
  final String rawAcademicNumber;
  final String? detectedVersionCode;
  final bool hasAmbiguousDigits;
  final List<int> ambiguousColumnIndices;
  final bool versionAmbiguous;

  const StudentIdReadResult({
    required this.rawAcademicNumber,
    required this.detectedVersionCode,
    required this.hasAmbiguousDigits,
    required this.ambiguousColumnIndices,
    required this.versionAmbiguous,
  });

  bool get requiresIdentityReview =>
      hasAmbiguousDigits || versionAmbiguous || rawAcademicNumber.contains('?');
}

/// Detailed grading outcome for a single question.
class OmrQuestionGrade {
  final int questionNumber;
  final OmrQuestionType questionType;
  final String detectedOption; // 1..4 | T | F | BLANK | MULTI
  final String correctOption;
  final OmrAnswerFlag flag;
  final double maxMarks;
  final double earnedMarks;
  final bool isCorrect;
  final Map<String, double> fillRatios;

  const OmrQuestionGrade({
    required this.questionNumber,
    required this.questionType,
    required this.detectedOption,
    required this.correctOption,
    required this.flag,
    required this.maxMarks,
    required this.earnedMarks,
    required this.isCorrect,
    required this.fillRatios,
  });

  OmrQuestionGrade copyWithManualOverride(String newOption) {
    final nowCorrect = newOption == correctOption;
    return OmrQuestionGrade(
      questionNumber: questionNumber,
      questionType: questionType,
      detectedOption: newOption,
      correctOption: correctOption,
      flag: OmrAnswerFlag.manualOverride,
      maxMarks: maxMarks,
      earnedMarks: nowCorrect ? maxMarks : 0.0,
      isCorrect: nowCorrect,
      fillRatios: fillRatios,
    );
  }

  Map<String, dynamic> toReadAnswerJson() => {
        'q': questionNumber,
        'type': questionType.wireValue,
        'detected': detectedOption,
        'correct': correctOption,
        'is_correct': isCorrect,
        'max_marks': maxMarks,
        'earned_marks': earnedMarks,
        'flag': flag.wireValue,
        'fill_ratios': fillRatios,
      };
}


/// Classifies one OMR answer from measured option fill ratios.
///
/// A single option that barely crosses the fill threshold is not treated as
/// reliable. It is surfaced for human review instead of being graded.
OmrAnswerFlag classifyOmrFillRatios(
  Map<String, double> fillRatios, {
  double fillThreshold = 0.45,
  double minimumStrongFill = 0.60,
  double minimumWinnerMargin = 0.15,
}) {
  final ranked = fillRatios.values.toList()..sort((a, b) => b.compareTo(a));
  if (ranked.isEmpty || ranked.first < fillThreshold) return OmrAnswerFlag.blank;
  final markedCount = ranked.where((ratio) => ratio >= fillThreshold).length;
  if (markedCount > 1) return OmrAnswerFlag.doubleMark;
  final strongest = ranked.first;
  final runnerUp = ranked.length > 1 ? ranked[1] : 0.0;
  if (strongest < minimumStrongFill || (strongest - runnerUp) < minimumWinnerMargin) {
    return OmrAnswerFlag.weakMark;
  }
  return OmrAnswerFlag.ok;
}

/// Input payload transferred into the OMR worker Isolate for grading a single sheet image.
class OmrGradingInput {
  final Uint8List imageBytes;
  final OmrSheetLayoutSpec layoutSpec;
  final List<SheetQuestionSpec> answerKey;
  final String? qrPayload;
  final String? studentCodeHint;
  final String? versionCodeHint;

  /// Optional institution-provisioned legacy QR HMAC secret. Never hard-code a production secret.
  final String? qrVerificationSecret;
  final OmrEngineConfig config;

  const OmrGradingInput({
    required this.imageBytes,
    required this.layoutSpec,
    required this.answerKey,
    this.qrPayload,
    this.studentCodeHint,
    this.versionCodeHint,
    this.qrVerificationSecret,
    this.config = const OmrEngineConfig(),
  });
}

/// Complete offline OMR grading result returned from the worker Isolate.
class OmrSheetGradingResult {
  final String engineName;
  final String? qrPayload;
  final String? resolvedStudentCode;
  final String? resolvedVersionCode;
  final StudentIdReadResult? studentIdRead;
  final bool fiducialsDetected;
  final List<List<double>>? detectedFiducialPixels;
  final double totalScore;
  final double maxScore;
  final int correctCount;
  final int wrongCount;
  final int blankCount;
  final int doubleMarkCount;
  final int weakMarkCount;
  final bool requiresReview;
  final double processingMs;
  final List<OmrQuestionGrade> questionGrades;
  final Uint8List? annotatedAuditImageJpeg;
  final DateTime gradedAtUtc;

  const OmrSheetGradingResult({
    required this.engineName,
    required this.qrPayload,
    required this.resolvedStudentCode,
    required this.resolvedVersionCode,
    required this.studentIdRead,
    required this.fiducialsDetected,
    required this.detectedFiducialPixels,
    required this.totalScore,
    required this.maxScore,
    required this.correctCount,
    required this.wrongCount,
    required this.blankCount,
    required this.doubleMarkCount,
    this.weakMarkCount = 0,
    required this.requiresReview,
    required this.processingMs,
    required this.questionGrades,
    required this.annotatedAuditImageJpeg,
    required this.gradedAtUtc,
  });

  double get percentage => maxScore > 0 ? (totalScore / maxScore) * 100.0 : 0.0;

  List<Map<String, dynamic>> toReadAnswersJson() =>
      questionGrades.map((q) => q.toReadAnswerJson()).toList();
}

/// Domain-level Arabic error raised when an input sheet cannot be safely graded.
class OmrGradingException implements Exception {
  final String code;
  final String messageAr;

  const OmrGradingException(this.code, this.messageAr);

  @override
  String toString() => messageAr;
}
