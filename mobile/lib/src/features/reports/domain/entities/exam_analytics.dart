import 'dart:math' as math;
import 'dart:typed_data';

import '../../../academic/domain/entities/student_entity.dart';
import '../../../exams/domain/entities/exam_entity.dart';
import '../../../omr_grading/domain/entities/omr_grading_models.dart';
import '../../../omr_grading/domain/entities/submission_entity.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';

/// Combined student + graded submission row used in gradebooks and reports.
class StudentGradeRow {
  final StudentEntity? student;
  final SubmissionEntity submission;

  const StudentGradeRow({
    required this.student,
    required this.submission,
  });

  String get studentName {
    if (student != null) return student!.fullName;
    if (submission.studentId.startsWith('UNMATCHED:')) return 'ورقة بانتظار ربط بطالب';
    return 'طالب غير مسجل';
  }

  String get academicNumber {
    if (student != null) return student!.academicNumber;
    if (submission.studentId.startsWith('UNMATCHED:')) return 'غير مربوط';
    return submission.studentId.length > 6
        ? submission.studentId.substring(0, 6)
        : submission.studentId;
  }
  String get classSection => student?.classSection ?? '-';

  double get percentage => submission.totalMarks > 0
      ? double.parse(((submission.finalScore / submission.totalMarks) * 100.0).toStringAsFixed(1))
      : 0.0;

  bool get isPassed => percentage >= 50.0;

  String get gradeLabelAr {
    final p = percentage;
    if (p >= 90.0) return 'ممتاز';
    if (p >= 80.0) return 'جيد جداً';
    if (p >= 70.0) return 'جيد';
    if (p >= 50.0) return 'مقبول';
    return 'راسب';
  }
}

/// Aggregate exam KPI statistics computed 100% offline from Drift submissions.
class ExamSummaryStats {
  final int totalSubmissions;
  final int passCount;
  final int failCount;
  final double passRatePercent;
  final double averageScore;
  final double averagePercent;
  final double highestScore;
  final double lowestScore;
  final double maxPossibleMarks;
  final int needsReviewCount;
  final Map<String, int> gradeDistribution;

  const ExamSummaryStats({
    required this.totalSubmissions,
    required this.passCount,
    required this.failCount,
    required this.passRatePercent,
    required this.averageScore,
    required this.averagePercent,
    required this.highestScore,
    required this.lowestScore,
    required this.maxPossibleMarks,
    required this.needsReviewCount,
    required this.gradeDistribution,
  });
}

/// Psychometric Item Analysis for a single exam question (Facility/Difficulty P%, Discrimination D, Distractors).
class QuestionItemAnalysis {
  final int questionNumber;
  final OmrQuestionType questionType;
  final String correctOption;
  final int totalAttempts;
  final int correctCount;
  final double difficultyIndexPercent; // P = (correct / total) * 100
  final double? discriminationIndex; // D = P_upper27 - P_lower27 (computed when N >= 10)
  final Map<String, int> distractorCounts;

  const QuestionItemAnalysis({
    required this.questionNumber,
    required this.questionType,
    required this.correctOption,
    required this.totalAttempts,
    required this.correctCount,
    required this.difficultyIndexPercent,
    required this.discriminationIndex,
    required this.distractorCounts,
  });

  String get difficultyBandAr {
    if (difficultyIndexPercent < 30.0) return 'صعب جداً (يحتاج مراجعة)';
    if (difficultyIndexPercent <= 75.0) return 'متوازن ومثالي';
    return 'سهل';
  }
}

/// Complete offline exam report payload ready for UI visualization, Excel `.xlsx`, and Arabic RTL PDF.
class ExamFullAnalyticsReport {
  final String institutionName;
  final Uint8List? institutionLogoBytes;
  final ExamEntity exam;
  final List<StudentGradeRow> gradeRows;
  final ExamSummaryStats summary;
  final List<QuestionItemAnalysis> itemAnalyses;

  const ExamFullAnalyticsReport({
    required this.institutionName,
    this.institutionLogoBytes,
    required this.exam,
    required this.gradeRows,
    required this.summary,
    required this.itemAnalyses,
  });

  List<QuestionItemAnalysis> get hardestQuestions {
    final sorted = List<QuestionItemAnalysis>.from(itemAnalyses)
      ..sort((a, b) => a.difficultyIndexPercent.compareTo(b.difficultyIndexPercent));
    return sorted.take(5).toList();
  }
}

/// Pure Domain Psychometric & Gradebook Analytics Calculator (100% Offline, Unit-Tested).
final class ExamAnalyticsCalculator {
  const ExamAnalyticsCalculator._();

  static ExamFullAnalyticsReport compute({
    required String institutionName,
    Uint8List? institutionLogoBytes,
    required ExamEntity exam,
    required List<SubmissionEntity> submissions,
    required List<StudentEntity> students,
    Map<String, Map<int, int>>? versionToCanonicalQuestionMap,
  }) {
    final studentById = {for (final s in students) s.id: s};
    final rows = submissions
        .map((sub) => StudentGradeRow(student: studentById[sub.studentId], submission: sub))
        .toList()
      ..sort((a, b) => b.submission.finalScore.compareTo(a.submission.finalScore));

    final distribution = <String, int>{
      'ممتاز': 0,
      'جيد جداً': 0,
      'جيد': 0,
      'مقبول': 0,
      'راسب': 0,
    };

    if (rows.isEmpty) {
      return ExamFullAnalyticsReport(
        institutionName: institutionName,
        institutionLogoBytes: institutionLogoBytes,
        exam: exam,
        gradeRows: const [],
        summary: ExamSummaryStats(
          totalSubmissions: 0,
          passCount: 0,
          failCount: 0,
          passRatePercent: 0.0,
          averageScore: 0.0,
          averagePercent: 0.0,
          highestScore: 0.0,
          lowestScore: 0.0,
          maxPossibleMarks: exam.totalMarks,
          needsReviewCount: 0,
          gradeDistribution: distribution,
        ),
        itemAnalyses: const [],
      );
    }

    var passCount = 0;
    var needsReviewCount = 0;
    double scoreSum = 0.0;
    double pctSum = 0.0;
    var highest = rows.first.submission.finalScore;
    var lowest = rows.first.submission.finalScore;

    for (final row in rows) {
      final score = row.submission.finalScore;
      scoreSum += score;
      pctSum += row.percentage;
      if (score > highest) highest = score;
      if (score < lowest) lowest = score;
      if (row.isPassed) passCount++;
      if (row.submission.requiresReview) needsReviewCount++;
      distribution[row.gradeLabelAr] = (distribution[row.gradeLabelAr] ?? 0) + 1;
    }

    final n = rows.length;
    final failCount = n - passCount;
    final summary = ExamSummaryStats(
      totalSubmissions: n,
      passCount: passCount,
      failCount: failCount,
      passRatePercent: double.parse(((passCount / n) * 100.0).toStringAsFixed(1)),
      averageScore: double.parse((scoreSum / n).toStringAsFixed(2)),
      averagePercent: double.parse((pctSum / n).toStringAsFixed(1)),
      highestScore: double.parse(highest.toStringAsFixed(2)),
      lowestScore: double.parse(lowest.toStringAsFixed(2)),
      maxPossibleMarks: exam.totalMarks,
      needsReviewCount: needsReviewCount,
      gradeDistribution: distribution,
    );

    // Build reverse lookup: versionCode -> (canonicalQNo -> versionLocalQNo)
    // so multi-version (A/B/C/D) shuffled exams map every answer back to its true canonical question!
    final canonicalToVersionLocal = <String, Map<int, int>>{};
    if (versionToCanonicalQuestionMap != null) {
      for (final entry in versionToCanonicalQuestionMap.entries) {
        final ver = entry.key.trim().toUpperCase();
        final inv = <int, int>{};
        for (final pair in entry.value.entries) {
          inv[pair.value] = pair.key;
        }
        canonicalToVersionLocal[ver] = inv;
      }
    }

    OmrQuestionGrade? resolveCanonicalGrade(SubmissionEntity sub, int canonicalQNo) {
      final ver = sub.versionCode.trim().toUpperCase();
      final localQNo = canonicalToVersionLocal[ver]?[canonicalQNo] ?? canonicalQNo;
      return _findQuestion(sub.questionGrades, localQNo);
    }

    // Psychometric Item Analysis across canonical questions 1..questionCount
    final primaryKey = exam.answerKeyForVersion('A');
    final groupSize = n >= 10 ? math.max(1, (n * 0.27).round()) : 0;
    final upperGroup = groupSize > 0 ? rows.take(groupSize).toList() : const <StudentGradeRow>[];
    final lowerGroup =
        groupSize > 0 ? rows.skip(n - groupSize).toList() : const <StudentGradeRow>[];

    final analyses = <QuestionItemAnalysis>[];
    for (final qSpec in primaryKey) {
      final qNo = qSpec.questionNumber;
      var correctCnt = 0;
      final distractors = <String, int>{
        for (final k in qSpec.type.optionKeys) k: 0,
        'BLANK': 0,
        'MULTI': 0,
      };

      for (final row in rows) {
        final grade = resolveCanonicalGrade(row.submission, qNo);
        if (grade == null) continue;
        if (grade.isCorrect) correctCnt++;
        final optKey = grade.flag == OmrAnswerFlag.blank
            ? 'BLANK'
            : (grade.flag == OmrAnswerFlag.doubleMark ? 'MULTI' : grade.detectedOption);
        distractors[optKey] = (distractors[optKey] ?? 0) + 1;
      }

      double? discrimination;
      if (groupSize > 0) {
        final upperCorrect = upperGroup
            .where((r) => resolveCanonicalGrade(r.submission, qNo)?.isCorrect ?? false)
            .length;
        final lowerCorrect = lowerGroup
            .where((r) => resolveCanonicalGrade(r.submission, qNo)?.isCorrect ?? false)
            .length;
        discrimination =
            double.parse(((upperCorrect - lowerCorrect) / groupSize).toStringAsFixed(2));
      }

      analyses.add(
        QuestionItemAnalysis(
          questionNumber: qNo,
          questionType: qSpec.type,
          correctOption: qSpec.correctOption,
          totalAttempts: n,
          correctCount: correctCnt,
          difficultyIndexPercent: double.parse(((correctCnt / n) * 100.0).toStringAsFixed(1)),
          discriminationIndex: discrimination,
          distractorCounts: distractors,
        ),
      );
    }

    return ExamFullAnalyticsReport(
      institutionName: institutionName,
      institutionLogoBytes: institutionLogoBytes,
      exam: exam,
      gradeRows: rows,
      summary: summary,
      itemAnalyses: analyses,
    );
  }

  static OmrQuestionGrade? _findQuestion(List<OmrQuestionGrade> grades, int qNo) {
    for (final g in grades) {
      if (g.questionNumber == qNo) return g;
    }
    return null;
  }
}
