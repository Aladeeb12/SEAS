import 'dart:convert';

import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import 'omr_grading_models.dart';

/// Pure domain entity representing a Student's Graded Exam Submission stored offline & synced online.
class SubmissionEntity {
  final String id;
  final String institutionId;
  final String examId;
  final String studentId;
  final String? gradedBy;
  final String versionCode;
  final String? qrPayload;
  final String? assignmentId;
  final String? examVersionId;
  final int attemptNumber;
  final String? tokenHash;
  final List<OmrQuestionGrade> questionGrades;
  final double finalScore;
  final double totalMarks;
  final int correctCount;
  final int wrongCount;
  final int blankCount;
  final int doubleMarkCount;
  final bool requiresReview;
  final bool isManualOverride;
  final String? localSheetImagePath;
  final String? remoteSheetImagePath;
  final String? devicePlatform;
  final DateTime scannedAtUtc;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;
  final DateTime? deletedAtUtc;
  final String syncStatus;

  const SubmissionEntity({
    required this.id,
    required this.institutionId,
    required this.examId,
    required this.studentId,
    this.gradedBy,
    required this.versionCode,
    this.qrPayload,
    this.assignmentId,
    this.examVersionId,
    this.attemptNumber = 1,
    this.tokenHash,
    required this.questionGrades,
    required this.finalScore,
    required this.totalMarks,
    required this.correctCount,
    required this.wrongCount,
    required this.blankCount,
    required this.doubleMarkCount,
    required this.requiresReview,
    this.isManualOverride = false,
    this.localSheetImagePath,
    this.remoteSheetImagePath,
    this.devicePlatform,
    required this.scannedAtUtc,
    required this.createdAtUtc,
    required this.updatedAtUtc,
    this.deletedAtUtc,
    this.syncStatus = 'pending',
  });

  String encodeReadAnswersJson() =>
      jsonEncode(questionGrades.map((g) => g.toReadAnswerJson()).toList());

  Map<String, dynamic> toSupabaseJson() => {
        'id': id,
        'institution_id': institutionId,
        'exam_id': examId,
        'student_id': studentId,
        'graded_by': gradedBy,
        'version_code': versionCode,
        'qr_payload': qrPayload,
        'read_answers': questionGrades.map((g) => g.toReadAnswerJson()).toList(),
        'final_score': finalScore,
        'total_marks': totalMarks,
        'correct_count': correctCount,
        'wrong_count': wrongCount,
        'blank_count': blankCount,
        'double_mark_count': doubleMarkCount,
        'requires_review': requiresReview,
        'is_manual_override': isManualOverride,
        'sheet_image_path': remoteSheetImagePath,
        'device_platform': devicePlatform,
        'scanned_at': scannedAtUtc.toUtc().toIso8601String(),
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': deletedAtUtc?.toUtc().toIso8601String(),
      };

  static List<OmrQuestionGrade> decodeReadAnswersJson(String rawJson) {
    final list = jsonDecode(rawJson) as List<dynamic>;
    return list.map((raw) {
      final m = raw as Map<String, dynamic>;
      final flagWire = (m['flag'] as String?) ?? 'OK';
      final flag = OmrAnswerFlag.values.firstWhere(
        (f) => f.wireValue == flagWire,
        orElse: () => OmrAnswerFlag.ok,
      );
      final rawRatios = (m['fill_ratios'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
      final ratios = rawRatios.map((k, v) => MapEntry(k, (v as num).toDouble()));
      final earned = (m['earned_marks'] as num?)?.toDouble() ?? 0.0;
      final isCorrect = (m['is_correct'] as bool?) ?? false;
      return OmrQuestionGrade(
        questionNumber: (m['q'] as num).toInt(),
        questionType: OmrQuestionType.fromWire((m['type'] as String?) ?? 'MCQ'),
        detectedOption: (m['detected'] as String?) ?? 'BLANK',
        correctOption: (m['correct'] as String?) ?? '',
        flag: flag,
        maxMarks: (m['max_marks'] as num?)?.toDouble() ?? (isCorrect && earned > 0 ? earned : 1.0),
        earnedMarks: earned,
        isCorrect: isCorrect,
        fillRatios: ratios,
      );
    }).toList();
  }
}
