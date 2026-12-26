import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:seas_mobile/src/core/backend/active_session_holder.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_institutional_repository.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_student_repository.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/auth_session.dart';
import 'package:seas_mobile/src/features/exams/data/repositories/drift_exam_repository.dart';
import 'package:seas_mobile/src/features/omr_grading/data/repositories/drift_submission_repository.dart';
import 'package:seas_mobile/src/features/omr_grading/domain/entities/omr_grading_models.dart';
import 'package:seas_mobile/src/features/pilot_ops/data/repositories/drift_pilot_operations_repository.dart';
import 'package:seas_mobile/src/features/portal/data/student_guardian_portal_service.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';
import 'package:seas_mobile/src/features/stage2_integration/data/repositories/drift_stage2_integration_repository.dart';
import 'package:seas_mobile/src/infrastructure/backends/supabase/supabase_backend_adapter.dart';
import 'package:seas_mobile/src/sync/data/supabase_rest_gateway.dart';
import 'package:seas_mobile/src/sync/data/sync_coordinator.dart';

/// Real Supabase PostgreSQL column allow-list (Rev 5 + Stage A + Pilot + Stage 2 + Stage 3)
/// verifying that NO Drift outbox mutation emits an unknown column (PGRST204 prevention).
const Map<String, Set<String>> kSupabaseTableColumnAllowList = <String, Set<String>>{
  'student_fee_accounts': <String>{
    'id', 'institution_id', 'student_id', 'academic_year_id', 'currency_code',
    'total_charged', 'total_discounts', 'total_paid', 'balance_due',
    'account_status', 'is_exempted', 'exemption_reason', 'created_at', 'updated_at',
  },
  'student_fee_charges': <String>{
    'id', 'institution_id', 'account_id', 'student_id', 'academic_year_id',
    'fee_category_id', 'description', 'gross_amount', 'discount_amount', 'due_date',
    'idempotency_key', 'target_scope', 'target_academic_unit_id', 'created_by',
    'created_at', 'updated_at', 'deleted_at',
  },
  'student_fee_payments': <String>{
    'id', 'institution_id', 'account_id', 'student_id', 'amount', 'currency_code',
    'payment_method', 'payment_status', 'receipt_number', 'bank_name',
    'transfer_reference', 'recorded_by', 'verified_by', 'verified_at',
    'rejection_reason', 'idempotency_key', 'notes', 'paid_at', 'created_at', 'updated_at',
  },
  'timetable_slots': <String>{
    'id', 'institution_id', 'academic_year_id', 'term_id', 'academic_unit_id',
    'subject_id', 'teacher_id', 'teacher_profile_id', 'day_of_week', 'period_number',
    'start_time', 'end_time', 'room_name', 'is_active', 'created_at', 'updated_at', 'deleted_at',
  },
  'attendance_sessions': <String>{
    'id', 'institution_id', 'academic_year_id', 'academic_unit_id', 'attendance_mode',
    'timetable_slot_id', 'subject_id', 'teacher_id', 'attendance_date',
    'approval_status', 'recorded_by', 'approved_by', 'approved_at', 'notes',
    'created_at', 'updated_at',
  },
  'daily_attendance': <String>{
    'id', 'institution_id', 'session_id', 'student_id', 'academic_unit_id',
    'attendance_date', 'status', 'reason', 'recorded_by', 'approval_status',
    'created_at', 'updated_at',
  },
  'lesson_attendance': <String>{
    'id', 'institution_id', 'session_id', 'timetable_slot_id', 'student_id',
    'academic_unit_id', 'subject_id', 'teacher_id', 'attendance_date', 'status',
    'inherited_from_daily', 'override_reason', 'recorded_by', 'approval_status',
    'created_at', 'updated_at',
  },
  'homework_assignments': <String>{
    'id', 'institution_id', 'academic_year_id', 'term_id', 'academic_unit_id',
    'subject_id', 'teacher_id', 'title', 'description', 'homework_type',
    'questions_json', 'max_score', 'due_at', 'allow_late_submission',
    'require_grade_approval', 'is_published', 'created_at', 'updated_at', 'deleted_at',
  },
  'homework_submissions': <String>{
    'id', 'institution_id', 'homework_id', 'student_id', 'completion_status',
    'grading_status', 'answers_json', 'attachment_storage_path', 'submitted_at',
    'awarded_score', 'auto_graded_score', 'teacher_feedback', 'graded_by',
    'graded_at', 'approved_by', 'approved_at', 'created_at', 'updated_at',
  },
  'student_notes': <String>{
    'id', 'institution_id', 'student_id', 'author_user_id', 'note_type',
    'privacy_level', 'title', 'body', 'created_at', 'updated_at', 'deleted_at',
  },
  'notifications': <String>{
    'id', 'institution_id', 'user_id', 'student_id', 'event_type', 'title',
    'body', 'deep_link_route', 'dedup_key', 'is_read', 'read_at', 'created_at',
  },
  'result_access_policies': <String>{
    'id', 'institution_id', 'policy_mode', 'min_arrears_amount', 'target_exam_ids',
    'banner_message_ar', 'banner_message_en', 'is_active', 'updated_by', 'created_at', 'updated_at',
  },
  'student_result_holds': <String>{
    'id', 'institution_id', 'student_id', 'exam_id', 'hold_status', 'reason',
    'created_by', 'released_by', 'released_at', 'created_at', 'updated_at',
  },
  'whatsapp_institution_configs': <String>{
    'id', 'institution_id', 'provider_mode', 'phone_number_id',
    'waba_id', 'display_phone', 'is_enabled', 'daily_rate_limit',
    'updated_by', 'created_at', 'updated_at',
  },
};

AuthSession _makeSession({
  required String userId,
  required String institutionId,
  required String role,
  String? accessToken = 'jwt-test-token',
  String? sessionKey = 'sess-win-01',
  String? linkedStudentId,
}) {
  return AuthSession(
    userId: userId,
    institutionId: institutionId,
    institutionCode: 'code-$institutionId',
    institutionName: 'School $institutionId',
    fullName: 'User $userId',
    email: '$userId@seas.edu',
    role: role,
    accessToken: accessToken,
    sessionKey: sessionKey,
    linkedStudentId: linkedStudentId,
  );
}

void main() {
  group('P0 (B1) — Outbox Schema Allow-List, 50-Row Batch Sync & Row-Level Failure Isolation', () {
    late AppDatabase db;
    late DriftStudentRepository studentRepo;
    late DriftInstitutionalRepository instRepo;
    late DriftPilotOperationsRepository pilotRepo;
    late DriftStage2IntegrationRepository s2Repo;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      studentRepo = DriftStudentRepository(db);
      instRepo = DriftInstitutionalRepository(db);
      pilotRepo = DriftPilotOperationsRepository(db);
      s2Repo = DriftStage2IntegrationRepository(db);

      await studentRepo.upsertInstitution(
        id: 'inst-b1',
        code: 'seas-b1',
        name: 'مدرسة التحقق B1',
        institutionType: 'SCHOOL',
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('All Drift Pilot & Stage 2 outbox payloads match real Supabase column allow-list', () async {
      final year = await instRepo.upsertAcademicYear(
        institutionId: 'inst-b1',
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final unit = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-b1',
        academicYearId: year.id,
        name: '10-A',
        unitLevel: 'section',
      );
      final subj = await instRepo.upsertSubject(
        institutionId: 'inst-b1',
        code: 'M10',
        name: 'الرياضيات',
      );
      final teacher = await s2Repo.createTeacherProfile(
        institutionId: 'inst-b1',
        fullName: 'أ. صالح',
        employeeCode: 'EMP-B1',
      );
      await instRepo.upsertTeacherAssignment(
        institutionId: 'inst-b1',
        teacherId: teacher.id,
        subjectId: subj.id,
        academicUnitId: unit.id,
        academicYearId: year.id,
      );
      final stu = await studentRepo.upsertStudent(
        institutionId: 'inst-b1',
        academicNumber: '2026001',
        fullName: 'أحمد علي',
        academicUnitId: unit.id,
      );

      final slot = await pilotRepo.upsertTimetableSlot(
        institutionId: 'inst-b1',
        academicYearId: year.id,
        academicUnitId: unit.id,
        subjectId: subj.id,
        teacherId: teacher.id,
        dayOfWeek: 0,
        periodNumber: 1,
        startTime: '08:00',
        endTime: '08:45',
      );
      await pilotRepo.deleteTimetableSlot(slot.id);

      final sess = await pilotRepo.createOrOpenAttendanceSession(
        institutionId: 'inst-b1',
        academicYearId: year.id,
        academicUnitId: unit.id,
        attendanceMode: 'daily',
        attendanceDateIso: '2026-12-24',
        recordedBy: teacher.id,
      );
      await pilotRepo.recordAttendanceStatus(
        institutionId: 'inst-b1',
        sessionId: sess.id,
        attendanceMode: 'daily',
        studentId: stu.id,
        academicUnitId: unit.id,
        attendanceDateIso: '2026-12-24',
        status: 'present',
        recordedBy: teacher.id,
      );

      final hw = await pilotRepo.createHomeworkAssignment(
        institutionId: 'inst-b1',
        academicYearId: year.id,
        academicUnitId: unit.id,
        subjectId: subj.id,
        teacherId: teacher.id,
        title: 'واجب 1',
        homeworkType: 'electronic',
      );
      final hwSub = await pilotRepo.submitHomework(
        institutionId: 'inst-b1',
        homeworkId: hw.id,
        studentId: stu.id,
        completionStatus: 'submitted',
        answers: const <String, dynamic>{'1': 'A'},
      );
      await pilotRepo.gradeHomeworkSubmission(
        submissionId: hwSub.id,
        awardedScore: 9.5,
        gradingStatus: 'approved',
        actorUserId: teacher.id,
      );

      await pilotRepo.addStudentNote(
        institutionId: 'inst-b1',
        studentId: stu.id,
        authorUserId: teacher.id,
        noteType: 'educational',
        privacyLevel: 'student_and_guardian',
        title: 'متابعة',
        body: 'ممتاز',
      );
      await pilotRepo.enqueueNotification(
        institutionId: 'inst-b1',
        userId: 'u-1',
        studentId: stu.id,
        eventType: 'homework',
        title: 'واجب',
        body: 'تم نشر واجب جديد',
      );
      final notifs = await pilotRepo.watchNotifications('inst-b1', 'u-1').first;
      await pilotRepo.markNotificationRead(notifs.first.id);

      final acct = await pilotRepo.upsertStudentFeeAccount(
        institutionId: 'inst-b1',
        studentId: stu.id,
        academicYearId: year.id,
        addChargeAmount: 100.0,
        actorUserId: 'acct-1',
      );
      await pilotRepo.recordTuitionPayment(
        institutionId: 'inst-b1',
        accountId: acct.id,
        studentId: stu.id,
        amount: 50.0,
        currencyCode: 'YER',
        paymentMethod: 'cash',
        recordedBy: 'acct-1',
      );
      await pilotRepo.saveResultAccessPolicy(
        institutionId: 'inst-b1',
        policyMode: 'custom_threshold',
        minArrearsAmount: 10.0,
        targetExamIds: const <String>[],
        bannerMessageAr: 'رسالة',
        bannerMessageEn: 'Message',
        isActive: true,
        actorUserId: 'owner-1',
      );
      await pilotRepo.setStudentResultHoldStatus(
        institutionId: 'inst-b1',
        studentId: stu.id,
        holdStatus: 'active',
        reason: 'arrears',
        actorUserId: 'owner-1',
      );
      await pilotRepo.saveWhatsappConfig(
        institutionId: 'inst-b1',
        providerMode: 'meta_cloud_api',
        isEnabled: false,
        dailyRateLimit: 500,
      );

      final outboxRows = await db.select(db.syncOutboxEntries).get();
      final seenTables = <String>{};
      for (final row in outboxRows) {
        final allowList = kSupabaseTableColumnAllowList[row.entityType];
        if (allowList == null) continue;
        seenTables.add(row.entityType);
        final payload = jsonDecode(row.payloadJson) as Map<String, dynamic>;
        for (final key in payload.keys) {
          expect(
            allowList.contains(key),
            isTrue,
            reason: 'Unknown column "$key" in outbox payload for table "${row.entityType}"',
          );
        }
        expect(row.institutionId, 'inst-b1');
      }

      expect(
        seenTables,
        containsAll(<String>[
          'timetable_slots',
          'attendance_sessions',
          'daily_attendance',
          'homework_assignments',
          'homework_submissions',
          'student_notes',
          'notifications',
          'student_fee_accounts',
          'student_fee_payments',
          'result_access_policies',
          'student_result_holds',
          'whatsapp_institution_configs',
        ]),
      );
    });

    test('50-row batch fee generation pushes accounts before charges, isolates 1 permanent failure, and is idempotent', () async {
      final year = await instRepo.upsertAcademicYear(
        institutionId: 'inst-b1',
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      await s2Repo.seedDefaultFeeCategories(institutionId: 'inst-b1', currencyCode: 'USD');
      final cat = (await s2Repo.watchFeeCategories('inst-b1').first).first;

      for (var i = 1; i <= 50; i++) {
        await studentRepo.upsertStudent(
          institutionId: 'inst-b1',
          academicNumber: '2026${i.toString().padLeft(4, '0')}',
          fullName: 'طالب رقم $i',
        );
      }

      final res1 = await s2Repo.generateBatchFeeCharges(
        institutionId: 'inst-b1',
        academicYearId: year.id,
        categoryId: cat.id,
        batchKey: 'BATCH-50-2026',
        amount: 250.0,
        createdBy: 'owner-1',
      );
      expect(res1.createdCount, 50);
      expect(res1.skippedCount, 0);

      // Re-run with identical batchKey -> 0 created, 50 skipped!
      final res2 = await s2Repo.generateBatchFeeCharges(
        institutionId: 'inst-b1',
        academicYearId: year.id,
        categoryId: cat.id,
        batchKey: 'BATCH-50-2026',
        amount: 250.0,
        createdBy: 'owner-1',
      );
      expect(res2.createdCount, 0);
      expect(res2.skippedCount, 50);

      // Verify every student_fee_charges payload obeys Supabase schema allow-list
      final chargeOutbox = await (db.select(db.syncOutboxEntries)
            ..where((t) => t.entityType.equals('student_fee_charges')))
          .get();
      expect(chargeOutbox.length, 50);
      final badChargeId = chargeOutbox[16].entityId; // Charge #17
      for (final row in chargeOutbox) {
        final payload = jsonDecode(row.payloadJson) as Map<String, dynamic>;
        for (final key in payload.keys) {
          expect(kSupabaseTableColumnAllowList['student_fee_charges']!.contains(key), isTrue);
        }
      }

      // Track push order + inject permanent 403 on charge #17 ONLY
      final pushedTablesOrder = <String>[];
      final syncedChargeIds = <String>{};
      final mockClient = MockClient((http.Request req) async {
        if (req.method == 'POST' && req.url.path.contains('/rest/v1/')) {
          final table = req.url.path.split('/rest/v1/').last;
          if (!pushedTablesOrder.contains(table)) pushedTablesOrder.add(table);
          final body = jsonDecode(req.body) as List<dynamic>;
          if (table == 'student_fee_charges') {
            final containsBad = body.any((r) => (r as Map<String, dynamic>)['id'] == badChargeId);
            if (containsBad) {
              return http.Response(
                jsonEncode(<String, dynamic>{'code': '42501', 'message': 'row-level security violation'}),
                403,
              );
            }
            for (final r in body) {
              syncedChargeIds.add((r as Map<String, dynamic>)['id'] as String);
            }
          }
          return http.Response('', 201);
        }
        return http.Response('[]', 200);
      });

      final gw = SupabaseRestGateway(
        httpClient: mockClient,
        baseUrl: 'https://example.supabase.co',
        publishableKey: 'anon-key',
      );
      final coord = SyncCoordinator(db: db, gateway: gw);
      final report = await coord.syncAll(
        _makeSession(userId: 'owner-1', institutionId: 'inst-b1', role: 'institution_owner'),
      );

      // Parent student_fee_accounts MUST be pushed before student_fee_charges
      expect(
        pushedTablesOrder.indexOf('student_fee_accounts'),
        lessThan(pushedTablesOrder.indexOf('student_fee_charges')),
      );
      // 49 charges succeeded while ONLY #17 moved to dead-letter!
      expect(syncedChargeIds.length, 49);
      expect(syncedChargeIds.contains(badChargeId), isFalse);
      expect(report.deadLetterCount, 1);

      final deadRows = await db.watchDeadOutboxEntries('inst-b1').first;
      expect(deadRows.length, 1);
      expect(deadRows.single.entityId, badChargeId);
      expect(deadRows.single.errorClass, 'permanent');
    });
  });

  group('P0 (B2/B3) — Server-Authoritative Workflows Online/Offline, Double-Reversal & SHA-256 Snapshot Hash', () {
    late AppDatabase db;
    late ActiveSessionHolder sessionHolder;
    late DriftStudentRepository studentRepo;
    late DriftInstitutionalRepository instRepo;
    late DriftExamRepository examRepo;
    late DriftSubmissionRepository subRepo;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      sessionHolder = ActiveSessionHolder();
      studentRepo = DriftStudentRepository(db);
      instRepo = DriftInstitutionalRepository(db);
      examRepo = DriftExamRepository(db);
      subRepo = DriftSubmissionRepository(db);

      await studentRepo.upsertInstitution(
        id: 'inst-s3',
        code: 'seas-s3',
        name: 'مدرسة الخادم',
        institutionType: 'SCHOOL',
      );
      sessionHolder.current = _makeSession(
        userId: 'owner-1',
        institutionId: 'inst-s3',
        role: 'institution_owner',
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('Offline sensitive actions stay pending_server_* and finalize ONLY after server confirms on reconnect', () async {
      var serverOnline = false;
      final invokedFunctions = <String>[];

      final mockClient = MockClient((http.Request req) async {
        if (req.url.path.contains('/functions/v1/')) {
          final fn = req.url.path.split('/functions/v1/').last;
          if (!serverOnline) {
            return http.Response(jsonEncode(<String, dynamic>{'error': '503 Service Unavailable'}), 503);
          }
          invokedFunctions.add(fn);
          if (fn == 'exam-create-version') {
            return http.Response(jsonEncode(<String, dynamic>{'exam_version_id': 'srv-ver-1', 'is_locked': true}), 201);
          }
          if (fn == 'tuition-verify-payment') {
            return http.Response(
              jsonEncode(<String, dynamic>{'result': <String, dynamic>{'receipt_number': 'RCP-SRV-001'}}),
              200,
            );
          }
          return http.Response(jsonEncode(<String, dynamic>{'ok': true}), 200);
        }
        if (req.method == 'POST') return http.Response('', 201);
        return http.Response('[]', 200);
      });

      final backend = SupabaseBackendAdapter(
        httpClient: mockClient,
        baseUrl: 'https://example.supabase.co',
        publishableKey: 'anon-key',
      ).asBackendGateway();

      final s2Repo = DriftStage2IntegrationRepository(
        db,
        gateway: backend,
        sessionHolder: sessionHolder,
      );
      final pilotRepo = DriftPilotOperationsRepository(
        db,
        gateway: backend,
        sessionHolder: sessionHolder,
      );

      final year = await instRepo.upsertAcademicYear(
        institutionId: 'inst-s3',
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final unit = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-s3',
        academicYearId: year.id,
        name: '10-A',
        unitLevel: 'section',
      );
      final stu = await studentRepo.upsertStudent(
        institutionId: 'inst-s3',
        academicNumber: '2026010',
        fullName: 'نادر حسن',
        academicUnitId: unit.id,
      );
      final exam = await examRepo.upsertExam(
        institutionId: 'inst-s3',
        createdBy: 'owner-1',
        title: 'اختبار الفيزياء',
        subjectName: 'الفيزياء',
        examDateIso: '2026-12-24',
        answerKeysByVersion: const <String, List<SheetQuestionSpec>>{
          'A': <SheetQuestionSpec>[
            SheetQuestionSpec(questionNumber: 1, type: OmrQuestionType.mcq, correctOption: '1', marks: 10),
          ],
        },
        defaultIdentityMode: SheetIdentityMode.studentIdBubbleGrid,
      );

      // 1. Offline Exam Version Creation -> stays draft (isLocked=false, serverConfirmed=false)!
      final draftVer = await s2Repo.createLockedExamVersionSnapshot(
        institutionId: 'inst-s3',
        examId: exam.id,
        versionCode: 'A',
        totalMarks: 10.0,
        frozenQuestions: const <Map<String, dynamic>>[
          <String, dynamic>{'question_type': 'MCQ', 'question_text': 'Q1', 'correct_answer': '1', 'max_marks': 10.0},
        ],
      );
      expect(draftVer.isLocked, isFalse);
      expect(draftVer.serverConfirmed, isFalse);
      expect(draftVer.snapshotHash, isNotNull);
      expect(await s2Repo.verifyExamVersionSnapshotIntegrity(draftVer.id), isTrue);

      // Tamper local snapshot JSON -> SHA-256 verification detects tampering!
      await (db.update(db.examVersionSnapshots)..where((t) => t.id.equals(draftVer.id))).write(
        const ExamVersionSnapshotsCompanion(questionsSnapshotJson: Value('[{"tampered":true}]')),
      );
      expect(await s2Repo.verifyExamVersionSnapshotIntegrity(draftVer.id), isFalse);

      // 2. Offline OMR Approve & Publish -> pending_server_approval & pending_server_publish!
      final sub = await subRepo.saveGradingResult(
        institutionId: 'inst-s3',
        examId: exam.id,
        studentId: stu.id,
        gradedBy: 'omr-1',
        gradingResult: OmrSheetGradingResult(
          engineName: 'test',
          qrPayload: null,
          resolvedStudentCode: '2026010',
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
          processingMs: 50,
          annotatedAuditImageJpeg: null,
          gradedAtUtc: DateTime.utc(2026, 12, 24),
          questionGrades: const <OmrQuestionGrade>[
            OmrQuestionGrade(
              questionNumber: 1,
              questionType: OmrQuestionType.mcq,
              detectedOption: '1',
              correctOption: '1',
              flag: OmrAnswerFlag.ok,
              maxMarks: 10,
              earnedMarks: 10,
              isCorrect: true,
              fillRatios: <String, double>{'1': 0.9},
            ),
          ],
        ),
      );
      await s2Repo.approveExamSubmission(institutionId: 'inst-s3', submissionId: sub.id, actorUserId: 'owner-1');
      await s2Repo.publishExamResults(institutionId: 'inst-s3', examId: exam.id, actorUserId: 'owner-1');

      final subOffline = await (db.select(db.submissions)..where((t) => t.id.equals(sub.id))).getSingle();
      final examOffline = await (db.select(db.exams)..where((t) => t.id.equals(exam.id))).getSingle();
      expect(subOffline.approvalStatus, 'pending_server_approval');
      expect(examOffline.status, 'pending_server_publish');

      // 3. Offline Attendance Approve -> pending_server_approval!
      final attSess = await pilotRepo.createOrOpenAttendanceSession(
        institutionId: 'inst-s3',
        academicYearId: year.id,
        academicUnitId: unit.id,
        attendanceMode: 'daily',
        attendanceDateIso: '2026-12-24',
        recordedBy: 'teacher-1',
      );
      await pilotRepo.approveAttendanceSessionAndNotify(sessionId: attSess.id, approvedBy: 'owner-1');
      final attOffline = await (db.select(db.attendanceSessions)..where((t) => t.id.equals(attSess.id))).getSingle();
      expect(attOffline.approvalStatus, 'pending_server_approval');

      // 4. Offline Tuition Reversal -> pending_server_reversal & balance UNCHANGED until server confirms!
      final acct = await pilotRepo.upsertStudentFeeAccount(
        institutionId: 'inst-s3',
        studentId: stu.id,
        academicYearId: year.id,
        addChargeAmount: 500,
        actorUserId: 'owner-1',
      );
      final pay = await pilotRepo.recordTuitionPayment(
        institutionId: 'inst-s3',
        accountId: acct.id,
        studentId: stu.id,
        amount: 200,
        currencyCode: 'YER',
        paymentMethod: 'cash',
        recordedBy: 'acct-1',
      );
      // Verify online first so payment is 'verified' (balance = 300)
      serverOnline = true;
      await pilotRepo.verifyTuitionPayment(
        paymentId: pay.id,
        verifierUserId: 'owner-1',
        isInstitutionOwner: true,
        approve: true,
      );
      expect((await pilotRepo.watchFeeAccounts('inst-s3').first).single.balanceDue, 300.0);

      // Now go offline and reverse -> balance stays 300.0, status = pending_server_reversal!
      serverOnline = false;
      await s2Repo.reverseVerifiedTuitionPayment(
        institutionId: 'inst-s3',
        paymentId: pay.id,
        actorUserId: 'owner-1',
        reason: 'Wrong amount',
      );
      final payPendingRev = await (db.select(db.studentFeePayments)..where((t) => t.id.equals(pay.id))).getSingle();
      expect(payPendingRev.paymentStatus, 'pending_server_reversal');
      expect((await pilotRepo.watchFeeAccounts('inst-s3').first).single.balanceDue, 300.0);

      // Re-attempting reversal while pending/reversed MUST FAIL (double-reversal protection)
      await expectLater(
        s2Repo.reverseVerifiedTuitionPayment(
          institutionId: 'inst-s3',
          paymentId: pay.id,
          actorUserId: 'owner-1',
          reason: 'Duplicate attempt',
        ),
        throwsA(isA<StateError>()),
      );

      // 5. Reconnect & Run SyncCoordinator -> all queued fn:* commands replay & finalize locally!
      serverOnline = true;
      final coord = SyncCoordinator(db: db, gateway: SupabaseRestGateway(backend: backend));
      await coord.syncAll(sessionHolder.current!);

      expect(invokedFunctions, containsAll(<String>[
        'exam-create-version',
        'results-approve-and-publish',
        'attendance-approve',
        'tuition-reverse-payment',
      ]));

      final subConfirmed = await (db.select(db.submissions)..where((t) => t.id.equals(sub.id))).getSingle();
      final examConfirmed = await (db.select(db.exams)..where((t) => t.id.equals(exam.id))).getSingle();
      final attConfirmed = await (db.select(db.attendanceSessions)..where((t) => t.id.equals(attSess.id))).getSingle();
      final payConfirmed = await (db.select(db.studentFeePayments)..where((t) => t.id.equals(pay.id))).getSingle();
      expect(subConfirmed.approvalStatus, 'approved');
      expect(examConfirmed.status, 'published');
      expect(attConfirmed.approvalStatus, 'approved');
      expect(payConfirmed.paymentStatus, 'reversed');
      expect((await pilotRepo.watchFeeAccounts('inst-s3').first).single.balanceDue, 500.0);
    });

    test('Server 403 permission denial is thrown immediately and NEVER queued offline', () async {
      final mockClient = MockClient((http.Request req) async {
        return http.Response(jsonEncode(<String, dynamic>{'error': 'FORBIDDEN: Missing permission'}), 403);
      });
      final backend = SupabaseBackendAdapter(
        httpClient: mockClient,
        baseUrl: 'https://example.supabase.co',
        publishableKey: 'anon-key',
      ).asBackendGateway();
      final s2Repo = DriftStage2IntegrationRepository(
        db,
        gateway: backend,
        sessionHolder: sessionHolder,
      );

      final exam = await examRepo.upsertExam(
        institutionId: 'inst-s3',
        createdBy: 'owner-1',
        title: 'اختبار محمي',
        subjectName: 'كيمياء',
        examDateIso: '2026-12-24',
        answerKeysByVersion: const <String, List<SheetQuestionSpec>>{
          'A': <SheetQuestionSpec>[
            SheetQuestionSpec(questionNumber: 1, type: OmrQuestionType.mcq, correctOption: '1', marks: 1),
          ],
        },
        defaultIdentityMode: SheetIdentityMode.studentIdBubbleGrid,
      );

      await expectLater(
        s2Repo.createLockedExamVersionSnapshot(
          institutionId: 'inst-s3',
          examId: exam.id,
          versionCode: 'A',
          totalMarks: 1.0,
          frozenQuestions: const <Map<String, dynamic>>[
            <String, dynamic>{'question_type': 'MCQ', 'question_text': 'Q1', 'correct_answer': '1', 'max_marks': 1.0},
          ],
        ),
        throwsA(isA<Exception>()),
      );

      final fnOutbox = await (db.select(db.syncOutboxEntries)
            ..where((t) => t.entityType.equals('fn:exam-create-version')))
          .get();
      expect(fnOutbox, isEmpty);
    });
  });

  group('P1/P2 — Multi-Institution Switch Isolation, Backoff/Dead-Letter & Two-Device Convergence', () {
    test('Switching institution NEVER pushes previous institution outbox rows or corrupts watermarks', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      final s2Repo = DriftStage2IntegrationRepository(db);
      await s2Repo.createTeacherProfile(institutionId: 'inst-A', fullName: 'معلم أ', employeeCode: 'A-1');
      await s2Repo.createTeacherProfile(institutionId: 'inst-B', fullName: 'معلم ب', employeeCode: 'B-1');

      final pushedByTenantHeader = <String, List<String>>{};
      final mockClient = MockClient((http.Request req) async {
        final instHeader = req.headers['x-seas-institution-id'] ?? 'NONE';
        if (req.method == 'POST' && req.url.path.contains('/rest/v1/teacher_profiles')) {
          final rows = jsonDecode(req.body) as List<dynamic>;
          for (final r in rows) {
            final rowInst = (r as Map<String, dynamic>)['institution_id'] as String;
            pushedByTenantHeader.putIfAbsent(instHeader, () => <String>[]).add(rowInst);
          }
          return http.Response('', 201);
        }
        return http.Response('[]', 200);
      });

      final coord = SyncCoordinator(
        db: db,
        gateway: SupabaseRestGateway(
          httpClient: mockClient,
          baseUrl: 'https://example.supabase.co',
          publishableKey: 'anon-key',
        ),
      );

      // Sync under Institution B -> ONLY inst-B rows pushed, inst-A skipped!
      final repB = await coord.syncAll(
        _makeSession(userId: 'u-multi', institutionId: 'inst-B', role: 'institution_admin'),
      );
      expect(repB.pushedOutboxCount, 1);
      expect(repB.skippedOtherTenantCount, 1);
      expect(pushedByTenantHeader['inst-B'], <String>['inst-B']);
      expect(await db.countPendingOutboxForInstitution('inst-A'), 1);
      expect(await db.countPendingOutboxForInstitution('inst-B'), 0);

      // Switch to Institution A -> inst-A rows pushed cleanly with inst-A header!
      final repA = await coord.syncAll(
        _makeSession(userId: 'u-multi', institutionId: 'inst-A', role: 'institution_admin'),
      );
      expect(repA.pushedOutboxCount, 1);
      expect(repA.skippedOtherTenantCount, 0);
      expect(pushedByTenantHeader['inst-A'], <String>['inst-A']);
      expect(await db.countPendingOutboxForInstitution('inst-A'), 0);
    });

    test('Exponential backoff skips until nextRetryAt and dead-letter can be retried after manual fix', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      final s2Repo = DriftStage2IntegrationRepository(db);
      await s2Repo.createTeacherProfile(institutionId: 'inst-bk', fullName: 'معلم اختبار', employeeCode: 'BK-1');

      var fakeNow = DateTime.utc(2026, 12, 24, 12, 0, 0);
      var statusCode = 503;

      final mockClient = MockClient((http.Request req) async {
        if (req.method == 'POST') {
          if (statusCode != 201) {
            return http.Response(jsonEncode(<String, dynamic>{'error': 'error $statusCode'}), statusCode);
          }
          return http.Response('', 201);
        }
        return http.Response('[]', 200);
      });

      final coord = SyncCoordinator(
        db: db,
        gateway: SupabaseRestGateway(
          httpClient: mockClient,
          baseUrl: 'https://example.supabase.co',
          publishableKey: 'anon-key',
        ),
        clock: () => fakeNow,
      );
      final sess = _makeSession(userId: 'u-bk', institutionId: 'inst-bk', role: 'institution_admin');

      // 1st attempt: 503 transient -> nextRetryAt = +5s
      final r1 = await coord.syncAll(sess, respectBackoff: true);
      expect(r1.failedCount, 1);
      expect(r1.deadLetterCount, 0);

      // Immediate retry with respectBackoff=true -> skipped (0 attempted)
      statusCode = 201;
      final r2 = await coord.syncAll(sess, respectBackoff: true);
      expect(r2.pushedOutboxCount, 0);

      // Advance clock by 6s -> succeeds!
      fakeNow = fakeNow.add(const Duration(seconds: 6));
      final r3 = await coord.syncAll(sess, respectBackoff: true);
      expect(r3.pushedOutboxCount, 1);

      // Permanent 403 -> dead-lettered immediately, retryable via retryDeadOutboxEntry
      await s2Repo.createTeacherProfile(institutionId: 'inst-bk', fullName: 'معلم 403', employeeCode: 'BK-2');
      statusCode = 403;
      final r4 = await coord.syncAll(sess, respectBackoff: true);
      expect(r4.deadLetterCount, 1);
      final dead = await db.watchDeadOutboxEntries('inst-bk').first;
      expect(dead.length, 1);

      await db.retryDeadOutboxEntry(dead.single.id);
      statusCode = 201;
      final r5 = await coord.syncAll(sess, respectBackoff: true);
      expect(r5.pushedOutboxCount, 1);
      expect(await db.watchDeadOutboxEntries('inst-bk').first, isEmpty);
    });

    test('Two-device convergence: Device 1 pushes full school dataset and empty Device 2 pulls identical state', () async {
      final db1 = AppDatabase.forTesting(NativeDatabase.memory());
      final db2 = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db1.close);
      addTearDown(db2.close);

      // Shared simulated Supabase backend storing rows per table
      final cloudStore = <String, Map<String, Map<String, dynamic>>>{};

      MockClient createCloudClient() => MockClient((http.Request req) async {
            final pathAfter = req.url.path.split('/rest/v1/').last;
            if (req.method == 'POST') {
              final rows = jsonDecode(req.body) as List<dynamic>;
              final tbl = cloudStore.putIfAbsent(pathAfter, () => <String, Map<String, dynamic>>{});
              for (final r in rows) {
                final map = Map<String, dynamic>.from(r as Map<String, dynamic>);
                tbl[map['id'] as String] = map;
              }
              return http.Response('', 201);
            }
            if (req.method == 'GET') {
              final tbl = cloudStore[pathAfter];
              if (tbl == null) return http.Response('[]', 200);
              return http.Response.bytes(
                utf8.encode(jsonEncode(tbl.values.toList())),
                200,
                headers: const <String, String>{'content-type': 'application/json; charset=utf-8'},
              );
            }
            return http.Response('[]', 200);
          });

      // Populate Device 1
      final stuRepo1 = DriftStudentRepository(db1);
      final instRepo1 = DriftInstitutionalRepository(db1);
      final s2Repo1 = DriftStage2IntegrationRepository(db1);
      final pilotRepo1 = DriftPilotOperationsRepository(db1);

      await stuRepo1.upsertInstitution(id: 'inst-conv', code: 'conv', name: 'مدرسة التزامن', institutionType: 'SCHOOL');
      final year = await instRepo1.upsertAcademicYear(
        institutionId: 'inst-conv',
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final unit = await instRepo1.upsertAcademicUnit(
        institutionId: 'inst-conv',
        academicYearId: year.id,
        name: 'الصف التاسع - أ',
        unitLevel: 'section',
      );
      final subj = await instRepo1.upsertSubject(institutionId: 'inst-conv', code: 'SCI9', name: 'العلوم');
      final teacher = await s2Repo1.createTeacherProfile(
        institutionId: 'inst-conv',
        fullName: 'أ. سامي',
        employeeCode: 'T-901',
      );
      await instRepo1.upsertTeacherAssignment(
        institutionId: 'inst-conv',
        teacherId: teacher.id,
        subjectId: subj.id,
        academicUnitId: unit.id,
        academicYearId: year.id,
      );
      final stu = await stuRepo1.upsertStudent(
        institutionId: 'inst-conv',
        academicNumber: '2026999',
        fullName: 'يوسف خالد',
        academicUnitId: unit.id,
      );
      await pilotRepo1.upsertTimetableSlot(
        institutionId: 'inst-conv',
        academicYearId: year.id,
        academicUnitId: unit.id,
        subjectId: subj.id,
        teacherId: teacher.id,
        dayOfWeek: 1,
        periodNumber: 2,
        startTime: '08:45',
        endTime: '09:30',
      );
      final attSess = await pilotRepo1.createOrOpenAttendanceSession(
        institutionId: 'inst-conv',
        academicYearId: year.id,
        academicUnitId: unit.id,
        attendanceMode: 'daily',
        attendanceDateIso: '2026-12-24',
        recordedBy: teacher.id,
      );
      await pilotRepo1.recordAttendanceStatus(
        institutionId: 'inst-conv',
        sessionId: attSess.id,
        attendanceMode: 'daily',
        studentId: stu.id,
        academicUnitId: unit.id,
        attendanceDateIso: '2026-12-24',
        status: 'late',
        recordedBy: teacher.id,
      );
      await pilotRepo1.addStudentNote(
        institutionId: 'inst-conv',
        studentId: stu.id,
        authorUserId: teacher.id,
        noteType: 'educational',
        privacyLevel: 'student_and_guardian',
        title: 'تقدير',
        body: 'مشاركة ممتازة',
      );
      await pilotRepo1.enqueueNotification(
        institutionId: 'inst-conv',
        userId: 'u-parent',
        studentId: stu.id,
        eventType: 'note',
        title: 'ملاحظة جديدة',
        body: 'تمت إضافة ملاحظة',
      );

      final sess = _makeSession(userId: 'owner-1', institutionId: 'inst-conv', role: 'institution_owner');
      final coord1 = SyncCoordinator(
        db: db1,
        gateway: SupabaseRestGateway(
          httpClient: createCloudClient(),
          baseUrl: 'https://example.supabase.co',
          publishableKey: 'anon-key',
        ),
      );
      final repPush = await coord1.syncAll(sess);
      expect(repPush.failedCount, 0);
      expect(repPush.pushedOutboxCount, greaterThanOrEqualTo(11));

      // Device 2 starts completely empty and pulls!
      final coord2 = SyncCoordinator(
        db: db2,
        gateway: SupabaseRestGateway(
          httpClient: createCloudClient(),
          baseUrl: 'https://example.supabase.co',
          publishableKey: 'anon-key',
        ),
      );
      final repPull = await coord2.syncAll(sess);
      expect(repPull.failedCount, 0);
      expect(repPull.pulledRemoteCount, greaterThanOrEqualTo(11));

      expect((await db2.select(db2.students).get()).single.fullName, 'يوسف خالد');
      expect((await db2.select(db2.teacherProfiles).get()).single.fullName, 'أ. سامي');
      expect((await db2.select(db2.timetableSlots).get()).length, 1);
      expect((await db2.select(db2.attendanceEntries).get()).single.status, 'late');
      expect((await db2.select(db2.studentNotes).get()).single.title, 'تقدير');
      expect((await db2.select(db2.appNotifications).get()).single.title, 'ملاحظة جديدة');
    });
  });

  group('P1/P2 (B5 & Privacy) — Teacher Eligibility Enforcement & Student/Guardian Visibility Guards', () {
    test('upsertTimetableSlot, createHomeworkAssignment & gradeHomeworkSubmission enforce active teacher assignment', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      final instRepo = DriftInstitutionalRepository(db);
      final s2Repo = DriftStage2IntegrationRepository(db);
      final pilotRepo = DriftPilotOperationsRepository(db);

      final year = await instRepo.upsertAcademicYear(
        institutionId: 'inst-b5',
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final unitA = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-b5',
        academicYearId: year.id,
        name: '10-A',
        unitLevel: 'section',
      );
      final unitB = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-b5',
        academicYearId: year.id,
        name: '10-B',
        unitLevel: 'section',
      );
      final subj = await instRepo.upsertSubject(institutionId: 'inst-b5', code: 'AR10', name: 'اللغة العربية');
      final teacher = await s2Repo.createTeacherProfile(institutionId: 'inst-b5', fullName: 'أ. خالد');

      // 1. Unassigned owner/teacher MUST be blocked in timetable
      await expectLater(
        pilotRepo.upsertTimetableSlot(
          institutionId: 'inst-b5',
          academicYearId: year.id,
          academicUnitId: unitA.id,
          subjectId: subj.id,
          teacherId: 'owner-without-profile',
          dayOfWeek: 0,
          periodNumber: 1,
          startTime: '08:00',
          endTime: '08:45',
        ),
        throwsA(isA<StateError>()),
      );

      // 2. Assign teacher ONLY to unitA -> unitB MUST be blocked!
      await instRepo.upsertTeacherAssignment(
        institutionId: 'inst-b5',
        teacherId: teacher.id,
        subjectId: subj.id,
        academicUnitId: unitA.id,
        academicYearId: year.id,
      );
      await expectLater(
        pilotRepo.createHomeworkAssignment(
          institutionId: 'inst-b5',
          academicYearId: year.id,
          academicUnitId: unitB.id,
          subjectId: subj.id,
          teacherId: teacher.id,
          title: 'واجب خارج النطاق',
          homeworkType: 'electronic',
          enforceTeacherScope: true,
        ),
        throwsA(isA<StateError>()),
      );

      // Assigned unitA succeeds; grading by another unassigned teacher is blocked!
      final hw = await pilotRepo.createHomeworkAssignment(
        institutionId: 'inst-b5',
        academicYearId: year.id,
        academicUnitId: unitA.id,
        subjectId: subj.id,
        teacherId: teacher.id,
        title: 'واجب ضمن النطاق',
        homeworkType: 'electronic',
        enforceTeacherScope: true,
      );
      final sub = await pilotRepo.submitHomework(
        institutionId: 'inst-b5',
        homeworkId: hw.id,
        studentId: 'stu-1',
        completionStatus: 'submitted',
        answers: const <String, dynamic>{'1': 'T'},
      );
      await expectLater(
        pilotRepo.gradeHomeworkSubmission(
          submissionId: sub.id,
          awardedScore: 10,
          gradingStatus: 'graded',
          actorUserId: 'unassigned-teacher',
          enforceTeacherScope: true,
        ),
        throwsA(isA<StateError>()),
      );
      final graded = await pilotRepo.gradeHomeworkSubmission(
        submissionId: sub.id,
        awardedScore: 9,
        gradingStatus: 'graded',
        actorUserId: teacher.id,
        enforceTeacherScope: true,
      );
      expect(graded.awardedScore, 9);
    });

    test('Private notes hidden from students/guardians & Guardian Portal honors can_view_results=false', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      final pilotRepo = DriftPilotOperationsRepository(db);
      await pilotRepo.addStudentNote(
        institutionId: 'inst-p',
        studentId: 'stu-p1',
        authorUserId: 't-1',
        noteType: 'behavioral',
        privacyLevel: 'staff_only',
        title: 'ملاحظة خاصة بالمعلمين',
        body: 'سرية',
      );
      await pilotRepo.addStudentNote(
        institutionId: 'inst-p',
        studentId: 'stu-p1',
        authorUserId: 't-1',
        noteType: 'general',
        privacyLevel: 'admin_only',
        title: 'ملاحظة إدارية حساسة',
        body: 'سرية جداً',
      );
      await pilotRepo.addStudentNote(
        institutionId: 'inst-p',
        studentId: 'stu-p1',
        authorUserId: 't-1',
        noteType: 'educational',
        privacyLevel: 'student_and_guardian',
        title: 'ملاحظة عامة لولي الأمر',
        body: 'مسموح بعرضها',
      );

      final portalNotes = await pilotRepo
          .watchStudentNotes('inst-p', studentId: 'stu-p1', guardianOrStudentOnly: true, isStudentRole: true)
          .first;
      expect(portalNotes.length, 1);
      expect(portalNotes.single.title, 'ملاحظة عامة لولي الأمر');

      // Guardian with can_view_results=false MUST NOT even query student_exam_results!
      final requestedTables = <String>[];
      final mockClient = MockClient((http.Request req) async {
        final table = req.url.path.split('/rest/v1/').last;
        requestedTables.add(table);
        if (table == 'student_guardians') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(<Map<String, dynamic>>[
                <String, dynamic>{
                  'student_id': 'stu-p1',
                  'relationship_type': 'father',
                  'can_view_results': false,
                  'can_view_schedule': false,
                  'can_receive_announcements': false,
                  'students': <String, dynamic>{
                    'id': 'stu-p1',
                    'academic_number': '2026500',
                    'full_name': 'طارق',
                    'enrollment_status': 'active',
                  },
                },
              ]),
            ),
            200,
            headers: const <String, String>{'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('[]', 200);
      });

      final portal = StudentGuardianPortalService(
        db: db,
        backend: SupabaseBackendAdapter(
          httpClient: mockClient,
          baseUrl: 'https://example.supabase.co',
          publishableKey: 'anon-key',
        ).asBackendGateway(),
      );
      final snap = await portal.loadPortalSnapshot(
        session: _makeSession(userId: 'guard-1', institutionId: 'inst-p', role: 'guardian'),
      );
      expect(snap.linkedStudents.length, 1);
      expect(snap.publishedResults, isEmpty);
      expect(snap.schedules, isEmpty);
      expect(snap.announcements, isEmpty);
      expect(requestedTables, isNot(contains('student_exam_results')));
      expect(requestedTables, isNot(contains('student_exam_assignments')));
      expect(requestedTables, isNot(contains('announcements')));
    });
  });
}
