import '../entities/omr_grading_models.dart';
import '../entities/submission_entity.dart';

/// Pure domain contract for Offline-First Graded Submissions persistence & manual overrides.
abstract interface class SubmissionRepository {
  /// Reactive stream of active graded submissions for a given exam.
  Stream<List<SubmissionEntity>> watchExamSubmissions(String examId);

  /// Reactive stream of all graded submissions for a single student (`Student 360°`).
  Stream<List<SubmissionEntity>> watchStudentSubmissions(String institutionId, String studentId);

  Future<SubmissionEntity?> getSubmissionById(String submissionId);

  /// Atomically persists an OMR grading result to Drift + `sync_outbox` + optional `media_upload_queue`.
  /// Idempotent per `(examId, studentId)`: re-scanning a student updates the existing UUID row cleanly.
  Future<SubmissionEntity> saveGradingResult({
    required String institutionId,
    required String examId,
    required String studentId,
    String? gradedBy,
    required OmrSheetGradingResult gradingResult,
    String? localSheetImagePath,
    String? devicePlatform,
  });

  /// Applies a teacher's manual override to a flagged question (`BLANK` / `DOUBLE_MARK`),
  /// recalculates the total score, marks `isManualOverride = true`, and enqueues sync.
  Future<SubmissionEntity> applyManualOverride({
    required String submissionId,
    required int questionNumber,
    required String newOption,
  });

  /// Reassigns an unmatched or misread sheet to a verified enrolled student record
  /// without ever polluting the `students` table with synthetic placeholder students.
  Future<SubmissionEntity> reassignStudent({
    required String submissionId,
    required String newStudentId,
  });
}
