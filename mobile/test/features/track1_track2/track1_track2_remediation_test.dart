import 'dart:convert';

import 'package:drift/drift.dart' show DatabaseConnection, Uint8List;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:seas_mobile/src/core/backend/active_session_holder.dart';
import 'package:seas_mobile/src/core/l10n/seas_strings.dart';
import 'package:seas_mobile/src/core/security/secure_token_store.dart';
import 'package:seas_mobile/src/core/theme/seas_theme.dart';
import 'package:seas_mobile/src/core/utils/qr_payload_signer.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/database/database_providers.dart';
import 'package:seas_mobile/src/database/repository_providers.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_institutional_repository.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_student_repository.dart';
import 'package:seas_mobile/src/features/academic/domain/entities/student_entity.dart';
import 'package:seas_mobile/src/features/auth/data/repositories/drift_user_management_repository.dart';
import 'package:seas_mobile/src/features/auth/data/supabase_auth_service.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/auth_session.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/rbac_permissions.dart';
import 'package:seas_mobile/src/features/exams/domain/entities/exam_entity.dart';
import 'package:seas_mobile/src/features/omr_grading/data/engine/pure_dart_isolate_omr_engine.dart';
import 'package:seas_mobile/src/features/omr_grading/data/engine/synthetic_sheet_renderer.dart';
import 'package:seas_mobile/src/features/omr_grading/data/repositories/drift_submission_repository.dart';
import 'package:seas_mobile/src/features/omr_grading/domain/entities/omr_grading_models.dart';
import 'package:seas_mobile/src/features/omr_grading/domain/entities/submission_entity.dart';
import 'package:seas_mobile/src/features/pilot_ops/data/repositories/drift_pilot_operations_repository.dart';
import 'package:seas_mobile/src/features/pilot_ops/presentation/screens/timetable_screen.dart';
import 'package:seas_mobile/src/features/reports/data/exporters/offline_xlsx_gradebook_exporter.dart';
import 'package:seas_mobile/src/features/reports/domain/entities/exam_analytics.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';
import 'package:seas_mobile/src/features/stage2_integration/data/repositories/drift_stage2_integration_repository.dart';
import 'package:seas_mobile/src/infrastructure/backends/supabase/supabase_backend_adapter.dart';
import 'package:seas_mobile/src/sync/data/supabase_rest_gateway.dart';
import 'package:seas_mobile/src/sync/data/sync_coordinator.dart';
import 'package:shared_preferences/shared_preferences.dart';

AppDatabase _openTestDb() {
  return AppDatabase.forTesting(
    DatabaseConnection(
      NativeDatabase.memory(),
      closeStreamsSynchronously: true,
    ),
  );
}

void main() {
  group('UI Overflow Fix — Timetable Dropdowns & Long Arabic Labels', () {
    testWidgets('TimetableScreen renders long Arabic Stage/Class/Section labels with zero overflow', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = _openTestDb();
      final stuRepo = DriftStudentRepository(db);
      final instRepo = DriftInstitutionalRepository(db);

      await stuRepo.upsertInstitution(id: 'inst-ov', code: 'ov', name: 'مدرسة النجاح', enqueueOutbox: false);
      final yr = await instRepo.upsertAcademicYear(
        institutionId: 'inst-ov',
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final stage = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-ov',
        academicYearId: yr.id,
        name: 'المرحلة الابتدائية',
        unitLevel: 'stage',
      );
      final cls = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-ov',
        academicYearId: yr.id,
        parentId: stage.id,
        name: 'الصف الرابع الابتدائي',
        unitLevel: 'class',
      );
      await instRepo.upsertAcademicUnit(
        institutionId: 'inst-ov',
        academicYearId: yr.id,
        parentId: cls.id,
        name: 'الصف الرابع الابتدائي - شعبة أ (المسائي المطور)',
        unitLevel: 'section',
      );

      tester.view.physicalSize = const Size(1024, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureTokenStoreProvider.overrideWithValue(InMemorySecureTokenStore()),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            supportedLocales: const <Locale>[Locale('ar'), Locale('en')],
            localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
              SeasStrings.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            theme: SeasTheme.light(isDesktop: true, locale: const Locale('ar')),
            home: const Scaffold(
              body: TimetableScreen(institutionId: 'inst-ov', canManage: true),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(TimetableScreen), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(db.close);
    });
  });

  group('Track 1B — Cloud Session Registration, RBAC Parity, Offline Separation & Sync Stability', () {
    test('Canonical SQL RBAC parity: users.manage, qbank.private.manage, separated results_approver & platform roles', () {
      final ownerCodes = RbacEvaluator.computeEffectivePermissions(activeRoles: const ['institution_owner']);
      expect(ownerCodes.contains('users.manage'), isTrue);
      expect(ownerCodes.contains('audit.tenant.read'), isTrue);
      expect(ownerCodes.contains('qbank.private.manage'), isTrue);

      final approverPerms = UserPermissions.defaultsForRole(AppRole.resultsApprover);
      expect(approverPerms.resultsApprove, isTrue);
      expect(approverPerms.resultsPublish, isFalse);

      final reviewerPerms = UserPermissions.defaultsForRole(AppRole.answerReviewer);
      expect(reviewerPerms.omrReview, isTrue);
      expect(reviewerPerms.essayGrade, isTrue);

      final switchedTeacher = UserPermissions.fromEffectiveCodes(const <String>{
        'qbank.private.manage',
        'exams.individual.manage',
        'omr.scan',
      });
      expect(switchedTeacher.manageQuestionBank, isTrue);
      expect(switchedTeacher.omrScan, isTrue);

      final platSuper = RbacEvaluator.computeEffectivePermissions(activeRoles: const ['platform_super_admin']);
      expect(platSuper.contains('platform.institutions.create'), isTrue);
    });

    test('signInWithCloud registers session before setting x-seas-session-id and never enqueues institutions outbox', () async {
      final db = _openTestDb();
      addTearDown(db.close);
      final calls = <String>[];
      String? headerDuringSwitch;
      String? headerAfterSwitch;

      final mockClient = MockClient((req) async {
        final path = req.url.path;
        calls.add(path);
        if (path.endsWith('/auth/v1/token')) {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'access_token': 'jwt-live-1',
              'refresh_token': 'ref-1',
              'expires_in': 3600,
              'user': <String, dynamic>{'id': 'u-cloud-1', 'email': 'owner@school.edu'},
            }),
            200,
          );
        }
        if (path.endsWith('/rest/v1/users')) {
          return http.Response(
            jsonEncode(<dynamic>[
              <String, dynamic>{
                'id': 'u-cloud-1',
                'institution_id': 'inst-1',
                'user_scope': 'institution',
                'full_name': 'School Owner',
                'role': 'institution_owner',
                'is_active': true,
                'institutions': <String, dynamic>{
                  'id': 'inst-1',
                  'code': 'sch1',
                  'name': 'School One',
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
                'institution_id': 'inst-1',
                'membership_status': 'active',
                'is_default': true,
                'institutions': <String, dynamic>{'id': 'inst-1', 'code': 'sch1', 'name': 'School One'},
              },
            ]),
            200,
          );
        }
        if (path.endsWith('/functions/v1/auth-switch-institution')) {
          headerDuringSwitch = req.headers['x-seas-session-id'];
          return http.Response(jsonEncode(<String, dynamic>{'status': 'switched'}), 200);
        }
        if (path.endsWith('/rest/v1/user_roles')) {
          headerAfterSwitch = req.headers['x-seas-session-id'];
          return http.Response(
            jsonEncode(<dynamic>[
              <String, dynamic>{'role_code': 'institution_owner', 'role_scope': 'institution', 'institution_id': 'inst-1'},
            ]),
            200,
          );
        }
        return http.Response('[]', 200);
      });

      final adapter = SupabaseBackendAdapter(
        httpClient: mockClient,
        baseUrl: 'https://example.supabase.co',
        publishableKey: 'sb_publishable_test',
      );
      final authSvc = SupabaseAuthService(
        backend: adapter.asBackendGateway(),
        tokenStore: InMemorySecureTokenStore(),
      );
      final stuRepo = DriftStudentRepository(db);

      final session = await authSvc.signInWithCloud(
        email: 'owner@school.edu',
        password: 'StrongPassword123!',
        studentRepo: stuRepo,
      );

      // First call to auth-switch-institution must NOT send an unregistered x-seas-session-id!
      expect(calls, contains('/functions/v1/auth-switch-institution'));
      expect(headerDuringSwitch, isNull);
      // Subsequent PostgREST queries MUST carry the registered sessionKey!
      expect(session.sessionKey, isNotNull);
      expect(headerAfterSwitch, session.sessionKey);

      // Caching institution metadata on login must NOT enqueue `institutions` into sync_outbox (avoids 403!)
      final outbox = await db.select(db.syncOutboxEntries).get();
      expect(outbox.where((e) => e.entityType == 'institutions'), isEmpty);
    });

    test('Pure local offline workspace completes Attendance Approval locally without trapping in pending_server_*', () async {
      final db = _openTestDb();
      addTearDown(db.close);
      final holder = ActiveSessionHolder();
      holder.current = const AuthSession(
        userId: 'offline-owner',
        institutionId: 'inst-off',
        institutionCode: 'off',
        institutionName: 'Offline School',
        institutionType: 'SCHOOL',
        fullName: 'Offline Owner',
        email: 'owner@off.local',
        role: 'institution_owner',
        permissions: UserPermissions.fullAdmin,
        isOfflineMode: true,
      );

      final mockClient = MockClient((_) async => http.Response('{"error":"offline"}', 503));
      final adapter = SupabaseBackendAdapter(
        httpClient: mockClient,
        baseUrl: 'https://example.supabase.co',
        publishableKey: 'sb_publishable_test',
      );
      final stuRepo = DriftStudentRepository(db);
      final instRepo = DriftInstitutionalRepository(db);
      final pilotRepo = DriftPilotOperationsRepository(
        db,
        gateway: adapter.asBackendGateway(),
        sessionHolder: holder,
      );

      await stuRepo.upsertInstitution(id: 'inst-off', code: 'off', name: 'Offline School', enqueueOutbox: false);
      final yr = await instRepo.upsertAcademicYear(
        institutionId: 'inst-off',
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final cls = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-off',
        academicYearId: yr.id,
        name: 'Grade 5',
        unitLevel: 'class',
      );
      final st = await stuRepo.upsertStudent(
        institutionId: 'inst-off',
        academicUnitId: cls.id,
        academicNumber: '1001',
        fullName: 'طالب محلي',
      );

      final sess = await pilotRepo.createOrOpenAttendanceSession(
        institutionId: 'inst-off',
        academicYearId: yr.id,
        academicUnitId: cls.id,
        attendanceMode: 'daily',
        attendanceDateIso: '2026-12-28',
        recordedBy: 'offline-owner',
      );
      await pilotRepo.recordAttendanceStatus(
        institutionId: 'inst-off',
        sessionId: sess.id,
        attendanceMode: 'daily',
        studentId: st.id,
        academicUnitId: cls.id,
        attendanceDateIso: '2026-12-28',
        status: 'absent',
        recordedBy: 'offline-owner',
      );
      await pilotRepo.approveAttendanceSessionAndNotify(sessionId: sess.id, approvedBy: 'offline-owner');

      final updated = await (db.select(db.attendanceSessions)..where((t) => t.id.equals(sess.id))).getSingle();
      expect(updated.approvalStatus, 'approved');
    });

    test('Online batch fee generation reconciles server UUIDs -> zero SQLITE_CONSTRAINT_UNIQUE on next pull', () async {
      final db = _openTestDb();
      addTearDown(db.close);
      final holder = ActiveSessionHolder();
      holder.current = AuthSession(
        userId: 'u-acct',
        institutionId: 'inst-fee',
        institutionCode: 'fee',
        institutionName: 'Fee School',
        institutionType: 'SCHOOL',
        fullName: 'Accountant',
        email: 'acct@fee.edu',
        role: 'institution_owner',
        permissions: UserPermissions.fullAdmin,
        accessToken: 'jwt-valid',
        expiresAtUtc: DateTime.now().toUtc().add(const Duration(hours: 1)),
        isOfflineMode: false,
      );

      final stuRepo = DriftStudentRepository(db);
      final instRepo = DriftInstitutionalRepository(db);
      await stuRepo.upsertInstitution(id: 'inst-fee', code: 'fee', name: 'Fee School', enqueueOutbox: false);
      final yr = await instRepo.upsertAcademicYear(
        institutionId: 'inst-fee',
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final st = await stuRepo.upsertStudent(
        institutionId: 'inst-fee',
        academicNumber: '20261',
        fullName: 'طالب الرسوم',
      );

      const serverAcctId = 'srv-acct-uuid-001';
      const serverChargeId = 'srv-charge-uuid-001';
      late String capturedIdemKey;

      final mockClient = MockClient((req) async {
        if (req.url.path.endsWith('/functions/v1/fees-generate-batch-charges')) {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          capturedIdemKey = 'inst-fee:${yr.id}:${body['category_id']}:BATCH1:${st.id}';
          return http.Response(
            jsonEncode(<String, dynamic>{
              'status': 'completed',
              'created_count': 1,
              'skipped_count': 0,
              'created_charges': <dynamic>[
                <String, dynamic>{
                  'charge_id': serverChargeId,
                  'account_id': serverAcctId,
                  'student_id': st.id,
                  'idempotency_key': capturedIdemKey,
                },
              ],
            }),
            200,
          );
        }
        if (req.url.path.endsWith('/rest/v1/student_fee_charges') && req.method == 'GET') {
          return http.Response(
            jsonEncode(<dynamic>[
              <String, dynamic>{
                'id': serverChargeId,
                'institution_id': 'inst-fee',
                'student_id': st.id,
                'academic_year_id': yr.id,
                'account_id': serverAcctId,
                'gross_amount': 50000,
                'idempotency_key': capturedIdemKey,
                'created_at': DateTime.now().toUtc().toIso8601String(),
                'updated_at': DateTime.now().toUtc().toIso8601String(),
              },
            ]),
            200,
          );
        }
        return http.Response('[]', 200);
      });

      final adapter = SupabaseBackendAdapter(
        httpClient: mockClient,
        baseUrl: 'https://example.supabase.co',
        publishableKey: 'sb_publishable_test',
      );
      final s2Repo = DriftStage2IntegrationRepository(
        db,
        gateway: adapter.asBackendGateway(),
        sessionHolder: holder,
      );
      final cat = await s2Repo.upsertFeeCategory(
        institutionId: 'inst-fee',
        name: 'رسوم دراسية',
        defaultAmount: 50000,
        currencyCode: 'YER',
      );
      await s2Repo.generateBatchFeeCharges(
        institutionId: 'inst-fee',
        academicYearId: yr.id,
        categoryId: cat.id,
        amount: 50000,
        targetScope: 'institution',
        batchKey: 'BATCH1',
        createdBy: 'u-acct',
      );

      final localCharge = await db.select(db.studentFeeCharges).getSingle();
      expect(localCharge.id, serverChargeId);

      // Next pull with serverChargeId MUST NOT throw SQLITE_CONSTRAINT_UNIQUE!
      final coord = SyncCoordinator(
        db: db,
        gateway: SupabaseRestGateway(backend: adapter.asBackendGateway()),
      );
      final report = await coord.syncAll(holder.current!);
      expect(report.hasErrors, isFalse);
    });

    test('SyncCoordinator treats HTTP 401 as transient retry (never dead-letters outbox)', () async {
      final db = _openTestDb();
      addTearDown(db.close);
      final now = DateTime.now().toUtc();
      await db.enqueueOutboxChange(
        entityType: 'subjects',
        entityId: 'sub-401',
        operation: 'UPSERT',
        institutionId: 'inst-401',
        timestampUtc: now,
        supabasePayload: <String, dynamic>{'id': 'sub-401', 'institution_id': 'inst-401', 'name': 'Math'},
      );

      final mockClient = MockClient((req) async {
        if (req.method == 'POST') return http.Response('{"message":"JWT expired"}', 401);
        return http.Response('[]', 200);
      });
      final adapter = SupabaseBackendAdapter(
        httpClient: mockClient,
        baseUrl: 'https://example.supabase.co',
        publishableKey: 'sb_publishable_test',
      );
      final coord = SyncCoordinator(
        db: db,
        gateway: SupabaseRestGateway(backend: adapter.asBackendGateway()),
      );

      final report = await coord.syncAll(
        const AuthSession(
          userId: 'u1',
          institutionId: 'inst-401',
          institutionCode: 'c401',
          institutionName: 'S401',
          institutionType: 'SCHOOL',
          fullName: 'Admin',
          email: 'a@s.edu',
          role: 'institution_owner',
          permissions: UserPermissions.fullAdmin,
          accessToken: 'expired-jwt',
          isOfflineMode: false,
        ),
      );
      expect(report.deadLetterCount, 0);
      final row = await db.select(db.syncOutboxEntries).getSingle();
      expect(row.status, 'pending');
      expect(row.retryCount, 1);
    });
  });

  group('Track 2 — EXIF/180° OMR Hardening, Multi-Version Psychometric Analytics & Submission Guards', () {
    test('Multi-version (A & shuffled B) psychometric item analysis maps every answer to its canonical Form-A question', () {
      final now = DateTime.now().toUtc();
      // Canonical Form A: Q1 (correct=1), Q2 (correct=2)
      // Shuffled Form B:  Q1 is Canonical Q2 (correct=2), Q2 is Canonical Q1 (correct=1)
      final exam = ExamEntity(
        id: 'ex-mv-1',
        institutionId: 'inst-mv',
        title: 'Multi-Version Math',
        subjectName: 'Math',
        examDateIso: '2026-12-28',
        questionCount: 2,
        totalMarks: 2,
        answerKeysByVersion: const <String, List<SheetQuestionSpec>>{
          'A': <SheetQuestionSpec>[
            SheetQuestionSpec(questionNumber: 1, type: OmrQuestionType.mcq, correctOption: '1'),
            SheetQuestionSpec(questionNumber: 2, type: OmrQuestionType.mcq, correctOption: '2'),
          ],
          'B': <SheetQuestionSpec>[
            SheetQuestionSpec(questionNumber: 1, type: OmrQuestionType.mcq, correctOption: '2'),
            SheetQuestionSpec(questionNumber: 2, type: OmrQuestionType.mcq, correctOption: '1'),
          ],
        },
        createdAtUtc: now,
        updatedAtUtc: now,
      );

      // Both students get Canonical Q1 RIGHT (100% facility) and Canonical Q2 WRONG (0% facility)!
      // On Form A: Q1=correct, Q2=wrong.
      // On Form B (swapped!): local Q1 (=Canonical Q2)=wrong, local Q2 (=Canonical Q1)=correct.
      final subA = SubmissionEntity(
        id: 'sub-a',
        institutionId: 'inst-mv',
        examId: exam.id,
        studentId: 'st-1',
        versionCode: 'A',
        questionGrades: const <OmrQuestionGrade>[
          OmrQuestionGrade(
            questionNumber: 1,
            questionType: OmrQuestionType.mcq,
            detectedOption: '1',
            correctOption: '1',
            isCorrect: true,
            flag: OmrAnswerFlag.ok,
            fillRatios: <String, double>{'1': 0.8},
            earnedMarks: 1,
            maxMarks: 1,
          ),
          OmrQuestionGrade(
            questionNumber: 2,
            questionType: OmrQuestionType.mcq,
            detectedOption: '4',
            correctOption: '2',
            isCorrect: false,
            flag: OmrAnswerFlag.ok,
            fillRatios: <String, double>{'4': 0.8},
            earnedMarks: 0,
            maxMarks: 1,
          ),
        ],
        finalScore: 1,
        totalMarks: 2,
        correctCount: 1,
        wrongCount: 1,
        blankCount: 0,
        doubleMarkCount: 0,
        requiresReview: false,
        scannedAtUtc: now,
        createdAtUtc: now,
        updatedAtUtc: now,
      );

      final subB = SubmissionEntity(
        id: 'sub-b',
        institutionId: 'inst-mv',
        examId: exam.id,
        studentId: 'st-2',
        versionCode: 'B',
        questionGrades: const <OmrQuestionGrade>[
          OmrQuestionGrade(
            questionNumber: 1, // Local Q1 in Form B = Canonical Q2!
            questionType: OmrQuestionType.mcq,
            detectedOption: '3',
            correctOption: '2',
            isCorrect: false,
            flag: OmrAnswerFlag.ok,
            fillRatios: <String, double>{'3': 0.8},
            earnedMarks: 0,
            maxMarks: 1,
          ),
          OmrQuestionGrade(
            questionNumber: 2, // Local Q2 in Form B = Canonical Q1!
            questionType: OmrQuestionType.mcq,
            detectedOption: '1',
            correctOption: '1',
            isCorrect: true,
            flag: OmrAnswerFlag.ok,
            fillRatios: <String, double>{'1': 0.8},
            earnedMarks: 1,
            maxMarks: 1,
          ),
        ],
        finalScore: 1,
        totalMarks: 2,
        correctCount: 1,
        wrongCount: 1,
        blankCount: 0,
        doubleMarkCount: 0,
        requiresReview: false,
        scannedAtUtc: now,
        createdAtUtc: now,
        updatedAtUtc: now,
      );

      final report = ExamAnalyticsCalculator.compute(
        institutionName: 'Test School',
        exam: exam,
        submissions: <SubmissionEntity>[subA, subB],
        students: <StudentEntity>[
          StudentEntity(
            id: 'st-1',
            institutionId: 'inst-mv',
            academicNumber: '1',
            fullName: 'Student A',
            createdAtUtc: now,
            updatedAtUtc: now,
          ),
          StudentEntity(
            id: 'st-2',
            institutionId: 'inst-mv',
            academicNumber: '2',
            fullName: 'Student B',
            createdAtUtc: now,
            updatedAtUtc: now,
          ),
        ],
        versionToCanonicalQuestionMap: const <String, Map<int, int>>{
          'A': <int, int>{1: 1, 2: 2},
          'B': <int, int>{1: 2, 2: 1},
        },
      );

      // Without canonical mapping, both Q1 and Q2 would wrongly report 50%!
      // With canonical mapping: Canonical Q1 = 100%, Canonical Q2 = 0%!
      expect(report.itemAnalyses[0].questionNumber, 1);
      expect(report.itemAnalyses[0].difficultyIndexPercent, 100.0);
      expect(report.itemAnalyses[1].questionNumber, 2);
      expect(report.itemAnalyses[1].difficultyIndexPercent, 0.0);
    });

    test('PureDartIsolateOmrEngine grades JPEG with EXIF 90° orientation tag accurately', () async {
      final key = List<SheetQuestionSpec>.generate(
        10,
        (i) => SheetQuestionSpec(
          questionNumber: i + 1,
          type: OmrQuestionType.mcq,
          correctOption: '${(i % 4) + 1}',
        ),
      );
      final spec = OmrSheetLayoutSpec.forQuestionCount(10, identityMode: SheetIdentityMode.studentIdBubbleGrid);
      final rawPng = SyntheticSheetRenderer.renderPngSync(
        SyntheticSheetOptions(
          layoutSpec: spec,
          questions: key,
          markedAnswers: {for (final q in key) q.questionNumber: [q.correctOption]},
          shadedStudentId: '240918',
          shadedVersionCode: 'A',
        ),
      );
      final decoded = img.decodeImage(rawPng)!;
      // Rotate pixels 270° and tag EXIF orientation = 6 (90° CW) as real Android cameras do!
      final sideways = img.copyRotate(decoded, angle: 270);
      sideways.exif.imageIfd.orientation = 6;
      final exifJpg = Uint8List.fromList(img.encodeJpg(sideways, quality: 92));

      const engine = PureDartIsolateOmrEngine();
      final result = await engine.gradeSheet(
        OmrGradingInput(imageBytes: exifJpg, layoutSpec: spec, answerKey: key),
      );
      expect(result.correctCount, 10);
      expect(result.resolvedStudentCode, '240918');
      expect(result.resolvedVersionCode, 'A');
    });

    test('DriftSubmissionRepository.reassignStudent guards against duplicate (examId, studentId) crash', () async {
      final db = _openTestDb();
      addTearDown(db.close);
      final subRepo = DriftSubmissionRepository(db);
      final baseRes = OmrSheetGradingResult(
        engineName: 'test',
        qrPayload: null,
        resolvedStudentCode: null,
        resolvedVersionCode: 'A',
        studentIdRead: null,
        fiducialsDetected: true,
        detectedFiducialPixels: null,
        questionGrades: const <OmrQuestionGrade>[],
        totalScore: 10,
        maxScore: 10,
        correctCount: 10,
        wrongCount: 0,
        blankCount: 0,
        doubleMarkCount: 0,
        requiresReview: false,
        processingMs: 50,
        annotatedAuditImageJpeg: null,
        gradedAtUtc: DateTime.utc(2026, 12, 28),
      );

      await subRepo.saveGradingResult(
        institutionId: 'inst-1',
        examId: 'exam-1',
        studentId: 'stu-existing',
        gradingResult: baseRes,
      );
      final unmatched = await subRepo.saveGradingResult(
        institutionId: 'inst-1',
        examId: 'exam-1',
        studentId: 'UNMATCHED:123',
        gradingResult: baseRes,
      );

      // Unmatched sheet must NOT have been enqueued into sync_outbox before linking!
      final outboxBefore = await db.select(db.syncOutboxEntries).get();
      expect(outboxBefore.where((e) => e.entityId == unmatched.id), isEmpty);

      // Reassigning to a student who already has a submission throws clean StateError instead of SQLite crash
      await expectLater(
        () => subRepo.reassignStudent(submissionId: unmatched.id, newStudentId: 'stu-existing'),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('Deep Security Hardening — QR Forgery, Brute-Force Lockout, Fee Guards, Path Traversal & Formula Injection', () {
    test('QrPayloadSigner rejects forged signatures (fail-closed) and rejects pipe delimiter', () {
      expect(
        () => QrPayloadSigner.signV3(examId: 'ex|1', versionCode: 'A', studentCode: '101'),
        throwsArgumentError,
      );
      final valid = QrPayloadSigner.signV3(examId: 'exam-100', versionCode: 'A', studentCode: '240918');
      final parsedValid = QrPayloadSigner.parse(valid);
      expect(parsedValid, isNotNull);
      expect(parsedValid!.signatureVerified, isTrue);

      final forged = QrPayloadSigner.parse('SEAS3|exam100|A|240918|00000000');
      expect(forged, isNotNull);
      expect(forged!.signatureVerified, isFalse);
    });

    test('DriftUserManagementRepository enforces brute-force lockout and blocks platform role assignment', () async {
      DriftUserManagementRepository.resetLocalLockoutsForTest();
      final db = _openTestDb();
      addTearDown(db.close);
      final userRepo = DriftUserManagementRepository(db);

      await expectLater(
        () => userRepo.upsertUser(
          institutionId: 'inst-sec',
          fullName: 'Fake Super',
          emailOrUsername: 'fake@sec.edu',
          role: AppRole.platformSuperAdmin,
          newLocalPin: '999999',
        ),
        throwsStateError,
      );

      await userRepo.upsertUser(
        institutionId: 'inst-sec',
        fullName: 'Real Admin',
        emailOrUsername: 'locktest@sec.edu',
        role: AppRole.institutionAdmin,
        newLocalPin: '654321',
      );

      for (var i = 0; i < 5; i++) {
        final bad = await userRepo.authenticateLocal(
          emailOrUsername: 'locktest@sec.edu',
          pinOrPassword: 'wrong-$i',
        );
        expect(bad, isNull);
      }

      await expectLater(
        () => userRepo.authenticateLocal(
          emailOrUsername: 'locktest@sec.edu',
          pinOrPassword: '654321',
        ),
        throwsStateError,
      );
      DriftUserManagementRepository.resetLocalLockoutsForTest();
    });

    test('Negative tuition fee charges and storage path traversal are rejected', () async {
      final db = _openTestDb();
      addTearDown(db.close);
      final pilotRepo = DriftPilotOperationsRepository(db);
      await expectLater(
        () => pilotRepo.upsertStudentFeeAccount(
          institutionId: 'inst-1',
          studentId: 'stu-1',
          academicYearId: 'yr-1',
          addChargeAmount: -500,
          actorUserId: 'u-1',
        ),
        throwsArgumentError,
      );

      final adapter = SupabaseBackendAdapter(
        httpClient: MockClient((_) async => http.Response('ok', 200)),
        baseUrl: 'https://example.supabase.co',
        publishableKey: 'sb_publishable_test',
      );
      await expectLater(
        () => adapter.uploadPrivateObject(
          bucket: 'fee-receipts',
          remotePath: 'inst-a/../inst-b/secret.jpg',
          bytes: Uint8List(4),
          contentType: 'image/jpeg',
          accessToken: 'jwt',
        ),
        throwsArgumentError,
      );
    });

    test('OfflineXlsxGradebookExporter neutralizes formula injection in exported student names', () {
      final now = DateTime.now().toUtc();
      final exam = ExamEntity(
        id: 'ex-sec',
        institutionId: 'inst-sec',
        title: 'Security Exam',
        subjectName: 'CS',
        examDateIso: '2026-12-28',
        questionCount: 1,
        totalMarks: 1,
        answerKeysByVersion: const <String, List<SheetQuestionSpec>>{
          'A': <SheetQuestionSpec>[
            SheetQuestionSpec(questionNumber: 1, type: OmrQuestionType.mcq, correctOption: '1'),
          ],
        },
        createdAtUtc: now,
        updatedAtUtc: now,
      );
      final report = ExamAnalyticsCalculator.compute(
        institutionName: 'Sec School',
        exam: exam,
        submissions: <SubmissionEntity>[
          SubmissionEntity(
            id: 'sub-sec',
            institutionId: 'inst-sec',
            examId: exam.id,
            studentId: 'stu-sec',
            versionCode: 'A',
            questionGrades: const <OmrQuestionGrade>[
              OmrQuestionGrade(
                questionNumber: 1,
                questionType: OmrQuestionType.mcq,
                detectedOption: '1',
                correctOption: '1',
                flag: OmrAnswerFlag.ok,
                maxMarks: 1,
                earnedMarks: 1,
                isCorrect: true,
                fillRatios: <String, double>{'1': 0.9},
              ),
            ],
            finalScore: 1,
            totalMarks: 1,
            correctCount: 1,
            wrongCount: 0,
            blankCount: 0,
            doubleMarkCount: 0,
            requiresReview: false,
            scannedAtUtc: now,
            createdAtUtc: now,
            updatedAtUtc: now,
          ),
        ],
        students: <StudentEntity>[
          StudentEntity(
            id: 'stu-sec',
            institutionId: 'inst-sec',
            academicNumber: '100',
            fullName: '=HYPERLINK("http://evil.example","Click")',
            createdAtUtc: now,
            updatedAtUtc: now,
          ),
        ],
      );
      final xlsxBytes = OfflineXlsxGradebookExporter.exportGradebookXlsxSync(report);
      final rows = OfflineXlsxGradebookExporter.parseXlsxTableRows(xlsxBytes);
      // Student name cell MUST start with neutralizing single quote `'`!
      final exportedNameCell = rows[1][2];
      expect(exportedNameCell.startsWith("'="), isTrue);
    });
  });
}
