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
    String? assignmentId,
    String? examVersionId,
    int attemptNumber = 1,
    String? tokenHash,
  }) async {
    final now = DateTime.now().toUtc();

    return _db.transaction(() async {
      // Secure sheets are idempotent by immutable assignment ID, not by
      // (exam, student), so later authorised attempts never overwrite earlier ones.
      final existingQuery = _db.select(_db.submissions);
      if (assignmentId != null) {
        existingQuery.where((t) => t.assignmentId.equals(assignmentId));
      } else {
        // Legacy local-only sheets keep their historical one-sheet-per-student behavior.
        existingQuery.where((t) => t.examId.equals(examId) & t.studentId.equals(studentId));
      }
      final existing = await existingQuery.getSingleOrNull();

      final submissionId = existing?.id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;
      final remoteStoragePath =
          localSheetImagePath != null ? '$institutionId/$examId/$submissionId.jpg' : existing?.remoteSheetImagePath;

      // A re-scan must never silently erase a teacher's explicit correction.
      // Carry a manual answer forward only while the question definition is unchanged.
      final requestedVersion = (gradingResult.resolvedVersionCode ?? 'A').trim().toUpperCase();
      final previousManualGrades = existing == null ||
              !existing.isManualOverride ||
              existing.versionCode.trim().toUpperCase() != requestedVersion
          ? const <int, OmrQuestionGrade>{}
          : <int, OmrQuestionGrade>{
              for (final grade in SubmissionEntity.decodeReadAnswersJson(existing.readAnswersJson))
                if (grade.flag == OmrAnswerFlag.manualOverride) grade.questionNumber: grade,
            };
      final effectiveGrades = gradingResult.questionGrades.map((scanned) {
        final manual = previousManualGrades[scanned.questionNumber];
        if (manual == null ||
            manual.questionType != scanned.questionType ||
            manual.correctOption != scanned.correctOption ||
            manual.maxMarks != scanned.maxMarks) {
          return scanned;
        }
        return manual;
      }).toList(growable: false);

      final correctCount = effectiveGrades
          .where((grade) =>
              grade.isCorrect &&
              (grade.flag == OmrAnswerFlag.ok || grade.flag == OmrAnswerFlag.manualOverride))
          .length;
      final wrongCount = effectiveGrades
          .where((grade) =>
              !grade.isCorrect &&
              (grade.flag == OmrAnswerFlag.ok || grade.flag == OmrAnswerFlag.manualOverride))
          .length;
      final blankCount =
          effectiveGrades.where((grade) => grade.flag == OmrAnswerFlag.blank).length;
      final doubleMarkCount =
          effectiveGrades.where((grade) => grade.flag == OmrAnswerFlag.doubleMark).length;
      final finalScore = effectiveGrades.fold<double>(0, (sum, grade) => sum + grade.earnedMarks);
      final totalMarks = effectiveGrades.fold<double>(0, (sum, grade) => sum + grade.maxMarks);
      final hasManualOverride =
          effectiveGrades.any((grade) => grade.flag == OmrAnswerFlag.manualOverride);
      final identityNeedsReview = gradingResult.resolvedStudentCode == null ||
          gradingResult.resolvedStudentCode!.trim().isEmpty ||
          gradingResult.resolvedStudentCode!.contains('?') ||
          (gradingResult.studentIdRead?.requiresIdentityReview ?? false);
      final weakMarkCount = effectiveGrades.where((grade) => grade.flag == OmrAnswerFlag.weakMark).length;
      final requiresReview = identityNeedsReview || blankCount > 0 || doubleMarkCount > 0 || weakMarkCount > 0;

      final entity = SubmissionEntity(
        id: submissionId,
        institutionId: institutionId,
        examId: examId,
        studentId: studentId,
        gradedBy: gradedBy,
        versionCode: gradingResult.resolvedVersionCode ?? 'A',
        qrPayload: gradingResult.qrPayload,
        assignmentId: assignmentId,
        examVersionId: examVersionId,
        attemptNumber: attemptNumber,
        tokenHash: tokenHash,
        questionGrades: effectiveGrades,
        finalScore: double.parse(finalScore.toStringAsFixed(2)),
        totalMarks: double.parse(totalMarks.toStringAsFixed(2)),
        correctCount: correctCount,
        wrongCount: wrongCount,
        blankCount: blankCount,
        doubleMarkCount: doubleMarkCount,
        requiresReview: requiresReview,
        isManualOverride: hasManualOverride,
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
              assignmentId: Value(entity.assignmentId),
              examVersionId: Value(entity.examVersionId),
              attemptNumber: Value(entity.attemptNumber),
              tokenHash: Value(entity.tokenHash),
              readAnswersJson: entity.encodeReadAnswersJson(),
              finalScore: Value(entity.finalScore),
              totalMarks: Value(entity.totalMarks),
              correctCount: Value(entity.correctCount),
              wrongCount: Value(entity.wrongCount),
              blankCount: Value(entity.blankCount),
              doubleMarkCount: Value(entity.doubleMarkCount),
              requiresReview: Value(entity.requiresReview),
              isManualOverride: Value(entity.isManualOverride),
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

      final isSecureAssignment = assignmentId != null || examVersionId != null || tokenHash != null;
      if (isSecureAssignment) {
        if (assignmentId == null || examVersionId == null || tokenHash == null) {
          throw StateError('SECURE_ASSIGNMENT_METADATA_INCOMPLETE');
        }
        final platform = (devicePlatform ?? '').toLowerCase();
        if (platform != 'windows' && platform != 'android') {
          throw StateError('SECURE_OMR_REQUIRES_WINDOWS_OR_ANDROID_DEVICE');
        }
        final priorQueue = await (_db.select(_db.pendingOmrScans)
              ..where((t) => t.id.equals(entity.id)))
            .getSingleOrNull();
        if (priorQueue != null) {
          throw StateError(
            'ASSIGNMENT_ALREADY_QUEUED: this assignment already has a scan in its durable queue. '
            'Retry synchronization or issue a new authorised attempt; do not overwrite the existing scan.',
          );
        }
        if (existing?.assignmentId != null && existing!.assignmentId != assignmentId) {
          throw StateError('SUBMISSION_ASSIGNMENT_IDENTITY_MISMATCH');
        }
        await _db.into(_db.pendingOmrScans).insertOnConflictUpdate(
              PendingOmrScansCompanion.insert(
                id: entity.id,
                institutionId: institutionId,
                examId: examId,
                assignmentId: assignmentId,
                examVersionId: examVersionId,
                studentId: studentId,
                attemptNumber: Value(attemptNumber),
                tokenHash: tokenHash,
                operationType: const Value('scan'),
                sourceType: platform == 'android' ? 'android_camera_capture' : 'windows_scanner_batch',
                devicePlatform: platform,
                deviceId: 'seas-$platform-$assignmentId',
                // Weak marks are intentionally below the server's 0.85 auto-accept threshold.
                confidenceScore: Value(weakMarkCount > 0 ? 0.75 : 1.0),
                answersJson: entity.encodeReadAnswersJson(),
                annotatedImagePath: Value(remoteStoragePath),
                syncStatus: const Value('pending'),
                retryCount: const Value(0),
                lastError: const Value(null),
                createdAt: priorQueue?.createdAt ?? now,
                updatedAt: now,
              ),
            );
        await (_db.update(_db.omrAssignmentCache)
              ..where((t) => t.id.equals(assignmentId)))
            .write(
          OmrAssignmentCacheCompanion(
            assignmentStatus: const Value('queued'),
            updatedAt: Value(now),
          ),
        );
      } else {
        // Legacy local-only scans retain the backwards-compatible submissions outbox.
        await _db.enqueueOutboxChange(
          entityType: 'submissions',
          entityId: entity.id,
          operation: 'UPSERT',
          timestampUtc: now,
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
        } else if (g.flag == OmrAnswerFlag.weakMark) {
          // An unresolved weak mark is neither correct nor wrong until reviewed.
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
        assignmentId: current.assignmentId,
        examVersionId: current.examVersionId,
        attemptNumber: current.attemptNumber,
        tokenHash: current.tokenHash,
        questionGrades: updatedGrades,
        finalScore: double.parse(score.toStringAsFixed(2)),
        totalMarks: current.totalMarks,
        correctCount: corr,
        wrongCount: wrong,
        blankCount: blank,
        doubleMarkCount: dbl,
        requiresReview: blank > 0 ||
            dbl > 0 ||
            updatedGrades.any((grade) => grade.flag == OmrAnswerFlag.weakMark),
        isManualOverride: true,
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

      if (current.assignmentId != null && current.examVersionId != null && current.tokenHash != null) {
        final pending = await (_db.select(_db.pendingOmrScans)
              ..where((t) => t.id.equals(updated.id)))
            .getSingleOrNull();
        final nextOperation = pending?.syncStatus == 'synced' ? 'review' : 'scan';
        await _db.into(_db.pendingOmrScans).insertOnConflictUpdate(
              PendingOmrScansCompanion.insert(
                id: updated.id,
                institutionId: updated.institutionId,
                examId: updated.examId,
                assignmentId: current.assignmentId!,
                examVersionId: current.examVersionId!,
                studentId: updated.studentId,
                attemptNumber: Value(current.attemptNumber),
                tokenHash: current.tokenHash!,
                operationType: Value(nextOperation),
                sourceType: current.devicePlatform == 'android'
                    ? 'android_camera_capture'
                    : 'windows_scanner_batch',
                devicePlatform: current.devicePlatform ?? 'windows',
                deviceId: 'seas-${current.devicePlatform ?? 'windows'}-${current.assignmentId}',
                confidenceScore: Value(pending?.confidenceScore ?? 1.0),
                answersJson: updated.encodeReadAnswersJson(),
                annotatedImagePath: Value(pending?.annotatedImagePath ?? updated.remoteSheetImagePath),
                syncStatus: const Value('pending'),
                retryCount: const Value(0),
                lastError: const Value(null),
                createdAt: pending?.createdAt ?? now,
                updatedAt: now,
              ),
            );
      } else {
        await _db.enqueueOutboxChange(
          entityType: 'submissions',
          entityId: updated.id,
          operation: 'UPSERT',
          timestampUtc: now,
          supabasePayload: updated.toSupabaseJson(),
        );
      }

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
        assignmentId: row.assignmentId,
        examVersionId: row.examVersionId,
        attemptNumber: row.attemptNumber,
        tokenHash: row.tokenHash,
        questionGrades: SubmissionEntity.decodeReadAnswersJson(row.readAnswersJson),
        finalScore: row.finalScore,
        totalMarks: row.totalMarks,
        correctCount: row.correctCount,
        wrongCount: row.wrongCount,
        blankCount: row.blankCount,
        doubleMarkCount: row.doubleMarkCount,
        requiresReview: row.requiresReview,
        isManualOverride: row.isManualOverride,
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
