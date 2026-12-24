import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/src/core/utils/qr_payload_signer.dart';
import 'package:seas_mobile/src/features/omr_grading/data/engine/pure_dart_isolate_omr_engine.dart';
import 'package:seas_mobile/src/features/omr_grading/data/engine/synthetic_sheet_renderer.dart';
import 'package:seas_mobile/src/features/omr_grading/domain/entities/omr_grading_models.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';

List<SheetQuestionSpec> _sampleKey(int count) {
  return List.generate(count, (i) {
    final qNo = i + 1;
    final isTf = qNo <= 4;
    return SheetQuestionSpec(
      questionNumber: qNo,
      type: isTf ? OmrQuestionType.trueFalse : OmrQuestionType.mcq,
      correctOption: isTf ? (qNo.isOdd ? 'T' : 'F') : '${(i % 4) + 1}',
      marks: 1.0,
    );
  });
}

void main() {
  const engine = PureDartIsolateOmrEngine();

  group('PureDartIsolateOmrEngine (9-Stage Offline Vision Pipeline)', () {
    test('classifies blank, double, weak, and strong single marks safely', () {
      expect(
        classifyOmrFillRatios({'1': 0.10, '2': 0.05, '3': 0.02, '4': 0.01}),
        OmrAnswerFlag.blank,
      );
      expect(
        classifyOmrFillRatios({'1': 0.82, '2': 0.51, '3': 0.02, '4': 0.01}),
        OmrAnswerFlag.doubleMark,
      );
      expect(
        classifyOmrFillRatios({'1': 0.56, '2': 0.44, '3': 0.03, '4': 0.01}),
        OmrAnswerFlag.weakMark,
      );
      expect(
        classifyOmrFillRatios({'1': 0.92, '2': 0.04, '3': 0.03, '4': 0.01}),
        OmrAnswerFlag.ok,
      );
    });

    test('grades a clean 20-question QR sheet with 100% accuracy and visual audit JPEG', () async {
      final key = _sampleKey(20);
      final spec = OmrSheetLayoutSpec.forQuestionCount(20, identityMode: SheetIdentityMode.qrCode);
      final marked = {for (final q in key) q.questionNumber: [q.correctOption]};

      final png = await SyntheticSheetRenderer.renderPngAsync(
        SyntheticSheetOptions(
          layoutSpec: spec,
          questions: key,
          markedAnswers: marked,
        ),
      );

      final qr = QrPayloadSigner.signV3(
        examId: 'exam-clean-20',
        versionCode: 'A',
        studentCode: '112233',
      );

      final res = await engine.gradeSheet(
        OmrGradingInput(
          imageBytes: png,
          layoutSpec: spec,
          answerKey: key,
          qrPayload: qr,
          qrVerificationSecret: 'TEST_ONLY_NON_SECRET_COMPAT',
        ),
      );

      expect(res.fiducialsDetected, isTrue);
      expect(res.resolvedStudentCode, '112233');
      expect(res.resolvedVersionCode, 'A');
      expect(res.correctCount, 20);
      expect(res.wrongCount, 0);
      expect(res.blankCount, 0);
      expect(res.doubleMarkCount, 0);
      expect(res.totalScore, 20.0);
      expect(res.requiresReview, isFalse);
      expect(res.annotatedAuditImageJpeg, isNotNull);
      // Verify JPEG magic header 0xFF 0xD8
      expect(res.annotatedAuditImageJpeg![0], 0xFF);
      expect(res.annotatedAuditImageJpeg![1], 0xD8);
    });

    test('does not trust legacy QR identity unless its HMAC is verified', () {
      final signed = QrPayloadSigner.signV3(
        examId: 'exam-clean-20',
        versionCode: 'B',
        studentCode: '112233',
        secret: 'institution-test-secret',
      );

      expect(QrPayloadSigner.parse(signed)?.signatureVerified, isFalse);
      expect(
        QrPayloadSigner.parse(signed, secret: 'wrong-secret')?.signatureVerified,
        isFalse,
      );
      expect(
        QrPayloadSigner.parse(signed, secret: 'institution-test-secret')?.signatureVerified,
        isTrue,
      );
    });

    test('recovers 100% accuracy under perspective skew AND heavy diagonal hand shadow', () async {
      final key = _sampleKey(20);
      final spec = OmrSheetLayoutSpec.forQuestionCount(20, identityMode: SheetIdentityMode.qrCode);
      final marked = {for (final q in key) q.questionNumber: [q.correctOption]};

      final png = await SyntheticSheetRenderer.renderPngAsync(
        SyntheticSheetOptions(
          layoutSpec: spec,
          questions: key,
          markedAnswers: marked,
          applyPerspectiveSkew: true,
          applyHandShadow: true,
        ),
      );

      final res = await engine.gradeSheet(
        OmrGradingInput(
          imageBytes: png,
          layoutSpec: spec,
          answerKey: key,
        ),
      );

      expect(res.fiducialsDetected, isTrue);
      expect(res.correctCount, 20);
      expect(res.totalScore, 20.0);
      expect(res.requiresReview, isFalse);
    });

    test('detects BLANK, DOUBLE_MARK, and wrong answers accurately and flags requiresReview', () async {
      final key = _sampleKey(20);
      final spec = OmrSheetLayoutSpec.forQuestionCount(20, identityMode: SheetIdentityMode.qrCode);
      final marked = <int, List<String>>{
        for (final q in key) q.questionNumber: [q.correctOption],
      };

      // Q18: wrong answer, Q19: DOUBLE_MARK, Q20: BLANK
      marked[18] = [key[17].correctOption == '1' ? '2' : '1'];
      marked[19] = const ['1', '4'];
      marked[20] = const [];

      final png = await SyntheticSheetRenderer.renderPngAsync(
        SyntheticSheetOptions(
          layoutSpec: spec,
          questions: key,
          markedAnswers: marked,
          applyPerspectiveSkew: true,
        ),
      );

      final res = await engine.gradeSheet(
        OmrGradingInput(
          imageBytes: png,
          layoutSpec: spec,
          answerKey: key,
        ),
      );

      expect(res.correctCount, 17);
      expect(res.wrongCount, 1);
      expect(res.doubleMarkCount, 1);
      expect(res.blankCount, 1);
      expect(res.totalScore, 17.0);
      expect(res.requiresReview, isTrue);
      expect(res.questionGrades[18].flag, OmrAnswerFlag.doubleMark);
      expect(res.questionGrades[19].flag, OmrAnswerFlag.blank);

      // Verify immutable manual override transitions earnedMarks cleanly
      final overridden = res.questionGrades[18].copyWithManualOverride(key[18].correctOption);
      expect(overridden.flag, OmrAnswerFlag.manualOverride);
      expect(overridden.isCorrect, isTrue);
      expect(overridden.earnedMarks, 1.0);
    });

    test('decodes 6-digit Student Academic ID & Version Bubble Grid on a skewed 50-question sheet', () async {
      final key = _sampleKey(50);
      final spec = OmrSheetLayoutSpec.forQuestionCount(
        50,
        identityMode: SheetIdentityMode.studentIdBubbleGrid,
      );
      final marked = {for (final q in key) q.questionNumber: [q.correctOption]};

      final png = await SyntheticSheetRenderer.renderPngAsync(
        SyntheticSheetOptions(
          layoutSpec: spec,
          questions: key,
          markedAnswers: marked,
          shadedStudentId: '240918',
          shadedVersionCode: 'B',
          applyPerspectiveSkew: true,
          applyHandShadow: true,
        ),
      );

      final res = await engine.gradeSheet(
        OmrGradingInput(
          imageBytes: png,
          layoutSpec: spec,
          answerKey: key,
        ),
      );

      expect(res.fiducialsDetected, isTrue);
      expect(res.resolvedStudentCode, '240918');
      expect(res.resolvedVersionCode, 'B');
      expect(res.studentIdRead?.requiresIdentityReview, isFalse);
      expect(res.correctCount, 50);
      expect(res.totalScore, 50.0);
    });

    test('throws Arabic OmrGradingException when a corner fiducial is missing', () async {
      final key = _sampleKey(20);
      final spec = OmrSheetLayoutSpec.forQuestionCount(20);
      final png = await SyntheticSheetRenderer.renderPngAsync(
        SyntheticSheetOptions(
          layoutSpec: spec,
          questions: key,
          markedAnswers: const {},
          omitBottomRightFiducial: true,
        ),
      );

      expect(
        () => engine.gradeSheet(
          OmrGradingInput(
            imageBytes: png,
            layoutSpec: spec,
            answerKey: key,
          ),
        ),
        throwsA(
          isA<OmrGradingException>().having((e) => e.code, 'code', 'FIDUCIALS_NOT_FOUND'),
        ),
      );
    });

    test('grades a batch of 4 sheets concurrently via worker isolates with progress callbacks', () async {
      final key = _sampleKey(20);
      final spec = OmrSheetLayoutSpec.forQuestionCount(20);
      final marked = {for (final q in key) q.questionNumber: [q.correctOption]};
      final png = await SyntheticSheetRenderer.renderPngAsync(
        SyntheticSheetOptions(layoutSpec: spec, questions: key, markedAnswers: marked),
      );

      final inputs = List.generate(
        4,
        (i) => OmrGradingInput(
          imageBytes: png,
          layoutSpec: spec,
          answerKey: key,
          studentCodeHint: '20260$i',
          config: const OmrEngineConfig(generateVisualAuditOverlay: false),
        ),
      );

      final progressSteps = <int>[];
      final results = await engine.gradeBatch(
        inputs,
        maxConcurrency: 2,
        onProgress: (done, total) => progressSteps.add(done),
      );

      expect(results.length, 4);
      expect(progressSteps, [1, 2, 3, 4]);
      for (final r in results) {
        expect(r.correctCount, 20);
      }
    });
  });
}
