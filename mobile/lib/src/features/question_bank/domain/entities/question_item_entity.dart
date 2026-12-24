import 'dart:convert';

import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';

/// Pure domain entity representing a Question Bank item (created manually or auto-imported via CSV/TXT).
class QuestionItemEntity {
  final String id;
  final String institutionId;
  final String? createdBy;
  final String subjectName;
  final String? topic;
  final String questionText;
  final OmrQuestionType questionType;
  final List<String> options;
  final String correctOption; // '1'..'4' | 'T' | 'F'
  final double marks;
  final String difficulty; // easy | medium | hard
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;
  final String syncStatus;

  const QuestionItemEntity({
    required this.id,
    required this.institutionId,
    this.createdBy,
    required this.subjectName,
    this.topic,
    required this.questionText,
    required this.questionType,
    required this.options,
    required this.correctOption,
    this.marks = 1.0,
    this.difficulty = 'medium',
    required this.createdAtUtc,
    required this.updatedAtUtc,
    this.syncStatus = 'pending',
  });

  String get difficultyLabelAr => switch (difficulty) {
        'easy' => 'سهل',
        'hard' => 'صعب',
        _ => 'متوسط',
      };

  SheetQuestionSpec toSheetQuestionSpec(int questionNumber) => SheetQuestionSpec(
        questionNumber: questionNumber,
        type: questionType,
        correctOption: correctOption,
        marks: marks,
      );

  String encodeOptionsJson() => jsonEncode(options);

  Map<String, dynamic> toSupabaseJson() => {
        'id': id,
        'institution_id': institutionId,
        'created_by': createdBy,
        'subject_name': subjectName,
        'topic': topic,
        'question_text': questionText,
        'question_type': questionType.wireValue,
        'options': options,
        'correct_option': correctOption,
        'marks': marks,
        'difficulty': difficulty,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': null,
      };

  static List<String> decodeOptionsJson(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is List<dynamic>) {
        return decoded.map((e) => e.toString()).toList();
      }
    } catch (_) {
      // Fallback to empty options list
    }
    return const [];
  }
}

/// Draft row parsed from automated CSV/TXT Question Bank import before saving to Drift.
class ImportedQuestionDraft {
  final int sourceRow;
  final String subjectName;
  final String? topic;
  final String questionText;
  final OmrQuestionType questionType;
  final List<String> options;
  final String correctOption;
  final double marks;
  final String difficulty;
  final String? validationError;

  const ImportedQuestionDraft({
    this.sourceRow = 0,
    required this.subjectName,
    this.topic,
    required this.questionText,
    required this.questionType,
    required this.options,
    required this.correctOption,
    this.marks = 1.0,
    this.difficulty = 'medium',
    this.validationError,
  });
}
