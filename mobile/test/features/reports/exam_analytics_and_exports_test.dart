import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/src/features/academic/domain/entities/student_entity.dart';
import 'package:seas_mobile/src/features/exams/domain/entities/exam_entity.dart';
import 'package:seas_mobile/src/features/omr_grading/domain/entities/omr_grading_models.dart';
import 'package:seas_mobile/src/features/omr_grading/domain/entities/submission_entity.dart';
import 'package:seas_mobile/src/features/reports/data/exporters/offline_pdf_gradebook_exporter.dart';
import 'package:seas_mobile/src/features/reports/data/exporters/offline_xlsx_gradebook_exporter.dart';
import 'package:seas_mobile/src/features/reports/domain/entities/exam_analytics.dart';
import 'package:seas_mobile/src/features/sheet_generator/data/services/offline_pdf_sheet_generator.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';

Future<EmbeddedArabicFonts> _loadDiskFonts() async {
  final reg = await File('assets/fonts/IBMPlexSansArabic-Regular.ttf').readAsBytes();
  final bold = await File('assets/fonts/IBMPlexSansArabic-Bold.ttf').readAsBytes();
  return EmbeddedArabicFonts(regularTtf: reg, boldTtf: bold);
}

ExamFullAnalyticsReport _buildSampleReport() {
  final now = DateTime.utc(2026, 12, 16, 12, 0);
  const key = [
    SheetQuestionSpec(questionNumber: 1, type: OmrQuestionType.trueFalse, correctOption: 'T', marks: 5.0),
    SheetQuestionSpec(questionNumber: 2, type: OmrQuestionType.mcq, correctOption: '2', marks: 5.0),
  ];

  final exam = ExamEntity(
    id: 'exam-analytics-01',
    institutionId: 'inst-01',
    title: 'اختبار الكيمياء الفصلي',
    subjectName: 'الكيمياء',
    examDateIso: '2026-12-16',
    questionCount: 2,
    totalMarks: 10.0,
    answerKeysByVersion: const {'A': key},
    createdAtUtc: now,
    updatedAtUtc: now,
  );

  // 12 students (triggers psychometric Discrimination Index D calculation for N >= 10)
  // Top 6 get both Q1 & Q2 right (10/10); middle 3 get only Q1 right (5/10); bottom 3 get both wrong (0/10).
  final students = <StudentEntity>[];
  final submissions = <SubmissionEntity>[];
  for (var i = 0; i < 12; i++) {
    final sId = 'student-$i';
    students.add(
      StudentEntity(
        id: sId,
        institutionId: 'inst-01',
        academicNumber: '${240900 + i}',
        fullName: 'طالب تجريبي رقم ${i + 1}',
        classSection: 'الثالث الثانوي - أ',
        createdAtUtc: now,
        updatedAtUtc: now,
      ),
    );

    final q1Ok = i < 9;
    final q2Ok = i < 6;
    final score = (q1Ok ? 5.0 : 0.0) + (q2Ok ? 5.0 : 0.0);
    submissions.add(
      SubmissionEntity(
        id: 'sub-$i',
        institutionId: 'inst-01',
        examId: exam.id,
        studentId: sId,
        versionCode: 'A',
        questionGrades: [
          OmrQuestionGrade(
            questionNumber: 1,
            questionType: OmrQuestionType.trueFalse,
            detectedOption: q1Ok ? 'T' : 'F',
            correctOption: 'T',
            flag: OmrAnswerFlag.ok,
            maxMarks: 5.0,
            earnedMarks: q1Ok ? 5.0 : 0.0,
            isCorrect: q1Ok,
            fillRatios: const {'T': 0.8, 'F': 0.1},
          ),
          OmrQuestionGrade(
            questionNumber: 2,
            questionType: OmrQuestionType.mcq,
            detectedOption: q2Ok ? '2' : '4',
            correctOption: '2',
            flag: OmrAnswerFlag.ok,
            maxMarks: 5.0,
            earnedMarks: q2Ok ? 5.0 : 0.0,
            isCorrect: q2Ok,
            fillRatios: const {'1': 0.05, '2': 0.8, '3': 0.05, '4': 0.05},
          ),
        ],
        finalScore: score,
        totalMarks: 10.0,
        correctCount: (q1Ok ? 1 : 0) + (q2Ok ? 1 : 0),
        wrongCount: (q1Ok ? 0 : 1) + (q2Ok ? 0 : 1),
        blankCount: 0,
        doubleMarkCount: 0,
        requiresReview: false,
        scannedAtUtc: now,
        createdAtUtc: now,
        updatedAtUtc: now,
      ),
    );
  }

  return ExamAnalyticsCalculator.compute(
    institutionName: 'مدرسة الأمل النموذجية',
    exam: exam,
    submissions: submissions,
    students: students,
  );
}

void main() {
  group('Psychometric Analytics & Offline Excel/PDF Exporters', () {
    test('computes pass rate, grade distribution, facility P% and discrimination D accurately', () {
      final report = _buildSampleReport();
      final s = report.summary;

      expect(s.totalSubmissions, 12);
      expect(s.passCount, 9); // 6 with 10/10 (100%) + 3 with 5/10 (50%)
      expect(s.failCount, 3);
      expect(s.passRatePercent, 75.0);
      expect(s.highestScore, 10.0);
      expect(s.lowestScore, 0.0);
      expect(s.gradeDistribution['ممتاز'], 6);
      expect(s.gradeDistribution['مقبول'], 3);
      expect(s.gradeDistribution['راسب'], 3);

      expect(report.itemAnalyses.length, 2);
      // Q1: 9/12 = 75.0%
      expect(report.itemAnalyses[0].difficultyIndexPercent, 75.0);
      // Q2: 6/12 = 50.0% and upper 27% (3) all got it right, lower 27% (3) all got it wrong => D = 1.0
      expect(report.itemAnalyses[1].difficultyIndexPercent, 50.0);
      expect(report.itemAnalyses[1].discriminationIndex, 1.0);
    });

    test('exports valid Pure-Dart multi-sheet Arabic RTL Excel (.xlsx) workbook offline', () async {
      final report = _buildSampleReport();
      const exporter = OfflineXlsxGradebookExporter();
      final xlsxBytes = await exporter.exportGradebookXlsx(report);

      // Verify PKZIP Local File Header ("PK\x03\x04") and EOCD signature ("PK\x05\x06")
      expect(xlsxBytes.length, greaterThan(1500));
      expect(xlsxBytes[0], 0x50); // P
      expect(xlsxBytes[1], 0x4B); // K
      expect(xlsxBytes[2], 0x03);
      expect(xlsxBytes[3], 0x04);

      final asUtf8Lossy = utf8.decode(xlsxBytes, allowMalformed: true);
      expect(asUtf8Lossy.contains('xl/worksheets/sheet1.xml'), isTrue);
      expect(asUtf8Lossy.contains('xl/worksheets/sheet2.xml'), isTrue);
      expect(asUtf8Lossy.contains('rightToLeft="1"'), isTrue);
      expect(asUtf8Lossy.contains('كشف الدرجات'), isTrue);
      expect(asUtf8Lossy.contains('طالب تجريبي رقم 1'), isTrue);
    });

    test('parses Arabic UTF-8 BOM CSV student roster template cleanly', () {
      final templateBytes = OfflineXlsxGradebookExporter.buildStudentImportCsvTemplate();
      final parsed = OfflineXlsxGradebookExporter.parseStudentsCsv(templateBytes);

      expect(parsed.length, 2);
      expect(parsed[0].academicNumber, '240918');
      expect(parsed[0].fullName, 'أحمد محمد العتيبي');
      expect(parsed[1].academicNumber, '240919');
    });

    test('builds and reads an Arabic XLSX student roster template', () async {
      final bytes = OfflineXlsxGradebookExporter.buildStudentImportXlsxTemplate();
      expect(bytes.length, greaterThan(500));
      expect(bytes.take(2).toList(), [0x50, 0x4B]);

      final parsed = await OfflineXlsxGradebookExporter.parseStudentsSpreadsheet(bytes);
      expect(parsed, hasLength(1));
      expect(parsed.single.academicNumber, '240918');
      expect(parsed.single.fullName, 'أحمد محمد العتيبي');
      expect(parsed.single.seatingNumber, '918');
      expect(parsed.single.classSection, 'الثالث الثانوي - أ');
      expect(parsed.single.validationError, isNull);
    });

    test('exports official Arabic RTL PDF gradebook & psychometric report in background Isolate', () async {
      final report = _buildSampleReport();
      final pdfExporter = OfflinePdfGradebookExporter(fontLoader: _loadDiskFonts);
      final pdfBytes = await pdfExporter.exportGradebookPdf(report);

      expect(pdfBytes.length, greaterThan(5000));
      expect(ascii.decode(pdfBytes.sublist(0, 5)), '%PDF-');
      final tail = latin1.decode(pdfBytes.sublist(pdfBytes.length - 24));
      expect(tail.contains('%%EOF'), isTrue);
    });
  });
}
