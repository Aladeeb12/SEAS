import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:zxing2/qrcode.dart' as zxing;

import '../../../../core/utils/qr_payload_signer.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../domain/entities/omr_grading_models.dart';
import '../../domain/repositories/omr_engine.dart';

/// Cross-Platform Offline OMR Grading Engine executed inside background [Isolate.run].
///
/// Runs identically on Android, iOS, Windows, and Linux with zero native NDK/CMake friction:
/// 1. Image Decode & Normalization
/// 2. Grayscale Conversion + 2D Integral Image (`O(1)` local mean)
/// 3. 4-Corner Fiducial Anchor Detection (`8x8mm` solid black squares) + Convex Quad Sanity Check
/// 4. 8x8 Projective Homography Matrix (`A4 mm -> Source px`)
/// 5. Hybrid Identity Resolution (Signed QR Payload OR 6-Digit Student ID Bubble Grid + Version Row)
/// 6. Local Adaptive Thresholding + `76%` Inner Circular ROI Fill-Ratio Sampling
/// 7. Anomaly Classification (`OK`, `BLANK`, `DOUBLE_MARK`) & Score Aggregation
/// 8. Visual Audit Overlay Rendering (Green/Red/Orange rings + Fiducial boxes)
class PureDartIsolateOmrEngine implements OmrEngine {
  const PureDartIsolateOmrEngine();

  @override
  String get engineName => 'SEAS-PureDart-Isolate-v3';

  @override
  Future<OmrSheetGradingResult> gradeSheet(OmrGradingInput input) {
    final name = engineName;
    return Isolate.run(() => _gradeSheetSync(input, name));
  }

  @override
  Future<List<OmrSheetGradingResult>> gradeBatch(
    List<OmrGradingInput> inputs, {
    int maxConcurrency = 4,
    void Function(int completed, int total)? onProgress,
  }) async {
    if (inputs.isEmpty) return const [];
    final concurrency = maxConcurrency.clamp(1, 6);
    final results = List<OmrSheetGradingResult?>.filled(inputs.length, null);
    var nextIdx = 0;
    var completed = 0;

    Future<void> worker() async {
      while (true) {
        final idx = nextIdx++;
        if (idx >= inputs.length) break;
        results[idx] = await gradeSheet(inputs[idx]);
        completed++;
        onProgress?.call(completed, inputs.length);
      }
    }

    await Future.wait<void>(
      List<Future<void>>.generate(math.min(concurrency, inputs.length), (_) => worker()),
    );
    return results.cast<OmrSheetGradingResult>();
  }
}

/// Top-level isolate entrypoint: executes the complete 9-stage OMR pipeline synchronously off the UI thread.
OmrSheetGradingResult _gradeSheetSync(OmrGradingInput input, String engineName) {
  final sw = Stopwatch()..start();

  if (input.answerKey.isEmpty) {
    throw const OmrGradingException(
      'EMPTY_ANSWER_KEY',
      'مفتاح الإجابة فارغ؛ لا يمكن تصحيح الورقة بدون أسئلة محددة.',
    );
  }

  final decoded = img.decodeImage(input.imageBytes);
  if (decoded == null) {
    throw const OmrGradingException(
      'IMAGE_DECODE_FAILED',
      'تعذر فك ترميز صورة الورقة. يرجى التأكد من أن الملف صورة صالحة (JPG / PNG).',
    );
  }

  // Bake EXIF orientation metadata so Android/iOS portrait camera photos are never processed sideways!
  final oriented = img.bakeOrientation(decoded);

  final cfg = input.config;
  final work = oriented.width > cfg.maxWorkingWidthPx
      ? img.copyResize(oriented, width: cfg.maxWorkingWidthPx)
      : oriented.clone();
  final w = work.width;
  final h = work.height;

  // 1. Grayscale conversion + 2D Integral Image for O(1) Local Adaptive Thresholding
  final gray = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    final rowOffset = y * w;
    for (var x = 0; x < w; x++) {
      final px = work.getPixel(x, y);
      gray[rowOffset + x] =
          ((0.299 * px.r) + (0.587 * px.g) + (0.114 * px.b)).round().clamp(0, 255);
    }
  }
  final integral = _buildIntegralImage(gray, w, h);

  // 2. Detect 4 Corner Anchor Fiducials (TL, TR, BL, BR)
  var fids = _detectCornerFiducials(gray, integral, w, h);
  if (fids == null && cfg.requireAllFourFiducials) {
    throw const OmrGradingException(
      'FIDUCIALS_NOT_FOUND',
      'تعذر رصد علامات الزوايا الأربع السوداء بوضوح. يرجى إظهار كامل الورقة داخل الإطار وتجنب قص الحواف.',
    );
  }

  // 3. Solve 8x8 Projective Homography: Canonical A4 (mm) -> Source Image (px)
  final spec = input.layoutSpec;
  var homography = fids != null
      ? _computeHomography(
          spec.fiducialCentersMm.map((p) => p.toList()).toList(),
          fids,
        )
      : null;

  if (fids != null && homography == null && cfg.requireAllFourFiducials) {
    throw const OmrGradingException(
      'DEGENERATE_PERSPECTIVE',
      'زاوية تصوير الورقة مائلة بشكل حاد يتعذر تصحيحه. يرجى التقاط الصورة بشكل عمودي أكثر.',
    );
  }

  final localWinHalf = math.max(16, (w * 0.032).round());

  // 3b. Zero-Config Hybrid Identity Detection (QR-H first, automatic fallback to ID Bubble Grid + 180° flip!)
  String? effectiveQrPayload = input.qrPayload?.trim().isEmpty ?? true ? null : input.qrPayload!.trim();
  if (fids != null && homography != null) {
    if (effectiveQrPayload == null) {
      effectiveQrPayload = _tryDecodeQrFromRoi(
        gray: gray,
        w: w,
        h: h,
        qrRectMm: OmrSheetLayoutSpec.qrBoxTopLeftMm,
        homography: homography,
      );
      if (effectiveQrPayload == null) {
        final flippedFids = <List<double>>[fids[3], fids[2], fids[1], fids[0]];
        final flippedH = _computeHomography(
          spec.fiducialCentersMm.map((p) => p.toList()).toList(),
          flippedFids,
        );
        if (flippedH != null) {
          final flippedQr = _tryDecodeQrFromRoi(
            gray: gray,
            w: w,
            h: h,
            qrRectMm: OmrSheetLayoutSpec.qrBoxTopLeftMm,
            homography: flippedH,
          );
          if (flippedQr != null && flippedQr.isNotEmpty) {
            effectiveQrPayload = flippedQr;
            fids = flippedFids;
            homography = flippedH;
          }
        }
      }
    }
    if (effectiveQrPayload == null) {
      // Compare header band (24..68mm) vs bottom margin (229..273mm) ink density to catch 180° inverted generic sheets
      final topDark = _measureRectInkDensity(
        gray: gray,
        w: w,
        h: h,
        x1Mm: 26,
        y1Mm: 24,
        x2Mm: 184,
        y2Mm: 68,
        homography: homography,
      );
      final bottomDark = _measureRectInkDensity(
        gray: gray,
        w: w,
        h: h,
        x1Mm: 26,
        y1Mm: 229,
        x2Mm: 184,
        y2Mm: 273,
        homography: homography,
      );
      if (topDark < 0.008 && bottomDark > 0.045) {
        final flippedFids = <List<double>>[fids[3], fids[2], fids[1], fids[0]];
        final flippedH = _computeHomography(
          spec.fiducialCentersMm.map((p) => p.toList()).toList(),
          flippedFids,
        );
        if (flippedH != null) {
          fids = flippedFids;
          homography = flippedH;
        }
      }
    }
  }

  // 4. Hybrid Identity Resolution (QR Payload -> automatic fallback to Generic Student ID Bubble Grid)
  String? resolvedStudentCode = input.studentCodeHint;
  String? resolvedVersionCode = input.versionCodeHint;
  StudentIdReadResult? studentIdRead;

  var qrSignatureInvalid = false;
  if (effectiveQrPayload != null && effectiveQrPayload.isNotEmpty) {
    final parsed = QrPayloadSigner.parse(effectiveQrPayload);
    if (parsed != null) {
      if (parsed.signatureVerified) {
        resolvedStudentCode ??= parsed.studentCode;
        resolvedVersionCode ??= parsed.versionCode;
      } else {
        // Forged or tampered QR signature -> reject identity binding & flag for manual review!
        qrSignatureInvalid = true;
      }
    }
  }

  if (spec.identityMode == SheetIdentityMode.studentIdBubbleGrid) {
    studentIdRead = _readStudentIdAndVersionGrid(
      gray: gray,
      integral: integral,
      w: w,
      h: h,
      gridSpec: spec.studentIdGrid,
      homography: homography,
      winHalf: localWinHalf,
      cfg: cfg,
    );
    resolvedStudentCode ??= studentIdRead.rawAcademicNumber;
    resolvedVersionCode ??= studentIdRead.detectedVersionCode;
  } else if (!qrSignatureInvalid && (resolvedStudentCode == null || resolvedVersionCode == null)) {
    // Auto-detect fallback: if the exam defaulted to QR mode but a Generic ID-Grid sheet was scanned,
    // adopt the ID-grid read ONLY when actual ID/version bubbles are shaded in the grid ROI.
    final candidateGrid = _readStudentIdAndVersionGrid(
      gray: gray,
      integral: integral,
      w: w,
      h: h,
      gridSpec: spec.studentIdGrid,
      homography: homography,
      winHalf: localWinHalf,
      cfg: cfg,
    );
    final hasShadedGridMarks =
        candidateGrid.rawAcademicNumber.replaceAll('?', '').isNotEmpty ||
        candidateGrid.detectedVersionCode != null;
    if (hasShadedGridMarks) {
      studentIdRead = candidateGrid;
      resolvedStudentCode ??= candidateGrid.rawAcademicNumber;
      resolvedVersionCode ??= candidateGrid.detectedVersionCode;
    }
  }

  // 4b. Select exact Answer Key matching the detected Exam Version (`A`, `B`, `C`, `D`)
  var activeAnswerKey = input.answerKey;
  var versionMismatchRequiresReview = false;
  final versionMap = input.answerKeysByVersion;
  if (versionMap != null && versionMap.isNotEmpty) {
    final normalizedMap = <String, List<SheetQuestionSpec>>{
      for (final e in versionMap.entries) e.key.trim().toUpperCase(): e.value,
    };
    final detectedVer = resolvedVersionCode?.trim().toUpperCase();
    if (detectedVer != null && normalizedMap.containsKey(detectedVer)) {
      activeAnswerKey = normalizedMap[detectedVer]!;
      resolvedVersionCode = detectedVer;
    } else if (normalizedMap.length > 1) {
      // Multi-version exam but version bubble/QR was unreadable or unmatched -> flag for manual review!
      versionMismatchRequiresReview = true;
      activeAnswerKey = normalizedMap['A'] ?? input.answerKey;
    } else {
      final onlyEntry = normalizedMap.entries.first;
      activeAnswerKey = onlyEntry.value;
      resolvedVersionCode ??= onlyEntry.key;
    }
  }

  // 5. Grade all questions using deterministic millimeter centers from OmrSheetLayoutSpec
  final innerRadiusMm = spec.bubbleRadiusMm * 0.76;
  final grades = <OmrQuestionGrade>[];

  double totalScore = 0.0;
  double maxScore = 0.0;
  var correctCnt = 0;
  var wrongCnt = 0;
  var blankCnt = 0;
  var doubleMarkCnt = 0;

  for (var i = 0; i < activeAnswerKey.length; i++) {
    final qSpec = activeAnswerKey[i];
    final optionKeys = qSpec.type.optionKeys;
    final ratios = <String, double>{};
    final marked = <String>[];

    for (var optIdx = 0; optIdx < optionKeys.length; optIdx++) {
      final centerMm = spec.answerBubbleCenterMm(i, optIdx);
      final ratio = _measureBubbleFillRatio(
        gray: gray,
        integral: integral,
        w: w,
        h: h,
        cxMm: centerMm.x,
        cyMm: centerMm.y,
        radiusMm: innerRadiusMm,
        homography: homography,
        winHalf: localWinHalf,
        adaptiveDelta: cfg.adaptiveDarkDelta,
      );
      final roundedRatio = double.parse(ratio.toStringAsFixed(3));
      ratios[optionKeys[optIdx]] = roundedRatio;
      if (ratio >= cfg.fillThreshold) {
        marked.add(optionKeys[optIdx]);
      }
    }

    final String detected;
    final OmrAnswerFlag flag;
    if (marked.isEmpty) {
      detected = 'BLANK';
      flag = OmrAnswerFlag.blank;
      blankCnt++;
    } else if (marked.length > 1) {
      detected = 'MULTI';
      flag = OmrAnswerFlag.doubleMark;
      doubleMarkCnt++;
    } else {
      detected = marked.first;
      flag = OmrAnswerFlag.ok;
    }

    final isCorrect = flag == OmrAnswerFlag.ok && detected == qSpec.correctOption;
    final earned = isCorrect ? qSpec.marks : 0.0;
    maxScore += qSpec.marks;
    if (isCorrect) {
      correctCnt++;
      totalScore += earned;
    } else if (flag == OmrAnswerFlag.ok) {
      wrongCnt++;
    }

    grades.add(
      OmrQuestionGrade(
        questionNumber: qSpec.questionNumber,
        questionType: qSpec.type,
        detectedOption: detected,
        correctOption: qSpec.correctOption,
        flag: flag,
        maxMarks: qSpec.marks,
        earnedMarks: earned,
        isCorrect: isCorrect,
        fillRatios: ratios,
      ),
    );
  }

  // 6. Optional Annotated Visual Audit Overlay (Green/Red/Orange rings + Fiducials)
  Uint8List? overlayJpeg;
  if (cfg.generateVisualAuditOverlay) {
    final annotated = _renderVisualAuditOverlay(
      canvasImage: work,
      spec: spec,
      grades: grades,
      homography: homography,
      fids: fids,
    );
    overlayJpeg = Uint8List.fromList(
      img.encodeJpg(annotated, quality: cfg.overlayJpegQuality),
    );
  }

  sw.stop();

  final requiresReview = blankCnt > 0 ||
      doubleMarkCnt > 0 ||
      versionMismatchRequiresReview ||
      qrSignatureInvalid ||
      (studentIdRead?.requiresIdentityReview ?? false);

  return OmrSheetGradingResult(
    engineName: engineName,
    qrPayload: effectiveQrPayload,
    resolvedStudentCode: resolvedStudentCode,
    resolvedVersionCode: resolvedVersionCode,
    studentIdRead: studentIdRead,
    fiducialsDetected: fids != null,
    detectedFiducialPixels: fids,
    totalScore: double.parse(totalScore.toStringAsFixed(2)),
    maxScore: double.parse(maxScore.toStringAsFixed(2)),
    correctCount: correctCnt,
    wrongCount: wrongCnt,
    blankCount: blankCnt,
    doubleMarkCount: doubleMarkCnt,
    requiresReview: requiresReview,
    processingMs: sw.elapsedMicroseconds / 1000.0,
    questionGrades: grades,
    annotatedAuditImageJpeg: overlayJpeg,
    gradedAtUtc: DateTime.now().toUtc(),
  );
}

StudentIdReadResult _readStudentIdAndVersionGrid({
  required Uint8List gray,
  required Int32List integral,
  required int w,
  required int h,
  required StudentIdGridSpec gridSpec,
  required List<double>? homography,
  required int winHalf,
  required OmrEngineConfig cfg,
}) {
  final buffer = StringBuffer();
  final ambiguousCols = <int>[];
  final idInnerR = gridSpec.bubbleRadiusMm * 0.76;

  for (var col = 0; col < gridSpec.digitColumns; col++) {
    final markedDigits = <int>[];
    for (var digit = 0; digit <= 9; digit++) {
      final center = gridSpec.digitBubbleCenter(col, digit);
      final ratio = _measureBubbleFillRatio(
        gray: gray,
        integral: integral,
        w: w,
        h: h,
        cxMm: center.x,
        cyMm: center.y,
        radiusMm: idInnerR,
        homography: homography,
        winHalf: winHalf,
        adaptiveDelta: cfg.adaptiveDarkDelta,
      );
      if (ratio >= cfg.fillThreshold) {
        markedDigits.add(digit);
      }
    }

    if (markedDigits.length == 1) {
      buffer.write(markedDigits.first);
    } else {
      buffer.write('?');
      ambiguousCols.add(col);
    }
  }

  // Read Exam Version Selector Row (A, B, C, D)
  final markedVersions = <String>[];
  final verInnerR = gridSpec.versionBubbleRadiusMm * 0.76;
  for (var vIdx = 0; vIdx < gridSpec.versionCodes.length; vIdx++) {
    final center = gridSpec.versionBubbleCenter(vIdx);
    final ratio = _measureBubbleFillRatio(
      gray: gray,
      integral: integral,
      w: w,
      h: h,
      cxMm: center.x,
      cyMm: center.y,
      radiusMm: verInnerR,
      homography: homography,
      winHalf: winHalf,
      adaptiveDelta: cfg.adaptiveDarkDelta,
    );
    if (ratio >= cfg.fillThreshold) {
      markedVersions.add(gridSpec.versionCodes[vIdx]);
    }
  }

  return StudentIdReadResult(
    rawAcademicNumber: buffer.toString(),
    detectedVersionCode: markedVersions.length == 1 ? markedVersions.first : null,
    hasAmbiguousDigits: ambiguousCols.isNotEmpty,
    ambiguousColumnIndices: ambiguousCols,
    versionAmbiguous: markedVersions.length != 1,
  );
}

img.Image _renderVisualAuditOverlay({
  required img.Image canvasImage,
  required OmrSheetLayoutSpec spec,
  required List<OmrQuestionGrade> grades,
  required List<double>? homography,
  required List<List<double>>? fids,
}) {
  final w = canvasImage.width;
  final h = canvasImage.height;
  final pxPerMmApprox = w / OmrSheetLayoutSpec.pageWidthMm;
  final ringRadiusPx = math.max(5, (spec.bubbleRadiusMm * pxPerMmApprox * 1.15).round());

  final green = img.ColorRgb8(16, 185, 129);
  final red = img.ColorRgb8(220, 38, 38);
  final orange = img.ColorRgb8(245, 158, 11);
  final cyan = img.ColorRgb8(6, 182, 212);

  // Mark the 4 detected corner fiducials with cyan targets
  if (fids != null) {
    for (final pt in fids) {
      final cx = pt[0].round();
      final cy = pt[1].round();
      img.drawCircle(canvasImage, x: cx, y: cy, radius: math.max(8, ringRadiusPx), color: cyan);
      img.drawCircle(canvasImage, x: cx, y: cy, radius: math.max(9, ringRadiusPx + 1), color: cyan);
    }
  }

  for (var i = 0; i < grades.length; i++) {
    final g = grades[i];
    final keys = g.questionType.optionKeys;

    for (var optIdx = 0; optIdx < keys.length; optIdx++) {
      final key = keys[optIdx];
      final centerMm = spec.answerBubbleCenterMm(i, optIdx);
      final pt = _mapMmToPx(centerMm.x, centerMm.y, w, h, homography);
      final cx = pt[0].round();
      final cy = pt[1].round();

      if (g.flag == OmrAnswerFlag.blank) {
        if (key == g.correctOption) {
          img.drawCircle(canvasImage, x: cx, y: cy, radius: ringRadiusPx, color: orange);
          img.drawCircle(canvasImage, x: cx, y: cy, radius: ringRadiusPx + 1, color: orange);
        }
      } else if (g.flag == OmrAnswerFlag.doubleMark) {
        final ratio = g.fillRatios[key] ?? 0.0;
        if (ratio >= 0.40 || key == g.correctOption) {
          img.drawCircle(canvasImage, x: cx, y: cy, radius: ringRadiusPx, color: orange);
          img.drawCircle(canvasImage, x: cx, y: cy, radius: ringRadiusPx + 1, color: orange);
        }
      } else if (g.isCorrect && key == g.detectedOption) {
        img.drawCircle(canvasImage, x: cx, y: cy, radius: ringRadiusPx, color: green);
        img.drawCircle(canvasImage, x: cx, y: cy, radius: ringRadiusPx + 1, color: green);
      } else if (!g.isCorrect) {
        if (key == g.detectedOption) {
          img.drawCircle(canvasImage, x: cx, y: cy, radius: ringRadiusPx, color: red);
          img.drawCircle(canvasImage, x: cx, y: cy, radius: ringRadiusPx + 1, color: red);
        } else if (key == g.correctOption) {
          img.fillCircle(
            canvasImage,
            x: cx,
            y: cy,
            radius: math.max(3, ringRadiusPx ~/ 2),
            color: green,
          );
        }
      }
    }
  }

  return canvasImage;
}

Int32List _buildIntegralImage(Uint8List gray, int w, int h) {
  final stride = w + 1;
  final integ = Int32List((h + 1) * stride);
  for (var y = 0; y < h; y++) {
    var rowSum = 0;
    final prevRow = y * stride;
    final currRow = (y + 1) * stride;
    final gRow = y * w;
    for (var x = 0; x < w; x++) {
      rowSum += gray[gRow + x];
      integ[currRow + x + 1] = integ[prevRow + x + 1] + rowSum;
    }
  }
  return integ;
}

double _localMean(Int32List integ, int w, int h, int cx, int cy, int half) {
  final stride = w + 1;
  final x1 = math.max(0, cx - half);
  final y1 = math.max(0, cy - half);
  final x2 = math.min(w - 1, cx + half);
  final y2 = math.min(h - 1, cy + half);
  final sum = integ[(y2 + 1) * stride + (x2 + 1)] -
      integ[y1 * stride + (x2 + 1)] -
      integ[(y2 + 1) * stride + x1] +
      integ[y1 * stride + x1];
  final area = (x2 - x1 + 1) * (y2 - y1 + 1);
  return area > 0 ? sum / area : 255.0;
}

double _measureBubbleFillRatio({
  required Uint8List gray,
  required Int32List integral,
  required int w,
  required int h,
  required double cxMm,
  required double cyMm,
  required double radiusMm,
  required List<double>? homography,
  required int winHalf,
  required double adaptiveDelta,
}) {
  var dark = 0;
  var total = 0;
  const steps = 4; // 9x9 circular sampling grid (~49 interior sample points)

  for (var dy = -steps; dy <= steps; dy++) {
    for (var dx = -steps; dx <= steps; dx++) {
      final nx = dx / steps;
      final ny = dy / steps;
      if (nx * nx + ny * ny > 1.0) continue;

      final sxMm = cxMm + nx * radiusMm;
      final syMm = cyMm + ny * radiusMm;
      final pt = _mapMmToPx(sxMm, syMm, w, h, homography);
      final px = pt[0].round();
      final py = pt[1].round();
      if (px < 0 || py < 0 || px >= w || py >= h) continue;

      final lum = gray[py * w + px];
      final mean = _localMean(integral, w, h, px, py, winHalf);
      if (lum < mean - adaptiveDelta) {
        dark++;
      }
      total++;
    }
  }
  return total > 0 ? dark / total : 0.0;
}

List<double> _mapMmToPx(double xMm, double yMm, int w, int h, List<double>? hMat) {
  if (hMat == null) {
    return [
      (xMm / OmrSheetLayoutSpec.pageWidthMm) * w,
      (yMm / OmrSheetLayoutSpec.pageHeightMm) * h,
    ];
  }
  final denom = hMat[6] * xMm + hMat[7] * yMm + 1.0;
  final px = (hMat[0] * xMm + hMat[1] * yMm + hMat[2]) / denom;
  final py = (hMat[3] * xMm + hMat[4] * yMm + hMat[5]) / denom;
  return [px, py];
}

/// Fast quadrant detector for the 4 solid black 8mm x 8mm corner fiducials with geometric sanity checks.
List<List<double>>? _detectCornerFiducials(Uint8List gray, Int32List integ, int w, int h) {
  final estHalf = math.max(4, (w * 0.016).round());
  final bgHalf = estHalf * 3;

  List<double>? findInBox(int x1, int y1, int x2, int y2, double cornerRefX, double cornerRefY) {
    double bestScore = -1e9;
    double bestX = -1;
    double bestY = -1;
    final step = math.max(2, estHalf ~/ 3);
    final diag = math.sqrt(w * w + h * h);

    for (var y = y1; y < y2; y += step) {
      for (var x = x1; x < x2; x += step) {
        final innerMean = _localMean(integ, w, h, x, y, estHalf);
        if (innerMean > 115) continue;
        final outerMean = _localMean(integ, w, h, x, y, bgHalf);
        final contrast = outerMean - innerMean;
        if (contrast <= 48) continue;

        // Reward solid black markers close to the outer paper corner so inner QR finders never win.
        final distNorm = math.sqrt(math.pow(x - cornerRefX, 2) + math.pow(y - cornerRefY, 2)) / diag;
        final score = contrast - (innerMean * 0.25) - (distNorm * 140.0);
        if (score > bestScore) {
          bestScore = score;
          bestX = x.toDouble();
          bestY = y.toDouble();
        }
      }
    }
    if (bestX < 0) return null;

    // Refine centroid using dark pixels relative to local neighborhood (tightened radius avoids border bleed)
    final localBg = _localMean(integ, w, h, bestX.round(), bestY.round(), bgHalf);
    final darkCutoff = math.min(125.0, localBg * 0.65);
    double sumX = 0;
    double sumY = 0;
    var cnt = 0;
    var minX = w;
    var maxX = 0;
    var minY = h;
    var maxY = 0;
    final r = math.max(6, (estHalf * 1.45).round());
    final yStart = math.max(0, bestY.round() - r);
    final yEnd = math.min(h - 1, bestY.round() + r);
    final xStart = math.max(0, bestX.round() - r);
    final xEnd = math.min(w - 1, bestX.round() + r);

    for (var y = yStart; y <= yEnd; y++) {
      final row = y * w;
      for (var x = xStart; x <= xEnd; x++) {
        if (gray[row + x] < darkCutoff) {
          sumX += x;
          sumY += y;
          cnt++;
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    if (cnt <= 10) return [bestX, bestY];
    // Validate square-like aspect ratio so long thin desk edges don't pass as solid 8x8mm markers
    final bw = math.max(1, maxX - minX + 1);
    final bh = math.max(1, maxY - minY + 1);
    final aspect = bw / bh;
    if (aspect < 0.45 || aspect > 2.2) return [bestX, bestY];
    return [sumX / cnt, sumY / cnt];
  }

  // Widened search quadrants (34% W x 30% H) tolerate real smartphone desk margins around A4 sheet
  final tl = findInBox(estHalf, estHalf, (w * 0.34).round(), (h * 0.30).round(), 0, 0);
  final tr = findInBox((w * 0.66).round(), estHalf, w - estHalf, (h * 0.30).round(), w.toDouble(), 0);
  final bl = findInBox(estHalf, (h * 0.70).round(), (w * 0.34).round(), h - estHalf, 0, h.toDouble());
  final br = findInBox(
    (w * 0.66).round(),
    (h * 0.70).round(),
    w - estHalf,
    h - estHalf,
    w.toDouble(),
    h.toDouble(),
  );

  if (tl == null || tr == null || bl == null || br == null) return null;

  // Geometric sanity check: corners must form a non-collapsed sheet quad
  final topW = math.sqrt(math.pow(tr[0] - tl[0], 2) + math.pow(tr[1] - tl[1], 2));
  final botW = math.sqrt(math.pow(br[0] - bl[0], 2) + math.pow(br[1] - bl[1], 2));
  final leftH = math.sqrt(math.pow(bl[0] - tl[0], 2) + math.pow(bl[1] - tl[1], 2));
  final rightH = math.sqrt(math.pow(br[0] - tr[0], 2) + math.pow(br[1] - tr[1], 2));

  if (topW < w * 0.32 || botW < w * 0.32 || leftH < h * 0.32 || rightH < h * 0.32) {
    return null;
  }

  return [tl, tr, bl, br];
}

/// Offline pure-Dart QR decoder operating on the homography-mapped QR box inside `Isolate.run`.
/// Enables 100% offline QR decoding on Windows scanned PDFs/images AND Android gallery photos!
String? _tryDecodeQrFromRoi({
  required Uint8List gray,
  required int w,
  required int h,
  required RectMm qrRectMm,
  required List<double> homography,
}) {
  const padMm = 6.0;
  final corners = <List<double>>[
    _mapMmToPx(qrRectMm.x - padMm, qrRectMm.y - padMm, w, h, homography),
    _mapMmToPx(qrRectMm.x + qrRectMm.width + padMm, qrRectMm.y - padMm, w, h, homography),
    _mapMmToPx(qrRectMm.x - padMm, qrRectMm.y + qrRectMm.height + padMm, w, h, homography),
    _mapMmToPx(
      qrRectMm.x + qrRectMm.width + padMm,
      qrRectMm.y + qrRectMm.height + padMm,
      w,
      h,
      homography,
    ),
  ];

  var minX = w - 1;
  var minY = h - 1;
  var maxX = 0;
  var maxY = 0;
  for (final c in corners) {
    final cx = c[0].round().clamp(0, w - 1);
    final cy = c[1].round().clamp(0, h - 1);
    if (cx < minX) minX = cx;
    if (cx > maxX) maxX = cx;
    if (cy < minY) minY = cy;
    if (cy > maxY) maxY = cy;
  }

  final cw = maxX - minX + 1;
  final ch = maxY - minY + 1;
  if (cw < 24 || ch < 24) return null;

  final pixels = Int32List(cw * ch);
  for (var y = 0; y < ch; y++) {
    final srcRow = (minY + y) * w;
    final dstRow = y * cw;
    for (var x = 0; x < cw; x++) {
      final g = gray[srcRow + minX + x];
      pixels[dstRow + x] = (0xFF << 24) | (g << 16) | (g << 8) | g;
    }
  }

  final reader = zxing.QRCodeReader();
  try {
    final source = zxing.RGBLuminanceSource(cw, ch, pixels);
    final result = reader.decode(zxing.BinaryBitmap(zxing.HybridBinarizer(source)));
    final txt = result.text.trim();
    if (txt.isNotEmpty) return txt;
  } catch (_) {
    try {
      final source = zxing.RGBLuminanceSource(cw, ch, pixels);
      final result = reader.decode(zxing.BinaryBitmap(zxing.GlobalHistogramBinarizer(source)));
      final txt = result.text.trim();
      if (txt.isNotEmpty) return txt;
    } catch (_) {}
  }
  return null;
}

double _measureRectInkDensity({
  required Uint8List gray,
  required int w,
  required int h,
  required double x1Mm,
  required double y1Mm,
  required double x2Mm,
  required double y2Mm,
  required List<double> homography,
}) {
  var dark = 0;
  var total = 0;
  const cols = 16;
  const rows = 8;
  for (var r = 0; r < rows; r++) {
    final ym = y1Mm + ((r + 0.5) / rows) * (y2Mm - y1Mm);
    for (var c = 0; c < cols; c++) {
      final xm = x1Mm + ((c + 0.5) / cols) * (x2Mm - x1Mm);
      final pt = _mapMmToPx(xm, ym, w, h, homography);
      final px = pt[0].round();
      final py = pt[1].round();
      if (px < 0 || py < 0 || px >= w || py >= h) continue;
      if (gray[py * w + px] < 120) dark++;
      total++;
    }
  }
  return total > 0 ? dark / total : 0.0;
}

/// Solve 8x8 projective Homography H mapping src[i] -> dst[i] via Gaussian elimination with partial pivoting.
List<double>? _computeHomography(List<List<double>> src, List<List<double>> dst) {
  final a = List.generate(8, (_) => List<double>.filled(9, 0.0));
  for (var i = 0; i < 4; i++) {
    final sx = src[i][0];
    final sy = src[i][1];
    final dx = dst[i][0];
    final dy = dst[i][1];
    final r1 = i * 2;
    a[r1][0] = sx;
    a[r1][1] = sy;
    a[r1][2] = 1.0;
    a[r1][6] = -dx * sx;
    a[r1][7] = -dx * sy;
    a[r1][8] = dx;

    final r2 = i * 2 + 1;
    a[r2][3] = sx;
    a[r2][4] = sy;
    a[r2][5] = 1.0;
    a[r2][6] = -dy * sx;
    a[r2][7] = -dy * sy;
    a[r2][8] = dy;
  }

  for (var col = 0; col < 8; col++) {
    var pivot = col;
    for (var r = col + 1; r < 8; r++) {
      if (a[r][col].abs() > a[pivot][col].abs()) pivot = r;
    }
    if (a[pivot][col].abs() < 1e-10) return null;
    final tmp = a[col];
    a[col] = a[pivot];
    a[pivot] = tmp;

    final div = a[col][col];
    for (var c = col; c < 9; c++) {
      a[col][c] /= div;
    }
    for (var r = 0; r < 8; r++) {
      if (r == col) continue;
      final factor = a[r][col];
      for (var c = col; c < 9; c++) {
        a[r][c] -= factor * a[col][c];
      }
    }
  }

  return List<double>.generate(8, (i) => a[i][8]);
}
