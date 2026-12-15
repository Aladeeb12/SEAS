import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../entities/exam_entity.dart';

/// Pure domain contract for Offline-First Exam persistence.
abstract interface class ExamRepository {
  /// Reactive stream of active (non-deleted) exams in an institution ordered by newest first.
  Stream<List<ExamEntity>> watchExams(String institutionId);

  Future<ExamEntity?> getExamById(String examId);

  /// Atomically inserts or updates an exam locally with UUID + `sync_outbox` entry.
  Future<ExamEntity> upsertExam({
    String? id,
    required String institutionId,
    String? academicUnitId,
    String? createdBy,
    required String title,
    required String subjectName,
    required String examDateIso,
    required Map<String, List<SheetQuestionSpec>> answerKeysByVersion,
    SheetIdentityMode defaultIdentityMode = SheetIdentityMode.studentIdBubbleGrid,
    String status = 'published',
  });

  /// Soft-deletes an exam (`deleted_at = UTC now`) and enqueues the tombstone in `sync_outbox`.
  Future<void> softDeleteExam(String examId);
}
