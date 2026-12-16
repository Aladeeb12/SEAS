import 'dart:convert';

class AnswerKeyEntry {
  final int questionNumber;
  final String questionId;
  final String correctOption;
  final String questionType;
  final double marks;

  AnswerKeyEntry({
    required this.questionNumber,
    required this.questionId,
    required this.correctOption,
    required this.questionType,
    required this.marks,
  });

  factory AnswerKeyEntry.fromEntry(String qNo, Map<String, dynamic> map) {
    return AnswerKeyEntry(
      questionNumber: int.parse(qNo),
      questionId: map['question_id'] as String? ?? '',
      correctOption: map['correct'] as String,
      questionType: map['type'] as String? ?? 'MCQ',
      marks: (map['marks'] as num?)?.toDouble() ?? 1.0,
    );
  }
}

class ExpectedSheetInfo {
  final String sheetId;
  final String qrPayload;
  final String versionCode;
  final String studentId;
  final String studentCode;
  final String studentName;

  ExpectedSheetInfo({
    required this.sheetId,
    required this.qrPayload,
    required this.versionCode,
    required this.studentId,
    required this.studentCode,
    required this.studentName,
  });

  factory ExpectedSheetInfo.fromJson(Map<String, dynamic> j) => ExpectedSheetInfo(
        sheetId: j['sheet_id'] as String,
        qrPayload: j['qr_payload'] as String,
        versionCode: j['version_code'] as String,
        studentId: j['student_id'] as String,
        studentCode: j['student_code'] as String,
        studentName: j['student_name'] as String,
      );
}

class OfflineExamBundle {
  final String examId;
  final String title;
  final String subjectName;
  final String academicUnitName;
  final String examDate;
  final double totalMarks;
  final int questionCount;
  final Map<String, dynamic> layoutGeometry;
  final Map<String, List<AnswerKeyEntry>> answerKeysByVersion;
  final Map<String, ExpectedSheetInfo> sheetsByQr;

  OfflineExamBundle({
    required this.examId,
    required this.title,
    required this.subjectName,
    required this.academicUnitName,
    required this.examDate,
    required this.totalMarks,
    required this.questionCount,
    required this.layoutGeometry,
    required this.answerKeysByVersion,
    required this.sheetsByQr,
  });

  factory OfflineExamBundle.fromJson(Map<String, dynamic> j) {
    final keysMap = <String, List<AnswerKeyEntry>>{};
    for (final v in (j['versions'] as List<dynamic>)) {
      final vMap = v as Map<String, dynamic>;
      final code = vMap['version_code'] as String;
      final ak = (vMap['answer_key'] as Map<String, dynamic>);
      final entries = ak.entries
          .map((e) => AnswerKeyEntry.fromEntry(e.key, e.value as Map<String, dynamic>))
          .toList()
        ..sort((a, b) => a.questionNumber.compareTo(b.questionNumber));
      keysMap[code] = entries;
    }

    final sheetMap = <String, ExpectedSheetInfo>{};
    for (final s in (j['expected_sheets'] as List<dynamic>)) {
      final info = ExpectedSheetInfo.fromJson(s as Map<String, dynamic>);
      sheetMap[info.qrPayload] = info;
    }

    return OfflineExamBundle(
      examId: j['exam_id'] as String,
      title: j['title'] as String,
      subjectName: j['subject_name'] as String? ?? '',
      academicUnitName: j['academic_unit_name'] as String? ?? '',
      examDate: j['exam_date'] as String? ?? '',
      totalMarks: (j['total_marks'] as num?)?.toDouble() ?? 0.0,
      questionCount: (j['question_count'] as num?)?.toInt() ?? 0,
      layoutGeometry: (j['layout_geometry'] as Map<String, dynamic>?) ?? const <String, dynamic>{},
      answerKeysByVersion: keysMap,
      sheetsByQr: sheetMap,
    );
  }
}

class GradedQuestionItem {
  final int questionNumber;
  final String questionType;
  String detectedOption; // A, B, C, D, T, F, BLANK, MULTI
  final String correctOption;
  String flagStatus; // OK, BLANK, DOUBLE_MARK, MANUAL_OVERRIDE
  final double marks;
  double earnedMarks;
  bool isCorrect;
  final Map<String, double> fillRatios;

  GradedQuestionItem({
    required this.questionNumber,
    required this.questionType,
    required this.detectedOption,
    required this.correctOption,
    required this.flagStatus,
    required this.marks,
    required this.earnedMarks,
    required this.isCorrect,
    required this.fillRatios,
  });

  Map<String, dynamic> toSyncJson() => {
        'question_number': questionNumber,
        'detected_option': detectedOption,
        'flag_status': flagStatus,
      };
}

class LocalGradedSheet {
  final String qrPayload;
  final String examId;
  final String studentCode;
  final String studentName;
  final String versionCode;
  double totalScore;
  final double totalMarks;
  int correctCnt;
  int wrongCnt;
  int blankCnt;
  int doubleMarkCnt;
  bool requiresReview;
  String syncStatus; // PENDING | SYNCED
  final double processingMs;
  final List<GradedQuestionItem> answers;
  final DateTime scannedAt;

  LocalGradedSheet({
    required this.qrPayload,
    required this.examId,
    required this.studentCode,
    required this.studentName,
    required this.versionCode,
    required this.totalScore,
    required this.totalMarks,
    required this.correctCnt,
    required this.wrongCnt,
    required this.blankCnt,
    required this.doubleMarkCnt,
    required this.requiresReview,
    required this.syncStatus,
    required this.processingMs,
    required this.answers,
    required this.scannedAt,
  });

  String encodeAnswersJson() => jsonEncode(answers.map((a) => a.toSyncJson()).toList());

  void recalculate() {
    double score = 0;
    int corr = 0, wrong = 0, blank = 0, dbl = 0;
    for (final a in answers) {
      if (a.flagStatus == 'BLANK') {
        a.isCorrect = false;
        a.earnedMarks = 0;
        blank++;
      } else if (a.flagStatus == 'DOUBLE_MARK') {
        a.isCorrect = false;
        a.earnedMarks = 0;
        dbl++;
      } else {
        a.isCorrect = a.detectedOption == a.correctOption;
        a.earnedMarks = a.isCorrect ? a.marks : 0;
        if (a.isCorrect) {
          corr++;
          score += a.earnedMarks;
        } else {
          wrong++;
        }
      }
    }
    totalScore = double.parse(score.toStringAsFixed(2));
    correctCnt = corr;
    wrongCnt = wrong;
    blankCnt = blank;
    doubleMarkCnt = dbl;
    requiresReview = blank > 0 || dbl > 0;
  }
}
