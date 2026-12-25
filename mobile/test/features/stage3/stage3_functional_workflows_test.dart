import 'dart:convert';

import 'package:drift/drift.dart' hide isNull;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_institutional_repository.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_student_repository.dart';
import 'package:seas_mobile/src/features/auth/data/repositories/drift_user_management_repository.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/auth_session.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/rbac_permissions.dart';
import 'package:seas_mobile/src/features/exams/data/repositories/drift_exam_repository.dart';
import 'package:seas_mobile/src/features/omr_grading/data/repositories/drift_submission_repository.dart';
import 'package:seas_mobile/src/features/omr_grading/domain/entities/omr_grading_models.dart';
import 'package:seas_mobile/src/features/pilot_ops/data/repositories/drift_pilot_operations_repository.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';
import 'package:seas_mobile/src/features/stage2_integration/data/repositories/drift_stage2_integration_repository.dart';
import 'package:seas_mobile/src/sync/data/supabase_rest_gateway.dart';
import 'package:seas_mobile/src/sync/data/sync_coordinator.dart';

void main() {
  late AppDatabase db;
  late DriftStage2IntegrationRepository s2Repo;
  late DriftInstitutionalRepository instRepo;
  late DriftStudentRepository studentRepo;
  late DriftUserManagementRepository userRepo;
  late DriftPilotOperationsRepository pilotRepo;
  late DriftExamRepository examRepo;
  late DriftSubmissionRepository subRepo;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    s2Repo = DriftStage2IntegrationRepository(db);
    instRepo = DriftInstitutionalRepository(db);
    studentRepo = DriftStudentRepository(db);
    userRepo = DriftUserManagementRepository(db);
    pilotRepo = DriftPilotOperationsRepository(db);
    examRepo = DriftExamRepository(db);
    subRepo = DriftSubmissionRepository(db);

    await studentRepo.upsertInstitution(
      id: 'inst-s3',
      code: 'seas-s3',
      name: 'مدرسة SEAS المرحلة الثالثة',
      institutionType: 'SCHOOL',
      academicYear: '2026-2027',
      feesEnabled: true,
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('Stage 3 — Teachers, Assignments & Timetable Eligibility', () {
    test('teacher linking validates tenant and role, repairs assignment/timetable relationships, and is idempotent', () async {
      final year = await instRepo.upsertAcademicYear(
        institutionId: 'inst-s3',
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final subject = await instRepo.upsertSubject(
        institutionId: 'inst-s3',
        code: 'LINK-MATH',
        name: 'الرياضيات',
      );
      final unit = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-s3',
        academicYearId: year.id,
        name: 'الصف الأول - أ',
        unitLevel: 'section',
      );
      final profile = await s2Repo.createTeacherProfile(
        institutionId: 'inst-s3',
        fullName: 'أ. معلم الربط',
        employeeCode: 'LINK-001',
      );

      final assignment = await instRepo.upsertTeacherAssignment(
        institutionId: 'inst-s3',
        teacherId: profile.id,
        subjectId: subject.id,
        academicUnitId: unit.id,
        academicYearId: year.id,
      );
      var assignmentOutbox = await (db.select(db.syncOutboxEntries)
            ..where((t) =>
                t.entityType.equals('teacher_assignments') &
                t.entityId.equals(assignment.id)))
          .getSingle();
      var assignmentPayload = jsonDecode(assignmentOutbox.payloadJson) as Map<String, dynamic>;
      expect(assignmentPayload['teacher_id'], isNull);
      expect(assignmentPayload['teacher_profile_id'], profile.id);

      final slot = await pilotRepo.upsertTimetableSlot(
        institutionId: 'inst-s3',
        academicYearId: year.id,
        academicUnitId: unit.id,
        subjectId: subject.id,
        teacherId: profile.id,
        dayOfWeek: 1,
        periodNumber: 1,
        startTime: '08:00',
        endTime: '08:45',
      );
      var slotOutbox = await (db.select(db.syncOutboxEntries)
            ..where((t) =>
                t.entityType.equals('timetable_slots') &
                t.entityId.equals(slot.id)))
          .getSingle();
      var slotPayload = jsonDecode(slotOutbox.payloadJson) as Map<String, dynamic>;
      expect(slotPayload['teacher_id'], isNull);
      expect(slotPayload['teacher_profile_id'], profile.id);

      final localTeacherUser = await userRepo.upsertUser(
        institutionId: 'inst-s3',
        fullName: 'حساب المعلم',
        emailOrUsername: 'link.teacher@seas.example',
        role: AppRole.teacher,
        newLocalPin: 'Teacher#2026',
      );
      final linked = await s2Repo.linkTeacherProfileToUser(
        institutionId: 'inst-s3',
        teacherProfileId: profile.id,
        userId: localTeacherUser.id,
      );
      expect(linked.userId, localTeacherUser.id);

      final linkedAgain = await s2Repo.linkTeacherProfileToUser(
        institutionId: 'inst-s3',
        teacherProfileId: profile.id,
        userId: localTeacherUser.id,
      );
      expect(linkedAgain.userId, localTeacherUser.id);

      final assignmentRow = await (db.select(db.teacherAssignments)
            ..where((t) => t.id.equals(assignment.id)))
          .getSingle();
      expect(assignmentRow.teacherId, localTeacherUser.id);
      assignmentOutbox = await (db.select(db.syncOutboxEntries)
            ..where((t) =>
                t.entityType.equals('teacher_assignments') &
                t.entityId.equals(assignment.id)))
          .getSingle();
      assignmentPayload = jsonDecode(assignmentOutbox.payloadJson) as Map<String, dynamic>;
      expect(assignmentPayload['teacher_id'], localTeacherUser.id);
      expect(assignmentPayload['teacher_profile_id'], profile.id);

      final slotRow = await (db.select(db.timetableSlots)
            ..where((t) => t.id.equals(slot.id)))
          .getSingle();
      expect(slotRow.teacherId, localTeacherUser.id);
      slotOutbox = await (db.select(db.syncOutboxEntries)
            ..where((t) =>
                t.entityType.equals('timetable_slots') &
                t.entityId.equals(slot.id)))
          .getSingle();
      slotPayload = jsonDecode(slotOutbox.payloadJson) as Map<String, dynamic>;
      expect(slotPayload['teacher_id'], localTeacherUser.id);
      expect(slotPayload['teacher_profile_id'], profile.id);

      final secondProfile = await s2Repo.createTeacherProfile(
        institutionId: 'inst-s3',
        fullName: 'أ. معلم آخر',
        employeeCode: 'LINK-002',
      );
      await expectLater(
        s2Repo.linkTeacherProfileToUser(
          institutionId: 'inst-s3',
          teacherProfileId: secondProfile.id,
          userId: localTeacherUser.id,
        ),
        throwsA(isA<StateError>()),
      );

      final studentUser = await userRepo.upsertUser(
        institutionId: 'inst-s3',
        fullName: 'حساب طالب',
        emailOrUsername: 'link.student@seas.example',
        role: AppRole.student,
        newLocalPin: 'Student#2026',
      );
      await expectLater(
        s2Repo.linkTeacherProfileToUser(
          institutionId: 'inst-s3',
          teacherProfileId: secondProfile.id,
          userId: studentUser.id,
        ),
        throwsA(isA<StateError>()),
      );

      await studentRepo.upsertInstitution(
        id: 'inst-other',
        code: 'seas-other',
        name: 'مؤسسة أخرى',
        institutionType: 'SCHOOL',
      );
      final foreignTeacher = await userRepo.upsertUser(
        institutionId: 'inst-other',
        fullName: 'حساب معلم خارجي',
        emailOrUsername: 'foreign.teacher@seas.example',
        role: AppRole.teacher,
        newLocalPin: 'Foreign#2026',
      );
      await expectLater(
        s2Repo.linkTeacherProfileToUser(
          institutionId: 'inst-s3',
          teacherProfileId: secondProfile.id,
          userId: foreignTeacher.id,
        ),
        throwsA(isA<StateError>()),
      );

      // Repair a partially linked profile left by an older offline client:
      // profile.user_id was saved, but assignments still carry the profile ID.
      final legacyProfile = await s2Repo.createTeacherProfile(
        institutionId: 'inst-s3',
        fullName: 'أ. ربط من إصدار سابق',
        employeeCode: 'LINK-003',
      );
      final legacyAssignment = await instRepo.upsertTeacherAssignment(
        institutionId: 'inst-s3',
        teacherId: legacyProfile.id,
        subjectId: subject.id,
        academicUnitId: unit.id,
        academicYearId: year.id,
      );
      final legacySlot = await pilotRepo.upsertTimetableSlot(
        institutionId: 'inst-s3',
        academicYearId: year.id,
        academicUnitId: unit.id,
        subjectId: subject.id,
        teacherId: legacyProfile.id,
        dayOfWeek: 2,
        periodNumber: 2,
        startTime: '09:00',
        endTime: '09:45',
      );
      final legacyUser = await userRepo.upsertUser(
        institutionId: 'inst-s3',
        fullName: 'حساب المعلم القديم',
        emailOrUsername: 'legacy.teacher@seas.example',
        role: AppRole.teacher,
        newLocalPin: 'Legacy#2026',
      );
      await (db.update(db.teacherProfiles)
            ..where((row) => row.id.equals(legacyProfile.id)))
          .write(TeacherProfilesCompanion(userId: Value(legacyUser.id)));

      final repaired = await s2Repo.linkTeacherProfileToUser(
        institutionId: 'inst-s3',
        teacherProfileId: legacyProfile.id,
        userId: legacyUser.id,
      );
      expect(repaired.userId, legacyUser.id);

      final repairedAssignment = await (db.select(db.teacherAssignments)
            ..where((row) => row.id.equals(legacyAssignment.id)))
          .getSingle();
      expect(repairedAssignment.teacherId, legacyUser.id);

      final repairedSlot = await (db.select(db.timetableSlots)
            ..where((row) => row.id.equals(legacySlot.id)))
          .getSingle();
      expect(repairedSlot.teacherId, legacyUser.id);
    });

    test('Teacher created without account, prevents duplicates, supports pause/activate & eligible slot filtering', () async {
      final year = await instRepo.upsertAcademicYear(
        institutionId: 'inst-s3',
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final subjMath = await instRepo.upsertSubject(
        institutionId: 'inst-s3',
        code: 'MATH10',
        name: 'الرياضيات',
      );
      final unit10A = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-s3',
        academicYearId: year.id,
        name: 'الصف العاشر - أ',
        unitLevel: 'section',
      );

      final teacher = await s2Repo.createTeacherProfile(
        institutionId: 'inst-s3',
        fullName: 'أ. عبد الله الحربي',
        employeeCode: 'EMP-501',
        specialization: 'رياضيات',
        phone: '+967777000111',
        email: 'abdullah@school.edu',
      );
      expect(teacher.hasLinkedAccount, isFalse);

      // Duplicate employee number MUST be blocked
      await expectLater(
        s2Repo.createTeacherProfile(
          institutionId: 'inst-s3',
          fullName: 'أ. مكرر',
          employeeCode: 'EMP-501',
        ),
        throwsA(isA<StateError>()),
      );

      // Assign teacher to (unit10A, subjMath, year)
      final assign = await instRepo.upsertTeacherAssignment(
        institutionId: 'inst-s3',
        teacherId: teacher.id,
        subjectId: subjMath.id,
        academicUnitId: unit10A.id,
        academicYearId: year.id,
      );

      // Eligible teachers returns ONLY this active assigned teacher (no owners/admins!)
      final eligible1 = await s2Repo.listEligibleTeachersForSlot(
        institutionId: 'inst-s3',
        academicUnitId: unit10A.id,
        subjectId: subjMath.id,
        academicYearId: year.id,
      );
      expect(eligible1.length, 1);
      expect(eligible1.first.id, teacher.id);

      // Pause assignment -> teacher is NO LONGER eligible for new timetable slots!
      await s2Repo.setTeacherAssignmentActiveState(
        institutionId: 'inst-s3',
        assignmentId: assign.id,
        isActive: false,
        actorUserId: 'admin-1',
        reason: 'Temporary leave',
      );
      final eligiblePaused = await s2Repo.listEligibleTeachersForSlot(
        institutionId: 'inst-s3',
        academicUnitId: unit10A.id,
        subjectId: subjMath.id,
        academicYearId: year.id,
      );
      expect(eligiblePaused, isEmpty);

      // Seed 7-period bell schedule + break
      await s2Repo.seedDefaultSevenPeriodBellSchedule(
        institutionId: 'inst-s3',
        academicYearId: year.id,
      );
      final bells = await s2Repo.watchBellSchedules('inst-s3', academicYearId: year.id).first;
      expect(bells.length, 8); // 7 periods + 1 break
    });
  });

  group('Stage 3 — Students, Fee Categories, Idempotent Batch Charges & Audited Reversal', () {
    test('Full financial lifecycle: category -> batch charge -> payment -> verify -> audited reversal', () async {
      final year = await instRepo.upsertAcademicYear(
        institutionId: 'inst-s3',
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final stu = await studentRepo.upsertStudent(
        institutionId: 'inst-s3',
        academicNumber: '2026901',
        seatingNumber: 'S-901',
        fullName: 'محمد سالم',
        classSection: '10-A',
      );

      await s2Repo.seedDefaultFeeCategories(institutionId: 'inst-s3', currencyCode: 'USD');
      final cats = await s2Repo.watchFeeCategories('inst-s3').first;
      expect(cats.length, 5);

      // Idempotent batch generation (2nd call creates 0 duplicates!)
      final b1 = await s2Repo.generateBatchFeeCharges(
        institutionId: 'inst-s3',
        academicYearId: year.id,
        categoryId: cats.first.id,
        batchKey: '2026-REG',
        amount: 500.0,
        createdBy: 'owner-1',
      );
      expect(b1.createdCount, 1);
      final b2 = await s2Repo.generateBatchFeeCharges(
        institutionId: 'inst-s3',
        academicYearId: year.id,
        categoryId: cats.first.id,
        batchKey: '2026-REG',
        amount: 500.0,
        createdBy: 'owner-1',
      );
      expect(b2.createdCount, 0);
      expect(b2.skippedCount, 1);

      final accts = await pilotRepo.watchFeeAccounts('inst-s3').first;
      expect(accts.single.balanceDue, 500.0);

      // Record & Verify payment -> balance drops to 300.0
      final pay = await pilotRepo.recordTuitionPayment(
        institutionId: 'inst-s3',
        accountId: accts.single.id,
        studentId: stu.id,
        amount: 200.0,
        currencyCode: 'USD',
        paymentMethod: 'cash',
        recordedBy: 'acct-1',
      );
      await pilotRepo.verifyTuitionPayment(
        paymentId: pay.id,
        verifierUserId: 'owner-1',
        isInstitutionOwner: true,
        approve: true,
      );
      final afterVerify = await pilotRepo.watchFeeAccounts('inst-s3').first;
      expect(afterVerify.single.balanceDue, 300.0);

      // Audited reversal restores balance to 500.0 WITHOUT deleting payment & writes audit log!
      await s2Repo.reverseVerifiedTuitionPayment(
        institutionId: 'inst-s3',
        paymentId: pay.id,
        actorUserId: 'owner-1',
        reason: 'Wrong amount entered on cash receipt',
      );
      final afterReverse = await pilotRepo.watchFeeAccounts('inst-s3').first;
      expect(afterReverse.single.balanceDue, 500.0);

      final logs = await db.select(db.localAuditLogs).get();
      expect(logs.any((l) => l.action == 'TUITION_PAYMENT_REVERSED'), isTrue);
    });
  });

  group('Stage 3 — Multi-Version Exam Snapshots & OMR Review/Approve/Publish Separation', () {
    test('Multi-version snapshot immutability + blocks approval/publish before human review', () async {
      final stu = await studentRepo.upsertStudent(
        institutionId: 'inst-s3',
        academicNumber: '2026902',
        fullName: 'سارة أحمد',
      );
      final exam = await examRepo.upsertExam(
        institutionId: 'inst-s3',
        createdBy: 'teacher-1',
        title: 'اختبار الرياضيات الموحد',
        subjectName: 'الرياضيات',
        examDateIso: '2026-12-23',
        answerKeysByVersion: <String, List<SheetQuestionSpec>>{
          'A': const <SheetQuestionSpec>[
            SheetQuestionSpec(questionNumber: 1, type: OmrQuestionType.mcq, correctOption: '2', marks: 5),
            SheetQuestionSpec(questionNumber: 2, type: OmrQuestionType.trueFalse, correctOption: 'T', marks: 5),
          ],
        },
        defaultIdentityMode: SheetIdentityMode.studentIdBubbleGrid,
      );

      // Generate 3 locked versions (A, B, C)
      final versions = await s2Repo.generateMultipleLockedExamVersions(
        institutionId: 'inst-s3',
        examId: exam.id,
        sourceQuestions: const <Map<String, dynamic>>[
          <String, dynamic>{'question_type': 'MCQ', 'question_text': 'Q1', 'correct_answer': '2', 'max_marks': 5.0},
          <String, dynamic>{'question_type': 'TRUE_FALSE', 'question_text': 'Q2', 'correct_answer': 'T', 'max_marks': 5.0},
        ],
        versionCount: 3,
        actorUserId: 'exam-mgr-1',
      );
      expect(versions.length, 3);
      expect(versions.map((v) => v.versionCode).toList(), <String>['A', 'B', 'C']);
      expect(versions.every((v) => v.isLocked && v.totalMarks == 10.0), isTrue);

      // Save an OMR submission with a BLANK anomaly -> requiresReview = true!
      final sub = await subRepo.saveGradingResult(
        institutionId: 'inst-s3',
        examId: exam.id,
        studentId: stu.id,
        gradedBy: 'omr-op-1',
        gradingResult: OmrSheetGradingResult(
          engineName: 'pure_dart_test',
          qrPayload: null,
          resolvedStudentCode: '2026902',
          resolvedVersionCode: 'A',
          studentIdRead: null,
          fiducialsDetected: true,
          detectedFiducialPixels: null,
          totalScore: 5.0,
          maxScore: 10.0,
          correctCount: 1,
          wrongCount: 0,
          blankCount: 1,
          doubleMarkCount: 0,
          requiresReview: true,
          processingMs: 120.0,
          annotatedAuditImageJpeg: null,
          gradedAtUtc: DateTime.utc(2026, 12, 23, 12),
          questionGrades: const <OmrQuestionGrade>[
            OmrQuestionGrade(
              questionNumber: 1,
              questionType: OmrQuestionType.mcq,
              detectedOption: '2',
              correctOption: '2',
              flag: OmrAnswerFlag.ok,
              maxMarks: 5.0,
              earnedMarks: 5.0,
              isCorrect: true,
              fillRatios: <String, double>{'2': 0.88},
            ),
            OmrQuestionGrade(
              questionNumber: 2,
              questionType: OmrQuestionType.trueFalse,
              detectedOption: 'BLANK',
              correctOption: 'T',
              flag: OmrAnswerFlag.blank,
              maxMarks: 5.0,
              earnedMarks: 0.0,
              isCorrect: false,
              fillRatios: <String, double>{'T': 0.05, 'F': 0.04},
            ),
          ],
        ),
        devicePlatform: 'windows',
      );

      // Approving or publishing while requiresReview == true MUST FAIL!
      await expectLater(
        s2Repo.approveExamSubmission(
          institutionId: 'inst-s3',
          submissionId: sub.id,
          actorUserId: 'approver-1',
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        s2Repo.publishExamResults(
          institutionId: 'inst-s3',
          examId: exam.id,
          actorUserId: 'approver-1',
        ),
        throwsA(isA<StateError>()),
      );

      // Human Review resolves Q2 -> Approve -> Publish succeeds!
      await subRepo.applyManualOverride(submissionId: sub.id, questionNumber: 2, newOption: 'T');
      await s2Repo.approveExamSubmission(
        institutionId: 'inst-s3',
        submissionId: sub.id,
        actorUserId: 'approver-1',
        reason: 'Verified after manual override',
      );
      await s2Repo.publishExamResults(
        institutionId: 'inst-s3',
        examId: exam.id,
        actorUserId: 'approver-1',
        reason: 'All reviews resolved',
      );

      final studentSubs = await subRepo.watchStudentSubmissions('inst-s3', stu.id).first;
      expect(studentSubs.length, 1);
      expect(studentSubs.single.finalScore, 10.0);
    });
  });

  group('Stage 3 — Offline-to-Online Sync Queue, Session Headers & Failure Recovery', () {
    test('Offline teacher profile enqueues outbox, retries safely on error, and pushes with session headers', () async {
      await s2Repo.createTeacherProfile(
        institutionId: 'inst-s3',
        fullName: 'أ. مزامنة أوفلاين',
        employeeCode: 'EMP-SYNC-1',
      );

      var attempt = 0;
      String? seenSessionHeader;
      String? seenInstHeader;
      final mockClient = MockClient((http.Request req) async {
        seenSessionHeader = req.headers['x-seas-session-id'];
        seenInstHeader = req.headers['x-seas-institution-id'];
        if (req.method == 'POST' && req.url.path.contains('/rest/v1/teacher_profiles')) {
          attempt++;
          if (attempt == 1) {
            return http.Response(jsonEncode(<String, dynamic>{'error': 'Temporary network timeout'}), 503);
          }
          return http.Response('', 201);
        }
        return http.Response('[]', 200);
      });

      final gateway = SupabaseRestGateway(
        httpClient: mockClient,
        baseUrl: 'https://example.supabase.co',
        publishableKey: 'anon-key',
      );
      final coordinator = SyncCoordinator(db: db, gateway: gateway);
      final session = AuthSession(
        userId: 'u-sync-1',
        institutionId: 'inst-s3',
        institutionCode: 'seas-s3',
        institutionName: 'School S3',
        fullName: 'Admin',
        email: 'admin@seas.edu',
        role: 'institution_admin',
        accessToken: 'jwt-valid',
        sessionKey: 'sess-win-sync-99',
      );

      // 1st sync: simulates transient 503 -> outbox entry preserved (zero data loss!)
      final rep1 = await coordinator.syncAll(session);
      expect(rep1.failedCount, greaterThanOrEqualTo(1));
      final remainingAfterFail = await (db.select(db.syncOutboxEntries)
            ..where((t) => t.entityType.equals('teacher_profiles')))
          .get();
      expect(remainingAfterFail.length, 1);
      expect(remainingAfterFail.single.retryCount, 1);

      // 2nd sync: succeeds -> outbox cleared & session headers verified!
      final rep2 = await coordinator.syncAll(session);
      expect(rep2.pushedOutboxCount, greaterThanOrEqualTo(1));
      final remainingAfterSuccess = await (db.select(db.syncOutboxEntries)
            ..where((t) => t.entityType.equals('teacher_profiles')))
          .get();
      expect(remainingAfterSuccess, isEmpty);
      expect(seenSessionHeader, 'sess-win-sync-99');
      expect(seenInstHeader, 'inst-s3');
    });
  });
}
