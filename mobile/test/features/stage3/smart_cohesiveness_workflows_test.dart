import 'dart:typed_data';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/src/core/l10n/seas_strings.dart';
import 'package:seas_mobile/src/core/security/password_kdf.dart';
import 'package:seas_mobile/src/core/security/secure_token_store.dart';
import 'package:seas_mobile/src/core/theme/seas_theme.dart';
import 'package:seas_mobile/src/core/utils/user_friendly_errors.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/database/database_providers.dart';
import 'package:seas_mobile/src/database/repository_providers.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_institutional_repository.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_student_repository.dart';
import 'package:seas_mobile/src/features/auth/data/repositories/drift_user_management_repository.dart';
import 'package:seas_mobile/src/features/auth/data/supabase_auth_service.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/auth_session.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/rbac_permissions.dart';
import 'package:seas_mobile/src/features/auth/presentation/screens/unified_login_screen.dart';
import 'package:seas_mobile/src/features/exams/domain/entities/exam_section_builder.dart';
import 'package:seas_mobile/src/features/mobile_app/presentation/screens/owner_mobile_executive_shell.dart';
import 'package:seas_mobile/src/features/mobile_app/presentation/screens/teacher_mobile_companion_shell.dart';
import 'package:seas_mobile/src/features/omr_grading/data/engine/pure_dart_isolate_omr_engine.dart';
import 'package:seas_mobile/src/features/omr_grading/data/engine/synthetic_sheet_renderer.dart';
import 'package:seas_mobile/src/features/omr_grading/data/repositories/drift_submission_repository.dart';
import 'package:seas_mobile/src/features/omr_grading/domain/entities/omr_grading_models.dart';
import 'package:seas_mobile/src/features/pilot_ops/data/repositories/drift_pilot_operations_repository.dart';
import 'package:seas_mobile/src/features/pilot_ops/presentation/screens/homework_screen.dart';
import 'package:seas_mobile/src/features/question_bank/data/repositories/drift_question_bank_repository.dart';
import 'package:seas_mobile/src/features/reports/data/exporters/offline_xlsx_gradebook_exporter.dart';
import 'package:seas_mobile/src/features/reports/domain/entities/exam_analytics.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';
import 'package:seas_mobile/src/features/shell/presentation/screens/seas_app_shell.dart';
import 'package:seas_mobile/src/features/stage2_integration/data/repositories/drift_stage2_integration_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

AppDatabase _openWidgetTestMemoryDb() {
  return AppDatabase.forTesting(
    DatabaseConnection(
      NativeDatabase.memory(),
      closeStreamsSynchronously: true,
    ),
  );
}

void main() {
  group('Smart Cohesiveness — Teacher Excel (.xlsx) Import & Auto-Account Provisioning', () {
    late AppDatabase db;
    late DriftStudentRepository stuRepo;
    late DriftStage2IntegrationRepository s2Repo;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      stuRepo = DriftStudentRepository(db);
      s2Repo = DriftStage2IntegrationRepository(db);
      await stuRepo.upsertInstitution(id: 'inst-sc', code: 'sc', name: 'مدرسة الترابط', institutionType: 'SCHOOL');
    });

    tearDown(() async {
      await db.close();
    });

    test('Exports real Arabic .xlsx template, parses it back cleanly, and auto-activates teacher accounts without double entry', () async {
      final xlsxBytes = OfflineXlsxGradebookExporter.exportTeachersTemplateXlsx();
      final parsed = OfflineXlsxGradebookExporter.parseTeachersFile(xlsxBytes);
      expect(parsed.length, 2);
      expect(parsed.first.fullName, 'أ. محمد أحمد الصالح');
      expect(parsed.first.employeeCode, 'T-101');
      expect(parsed.first.email, 'mohammed@school.edu');

      final res1 = await s2Repo.importTeachersBulk(
        institutionId: 'inst-sc',
        rows: <Map<String, String?>>[
          for (final r in parsed)
            <String, String?>{
              'full_name': r.fullName,
              'employee_code': r.employeeCode,
              'specialization': r.specialization,
              'phone': r.phone,
              'email': r.email,
            },
        ],
        autoCreateAccounts: true,
        actorUserId: 'admin-1',
      );
      expect(res1.createdProfilesCount, 2);
      expect(res1.createdAccountsCount, 2);
      expect(res1.skippedCount, 0);

      // Verify linked AppUser + active teacher role + verifiable PBKDF2 PIN
      final firstProv = res1.provisioned.first;
      expect(firstProv.profile.hasLinkedAccount, isTrue);
      expect(firstProv.initialPin, isNotNull);
      final userRow = await (db.select(db.appUsers)..where((u) => u.id.equals(firstProv.profile.userId!))).getSingle();
      expect(userRow.role, 'teacher');
      expect(userRow.isActive, isTrue);
      expect(PasswordKdf.verifySecret(firstProv.initialPin!, userRow.localPinHash!), isTrue);

      // Re-importing identical Excel skips duplicates safely (0 new, 2 skipped)
      final res2 = await s2Repo.importTeachersBulk(
        institutionId: 'inst-sc',
        rows: <Map<String, String?>>[
          for (final r in parsed)
            <String, String?>{
              'full_name': r.fullName,
              'employee_code': r.employeeCode,
              'specialization': r.specialization,
              'phone': r.phone,
              'email': r.email,
            },
        ],
        autoCreateAccounts: true,
        actorUserId: 'admin-1',
      );
      expect(res2.createdProfilesCount, 0);
      expect(res2.skippedCount, 2);
    });
  });

  group('Smart Cohesiveness — Teacher Schedule Link + Quick Setup + Automatic Academic Year Rollover', () {
    late AppDatabase db;
    late DriftStudentRepository stuRepo;
    late DriftInstitutionalRepository instRepo;
    late DriftStage2IntegrationRepository s2Repo;
    late DriftPilotOperationsRepository pilotRepo;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      stuRepo = DriftStudentRepository(db);
      instRepo = DriftInstitutionalRepository(db);
      s2Repo = DriftStage2IntegrationRepository(db);
      pilotRepo = DriftPilotOperationsRepository(db);
      await stuRepo.upsertInstitution(id: 'inst-ro', code: 'ro', name: 'مدرسة الترحيل', institutionType: 'SCHOOL');
    });

    tearDown(() async {
      await db.close();
    });

    test('Linking teacher account unifies timetable slots created before login & watchTimetable matches teacherIds', () async {
      final quick = await s2Repo.seedQuickSchoolTemplate(
        institutionId: 'inst-ro',
        templateType: 'secondary_10_12',
        academicYearName: '2026-2027',
      );
      expect(quick.unitsCreated, greaterThanOrEqualTo(10));
      expect(quick.subjectsCreated, 7);
      expect(quick.bellsCreated, 8);

      final units = await instRepo.watchAcademicUnits('inst-ro').first;
      final section10A = units.firstWhere((u) => u.unitLevel == 'section');
      final math = (await instRepo.watchSubjects('inst-ro').first).first;

      // Teacher added first without login, assigned, and placed in timetable
      final teacher = await s2Repo.createTeacherProfile(
        institutionId: 'inst-ro',
        fullName: 'أ. طارق',
        employeeCode: 'T-55',
      );
      await instRepo.upsertTeacherAssignment(
        institutionId: 'inst-ro',
        teacherId: teacher.id,
        subjectId: math.id,
        academicUnitId: section10A.id,
        academicYearId: quick.academicYearId,
      );
      await pilotRepo.upsertTimetableSlot(
        institutionId: 'inst-ro',
        academicYearId: quick.academicYearId,
        academicUnitId: section10A.id,
        subjectId: math.id,
        teacherId: teacher.id,
        dayOfWeek: 0,
        periodNumber: 1,
        startTime: '07:45',
        endTime: '08:30',
      );

      // Link teacher profile later -> timetable slot automatically migrates to linked userId!
      await s2Repo.linkTeacherProfileToUser(
        institutionId: 'inst-ro',
        teacherProfileId: teacher.id,
        userId: 'user-tariq-99',
      );

      final slotsByUserId = await pilotRepo.watchTimetable('inst-ro', teacherId: 'user-tariq-99').first;
      expect(slotsByUserId.length, 1);
      final slotsBySet =
          await pilotRepo.watchTimetable('inst-ro', teacherIds: <String>{teacher.id, 'user-tariq-99'}).first;
      expect(slotsBySet.length, 1);
    });

    test('Automatic Academic Year Rollover promotes students, retains exceptions, graduates final grade & preserves guardians', () async {
      final quick = await s2Repo.seedQuickSchoolTemplate(
        institutionId: 'inst-ro',
        templateType: 'secondary_10_12',
        academicYearName: '2026-2027',
      );

      final units = await instRepo.watchAcademicUnits('inst-ro').first;
      final sec10A = units.firstWhere(
        (u) => u.unitLevel == 'section' && u.name.contains('الأول الثانوي') && u.name.contains('شعبة أ'),
      );
      final sec12A = units.firstWhere(
        (u) => u.unitLevel == 'section' && u.name.contains('الثالث الثانوي') && u.name.contains('شعبة أ'),
      );
      final math = (await instRepo.watchSubjects('inst-ro').first).first;

      final teacherProv = await s2Repo.createTeacherProfileWithAutoAccount(
        institutionId: 'inst-ro',
        fullName: 'أ. خالد',
        employeeCode: 'T-10',
      );
      await instRepo.upsertTeacherAssignment(
        institutionId: 'inst-ro',
        teacherId: teacherProv.profile.userId!,
        subjectId: math.id,
        academicUnitId: sec10A.id,
        academicYearId: quick.academicYearId,
      );

      final stuPromote = await stuRepo.upsertStudent(
        institutionId: 'inst-ro',
        academicNumber: '2026001',
        fullName: 'أحمد الناجح',
        academicUnitId: sec10A.id,
        classSection: sec10A.name,
      );
      await pilotRepo.findOrCreateGuardianAndLink(
        institutionId: 'inst-ro',
        studentId: stuPromote.id,
        guardianFullName: 'والد أحمد',
        guardianPhone: '+967777000001',
      );

      final stuRetain = await stuRepo.upsertStudent(
        institutionId: 'inst-ro',
        academicNumber: '2026002',
        fullName: 'باسم المعيد',
        academicUnitId: sec10A.id,
        classSection: sec10A.name,
      );
      final stuGrad = await stuRepo.upsertStudent(
        institutionId: 'inst-ro',
        academicNumber: '2026003',
        fullName: 'سالم المتخرج',
        academicUnitId: sec12A.id,
        classSection: sec12A.name,
      );

      final summary = await s2Repo.executeAcademicYearRollover(
        institutionId: 'inst-ro',
        sourceAcademicYearId: quick.academicYearId,
        newYearName: '2027-2028',
        newStartDateIso: '2027-09-01',
        newEndDateIso: '2028-06-30',
        retainedStudentIds: <String>{stuRetain.id},
        copyBellSchedule: true,
        copyTeacherAssignments: true,
        actorUserId: 'owner-1',
      );

      expect(summary.promotedStudentsCount, 1);
      expect(summary.retainedStudentsCount, 1);
      expect(summary.graduatedStudentsCount, 1);
      expect(summary.clonedBellsCount, 8);
      expect(summary.clonedAssignmentsCount, 1);

      final allStudents = await stuRepo.watchStudents('inst-ro', includeArchived: true).first;
      final afterPromote = allStudents.firstWhere((s) => s.id == stuPromote.id);
      final afterRetain = allStudents.firstWhere((s) => s.id == stuRetain.id);
      final afterGrad = allStudents.firstWhere((s) => s.id == stuGrad.id);

      expect(afterPromote.classSection, contains('الثاني الثانوي'));
      expect(afterPromote.enrollmentStatus, 'active');
      expect(afterRetain.classSection, contains('الأول الثانوي'));
      expect(afterRetain.enrollmentStatus, 'active');
      expect(afterGrad.enrollmentStatus, 'graduated');

      // Guardian link preserved automatically across rollover!
      final links = await instRepo.watchStudentGuardianLinks('inst-ro').first;
      expect(links.any((l) => l.studentId == stuPromote.id), isTrue);
    });
  });

  group('Smart Cohesiveness — Logical Homework RBAC (Teacher Create vs Admin Oversight)', () {
    Widget wrapHomeworkScreen(AppDatabase db, InMemorySecureTokenStore secureStore, Widget child) {
      return ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureTokenStoreProvider.overrideWithValue(secureStore),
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
          theme: SeasTheme.light(isDesktop: false, locale: const Locale('ar')),
          home: Scaffold(body: child),
        ),
      );
    }

    testWidgets('Admin Oversight mode hides New Homework button and displays oversight banner', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = _openWidgetTestMemoryDb();
      final secureStore = InMemorySecureTokenStore();

      await tester.pumpWidget(
        wrapHomeworkScreen(
          db,
          secureStore,
          const HomeworkScreen(
            institutionId: 'inst-hw',
            currentUserId: 'owner-1',
            canManage: false,
            canGrade: false,
            isOversightOnly: true,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(find.text('واجب جديد'), findsNothing);
      expect(find.textContaining('وضع الإشراف والنتائج'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(db.close);
    });

    testWidgets('Teacher mode shows New Homework button without oversight banner', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = _openWidgetTestMemoryDb();
      final secureStore = InMemorySecureTokenStore();

      await tester.pumpWidget(
        wrapHomeworkScreen(
          db,
          secureStore,
          const HomeworkScreen(
            institutionId: 'inst-hw',
            currentUserId: 'teacher-1',
            canManage: true,
            canGrade: true,
            isOversightOnly: false,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(find.text('واجب جديد'), findsOneWidget);
      expect(find.textContaining('وضع الإشراف والنتائج'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(db.close);
    });
  });

  group('Commercial Cleanup — Friendly Errors, Q-Bank Excel (.xlsx) & Unmatched OMR Student Linking', () {
    test('UserFriendlyErrors hides Supabase/SQL/Socket leaks while preserving clean Arabic messages', () {
      final netAr = UserFriendlyErrors.format(
        Exception('SocketException: Failed host lookup: unoqmiqsuuzwowxpdvab.supabase.co'),
        isArabic: true,
      );
      expect(netAr.toLowerCase(), isNot(contains('supabase')));
      expect(netAr.toLowerCase(), isNot(contains('socketexception')));
      expect(netAr, contains('الإنترنت'));

      final authEn = UserFriendlyErrors.format(
        Exception('[401] invalid_grant: Invalid login credentials'),
        isArabic: false,
      );
      expect(authEn, contains('Invalid credentials'));

      final cleanAr = UserFriendlyErrors.format(
        Exception('يرجى إدخال البريد الإلكتروني الصحيح.'),
        isArabic: true,
      );
      expect(cleanAr, 'يرجى إدخال البريد الإلكتروني الصحيح.');
    });

    test('Question Bank .xlsx template round-trips both MCQ and True/False rows cleanly', () {
      final bytes = OfflineXlsxGradebookExporter.exportQuestionBankTemplateXlsx();
      final drafts = DriftQuestionBankRepository.parseQuestionsFile(bytes);
      expect(drafts.length, 2);
      expect(drafts[0].subjectName, 'الرياضيات');
      expect(drafts[0].questionType, OmrQuestionType.mcq);
      expect(drafts[0].correctOption, '2');
      expect(drafts[1].subjectName, 'العلوم');
      expect(drafts[1].questionType, OmrQuestionType.trueFalse);
      expect(drafts[1].correctOption, 'T');
    });

    test('Unmatched OMR sheet requires review without creating fake students and links cleanly via reassignStudent',
        () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final stuRepo = DriftStudentRepository(db);
      final subRepo = DriftSubmissionRepository(db);

      await stuRepo.upsertInstitution(id: 'inst-omr', code: 'omr', name: 'مدرسة النور', institutionType: 'SCHOOL');
      final realStudent = await stuRepo.upsertStudent(
        institutionId: 'inst-omr',
        academicNumber: '202699',
        fullName: 'يوسف سالم',
      );

      final gradingResult = OmrSheetGradingResult(
        engineName: 'pure_dart_test',
        qrPayload: null,
        resolvedStudentCode: null,
        resolvedVersionCode: 'A',
        studentIdRead: null,
        fiducialsDetected: true,
        detectedFiducialPixels: null,
        questionGrades: const <OmrQuestionGrade>[
          OmrQuestionGrade(
            questionNumber: 1,
            questionType: OmrQuestionType.mcq,
            correctOption: '2',
            detectedOption: '2',
            fillRatios: <String, double>{'1': 0.05, '2': 0.85, '3': 0.04, '4': 0.03},
            flag: OmrAnswerFlag.ok,
            isCorrect: true,
            earnedMarks: 1.0,
            maxMarks: 1.0,
          ),
        ],
        totalScore: 1.0,
        maxScore: 1.0,
        correctCount: 1,
        wrongCount: 0,
        blankCount: 0,
        doubleMarkCount: 0,
        requiresReview: false,
        processingMs: 42.0,
        annotatedAuditImageJpeg: null,
        gradedAtUtc: DateTime.now().toUtc(),
      );

      final unmatched = await subRepo.saveGradingResult(
        institutionId: 'inst-omr',
        examId: 'exam-omr-1',
        studentId: 'UNMATCHED:scan_0',
        gradedBy: 'teacher-1',
        gradingResult: gradingResult,
      );
      expect(unmatched.requiresReview, isTrue);

      // Roster still has ONLY the 1 real enrolled student (zero synthetic fake students!)
      final roster = await stuRepo.watchStudents('inst-omr').first;
      expect(roster.length, 1);

      final linked = await subRepo.reassignStudent(
        submissionId: unmatched.id,
        newStudentId: realStudent.id,
      );
      expect(linked.studentId, realStudent.id);
      expect(linked.requiresReview, isFalse);
      expect(linked.isManualOverride, isTrue);

      // StudentGradeRow handles UNMATCHED & short IDs without RangeError
      final unmatchedRow = StudentGradeRow(student: null, submission: unmatched);
      expect(unmatchedRow.studentName, contains('بانتظار'));
      expect(unmatchedRow.academicNumber, 'غير مربوط');
    });

    test('Multi-version OMR grading automatically grades Form B & Form D against their exact keys (NOT Form A) and flags missing version',
        () async {
      List<SheetQuestionSpec> buildKey(String mcqOpt, String tfOpt) => List<SheetQuestionSpec>.generate(
            20,
            (i) => SheetQuestionSpec(
              questionNumber: i + 1,
              type: i < 4 ? OmrQuestionType.trueFalse : OmrQuestionType.mcq,
              correctOption: i < 4 ? tfOpt : mcqOpt,
              marks: 1.0,
            ),
          );

      final keyA = buildKey('1', 'T');
      final keyB = buildKey('2', 'F');
      final keyC = buildKey('3', 'T');
      final keyD = buildKey('4', 'F');
      final allKeys = <String, List<SheetQuestionSpec>>{
        'A': keyA,
        'B': keyB,
        'C': keyC,
        'D': keyD,
      };
      final spec = OmrSheetLayoutSpec.forQuestionCount(
        20,
        identityMode: SheetIdentityMode.studentIdBubbleGrid,
      );
      const engine = PureDartIsolateOmrEngine();

      // 1. Form B sheet shaded with Form B's answers -> MUST score 20/20 (would be 0/20 on Form A!)
      final pngB = await SyntheticSheetRenderer.renderPngAsync(
        SyntheticSheetOptions(
          layoutSpec: spec,
          questions: keyB,
          markedAnswers: {for (final q in keyB) q.questionNumber: [q.correctOption]},
          shadedStudentId: '260011',
          shadedVersionCode: 'B',
        ),
      );
      final resB = await engine.gradeSheet(
        OmrGradingInput(
          imageBytes: pngB,
          layoutSpec: spec,
          answerKey: keyA,
          answerKeysByVersion: allKeys,
        ),
      );
      expect(resB.resolvedVersionCode, 'B');
      expect(resB.correctCount, 20);
      expect(resB.totalScore, 20.0);
      expect(resB.requiresReview, isFalse);

      // 2. Form D sheet shaded with Form D's answers -> MUST score 20/20!
      final pngD = await SyntheticSheetRenderer.renderPngAsync(
        SyntheticSheetOptions(
          layoutSpec: spec,
          questions: keyD,
          markedAnswers: {for (final q in keyD) q.questionNumber: [q.correctOption]},
          shadedStudentId: '260022',
          shadedVersionCode: 'D',
        ),
      );
      final resD = await engine.gradeSheet(
        OmrGradingInput(
          imageBytes: pngD,
          layoutSpec: spec,
          answerKey: keyA,
          answerKeysByVersion: allKeys,
        ),
      );
      expect(resD.resolvedVersionCode, 'D');
      expect(resD.correctCount, 20);
      expect(resD.totalScore, 20.0);
      expect(resD.requiresReview, isFalse);

      // 3. Multi-version exam with NO version shaded -> MUST flag requiresReview = true!
      final pngNoVer = await SyntheticSheetRenderer.renderPngAsync(
        SyntheticSheetOptions(
          layoutSpec: spec,
          questions: keyA,
          markedAnswers: {for (final q in keyA) q.questionNumber: [q.correctOption]},
          shadedStudentId: '260033',
          shadedVersionCode: null,
        ),
      );
      final resNoVer = await engine.gradeSheet(
        OmrGradingInput(
          imageBytes: pngNoVer,
          layoutSpec: spec,
          answerKey: keyA,
          answerKeysByVersion: allKeys,
        ),
      );
      expect(resNoVer.requiresReview, isTrue);
    });

    test('Flexible ExamSectionBuilder supports custom section counts, decimal marks, per-question overrides & round-trip editing', () {
      const sections = <ExamSectionDraft>[
        ExamSectionDraft(title: 'الفقرة 1', type: OmrQuestionType.trueFalse, questionCount: 8, marksPerQuestion: 0.5),
        ExamSectionDraft(title: 'الفقرة 2', type: OmrQuestionType.mcq, questionCount: 12, marksPerQuestion: 1.5),
        ExamSectionDraft(title: 'الفقرة 3', type: OmrQuestionType.mcq, questionCount: 4, marksPerQuestion: 2.0),
      ];
      var rows = ExamSectionBuilder.synchronizeRows(
        sections: sections,
        previousRows: const <ExamQuestionRowDraft>[],
      );
      expect(rows.length, 24);
      // 8 * 0.5 + 12 * 1.5 + 4 * 2.0 = 4 + 18 + 8 = 30.0
      expect(ExamSectionBuilder.computeTotalMarks(rows), 30.0);

      // Override Question #24 individually to 3.5 marks (+1.5 above section mark)
      rows[23] = rows[23].copyWith(marks: 3.5, hasCustomMark: true, correctOption: '4');
      expect(ExamSectionBuilder.computeTotalMarks(rows), 31.5);

      // Re-synchronizing after changing Section 2 marks preserves Q#24's custom mark & answer!
      final updatedSections = <ExamSectionDraft>[
        sections[0],
        sections[1].copyWith(marksPerQuestion: 1.0),
        sections[2],
      ];
      rows = ExamSectionBuilder.synchronizeRows(sections: updatedSections, previousRows: rows);
      expect(rows[23].marks, 3.5);
      expect(rows[23].correctOption, '4');
      // 8 * 0.5 + 12 * 1.0 + 3 * 2.0 + 3.5 = 4 + 12 + 6 + 3.5 = 25.5
      expect(ExamSectionBuilder.computeTotalMarks(rows), 25.5);

      // Round-trip via SheetQuestionSpec preserves every question's exact mark & type for editing
      final specs = ExamSectionBuilder.toSheetQuestionSpecs(rows);
      final rebuilt = ExamSectionBuilder.fromExistingSpecs(specs);
      expect(rebuilt.rows.length, 24);
      expect(ExamSectionBuilder.computeTotalMarks(rebuilt.rows), 25.5);
      expect(rebuilt.rows.last.marks, 3.5);
    });

    test('QuestionBankRepository isolates questions strictly by teacher and assigned subject names', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final stuRepo = DriftStudentRepository(db);
      final qRepo = DriftQuestionBankRepository(db);

      await stuRepo.upsertInstitution(id: 'inst-qb', code: 'qb', name: 'مدرسة البنك', institutionType: 'SCHOOL');
      await qRepo.upsertQuestion(
        institutionId: 'inst-qb',
        createdBy: 'teacher-math',
        subjectName: 'الرياضيات',
        questionText: 'ما ناتج 9 × 9؟',
        questionType: OmrQuestionType.mcq,
        options: const ['72', '81', '90', '99'],
        correctOption: '2',
        marks: 1.5,
      );
      await qRepo.upsertQuestion(
        institutionId: 'inst-qb',
        createdBy: 'teacher-sci',
        subjectName: 'العلوم',
        questionText: 'الماء يتكون من هيدروجين وأكسجين.',
        questionType: OmrQuestionType.trueFalse,
        options: const ['صحيح', 'خطأ'],
        correctOption: 'T',
        marks: 0.5,
      );

      // Math teacher sees ONLY their own Math questions (NOT Science teacher's questions!)
      final mathOnly = await qRepo
          .watchQuestions(
            'inst-qb',
            createdByIds: const <String>{'teacher-math'},
            allowedSubjectNames: const <String>{'الرياضيات'},
          )
          .first;
      expect(mathOnly.length, 1);
      expect(mathOnly.first.subjectName, 'الرياضيات');
      expect(mathOnly.first.marks, 1.5);

      // Admin sees all institution questions across teachers
      final allForAdmin = await qRepo.watchQuestions('inst-qb').first;
      expect(allForAdmin.length, 2);
    });

    test('authenticateLocal & provisionInitialLocalAdmin never crash on duplicate emails or duplicate school codes',
        () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final stuRepo = DriftStudentRepository(db);
      final userRepo = DriftUserManagementRepository(db);
      final authSvc = SupabaseAuthService(tokenStore: InMemorySecureTokenStore());

      // Create TWO local school workspaces with the SAME code and SAME admin email!
      final s1 = await authSvc.provisionInitialLocalAdmin(
        institutionName: 'مدرسة الأمل 1',
        institutionCode: 'school2026',
        institutionType: 'SCHOOL',
        adminFullName: 'المدير الأول',
        adminEmail: 'admin@school.edu',
        strongPin: '123456',
        studentRepo: stuRepo,
        userRepo: userRepo,
      );
      final s2 = await authSvc.provisionInitialLocalAdmin(
        institutionName: 'مدرسة الأمل 2',
        institutionCode: 'school2026',
        institutionType: 'SCHOOL',
        adminFullName: 'المدير الثاني',
        adminEmail: 'admin@school.edu',
        strongPin: '654321',
        studentRepo: stuRepo,
        userRepo: userRepo,
      );
      expect(s1.institutionId, isNot(s2.institutionId));

      // authenticateLocal works for BOTH PINs without throwing `Too many elements`!
      final matched1 = await userRepo.authenticateLocal(
        emailOrUsername: 'admin@school.edu',
        pinOrPassword: '123456',
      );
      final matched2 = await userRepo.authenticateLocal(
        emailOrUsername: 'admin@school.edu',
        pinOrPassword: '654321',
      );
      expect(matched1, isNotNull);
      expect(matched2, isNotNull);
      expect(matched1!.institutionId, s1.institutionId);
      expect(matched2!.institutionId, s2.institutionId);
    });

    testWidgets('UnifiedLoginScreen renders a clean single-form login without Offline/Cloud mode tabs',
        (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = _openWidgetTestMemoryDb();
      final secureStore = InMemorySecureTokenStore();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureTokenStoreProvider.overrideWithValue(secureStore),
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
            home: const UnifiedLoginScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(find.byType(UnifiedLoginScreen), findsOneWidget);
      expect(find.text('بدون إنترنت'), findsNothing);
      expect(find.text('دخول سحابي موحّد'), findsNothing);
      expect(find.text('إنشاء حساب مدرسة جديد'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(db.close);
    });
  });

  group('Cohesive School Overhaul — Arabic Import Encodings & Full K-12 Hierarchy', () {
    test('Decodes Windows-1256 (Arabic Excel ANSI CSV), UTF-16LE, .xlsx template, and rejects legacy .xls cleanly', () {
      // 1. Windows-1256 Arabic CSV ("240918,أحمد محمد,السابع\r\n") — zero garbled symbols!
      final cp1256Bytes = Uint8List.fromList(<int>[
        // Header: "ID,Name,Class\r\n"
        0x49, 0x44, 0x2C, 0x4E, 0x61, 0x6D, 0x65, 0x2C, 0x43, 0x6C, 0x61, 0x73, 0x73, 0x0D, 0x0A,
        // Row: "240918.0," + "أحمد محمد" + "," + "السابع"
        0x32, 0x34, 0x30, 0x39, 0x31, 0x38, 0x2E, 0x30, 0x2C,
        0xC3, 0xCD, 0xE3, 0xCF, 0x20, 0xE3, 0xCD, 0xE3, 0xCF, 0x2C,
        0xC7, 0xE1, 0xD3, 0xC7, 0xC8, 0xDA, 0x0D, 0x0A,
      ]);
      final parsedCp1256 = OfflineXlsxGradebookExporter.parseStudentsFile(cp1256Bytes);
      expect(parsedCp1256.length, 1);
      expect(parsedCp1256.first.academicNumber, '240918'); // .0 stripped automatically!
      expect(parsedCp1256.first.fullName, 'أحمد محمد');
      expect(parsedCp1256.first.classSection, 'السابع');

      // 2. UTF-16LE BOM (Microsoft Excel "Unicode Text" tab-separated) with reversed header order
      const utf16Text = 'اسم الطالب\tالرقم الأكاديمي\tالصف\r\nسالم المنصور\t240920\tالثامن - أ\r\n';
      final utf16Bytes = <int>[0xFF, 0xFE];
      for (final cu in utf16Text.codeUnits) {
        utf16Bytes.add(cu & 0xFF);
        utf16Bytes.add((cu >> 8) & 0xFF);
      }
      final parsedUtf16 = OfflineXlsxGradebookExporter.parseStudentsFile(Uint8List.fromList(utf16Bytes));
      expect(parsedUtf16.length, 1);
      expect(parsedUtf16.first.academicNumber, '240920');
      expect(parsedUtf16.first.fullName, 'سالم المنصور');
      expect(parsedUtf16.first.classSection, 'الثامن - أ');

      // 3. Genuine .xlsx Student Template round-trip
      final xlsxBytes = OfflineXlsxGradebookExporter.exportStudentsTemplateXlsx();
      final parsedXlsx = OfflineXlsxGradebookExporter.parseStudentsFile(xlsxBytes);
      expect(parsedXlsx.length, 2);
      expect(parsedXlsx.first.academicNumber, '240918');
      expect(parsedXlsx.first.fullName, 'أحمد محمد الصالح');

      // 4. Legacy binary .xls (OLE2 magic D0 CF 11 E0) throws clean Arabic FormatException instead of garbled rows
      final fakeLegacyXls = Uint8List.fromList(<int>[0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0x00, 0x00]);
      expect(
        () => OfflineXlsxGradebookExporter.parseStudentsFile(fakeLegacyXls),
        throwsA(isA<FormatException>()),
      );
    });

    test('Full K-12 quick template builds 3 distinct stages (Primary 1-6, Prep 7-9, Secondary 10-12), linked subjects & outbox entries', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final stuRepo = DriftStudentRepository(db);
      final instRepo = DriftInstitutionalRepository(db);
      final s2Repo = DriftStage2IntegrationRepository(db);
      await stuRepo.upsertInstitution(id: 'inst-k12', code: 'k12', name: 'مدرسة النخبة الشاملة', institutionType: 'SCHOOL');

      final res = await s2Repo.seedQuickSchoolTemplate(
        institutionId: 'inst-k12',
        templateType: 'full_k12',
        academicYearName: '2026-2027',
      );

      final units = await instRepo.watchAcademicUnits('inst-k12').first;
      final subjects = await instRepo.watchSubjects('inst-k12').first;
      final stages = units.where((u) => u.unitLevel == 'stage').toList();
      final grades = units.where((u) => u.unitLevel == 'class').toList();
      final sections = units.where((u) => u.unitLevel == 'section').toList();

      expect(stages.length, 3);
      expect(stages.map((e) => e.name), containsAll(<String>['المرحلة الابتدائية', 'المرحلة الإعدادية', 'المرحلة الثانوية']));
      expect(grades.length, 12); // 6 primary + 3 prep + 3 secondary
      expect(sections.length, 24); // 2 sections per grade
      expect(res.unitsCreated, 39);
      expect(subjects.length, 19); // 6 primary + 6 prep + 7 secondary stage-linked subjects
      expect(subjects.every((sb) => sb.stageUnitId != null), isTrue);

      // Verify outbox enqueueing for academic_units & terms
      final outbox = await db.select(db.syncOutboxEntries).get();
      expect(outbox.any((o) => o.entityType == 'academic_units'), isTrue);
      expect(outbox.any((o) => o.entityType == 'terms'), isTrue);

      await db.close();
    });
  });

  group('SEAS Design System v2.0 — Independent Android Mobile vs Windows Desktop Shells', () {
    Widget wrapShellTest(AppDatabase db, InMemorySecureTokenStore store, Widget home, {bool isDesktop = false}) {
      return ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureTokenStoreProvider.overrideWithValue(store),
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
          theme: SeasTheme.light(isDesktop: isDesktop, locale: const Locale('ar')),
          home: home,
        ),
      );
    }

    testWidgets('Owner on Mobile renders independent Executive Monitoring Shell (OwnerMobileExecutiveShell)', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final db = _openWidgetTestMemoryDb();
      final store = InMemorySecureTokenStore();
      final ownerSession = AuthSession(
        userId: 'owner-mob-1',
        institutionId: 'inst-mob-1',
        institutionCode: 'mob1',
        institutionName: 'مدارس التميز الحديثة',
        institutionType: 'SCHOOL',
        fullName: 'صاحب المدرسة',
        email: 'owner@school.edu',
        role: AppRole.institutionOwner.wireValue,
        permissions: UserPermissions.fullAdmin,
        isOfflineMode: true,
      );

      await tester.pumpWidget(wrapShellTest(db, store, SeasAppShell(session: ownerSession)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(find.byType(OwnerMobileExecutiveShell), findsOneWidget);
      expect(find.text('لوحة المتابعة التنفيذية'), findsOneWidget);
      expect(find.text('النبض'), findsOneWidget);
      expect(find.text('التقارير'), findsOneWidget);
      // Heavy desktop setup modules MUST NOT clutter the owner's mobile shell
      expect(find.text('الهيكل التعليمي'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(db.close);
    });

    testWidgets('Teacher on Mobile renders independent Classroom Companion (TeacherMobileCompanionShell)', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final db = _openWidgetTestMemoryDb();
      final store = InMemorySecureTokenStore();
      final teacherSession = AuthSession(
        userId: 'teach-mob-1',
        institutionId: 'inst-mob-1',
        institutionCode: 'mob1',
        institutionName: 'مدارس التميز الحديثة',
        institutionType: 'SCHOOL',
        fullName: 'أ. خالد',
        email: 'khaled@school.edu',
        role: AppRole.teacher.wireValue,
        permissions: UserPermissions.defaultsForRole(AppRole.teacher),
        isOfflineMode: true,
      );

      await tester.pumpWidget(wrapShellTest(db, store, SeasAppShell(session: teacherSession)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(find.byType(TeacherMobileCompanionShell), findsOneWidget);
      expect(find.text('رفيق المعلم الذكي'), findsOneWidget);
      expect(find.text('يومي'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(db.close);
    });

    testWidgets('Owner on Windows Desktop renders full Executive Dark-Sidebar Workstation', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final db = _openWidgetTestMemoryDb();
      final store = InMemorySecureTokenStore();
      final ownerSession = AuthSession(
        userId: 'owner-desk-1',
        institutionId: 'inst-desk-1',
        institutionCode: 'desk1',
        institutionName: 'مدارس التميز الحديثة',
        institutionType: 'SCHOOL',
        fullName: 'صاحب المدرسة',
        email: 'owner@school.edu',
        role: AppRole.institutionOwner.wireValue,
        permissions: UserPermissions.fullAdmin,
        isOfflineMode: true,
      );

      await tester.pumpWidget(
        wrapShellTest(db, store, SeasAppShell(session: ownerSession), isDesktop: true),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(find.byType(OwnerMobileExecutiveShell), findsNothing);
      expect(find.text('SEAS OMR'), findsOneWidget);
      expect(find.text('الاختبارات وبنك الأسئلة'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(db.close);
    });
  });
}
