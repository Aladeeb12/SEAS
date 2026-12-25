import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../database/app_database.dart';
import '../../database/tables/core_tables.dart';
import '../../features/auth/domain/entities/auth_session.dart';
import '../domain/sync_models.dart';
import 'supabase_rest_gateway.dart';

/// Bidirectional Offline-First Sync Coordinator (Outbox Push -> Media Upload -> Watermark Pull).
///
/// Enforces parent dependency ordering, idempotent UUID upserts, decoupled audit image uploads,
/// UTC incremental watermarks, and conflict resolution with permanent `sync_conflicts_log` auditing.
class SyncCoordinator {
  static const Uuid _uuid = Uuid();
  static const List<String> _pushOrder = [
    'institutions',
    'academic_years',
    'terms',
    'academic_units',
    'subjects',
    'teacher_profiles',
    'teacher_assignments',
    'timetable_bell_schedules',
    'timetable_slots',
    'students',
    'guardians',
    'student_guardians',
    'fee_categories',
    'student_fee_accounts',
    'student_fee_charges',
    'student_fee_payments',
    'question_groups',
    'question_bank',
    'exams',
    'submissions',
    'attendance_sessions',
    'daily_attendance',
    'lesson_attendance',
    'homework_assignments',
    'homework_submissions',
    'student_notes',
    'announcements',
    'notifications',
  ];

  static const List<String> _pullTables = [
    'institutions',
    'academic_years',
    'terms',
    'academic_units',
    'subjects',
    'teacher_profiles',
    'teacher_assignments',
    'timetable_bell_schedules',
    'timetable_slots',
    'students',
    'guardians',
    'student_guardians',
    'fee_categories',
    'student_fee_accounts',
    'student_fee_charges',
    'student_fee_payments',
    'question_bank',
    'exams',
    'submissions',
    'attendance_sessions',
    'daily_attendance',
    'lesson_attendance',
    'homework_assignments',
    'homework_submissions',
    'student_notes',
    'announcements',
  ];

  final AppDatabase _db;
  final SupabaseRestGateway _gateway;
  final Future<Uint8List?> Function(String localPath) _fileReader;

  bool _isRunning = false;

  SyncCoordinator({
    required AppDatabase db,
    required SupabaseRestGateway gateway,
    Future<Uint8List?> Function(String localPath)? fileReader,
  })  : _db = db,
        _gateway = gateway,
        _fileReader = fileReader ?? _defaultReadFile;

  static Future<Uint8List?> _defaultReadFile(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  Future<SyncRunReport> syncAll(AuthSession session) async {
    if (!session.hasCloudToken) {
      return SyncRunReport(
        pushedOutboxCount: 0,
        uploadedMediaCount: 0,
        pulledRemoteCount: 0,
        conflictsResolvedCount: 0,
        failedCount: 0,
        completedAtUtc: DateTime.now().toUtc(),
        errorMessage: 'الجهاز يعمل في الوضع المحلي أوفلاين (سجّل الدخول بحساب Supabase لتفعيل المزامنة السحابية).',
      );
    }

    if (_isRunning) {
      return SyncRunReport(
        pushedOutboxCount: 0,
        uploadedMediaCount: 0,
        pulledRemoteCount: 0,
        conflictsResolvedCount: 0,
        failedCount: 0,
        completedAtUtc: DateTime.now().toUtc(),
      );
    }

    _isRunning = true;
    var pushed = 0;
    var uploadedMedia = 0;
    var pulled = 0;
    var conflicts = 0;
    var failed = 0;
    String? fatalError;

    try {
      final token = session.accessToken!;
      _gateway.backend.auth.setSessionContext(
        sessionKey: session.sessionKey,
        activeInstitutionId: session.institutionId.isEmpty ? null : session.institutionId,
      );

      // ---------------------------------------------------------------------
      // Stage 1: Push Outbox Queue in Strict Foreign-Key Dependency Order
      // ---------------------------------------------------------------------
      for (final entityType in _pushOrder) {
        final pendingEntries = await (_db.select(_db.syncOutboxEntries)
              ..where((t) => t.entityType.equals(entityType))
              // Give never-attempted rows priority so a permanently failing early
              // batch cannot starve later records of the same entity type.
              ..orderBy([
                (t) => OrderingTerm.asc(t.retryCount),
                (t) => OrderingTerm.asc(t.createdAt),
              ])
            )
            .get();
        // One local database may hold cached data for more than one institution.
        // Never push another tenant's outbox rows using the currently active session.
        final entries = pendingEntries.where((entry) {
          final row = jsonDecode(entry.payloadJson) as Map<String, dynamic>;
          final rowInstitutionId = entityType == 'institutions' ? row['id'] : row['institution_id'];
          return rowInstitutionId?.toString() == session.institutionId;
        }).take(50).toList(growable: false);

        if (entries.isEmpty) continue;

        final payloads = entries
            .map((e) => jsonDecode(e.payloadJson) as Map<String, dynamic>)
            .toList();

        try {
          await _gateway.upsertBatch(
            table: entityType,
            rows: payloads,
            accessToken: token,
          );

          await _db.transaction<void>(() async {
            for (final entry in entries) {
              // Verify outbox entry wasn't modified locally while HTTP push was in-flight
              final latestOutbox = await (_db.select(_db.syncOutboxEntries)
                    ..where((t) => t.id.equals(entry.id)))
                  .getSingleOrNull();
              if (latestOutbox != null && latestOutbox.updatedAt == entry.updatedAt) {
                await (_db.delete(_db.syncOutboxEntries)..where((t) => t.id.equals(entry.id))).go();
                await _markEntitySynced(entityType, entry.entityId, entry.updatedAt);
              }
            }
          });
          pushed += entries.length;
        } catch (e) {
          failed += entries.length;
          for (final entry in entries) {
            await (_db.update(_db.syncOutboxEntries)..where((t) => t.id.equals(entry.id))).write(
              SyncOutboxEntriesCompanion(
                retryCount: Value(entry.retryCount + 1),
                lastError: Value(e.toString()),
              ),
            );
          }
        }
      }

      // ---------------------------------------------------------------------
      // Stage 1b: Maker-Checker tuition verification commands.
      // Submitted payment rows are pushed in Stage 1 first; only then may the
      // server-authoritative verification RPC be invoked. This avoids direct
      // updates that would violate payment immutability/RLS.
      // ---------------------------------------------------------------------
      final pendingFeeVerifications = await (_db.select(_db.syncOutboxEntries)
            ..where((t) => t.entityType.equals('fee_payment_verifications'))
            ..orderBy([
              (t) => OrderingTerm.asc(t.retryCount),
              (t) => OrderingTerm.asc(t.createdAt),
            ])
            ..limit(30))
          .get();

      final feeVerificationEntries = pendingFeeVerifications.where((entry) {
        final payload = jsonDecode(entry.payloadJson) as Map<String, dynamic>;
        return payload['institution_id']?.toString() == session.institutionId;
      }).toList(growable: false);

      for (final entry in feeVerificationEntries) {
        final payload = jsonDecode(entry.payloadJson) as Map<String, dynamic>;
        final requestingUserId = payload['requesting_user_id']?.toString();
        if (requestingUserId == null || requestingUserId != session.userId) {
          failed++;
          await (_db.update(_db.syncOutboxEntries)..where((t) => t.id.equals(entry.id))).write(
            SyncOutboxEntriesCompanion(
              retryCount: Value(entry.retryCount + 1),
              lastError: const Value(
                'FEE_VERIFICATION_REQUIRES_REQUESTING_USER: Sign in as the user who approved this payment.',
              ),
            ),
          );
          continue;
        }

        try {
          final response = await _gateway.invokeWorkflow(
            workflowName: 'tuition-verify-payment',
            accessToken: token,
            payload: <String, dynamic>{
              'institution_id': session.institutionId,
              'payment_id': payload['payment_id'],
              'approve': payload['approve'] == true,
              'reason': payload['reason'],
            },
          );
          final rawResult = response['result'];
          if (response['status'] != 'ok' || rawResult is! Map) {
            throw StateError('FEE_VERIFICATION_RESPONSE_INVALID: $response');
          }
          final result = Map<String, dynamic>.from(rawResult);
          final finalStatus = result['payment_status']?.toString();
          if (finalStatus == null || (finalStatus != 'verified' && finalStatus != 'rejected')) {
            throw StateError('FEE_VERIFICATION_STATUS_INVALID: $finalStatus');
          }

          final completedAt = DateTime.now().toUtc();
          await _db.transaction<void>(() async {
            final latestOutbox = await (_db.select(_db.syncOutboxEntries)
                  ..where((t) => t.id.equals(entry.id)))
                .getSingleOrNull();
            if (latestOutbox == null || latestOutbox.updatedAt != entry.updatedAt) return;

            await (_db.update(_db.studentFeePayments)
                  ..where((t) => t.id.equals(entry.entityId)))
                .write(
              StudentFeePaymentsCompanion(
                paymentStatus: Value(finalStatus),
                receiptNumber: Value(result['receipt_number'] as String?),
                verifiedBy: Value(requestingUserId),
                verifiedAt: Value(completedAt),
                rejectionReason: Value(
                  finalStatus == 'rejected' ? payload['reason']?.toString() : null,
                ),
                updatedAt: Value(completedAt),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
            await (_db.delete(_db.syncOutboxEntries)..where((t) => t.id.equals(entry.id))).go();
          });
          pushed++;
        } catch (e) {
          failed++;
          await (_db.update(_db.syncOutboxEntries)..where((t) => t.id.equals(entry.id))).write(
            SyncOutboxEntriesCompanion(
              retryCount: Value(entry.retryCount + 1),
              lastError: Value(e.toString()),
            ),
          );
        }
      }

      // ---------------------------------------------------------------------
      // Stage 1c: Audited tuition reversals.
      // Verification commands run first in Stage 1b. Reversals use the atomic
      // server RPC and never REST-update an immutable verified payment.
      // ---------------------------------------------------------------------
      final pendingFeeReversals = await (_db.select(_db.syncOutboxEntries)
            ..where((t) => t.entityType.equals('fee_payment_reversals'))
            ..orderBy([
              (t) => OrderingTerm.asc(t.retryCount),
              (t) => OrderingTerm.asc(t.createdAt),
            ])
            ..limit(30))
          .get();

      final feeReversalEntries = pendingFeeReversals.where((entry) {
        final payload = jsonDecode(entry.payloadJson) as Map<String, dynamic>;
        return payload['institution_id']?.toString() == session.institutionId;
      }).toList(growable: false);

      for (final entry in feeReversalEntries) {
        final payload = jsonDecode(entry.payloadJson) as Map<String, dynamic>;
        final requestingUserId = payload['requesting_user_id']?.toString();
        if (requestingUserId == null || requestingUserId != session.userId) {
          failed++;
          await (_db.update(_db.syncOutboxEntries)..where((t) => t.id.equals(entry.id))).write(
            SyncOutboxEntriesCompanion(
              retryCount: Value(entry.retryCount + 1),
              lastError: const Value(
                'FEE_REVERSAL_REQUIRES_REQUESTING_USER: Sign in as the user who requested the reversal.',
              ),
            ),
          );
          continue;
        }

        try {
          final response = await _gateway.invokeWorkflow(
            workflowName: 'tuition-reverse-payment',
            accessToken: token,
            payload: <String, dynamic>{
              'institution_id': session.institutionId,
              'payment_id': payload['payment_id'],
              'reason': payload['reason'],
            },
          );
          final rawResult = response['result'];
          if (response['status'] != 'ok' || rawResult is! Map) {
            throw StateError('FEE_REVERSAL_RESPONSE_INVALID: $response');
          }
          final result = Map<String, dynamic>.from(rawResult);
          if (result['status']?.toString() != 'reversed' ||
              result['payment_id']?.toString() != entry.entityId) {
            throw StateError('FEE_REVERSAL_RESULT_INVALID: $result');
          }

          final completedAt = DateTime.now().toUtc();
          await _db.transaction<void>(() async {
            final latestOutbox = await (_db.select(_db.syncOutboxEntries)
                  ..where((t) => t.id.equals(entry.id)))
                .getSingleOrNull();
            if (latestOutbox == null || latestOutbox.updatedAt != entry.updatedAt) return;

            await (_db.update(_db.studentFeePayments)
                  ..where((t) => t.id.equals(entry.entityId)))
                .write(
              StudentFeePaymentsCompanion(
                paymentStatus: const Value('reversed'),
                rejectionReason: Value(payload['reason']?.toString()),
                updatedAt: Value(completedAt),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
            await (_db.delete(_db.syncOutboxEntries)..where((t) => t.id.equals(entry.id))).go();
          });
          pushed++;
        } catch (e) {
          failed++;
          await (_db.update(_db.syncOutboxEntries)..where((t) => t.id.equals(entry.id))).write(
            SyncOutboxEntriesCompanion(
              retryCount: Value(entry.retryCount + 1),
              lastError: Value(e.toString()),
            ),
          );
        }
      }

      // ---------------------------------------------------------------------
      // Stage 2: Upload Decoupled Compressed Audit JPEGs (`media_upload_queue`)
      // ---------------------------------------------------------------------
      final pendingMedia = await (_db.select(_db.mediaUploadQueue)
            ..where((t) =>
                (t.uploadStatus.equals('pending') | t.uploadStatus.equals('failed')) &
                t.remoteStoragePath.like('${session.institutionId}/%'))
            ..limit(20))
          .get();

      for (final media in pendingMedia) {
        try {
          final bytes = await _fileReader(media.localFilePath);
          if (bytes == null) {
            await (_db.update(_db.mediaUploadQueue)
                  ..where((t) => t.submissionId.equals(media.submissionId)))
                .write(
              const MediaUploadQueueCompanion(
                uploadStatus: Value('failed'),
                lastError: Value('الملف المحلي غير موجود'),
              ),
            );
            continue;
          }

          await _gateway.uploadAuditImage(
            remoteStoragePath: media.remoteStoragePath,
            imageBytes: bytes,
            accessToken: token,
          );

          await (_db.update(_db.mediaUploadQueue)
                ..where((t) => t.submissionId.equals(media.submissionId)))
              .write(
            MediaUploadQueueCompanion(
              uploadStatus: const Value('uploaded'),
              lastError: const Value(null),
              updatedAt: Value(DateTime.now().toUtc()),
            ),
          );
          uploadedMedia++;
        } catch (e) {
          failed++;
          await (_db.update(_db.mediaUploadQueue)
                ..where((t) => t.submissionId.equals(media.submissionId)))
              .write(
            MediaUploadQueueCompanion(
              uploadStatus: const Value('failed'),
              retryCount: Value(media.retryCount + 1),
              lastError: Value(e.toString()),
            ),
          );
        }
      }

      // ---------------------------------------------------------------------
      // Stage 3: Secure Rev5 OMR scan/review queue.
      // Upload the original scan first; a later teacher correction is sent as a
      // distinct review operation only after the initial answer sheet exists.
      // Rows remain locally persisted as a retry/idempotency ledger.
      // ---------------------------------------------------------------------
      final pendingOmrScans = await (_db.select(_db.pendingOmrScans)
            ..where((t) =>
                t.institutionId.equals(session.institutionId) &
                (t.syncStatus.equals('pending') | t.syncStatus.equals('failed')))
            ..orderBy([(t) => OrderingTerm.asc(t.createdAt)])
            ..limit(25))
          .get();

      for (final queued in pendingOmrScans) {
        try {
          final decodedAnswers = jsonDecode(queued.answersJson);
          if (decodedAnswers is! List || decodedAnswers.isEmpty) {
            throw StateError('OMR_QUEUE_ANSWERS_INVALID: ${queued.id}');
          }

          final Map<String, dynamic> response;
          if (queued.operationType == 'scan') {
            response = await _gateway.invokeWorkflow(
              workflowName: 'omr-ingest-assignment-scan',
              accessToken: token,
              payload: <String, dynamic>{
                'institution_id': queued.institutionId,
                'sheet_id': queued.id,
                'assignment_id': queued.assignmentId,
                'token_hash': queued.tokenHash,
                'source_type': queued.sourceType,
                'device_platform': queued.devicePlatform,
                'device_id': queued.deviceId,
                'confidence_score': queued.confidenceScore,
                'answers': decodedAnswers,
                'annotated_image_path': queued.annotatedImagePath,
              },
            );
          } else if (queued.operationType == 'review') {
            final reviewAnswers = decodedAnswers.map((raw) {
              final answer = Map<String, dynamic>.from(raw as Map);
              final flag = (answer['flag'] ?? 'OK').toString().toUpperCase();
              final ratios = answer['fill_ratios'] is Map
                  ? Map<String, dynamic>.from(answer['fill_ratios'] as Map)
                  : const <String, dynamic>{};
              var fillRatio = 0.0;
              for (final value in ratios.values) {
                if (value is num && value > fillRatio) fillRatio = value.toDouble();
              }
              final markStatus = switch (flag) {
                'BLANK' => 'blank',
                'DOUBLE_MARK' => 'double_mark',
                'WEAK_MARK' => 'weak_mark',
                'MANUAL_OVERRIDE' => 'manual_override',
                _ => 'valid',
              };
              return <String, dynamic>{
                'question_order': (answer['q'] as num).toInt(),
                'detected_option': answer['detected']?.toString(),
                'mark_status': markStatus,
                'fill_ratio': fillRatio,
                'confidence': queued.confidenceScore,
              };
            }).toList(growable: false);

            response = await _gateway.invokeWorkflow(
              workflowName: 'results-approve-and-publish',
              accessToken: token,
              payload: <String, dynamic>{
                'institution_id': queued.institutionId,
                'action': 'resolve_review',
                'sheet_id': queued.id,
                'answers': reviewAnswers,
                'reason': 'Teacher resolved OMR answers offline; review synchronized from the device.',
              },
            );
          } else {
            throw StateError('OMR_QUEUE_OPERATION_UNSUPPORTED: ${queued.operationType}');
          }

          final serverStatus = (response['status'] ?? '').toString();
          final answerMaps = decodedAnswers
              .map((raw) => Map<String, dynamic>.from(raw as Map))
              .toList(growable: false);
          final hasLocalManualOverrides = answerMaps.any(
            (answer) => (answer['flag'] ?? '').toString().toUpperCase() == 'MANUAL_OVERRIDE',
          );
          final hasUnresolvedLocalMarks = answerMaps.any((answer) {
            final flag = (answer['flag'] ?? '').toString().toUpperCase();
            return flag == 'BLANK' || flag == 'DOUBLE_MARK' || flag == 'WEAK_MARK';
          });

          if (queued.operationType == 'scan' &&
              serverStatus == 'accepted' &&
              response['approval_status'] == 'pending_review' &&
              hasLocalManualOverrides &&
              !hasUnresolvedLocalMarks) {
            // The scan token is consumed. Preserve offline teacher corrections
            // as a separate review action instead of marking them fully synced.
            await _db.transaction<void>(() async {
              await (_db.update(_db.pendingOmrScans)..where((t) => t.id.equals(queued.id))).write(
                PendingOmrScansCompanion(
                  operationType: const Value('review'),
                  syncStatus: const Value('pending'),
                  retryCount: const Value(0),
                  lastError: const Value(null),
                  updatedAt: Value(DateTime.now().toUtc()),
                ),
              );
              await (_db.update(_db.omrAssignmentCache)..where((t) => t.id.equals(queued.assignmentId))).write(
                const OmrAssignmentCacheCompanion(assignmentStatus: Value('graded')),
              );
            });
            continue;
          }

          if (serverStatus == 'conflict' || serverStatus == 'quarantined') {
            conflicts++;
            await _db.transaction<void>(() async {
              await (_db.update(_db.pendingOmrScans)..where((t) => t.id.equals(queued.id))).write(
                PendingOmrScansCompanion(
                  syncStatus: const Value('conflict'),
                  retryCount: Value(queued.retryCount + 1),
                  lastError: Value((response['reason_code'] ?? serverStatus).toString()),
                  updatedAt: Value(DateTime.now().toUtc()),
                ),
              );
              if (queued.operationType == 'scan') {
                await (_db.update(_db.omrAssignmentCache)..where((t) => t.id.equals(queued.assignmentId))).write(
                  const OmrAssignmentCacheCompanion(assignmentStatus: Value('conflict')),
                );
              }
            });
            continue;
          }

          await _db.transaction<void>(() async {
            await (_db.update(_db.pendingOmrScans)..where((t) => t.id.equals(queued.id))).write(
              PendingOmrScansCompanion(
                syncStatus: const Value('synced'),
                lastError: const Value(null),
                updatedAt: Value(DateTime.now().toUtc()),
              ),
            );
            await (_db.update(_db.submissions)..where((t) => t.id.equals(queued.id))).write(
              const SubmissionsCompanion(syncStatus: Value(SyncStateValues.synced)),
            );
            if (queued.operationType == 'scan') {
              await (_db.update(_db.omrAssignmentCache)..where((t) => t.id.equals(queued.assignmentId))).write(
                const OmrAssignmentCacheCompanion(assignmentStatus: Value('graded')),
              );
            }
          });
          pushed++;
        } catch (e) {
          failed++;
          await (_db.update(_db.pendingOmrScans)..where((t) => t.id.equals(queued.id))).write(
            PendingOmrScansCompanion(
              syncStatus: const Value('failed'),
              retryCount: Value(queued.retryCount + 1),
              lastError: Value(e.toString()),
              updatedAt: Value(DateTime.now().toUtc()),
            ),
          );
        }
      }

      // ---------------------------------------------------------------------
      // Stage 4: Composite Keyset Pull (updated_at, id), committed page-by-page.
      // This avoids skipping rows that share the same PostgreSQL timestamp and
      // avoids relying on SQLite's millisecond-only DateTime storage.
      // ---------------------------------------------------------------------
      for (final table in _pullTables) {
        final cursorKey = '${session.institutionId}:$table';
        var cursor = await _db.getSyncCursorPosition(cursorKey);
        while (true) {
          final remoteRows = await _gateway.pullSince(
            table: table,
            institutionId: session.institutionId,
            sinceUtc: cursor.timestampUtc,
            afterId: cursor.lastId,
            accessToken: token,
            limit: 200,
          );
          if (remoteRows.isEmpty) break;

          await _db.transaction<void>(() async {
            for (final row in remoteRows) {
              final hadConflict = await _mergePulledRow(table, row);
              if (hadConflict) conflicts++;
              pulled++;
            }
          });

          // The adapter orders by updated_at ASC, id ASC. Persist the exact
          // server timestamp string plus id only after the whole page commits.
          final lastRow = remoteRows.last;
          final lastUpdatedIso = lastRow['updated_at'] as String?;
          final lastId = lastRow['id'] as String?;
          if (lastUpdatedIso == null || lastId == null || lastId.isEmpty) {
            throw StateError('SYNC_CURSOR_ROW_INVALID: $table row has no updated_at/id.');
          }
          final lastUpdated = DateTime.parse(lastUpdatedIso).toUtc();
          await _db.setSyncCursorPosition(
            tableNameKey: cursorKey,
            timestampIso: lastUpdatedIso,
            lastId: lastId,
          );
          cursor = SyncCursorPosition(
            timestampUtc: lastUpdated,
            timestampIso: lastUpdatedIso,
            lastId: lastId,
          );

          if (remoteRows.length < 200) break;
        }
      }
    } catch (e) {
      fatalError = e.toString().replaceFirst('Exception: ', '');
    } finally {
      _isRunning = false;
    }

    return SyncRunReport(
      pushedOutboxCount: pushed,
      uploadedMediaCount: uploadedMedia,
      pulledRemoteCount: pulled,
      conflictsResolvedCount: conflicts,
      failedCount: failed,
      completedAtUtc: DateTime.now().toUtc(),
      errorMessage: fatalError,
    );
  }

  Future<void> _markEntitySynced(String entityType, String entityId, DateTime expectedUpdatedAt) async {
    switch (entityType) {
      case 'institutions':
        await (_db.update(_db.institutions)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const InstitutionsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'academic_years':
        await (_db.update(_db.academicYears)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const AcademicYearsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'terms':
        await (_db.update(_db.academicTerms)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const AcademicTermsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'subjects':
        await (_db.update(_db.subjects)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const SubjectsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'guardians':
        await (_db.update(_db.guardians)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const GuardiansCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'student_guardians':
        await (_db.update(_db.studentGuardians)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const StudentGuardiansCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'academic_units':
        await (_db.update(_db.academicUnits)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const AcademicUnitsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'students':
        await (_db.update(_db.students)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const StudentsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'question_bank':
        await (_db.update(_db.questionBankItems)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const QuestionBankItemsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'exams':
        await (_db.update(_db.exams)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const ExamsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'submissions':
        await (_db.update(_db.submissions)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const SubmissionsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'attendance_sessions':
        await (_db.update(_db.attendanceSessions)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const AttendanceSessionsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'daily_attendance':
      case 'lesson_attendance':
        await (_db.update(_db.attendanceEntries)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const AttendanceEntriesCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'homework_assignments':
        await (_db.update(_db.homeworkAssignments)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const HomeworkAssignmentsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'homework_submissions':
        await (_db.update(_db.homeworkSubmissions)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const HomeworkSubmissionsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'student_notes':
        await (_db.update(_db.studentNotes)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const StudentNotesCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'announcements':
        await (_db.update(_db.announcements)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const AnnouncementsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'notifications':
        // AppNotifications has createdAt but no updatedAt column. The outbox
        // timestamp equality check above already prevents acknowledging a newer edit.
        await (_db.update(_db.appNotifications)..where((t) => t.id.equals(entityId))).write(
          const AppNotificationsCompanion(syncStatus: Value(SyncStateValues.synced)),
        );
      case 'teacher_profiles':
        await (_db.update(_db.teacherProfiles)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const TeacherProfilesCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'teacher_assignments':
        await (_db.update(_db.teacherAssignments)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const TeacherAssignmentsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'timetable_bell_schedules':
        await (_db.update(_db.timetableBellSchedules)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const TimetableBellSchedulesCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'timetable_slots':
        await (_db.update(_db.timetableSlots)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const TimetableSlotsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'fee_categories':
        await (_db.update(_db.feeCategories)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const FeeCategoriesCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'student_fee_accounts':
        await (_db.update(_db.studentFeeAccounts)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const StudentFeeAccountsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'student_fee_charges':
        await (_db.update(_db.studentFeeCharges)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const StudentFeeChargesCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'student_fee_payments':
        await (_db.update(_db.studentFeePayments)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const StudentFeePaymentsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'question_groups':
        await (_db.update(_db.questionGroups)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const QuestionGroupsCompanion(syncStatus: Value(SyncStateValues.synced)));
    }
  }

  /// Merges a pulled remote row using Last-Write-Wins + Teacher Manual-Override protection.
  /// Returns `true` if a pending local edit conflicted with the incoming remote row.
  Future<bool> _mergePulledRow(String table, Map<String, dynamic> remote) async {
    final id = remote['id'] as String;
    final remoteUpdated = DateTime.parse(remote['updated_at'] as String).toUtc();
    final remoteCreated = DateTime.parse(remote['created_at'] as String).toUtc();
    final remoteDeleted =
        remote['deleted_at'] != null ? DateTime.parse(remote['deleted_at'] as String).toUtc() : null;

    switch (table) {
      case 'institutions':
        final local =
            await (_db.select(_db.institutions)..where((t) => t.id.equals(id))).getSingleOrNull();
        if (local != null && local.syncStatus == SyncStateValues.pending) {
          final localWins = !remoteUpdated.isAfter(local.updatedAt.toUtc());
          await _logConflict(
            entityType: 'institutions',
            entityId: id,
            localSnapshot: {
              'code': local.code,
              'name': local.name,
              'fees_enabled': local.feesEnabled,
              'fee_admission_policy': local.feeAdmissionPolicy,
              'updated_at': local.updatedAt.toIso8601String(),
            },
            remoteSnapshot: remote,
            resolution: localWins ? 'LOCAL_WON' : 'REMOTE_WON',
          );
          if (localWins) return true;
          await _discardOutboxEntry('institutions', id);
        }
        await _db.into(_db.institutions).insertOnConflictUpdate(
              InstitutionsCompanion.insert(
                id: id,
                code: remote['code'] as String,
                name: remote['name'] as String,
                institutionType: Value((remote['institution_type'] as String?) ?? 'SCHOOL'),
                academicYear: Value(remote['academic_year'] as String?),
                logoBase64: Value(remote['logo_base64'] as String?),
                contactPhone: Value(remote['contact_phone'] as String?),
                contactEmail: Value(remote['contact_email'] as String?),
                address: Value(remote['address'] as String?),
                portalEnabled: Value((remote['portal_enabled'] as bool?) ?? true),
                feesEnabled: Value((remote['fees_enabled'] as bool?) ?? false),
                feeAdmissionPolicy: Value(
                  (remote['fee_admission_policy'] as String?) ?? 'allow',
                ),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'academic_units':
        final local =
            await (_db.select(_db.academicUnits)..where((t) => t.id.equals(id))).getSingleOrNull();
        if (local != null && local.syncStatus == SyncStateValues.pending) {
          final localWins = !remoteUpdated.isAfter(local.updatedAt.toUtc());
          await _logConflict(
            entityType: 'academic_units',
            entityId: id,
            localSnapshot: {
              'name': local.name,
              'parent_id': local.parentId,
              'updated_at': local.updatedAt.toIso8601String(),
            },
            remoteSnapshot: remote,
            resolution: localWins ? 'LOCAL_WON' : 'REMOTE_WON',
          );
          if (localWins) return true;
          await _discardOutboxEntry('academic_units', id);
        }
        await _db.into(_db.academicUnits).insertOnConflictUpdate(
              AcademicUnitsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                parentId: Value(remote['parent_id'] as String?),
                name: remote['name'] as String,
                unitLevel: Value((remote['unit_level'] as String?) ?? 'section'),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'academic_years':
        final local = await (_db.select(_db.academicYears)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'name': local.name,
                'start_date': local.startDateIso,
                'end_date': local.endDateIso,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.academicYears).insertOnConflictUpdate(
              AcademicYearsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                name: remote['name'] as String,
                startDateIso: (remote['start_date'] as String?) ?? '',
                endDateIso: (remote['end_date'] as String?) ?? '',
                isCurrent: Value((remote['is_current'] as bool?) ?? false),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'terms':
        final local = await (_db.select(_db.academicTerms)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'name': local.name,
                'academic_year_id': local.academicYearId,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.academicTerms).insertOnConflictUpdate(
              AcademicTermsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicYearId: remote['academic_year_id'] as String,
                name: remote['name'] as String,
                termOrder: Value((remote['term_order'] as num?)?.toInt() ?? 1),
                startDateIso: Value(remote['start_date'] as String?),
                endDateIso: Value(remote['end_date'] as String?),
                isCurrent: Value((remote['is_current'] as bool?) ?? false),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'subjects':
        final local = await (_db.select(_db.subjects)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'name': local.name,
                'code': local.code,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.subjects).insertOnConflictUpdate(
              SubjectsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                stageUnitId: Value(remote['stage_unit_id'] as String?),
                code: remote['code'] as String,
                name: remote['name'] as String,
                nameEn: Value(remote['name_en'] as String?),
                isActive: Value((remote['is_active'] as bool?) ?? true),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'guardians':
        final local = await (_db.select(_db.guardians)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'full_name': local.fullName,
                'phone': local.phone,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.guardians).insertOnConflictUpdate(
              GuardiansCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                userId: Value(remote['user_id'] as String?),
                fullName: remote['full_name'] as String,
                phone: Value(remote['phone'] as String?),
                email: Value(remote['email'] as String?),
                isActive: Value((remote['is_active'] as bool?) ?? true),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'student_guardians':
        final local = await (_db.select(_db.studentGuardians)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'student_id': local.studentId,
                'guardian_id': local.guardianId,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.studentGuardians).insertOnConflictUpdate(
              StudentGuardiansCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                studentId: remote['student_id'] as String,
                guardianId: remote['guardian_id'] as String,
                relationshipType: Value((remote['relationship_type'] as String?) ?? 'parent'),
                canViewResults: Value((remote['can_view_results'] as bool?) ?? true),
                canViewSchedule: Value((remote['can_view_schedule'] as bool?) ?? true),
                canReceiveAnnouncements:
                    Value((remote['can_receive_announcements'] as bool?) ?? true),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'teacher_profiles':
        final local = await (_db.select(_db.teacherProfiles)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'full_name': local.fullName,
                'employment_status': local.employmentStatus,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.teacherProfiles).insertOnConflictUpdate(
              TeacherProfilesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                userId: Value(remote['user_id'] as String?),
                employeeCode: Value(remote['employee_number'] as String?),
                fullName: remote['full_name'] as String,
                specialization: Value(remote['specialization'] as String?),
                phone: Value(remote['phone'] as String?),
                email: Value(remote['email'] as String?),
                employmentStatus: Value((remote['employment_status'] as String?) ?? 'active'),
                hireDate: Value(
                  remote['hire_date'] == null
                      ? null
                      : DateTime.parse(remote['hire_date'] as String).toUtc(),
                ),
                notes: Value(remote['notes'] as String?),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'teacher_assignments':
        final local = await (_db.select(_db.teacherAssignments)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'teacher_id': local.teacherId,
                'subject_id': local.subjectId,
                'academic_unit_id': local.academicUnitId,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.teacherAssignments).insertOnConflictUpdate(
              TeacherAssignmentsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                teacherId: remote['teacher_id'] as String,
                subjectId: remote['subject_id'] as String,
                academicUnitId: remote['academic_unit_id'] as String,
                academicYearId: remote['academic_year_id'] as String,
                termId: Value(remote['term_id'] as String?),
                isActive: Value((remote['is_active'] as bool?) ?? true),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'timetable_bell_schedules':
        final local = await (_db.select(_db.timetableBellSchedules)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'label': local.label,
                'start_time': local.startTime,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.timetableBellSchedules).insertOnConflictUpdate(
              TimetableBellSchedulesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicYearId: remote['academic_year_id'] as String,
                periodNumber: (remote['period_number'] as num).toInt(),
                label: (remote['label_ar'] as String?) ??
                    (remote['label_en'] as String?) ??
                    'الحصة',
                startTime: remote['start_time'] as String,
                endTime: remote['end_time'] as String,
                isBreak: Value((remote['is_break'] as bool?) ?? false),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'timetable_slots':
        final local = await (_db.select(_db.timetableSlots)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'day_of_week': local.dayOfWeek,
                'period_number': local.periodNumber,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.timetableSlots).insertOnConflictUpdate(
              TimetableSlotsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicYearId: remote['academic_year_id'] as String,
                termId: Value(remote['term_id'] as String?),
                academicUnitId: remote['academic_unit_id'] as String,
                subjectId: remote['subject_id'] as String,
                teacherId: remote['teacher_id'] as String,
                dayOfWeek: (remote['day_of_week'] as num).toInt(),
                periodNumber: (remote['period_number'] as num).toInt(),
                startTime: remote['start_time'] as String,
                endTime: remote['end_time'] as String,
                roomName: Value(remote['room_name'] as String?),
                isActive: Value((remote['is_active'] as bool?) ?? true),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'students':
        final local =
            await (_db.select(_db.students)..where((t) => t.id.equals(id))).getSingleOrNull();
        if (local != null && local.syncStatus == SyncStateValues.pending) {
          final localWins = !remoteUpdated.isAfter(local.updatedAt.toUtc());
          await _logConflict(
            entityType: 'students',
            entityId: id,
            localSnapshot: {'full_name': local.fullName, 'updated_at': local.updatedAt.toIso8601String()},
            remoteSnapshot: remote,
            resolution: localWins ? 'LOCAL_WON' : 'REMOTE_WON',
          );
          if (localWins) return true;
          await _discardOutboxEntry('students', id);
        }
        await _db.into(_db.students).insertOnConflictUpdate(
              StudentsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicUnitId: Value(remote['academic_unit_id'] as String?),
                academicNumber: remote['academic_number'] as String,
                fullName: remote['full_name'] as String,
                classSection: Value(remote['class_section'] as String?),
                guardianPhone: Value(remote['guardian_phone'] as String?),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'attendance_sessions':
        final local = await (_db.select(_db.attendanceSessions)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'approval_status': local.approvalStatus,
                'attendance_date': local.attendanceDateIso,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.attendanceSessions).insertOnConflictUpdate(
              AttendanceSessionsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicYearId: remote['academic_year_id'] as String,
                academicUnitId: remote['academic_unit_id'] as String,
                attendanceMode: Value((remote['attendance_mode'] as String?) ?? 'daily'),
                timetableSlotId: Value(remote['timetable_slot_id'] as String?),
                subjectId: Value(remote['subject_id'] as String?),
                teacherId: Value(remote['teacher_id'] as String?),
                attendanceDateIso: remote['attendance_date'] as String,
                approvalStatus: Value((remote['approval_status'] as String?) ?? 'draft'),
                recordedBy: remote['recorded_by'] as String,
                approvedBy: Value(remote['approved_by'] as String?),
                approvedAt: Value(
                  remote['approved_at'] == null
                      ? null
                      : DateTime.parse(remote['approved_at'] as String).toUtc(),
                ),
                notes: Value(remote['notes'] as String?),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'daily_attendance':
      case 'lesson_attendance':
        final mode = table == 'daily_attendance' ? 'daily' : 'lesson';
        final local = await (_db.select(_db.attendanceEntries)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'student_id': local.studentId,
                'status': local.status,
                'approval_status': local.approvalStatus,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.attendanceEntries).insertOnConflictUpdate(
              AttendanceEntriesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                sessionId: remote['session_id'] as String,
                attendanceMode: Value(mode),
                timetableSlotId: Value(remote['timetable_slot_id'] as String?),
                studentId: remote['student_id'] as String,
                academicUnitId: remote['academic_unit_id'] as String,
                attendanceDateIso: remote['attendance_date'] as String,
                status: Value((remote['status'] as String?) ?? 'present'),
                inheritedFromDaily: Value((remote['inherited_from_daily'] as bool?) ?? false),
                reason: Value(
                  mode == 'daily'
                      ? remote['reason'] as String?
                      : remote['override_reason'] as String?,
                ),
                recordedBy: remote['recorded_by'] as String,
                approvalStatus: Value((remote['approval_status'] as String?) ?? 'draft'),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'homework_assignments':
        final local = await (_db.select(_db.homeworkAssignments)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'title': local.title,
                'is_published': local.isPublished,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        final questionsJson = remote['questions_json'] is String
            ? remote['questions_json'] as String
            : jsonEncode(remote['questions_json'] ?? const <dynamic>[]);
        await _db.into(_db.homeworkAssignments).insertOnConflictUpdate(
              HomeworkAssignmentsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicYearId: remote['academic_year_id'] as String,
                termId: Value(remote['term_id'] as String?),
                academicUnitId: remote['academic_unit_id'] as String,
                subjectId: remote['subject_id'] as String,
                teacherId: remote['teacher_id'] as String,
                title: remote['title'] as String,
                description: Value(remote['description'] as String?),
                homeworkType: Value((remote['homework_type'] as String?) ?? 'electronic'),
                questionsJson: Value(questionsJson),
                maxScore: Value((remote['max_score'] as num?)?.toDouble() ?? 10.0),
                dueAt: Value(
                  remote['due_at'] == null
                      ? null
                      : DateTime.parse(remote['due_at'] as String).toUtc(),
                ),
                allowLateSubmission: Value((remote['allow_late_submission'] as bool?) ?? true),
                requireGradeApproval: Value((remote['require_grade_approval'] as bool?) ?? true),
                isPublished: Value((remote['is_published'] as bool?) ?? true),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'homework_submissions':
        final local = await (_db.select(_db.homeworkSubmissions)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'completion_status': local.completionStatus,
                'grading_status': local.gradingStatus,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        final answersJson = remote['answers_json'] is String
            ? remote['answers_json'] as String
            : jsonEncode(remote['answers_json'] ?? const <String, dynamic>{});
        await _db.into(_db.homeworkSubmissions).insertOnConflictUpdate(
              HomeworkSubmissionsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                homeworkId: remote['homework_id'] as String,
                studentId: remote['student_id'] as String,
                completionStatus: Value((remote['completion_status'] as String?) ?? 'not_started'),
                gradingStatus: Value((remote['grading_status'] as String?) ?? 'pending_review'),
                answersJson: Value(answersJson),
                attachmentPath: Value(remote['attachment_storage_path'] as String?),
                submittedAt: Value(
                  remote['submitted_at'] == null
                      ? null
                      : DateTime.parse(remote['submitted_at'] as String).toUtc(),
                ),
                awardedScore: Value((remote['awarded_score'] as num?)?.toDouble()),
                autoGradedScore: Value((remote['auto_graded_score'] as num?)?.toDouble()),
                teacherFeedback: Value(remote['teacher_feedback'] as String?),
                gradedBy: Value(remote['graded_by'] as String?),
                gradedAt: Value(
                  remote['graded_at'] == null
                      ? null
                      : DateTime.parse(remote['graded_at'] as String).toUtc(),
                ),
                approvedBy: Value(remote['approved_by'] as String?),
                approvedAt: Value(
                  remote['approved_at'] == null
                      ? null
                      : DateTime.parse(remote['approved_at'] as String).toUtc(),
                ),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'student_notes':
        final local = await (_db.select(_db.studentNotes)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'title': local.title,
                'privacy_level': local.privacyLevel,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.studentNotes).insertOnConflictUpdate(
              StudentNotesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                studentId: remote['student_id'] as String,
                authorUserId: remote['author_user_id'] as String,
                noteType: Value((remote['note_type'] as String?) ?? 'educational'),
                privacyLevel: Value((remote['privacy_level'] as String?) ?? 'staff_only'),
                title: remote['title'] as String,
                body: remote['body'] as String,
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'announcements':
        final local = await (_db.select(_db.announcements)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'title': local.title,
                'is_published': local.isPublished,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.announcements).insertOnConflictUpdate(
              AnnouncementsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                targetAcademicUnitId: Value(remote['target_academic_unit_id'] as String?),
                audience: Value((remote['audience'] as String?) ?? 'all'),
                title: remote['title'] as String,
                body: remote['body'] as String,
                isPublished: Value((remote['is_published'] as bool?) ?? false),
                publishedAt: remote['published_at'] == null
                    ? remoteUpdated
                    : DateTime.parse(remote['published_at'] as String).toUtc(),
                createdBy: Value(remote['created_by'] as String?),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'fee_categories':
        final local = await (_db.select(_db.feeCategories)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'name': local.name,
                'default_amount': local.defaultAmount,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.feeCategories).insertOnConflictUpdate(
              FeeCategoriesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                name: (remote['name_ar'] as String?) ?? (remote['name'] as String? ?? ''),
                defaultAmount: Value((remote['default_amount'] as num?)?.toDouble() ?? 0),
                currencyCode: Value((remote['currency_code'] as String?) ?? 'YER'),
                isActive: Value((remote['is_active'] as bool?) ?? true),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'student_fee_accounts':
        final local = await (_db.select(_db.studentFeeAccounts)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'student_id': local.studentId,
                'balance_due': local.balanceDue,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.studentFeeAccounts).insertOnConflictUpdate(
              StudentFeeAccountsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                studentId: remote['student_id'] as String,
                academicYearId: remote['academic_year_id'] as String,
                currencyCode: Value((remote['currency_code'] as String?) ?? 'YER'),
                totalCharged: Value((remote['total_charged'] as num?)?.toDouble() ?? 0),
                totalDiscounts: Value((remote['total_discounts'] as num?)?.toDouble() ?? 0),
                totalPaid: Value((remote['total_paid'] as num?)?.toDouble() ?? 0),
                balanceDue: Value((remote['balance_due'] as num?)?.toDouble() ?? 0),
                accountStatus: Value((remote['account_status'] as String?) ?? 'clear'),
                isExempted: Value((remote['is_exempted'] as bool?) ?? false),
                exemptionReason: Value(remote['exemption_reason'] as String?),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'student_fee_charges':
        final local = await (_db.select(_db.studentFeeCharges)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'student_id': local.studentId,
                'amount': local.amount,
                'discount_amount': local.discountAmount,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        final accountId = remote['account_id'] as String;
        final account = await (_db.select(_db.studentFeeAccounts)
              ..where((t) => t.id.equals(accountId)))
            .getSingleOrNull();
        if (account == null) {
          throw StateError(
            'SYNC_PARENT_MISSING: student_fee_charges/$id depends on student_fee_accounts/$accountId.',
          );
        }
        await _db.into(_db.studentFeeCharges).insertOnConflictUpdate(
              StudentFeeChargesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                studentId: remote['student_id'] as String,
                academicYearId: account.academicYearId,
                categoryId: Value(remote['fee_category_id'] as String?),
                amount: ((remote['gross_amount'] as num?) ?? (remote['net_amount'] as num)).toDouble(),
                discountAmount: Value(((remote['discount_amount'] as num?) ?? 0).toDouble()),
                dueDateIso: Value(remote['due_date'] as String?),
                notes: Value(remote['description'] as String?),
                idempotencyKey: (remote['idempotency_key'] as String?) ?? id,
                targetScope: Value((remote['target_scope'] as String?) ?? 'student'),
                targetAcademicUnitId: Value(remote['target_academic_unit_id'] as String?),
                createdBy: Value(remote['created_by'] as String?),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'student_fee_payments':
        final local = await (_db.select(_db.studentFeePayments)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null &&
            await _resolvePendingLocalConflict(
              entityType: table,
              entityId: id,
              localSyncStatus: local.syncStatus,
              localUpdatedAt: local.updatedAt,
              remoteUpdatedAt: remoteUpdated,
              localSnapshot: {
                'payment_status': local.paymentStatus,
                'amount': local.amount,
                'updated_at': local.updatedAt.toIso8601String(),
              },
              remoteSnapshot: remote,
            )) {
          return true;
        }
        await _db.into(_db.studentFeePayments).insertOnConflictUpdate(
              StudentFeePaymentsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                accountId: remote['account_id'] as String,
                studentId: remote['student_id'] as String,
                amount: (remote['amount'] as num).toDouble(),
                currencyCode: Value((remote['currency_code'] as String?) ?? 'YER'),
                paymentMethod: Value((remote['payment_method'] as String?) ?? 'cash'),
                paymentStatus: Value((remote['payment_status'] as String?) ?? 'submitted'),
                receiptNumber: Value(remote['receipt_number'] as String?),
                bankName: Value(remote['bank_name'] as String?),
                transferReference: Value(remote['transfer_reference'] as String?),
                recordedBy: remote['recorded_by'] as String,
                verifiedBy: Value(remote['verified_by'] as String?),
                verifiedAt: Value(
                  remote['verified_at'] == null
                      ? null
                      : DateTime.parse(remote['verified_at'] as String).toUtc(),
                ),
                rejectionReason: Value(remote['rejection_reason'] as String?),
                idempotencyKey: Value(remote['idempotency_key'] as String?),
                notes: Value(remote['notes'] as String?),
                paidAt: DateTime.parse(remote['paid_at'] as String).toUtc(),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'question_bank':
        final local = await (_db.select(_db.questionBankItems)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (local != null && local.syncStatus == SyncStateValues.pending) {
          final localWins = !remoteUpdated.isAfter(local.updatedAt.toUtc());
          await _logConflict(
            entityType: 'question_bank',
            entityId: id,
            localSnapshot: {
              'question_text': local.questionText,
              'correct_option': local.correctOption,
              'updated_at': local.updatedAt.toIso8601String(),
            },
            remoteSnapshot: remote,
            resolution: localWins ? 'LOCAL_WON' : 'REMOTE_WON',
          );
          if (localWins) return true;
          await _discardOutboxEntry('question_bank', id);
        }
        final optsJson = remote['options'] is String
            ? remote['options'] as String
            : jsonEncode(remote['options'] ?? const <dynamic>[]);
        await _db.into(_db.questionBankItems).insertOnConflictUpdate(
              QuestionBankItemsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                createdBy: Value(remote['created_by'] as String?),
                subjectName: remote['subject_name'] as String,
                topic: Value(remote['topic'] as String?),
                questionText: remote['question_text'] as String,
                questionType: Value((remote['question_type'] as String?) ?? 'MCQ'),
                optionsJson: Value(optsJson),
                correctOption: remote['correct_option'] as String,
                marks: Value((remote['marks'] as num?)?.toDouble() ?? 1.0),
                difficulty: Value((remote['difficulty'] as String?) ?? 'medium'),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'exams':
        final local =
            await (_db.select(_db.exams)..where((t) => t.id.equals(id))).getSingleOrNull();
        if (local != null && local.syncStatus == SyncStateValues.pending) {
          final localWins = !remoteUpdated.isAfter(local.updatedAt.toUtc());
          await _logConflict(
            entityType: 'exams',
            entityId: id,
            localSnapshot: {'title': local.title, 'updated_at': local.updatedAt.toIso8601String()},
            remoteSnapshot: remote,
            resolution: localWins ? 'LOCAL_WON' : 'REMOTE_WON',
          );
          if (localWins) return true;
          await _discardOutboxEntry('exams', id);
        }
        final akJson = remote['answer_key'] is String
            ? remote['answer_key'] as String
            : jsonEncode(remote['answer_key']);
        final specJson = remote['sheet_template_spec'] is String
            ? remote['sheet_template_spec'] as String
            : jsonEncode(remote['sheet_template_spec'] ?? const {'spec_version': 'SEAS_A4_OMR_V3.0'});
        await _db.into(_db.exams).insertOnConflictUpdate(
              ExamsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicUnitId: Value(remote['academic_unit_id'] as String?),
                createdBy: Value(remote['created_by'] as String?),
                title: remote['title'] as String,
                subjectName: remote['subject_name'] as String,
                examDateIso: remote['exam_date'] as String,
                questionCount: (remote['question_count'] as num).toInt(),
                totalMarks: Value((remote['total_marks'] as num?)?.toDouble() ?? 100.0),
                answerKeyJson: akJson,
                sheetTemplateSpecJson: Value(specJson),
                status: Value((remote['status'] as String?) ?? 'published'),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'submissions':
        final local =
            await (_db.select(_db.submissions)..where((t) => t.id.equals(id))).getSingleOrNull();
        final remoteOverride = (remote['is_manual_override'] as bool?) ?? false;
        if (local != null && local.syncStatus == SyncStateValues.pending) {
          // Protect an explicit local teacher manual override against a non-override remote scan
          final localWins = (local.isManualOverride && !remoteOverride) ||
              !remoteUpdated.isAfter(local.updatedAt.toUtc());
          await _logConflict(
            entityType: 'submissions',
            entityId: id,
            localSnapshot: {
              'final_score': local.finalScore,
              'is_manual_override': local.isManualOverride,
              'updated_at': local.updatedAt.toIso8601String(),
            },
            remoteSnapshot: remote,
            resolution: localWins ? 'LOCAL_WON' : 'REMOTE_WON',
          );
          if (localWins) return true;
          await _discardOutboxEntry('submissions', id);
        }
        final readAnsJson = remote['read_answers'] is String
            ? remote['read_answers'] as String
            : jsonEncode(remote['read_answers'] ?? const <dynamic>[]);
        await _db.into(_db.submissions).insertOnConflictUpdate(
              SubmissionsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                examId: remote['exam_id'] as String,
                studentId: remote['student_id'] as String,
                gradedBy: Value(remote['graded_by'] as String?),
                versionCode: Value((remote['version_code'] as String?) ?? 'A'),
                qrPayload: Value(remote['qr_payload'] as String?),
                readAnswersJson: readAnsJson,
                finalScore: Value((remote['final_score'] as num?)?.toDouble() ?? 0.0),
                totalMarks: Value((remote['total_marks'] as num?)?.toDouble() ?? 0.0),
                correctCount: Value((remote['correct_count'] as num?)?.toInt() ?? 0),
                wrongCount: Value((remote['wrong_count'] as num?)?.toInt() ?? 0),
                blankCount: Value((remote['blank_count'] as num?)?.toInt() ?? 0),
                doubleMarkCount: Value((remote['double_mark_count'] as num?)?.toInt() ?? 0),
                requiresReview: Value((remote['requires_review'] as bool?) ?? false),
                isManualOverride: Value(remoteOverride),
                remoteSheetImagePath: Value(remote['sheet_image_path'] as String?),
                devicePlatform: Value(remote['device_platform'] as String?),
                scannedAt: DateTime.parse(remote['scanned_at'] as String).toUtc(),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;
    }
    return false;
  }

  /// Resolves one pending local mutation against an incoming server row.
  /// Returns true when the local record is newer and must remain untouched.
  Future<bool> _resolvePendingLocalConflict({
    required String entityType,
    required String entityId,
    required String localSyncStatus,
    required DateTime localUpdatedAt,
    required DateTime remoteUpdatedAt,
    required Map<String, dynamic> localSnapshot,
    required Map<String, dynamic> remoteSnapshot,
  }) async {
    if (localSyncStatus != SyncStateValues.pending) return false;
    final localWins = !remoteUpdatedAt.isAfter(localUpdatedAt.toUtc());
    await _logConflict(
      entityType: entityType,
      entityId: entityId,
      localSnapshot: localSnapshot,
      remoteSnapshot: remoteSnapshot,
      resolution: localWins ? 'LOCAL_WON' : 'REMOTE_WON',
    );
    if (!localWins) await _discardOutboxEntry(entityType, entityId);
    return localWins;
  }

  /// Removes only the superseded local mutation after the remote row wins a conflict.
  /// Kept in the same transaction as the remote merge so stale payloads cannot be
  /// uploaded on the next sync cycle.
  Future<void> _discardOutboxEntry(String entityType, String entityId) async {
    await (_db.delete(_db.syncOutboxEntries)
          ..where((t) => t.entityType.equals(entityType) & t.entityId.equals(entityId)))
        .go();
  }

  Future<void> _logConflict({
    required String entityType,
    required String entityId,
    required Map<String, dynamic> localSnapshot,
    required Map<String, dynamic> remoteSnapshot,
    required String resolution,
  }) async {
    await _db.into(_db.syncConflictsLog).insert(
          SyncConflictsLogCompanion.insert(
            id: _uuid.v4(),
            entityType: entityType,
            entityId: entityId,
            localPayloadJson: jsonEncode(localSnapshot),
            remotePayloadJson: jsonEncode(remoteSnapshot),
            resolution: resolution,
            occurredAtUtc: DateTime.now().toUtc(),
          ),
        );
  }
}
