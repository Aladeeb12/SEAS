import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:seas_mobile/src/core/config/institution_category.dart';
import 'package:seas_mobile/src/core/security/password_kdf.dart';
import 'package:seas_mobile/src/core/security/secure_token_store.dart';
import 'package:seas_mobile/src/core/utils/qr_payload_signer.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_institutional_repository.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_student_repository.dart';
import 'package:seas_mobile/src/features/auth/data/repositories/drift_user_management_repository.dart';
import 'package:seas_mobile/src/features/auth/data/supabase_auth_service.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/auth_session.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/rbac_permissions.dart';
import 'package:seas_mobile/src/features/portal/data/student_guardian_portal_service.dart';
import 'package:seas_mobile/src/features/question_bank/data/repositories/drift_question_bank_repository.dart';
import 'package:seas_mobile/src/features/sheet_generator/data/services/offline_pdf_sheet_generator.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';
import 'package:seas_mobile/src/infrastructure/backends/supabase/supabase_backend_adapter.dart';

Future<EmbeddedArabicFonts> _loadDiskFonts() async {
  final reg = await File('assets/fonts/IBMPlexSansArabic-Regular.ttf').readAsBytes();
  final bold = await File('assets/fonts/IBMPlexSansArabic-Bold.ttf').readAsBytes();
  return EmbeddedArabicFonts(regularTtf: reg, boldTtf: bold);
}

void main() {
  late AppDatabase db;
  late DriftStudentRepository studentRepo;
  late DriftInstitutionalRepository instRepo;
  late DriftUserManagementRepository userRepo;
  late DriftQuestionBankRepository qBankRepo;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    studentRepo = DriftStudentRepository(db);
    instRepo = DriftInstitutionalRepository(db);
    userRepo = DriftUserManagementRepository(db);
    qBankRepo = DriftQuestionBankRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('Phase 3 Security Remediations (S1, S2, S3, S5) & 6-Role RBAC', () {
    test('PBKDF2-HMAC-SHA256 derives unique salted hashes and verifies in constant time (S3)', () {
      final hashA = PasswordKdf.hashSecret('SeasPin#2026');
      final hashB = PasswordKdf.hashSecret('SeasPin#2026');

      expect(hashA.startsWith(r'pbkdf2_sha256$12000$'), isTrue);
      expect(hashA, isNot(equals(hashB))); // Unique random salt per derivation
      expect(PasswordKdf.verifySecret('SeasPin#2026', hashA), isTrue);
      expect(PasswordKdf.verifySecret('SeasPin#2026', hashB), isTrue);
      expect(PasswordKdf.verifySecret('wrong-pin', hashA), isFalse);
    });

    test('offline local sign-in accepts phone numbers and fails closed on ambiguous matches', () async {
      final teacher = await userRepo.upsertUser(
        institutionId: 'inst-phone-a',
        fullName: 'أ. أحمد',
        emailOrUsername: 'ahmad.teacher',
        phone: '+967 777 123 456',
        role: AppRole.teacher,
        newLocalPin: 'Teacher#2026',
      );

      final byPhone = await userRepo.authenticateLocal(
        emailOrUsername: '00967777123456',
        pinOrPassword: 'Teacher#2026',
      );
      expect(byPhone?.id, teacher.id);

      // Same phone on another local identity is ambiguous without a tenant
      // selector; authentication must not silently pick either account.
      await userRepo.upsertUser(
        institutionId: 'inst-phone-b',
        fullName: 'أ. محمد',
        emailOrUsername: 'mohammed.teacher',
        phone: '00967 777 123 456',
        role: AppRole.teacher,
        newLocalPin: 'Teacher#2026',
      );

      expect(
        await userRepo.authenticateLocal(
          emailOrUsername: '+967777123456',
          pinOrPassword: 'Teacher#2026',
        ),
        isNull,
      );
    });

    test('QrTokenHasher hashes opaque tokens without storing plaintext secrets (S5)', () {
      const raw = 'opaque-128bit-token-7K9M';
      final digest = QrTokenHasher.hashOpaqueToken(raw);
      final hint = QrTokenHasher.nonUsableHint(raw);

      expect(digest.length, 64);
      expect(digest.contains(raw), isFalse);
      expect(hint, 'S4-op..9M');
      expect(hint.contains(raw), isFalse);
    });

    test('SupabaseAuthService persists sessions exclusively in SecureTokenStore (S1) & rejects weak PIN (S3)', () async {
      final tokenStore = InMemorySecureTokenStore();
      final authService = SupabaseAuthService(tokenStore: tokenStore);

      // Weak PIN < 6 chars MUST be rejected
      await expectLater(
        () => authService.provisionInitialLocalAdmin(
          institutionName: 'مدرسة النجاح',
          institutionCode: 'najah2026',
          institutionType: InstitutionCategory.school.wireValue,
          adminFullName: 'أ. خالد السعيد',
          adminIdentifier: 'admin',
          strongPin: '1234',
          studentRepo: studentRepo,
          userRepo: userRepo,
        ),
        throwsException,
      );

      final session = await authService.provisionInitialLocalAdmin(
        institutionName: 'مدرسة النجاح',
        institutionCode: 'najah2026',
        institutionType: InstitutionCategory.school.wireValue,
        adminFullName: 'أ. خالد السعيد',
        adminIdentifier: 'admin',
        strongPin: 'Strong#2026',
        studentRepo: studentRepo,
        userRepo: userRepo,
      );

      expect(session.appRole, AppRole.institutionOwner);
      expect(session.permissions.resultsPublish, isTrue);

      final restored = await authService.loadSavedSession(studentRepo: studentRepo);
      expect(restored, isNotNull);
      expect(restored!.email, 'admin');

      final platformSession = AuthSession(
        userId: 'platform-admin-1',
        userScope: 'platform',
        institutionId: '',
        institutionCode: '',
        institutionName: 'SEAS Platform',
        fullName: 'Platform Super Admin',
        email: 'platform@seas.example',
        role: AppRole.platformSuperAdmin.wireValue,
      );
      expect(platformSession.isPlatformScope, isTrue);
      expect(platformSession.isPlatformAdmin, isTrue);
      expect(platformSession.isInstitutionAdmin, isFalse);
      expect(platformSession.isAdmin, isFalse);

      final institutionSession = AuthSession(
        userId: 'institution-owner-1',
        userScope: 'institution',
        institutionId: 'inst-owner',
        institutionCode: 'owner',
        institutionName: 'Institution Owner',
        fullName: 'Institution Owner',
        email: 'owner@school.example',
        role: AppRole.institutionOwner.wireValue,
      );
      expect(institutionSession.isInstitutionAdmin, isTrue);
      expect(institutionSession.isAdmin, isTrue);
      expect(institutionSession.isPlatformAdmin, isFalse);

      await authService.clearSession();
      expect(await authService.loadSavedSession(studentRepo: studentRepo), isNull);
    });

    test('enforces canonical 15 commercial roles, separated OMR/review/publish/finance permissions, and immutable Student/Guardian read-only', () async {
      expect(AppRole.values.length, 15);
      expect(AppRole.fromWire('exam_officer'), AppRole.omrOperator);
      expect(AppRole.fromWire('institution_admin'), AppRole.institutionAdmin);
      expect(AppRole.fromWire('accountant'), AppRole.accountant);

      final operatorDefaults = UserPermissions.defaultsForRole(AppRole.omrOperator);
      expect(operatorDefaults.omrScan, isTrue);
      expect(operatorDefaults.omrReview, isFalse);
      expect(operatorDefaults.resultsApprove, isFalse);
      expect(operatorDefaults.resultsPublish, isFalse);

      final reviewerDefaults = UserPermissions.defaultsForRole(AppRole.answerReviewer);
      expect(reviewerDefaults.omrReview, isTrue);
      expect(reviewerDefaults.omrScan, isFalse);
      expect(reviewerDefaults.resultsPublish, isFalse);

      final accountantDefaults = UserPermissions.defaultsForRole(AppRole.accountant);
      expect(accountantDefaults.manageFees, isTrue);
      expect(accountantDefaults.recordFeePayments, isTrue);
      expect(accountantDefaults.resultsApprove, isFalse);
      expect(accountantDefaults.manageResultAccessPolicy, isFalse);

      // Platform roles are strictly platform-scoped: forged or cached local
      // institution permissions must never turn them into school operators.
      for (final platformRole in AppRole.values.where((role) => role.isPlatformRole)) {
        final defaults = UserPermissions.defaultsForRole(platformRole);
        expect(defaults.manageStudents, isFalse);
        expect(defaults.manageTeachers, isFalse);
        expect(defaults.manageHomework, isFalse);
        expect(defaults.manageFees, isFalse);
        expect(defaults.resultsPublish, isFalse);

        final forgedMap = UserPermissions.fromJsonMap(
          const <String, dynamic>{
            'manage_students': true,
            'manage_teachers': true,
            'homework.manage': true,
            'fees.manage': true,
            'results.publish': true,
          },
          role: platformRole,
        );
        expect(forgedMap.manageStudents, isFalse);
        expect(forgedMap.manageHomework, isFalse);
        expect(forgedMap.manageFees, isFalse);
        expect(forgedMap.resultsPublish, isFalse);

        final forgedJson = UserPermissions.fromJsonString(
          '{"manage_students":true,"manage_homework":true,"manage_fees":true}',
          role: platformRole,
        );
        expect(forgedJson.manageStudents, isFalse);
        expect(forgedJson.manageHomework, isFalse);
        expect(forgedJson.manageFees, isFalse);
      }

      // Forged JSON permissions on Student or Guardian MUST still collapse to readOnlyPortal
      final forgedStudent = UserPermissions.fromJsonMap(
        const <String, dynamic>{
          'manage_institution': true,
          'omr.scan': true,
          'results.approve': true,
          'results.publish': true,
        },
        role: AppRole.student,
      );
      expect(forgedStudent.manageInstitution, isFalse);
      expect(forgedStudent.omrScan, isFalse);
      expect(forgedStudent.resultsApprove, isFalse);
      expect(forgedStudent.resultsPublish, isFalse);

      final inst = await studentRepo.upsertInstitution(
        code: 'acad2026',
        name: 'أكاديمية المستقبل',
        institutionType: 'ACADEMY',
      );
      final localPlatformUser = await userRepo.upsertUser(
        institutionId: inst.id,
        fullName: 'SEAS Platform Operator',
        emailOrUsername: 'platform@seas.example',
        role: AppRole.platformSuperAdmin,
        permissions: UserPermissions.fullAdmin,
        newLocalPin: 'Platform#2026',
      );
      expect(localPlatformUser.permissions.manageStudents, isFalse);
      expect(localPlatformUser.permissions.manageHomework, isFalse);
      expect(localPlatformUser.permissions.manageFees, isFalse);
      expect(localPlatformUser.permissions.resultsPublish, isFalse);

      final teacher = await userRepo.upsertUser(
        institutionId: inst.id,
        fullName: 'أ. سارة العتيبي',
        emailOrUsername: 'sara@acad.edu',
        role: AppRole.teacher,
        newLocalPin: 'Teacher#99',
      );

      expect(
        await userRepo.authenticateLocal(emailOrUsername: 'sara@acad.edu', pinOrPassword: 'wrong'),
        isNull,
      );
      final ok = await userRepo.authenticateLocal(
        emailOrUsername: 'sara@acad.edu',
        pinOrPassword: 'Teacher#99',
      );
      expect(ok, isNotNull);
      expect(ok!.permissions.resultsPublish, isFalse);

      await userRepo.setUserActive(userId: teacher.id, isActive: false);
      expect(
        await userRepo.authenticateLocal(emailOrUsername: 'sara@acad.edu', pinOrPassword: 'Teacher#99'),
        isNull,
      );

      // Verify immutable audit entries were logged
      final audits = await instRepo.watchAuditLogs(inst.id).first;
      expect(audits.any((a) => a.action == 'user_created'), isTrue);
      expect(audits.any((a) => a.action == 'user_suspended'), isTrue);
    });
  });

  group('Phase 3 Core Institutional Management (Years, Structure, Subjects, Students, Guardians, Teacher Assignments)', () {
    test('manages complete educational structure, multi-student guardians, teacher assignments & announcements', () async {
      final inst = await studentRepo.upsertInstitution(code: 'seas_ent', name: 'مدارس التميز الأهلية');

      final year = await instRepo.upsertAcademicYear(
        institutionId: inst.id,
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final term = await instRepo.upsertTerm(
        institutionId: inst.id,
        academicYearId: year.id,
        name: 'الفصل الدراسي الأول',
        termOrder: 1,
        isCurrent: true,
      );
      expect(term.academicYearId, year.id);

      final stage = await instRepo.upsertAcademicUnit(
        institutionId: inst.id,
        academicYearId: year.id,
        name: 'المرحلة الثانوية',
        unitLevel: 'stage',
      );
      final classUnit = await instRepo.upsertAcademicUnit(
        institutionId: inst.id,
        academicYearId: year.id,
        parentId: stage.id,
        name: 'الصف الثالث - أ',
        unitLevel: 'class',
      );
      final math = await instRepo.upsertSubject(
        institutionId: inst.id,
        stageUnitId: stage.id,
        code: 'MATH301',
        name: 'الرياضيات',
        nameEn: 'Mathematics',
      );

      final stu1 = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicUnitId: classUnit.id,
        academicNumber: '2026001',
        seatingNumber: 'A-101',
        fullName: 'أحمد العلي',
        classSection: classUnit.name,
      );
      final stu2 = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicUnitId: classUnit.id,
        academicNumber: '2026002',
        seatingNumber: 'A-102',
        fullName: 'محمد العلي',
        classSection: classUnit.name,
      );
      expect(stu1.qrIdentityCode, isNotNull);
      expect(stu1.seatingNumber, 'A-101');

      // Archive student without losing record
      await studentRepo.setStudentEnrollmentStatus(studentId: stu2.id, enrollmentStatus: 'archived');
      final activeOnly = await studentRepo.watchStudents(inst.id, includeArchived: false).first;
      expect(activeOnly.length, 1);

      // Guardian linked to BOTH students (M:N multi-student support)
      final guardian = await instRepo.upsertGuardian(
        institutionId: inst.id,
        userId: 'guard-uid-1',
        fullName: 'سالم العلي',
        phone: '0551112222',
        email: 'salem@family.edu',
      );
      await instRepo.linkStudentToGuardian(
        institutionId: inst.id,
        studentId: stu1.id,
        guardianId: guardian.id,
        relationshipType: 'father',
      );
      await instRepo.linkStudentToGuardian(
        institutionId: inst.id,
        studentId: stu2.id,
        guardianId: guardian.id,
        relationshipType: 'father',
      );

      final links = await instRepo.watchStudentGuardianLinks(inst.id).first;
      expect(links.length, 2);

      // Explicit Teacher Assignment
      final teacher = await userRepo.upsertUser(
        institutionId: inst.id,
        fullName: 'أ. فهد الحربي',
        emailOrUsername: 'fahad@seas.edu',
        role: AppRole.teacher,
        newLocalPin: 'Pass#1234',
      );
      final assignment = await instRepo.upsertTeacherAssignment(
        institutionId: inst.id,
        teacherId: teacher.id,
        subjectId: math.id,
        academicUnitId: classUnit.id,
        academicYearId: year.id,
        termId: term.id,
      );
      expect(assignment.subjectId, math.id);

      // Announcement
      await instRepo.publishAnnouncement(
        institutionId: inst.id,
        audience: 'students_guardians',
        title: 'جدول الاختبارات النهائية',
        body: 'تبدأ الاختبارات يوم الأحد القادم.',
      );

      // Verify Authenticated Guardian Multi-Student Portal via BackendGateway (MockClient)
      final mockClient = MockClient((http.Request req) async {
        expect(req.headers['Authorization'], 'Bearer valid-guardian-jwt');
        if (req.url.path.endsWith('/student_guardians')) {
          return http.Response(
            jsonEncode([
              {
                'student_id': stu1.id,
                'relationship_type': 'father',
                'can_view_results': true,
                'can_view_schedule': true,
                'can_receive_announcements': true,
                'students': {
                  'id': stu1.id,
                  'academic_number': stu1.academicNumber,
                  'seating_number': stu1.seatingNumber,
                  'full_name': stu1.fullName,
                  'class_section': stu1.classSection,
                  'enrollment_status': 'active',
                },
              },
              {
                'student_id': stu2.id,
                'relationship_type': 'father',
                'can_view_results': true,
                'can_view_schedule': true,
                'can_receive_announcements': true,
                'students': {
                  'id': stu2.id,
                  'academic_number': stu2.academicNumber,
                  'seating_number': stu2.seatingNumber,
                  'full_name': stu2.fullName,
                  'class_section': stu2.classSection,
                  'enrollment_status': 'active',
                },
              },
            ]),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.url.path.endsWith('/student_exam_results')) {
          return http.Response(
            jsonEncode([
              {
                'id': 'res-1',
                'exam_id': 'ex-1',
                'scoring_policy_used': 'HIGHEST_APPROVED',
                'approved_attempts_count': 1,
                'official_score': 94.0,
                'official_total_marks': 100.0,
                'official_percentage': 94.0,
                'used_percentage_normalization': false,
                'exams': {
                  'title': 'الاختبار النصفي',
                  'subject_name': 'الرياضيات',
                  'exam_date': '2026-12-16',
                },
              },
            ]),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('[]', 200);
      });

      final portalService = StudentGuardianPortalService(
        db: db,
        backend: SupabaseBackendAdapter(
          httpClient: mockClient,
          baseUrl: 'https://test.supabase.co',
          publishableKey: 'sb_publishable_test',
        ).asBackendGateway(),
      );

      final guardianSession = AuthSession(
        userId: 'guard-uid-1',
        institutionId: inst.id,
        institutionCode: inst.code,
        institutionName: inst.name,
        fullName: guardian.fullName,
        email: guardian.email!,
        role: AppRole.guardian.wireValue,
        accessToken: 'valid-guardian-jwt',
        isOfflineMode: false,
      );

      final snap = await portalService.loadPortalSnapshot(
        session: guardianSession,
        selectedStudentId: stu2.id,
      );
      expect(snap.isGuardianView, isTrue);
      expect(snap.linkedStudents.length, 2);
      expect(snap.selectedStudent?.studentId, stu2.id);
      expect(snap.publishedResults.single.officialScore, 94.0);
    });

    test('imports Question Bank CSV and embeds IBM Plex Sans Arabic + Logo in PDF', () async {
      final logoImg = img.Image(width: 16, height: 16);
      img.fill(logoImg, color: img.ColorRgb8(16, 40, 63));
      final logoBytes = Uint8List.fromList(img.encodePng(logoImg));

      final inst = await studentRepo.upsertInstitution(
        code: 'branded',
        name: 'مركز الإبداع',
        institutionType: 'TRAINING_CENTER',
        logoBase64: base64Encode(logoBytes),
      );

      final drafts = DriftQuestionBankRepository.parseQuestionsCsv(
        DriftQuestionBankRepository.buildQuestionsCsvTemplate(),
      );
      expect(await qBankRepo.importQuestionsBatch(institutionId: inst.id, drafts: drafts), 3);

      final pdfGen = OfflinePdfSheetGenerator(fontLoader: _loadDiskFonts);
      final pdfBytes = await pdfGen.generateBubbleSheetsPdf(
        pages: [
          BubbleSheetPageData(
            institutionName: inst.name,
            institutionLogoBytes: inst.logoBytes,
            examTitle: 'تقييم دورة تحليل البيانات',
            subjectName: 'تحليل البيانات',
            academicUnitName: 'المجموعة المسائية',
            examDateIso: '2026-12-16',
            versionCode: 'A',
            identityMode: SheetIdentityMode.studentIdBubbleGrid,
            questions: const [
              SheetQuestionSpec(questionNumber: 1, type: OmrQuestionType.mcq, correctOption: '1'),
            ],
          ),
        ],
      );
      expect(ascii.decode(pdfBytes.sublist(0, 5)), '%PDF-');
    });
  });
}
