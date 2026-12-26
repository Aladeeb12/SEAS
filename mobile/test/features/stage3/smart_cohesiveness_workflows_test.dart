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
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/database/database_providers.dart';
import 'package:seas_mobile/src/database/repository_providers.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_institutional_repository.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_student_repository.dart';
import 'package:seas_mobile/src/features/pilot_ops/data/repositories/drift_pilot_operations_repository.dart';
import 'package:seas_mobile/src/features/pilot_ops/presentation/screens/homework_screen.dart';
import 'package:seas_mobile/src/features/reports/data/exporters/offline_xlsx_gradebook_exporter.dart';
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
      expect(quick.subjectsCreated, 6);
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
}
