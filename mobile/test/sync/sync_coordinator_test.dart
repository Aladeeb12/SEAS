import 'dart:convert';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/database/tables/core_tables.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_student_repository.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/auth_session.dart';
import 'package:seas_mobile/src/features/exams/data/repositories/drift_exam_repository.dart';
import 'package:seas_mobile/src/features/omr_grading/data/repositories/drift_submission_repository.dart';
import 'package:seas_mobile/src/features/omr_grading/domain/entities/omr_grading_models.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';
import 'package:seas_mobile/src/sync/data/supabase_rest_gateway.dart';
import 'package:seas_mobile/src/sync/data/sync_coordinator.dart';

void main() {
  late AppDatabase db;
  late DriftStudentRepository studentRepo;
  late DriftExamRepository examRepo;
  late DriftSubmissionRepository submissionRepo;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    studentRepo = DriftStudentRepository(db);
    examRepo = DriftExamRepository(db);
    submissionRepo = DriftSubmissionRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('SyncCoordinator (Outbox Push, Media Queue, Watermark Pull & Conflict Resolution)', () {
    test('pushes outbox in strict FK dependency order, uploads audit JPEG, and clears pending count', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'seas_sync_test',
        name: 'ثانوية المزامنة',
      );
      final student = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: '240901',
        fullName: 'فهد القحطاني',
        classSection: '3-ب',
      );
      const key = [
        SheetQuestionSpec(questionNumber: 1, type: OmrQuestionType.trueFalse, correctOption: 'T', marks: 5.0),
        SheetQuestionSpec(questionNumber: 2, type: OmrQuestionType.mcq, correctOption: '2', marks: 5.0),
      ];
      final exam = await examRepo.upsertExam(
        institutionId: inst.id,
        title: 'اختبار المزامنة',
        subjectName: 'الرياضيات',
        examDateIso: '2026-12-16',
        answerKeysByVersion: {'A': key},
      );

      final fakeResult = OmrSheetGradingResult(
        engineName: 'test-engine',
        qrPayload: null,
        resolvedStudentCode: student.academicNumber,
        resolvedVersionCode: 'A',
        studentIdRead: null,
        fiducialsDetected: true,
        detectedFiducialPixels: null,
        totalScore: 10.0,
        maxScore: 10.0,
        correctCount: 2,
        wrongCount: 0,
        blankCount: 0,
        doubleMarkCount: 0,
        requiresReview: false,
        processingMs: 42.0,
        questionGrades: const [
          OmrQuestionGrade(
            questionNumber: 1,
            questionType: OmrQuestionType.trueFalse,
            detectedOption: 'T',
            correctOption: 'T',
            flag: OmrAnswerFlag.ok,
            maxMarks: 5.0,
            earnedMarks: 5.0,
            isCorrect: true,
            fillRatios: {'T': 0.85, 'F': 0.05},
          ),
          OmrQuestionGrade(
            questionNumber: 2,
            questionType: OmrQuestionType.mcq,
            detectedOption: '2',
            correctOption: '2',
            flag: OmrAnswerFlag.ok,
            maxMarks: 5.0,
            earnedMarks: 5.0,
            isCorrect: true,
            fillRatios: {'1': 0.04, '2': 0.88, '3': 0.03, '4': 0.02},
          ),
        ],
        annotatedAuditImageJpeg: Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]),
        gradedAtUtc: DateTime.now().toUtc(),
      );

      await submissionRepo.saveGradingResult(
        institutionId: inst.id,
        examId: exam.id,
        studentId: student.id,
        gradingResult: fakeResult,
        localSheetImagePath: '/virtual/audit_240901.jpg',
        devicePlatform: 'windows',
      );

      expect(await db.watchPendingOutboxCount().first, 4);

      final pushedTablesOrder = <String>[];
      var uploadedStorageCount = 0;

      final mockClient = MockClient((http.Request req) async {
        if (req.method == 'POST' && req.url.path.startsWith('/rest/v1/')) {
          final table = req.url.path.split('/').last;
          pushedTablesOrder.add(table);
          expect(req.headers['Authorization'], 'Bearer test-jwt-token');
          expect(req.headers['Prefer'], contains('resolution=merge-duplicates'));
          return http.Response('', 201);
        }
        if (req.method == 'POST' && req.url.path.startsWith('/storage/v1/object/exam-sheets/')) {
          uploadedStorageCount++;
          expect(req.headers['x-upsert'], 'true');
          return http.Response('{"Key":"ok"}', 200);
        }
        if (req.method == 'GET' && req.url.path.startsWith('/rest/v1/')) {
          return http.Response('[]', 200);
        }
        return http.Response('unexpected', 404);
      });

      final gateway = SupabaseRestGateway(
        httpClient: mockClient,
        baseUrl: 'https://test.supabase.co',
        publishableKey: 'sb_publishable_test',
      );
      final coordinator = SyncCoordinator(
        db: db,
        gateway: gateway,
        fileReader: (_) async => Uint8List.fromList([0xFF, 0xD8, 0x01, 0xFF, 0xD9]),
      );

      final session = AuthSession(
        userId: '00000000-0000-4000-8000-000000000001',
        institutionId: inst.id,
        institutionCode: inst.code,
        institutionName: inst.name,
        fullName: 'أستاذ الاختبار',
        email: 'teacher@seas.edu',
        role: 'teacher',
        accessToken: 'test-jwt-token',
        isOfflineMode: false,
      );

      final report = await coordinator.syncAll(session);

      expect(report.hasErrors, isFalse);
      expect(report.pushedOutboxCount, 4);
      expect(report.uploadedMediaCount, 1);
      expect(pushedTablesOrder, ['institutions', 'students', 'exams', 'submissions']);
      expect(uploadedStorageCount, 1);
      expect(await db.watchPendingOutboxCount().first, 0);

      final syncedStudent = await studentRepo.findByAcademicNumber(
        institutionId: inst.id,
        academicNumber: '240901',
      );
      expect(syncedStudent?.syncStatus, SyncStateValues.synced);

      final mediaRows = await db.select(db.mediaUploadQueue).get();
      expect(mediaRows.single.uploadStatus, 'uploaded');
    });


    test('persists manual override metadata and engine review flags in the local submission', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'manual_flag_persist',
        name: 'مدرسة اختبار التصحيح اليدوي',
      );
      final student = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: 'MF-001',
        fullName: 'طالب التصحيح اليدوي',
      );
      final exam = await examRepo.upsertExam(
        institutionId: inst.id,
        title: 'اختبار حفظ التصحيح اليدوي',
        subjectName: 'الرياضيات',
        examDateIso: '2026-12-25',
        answerKeysByVersion: const {
          'A': [
            SheetQuestionSpec(
              questionNumber: 1,
              type: OmrQuestionType.mcq,
              correctOption: '2',
              marks: 10.0,
            ),
            SheetQuestionSpec(
              questionNumber: 2,
              type: OmrQuestionType.mcq,
              correctOption: '1',
              marks: 10.0,
            ),
          ],
        },
      );

      final saved = await submissionRepo.saveGradingResult(
        institutionId: inst.id,
        examId: exam.id,
        studentId: student.id,
        gradingResult: OmrSheetGradingResult(
          engineName: 'test-engine',
          qrPayload: null,
          resolvedStudentCode: student.academicNumber,
          resolvedVersionCode: 'A',
          studentIdRead: null,
          fiducialsDetected: true,
          detectedFiducialPixels: null,
          totalScore: 10.0,
          maxScore: 20.0,
          correctCount: 1,
          wrongCount: 0,
          blankCount: 1,
          doubleMarkCount: 0,
          requiresReview: true,
          processingMs: 12.0,
          questionGrades: const [
            OmrQuestionGrade(
              questionNumber: 1,
              questionType: OmrQuestionType.mcq,
              detectedOption: '2',
              correctOption: '2',
              flag: OmrAnswerFlag.manualOverride,
              maxMarks: 10.0,
              earnedMarks: 10.0,
              isCorrect: true,
              fillRatios: {'1': 0.02, '2': 0.91, '3': 0.03, '4': 0.01},
            ),
            OmrQuestionGrade(
              questionNumber: 2,
              questionType: OmrQuestionType.mcq,
              detectedOption: 'BLANK',
              correctOption: '1',
              flag: OmrAnswerFlag.blank,
              maxMarks: 10.0,
              earnedMarks: 0.0,
              isCorrect: false,
              fillRatios: {'1': 0.08, '2': 0.03, '3': 0.02, '4': 0.01},
            ),
          ],
          annotatedAuditImageJpeg: null,
          gradedAtUtc: DateTime.now().toUtc(),
        ),
      );

      final stored = await db.select(db.submissions).getSingle();
      expect(saved.isManualOverride, isTrue);
      expect(stored.isManualOverride, isTrue);
      expect(stored.requiresReview, isTrue);

      final outbox = await (db.select(db.syncOutboxEntries)
            ..where((t) => t.entityType.equals('submissions')))
          .getSingle();
      final payload = jsonDecode(outbox.payloadJson) as Map<String, dynamic>;
      expect(payload['is_manual_override'], isTrue);
      expect(payload['requires_review'], isTrue);
    });

    test('keeps separate secure submissions for two authorised attempts by the same student', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'secure_attempt_inst',
        name: 'مدرسة المحاولات الآمنة',
      );
      final student = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: 'ATT-001',
        fullName: 'طالب المحاولتين',
      );
      final exam = await examRepo.upsertExam(
        institutionId: inst.id,
        title: 'اختبار المحاولات المتعددة',
        subjectName: 'العلوم',
        examDateIso: '2026-12-25',
        answerKeysByVersion: const {
          'A': [
            SheetQuestionSpec(
              questionNumber: 1,
              type: OmrQuestionType.mcq,
              correctOption: '2',
              marks: 10.0,
            ),
          ],
        },
      );
      OmrSheetGradingResult buildResult() => OmrSheetGradingResult(
            engineName: 'secure-attempt-test',
            qrPayload: null,
            resolvedStudentCode: student.academicNumber,
            resolvedVersionCode: 'A',
            studentIdRead: null,
            fiducialsDetected: true,
            detectedFiducialPixels: null,
            totalScore: 10,
            maxScore: 10,
            correctCount: 1,
            wrongCount: 0,
            blankCount: 0,
            doubleMarkCount: 0,
            requiresReview: false,
            processingMs: 2,
            questionGrades: const [
              OmrQuestionGrade(
                questionNumber: 1,
                questionType: OmrQuestionType.mcq,
                detectedOption: '2',
                correctOption: '2',
                flag: OmrAnswerFlag.ok,
                maxMarks: 10,
                earnedMarks: 10,
                isCorrect: true,
                fillRatios: {'1': 0.01, '2': 0.92, '3': 0.02, '4': 0.01},
              ),
            ],
            annotatedAuditImageJpeg: null,
            gradedAtUtc: DateTime.now().toUtc(),
          );

      const versionId = 'a1000000-0000-4000-8000-000000000001';
      final first = await submissionRepo.saveGradingResult(
        institutionId: inst.id,
        examId: exam.id,
        studentId: student.id,
        gradingResult: buildResult(),
        devicePlatform: 'windows',
        assignmentId: 'a2000000-0000-4000-8000-000000000001',
        examVersionId: versionId,
        attemptNumber: 1,
        tokenHash: List<String>.filled(64, 'a').join(),
      );
      final second = await submissionRepo.saveGradingResult(
        institutionId: inst.id,
        examId: exam.id,
        studentId: student.id,
        gradingResult: buildResult(),
        devicePlatform: 'windows',
        assignmentId: 'a2000000-0000-4000-8000-000000000002',
        examVersionId: versionId,
        attemptNumber: 2,
        tokenHash: List<String>.filled(64, 'b').join(),
      );

      expect(first.id, isNot(second.id));
      final rows = await (db.select(db.submissions)
            ..where((t) => t.examId.equals(exam.id) & t.studentId.equals(student.id)))
          .get();
      expect(rows.length, 2);
      expect(rows.map((row) => row.attemptNumber).toSet(), {1, 2});
      final queues = await db.select(db.pendingOmrScans).get();
      expect(queues.length, 2);
      expect(queues.map((row) => row.id).toSet(), {first.id, second.id});
    });

    test('protects local teacher manual override against remote non-override scan and logs conflict', () async {
      final inst = await studentRepo.upsertInstitution(code: 'conflict_inst', name: 'مدرسة التعارض');
      final student = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: '330011',
        fullName: 'يوسف الدوسري',
      );
      final exam = await examRepo.upsertExam(
        institutionId: inst.id,
        title: 'اختبار العلوم',
        subjectName: 'العلوم',
        examDateIso: '2026-12-16',
        answerKeysByVersion: const {
          'A': [
            SheetQuestionSpec(questionNumber: 1, type: OmrQuestionType.mcq, correctOption: '1', marks: 10.0),
          ],
        },
      );

      final sub = await submissionRepo.saveGradingResult(
        institutionId: inst.id,
        examId: exam.id,
        studentId: student.id,
        gradingResult: OmrSheetGradingResult(
          engineName: 'test-engine',
          qrPayload: null,
          resolvedStudentCode: student.academicNumber,
          resolvedVersionCode: 'A',
          studentIdRead: null,
          fiducialsDetected: true,
          detectedFiducialPixels: null,
          totalScore: 0.0,
          maxScore: 10.0,
          correctCount: 0,
          wrongCount: 0,
          blankCount: 1,
          doubleMarkCount: 0,
          requiresReview: true,
          processingMs: 25.0,
          questionGrades: const [
            OmrQuestionGrade(
              questionNumber: 1,
              questionType: OmrQuestionType.mcq,
              detectedOption: 'BLANK',
              correctOption: '1',
              flag: OmrAnswerFlag.blank,
              maxMarks: 10.0,
              earnedMarks: 0.0,
              isCorrect: false,
              fillRatios: {'1': 0.1, '2': 0.05, '3': 0.04, '4': 0.03},
            ),
          ],
          annotatedAuditImageJpeg: null,
          gradedAtUtc: DateTime.now().toUtc(),
        ),
      );

      // Teacher manually overrides Q1 -> '1' (now finalScore = 10.0, isManualOverride = true, syncStatus = pending)
      await submissionRepo.applyManualOverride(
        submissionId: sub.id,
        questionNumber: 1,
        newOption: '1',
      );

      // Clear outbox to isolate Stage 3 Pull conflict behavior while keeping local submission pending
      await db.delete(db.syncOutboxEntries).go();

      final futureRemoteTs = DateTime.now().toUtc().add(const Duration(minutes: 5)).toIso8601String();
      final mockClient = MockClient((http.Request req) async {
        if (req.method == 'GET' && req.url.path == '/rest/v1/submissions') {
          return http.Response(
            jsonEncode([
              {
                'id': sub.id,
                'institution_id': inst.id,
                'exam_id': exam.id,
                'student_id': student.id,
                'version_code': 'A',
                'read_answers': const <Map<String, dynamic>>[],
                'final_score': 0.0,
                'total_marks': 10.0,
                'correct_count': 0,
                'wrong_count': 1,
                'blank_count': 0,
                'double_mark_count': 0,
                'requires_review': true,
                'is_manual_override': false,
                'scanned_at': futureRemoteTs,
                'created_at': futureRemoteTs,
                'updated_at': futureRemoteTs,
                'deleted_at': null,
              },
            ]),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('[]', 200);
      });

      final coordinator = SyncCoordinator(
        db: db,
        gateway: SupabaseRestGateway(
          httpClient: mockClient,
          baseUrl: 'https://test.supabase.co',
          publishableKey: 'sb_publishable_test',
        ),
      );

      final session = AuthSession(
        userId: '00000000-0000-4000-8000-000000000002',
        institutionId: inst.id,
        institutionCode: inst.code,
        institutionName: inst.name,
        fullName: 'معلم',
        email: 'm@seas.edu',
        role: 'teacher',
        accessToken: 'valid-token',
        isOfflineMode: false,
      );

      final report = await coordinator.syncAll(session);
      expect(report.conflictsResolvedCount, 1);

      // Local manual override score (10.0) MUST be preserved!
      final localAfter = await submissionRepo.watchExamSubmissions(exam.id).first;
      expect(localAfter.single.finalScore, 10.0);
      expect(localAfter.single.isManualOverride, isTrue);

      // Conflict audit record MUST exist in sync_conflicts_log
      final logs = await db.select(db.syncConflictsLog).get();
      expect(logs.length, 1);
      expect(logs.single.resolution, 'LOCAL_WON');
      expect(logs.single.entityType, 'submissions');
    });

    test('removes a superseded student outbox payload when the newer remote row wins', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'remote_wins',
        name: 'مدرسة التعارض السحابي',
      );
      final localStudent = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: 'RW-1001',
        fullName: 'اسم محلي قديم',
      );
      var returnRemoteStudent = true;
      var failPush = true;
      final pushedTables = <String>[];
      final remoteUpdated = DateTime.now().toUtc().add(const Duration(minutes: 5));
      final remoteUpdatedIso = remoteUpdated.toIso8601String();
      final mockClient = MockClient((http.Request req) async {
        if (req.method == 'POST' && req.url.path.startsWith('/rest/v1/')) {
          final table = req.url.path.split('/').last;
          pushedTables.add(table);
          return failPush
              ? http.Response('{"message":"offline during push"}', 503)
              : http.Response('', 201);
        }
        if (req.method == 'GET' && req.url.path == '/rest/v1/students') {
          if (!returnRemoteStudent) return http.Response('[]', 200);
          returnRemoteStudent = false;
          return http.Response(
            jsonEncode([
              {
                'id': localStudent.id,
                'institution_id': inst.id,
                'academic_unit_id': null,
                'academic_number': localStudent.academicNumber,
                'full_name': 'اسم سحابي أحدث',
                'class_section': null,
                'guardian_phone': null,
                'created_at': localStudent.createdAtUtc.toIso8601String(),
                'updated_at': remoteUpdatedIso,
                'deleted_at': null,
              },
            ]),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.method == 'GET' && req.url.path.startsWith('/rest/v1/')) {
          return http.Response('[]', 200);
        }
        return http.Response('unexpected', 404);
      });
      final coordinator = SyncCoordinator(
        db: db,
        gateway: SupabaseRestGateway(
          httpClient: mockClient,
          baseUrl: 'https://test.supabase.co',
          publishableKey: 'sb_publishable_test',
        ),
      );
      final session = AuthSession(
        userId: '00000000-0000-4000-8000-000000000006',
        institutionId: inst.id,
        institutionCode: inst.code,
        institutionName: inst.name,
        fullName: 'معلم الاختبار',
        email: 'remote-wins@seas.edu',
        role: 'teacher',
        accessToken: 'remote-wins-token',
        isOfflineMode: false,
      );

      final firstReport = await coordinator.syncAll(session);
      expect(firstReport.failedCount, 2);
      final afterRemoteMerge = await studentRepo.findByAcademicNumber(
        institutionId: inst.id,
        academicNumber: localStudent.academicNumber,
      );
      expect(afterRemoteMerge?.fullName, 'اسم سحابي أحدث');
      expect(afterRemoteMerge?.syncStatus, SyncStateValues.synced);

      final staleOutbox = await (db.select(db.syncOutboxEntries)
            ..where((t) => t.entityType.equals('students') & t.entityId.equals(localStudent.id)))
          .get();
      expect(staleOutbox, isEmpty);
      final conflictRows = await db.select(db.syncConflictsLog).get();
      expect(conflictRows.any((r) => r.entityType == 'students' && r.resolution == 'REMOTE_WON'), isTrue);

      failPush = false;
      pushedTables.clear();
      final secondReport = await coordinator.syncAll(session);
      expect(secondReport.hasErrors, isFalse);
      expect(pushedTables.contains('students'), isFalse);
    });

    test('preserves a pending local institution edit when an older remote row is pulled', () async {
      final local = await studentRepo.upsertInstitution(
        code: 'local_pending',
        name: 'الاسم المحلي الأحدث',
      );
      final localBefore = await studentRepo.watchInstitution(local.id).first;
      expect(localBefore?.syncStatus, SyncStateValues.pending);

      final remoteTime = local.updatedAtUtc.subtract(const Duration(minutes: 2)).toIso8601String();
      final mockClient = MockClient((http.Request req) async {
        if (req.method == 'POST' && req.url.path == '/rest/v1/institutions') {
          return http.Response('{"message":"temporary network failure"}', 503);
        }
        if (req.method == 'GET' && req.url.path == '/rest/v1/institutions') {
          return http.Response(
            jsonEncode([
              {
                'id': local.id,
                'code': local.code,
                'name': 'اسم سحابي أقدم',
                'institution_type': 'SCHOOL',
                'portal_enabled': true,
                'created_at': local.createdAtUtc.toIso8601String(),
                'updated_at': remoteTime,
                'deleted_at': null,
              },
            ]),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.method == 'GET' && req.url.path.startsWith('/rest/v1/')) {
          return http.Response('[]', 200);
        }
        return http.Response('unexpected', 404);
      });
      final coordinator = SyncCoordinator(
        db: db,
        gateway: SupabaseRestGateway(
          httpClient: mockClient,
          baseUrl: 'https://test.supabase.co',
          publishableKey: 'sb_publishable_test',
        ),
      );
      final session = AuthSession(
        userId: '00000000-0000-4000-8000-000000000005',
        institutionId: local.id,
        institutionCode: local.code,
        institutionName: local.name,
        fullName: 'معلم الاختبار',
        email: 'pending-local@seas.edu',
        role: 'teacher',
        accessToken: 'pending-local-token',
        isOfflineMode: false,
      );

      final report = await coordinator.syncAll(session);
      expect(report.failedCount, 1);
      expect(report.conflictsResolvedCount, 1);

      final after = await studentRepo.watchInstitution(local.id).first;
      expect(after?.name, 'الاسم المحلي الأحدث');
      expect(after?.syncStatus, SyncStateValues.pending);
      final conflicts = await db.select(db.syncConflictsLog).get();
      expect(conflicts.single.entityType, 'institutions');
      expect(conflicts.single.resolution, 'LOCAL_WON');
      expect(await db.watchPendingOutboxCount().first, 1);
    });

    test('marks pushed attendance sessions and notifications as synced only after successful upload', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'sync_states',
        name: 'مدرسة حالات المزامنة',
      );
      final now = DateTime.now().toUtc();
      await db.into(db.attendanceSessions).insert(
            AttendanceSessionsCompanion.insert(
              id: 'attendance-session-1',
              institutionId: inst.id,
              academicYearId: 'year-2026',
              academicUnitId: 'class-10a',
              attendanceDateIso: '2026-12-24',
              recordedBy: 'teacher-1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.enqueueOutboxChange(
        entityType: 'attendance_sessions',
        entityId: 'attendance-session-1',
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': 'attendance-session-1',
          'institution_id': inst.id,
          'academic_year_id': 'year-2026',
          'academic_unit_id': 'class-10a',
          'attendance_date': '2026-12-24',
          'recorded_by': 'teacher-1',
          'updated_at': now.toIso8601String(),
        },
      );

      await db.into(db.appNotifications).insert(
            AppNotificationsCompanion.insert(
              id: 'notification-1',
              institutionId: inst.id,
              userId: 'teacher-1',
              eventType: 'test_event',
              title: 'Test',
              body: 'Notification sync test',
              createdAt: now,
            ),
          );
      await db.enqueueOutboxChange(
        entityType: 'notifications',
        entityId: 'notification-1',
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: <String, dynamic>{
          'id': 'notification-1',
          'institution_id': inst.id,
          'user_id': 'teacher-1',
          'event_type': 'test_event',
          'title': 'Test',
          'body': 'Notification sync test',
          'created_at': now.toIso8601String(),
        },
      );

      final mockClient = MockClient((http.Request req) async {
        if (req.method == 'POST' && req.url.path.startsWith('/rest/v1/')) {
          return http.Response('', 201);
        }
        if (req.method == 'GET' && req.url.path.startsWith('/rest/v1/')) {
          return http.Response('[]', 200);
        }
        return http.Response('unexpected', 404);
      });
      final coordinator = SyncCoordinator(
        db: db,
        gateway: SupabaseRestGateway(
          httpClient: mockClient,
          baseUrl: 'https://test.supabase.co',
          publishableKey: 'sb_publishable_test',
        ),
      );
      final session = AuthSession(
        userId: '00000000-0000-4000-8000-000000000004',
        institutionId: inst.id,
        institutionCode: inst.code,
        institutionName: inst.name,
        fullName: 'معلم الاختبار',
        email: 'sync-state@seas.edu',
        role: 'teacher',
        accessToken: 'sync-state-token',
        isOfflineMode: false,
      );

      final report = await coordinator.syncAll(session);
      expect(report.hasErrors, isFalse);
      expect(report.pushedOutboxCount, 3);

      final attendance = await (db.select(db.attendanceSessions)
            ..where((t) => t.id.equals('attendance-session-1')))
          .getSingle();
      final notification = await (db.select(db.appNotifications)
            ..where((t) => t.id.equals('notification-1')))
          .getSingle();
      expect(attendance.syncStatus, SyncStateValues.synced);
      expect(notification.syncStatus, SyncStateValues.synced);
      expect(await db.watchPendingOutboxCount().first, 0);
    });

    test('pulls linked institutional structure, guardian, teacher and timetable records', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'institutional_pull',
        name: 'مدرسة الترابط',
      );
      final student = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: 'IP-001',
        fullName: 'طالب اختبار الترابط',
      );
      final timestamp = DateTime.utc(2026, 12, 24, 11, 30);
      final stamp = timestamp.toIso8601String();
      const teacherUserId = '00000000-0000-4000-8000-000000000101';
      final data = <String, List<Map<String, dynamic>>>{
        'academic_years': [
          {
            'id': '00000000-0000-4000-8000-000000000201',
            'institution_id': inst.id,
            'name': '2026-2027',
            'start_date': '2026-09-01',
            'end_date': '2027-06-30',
            'is_current': true,
            'created_at': stamp,
            'updated_at': stamp,
            'deleted_at': null,
          },
        ],
        'terms': [
          {
            'id': '00000000-0000-4000-8000-000000000202',
            'institution_id': inst.id,
            'academic_year_id': '00000000-0000-4000-8000-000000000201',
            'name': 'الفصل الأول',
            'term_order': 1,
            'start_date': '2026-09-01',
            'end_date': '2027-01-15',
            'is_current': true,
            'created_at': stamp,
            'updated_at': stamp,
            'deleted_at': null,
          },
        ],
        'subjects': [
          {
            'id': '00000000-0000-4000-8000-000000000203',
            'institution_id': inst.id,
            'stage_unit_id': null,
            'code': 'MATH-01',
            'name': 'الرياضيات',
            'name_en': 'Mathematics',
            'is_active': true,
            'created_at': stamp,
            'updated_at': stamp,
            'deleted_at': null,
          },
        ],
        'teacher_profiles': [
          {
            'id': '00000000-0000-4000-8000-000000000204',
            'institution_id': inst.id,
            'user_id': teacherUserId,
            'employee_number': 'T-101',
            'full_name': 'المعلم التجريبي',
            'specialization': 'رياضيات',
            'phone': null,
            'email': 'teacher101@seas.test',
            'employment_status': 'active',
            'hire_date': '2026-09-01',
            'notes': null,
            'created_at': stamp,
            'updated_at': stamp,
            'deleted_at': null,
          },
        ],
        'teacher_assignments': [
          {
            'id': '00000000-0000-4000-8000-000000000205',
            'institution_id': inst.id,
            'teacher_id': teacherUserId,
            'subject_id': '00000000-0000-4000-8000-000000000203',
            'academic_unit_id': '00000000-0000-4000-8000-000000000206',
            'academic_year_id': '00000000-0000-4000-8000-000000000201',
            'term_id': '00000000-0000-4000-8000-000000000202',
            'is_active': true,
            'created_at': stamp,
            'updated_at': stamp,
            'deleted_at': null,
          },
        ],
        'timetable_bell_schedules': [
          {
            'id': '00000000-0000-4000-8000-000000000207',
            'institution_id': inst.id,
            'academic_year_id': '00000000-0000-4000-8000-000000000201',
            'period_number': 1,
            'label_ar': 'الحصة الأولى',
            'label_en': 'Period 1',
            'start_time': '07:30:00',
            'end_time': '08:15:00',
            'is_break': false,
            'created_at': stamp,
            'updated_at': stamp,
          },
        ],
        'timetable_slots': [
          {
            'id': '00000000-0000-4000-8000-000000000208',
            'institution_id': inst.id,
            'academic_year_id': '00000000-0000-4000-8000-000000000201',
            'term_id': '00000000-0000-4000-8000-000000000202',
            'academic_unit_id': '00000000-0000-4000-8000-000000000206',
            'subject_id': '00000000-0000-4000-8000-000000000203',
            'teacher_id': teacherUserId,
            'day_of_week': 1,
            'period_number': 1,
            'start_time': '07:30:00',
            'end_time': '08:15:00',
            'room_name': 'قاعة 1',
            'is_active': true,
            'created_at': stamp,
            'updated_at': stamp,
            'deleted_at': null,
          },
        ],
        'guardians': [
          {
            'id': '00000000-0000-4000-8000-000000000209',
            'institution_id': inst.id,
            'user_id': null,
            'full_name': 'ولي الأمر التجريبي',
            'phone': '700000101',
            'email': null,
            'is_active': true,
            'created_at': stamp,
            'updated_at': stamp,
            'deleted_at': null,
          },
        ],
        'student_guardians': [
          {
            'id': '00000000-0000-4000-8000-000000000210',
            'institution_id': inst.id,
            'student_id': student.id,
            'guardian_id': '00000000-0000-4000-8000-000000000209',
            'relationship_type': 'father',
            'can_view_results': true,
            'can_view_schedule': true,
            'can_receive_announcements': true,
            'created_at': stamp,
            'updated_at': stamp,
            'deleted_at': null,
          },
        ],
      };

      final mockClient = MockClient((http.Request req) async {
        if (req.method == 'POST' && req.url.path.startsWith('/rest/v1/')) {
          return http.Response('', 201);
        }
        if (req.method == 'GET' && req.url.path.startsWith('/rest/v1/')) {
          final table = req.url.path.split('/').last;
          expect(req.url.queryParameters['order'], 'updated_at.asc,id.asc');
          return http.Response(
            jsonEncode(data[table] ?? const <Map<String, dynamic>>[]),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('unexpected', 404);
      });
      final coordinator = SyncCoordinator(
        db: db,
        gateway: SupabaseRestGateway(
          httpClient: mockClient,
          baseUrl: 'https://test.supabase.co',
          publishableKey: 'sb_publishable_test',
        ),
      );
      final session = AuthSession(
        userId: '00000000-0000-4000-8000-000000000102',
        institutionId: inst.id,
        institutionCode: inst.code,
        institutionName: inst.name,
        fullName: 'مدير المدرسة',
        email: 'institutional-pull@seas.test',
        role: 'institution_admin',
        accessToken: 'institutional-pull-token',
        isOfflineMode: false,
      );

      final report = await coordinator.syncAll(session);
      expect(report.hasErrors, isFalse);
      expect(report.pulledRemoteCount, 9);

      expect((await db.select(db.academicYears).get()).single.name, '2026-2027');
      expect((await db.select(db.academicTerms).get()).single.academicYearId,
          '00000000-0000-4000-8000-000000000201');
      expect((await db.select(db.subjects).get()).single.name, 'الرياضيات');
      expect((await db.select(db.teacherProfiles).get()).single.employeeCode, 'T-101');
      expect((await db.select(db.teacherAssignments).get()).single.teacherId, teacherUserId);
      expect((await db.select(db.timetableBellSchedules).get()).single.label, 'الحصة الأولى');
      expect((await db.select(db.timetableSlots).get()).single.roomName, 'قاعة 1');
      expect((await db.select(db.guardians).get()).single.fullName, 'ولي الأمر التجريبي');
      expect((await db.select(db.studentGuardians).get()).single.studentId, student.id);
    });

    test('pulls attendance, homework, student notes and announcements into Drift', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'school_ops_pull',
        name: 'مدرسة عمليات المدرسة',
      );
      final student = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: 'SOP-001',
        fullName: 'طالب العمليات',
      );
      final stamp = DateTime.utc(2026, 12, 24, 12, 0).toIso8601String();
      final data = <String, List<Map<String, dynamic>>>{
        'attendance_sessions': [
          {
            'id': '00000000-0000-4000-8000-000000000301',
            'institution_id': inst.id,
            'academic_year_id': '00000000-0000-4000-8000-000000000201',
            'academic_unit_id': '00000000-0000-4000-8000-000000000206',
            'attendance_mode': 'daily',
            'timetable_slot_id': null,
            'subject_id': null,
            'teacher_id': null,
            'attendance_date': '2026-12-24',
            'approval_status': 'approved',
            'recorded_by': '00000000-0000-4000-8000-000000000101',
            'approved_by': '00000000-0000-4000-8000-000000000101',
            'approved_at': stamp,
            'notes': 'تم اعتماد الحضور',
            'created_at': stamp,
            'updated_at': stamp,
          },
        ],
        'homework_assignments': [
          {
            'id': '00000000-0000-4000-8000-000000000302',
            'institution_id': inst.id,
            'academic_year_id': '00000000-0000-4000-8000-000000000201',
            'term_id': null,
            'academic_unit_id': '00000000-0000-4000-8000-000000000206',
            'subject_id': '00000000-0000-4000-8000-000000000203',
            'teacher_id': '00000000-0000-4000-8000-000000000101',
            'title': 'واجب الرياضيات',
            'description': 'حل الأسئلة المرفقة',
            'homework_type': 'electronic',
            'questions_json': [
              {'question': '1+1', 'correct_option': '2', 'marks': 1}
            ],
            'max_score': 10,
            'due_at': stamp,
            'allow_late_submission': true,
            'require_grade_approval': true,
            'is_published': true,
            'created_at': stamp,
            'updated_at': stamp,
            'deleted_at': null,
          },
        ],
        'homework_submissions': [
          {
            'id': '00000000-0000-4000-8000-000000000303',
            'institution_id': inst.id,
            'homework_id': '00000000-0000-4000-8000-000000000302',
            'student_id': student.id,
            'completion_status': 'submitted',
            'grading_status': 'pending_review',
            'answers_json': {'1': '2'},
            'attachment_storage_path': null,
            'submitted_at': stamp,
            'awarded_score': null,
            'auto_graded_score': 1,
            'teacher_feedback': null,
            'graded_by': null,
            'graded_at': null,
            'approved_by': null,
            'approved_at': null,
            'created_at': stamp,
            'updated_at': stamp,
          },
        ],
        'student_notes': [
          {
            'id': '00000000-0000-4000-8000-000000000304',
            'institution_id': inst.id,
            'student_id': student.id,
            'author_user_id': '00000000-0000-4000-8000-000000000101',
            'note_type': 'educational',
            'privacy_level': 'guardian_visible',
            'title': 'ملاحظة متابعة',
            'body': 'تحسن مستوى الطالب',
            'created_at': stamp,
            'updated_at': stamp,
            'deleted_at': null,
          },
        ],
        'announcements': [
          {
            'id': '00000000-0000-4000-8000-000000000305',
            'institution_id': inst.id,
            'target_academic_unit_id': null,
            'audience': 'all',
            'title': 'إعلان اختبار',
            'body': 'موعد الاختبار يوم الخميس',
            'is_published': true,
            'published_at': stamp,
            'created_by': '00000000-0000-4000-8000-000000000101',
            'created_at': stamp,
            'updated_at': stamp,
            'deleted_at': null,
          },
        ],
      };
      final mockClient = MockClient((http.Request req) async {
        if (req.method == 'POST' && req.url.path.startsWith('/rest/v1/')) {
          return http.Response('', 201);
        }
        if (req.method == 'GET' && req.url.path.startsWith('/rest/v1/')) {
          final table = req.url.path.split('/').last;
          return http.Response(
            jsonEncode(data[table] ?? const <Map<String, dynamic>>[]),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('unexpected', 404);
      });
      final coordinator = SyncCoordinator(
        db: db,
        gateway: SupabaseRestGateway(
          httpClient: mockClient,
          baseUrl: 'https://test.supabase.co',
          publishableKey: 'sb_publishable_test',
        ),
      );
      final session = AuthSession(
        userId: '00000000-0000-4000-8000-000000000306',
        institutionId: inst.id,
        institutionCode: inst.code,
        institutionName: inst.name,
        fullName: 'مدير المدرسة',
        email: 'school-ops-pull@seas.test',
        role: 'institution_admin',
        accessToken: 'school-ops-pull-token',
        isOfflineMode: false,
      );

      final report = await coordinator.syncAll(session);
      expect(report.hasErrors, isFalse);
      expect(report.pulledRemoteCount, 5);

      final attendance = await db.select(db.attendanceSessions).get();
      expect(attendance.single.approvalStatus, 'approved');
      final homework = await db.select(db.homeworkAssignments).get();
      expect(homework.single.title, 'واجب الرياضيات');
      final submissions = await db.select(db.homeworkSubmissions).get();
      expect(submissions.single.awardedScore, isNull);
      expect(submissions.single.gradingStatus, 'pending_review');
      final notes = await db.select(db.studentNotes).get();
      expect(notes.single.privacyLevel, 'guardian_visible');
      final announcements = await db.select(db.announcements).get();
      expect(announcements.single.isPublished, isTrue);
    });

    test('pulls tuition categories, student accounts, charges and payments with parent links', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'tuition_pull',
        name: 'مدرسة مزامنة الرسوم',
      );
      final student = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: 'FEE-001',
        fullName: 'طالب الرسوم',
      );
      final stamp = DateTime.utc(2026, 12, 24, 13, 0).toIso8601String();
      const academicYearId = '00000000-0000-4000-8000-000000000401';
      const accountId = '00000000-0000-4000-8000-000000000402';
      const categoryId = '00000000-0000-4000-8000-000000000403';
      const chargeId = '00000000-0000-4000-8000-000000000404';
      const paymentId = '00000000-0000-4000-8000-000000000405';
      final data = <String, List<Map<String, dynamic>>>{
        'fee_categories': [
          {
            'id': categoryId,
            'institution_id': inst.id,
            'code': 'TUITION',
            'name_ar': 'الرسوم الدراسية',
            'name_en': 'Tuition',
            'category_type': 'tuition',
            'default_amount': 120000,
            'currency_code': 'YER',
            'is_active': true,
            'created_at': stamp,
            'updated_at': stamp,
            'deleted_at': null,
          },
        ],
        'student_fee_accounts': [
          {
            'id': accountId,
            'institution_id': inst.id,
            'student_id': student.id,
            'academic_year_id': academicYearId,
            'currency_code': 'YER',
            'total_charged': 120000,
            'total_discounts': 0,
            'total_paid': 30000,
            'balance_due': 90000,
            'account_status': 'partial',
            'is_exempted': false,
            'exemption_reason': null,
            'created_at': stamp,
            'updated_at': stamp,
          },
        ],
        'student_fee_charges': [
          {
            'id': chargeId,
            'institution_id': inst.id,
            'account_id': accountId,
            'student_id': student.id,
            'fee_category_id': categoryId,
            'description': 'الرسوم الدراسية السنوية',
            'gross_amount': 120000,
            'discount_amount': 0,
            'net_amount': 120000,
            'due_date': '2026-12-31',
            'installment_number': 1,
            'created_by': '00000000-0000-4000-8000-000000000406',
            'created_at': stamp,
            'updated_at': stamp,
            'deleted_at': null,
          },
        ],
        'student_fee_payments': [
          {
            'id': paymentId,
            'institution_id': inst.id,
            'account_id': accountId,
            'student_id': student.id,
            'amount': 30000,
            'currency_code': 'YER',
            'payment_method': 'cash',
            'payment_status': 'verified',
            'receipt_number': 'RCPT-401',
            'bank_name': null,
            'transfer_reference': null,
            'paid_at': stamp,
            'recorded_by': '00000000-0000-4000-8000-000000000406',
            'verified_by': '00000000-0000-4000-8000-000000000407',
            'verified_at': stamp,
            'rejection_reason': null,
            'idempotency_key': 'payment-401',
            'notes': 'دفعة نقدية',
            'created_at': stamp,
            'updated_at': stamp,
          },
        ],
      };
      final mockClient = MockClient((http.Request req) async {
        if (req.method == 'POST' && req.url.path.startsWith('/rest/v1/')) {
          return http.Response('', 201);
        }
        if (req.method == 'GET' && req.url.path.startsWith('/rest/v1/')) {
          final table = req.url.path.split('/').last;
          return http.Response(
            jsonEncode(data[table] ?? const <Map<String, dynamic>>[]),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('unexpected', 404);
      });
      final coordinator = SyncCoordinator(
        db: db,
        gateway: SupabaseRestGateway(
          httpClient: mockClient,
          baseUrl: 'https://test.supabase.co',
          publishableKey: 'sb_publishable_test',
        ),
      );
      final session = AuthSession(
        userId: '00000000-0000-4000-8000-000000000408',
        institutionId: inst.id,
        institutionCode: inst.code,
        institutionName: inst.name,
        fullName: 'محاسب المدرسة',
        email: 'tuition-pull@seas.test',
        role: 'accountant',
        accessToken: 'tuition-pull-token',
        isOfflineMode: false,
      );

      final report = await coordinator.syncAll(session);
      expect(report.hasErrors, isFalse);
      expect(report.pulledRemoteCount, 4);

      final feeCategory = await db.select(db.feeCategories).get();
      expect(feeCategory.single.name, 'الرسوم الدراسية');
      final account = await db.select(db.studentFeeAccounts).get();
      expect(account.single.balanceDue, 90000);
      final charge = await db.select(db.studentFeeCharges).get();
      expect(charge.single.academicYearId, academicYearId);
      expect(charge.single.categoryId, categoryId);
      final payment = await db.select(db.studentFeePayments).get();
      expect(payment.single.paymentStatus, 'verified');
      expect(payment.single.accountId, accountId);
    });

    test('paginates more than 200 rows with identical microsecond timestamps without skipping ties', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'keyset_sync',
        name: 'مدرسة اختبار المؤشر المركب',
      );
      final timestamp = DateTime.utc(2026, 12, 24, 10, 0, 0, 123, 456);
      final timestampIso = timestamp.toIso8601String();
      final remoteStudents = List<Map<String, dynamic>>.generate(201, (i) {
        final suffix = (i + 1).toString().padLeft(12, '0');
        final id = '00000000-0000-4000-8000-$suffix';
        return <String, dynamic>{
          'id': id,
          'institution_id': inst.id,
          'academic_unit_id': null,
          'academic_number': 'K${(i + 1).toString().padLeft(6, '0')}',
          'full_name': 'طالب اختبار $i',
          'class_section': null,
          'guardian_phone': null,
          'created_at': timestampIso,
          'updated_at': timestampIso,
          'deleted_at': null,
        };
      });

      var studentPageCalls = 0;
      final mockClient = MockClient((http.Request req) async {
        if (req.method == 'POST' && req.url.path.startsWith('/rest/v1/')) {
          return http.Response('', 201);
        }
        if (req.method == 'GET' && req.url.path == '/rest/v1/students') {
          studentPageCalls++;
          expect(req.url.queryParameters['order'], 'updated_at.asc,id.asc');
          expect(req.url.queryParameters['institution_id'], 'eq.${inst.id}');
          final after = req.url.queryParameters['or'];
          if (after == null) {
            expect(req.url.queryParameters['updated_at'], 'gt.1970-01-01T00:00:00.000Z');
            return http.Response(
              jsonEncode(remoteStudents.take(200).toList()),
              200,
              headers: const {'content-type': 'application/json; charset=utf-8'},
            );
          }
          expect(after, contains('updated_at.eq.$timestampIso'));
          expect(after, contains('id.gt.${remoteStudents[199]['id']}'));
          return http.Response(
            jsonEncode(remoteStudents.skip(200).toList()),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.method == 'GET' && req.url.path.startsWith('/rest/v1/')) {
          return http.Response('[]', 200);
        }
        return http.Response('unexpected', 404);
      });

      final coordinator = SyncCoordinator(
        db: db,
        gateway: SupabaseRestGateway(
          httpClient: mockClient,
          baseUrl: 'https://test.supabase.co',
          publishableKey: 'sb_publishable_test',
        ),
      );
      final session = AuthSession(
        userId: '00000000-0000-4000-8000-000000000003',
        institutionId: inst.id,
        institutionCode: inst.code,
        institutionName: inst.name,
        fullName: 'معلم الاختبار',
        email: 'keyset@seas.edu',
        role: 'teacher',
        accessToken: 'keyset-test-token',
        isOfflineMode: false,
      );

      final report = await coordinator.syncAll(session);
      expect(report.hasErrors, isFalse, reason: report.errorMessage ?? 'failedCount=${report.failedCount}');
      expect(report.pulledRemoteCount, 201);
      expect(studentPageCalls, 2);

      final storedStudents = await db.select(db.students).get();
      expect(storedStudents.length, 201);
      final cursor = await db.getSyncCursorPosition('${inst.id}:students');
      expect(cursor.timestampIso, timestampIso);
      expect(cursor.lastId, remoteStudents.last['id']);
    });
  });
}
