import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:seas_mobile/src/core/security/secure_token_store.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/features/academic/data/importers/teacher_excel_importer.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_student_repository.dart';
import 'package:seas_mobile/src/features/auth/data/repositories/drift_user_management_repository.dart';
import 'package:seas_mobile/src/features/auth/data/supabase_auth_service.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/auth_session.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/rbac_permissions.dart';
import 'package:seas_mobile/src/features/question_bank/data/repositories/drift_question_bank_repository.dart';
import 'package:seas_mobile/src/features/question_bank/domain/entities/question_item_entity.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';
import 'package:seas_mobile/src/features/stage2_integration/data/repositories/drift_stage2_integration_repository.dart';
import 'package:seas_mobile/src/features/stage2_integration/domain/repositories/stage2_integration_repository.dart';
import 'package:seas_mobile/src/infrastructure/backends/supabase/supabase_backend_adapter.dart';

void main() {
  late AppDatabase db;
  late DriftStage2IntegrationRepository repo;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = DriftStage2IntegrationRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('Question bank Excel template round-trips MCQ and True/False rows', () async {
    final bytes = DriftQuestionBankRepository.buildQuestionsXlsxTemplate();
    expect(bytes.take(2).toList(), [0x50, 0x4B]);
    final parsed = await DriftQuestionBankRepository.parseQuestionsSpreadsheet(bytes);
    expect(parsed, hasLength(2));
    expect(parsed.first.questionType, OmrQuestionType.mcq);
    expect(parsed.first.correctOption, '2');
    expect(parsed[1].questionType, OmrQuestionType.trueFalse);
    expect(parsed[1].correctOption, 'T');
    expect(parsed.every((row) => row.validationError == null), isTrue);
  });

  test('Question bank batch import is atomic and rejects duplicate questions', () async {
    final questionRepo = DriftQuestionBankRepository(db);
    final saved = await questionRepo.importQuestionsBatch(
      institutionId: 'inst-qb-batch',
      drafts: const [
        ImportedQuestionDraft(
          subjectName: 'الرياضيات',
          questionText: 'ما ناتج ٢ + ٢؟',
          questionType: OmrQuestionType.mcq,
          options: ['1', '2', '3', '4'],
          correctOption: '2',
        ),
        ImportedQuestionDraft(
          subjectName: 'العلوم',
          questionText: 'الماء مركب من الهيدروجين والأكسجين.',
          questionType: OmrQuestionType.trueFalse,
          options: ['صحيح', 'خطأ'],
          correctOption: 'T',
        ),
      ],
    );
    expect(saved, 2);
    expect((await questionRepo.watchQuestions('inst-qb-batch').first), hasLength(2));

    await expectLater(
      questionRepo.importQuestionsBatch(
        institutionId: 'inst-qb-batch',
        drafts: const [
          ImportedQuestionDraft(
            subjectName: 'الرياضيات',
            questionText: 'سؤال مكرر',
            questionType: OmrQuestionType.mcq,
            options: ['1', '2', '3', '4'],
            correctOption: '1',
          ),
          ImportedQuestionDraft(
            subjectName: 'الرياضيات',
            questionText: 'سؤال مكرر',
            questionType: OmrQuestionType.mcq,
            options: ['1', '2', '3', '4'],
            correctOption: '2',
          ),
        ],
      ),
      throwsA(isA<FormatException>()),
    );
    expect((await questionRepo.watchQuestions('inst-qb-batch').first), hasLength(2));
  });

  test('Teacher Excel template round-trips teacher profile fields without login account', () async {
    final bytes = TeacherExcelImporter.buildTemplate();
    expect(bytes.take(2).toList(), [0x50, 0x4B]);
    final parsed = await TeacherExcelImporter.parse(bytes);
    expect(parsed, hasLength(1));
    expect(parsed.single.fullName, 'أ. أحمد محمد');
    expect(parsed.single.employeeCode, 'T-1001');
    expect(parsed.single.email, isNull);
    expect(parsed.single.validationError, isNull);
  });

  test('Teacher profile batch rejects duplicate employee/email/phone before saving', () async {
    final saved = await repo.createTeacherProfilesBatch(
      institutionId: 'inst-teacher-batch',
      drafts: const [
        TeacherProfileImportDraft(fullName: 'أحمد سالم', employeeCode: 'T-1', phone: '777100100'),
        TeacherProfileImportDraft(fullName: 'سارة محمد', employeeCode: 'T-2', phone: '777100200'),
      ],
    );
    expect(saved, hasLength(2));
    expect((await repo.listTeacherProfiles('inst-teacher-batch')), hasLength(2));

    await expectLater(
      repo.createTeacherProfilesBatch(
        institutionId: 'inst-teacher-batch',
        drafts: const [
          TeacherProfileImportDraft(fullName: 'مروان علي', employeeCode: 'T-3'),
          TeacherProfileImportDraft(fullName: 'خالد أحمد', employeeCode: 'T-3'),
        ],
      ),
      throwsA(isA<FormatException>()),
    );
    expect((await repo.listTeacherProfiles('inst-teacher-batch')), hasLength(2));
  });

  test('Decoupled TeacherProfile created without account, linked later without duplicates', () async {
    final profile = await repo.createTeacherProfile(
      institutionId: 'inst-a',
      fullName: 'أ. أحمد صالح',
      employeeCode: 'EMP-201',
      specialization: 'الرياضيات',
      email: 'ahmad@school.edu',
    );
    expect(profile.hasLinkedAccount, isFalse);

    // A teacher profile must link to a real, active same-institution teacher
    // login. A made-up user UUID is rejected by the repository guard.
    final teacherLogin = await DriftUserManagementRepository(db).upsertUser(
      institutionId: 'inst-a',
      fullName: 'أ. أحمد صالح',
      emailOrUsername: 'ahmad@school.edu',
      role: AppRole.teacher,
      newLocalPin: 'Teacher#2026',
    );

    final linked = await repo.linkTeacherProfileToUser(
      institutionId: 'inst-a',
      teacherProfileId: profile.id,
      userId: teacherLogin.id,
    );
    expect(linked.hasLinkedAccount, isTrue);
    expect(linked.userId, teacherLogin.id);

    // Linking the same userId to a second teacher profile in the same institution MUST throw
    final secondProfile = await repo.createTeacherProfile(
      institutionId: 'inst-a',
      fullName: 'أ. خالد محمود',
    );
    await expectLater(
      repo.linkTeacherProfileToUser(
        institutionId: 'inst-a',
        teacherProfileId: secondProfile.id,
        userId: teacherLogin.id,
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('Timetable eligibility blocks owners/admins without active TeacherProfile & assignment', () async {
    final now = DateTime.now().toUtc();
    final teacher = await repo.createTeacherProfile(
      institutionId: 'inst-a',
      fullName: 'أ. سالم المعلم',
    );

    // Before assignment -> NOT eligible
    expect(
      await repo.isTeacherEligibleForTimetable(
        institutionId: 'inst-a',
        academicUnitId: 'class-10a',
        subjectId: 'subj-math',
        teacherProfileId: teacher.id,
      ),
      isFalse,
    );

    // Owner without TeacherProfile -> NOT eligible
    expect(
      await repo.isTeacherEligibleForTimetable(
        institutionId: 'inst-a',
        academicUnitId: 'class-10a',
        subjectId: 'subj-math',
        userId: 'owner-user-1',
      ),
      isFalse,
    );

    // Assign teacher to (class-10a, subj-math) -> eligible ONLY for that scope!
    await db.into(db.teacherAssignments).insert(
          TeacherAssignmentsCompanion.insert(
            id: 'ta-1',
            institutionId: 'inst-a',
            teacherId: teacher.id,
            subjectId: 'subj-math',
            academicUnitId: 'class-10a',
            academicYearId: 'year-2026',
            createdAt: now,
            updatedAt: now,
          ),
        );

    expect(
      await repo.isTeacherEligibleForTimetable(
        institutionId: 'inst-a',
        academicUnitId: 'class-10a',
        subjectId: 'subj-math',
        teacherProfileId: teacher.id,
      ),
      isTrue,
    );
    expect(
      await repo.isTeacherEligibleForTimetable(
        institutionId: 'inst-a',
        academicUnitId: 'class-10b',
        subjectId: 'subj-math',
        teacherProfileId: teacher.id,
      ),
      isFalse,
    );
  });

  test('Batch tuition fee generation is 100% idempotent (zero duplicate charges)', () async {
    final now = DateTime.now().toUtc();
    await db.into(db.institutions).insert(
          InstitutionsCompanion.insert(
            id: 'inst-a',
            code: 'school-a',
            name: 'مدرسة الفجر',
            feesEnabled: const Value(true),
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.students).insert(
          StudentsCompanion.insert(
            id: 'stu-1',
            institutionId: 'inst-a',
            academicUnitId: const Value('class-10a'),
            academicNumber: '2026001',
            fullName: 'طالب ١',
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.students).insert(
          StudentsCompanion.insert(
            id: 'stu-2',
            institutionId: 'inst-a',
            academicUnitId: const Value('class-10a'),
            academicNumber: '2026002',
            fullName: 'طالب ٢',
            createdAt: now,
            updatedAt: now,
          ),
        );

    final run1 = await repo.generateBatchFeeCharges(
      institutionId: 'inst-a',
      academicYearId: 'year-2026',
      categoryId: 'cat-tuition',
      batchKey: '2026-annual',
      amount: 1200.0,
    );
    expect(run1.createdCount, 2);
    expect(run1.skippedCount, 0);

    // Parent fee accounts must be queued before child charges so FK-safe sync
    // can upload both while the device was offline.
    final accountsBeforeRetry = await db.select(db.studentFeeAccounts).get();
    for (final account in accountsBeforeRetry) {
      final accountOutbox = await (db.select(db.syncOutboxEntries)
            ..where((row) =>
                row.entityType.equals('student_fee_accounts') & row.entityId.equals(account.id)))
          .get();
      expect(accountOutbox, hasLength(1));
      expect(accountOutbox.single.payloadJson, contains('"academic_year_id":"year-2026"'));
    }
    final chargeOutbox = await db.select(db.syncOutboxEntries).get();
    expect(chargeOutbox.where((row) => row.entityType == 'student_fee_charges'), hasLength(2));

    final run2 = await repo.generateBatchFeeCharges(
      institutionId: 'inst-a',
      academicYearId: 'year-2026',
      categoryId: 'cat-tuition',
      batchKey: '2026-annual',
      amount: 1200.0,
    );
    expect(run2.createdCount, 0);
    expect(run2.skippedCount, 2);

    // Verify student_fee_accounts balances were atomically updated without duplication
    final accounts = await db.select(db.studentFeeAccounts).get();
    expect(accounts.length, 2);
    for (final acct in accounts) {
      expect(acct.totalCharged, 1200.0);
      expect(acct.balanceDue, 1200.0);
    }
  });

  test('QuestionGroup enforces strict MCQ/TRUE_FALSE scope & frozen ExamVersionSnapshot', () async {
    repo.assertValidOmrQuestionType('MCQ');
    repo.assertValidOmrQuestionType('TRUE_FALSE');
    expect(() => repo.assertValidOmrQuestionType('ESSAY'), throwsA(isA<ArgumentError>()));

    final group = await repo.createQuestionGroup(
      institutionId: 'inst-a',
      academicYearId: 'year-2026',
      subjectId: 'subj-math',
      title: 'اختبار أكتوبر',
      periodLabel: 'أكتوبر 2026',
    );
    expect(group.title, 'اختبار أكتوبر');

    final snap = await repo.createLockedExamVersionSnapshot(
      institutionId: 'inst-a',
      examId: 'exam-1',
      versionCode: 'A',
      totalMarks: 10.0,
      frozenQuestions: const <Map<String, dynamic>>[
        <String, dynamic>{
          'question_type': 'MCQ',
          'question_text': '2 + 2 = ?',
          'correct_answer': 'B',
          'max_marks': 5.0,
        },
        <String, dynamic>{
          'question_type': 'TRUE_FALSE',
          'question_text': '5 > 3',
          'correct_answer': 'A',
          'max_marks': 5.0,
        },
      ],
    );
    final loaded = await repo.getExamVersionSnapshot(snap.id);
    expect(loaded, isNotNull);
    expect(loaded!.isLocked, isTrue);
    final decoded = jsonDecode(loaded.questionsSnapshotJson) as List<dynamic>;
    expect(decoded.length, 2);
  });

  test('AuthSession serializes sessionKey & multi-institution memberships cleanly', () {
    final session = AuthSession(
      userId: 'u-1',
      institutionId: 'inst-a',
      institutionCode: 'a',
      institutionName: 'School A',
      fullName: 'Multi User',
      email: 'multi@seas.edu',
      role: 'institution_admin',
      sessionKey: 'sess-win-01',
      memberships: const <InstitutionMembershipSummary>[
        InstitutionMembershipSummary(
          institutionId: 'inst-a',
          institutionCode: 'a',
          institutionName: 'School A',
          isDefault: true,
        ),
        InstitutionMembershipSummary(
          institutionId: 'inst-b',
          institutionCode: 'b',
          institutionName: 'School B',
        ),
      ],
    );

    final roundTrip = AuthSession.fromJson(session.toJson());
    expect(roundTrip.sessionKey, 'sess-win-01');
    expect(roundTrip.memberships.length, 2);
    expect(roundTrip.memberships[1].institutionId, 'inst-b');
  });

  test('SupabaseAuthService isolates per-institution roles & switches session context cleanly', () async {
    final capturedHeaders = <Map<String, String>>[];
    final mockClient = MockClient((http.Request req) async {
      capturedHeaders.add(Map<String, String>.from(req.headers));
      final path = req.url.path;
      if (path.endsWith('/auth/v1/token')) {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'access_token': 'jwt-multi-1',
            'refresh_token': 'ref-multi-1',
            'expires_in': 3600,
            'user': <String, dynamic>{'id': 'u-multi', 'email': 'multi@seas.edu'},
          }),
          200,
        );
      }
      if (path.endsWith('/rest/v1/users')) {
        return http.Response(
          jsonEncode(<dynamic>[
            <String, dynamic>{
              'id': 'u-multi',
              'institution_id': 'inst-a',
              'user_scope': 'institution',
              'full_name': 'Multi Admin/Teacher',
              'email_or_username': 'multi@seas.edu',
              'role': 'institution_admin',
              'is_active': true,
              'institutions': <String, dynamic>{
                'id': 'inst-a',
                'code': 'school-a',
                'name': 'School A',
                'institution_type': 'SCHOOL',
              },
            },
          ]),
          200,
        );
      }
      if (path.endsWith('/rest/v1/institution_memberships')) {
        return http.Response(
          jsonEncode(<dynamic>[
            <String, dynamic>{
              'institution_id': 'inst-a',
              'membership_status': 'active',
              'is_default': true,
              'institutions': <String, dynamic>{'id': 'inst-a', 'code': 'school-a', 'name': 'School A'},
            },
            <String, dynamic>{
              'institution_id': 'inst-b',
              'membership_status': 'active',
              'is_default': false,
              'institutions': <String, dynamic>{'id': 'inst-b', 'code': 'school-b', 'name': 'School B'},
            },
          ]),
          200,
        );
      }
      if (path.endsWith('/rest/v1/user_roles')) {
        // Returns roles from BOTH institutions — client MUST filter strictly to active inst-a!
        return http.Response(
          jsonEncode(<dynamic>[
            <String, dynamic>{'role_code': 'institution_admin', 'role_scope': 'institution', 'institution_id': 'inst-a'},
            <String, dynamic>{'role_code': 'teacher', 'role_scope': 'institution', 'institution_id': 'inst-b'},
          ]),
          200,
        );
      }
      if (path.endsWith('/rest/v1/user_permission_overrides')) {
        return http.Response('[]', 200);
      }
      if (path.endsWith('/functions/v1/auth-switch-institution')) {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'status': 'switched',
            'active_institution': <String, dynamic>{
              'id': 'inst-b',
              'code': 'school-b',
              'name': 'School B',
              'institution_type': 'SCHOOL',
            },
            'active_roles': <String>['teacher'],
            'effective_permissions': <String>['qbank.private.manage', 'attendance.record'],
          }),
          200,
        );
      }
      return http.Response('[]', 200);
    });

    final adapter = SupabaseBackendAdapter(
      httpClient: mockClient,
      baseUrl: 'https://example.supabase.co',
      publishableKey: 'anon-test-key',
    );
    final authService = SupabaseAuthService(
      backend: adapter.asBackendGateway(),
      tokenStore: InMemorySecureTokenStore(),
    );
    final studentRepo = DriftStudentRepository(db);

    final sessionA = await authService.signInWithCloud(
      email: 'multi@seas.edu',
      password: 'StrongPassword123!',
      studentRepo: studentRepo,
    );
    expect(sessionA.institutionId, 'inst-a');
    expect(sessionA.activeRoles, <String>['institution_admin']);
    expect(sessionA.memberships.length, 2);
    expect(sessionA.sessionKey, isNotNull);

    final sessionB = await authService.switchActiveInstitution(
      currentSession: sessionA,
      targetInstitutionId: 'inst-b',
    );
    expect(sessionB.institutionId, 'inst-b');
    expect(sessionB.activeRoles, <String>['teacher']);
    expect(sessionB.hasPermission('users.manage'), isFalse);
    expect(sessionB.hasPermission('qbank.private.manage'), isTrue);

    // Verify x-seas-session-id & x-seas-institution-id headers were transmitted
    final switchHeaders = capturedHeaders.last;
    expect(switchHeaders['x-seas-session-id'], sessionA.sessionKey);
    expect(switchHeaders['x-seas-institution-id'], 'inst-a');
  });
}
