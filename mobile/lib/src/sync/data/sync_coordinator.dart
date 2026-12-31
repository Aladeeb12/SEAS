import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../database/app_database.dart';
import '../../database/tables/core_tables.dart';
import '../../features/auth/domain/entities/auth_session.dart';
import '../domain/sync_models.dart';
import 'supabase_rest_gateway.dart';

/// Bidirectional Offline-First Sync Coordinator (Tenant-Scoped Outbox Push ->
/// Server-Authoritative Command Replay -> Media Upload -> Paginated Watermark Pull).
///
/// Enforces:
/// - Strict per-institution outbox & cursor isolation (safe multi-institution switching).
/// - Parent FK dependency ordering + row-level failure isolation (1 bad row never blocks 49 valid rows).
/// - Error classification (`transient` with exponential backoff vs `permanent` dead-lettering).
/// - Server confirmation required before finalizing sensitive queued commands (`fn:*`).
/// - Paginated incremental pull across ALL shared institutional tables with LWW + override protection.
class SyncCoordinator {
  static const Uuid _uuid = Uuid();
  static const int maxTransientRetries = 8;
  static const int pullPageSize = 200;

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
    'result_access_policies',
    'student_result_holds',
    'whatsapp_institution_configs',
    'question_groups',
    'question_bank',
    'exams',
    'submissions',
    'grading_schemes',
    'student_subject_grades',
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
    'result_access_policies',
    'student_result_holds',
    'whatsapp_institution_configs',
    'question_groups',
    'question_bank',
    'exams',
    'exam_versions',
    'submissions',
    'grading_schemes',
    'student_subject_grades',
    'attendance_sessions',
    'daily_attendance',
    'lesson_attendance',
    'homework_assignments',
    'homework_submissions',
    'student_notes',
    'announcements',
    'notifications',
  ];

  final AppDatabase _db;
  final SupabaseRestGateway _gateway;
  final Future<Uint8List?> Function(String localPath) _fileReader;
  final DateTime Function() _clock;

  bool _isRunning = false;

  SyncCoordinator({
    required AppDatabase db,
    required SupabaseRestGateway gateway,
    Future<Uint8List?> Function(String localPath)? fileReader,
    DateTime Function()? clock,
  })  : _db = db,
        _gateway = gateway,
        _fileReader = fileReader ?? _defaultReadFile,
        _clock = clock ?? (() => DateTime.now().toUtc());

  static Future<Uint8List?> _defaultReadFile(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  Future<SyncRunReport> syncAll(
    AuthSession session, {
    bool respectBackoff = false,
  }) async {
    if (!session.hasCloudToken) {
      return SyncRunReport(
        pushedOutboxCount: 0,
        uploadedMediaCount: 0,
        pulledRemoteCount: 0,
        conflictsResolvedCount: 0,
        failedCount: 0,
        completedAtUtc: _clock(),
        errorMessage: 'الجهاز يعمل في الوضع المحلي أوفلاين (سجّل الدخول بحسابك السحابي لتفعيل المزامنة السحابية).',
      );
    }

    if (_isRunning) {
      return SyncRunReport(
        pushedOutboxCount: 0,
        uploadedMediaCount: 0,
        pulledRemoteCount: 0,
        conflictsResolvedCount: 0,
        failedCount: 0,
        completedAtUtc: _clock(),
      );
    }

    _isRunning = true;
    var pushed = 0;
    var uploadedMedia = 0;
    var pulled = 0;
    var conflicts = 0;
    var failed = 0;
    var deadLettered = 0;
    var skippedOtherTenant = 0;
    String? fatalError;

    try {
      final token = session.accessToken!;
      final activeInstId = session.institutionId;
      final nowUtc = _clock();

      _gateway.backend.auth.setSessionContext(
        sessionKey: session.sessionKey,
        activeInstitutionId: activeInstId.isEmpty ? null : activeInstId,
      );

      // Count outbox rows belonging to OTHER institutions (NEVER pushed under this session!)
      final allPending = await (_db.select(_db.syncOutboxEntries)
            ..where((t) => t.status.equals('pending')))
          .get();
      for (final row in allPending) {
        final owner = _resolveOutboxOwnerInstitution(row);
        if (owner != null && owner != activeInstId) {
          skippedOtherTenant++;
        }
      }

      // ---------------------------------------------------------------------
      // Stage 1: Tenant-Scoped Outbox Push in Strict FK Dependency Order
      // ---------------------------------------------------------------------
      for (final entityType in _pushOrder) {
        final eligible = await _loadEligibleOutbox(
          institutionId: activeInstId,
          nowUtc: nowUtc,
          respectBackoff: respectBackoff,
          predicate: (t) => t.entityType.equals(entityType),
        );
        if (eligible.isEmpty) continue;

        final batch = eligible.take(50).toList();
        final outcome = await _pushBatchWithIsolation(entityType, batch, token, nowUtc);
        pushed += outcome.pushed;
        failed += outcome.failed;
        deadLettered += outcome.dead;
      }

      // ---------------------------------------------------------------------
      // Stage 1b: Replay Queued Server-Authoritative Commands (`fn:*`)
      // ---------------------------------------------------------------------
      final cmdEntries = await _loadEligibleOutbox(
        institutionId: activeInstId,
        nowUtc: nowUtc,
        respectBackoff: respectBackoff,
        predicate: (t) => t.entityType.like('fn:%'),
      );
      for (final cmd in cmdEntries) {
        final fnName = cmd.entityType.substring(3);
        final body = jsonDecode(cmd.payloadJson) as Map<String, dynamic>;
        try {
          final resp = await _gateway.backend.workflows.invokeWorkflow(
            workflowName: fnName,
            payload: body,
            accessToken: token,
          );
          await _confirmQueuedCommand(cmd, fnName, body, resp, nowUtc);
          pushed++;
        } catch (e) {
          if (_isDuplicateOrAlreadyApplied(e)) {
            await _confirmQueuedCommand(cmd, fnName, body, const <String, dynamic>{}, nowUtc);
            pushed++;
          } else {
            final isDead = await _recordEntryFailure(cmd, e, nowUtc);
            if (isDead) {
              deadLettered++;
            } else {
              failed++;
            }
          }
        }
      }

      // ---------------------------------------------------------------------
      // Stage 2: Tenant-Scoped Audit JPEG Upload (`media_upload_queue`)
      // ---------------------------------------------------------------------
      final pendingMedia = await (_db.select(_db.mediaUploadQueue)
            ..where((t) => t.uploadStatus.equals('pending') | t.uploadStatus.equals('failed'))
            ..limit(20))
          .get();

      for (final media in pendingMedia) {
        // Strict tenant guard: only upload media under `<activeInstitutionId>/...`
        if (activeInstId.isNotEmpty && !media.remoteStoragePath.startsWith('$activeInstId/')) {
          continue;
        }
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
              updatedAt: Value(_clock()),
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
      // Stage 3: Paginated Tenant-Scoped Incremental Watermark Pull
      // ---------------------------------------------------------------------
      for (final table in _pullTables) {
        // Strict tenant-scoped watermark cursor ONLY (never leak Institution A's timestamp into B!)
        var cursor = await _db.getSyncCursorForInstitution(activeInstId, table);

        for (var page = 0; page < 25; page++) {
          List<Map<String, dynamic>> remoteRows;
          try {
            remoteRows = await _gateway.pullSince(
              table: table,
              institutionId: activeInstId,
              sinceUtc: cursor,
              accessToken: token,
              limit: pullPageSize,
            );
          } catch (e) {
            // RLS-restricted or unavailable table for this role: skip gracefully without aborting pull
            if (_isRlsOrMissingTableError(e)) break;
            rethrow;
          }
          if (remoteRows.isEmpty) break;

          var maxWatermark = cursor;
          await _db.transaction<void>(() async {
            for (final row in remoteRows) {
              final rawTs = (row['updated_at'] ?? row['created_at']) as String?;
              if (rawTs != null) {
                final rowTs = DateTime.parse(rawTs).toUtc();
                if (rowTs.isAfter(maxWatermark)) maxWatermark = rowTs;
              }
              final hadConflict = await _mergePulledRow(table, row);
              if (hadConflict) conflicts++;
              pulled++;
            }
          });
          await _db.setSyncCursorForInstitution(activeInstId, table, maxWatermark);
          if (remoteRows.length < pullPageSize || !maxWatermark.isAfter(cursor)) {
            break;
          }
          cursor = maxWatermark;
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
      deadLetterCount: deadLettered,
      skippedOtherTenantCount: skippedOtherTenant,
      completedAtUtc: _clock(),
      errorMessage: fatalError,
    );
  }

  String? _resolveOutboxOwnerInstitution(SyncOutboxRow row) {
    if (row.institutionId != null && row.institutionId!.isNotEmpty) {
      return row.institutionId;
    }
    try {
      final decoded = jsonDecode(row.payloadJson);
      if (decoded is Map<String, dynamic>) {
        if (row.entityType == 'institutions') return decoded['id'] as String?;
        return decoded['institution_id'] as String?;
      }
    } catch (_) {}
    return null;
  }

  Future<List<SyncOutboxRow>> _loadEligibleOutbox({
    required String institutionId,
    required DateTime nowUtc,
    required bool respectBackoff,
    required Expression<bool> Function($SyncOutboxEntriesTable t) predicate,
  }) async {
    final rows = await (_db.select(_db.syncOutboxEntries)
          ..where((t) => predicate(t) & t.status.equals('pending'))
          ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
        .get();

    final result = <SyncOutboxRow>[];
    for (final r in rows) {
      final owner = _resolveOutboxOwnerInstitution(r);
      if (owner != null && owner != institutionId) continue;
      if (respectBackoff && r.nextRetryAt != null && r.nextRetryAt!.toUtc().isAfter(nowUtc)) {
        continue;
      }
      result.add(r);
    }
    return result;
  }

  Future<({int pushed, int failed, int dead})> _pushBatchWithIsolation(
    String entityType,
    List<SyncOutboxRow> entries,
    String token,
    DateTime nowUtc,
  ) async {
    final payloads = entries
        .map((e) => jsonDecode(e.payloadJson) as Map<String, dynamic>)
        .toList();

    try {
      await _gateway.upsertBatch(
        table: entityType,
        rows: payloads,
        accessToken: token,
      );
      await _completePushedEntries(entityType, entries);
      return (pushed: entries.length, failed: 0, dead: 0);
    } catch (batchErr) {
      if (entries.length == 1) {
        if (_isDuplicateOrAlreadyApplied(batchErr)) {
          await _completePushedEntries(entityType, entries);
          return (pushed: 1, failed: 0, dead: 0);
        }
        final isDead = await _recordEntryFailure(entries.single, batchErr, nowUtc);
        return (pushed: 0, failed: isDead ? 0 : 1, dead: isDead ? 1 : 0);
      }

      // Row-level isolation: fall back to pushing each row individually so 1 bad row
      // NEVER blocks the remaining valid rows in the same batch!
      var ok = 0;
      var fail = 0;
      var dead = 0;
      for (var i = 0; i < entries.length; i++) {
        final entry = entries[i];
        try {
          await _gateway.upsertBatch(
            table: entityType,
            rows: <Map<String, dynamic>>[payloads[i]],
            accessToken: token,
          );
          await _completePushedEntries(entityType, <SyncOutboxRow>[entry]);
          ok++;
        } catch (rowErr) {
          if (_isDuplicateOrAlreadyApplied(rowErr)) {
            await _completePushedEntries(entityType, <SyncOutboxRow>[entry]);
            ok++;
          } else {
            final isDead = await _recordEntryFailure(entry, rowErr, nowUtc);
            if (isDead) {
              dead++;
            } else {
              fail++;
            }
          }
        }
      }
      return (pushed: ok, failed: fail, dead: dead);
    }
  }

  Future<void> _completePushedEntries(String entityType, List<SyncOutboxRow> entries) async {
    await _db.transaction<void>(() async {
      for (final entry in entries) {
        final latestOutbox = await (_db.select(_db.syncOutboxEntries)
              ..where((t) => t.id.equals(entry.id)))
            .getSingleOrNull();
        if (latestOutbox != null && latestOutbox.updatedAt == entry.updatedAt) {
          await (_db.delete(_db.syncOutboxEntries)..where((t) => t.id.equals(entry.id))).go();
          await _markEntitySynced(entityType, entry.entityId, entry.updatedAt);
        }
      }
    });
  }

  bool _isPermanentError(Object err) {
    final msg = err.toString().toLowerCase();
    if (err is SocketException || err is TimeoutException || err is HandshakeException) {
      return false;
    }
    // Note: HTTP 401 (expired JWT) is intentionally transient so token refresh can retry!
    return msg.contains('[400]') ||
        msg.contains('[403]') ||
        msg.contains('[404]') ||
        msg.contains('[422]') ||
        msg.contains('forbidden') ||
        msg.contains('permission') ||
        msg.contains('row-level security') ||
        msg.contains('42501') ||
        msg.contains('pgrst204') ||
        msg.contains('tenant_mismatch') ||
        msg.contains('maker_checker_violation') ||
        msg.contains('check_violation');
  }

  bool _isDuplicateOrAlreadyApplied(Object err) {
    final msg = err.toString().toLowerCase();
    return msg.contains('[409]') ||
        msg.contains('23505') ||
        msg.contains('duplicate key') ||
        msg.contains('already_reversed') ||
        msg.contains('already reversed');
  }

  bool _isRlsOrMissingTableError(Object err) {
    final msg = err.toString().toLowerCase();
    return msg.contains('[401]') ||
        msg.contains('[403]') ||
        msg.contains('[404]') ||
        msg.contains('pgrst205');
  }

  /// Records failure with classification + exponential backoff or dead-letter transition.
  /// Returns `true` if moved to `dead` status (data preserved for human review).
  Future<bool> _recordEntryFailure(SyncOutboxRow entry, Object err, DateTime nowUtc) async {
    final nextRetries = entry.retryCount + 1;
    final permanent = _isPermanentError(err);
    final isDead = permanent || nextRetries >= maxTransientRetries;
    final backoffSeconds = min(3600, 5 * (1 << min(nextRetries - 1, 10)));

    await (_db.update(_db.syncOutboxEntries)..where((t) => t.id.equals(entry.id))).write(
      SyncOutboxEntriesCompanion(
        retryCount: Value(nextRetries),
        lastError: Value(err.toString()),
        status: Value(isDead ? 'dead' : 'pending'),
        errorClass: Value(permanent ? 'permanent' : 'transient'),
        nextRetryAt: Value(isDead ? null : nowUtc.add(Duration(seconds: backoffSeconds))),
      ),
    );
    return isDead;
  }

  /// Finalizes local Drift state ONLY AFTER the backend confirms a queued server command.
  Future<void> _confirmQueuedCommand(
    SyncOutboxRow cmd,
    String functionName,
    Map<String, dynamic> body,
    Map<String, dynamic> resp,
    DateTime nowUtc,
  ) async {
    await _db.transaction<void>(() async {
      await (_db.delete(_db.syncOutboxEntries)..where((t) => t.id.equals(cmd.id))).go();

      switch (functionName) {
        case 'exam-create-version':
          final localId = body['local_snapshot_id'] as String?;
          final serverId = resp['exam_version_id']?.toString();
          if (localId != null) {
            await (_db.update(_db.examVersionSnapshots)..where((t) => t.id.equals(localId))).write(
              ExamVersionSnapshotsCompanion(
                id: serverId != null && serverId.isNotEmpty ? Value(serverId) : const Value.absent(),
                isLocked: const Value(true),
                serverConfirmed: const Value(true),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
          }

        case 'results-approve-and-publish':
          final action = body['action'] as String?;
          if (action == 'approve_sheet') {
            final sheetId = body['sheet_id'] as String?;
            if (sheetId != null) {
              await (_db.update(_db.submissions)..where((t) => t.id.equals(sheetId))).write(
                SubmissionsCompanion(
                  approvalStatus: const Value('approved'),
                  updatedAt: Value(nowUtc),
                  syncStatus: const Value(SyncStateValues.synced),
                ),
              );
            }
          } else if (action == 'publish_exam') {
            final examId = body['exam_id'] as String?;
            if (examId != null) {
              await (_db.update(_db.exams)..where((t) => t.id.equals(examId))).write(
                ExamsCompanion(
                  status: const Value('published'),
                  updatedAt: Value(nowUtc),
                  syncStatus: const Value(SyncStateValues.synced),
                ),
              );
            }
          }

        case 'tuition-reverse-payment':
          final paymentId = body['payment_id'] as String?;
          if (paymentId != null) {
            final pay = await (_db.select(_db.studentFeePayments)
                  ..where((p) => p.id.equals(paymentId)))
                .getSingleOrNull();
            if (pay != null) {
              await (_db.update(_db.studentFeePayments)..where((p) => p.id.equals(paymentId))).write(
                StudentFeePaymentsCompanion(
                  paymentStatus: const Value('reversed'),
                  updatedAt: Value(nowUtc),
                  syncStatus: const Value(SyncStateValues.synced),
                ),
              );
              await _recomputeLocalFeeAccount(pay.institutionId, pay.accountId, nowUtc);
            }
          }

        case 'tuition-verify-payment':
          final paymentId = body['payment_id'] as String?;
          final approve = body['approve'] == true;
          if (paymentId != null) {
            final pay = await (_db.select(_db.studentFeePayments)
                  ..where((p) => p.id.equals(paymentId)))
                .getSingleOrNull();
            if (pay != null) {
              final resObj = resp['result'];
              final receipt = resObj is Map<String, dynamic> ? resObj['receipt_number']?.toString() : null;
              await (_db.update(_db.studentFeePayments)..where((p) => p.id.equals(paymentId))).write(
                StudentFeePaymentsCompanion(
                  paymentStatus: Value(approve ? 'verified' : 'rejected'),
                  receiptNumber: receipt != null ? Value(receipt) : const Value.absent(),
                  verifiedAt: Value(nowUtc),
                  updatedAt: Value(nowUtc),
                  syncStatus: const Value(SyncStateValues.synced),
                ),
              );
              if (approve) {
                await _recomputeLocalFeeAccount(pay.institutionId, pay.accountId, nowUtc);
              }
            }
          }

        case 'attendance-approve':
          final sessionId = body['session_id'] as String?;
          if (sessionId != null) {
            await (_db.update(_db.attendanceSessions)..where((t) => t.id.equals(sessionId))).write(
              AttendanceSessionsCompanion(
                approvalStatus: const Value('approved'),
                approvedAt: Value(nowUtc),
                updatedAt: Value(nowUtc),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
            await (_db.update(_db.attendanceEntries)..where((t) => t.sessionId.equals(sessionId))).write(
              AttendanceEntriesCompanion(
                approvalStatus: const Value('approved'),
                updatedAt: Value(nowUtc),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
          }
      }
    });
  }

  Future<void> _recomputeLocalFeeAccount(
    String institutionId,
    String accountId,
    DateTime nowUtc,
  ) async {
    final verified = await (_db.select(_db.studentFeePayments)
          ..where(
            (p) =>
                p.institutionId.equals(institutionId) &
                p.accountId.equals(accountId) &
                p.paymentStatus.equals('verified'),
          ))
        .get();
    final totalPaid = verified.fold<double>(0.0, (sum, p) => sum + p.amount);
    final acct = await (_db.select(_db.studentFeeAccounts)..where((a) => a.id.equals(accountId)))
        .getSingleOrNull();
    if (acct == null) return;
    final rawBal = acct.totalCharged - acct.totalDiscounts - totalPaid;
    final balanceDue = rawBal < 0 ? 0.0 : rawBal;
    final nextStatus = acct.isExempted ? 'exempted' : (balanceDue <= 0 ? 'clear' : 'partial');
    await (_db.update(_db.studentFeeAccounts)..where((a) => a.id.equals(accountId))).write(
      StudentFeeAccountsCompanion(
        totalPaid: Value(totalPaid),
        balanceDue: Value(balanceDue),
        accountStatus: Value(nextStatus),
        updatedAt: Value(nowUtc),
        syncStatus: const Value(SyncStateValues.synced),
      ),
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
      case 'academic_units':
        await (_db.update(_db.academicUnits)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const AcademicUnitsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'subjects':
        await (_db.update(_db.subjects)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const SubjectsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'students':
        await (_db.update(_db.students)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const StudentsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'guardians':
        await (_db.update(_db.guardians)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const GuardiansCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'student_guardians':
        await (_db.update(_db.studentGuardians)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const StudentGuardiansCompanion(syncStatus: Value(SyncStateValues.synced)));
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
      case 'grading_schemes':
        await (_db.update(_db.gradingSchemes)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const GradingSchemesCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'student_subject_grades':
        await (_db.update(_db.studentSubjectGrades)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const StudentSubjectGradesCompanion(syncStatus: Value(SyncStateValues.synced)));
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
      case 'result_access_policies':
        await (_db.update(_db.resultAccessPolicies)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const ResultAccessPoliciesCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'student_result_holds':
        await (_db.update(_db.studentResultHolds)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const StudentResultHoldsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'whatsapp_institution_configs':
        await (_db.update(_db.whatsappConfigs)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const WhatsappConfigsCompanion(syncStatus: Value(SyncStateValues.synced)));
      case 'question_groups':
        await (_db.update(_db.questionGroups)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(const QuestionGroupsCompanion(syncStatus: Value(SyncStateValues.synced)));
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
        await (_db.update(_db.appNotifications)..where((t) => t.id.equals(entityId)))
            .write(const AppNotificationsCompanion(syncStatus: Value(SyncStateValues.synced)));
    }
  }

  DateTime _parseUtc(dynamic raw, DateTime fallback) {
    if (raw is String && raw.isNotEmpty) {
      return DateTime.tryParse(raw)?.toUtc() ?? fallback;
    }
    return fallback;
  }

  /// Merges a pulled remote row using LWW (`updated_at`) + Teacher Manual-Override protection.
  /// Returns `true` if a pending local edit conflicted with the incoming remote row.
  Future<bool> _mergePulledRow(String table, Map<String, dynamic> remote) async {
    final id = remote['id'] as String;
    final now = _clock();
    final remoteCreated = _parseUtc(remote['created_at'], now);
    final remoteUpdated = _parseUtc(remote['updated_at'], remoteCreated);
    final remoteDeleted =
        remote['deleted_at'] != null ? DateTime.tryParse(remote['deleted_at'] as String)?.toUtc() : null;

    switch (table) {
      case 'institutions':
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
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'academic_years':
        await _db.into(_db.academicYears).insertOnConflictUpdate(
              AcademicYearsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                name: remote['name'] as String,
                startDateIso: (remote['start_date'] as String?) ?? '2026-09-01',
                endDateIso: (remote['end_date'] as String?) ?? '2027-06-30',
                isCurrent: Value((remote['is_current'] as bool?) ?? false),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'terms':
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
        return false;

      case 'academic_units':
        await _db.into(_db.academicUnits).insertOnConflictUpdate(
              AcademicUnitsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicYearId: Value(remote['academic_year_id'] as String?),
                parentId: Value(remote['parent_id'] as String?),
                code: Value(remote['code'] as String?),
                name: remote['name'] as String,
                unitLevel: Value((remote['unit_level'] as String?) ?? 'section'),
                displayOrder: Value((remote['display_order'] as num?)?.toInt() ?? 0),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'subjects':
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
        return false;

      case 'teacher_profiles':
        final localTp = await (_db.select(_db.teacherProfiles)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (localTp != null &&
            localTp.syncStatus == SyncStateValues.pending &&
            !remoteUpdated.isAfter(localTp.updatedAt.toUtc())) {
          return true;
        }
        await _db.into(_db.teacherProfiles).insertOnConflictUpdate(
              TeacherProfilesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                userId: Value(remote['user_id'] as String?),
                employeeCode: Value((remote['employee_number'] ?? remote['employee_code']) as String?),
                fullName: remote['full_name'] as String,
                specialization: Value(remote['specialization'] as String?),
                phone: Value(remote['phone'] as String?),
                email: Value(remote['email'] as String?),
                employmentStatus: Value((remote['employment_status'] as String?) ?? 'active'),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'teacher_assignments':
        final resolvedTeacher = (remote['teacher_id'] ?? remote['teacher_profile_id']) as String?;
        if (resolvedTeacher == null) return false;
        await _db.into(_db.teacherAssignments).insertOnConflictUpdate(
              TeacherAssignmentsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                teacherId: resolvedTeacher,
                subjectId: remote['subject_id'] as String,
                academicUnitId: remote['academic_unit_id'] as String,
                academicYearId: remote['academic_year_id'] as String,
                termId: Value(remote['term_id'] as String?),
                isActive: Value(
                  (remote['is_active'] as bool?) ?? (remote['assignment_status'] == 'active'),
                ),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'timetable_bell_schedules':
        await _db.into(_db.timetableBellSchedules).insertOnConflictUpdate(
              TimetableBellSchedulesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicYearId: remote['academic_year_id'] as String,
                periodNumber: (remote['period_number'] as num).toInt(),
                label: (remote['label'] ?? remote['label_ar'] ?? 'الحصة') as String,
                startTime: remote['start_time'] as String,
                endTime: remote['end_time'] as String,
                isBreak: Value((remote['is_break'] as bool?) ?? false),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'timetable_slots':
        final slotTeacher = (remote['teacher_id'] ?? remote['teacher_profile_id']) as String?;
        if (slotTeacher == null) return false;
        await _db.into(_db.timetableSlots).insertOnConflictUpdate(
              TimetableSlotsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicYearId: remote['academic_year_id'] as String,
                termId: Value(remote['term_id'] as String?),
                academicUnitId: remote['academic_unit_id'] as String,
                subjectId: remote['subject_id'] as String,
                teacherId: slotTeacher,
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
        return false;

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
        }
        await _db.into(_db.students).insertOnConflictUpdate(
              StudentsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicUnitId: Value(remote['academic_unit_id'] as String?),
                userId: Value(remote['user_id'] as String?),
                academicNumber: remote['academic_number'] as String,
                seatingNumber: Value(remote['seating_number'] as String?),
                fullName: remote['full_name'] as String,
                classSection: Value(remote['class_section'] as String?),
                guardianPhone: Value(remote['guardian_phone'] as String?),
                enrollmentStatus: Value((remote['enrollment_status'] as String?) ?? 'active'),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'guardians':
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
        return false;

      case 'student_guardians':
        await _db.into(_db.studentGuardians).insertOnConflictUpdate(
              StudentGuardiansCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                studentId: remote['student_id'] as String,
                guardianId: remote['guardian_id'] as String,
                relationshipType: Value((remote['relationship_type'] as String?) ?? 'parent'),
                canViewResults: Value((remote['can_view_results'] as bool?) ?? true),
                canViewSchedule: Value((remote['can_view_schedule'] as bool?) ?? true),
                canReceiveAnnouncements: Value((remote['can_receive_announcements'] as bool?) ?? true),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'fee_categories':
        await _db.into(_db.feeCategories).insertOnConflictUpdate(
              FeeCategoriesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                name: (remote['name_ar'] ?? remote['name_en'] ?? remote['name'] ?? 'رسوم') as String,
                defaultAmount: Value((remote['default_amount'] as num?)?.toDouble() ?? 0.0),
                currencyCode: Value((remote['currency_code'] as String?) ?? 'YER'),
                isActive: Value((remote['is_active'] as bool?) ?? true),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'student_fee_accounts':
        await _db.into(_db.studentFeeAccounts).insertOnConflictUpdate(
              StudentFeeAccountsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                studentId: remote['student_id'] as String,
                academicYearId: remote['academic_year_id'] as String,
                currencyCode: Value((remote['currency_code'] as String?) ?? 'YER'),
                totalCharged: Value((remote['total_charged'] as num?)?.toDouble() ?? 0.0),
                totalDiscounts: Value((remote['total_discounts'] as num?)?.toDouble() ?? 0.0),
                totalPaid: Value((remote['total_paid'] as num?)?.toDouble() ?? 0.0),
                balanceDue: Value((remote['balance_due'] as num?)?.toDouble() ?? 0.0),
                accountStatus: Value((remote['account_status'] as String?) ?? 'clear'),
                isExempted: Value((remote['is_exempted'] as bool?) ?? false),
                exemptionReason: Value(remote['exemption_reason'] as String?),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'student_fee_charges':
        await _db.into(_db.studentFeeCharges).insertOnConflictUpdate(
              StudentFeeChargesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                studentId: remote['student_id'] as String,
                academicYearId: (remote['academic_year_id'] as String?) ?? '',
                categoryId: Value(remote['fee_category_id'] as String?),
                amount: (remote['gross_amount'] as num?)?.toDouble() ??
                    (remote['amount'] as num?)?.toDouble() ??
                    0.0,
                dueDateIso: Value(remote['due_date'] as String?),
                notes: Value((remote['description'] ?? remote['notes']) as String?),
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
        return false;

      case 'student_fee_payments':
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
                recordedBy: (remote['recorded_by'] as String?) ?? '',
                verifiedBy: Value(remote['verified_by'] as String?),
                verifiedAt: Value(
                  remote['verified_at'] != null ? DateTime.tryParse(remote['verified_at'] as String)?.toUtc() : null,
                ),
                rejectionReason: Value(remote['rejection_reason'] as String?),
                idempotencyKey: Value(remote['idempotency_key'] as String?),
                notes: Value(remote['notes'] as String?),
                paidAt: _parseUtc(remote['paid_at'], remoteCreated),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'result_access_policies':
        final examIdsRaw = remote['target_exam_ids'];
        final examIdsJson = examIdsRaw is String ? examIdsRaw : jsonEncode(examIdsRaw ?? const <dynamic>[]);
        await _db.into(_db.resultAccessPolicies).insertOnConflictUpdate(
              ResultAccessPoliciesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                policyMode: Value((remote['policy_mode'] as String?) ?? 'unrestricted'),
                minArrearsAmount: Value((remote['min_arrears_amount'] as num?)?.toDouble() ?? 0.0),
                targetExamIdsJson: Value(examIdsJson),
                bannerMessageAr: Value((remote['banner_message_ar'] as String?) ?? ''),
                bannerMessageEn: Value((remote['banner_message_en'] as String?) ?? ''),
                isActive: Value((remote['is_active'] as bool?) ?? false),
                updatedAt: remoteUpdated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'student_result_holds':
        await _db.into(_db.studentResultHolds).insertOnConflictUpdate(
              StudentResultHoldsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                studentId: remote['student_id'] as String,
                examId: Value(remote['exam_id'] as String?),
                holdStatus: Value((remote['hold_status'] as String?) ?? 'active'),
                reason: (remote['reason'] as String?) ?? '',
                createdBy: (remote['created_by'] as String?) ?? '',
                releasedBy: Value(remote['released_by'] as String?),
                releasedAt: Value(
                  remote['released_at'] != null ? DateTime.tryParse(remote['released_at'] as String)?.toUtc() : null,
                ),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'question_groups':
        await _db.into(_db.questionGroups).insertOnConflictUpdate(
              QuestionGroupsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicYearId: remote['academic_year_id'] as String,
                termId: Value(remote['term_id'] as String?),
                academicUnitId: Value(remote['academic_unit_id'] as String?),
                subjectId: remote['subject_id'] as String,
                teacherProfileId: Value(remote['teacher_profile_id'] as String?),
                title: remote['title'] as String,
                periodLabel: Value(remote['period_label'] as String?),
                description: Value(remote['description'] as String?),
                status: Value((remote['is_active'] as bool?) == false ? 'archived' : 'active'),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'question_bank':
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
        return false;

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

      case 'whatsapp_institution_configs':
        await _db.into(_db.whatsappConfigs).insertOnConflictUpdate(
              WhatsappConfigsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                providerMode: Value((remote['provider_mode'] as String?) ?? 'disabled'),
                phoneNumberId: Value(remote['phone_number_id'] as String?),
                wabaId: Value(remote['waba_id'] as String?),
                displayPhone: Value(remote['display_phone'] as String?),
                isEnabled: Value((remote['is_enabled'] as bool?) ?? false),
                dailyRateLimit: Value((remote['daily_rate_limit'] as num?)?.toInt() ?? 500),
                updatedAt: remoteUpdated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'exam_versions':
        final snapRaw = remote['questions_snapshot_json'] ?? remote['questions'];
        final snapJson = snapRaw is String ? snapRaw : jsonEncode(snapRaw ?? const <dynamic>[]);
        await _db.into(_db.examVersionSnapshots).insertOnConflictUpdate(
              ExamVersionSnapshotsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                examId: remote['exam_id'] as String,
                versionCode: remote['version_code'] as String,
                isLocked: Value((remote['is_locked'] as bool?) ?? true),
                serverConfirmed: const Value(true),
                totalMarks: (remote['version_total_marks'] as num?)?.toDouble() ??
                    (remote['total_marks'] as num?)?.toDouble() ??
                    0.0,
                questionsSnapshotJson: snapJson,
                snapshotHash: Value(remote['snapshot_hash'] as String?),
                lockedAt: _parseUtc(remote['locked_at'], remoteUpdated),
                createdAt: remoteCreated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'submissions':
        final local =
            await (_db.select(_db.submissions)..where((t) => t.id.equals(id))).getSingleOrNull();
        final remoteOverride = (remote['is_manual_override'] as bool?) ?? false;
        if (local != null && local.syncStatus == SyncStateValues.pending) {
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
                approvalStatus: Value((remote['approval_status'] as String?) ?? 'auto_graded'),
                remoteSheetImagePath: Value(remote['sheet_image_path'] as String?),
                devicePlatform: Value(remote['device_platform'] as String?),
                scannedAt: _parseUtc(remote['scanned_at'], remoteCreated),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return local != null && local.syncStatus == SyncStateValues.pending;

      case 'grading_schemes':
        final localScheme = await (_db.select(_db.gradingSchemes)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (localScheme != null &&
            localScheme.syncStatus == SyncStateValues.pending &&
            !remoteUpdated.isAfter(localScheme.updatedAt.toUtc())) {
          return true;
        }
        await _db.into(_db.gradingSchemes).insertOnConflictUpdate(
              GradingSchemesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicYearId: Value(remote['academic_year_id'] as String?),
                termId: Value(remote['term_id'] as String?),
                name: Value((remote['name'] as String?) ?? 'نظام التقييم المعتمد'),
                homeworkLabel: Value((remote['homework_label'] as String?) ?? 'واجبات'),
                homeworkMax: Value((remote['homework_max'] as num?)?.toDouble() ?? 20.0),
                courseworkLabel: Value((remote['coursework_label'] as String?) ?? 'أعمال الفصل / الشهر'),
                courseworkMax: Value((remote['coursework_max'] as num?)?.toDouble() ?? 30.0),
                examLabel: Value((remote['exam_label'] as String?) ?? 'اختبار'),
                examMax: Value((remote['exam_max'] as num?)?.toDouble() ?? 50.0),
                passPercentage: Value((remote['pass_percentage'] as num?)?.toDouble() ?? 50.0),
                isDefault: Value((remote['is_default'] as bool?) ?? true),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'student_subject_grades':
        final localGrade = await (_db.select(_db.studentSubjectGrades)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (localGrade != null &&
            localGrade.syncStatus == SyncStateValues.pending &&
            !remoteUpdated.isAfter(localGrade.updatedAt.toUtc())) {
          return true;
        }
        await _db.into(_db.studentSubjectGrades).insertOnConflictUpdate(
              StudentSubjectGradesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                academicYearId: remote['academic_year_id'] as String,
                termId: Value(remote['term_id'] as String?),
                academicUnitId: remote['academic_unit_id'] as String,
                subjectId: remote['subject_id'] as String,
                studentId: remote['student_id'] as String,
                teacherId: Value(remote['teacher_id'] as String?),
                homeworkScore: Value((remote['homework_score'] as num?)?.toDouble() ?? 0.0),
                homeworkMax: Value((remote['homework_max'] as num?)?.toDouble() ?? 20.0),
                courseworkScore: Value((remote['coursework_score'] as num?)?.toDouble() ?? 0.0),
                courseworkMax: Value((remote['coursework_max'] as num?)?.toDouble() ?? 30.0),
                examScore: Value((remote['exam_score'] as num?)?.toDouble() ?? 0.0),
                examMax: Value((remote['exam_max'] as num?)?.toDouble() ?? 50.0),
                examSource: Value((remote['exam_source'] as String?) ?? 'manual'),
                linkedExamId: Value(remote['linked_exam_id'] as String?),
                totalScore: Value((remote['total_score'] as num?)?.toDouble() ?? 0.0),
                maxTotalScore: Value((remote['max_total_score'] as num?)?.toDouble() ?? 100.0),
                approvalStatus: Value((remote['approval_status'] as String?) ?? 'approved'),
                notes: Value(remote['notes'] as String?),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'attendance_sessions':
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
                recordedBy: (remote['recorded_by'] as String?) ?? '',
                approvedBy: Value(remote['approved_by'] as String?),
                approvedAt: Value(
                  remote['approved_at'] != null ? DateTime.tryParse(remote['approved_at'] as String)?.toUtc() : null,
                ),
                notes: Value(remote['notes'] as String?),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'daily_attendance':
      case 'lesson_attendance':
        await _db.into(_db.attendanceEntries).insertOnConflictUpdate(
              AttendanceEntriesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                sessionId: remote['session_id'] as String,
                attendanceMode: Value(table == 'daily_attendance' ? 'daily' : 'lesson'),
                timetableSlotId: Value(remote['timetable_slot_id'] as String?),
                studentId: remote['student_id'] as String,
                academicUnitId: remote['academic_unit_id'] as String,
                attendanceDateIso: remote['attendance_date'] as String,
                status: Value((remote['status'] as String?) ?? 'present'),
                inheritedFromDaily: Value((remote['inherited_from_daily'] as bool?) ?? false),
                reason: Value((remote['reason'] ?? remote['override_reason']) as String?),
                recordedBy: (remote['recorded_by'] as String?) ?? '',
                approvalStatus: Value((remote['approval_status'] as String?) ?? 'draft'),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'homework_assignments':
        final qJson = remote['questions_json'] is String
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
                questionsJson: Value(qJson),
                maxScore: Value((remote['max_score'] as num?)?.toDouble() ?? 10.0),
                dueAt: Value(
                  remote['due_at'] != null ? DateTime.tryParse(remote['due_at'] as String)?.toUtc() : null,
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
        return false;

      case 'homework_submissions':
        final ansJson = remote['answers_json'] is String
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
                answersJson: Value(ansJson),
                attachmentPath: Value(remote['attachment_storage_path'] as String?),
                submittedAt: Value(
                  remote['submitted_at'] != null ? DateTime.tryParse(remote['submitted_at'] as String)?.toUtc() : null,
                ),
                awardedScore: Value((remote['awarded_score'] as num?)?.toDouble()),
                autoGradedScore: Value((remote['auto_graded_score'] as num?)?.toDouble()),
                teacherFeedback: Value(remote['teacher_feedback'] as String?),
                gradedBy: Value(remote['graded_by'] as String?),
                gradedAt: Value(
                  remote['graded_at'] != null ? DateTime.tryParse(remote['graded_at'] as String)?.toUtc() : null,
                ),
                approvedBy: Value(remote['approved_by'] as String?),
                approvedAt: Value(
                  remote['approved_at'] != null ? DateTime.tryParse(remote['approved_at'] as String)?.toUtc() : null,
                ),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'student_notes':
        await _db.into(_db.studentNotes).insertOnConflictUpdate(
              StudentNotesCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                studentId: remote['student_id'] as String,
                authorUserId: (remote['author_user_id'] as String?) ?? '',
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
        return false;

      case 'announcements':
        await _db.into(_db.announcements).insertOnConflictUpdate(
              AnnouncementsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                targetAcademicUnitId: Value(remote['target_academic_unit_id'] as String?),
                audience: Value((remote['audience'] as String?) ?? 'all'),
                title: remote['title'] as String,
                body: remote['body'] as String,
                isPublished: Value((remote['is_published'] as bool?) ?? true),
                publishedAt: _parseUtc(remote['published_at'], remoteCreated),
                createdBy: Value(remote['created_by'] as String?),
                createdAt: remoteCreated,
                updatedAt: remoteUpdated,
                deletedAt: Value(remoteDeleted),
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;

      case 'notifications':
        await _db.into(_db.appNotifications).insertOnConflictUpdate(
              AppNotificationsCompanion.insert(
                id: id,
                institutionId: remote['institution_id'] as String,
                userId: remote['user_id'] as String,
                studentId: Value(remote['student_id'] as String?),
                eventType: (remote['event_type'] as String?) ?? 'general',
                title: remote['title'] as String,
                body: remote['body'] as String,
                deepLinkRoute: Value(remote['deep_link_route'] as String?),
                dedupKey: Value(remote['dedup_key'] as String?),
                isRead: Value((remote['is_read'] as bool?) ?? false),
                readAt: Value(
                  remote['read_at'] != null ? DateTime.tryParse(remote['read_at'] as String)?.toUtc() : null,
                ),
                createdAt: remoteCreated,
                syncStatus: const Value(SyncStateValues.synced),
              ),
            );
        return false;
    }
    return false;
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
            occurredAtUtc: _clock(),
          ),
        );
  }
}
