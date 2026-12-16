import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:seas_mobile/src/core/config/institution_terminology.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_student_repository.dart';
import 'package:seas_mobile/src/features/auth/data/repositories/drift_user_management_repository.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/rbac_permissions.dart';
import 'package:seas_mobile/src/features/exams/data/repositories/drift_exam_repository.dart';
import 'package:seas_mobile/src/features/omr_grading/data/repositories/drift_submission_repository.dart';
import 'package:seas_mobile/src/features/omr_grading/domain/entities/omr_grading_models.dart';
import 'package:seas_mobile/src/features/portal/data/learner_portal_service.dart';
import 'package:seas_mobile/src/features/question_bank/data/repositories/drift_question_bank_repository.dart';
import 'package:seas_mobile/src/features/sheet_generator/data/services/offline_pdf_sheet_generator.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';
import 'package:seas_mobile/src/sync/data/supabase_rest_gateway.dart';

Future<EmbeddedArabicFonts> _loadDiskFonts() async {
  final reg = await File('assets/fonts/SeasArabic-Regular.ttf').readAsBytes();
  final bold = await File('assets/fonts/SeasArabic-Bold.ttf').readAsBytes();
  return EmbeddedArabicFonts(regularTtf: reg, boldTtf: bold);
}

void main() {
  late AppDatabase db;
  late DriftStudentRepository studentRepo;
  late DriftUserManagementRepository userRepo;
  late DriftQuestionBankRepository qBankRepo;
  late DriftExamRepository examRepo;
  late DriftSubmissionRepository subRepo;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    studentRepo = DriftStudentRepository(db);
    userRepo = DriftUserManagementRepository(db);
    qBankRepo = DriftQuestionBankRepository(db);
    examRepo = DriftExamRepository(db);
    subRepo = DriftSubmissionRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('Universal Institution Terminology, RBAC Permissions, Question Bank & Read-Only Portal', () {
    test('adapts Arabic terminology cleanly across schools, institutes, universities & training centers', () {
      expect(InstitutionTerminology.fromWire('SCHOOL').learnerPluralAr, 'الطلاب');
      expect(InstitutionTerminology.fromWire('TRAINING_CENTER').learnerPluralAr, 'المتدرّبون');
      expect(InstitutionTerminology.fromWire('TRAINING_CENTER').instructorLabelAr, 'المدرّب / المحاضر');
      expect(InstitutionTerminology.fromWire('UNIVERSITY').idNumberLabelAr, 'الرقم الجامعي');
      expect(InstitutionTerminology.fromWire('ACADEMY').learnerSingularAr, 'المتعلّم');
    });

    test('enforces granular Admin RBAC permissions and strict zero-write isolation for learners/guardians', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'acad2026',
        name: 'أكاديمية المستقبل للتدريب',
        institutionType: 'ACADEMY',
      );

      final admin = await userRepo.ensureDefaultAdminAccount(institutionId: inst.id);
      expect(admin.role, AppRole.admin);
      expect(admin.permissions.manageInstitution, isTrue);

      // Admin creates an Instructor with restricted permissions (cannot export or manage settings)
      final teacher = await userRepo.upsertUser(
        institutionId: inst.id,
        fullName: 'أ. سارة العتيبي',
        emailOrUsername: 'sara@acad.edu',
        role: AppRole.teacher,
        permissions: UserPermissions.defaultsForRole(AppRole.teacher).copyWith(
          exportReports: false,
          manageInstitution: false,
        ),
        newLocalPin: '5678',
      );

      // Verify local PIN authentication
      final wrongPin = await userRepo.authenticateLocal(
        emailOrUsername: 'sara@acad.edu',
        pinOrPassword: '0000',
      );
      expect(wrongPin, isNull);

      final okLogin = await userRepo.authenticateLocal(
        emailOrUsername: 'sara@acad.edu',
        pinOrPassword: '5678',
      );
      expect(okLogin, isNotNull);
      expect(okLogin!.permissions.manageQuestionBank, isTrue);
      expect(okLogin.permissions.exportReports, isFalse);
      expect(okLogin.permissions.manageInstitution, isFalse);

      // Deactivating user immediately blocks login
      await userRepo.setUserActive(userId: teacher.id, isActive: false);
      final disabledLogin = await userRepo.authenticateLocal(
        emailOrUsername: 'sara@acad.edu',
        pinOrPassword: '5678',
      );
      expect(disabledLogin, isNull);

      // Tampered JSON for student/guardian role MUST still be forced Read-Only
      final forgedStudentPerms = UserPermissions.fromJsonMap(
        const {'manage_institution': true, 'grade_sheets': true, 'manage_exams': true},
        role: AppRole.student,
      );
      expect(forgedStudentPerms.manageInstitution, isFalse);
      expect(forgedStudentPerms.gradeSheets, isFalse);
      expect(forgedStudentPerms.manageExams, isFalse);
    });

    test('supports manual & automated CSV Question Bank import and builds exam key specs', () async {
      final inst = await studentRepo.upsertInstitution(code: 'qbank_inst', name: 'معهد التقنية');

      final template = DriftQuestionBankRepository.buildQuestionsCsvTemplate();
      final drafts = DriftQuestionBankRepository.parseQuestionsCsv(template);
      expect(drafts.length, 3);
      expect(drafts[0].questionType, OmrQuestionType.mcq);
      expect(drafts[1].questionType, OmrQuestionType.trueFalse);
      expect(drafts[1].correctOption, 'T');

      final inserted = await qBankRepo.importQuestionsBatch(
        institutionId: inst.id,
        drafts: drafts,
      );
      expect(inserted, 3);

      final savedList = await qBankRepo.watchQuestions(inst.id).first;
      expect(savedList.length, 3);
      final spec = savedList.first.toSheetQuestionSpec(1);
      expect(spec.questionNumber, 1);
    });

    test('Learner/Guardian Portal returns ONLY the matching learner published results with phone verification', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'portal2026',
        name: 'جامعة النور',
        institutionType: 'UNIVERSITY',
        portalEnabled: true,
      );

      final learnerA = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: '440101',
        fullName: 'عبدالله السبيعي',
        classSection: 'المستوى الرابع',
        guardianPhone: '0551239876',
      );
      final learnerB = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: '440102',
        fullName: 'ناصر المالكي',
        guardianPhone: '0550001111',
      );

      final exam = await examRepo.upsertExam(
        institutionId: inst.id,
        title: 'اختبار قواعد البيانات',
        subjectName: 'نظم قواعد البيانات',
        examDateIso: '2026-12-16',
        answerKeysByVersion: const {
          'A': [
            SheetQuestionSpec(questionNumber: 1, type: OmrQuestionType.trueFalse, correctOption: 'T', marks: 10.0),
          ],
        },
      );

      OmrSheetGradingResult makeGrade(double score, int corr, int wrong) => OmrSheetGradingResult(
            engineName: 'test',
            qrPayload: null,
            resolvedStudentCode: null,
            resolvedVersionCode: 'A',
            studentIdRead: null,
            fiducialsDetected: true,
            detectedFiducialPixels: null,
            totalScore: score,
            maxScore: 10.0,
            correctCount: corr,
            wrongCount: wrong,
            blankCount: 0,
            doubleMarkCount: 0,
            requiresReview: false,
            processingMs: 12.0,
            questionGrades: const [],
            annotatedAuditImageJpeg: null,
            gradedAtUtc: DateTime.now().toUtc(),
          );

      await subRepo.saveGradingResult(
        institutionId: inst.id,
        examId: exam.id,
        studentId: learnerA.id,
        gradingResult: makeGrade(10.0, 1, 0),
      );
      await subRepo.saveGradingResult(
        institutionId: inst.id,
        examId: exam.id,
        studentId: learnerB.id,
        gradingResult: makeGrade(0.0, 0, 1),
      );

      final mockClient = MockClient((_) async => http.Response('offline', 503));
      final portal = LearnerPortalService(
        db: db,
        gateway: SupabaseRestGateway(
          httpClient: mockClient,
          baseUrl: 'https://test.supabase.co',
          publishableKey: 'sb_publishable_test',
        ),
      );

      // Wrong phone tail MUST be rejected
      await expectLater(
        () => portal.fetchLearnerResults(
          institutionCode: 'portal2026',
          academicNumber: '440101',
          guardianPhone: '0000',
          preferCloud: false,
        ),
        throwsException,
      );

      // Correct phone tail returns ONLY learnerA's result (never learnerB's)
      final snap = await portal.fetchLearnerResults(
        institutionCode: 'portal2026',
        academicNumber: '440101',
        guardianPhone: '9876',
        preferCloud: false,
      );
      expect(snap.learnerName, 'عبدالله السبيعي');
      expect(snap.results.length, 1);
      expect(snap.results.single.finalScore, 10.0);
      expect(snap.results.single.percentage, 100.0);
    });

    test('renders Admin uploaded Institution Logo cleanly inside A4 OMR Bubble Sheet PDF', () async {
      // Create a genuine 16x16 PNG logo in memory
      final logoImg = img.Image(width: 16, height: 16);
      img.fill(logoImg, color: img.ColorRgb8(27, 54, 93));
      final logoBytes = Uint8List.fromList(img.encodePng(logoImg));

      final inst = await studentRepo.upsertInstitution(
        code: 'branded',
        name: 'مركز الإبداع التدريبي',
        institutionType: 'TRAINING_CENTER',
        logoBase64: base64Encode(logoBytes),
      );
      expect(inst.logoBytes, isNotNull);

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
