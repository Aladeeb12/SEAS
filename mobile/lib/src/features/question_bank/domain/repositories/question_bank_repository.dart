import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../entities/question_item_entity.dart';

/// Pure domain contract for Offline-First Instructor Question Bank persistence.
abstract interface class QuestionBankRepository {
  /// Watches active questions, optionally scoped to specific author IDs (`createdByIds`)
  /// and/or assigned subject names (`allowedSubjectNames`) for teacher-subject isolation.
  Stream<List<QuestionItemEntity>> watchQuestions(
    String institutionId, {
    Set<String>? createdByIds,
    Set<String>? allowedSubjectNames,
  });

  Future<QuestionItemEntity> upsertQuestion({
    String? id,
    required String institutionId,
    String? createdBy,
    required String subjectName,
    String? topic,
    required String questionText,
    required OmrQuestionType questionType,
    required List<String> options,
    required String correctOption,
    double marks = 1.0,
    String difficulty = 'medium',
  });

  Future<int> importQuestionsBatch({
    required String institutionId,
    String? createdBy,
    required List<ImportedQuestionDraft> drafts,
  });

  Future<void> softDeleteQuestion(String questionId);
}
