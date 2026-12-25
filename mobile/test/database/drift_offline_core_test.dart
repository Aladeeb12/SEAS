import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/database/tables/core_tables.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_student_repository.dart';
import 'package:seas_mobile/src/features/academic/domain/entities/student_entity.dart';
import 'package:seas_mobile/src/features/exams/data/repositories/drift_exam_repository.dart';
import 'package:seas_mobile/src/features/omr_grading/data/engine/pure_dart_isolate_omr_engine.dart';
import 'package:seas_mobile/src/features/omr_grading/data/engine/synthetic_sheet_renderer.dart';
import 'package:seas_mobile/src/features/omr_grading/data/repositories/drift_submission_repository.dart';
import 'package:seas_mobile/src/features/omr_grading/domain/entities/omr_grading_models.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';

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

  group('Drift Offline-First Core & Sync Outbox', () {
    test('creates institution, students, and exams offline with UUIDs and coalesced outbox', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'alamal',
        name: 'ثانوية الأمل النموذجية',
      );
      expect(inst.id.length, 36); // UUID v4
      expect(inst.syncStatus, SyncStateValues.pending);

      final s1 = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: '240918',
        fullName: 'أحمد العتيبي',
        classSection: '3-أ',
      );

      // Second edit to the same academicNumber preserves UUID and coalesces sync_outbox
      final s1Updated = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: '240918',
        fullName: 'أحمد محمد العتيبي',
        classSection: '3-أ',
      );

      expect(s1Updated.id, s1.id);
      final found = await studentRepo.findByAcademicNumber(
        institutionId: inst.id,
        academicNumber: '240918',
      );
      expect(found?.fullName, 'أحمد محمد العتيبي');

      // Outbox should have exactly 2 coalesced entries: 1 institution + 1 student
      final outboxCount = await db.watchPendingOutboxCount().first;
      expect(outboxCount, 2);
    });

    test('imports student batches atomically and rejects duplicate input before writing', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'batch_import_test',
        name: 'مدرسة استيراد الدفعات',
      );

      final saved = await studentRepo.upsertStudentsBatch(
        institutionId: inst.id,
        students: const [
          StudentImportDraft(
            academicNumber: '30001',
            fullName: 'أحمد علي',
            seatingNumber: '301',
            classSection: 'الثالث الثانوي - أ',
            guardianPhone: '777123456',
          ),
          StudentImportDraft(
            academicNumber: '30002',
            fullName: 'سارة محمد',
            seatingNumber: '302',
            classSection: 'الثالث الثانوي - أ',
          ),
        ],
      );

      expect(saved, hasLength(2));
      expect((await studentRepo.watchStudents(inst.id).first), hasLength(2));
      expect((await db.select(db.syncOutboxEntries).get()), hasLength(3));

      await expectLater(
        studentRepo.upsertStudentsBatch(
          institutionId: inst.id,
          students: const [
            StudentImportDraft(academicNumber: '30003', fullName: 'طالب جديد'),
            StudentImportDraft(academicNumber: '30003', fullName: 'طالب مكرر'),
          ],
        ),
        throwsA(isA<FormatException>()),
      );

      // Failed preflight creates neither a partial student nor an outbox mutation.
      expect((await studentRepo.watchStudents(inst.id).first), hasLength(2));
      expect((await db.select(db.syncOutboxEntries).get()), hasLength(3));
    });

    test('soft-delete hides student from active stream and enqueues DELETE tombstone', () async {
      final inst = await studentRepo.upsertInstitution(code: 'noor', name: 'معهد النور');
      final student = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: '100100',
        fullName: 'خالد سعيد',
      );

      expect((await studentRepo.watchStudents(inst.id).first).length, 1);

      await studentRepo.softDeleteStudent(student.id);

      expect((await studentRepo.watchStudents(inst.id).first).isEmpty, isTrue);
      final outboxRows = await db.select(db.syncOutboxEntries).get();
      final deleteEntry = outboxRows.firstWhere((r) => r.entityId == student.id);
      expect(deleteEntry.operation, 'DELETE');
      expect(deleteEntry.payloadJson.contains('"deleted_at":null'), isFalse);
    });

    test('end-to-end offline OMR grading -> Drift persistence -> media queue -> manual override', () async {
      final inst = await studentRepo.upsertInstitution(code: 'seas_test', name: 'مدرسة الاختبار');
      final student = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: '240918',
        fullName: 'عمر خالد',
      );

      final key = List.generate(
        20,
        (i) => SheetQuestionSpec(
          questionNumber: i + 1,
          type: i < 4 ? OmrQuestionType.trueFalse : OmrQuestionType.mcq,
          correctOption: i < 4 ? (i.isEven ? 'T' : 'F') : '${(i % 4) + 1}',
          marks: 2.0,
        ),
      );

      final exam = await examRepo.upsertExam(
        institutionId: inst.id,
        title: 'اختبار الفيزياء',
        subjectName: 'الفيزياء',
        examDateIso: '2026-12-15',
        answerKeysByVersion: {'A': key},
        defaultIdentityMode: SheetIdentityMode.studentIdBubbleGrid,
      );
      expect(exam.totalMarks, 40.0);

      // Synthesize a sheet where Q1..Q19 are correct and Q20 is DOUBLE_MARK
      final spec = OmrSheetLayoutSpec.forQuestionCount(
        20,
        identityMode: SheetIdentityMode.studentIdBubbleGrid,
      );
      final marks = <int, List<String>>{
        for (final q in key) q.questionNumber: [q.correctOption],
      };
      marks[20] = const ['1', '3']; // DOUBLE_MARK anomaly

      final png = await SyntheticSheetRenderer.renderPngAsync(
        SyntheticSheetOptions(
          layoutSpec: spec,
          questions: key,
          markedAnswers: marks,
          shadedStudentId: '240918',
          shadedVersionCode: 'A',
          applyPerspectiveSkew: true,
        ),
      );

      const engine = PureDartIsolateOmrEngine();
      final graded = await engine.gradeSheet(
        OmrGradingInput(imageBytes: png, layoutSpec: spec, answerKey: key),
      );
      expect(graded.doubleMarkCount, 1);
      expect(graded.totalScore, 38.0);

      // Persist offline in Drift
      final saved = await submissionRepo.saveGradingResult(
        institutionId: inst.id,
        examId: exam.id,
        studentId: student.id,
        gradingResult: graded,
        localSheetImagePath: '/tmp/audit_240918.jpg',
        devicePlatform: 'windows',
      );
      expect(saved.finalScore, 38.0);
      expect(saved.requiresReview, isTrue);
      expect(saved.remoteSheetImagePath, '${inst.id}/${exam.id}/${saved.id}.jpg');

      // Verify decoupled media upload queue entry created
      final mediaRows = await db.select(db.mediaUploadQueue).get();
      expect(mediaRows.length, 1);
      expect(mediaRows.first.submissionId, saved.id);
      expect(mediaRows.first.uploadStatus, 'pending');

      // Apply teacher manual override on Q20 to the correct answer (worth 2.0 marks)
      final overridden = await submissionRepo.applyManualOverride(
        submissionId: saved.id,
        questionNumber: 20,
        newOption: key[19].correctOption,
      );
      expect(overridden.finalScore, 40.0);
      expect(overridden.correctCount, 20);
      expect(overridden.doubleMarkCount, 0);
      expect(overridden.requiresReview, isFalse);
      expect(overridden.isManualOverride, isTrue);

      // A later re-scan of the same student/exam must preserve the teacher's explicit Q20 correction.
      final rescanned = await submissionRepo.saveGradingResult(
        institutionId: inst.id,
        examId: exam.id,
        studentId: student.id,
        gradingResult: graded,
        localSheetImagePath: '/tmp/audit_240918_rescan.jpg',
        devicePlatform: 'windows',
      );
      expect(rescanned.id, saved.id);
      expect(rescanned.finalScore, 40.0);
      expect(rescanned.correctCount, 20);
      expect(rescanned.doubleMarkCount, 0);
      expect(rescanned.requiresReview, isFalse);
      expect(rescanned.isManualOverride, isTrue);
      expect(
        rescanned.questionGrades.singleWhere((g) => g.questionNumber == 20).flag,
        OmrAnswerFlag.manualOverride,
      );
    });

    test('persists and advances UTC incremental sync cursors cleanly', () async {
      final initial = await db.getSyncCursor('submissions');
      expect(initial.millisecondsSinceEpoch, 0);

      final watermark = DateTime.utc(2026, 12, 15, 20, 30, 0);
      await db.setSyncCursor('submissions', watermark);
      final readBack = await db.getSyncCursor('submissions');
      expect(readBack.toUtc(), watermark);
    });
  });
}
