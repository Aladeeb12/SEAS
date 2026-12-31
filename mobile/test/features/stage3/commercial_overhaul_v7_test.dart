import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_institutional_repository.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_student_repository.dart';
import 'package:seas_mobile/src/features/academic/domain/entities/institutional_entities.dart';
import 'package:seas_mobile/src/features/admin/data/services/tenant_backup_service.dart';
import 'package:seas_mobile/src/features/auth/data/repositories/drift_user_management_repository.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/rbac_permissions.dart';
import 'package:seas_mobile/src/features/exams/data/repositories/drift_exam_repository.dart';
import 'package:seas_mobile/src/features/reports/data/exporters/offline_school_reports_pdf_exporter.dart';
import 'package:seas_mobile/src/features/reports/data/exporters/offline_xlsx_gradebook_exporter.dart';
import 'package:seas_mobile/src/features/sheet_generator/data/services/offline_pdf_sheet_generator.dart';
import 'package:seas_mobile/src/features/sheet_generator/data/services/offline_question_paper_pdf_generator.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';
import 'package:seas_mobile/src/features/stage2_integration/data/repositories/drift_stage2_integration_repository.dart';

AppDatabase _openMemoryDb() {
  return AppDatabase.forTesting(
    DatabaseConnection(
      NativeDatabase.memory(),
      closeStreamsSynchronously: true,
    ),
  );
}

Future<EmbeddedArabicFonts> _loadRepoArabicFonts() async {
  final reg = await File('assets/fonts/IBMPlexSansArabic-Regular.ttf').readAsBytes();
  final bold = await File('assets/fonts/IBMPlexSansArabic-Bold.ttf').readAsBytes();
  return EmbeddedArabicFonts(
    regularTtf: reg,
    boldTtf: bold,
  );
}

void main() {
  group('Commercial Overhaul v7 — Canonical Ordering, Multi-Grade Subjects & Homeroom Isolation', () {
    test('AcademicUnitSorter orders Stages, Grades 1..12, and Sections أ..ج canonically regardless of insertion order', () async {
      final db = _openMemoryDb();
      addTearDown(db.close);
      final instRepo = DriftInstitutionalRepository(db);
      final stuRepo = DriftStudentRepository(db);

      await stuRepo.upsertInstitution(id: 'inst-sort', code: 'srt', name: 'مدرسة الترتيب', enqueueOutbox: false);
      final stgSec = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-sort',
        name: 'المرحلة الثانوية',
        unitLevel: 'stage',
      );
      final stgPri = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-sort',
        name: 'المرحلة الابتدائية',
        unitLevel: 'stage',
      );

      // Insert out of order: Grade 10, Grade 3, Grade 1, Grade 2
      final g10 = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-sort',
        parentId: stgSec.id,
        name: 'الصف الأول الثانوي',
        unitLevel: 'class',
      );
      final g3 = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-sort',
        parentId: stgPri.id,
        name: 'الصف الثالث الابتدائي',
        unitLevel: 'class',
      );
      final g1 = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-sort',
        parentId: stgPri.id,
        name: 'الصف الأول الابتدائي',
        unitLevel: 'class',
      );
      final g2 = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-sort',
        parentId: stgPri.id,
        name: 'الصف الثاني الابتدائي',
        unitLevel: 'class',
      );

      // Insert sections out of order: ب then أ
      final sec1B = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-sort',
        parentId: g1.id,
        name: 'الصف الأول الابتدائي - شعبة ب',
        unitLevel: 'section',
      );
      final sec1A = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-sort',
        parentId: g1.id,
        name: 'الصف الأول الابتدائي - شعبة أ',
        unitLevel: 'section',
      );

      final ordered = await instRepo.watchAcademicUnits('inst-sort').first;
      final orderedClasses = ordered.where((u) => u.unitLevel == 'class').map((u) => u.id).toList();
      expect(orderedClasses, <String>[g1.id, g2.id, g3.id, g10.id]);

      final orderedSecs = ordered.where((u) => u.unitLevel == 'section').map((u) => u.id).toList();
      expect(orderedSecs, <String>[sec1A.id, sec1B.id]);

      // Multi-grade subject links strictly to selected grades (g1, g2) and NOT g3!
      final multiSubj = await instRepo.upsertSubject(
        institutionId: 'inst-sort',
        stageUnitId: '${g1.id},${g2.id}',
        code: 'READ-12',
        name: 'القراءة المبكرة',
      );
      final forG1 = AcademicUnitSorter.subjectsForUnit(
        unitId: sec1A.id,
        allSubjects: <SubjectEntity>[multiSubj],
        allUnits: ordered,
      );
      final forG3 = AcademicUnitSorter.subjectsForUnit(
        unitId: g3.id,
        allSubjects: <SubjectEntity>[multiSubj],
        allUnits: ordered,
      );
      expect(forG1.map((s) => s.id), contains(multiSubj.id));
      expect(forG3, isEmpty);

      // Homeroom assignment on parent Grade 1 covers sec1A & sec1B, NEVER Grade 2 or Grade 3!
      final expanded = AcademicUnitSorter.expandAssignedUnitIds(
        directUnitIds: <String>{g1.id},
        allUnits: ordered,
      );
      expect(expanded, containsAll(<String>[g1.id, sec1A.id, sec1B.id]));
      expect(expanded.contains(g2.id), isFalse);
      expect(expanded.contains(g3.id), isFalse);
    });
  });

  group('Commercial Overhaul v7 — Manual & Coursework Gradebook + Official School PDF/Excel Reports', () {
    test('persists customizable GradingScheme, batch StudentSubjectGrades, Excel round-trip, and generates official RTL PDFs', () async {
      final db = _openMemoryDb();
      addTearDown(db.close);
      final stuRepo = DriftStudentRepository(db);
      final instRepo = DriftInstitutionalRepository(db);
      final s2Repo = DriftStage2IntegrationRepository(db);

      await stuRepo.upsertInstitution(id: 'inst-gb', code: 'gb1', name: 'مدارس التميز', enqueueOutbox: false);
      final yr = await instRepo.upsertAcademicYear(
        institutionId: 'inst-gb',
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final cls = await instRepo.upsertAcademicUnit(
        institutionId: 'inst-gb',
        academicYearId: yr.id,
        name: 'الصف الخامس - شعبة أ',
        unitLevel: 'section',
      );
      final math = await instRepo.upsertSubject(
        institutionId: 'inst-gb',
        stageUnitId: cls.id,
        code: 'MTH5',
        name: 'الرياضيات',
      );
      final st1 = await stuRepo.upsertStudent(
        institutionId: 'inst-gb',
        academicUnitId: cls.id,
        academicNumber: '260501',
        fullName: 'سالم محمد العولقي',
        classSection: cls.name,
      );

      final scheme = await s2Repo.upsertGradingScheme(
        institutionId: 'inst-gb',
        academicYearId: yr.id,
        name: 'لائحة التقييم المدرسية',
        homeworkLabel: 'واجبات',
        homeworkMax: 20,
        courseworkLabel: 'أعمال الشهر',
        courseworkMax: 30,
        examLabel: 'اختبار الفصل',
        examMax: 50,
        passPercentage: 50,
      );
      expect(scheme.maxTotalScore, 100);

      final savedCount = await s2Repo.saveStudentSubjectGradesBatch(
        institutionId: 'inst-gb',
        academicYearId: yr.id,
        academicUnitId: cls.id,
        subjectId: math.id,
        scheme: scheme,
        entries: <({
          String studentId,
          double homeworkScore,
          double courseworkScore,
          double examScore,
          String examSource,
          String? linkedExamId,
          String? notes,
        })>[
          (
            studentId: st1.id,
            homeworkScore: 18,
            courseworkScore: 27,
            examScore: 44,
            examSource: 'manual',
            linkedExamId: null,
            notes: 'ممتاز',
          ),
        ],
      );
      expect(savedCount, 1);

      final grades = await s2Repo
          .watchStudentSubjectGrades('inst-gb', academicYearId: yr.id, academicUnitId: cls.id)
          .first;
      expect(grades.length, 1);
      expect(grades.single.totalScore, 89);

      // Excel template export & parse round-trip
      final templateBytes = OfflineXlsxGradebookExporter.exportManualGradebookTemplateXlsx(
        subjectName: 'الرياضيات',
        homeworkLabel: scheme.homeworkLabel,
        homeworkMax: scheme.homeworkMax,
        courseworkLabel: scheme.courseworkLabel,
        courseworkMax: scheme.courseworkMax,
        examLabel: scheme.examLabel,
        examMax: scheme.examMax,
        students: <({String academicNumber, String fullName, double hw, double cw, double ex, String? notes})>[
          (academicNumber: '260501', fullName: st1.fullName, hw: 19, cw: 28, ex: 46, notes: 'ممتاز'),
        ],
      );
      final parsedRows = OfflineXlsxGradebookExporter.parseManualGradesFile(templateBytes);
      expect(parsedRows.length, 1);
      expect(parsedRows.single.academicNumber, '260501');
      expect(parsedRows.single.homeworkScore, 19);
      expect(parsedRows.single.courseworkScore, 28);
      expect(parsedRows.single.examScore, 46);

      // Official RTL PDF Report Card generation in Isolate
      final pdfExporter = OfflineSchoolReportsPdfExporter(fontLoader: _loadRepoArabicFonts);
      final reportCardPdf = await pdfExporter.exportStudentReportCardsPdf(
        institutionName: 'مدارس التميز',
        academicYearName: yr.name,
        termLabel: 'الفصل الأول',
        homeworkColumnLabel: scheme.homeworkLabel,
        courseworkColumnLabel: scheme.courseworkLabel,
        examColumnLabel: scheme.examLabel,
        cards: <StudentReportCardPayload>[
          StudentReportCardPayload(
            studentName: st1.fullName,
            academicNumber: st1.academicNumber,
            className: cls.name,
            subjects: const <ReportCardSubjectLine>[
              ReportCardSubjectLine(
                subjectName: 'الرياضيات',
                homeworkScore: 18,
                homeworkMax: 20,
                courseworkScore: 27,
                courseworkMax: 30,
                examScore: 44,
                examMax: 50,
                totalScore: 89,
                maxTotalScore: 100,
              ),
            ],
          ),
        ],
      );
      expect(reportCardPdf.length, greaterThan(1500));
      expect(String.fromCharCodes(reportCardPdf.sublist(0, 4)), '%PDF');
    });
  });

  group('Commercial Overhaul v7 — Full Exam Questions, Non-Duplicating Version Snapshots & Cross-School Backup Import', () {
    test('persists Question Text & Options inside Exam v2, prevents duplicate Form A snapshots on re-lock, and prints matched Question Paper PDF', () async {
      final db = _openMemoryDb();
      addTearDown(db.close);
      final stuRepo = DriftStudentRepository(db);
      final examRepo = DriftExamRepository(db);
      final s2Repo = DriftStage2IntegrationRepository(db);

      await stuRepo.upsertInstitution(id: 'inst-ex', code: 'ex1', name: 'مدرسة الاختبارات', enqueueOutbox: false);
      final exam = await examRepo.upsertExam(
        institutionId: 'inst-ex',
        title: 'اختبار العلوم الشامل',
        subjectName: 'العلوم',
        examDateIso: '2026-12-30',
        status: 'submitted_to_school',
        answerKeysByVersion: const <String, List<SheetQuestionSpec>>{
          'A': <SheetQuestionSpec>[
            SheetQuestionSpec(
              questionNumber: 1,
              type: OmrQuestionType.mcq,
              correctOption: '2',
              marks: 3,
              questionText: 'ما الكوكب الأحمر في المجموعة الشمسية؟',
              options: <String>['الزهرة', 'المريخ', 'المشتري', 'عطارد'],
              sourceQuestionId: 'q-mars-1',
            ),
            SheetQuestionSpec(
              questionNumber: 2,
              type: OmrQuestionType.trueFalse,
              correctOption: 'T',
              marks: 2,
              questionText: 'يدور القمر حول كوكب الأرض.',
              options: <String>['صحيح', 'خطأ'],
              sourceQuestionId: 'q-moon-2',
            ),
          ],
        },
      );

      final reloaded = await examRepo.getExamById(exam.id);
      expect(reloaded, isNotNull);
      expect(reloaded!.status, 'submitted_to_school');
      expect(reloaded.answerKeyForVersion('A').first.questionText, contains('الكوكب الأحمر'));
      expect(reloaded.answerKeyForVersion('A').first.options, contains('المريخ'));

      final srcMaps = <Map<String, dynamic>>[
        for (final q in reloaded.answerKeyForVersion('A'))
          <String, dynamic>{
            'source_question_id': q.sourceQuestionId,
            'question_number': q.questionNumber,
            'canonical_question_number': q.questionNumber,
            'question_type': q.type.wireValue,
            'question_text': q.questionText,
            'options': q.options,
            'correct_answer': q.correctOption,
            'max_marks': q.marks,
          },
      ];

      // Lock A & B twice (simulating re-edit/re-lock) -> MUST NOT create duplicate Form A/B rows!
      await s2Repo.generateMultipleLockedExamVersions(
        institutionId: 'inst-ex',
        examId: exam.id,
        sourceQuestions: srcMaps,
        versionCount: 2,
        actorUserId: 'admin-1',
      );
      await s2Repo.generateMultipleLockedExamVersions(
        institutionId: 'inst-ex',
        examId: exam.id,
        sourceQuestions: srcMaps,
        versionCount: 2,
        actorUserId: 'admin-1',
      );

      final snaps = await s2Repo.watchExamVersionSnapshots('inst-ex', examId: exam.id).first;
      expect(snaps.length, 2);
      expect(snaps.map((s) => s.versionCode).toList(), <String>['A', 'B']);
      expect(snaps.first.toSheetQuestionSpecs().first.questionText, isNotEmpty);

      // Generate Matched Printable Question Paper PDF for Forms A & B
      final qpGen = OfflineQuestionPaperPdfGenerator(fontLoader: _loadRepoArabicFonts);
      final qpBytes = await qpGen.generateQuestionPapersPdf(
        institutionName: 'مدرسة الاختبارات',
        examTitle: reloaded.title,
        subjectName: reloaded.subjectName,
        examDateIso: reloaded.examDateIso,
        papers: <QuestionPaperPrintEntry>[
          for (final sn in snaps)
            QuestionPaperPrintEntry(
              versionCode: sn.versionCode,
              questions: sn.toSheetQuestionSpecs(),
              className: 'الصف الثامن',
            ),
        ],
      );
      expect(qpBytes.length, greaterThan(1500));
      expect(String.fromCharCodes(qpBytes.sublist(0, 4)), '%PDF');
    });

    test('Cross-institution backup import (remapToExpectedInstitution) remaps all FKs & multi-grade stageUnitId while preserving current Owner login', () async {
      final db = _openMemoryDb();
      addTearDown(db.close);
      final stuRepo = DriftStudentRepository(db);
      final instRepo = DriftInstitutionalRepository(db);
      final userRepo = DriftUserManagementRepository(db);
      final backupSvc = TenantBackupService(db);

      // Source school (e.g. Demo Template School)
      await stuRepo.upsertInstitution(id: 'inst-src', code: 'demo', name: 'مدرسة القالب', enqueueOutbox: false);
      final g1 = await instRepo.upsertAcademicUnit(institutionId: 'inst-src', name: 'الصف الأول الابتدائي', unitLevel: 'class');
      final g2 = await instRepo.upsertAcademicUnit(institutionId: 'inst-src', name: 'الصف الثاني الابتدائي', unitLevel: 'class');
      await instRepo.upsertSubject(
        institutionId: 'inst-src',
        stageUnitId: '${g1.id},${g2.id}',
        code: 'ARA-12',
        name: 'اللغة العربية',
      );
      await stuRepo.upsertStudent(
        institutionId: 'inst-src',
        academicUnitId: g1.id,
        academicNumber: '260101',
        fullName: 'طالب النموذج التجريبي',
      );

      final demoArchive = await backupSvc.exportEncryptedBackup(
        institutionId: 'inst-src',
        passphrase: 'SeasDemo2026!',
      );

      // Target school owned by the user (`inst-target`)
      await stuRepo.upsertInstitution(id: 'inst-target', code: 'myschool', name: 'مدرستي الخاصة', enqueueOutbox: false);
      final myOwner = await userRepo.upsertUser(
        institutionId: 'inst-target',
        fullName: 'مدير مدرستي',
        emailOrUsername: 'myowner@school.ye',
        role: AppRole.institutionOwner,
        permissions: UserPermissions.fullAdmin,
        newLocalPin: '998877',
      );

      final importRes = await backupSvc.restoreEncryptedBackup(
        archiveBytes: demoArchive.encryptedBytes,
        passphrase: 'SeasDemo2026!',
        expectedInstitutionId: 'inst-target',
        actorUserId: myOwner.id,
        remapToExpectedInstitution: true,
      );
      expect(importRes.restoredRowsCount, greaterThanOrEqualTo(4));

      // Verify imported students & multi-grade subjects now belong cleanly to `inst-target` with remapped unit IDs!
      final targetUnits = await instRepo.watchAcademicUnits('inst-target').first;
      expect(targetUnits.length, 2);
      final targetSubjs = await instRepo.watchSubjects('inst-target').first;
      expect(targetSubjs.single.linkedUnitIds.toSet(), targetUnits.map((u) => u.id).toSet());

      final targetStudents = await stuRepo.watchStudents('inst-target').first;
      expect(targetStudents.length, 1);
      expect(targetUnits.map((u) => u.id), contains(targetStudents.single.academicUnitId));

      // Verify active Owner account was preserved and can still authenticate!
      final stillAuth = await userRepo.authenticateLocal(
        emailOrUsername: 'myowner@school.ye',
        pinOrPassword: '998877',
      );
      expect(stillAuth, isNotNull);
      expect(stillAuth!.institutionId, 'inst-target');
    });
  });
}
