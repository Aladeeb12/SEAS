import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../../database/app_database.dart';
import '../../../../database/tables/core_tables.dart';
import '../../domain/entities/omr_grading_models.dart';
import '../../domain/entities/submission_entity.dart';
import '../../domain/repositories/submission_repository.dart';

/// Offline-First Drift implementation of [SubmissionRepository].
/// Saves grades + `sync_outbox` + decoupled `media_upload_queue` in a single atomic transaction.
class DriftSubmissionRepository implements SubmissionRepository {
  final AppDatabase _db;
  static const Uuid _uuid = Uuid();

  const DriftSubmissionRepository(this._db);

  @override
  Stream<List<SubmissionEntity>> watchExamSubmissions(String examId) {
    final query = _db.select(_db.submissions)
      ..where((t) => t.examId.equals(examId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.desc(t.scannedAt)]);
    return query.watch().map((rows) => rows.map(_mapRow).toList());
  }

  @override
  Stream<List<SubmissionEntity>> watchStudentSubmissions(String institutionId, String studentId) {
    final query = _db.select(_db.submissions)
      ..where(
        (t) =>
            t.institutionId.equals(institutionId) &
            t.studentId.equals(studentId) &
            t.deletedAt.isNull(),
      )
      ..orderBy([(t) => OrderingTerm.desc(t.scannedAt)]);
    return query.watch().map((rows) => rows.map(_mapRow).toList());
  }

  @override
  Future<SubmissionEntity?> getSubmissionById(String submissionId) async {
    final row = await (_db.select(_db.submissions)
          ..where((t) => t.id.equals(submissionId) & t.deletedAt.isNull()))
        .getSingleOrNull();
    return row == null ? null : _mapRow(row);
  }

  @override
  Future<SubmissionEntity> saveGradingResult({
    required String institutionId,
    required String examId,
    required String studentId,
    String? gradedBy,
    required OmrSheetGradingResult gradingResult,
    String? localSheetImagePath,
    String? devicePlatform,
  }) async {
    final now = DateTime.now().toUtc();

    return _db.transaction(() async {
      // Idempotency: re-scanning the same student for the same exam preserves their submission UUID
      final existing = await (_db.select(_db.submissions)
            ..where((t) => t.examId.equals(examId) & t.studentId.equals(studentId)))
          .getSingleOrNull();

      final submissionId = existing?.id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;
      final remoteStoragePath =
          localSheetImagePath != null ? '$institutionId/$examId/$submissionId.jpg' : existing?.remoteSheetImagePath;

      final entity = SubmissionEntity(
        id: submissionId,
        institutionId: institutionId,
        examId: examId,
        studentId: studentId,
        gradedBy: gradedBy,
        versionCode: gradingResult.resolvedVersionCode ?? 'A',
        qrPayload: gradingResult.qrPayload,
        questionGrades: gradingResult.questionGrades,
        finalScore: gradingResult.totalScore,
        totalMarks: gradingResult.maxScore,
        correctCount: gradingResult.correctCount,
        wrongCount: gradingResult.wrongCount,
        blankCount: gradingResult.blankCount,
        doubleMarkCount: gradingResult.doubleMarkCount,
        requiresReview: gradingResult.requiresReview || studentId.startsWith('UNMATCHED:'),
        isManualOverride: false,
        localSheetImagePath: localSheetImagePath,
        remoteSheetImagePath: remoteStoragePath,
        devicePlatform: devicePlatform,
        scannedAtUtc: gradingResult.gradedAtUtc,
        createdAtUtc: createdAt,
        updatedAtUtc: now,
        syncStatus: SyncStateValues.pending,
      );

      await _db.into(_db.submissions).insertOnConflictUpdate(
            SubmissionsCompanion.insert(
              id: entity.id,
              institutionId: entity.institutionId,
              examId: entity.examId,
              studentId: entity.studentId,
              gradedBy: Value(entity.gradedBy),
              versionCode: Value(entity.versionCode),
              qrPayload: Value(entity.qrPayload),
              readAnswersJson: entity.encodeReadAnswersJson(),
              finalScore: Value(entity.finalScore),
              totalMarks: Value(entity.totalMarks),
              correctCount: Value(entity.correctCount),
              wrongCount: Value(entity.wrongCount),
              blankCount: Value(entity.blankCount),
              doubleMarkCount: Value(entity.doubleMarkCount),
              requiresReview: Value(entity.requiresReview),
              isManualOverride: const Value(false),
              localSheetImagePath: Value(entity.localSheetImagePath),
              remoteSheetImagePath: Value(entity.remoteSheetImagePath),
              devicePlatform: Value(entity.devicePlatform),
              scannedAt: entity.scannedAtUtc,
              createdAt: entity.createdAtUtc,
              updatedAt: entity.updatedAtUtc,
              deletedAt: const Value(null),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      // Enqueue numeric grade sync ONLY when linked to a real student UUID
      // (Unmatched sheets stay local until human review links them via `reassignStudent`,
      // avoiding PostgreSQL `22P02 invalid input syntax for type uuid` dead-letters!)
      if (!entity.studentId.startsWith('UNMATCHED:')) {
        await _db.enqueueOutboxChange(
          entityType: 'submissions',
          entityId: entity.id,
          operation: 'UPSERT',
          timestampUtc: now,
          institutionId: institutionId,
          supabasePayload: entity.toSupabaseJson(),
        );
      }

      // Enqueue compressed audit JPEG upload in the separate media queue (non-blocking for grades)
      if (localSheetImagePath != null && remoteStoragePath != null) {
        await _db.into(_db.mediaUploadQueue).insertOnConflictUpdate(
              MediaUploadQueueCompanion.insert(
                submissionId: entity.id,
                localFilePath: localSheetImagePath,
                remoteStoragePath: remoteStoragePath,
                uploadStatus: const Value('pending'),
                retryCount: const Value(0),
                lastError: const Value(null),
                updatedAt: now,
              ),
            );
      }

      return entity;
    });
  }

  @override
  Future<SubmissionEntity> applyManualOverride({
    required String submissionId,
    required int questionNumber,
    required String newOption,
  }) async {
    final now = DateTime.now().toUtc();

    return _db.transaction(() async {
      final row = await (_db.select(_db.submissions)..where((t) => t.id.equals(submissionId)))
          .getSingleOrNull();
      if (row == null) {
        throw StateError('ورقة الإجابة غير موجودة محلياً: $submissionId');
      }

      final current = _mapRow(row);
      if (current.approvalStatus == 'approved' || current.approvalStatus == 'published') {
        throw StateError(
          'APPROVED_SUBMISSION_IMMUTABLE: لا يمكن تعديل درجة ورقة معتمدة أو منشورة مباشرة؛ استخدم مسار التصحيح الموثّق بعد الاعتماد.',
        );
      }
      final updatedGrades = current.questionGrades.map((g) {
        return g.questionNumber == questionNumber ? g.copyWithManualOverride(newOption) : g;
      }).toList();

      double score = 0.0;
      var corr = 0;
      var wrong = 0;
      var blank = 0;
      var dbl = 0;

      for (final g in updatedGrades) {
        if (g.flag == OmrAnswerFlag.blank) {
          blank++;
        } else if (g.flag == OmrAnswerFlag.doubleMark) {
          dbl++;
        } else if (g.isCorrect) {
          corr++;
          score += g.earnedMarks;
        } else {
          wrong++;
        }
      }

      final updated = SubmissionEntity(
        id: current.id,
        institutionId: current.institutionId,
        examId: current.examId,
        studentId: current.studentId,
        gradedBy: current.gradedBy,
        versionCode: current.versionCode,
        qrPayload: current.qrPayload,
        questionGrades: updatedGrades,
        finalScore: double.parse(score.toStringAsFixed(2)),
        totalMarks: current.totalMarks,
        correctCount: corr,
        wrongCount: wrong,
        blankCount: blank,
        doubleMarkCount: dbl,
        requiresReview: blank > 0 || dbl > 0 || current.studentId.startsWith('UNMATCHED:'),
        isManualOverride: true,
        approvalStatus: current.approvalStatus,
        localSheetImagePath: current.localSheetImagePath,
        remoteSheetImagePath: current.remoteSheetImagePath,
        devicePlatform: current.devicePlatform,
        scannedAtUtc: current.scannedAtUtc,
        createdAtUtc: current.createdAtUtc,
        updatedAtUtc: now,
        syncStatus: SyncStateValues.pending,
      );

      await (_db.update(_db.submissions)..where((t) => t.id.equals(submissionId))).write(
        SubmissionsCompanion(
          readAnswersJson: Value(updated.encodeReadAnswersJson()),
          finalScore: Value(updated.finalScore),
          correctCount: Value(updated.correctCount),
          wrongCount: Value(updated.wrongCount),
          blankCount: Value(updated.blankCount),
          doubleMarkCount: Value(updated.doubleMarkCount),
          requiresReview: Value(updated.requiresReview),
          isManualOverride: const Value(true),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      await _db.enqueueOutboxChange(
        entityType: 'submissions',
        entityId: updated.id,
        operation: 'UPSERT',
        timestampUtc: now,
        institutionId: updated.institutionId,
        supabasePayload: updated.toSupabaseJson(),
      );

      await _db.appendAuditLog(
        institutionId: updated.institutionId,
        actorUserId: updated.gradedBy,
        actorRole: 'answer_reviewer',
        action: 'OMR_MANUAL_OVERRIDE',
        entityType: 'submissions',
        entityId: updated.id,
        metadata: <String, dynamic>{
          'question_number': questionNumber,
          'new_option': newOption,
          'previous_score': current.finalScore,
          'new_score': updated.finalScore,
        },
      );

      return updated;
    });
  }

  @override
  Future<SubmissionEntity> reassignStudent({
    required String submissionId,
    required String newStudentId,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final row = await (_db.select(_db.submissions)..where((t) => t.id.equals(submissionId)))
          .getSingleOrNull();
      if (row == null) {
        throw StateError('تعذر العثور على ورقة الإجابة المطلوبة.');
      }
      final current = _mapRow(row);
      if (current.approvalStatus == 'approved' || current.approvalStatus == 'published') {
        throw StateError(
          'APPROVED_SUBMISSION_IMMUTABLE: لا يمكن تعديل درجة ورقة معتمدة أو منشورة مباشرة؛ استخدم مسار التصحيح الموثّق بعد الاعتماد.',
        );
      }
      if (newStudentId != current.studentId) {
        final targetStudentRow = await (_db.select(_db.students)..where((t) => t.id.equals(newStudentId)))
            .getSingleOrNull();
        if (targetStudentRow != null && targetStudentRow.institutionId != current.institutionId) {
          throw StateError('CROSS_TENANT_STUDENT_FORBIDDEN: لا يمكن ربط ورقة إجابة بطالب من مؤسسة أخرى.');
        }
        final duplicate = await (_db.select(_db.submissions)
              ..where(
                (t) =>
                    t.examId.equals(current.examId) &
                    t.studentId.equals(newStudentId) &
                    t.id.isNotValue(submissionId) &
                    t.deletedAt.isNull(),
              ))
            .getSingleOrNull();
        if (duplicate != null) {
          throw StateError(
            'DUPLICATE_STUDENT_SUBMISSION: توجد ورقة إجابة مصحّحة مسبقاً لهذا الطالب في نفس الاختبار.',
          );
        }
      }
      final hadUnmatchedOnly = current.studentId.startsWith('UNMATCHED:');
      final stillNeedsReview = current.blankCount > 0 ||
          current.doubleMarkCount > 0 ||
          (!hadUnmatchedOnly && current.requiresReview);
      final updated = SubmissionEntity(
        id: current.id,
        institutionId: current.institutionId,
        examId: current.examId,
        studentId: newStudentId,
        gradedBy: current.gradedBy,
        versionCode: current.versionCode,
        qrPayload: current.qrPayload,
        questionGrades: current.questionGrades,
        finalScore: current.finalScore,
        totalMarks: current.totalMarks,
        correctCount: current.correctCount,
        wrongCount: current.wrongCount,
        blankCount: current.blankCount,
        doubleMarkCount: current.doubleMarkCount,
        requiresReview: stillNeedsReview,
        isManualOverride: true,
        approvalStatus: current.approvalStatus,
        localSheetImagePath: current.localSheetImagePath,
        remoteSheetImagePath: current.remoteSheetImagePath,
        devicePlatform: current.devicePlatform,
        scannedAtUtc: current.scannedAtUtc,
        createdAtUtc: current.createdAtUtc,
        updatedAtUtc: now,
        syncStatus: SyncStateValues.pending,
      );

      await (_db.update(_db.submissions)..where((t) => t.id.equals(submissionId))).write(
        SubmissionsCompanion(
          studentId: Value(newStudentId),
          requiresReview: Value(stillNeedsReview),
          isManualOverride: const Value(true),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      await _db.enqueueOutboxChange(
        entityType: 'submissions',
        entityId: updated.id,
        operation: 'UPSERT',
        timestampUtc: now,
        institutionId: updated.institutionId,
        supabasePayload: updated.toSupabaseJson(),
      );

      await _db.appendAuditLog(
        institutionId: updated.institutionId,
        actorUserId: updated.gradedBy,
        actorRole: 'answer_reviewer',
        action: 'OMR_SUBMISSION_STUDENT_REASSIGNED',
        entityType: 'submissions',
        entityId: updated.id,
        metadata: <String, dynamic>{
          'previous_student_id': current.studentId,
          'new_student_id': newStudentId,
        },
      );

      return updated;
    });
  }

  SubmissionEntity _mapRow(SubmissionRow row) => SubmissionEntity(
        id: row.id,
        institutionId: row.institutionId,
        examId: row.examId,
        studentId: row.studentId,
        gradedBy: row.gradedBy,
        versionCode: row.versionCode,
        qrPayload: row.qrPayload,
        questionGrades: SubmissionEntity.decodeReadAnswersJson(row.readAnswersJson),
        finalScore: row.finalScore,
        totalMarks: row.totalMarks,
        correctCount: row.correctCount,
        wrongCount: row.wrongCount,
        blankCount: row.blankCount,
        doubleMarkCount: row.doubleMarkCount,
        requiresReview: row.requiresReview,
        isManualOverride: row.isManualOverride,
        approvalStatus: row.approvalStatus,
        localSheetImagePath: row.localSheetImagePath,
        remoteSheetImagePath: row.remoteSheetImagePath,
        devicePlatform: row.devicePlatform,
        scannedAtUtc: row.scannedAt.toUtc(),
        createdAtUtc: row.createdAt.toUtc(),
        updatedAtUtc: row.updatedAt.toUtc(),
        deletedAtUtc: row.deletedAt?.toUtc(),
        syncStatus: row.syncStatus,
      );
}
