import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/exam_bundle.dart';
import '../src/features/omr_grading/data/engine/pure_dart_isolate_omr_engine.dart';
import '../src/features/omr_grading/domain/entities/omr_grading_models.dart';
import '../src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';
import 'sync_service.dart';

/// Backward-compatible adapter over [PureDartIsolateOmrEngine] for legacy Mobile Camera UI.
/// Now runs 100% inside a background Dart [Isolate] with zero main-thread UI jank!
class OmrProcessor {
  final PureDartIsolateOmrEngine _engine = const PureDartIsolateOmrEngine();

  /// Grade a captured sheet image completely offline using cached [OfflineExamBundle] & pre-decoded [qrPayload].
  Future<LocalGradedSheet> gradeOffline({
    required Uint8List imageBytes,
    required OfflineExamBundle bundle,
    required String qrPayload,
    double fillThreshold = 0.45,
  }) async {
    final sheetInfo = bundle.sheetsByQr[qrPayload];
    if (sheetInfo == null) {
      throw Exception('ورقة الإجابة لا تنتمي إلى حزمة هذا الاختبار المحمّلة محلياً.');
    }

    final answerKey = bundle.answerKeysByVersion[sheetInfo.versionCode];
    if (answerKey == null || answerKey.isEmpty) {
      throw Exception('مفتاح إجابة النموذج (${sheetInfo.versionCode}) غير موجود محلياً.');
    }

    final spec = OmrSheetLayoutSpec.forQuestionCount(
      answerKey.length,
      identityMode: SheetIdentityMode.qrCode,
    );

    final domainQuestions = answerKey
        .map(
          (entry) => SheetQuestionSpec(
            questionNumber: entry.questionNumber,
            type: OmrQuestionType.fromWire(entry.questionType),
            correctOption: entry.correctOption,
            marks: entry.marks,
          ),
        )
        .toList();

    final result = await _engine.gradeSheet(
      OmrGradingInput(
        imageBytes: imageBytes,
        layoutSpec: spec,
        answerKey: domainQuestions,
        qrPayload: qrPayload,
        studentCodeHint: sheetInfo.studentCode,
        versionCodeHint: sheetInfo.versionCode,
        config: OmrEngineConfig(
          fillThreshold: fillThreshold,
          requireAllFourFiducials: false,
          generateVisualAuditOverlay: false,
        ),
      ),
    );

    final gradedItems = result.questionGrades
        .map(
          (q) => GradedQuestionItem(
            questionNumber: q.questionNumber,
            questionType: q.questionType.wireValue,
            detectedOption: q.detectedOption,
            correctOption: q.correctOption,
            flagStatus: q.flag.wireValue,
            marks: q.maxMarks,
            earnedMarks: q.earnedMarks,
            isCorrect: q.isCorrect,
            fillRatios: q.fillRatios,
          ),
        )
        .toList();

    return LocalGradedSheet(
      qrPayload: qrPayload,
      examId: bundle.examId,
      studentCode: sheetInfo.studentCode,
      studentName: sheetInfo.studentName,
      versionCode: sheetInfo.versionCode,
      totalScore: result.totalScore,
      totalMarks: bundle.totalMarks,
      correctCnt: result.correctCount,
      wrongCnt: result.wrongCount,
      blankCnt: result.blankCount,
      doubleMarkCnt: result.doubleMarkCount,
      requiresReview: result.requiresReview,
      syncStatus: 'PENDING',
      processingMs: result.processingMs,
      answers: gradedItems,
      scannedAt: result.gradedAtUtc,
    );
  }

  /// Optional: send photo to the legacy local LAN OpenCV Server when connected.
  Future<LocalGradedSheet> gradeViaLanOpenCv(Uint8List imageBytes) async {
    final base = await SyncService.instance.getServerUrl();
    final token = await SyncService.instance.getToken();
    final req = http.MultipartRequest('POST', Uri.parse('$base/api/omr/scan'))
      ..headers['Authorization'] = 'Bearer $token'
      ..fields['save_result'] = 'true'
      ..fields['device_id'] = 'flutter-lan-camera'
      ..files.add(http.MultipartFile.fromBytes('file', imageBytes, filename: 'mobile_scan.jpg'));

    final streamed = await req.send().timeout(const Duration(seconds: 20));
    final body = await streamed.stream.bytesToString();
    if (streamed.statusCode != 200) {
      final err = jsonDecode(body) as Map<String, dynamic>;
      throw Exception(err['detail'] ?? 'فشل التصحيح عبر الخادم المحلي');
    }

    final data = jsonDecode(body) as Map<String, dynamic>;
    final answers = (data['answers'] as List<dynamic>).map((raw) {
      final a = raw as Map<String, dynamic>;
      final fr = (a['fill_ratios'] as Map<String, dynamic>? ?? <String, dynamic>{})
          .map((k, v) => MapEntry(k, (v as num).toDouble()));
      return GradedQuestionItem(
        questionNumber: (a['question_number'] as num).toInt(),
        questionType: a['question_type'] as String? ?? 'MCQ',
        detectedOption: a['detected_option'] as String? ?? 'BLANK',
        correctOption: a['correct_option'] as String? ?? '',
        flagStatus: a['flag_status'] as String? ?? 'OK',
        marks: (a['marks'] as num?)?.toDouble() ?? 1.0,
        earnedMarks: (a['earned_marks'] as num?)?.toDouble() ?? 0.0,
        isCorrect: a['is_correct'] as bool? ?? false,
        fillRatios: fr,
      );
    }).toList();

    return LocalGradedSheet(
      qrPayload: data['qr_payload'] as String,
      examId: data['exam_id'] as String,
      studentCode: data['student_code'] as String,
      studentName: data['student_name'] as String,
      versionCode: data['version_code'] as String,
      totalScore: (data['total_score'] as num).toDouble(),
      totalMarks: (data['total_marks'] as num).toDouble(),
      correctCnt: (data['correct_cnt'] as num).toInt(),
      wrongCnt: (data['wrong_cnt'] as num).toInt(),
      blankCnt: (data['blank_cnt'] as num).toInt(),
      doubleMarkCnt: (data['double_mark_cnt'] as num).toInt(),
      requiresReview: data['requires_review'] as bool? ?? false,
      syncStatus: 'SYNCED',
      processingMs: (data['processing_ms'] as num?)?.toDouble() ?? 0.0,
      answers: answers,
      scannedAt: DateTime.now().toUtc(),
    );
  }
}
