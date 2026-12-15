import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';

/// Options for synthesizing a realistic A4 OMR test image for automated verification
/// and on-device diagnostic calibration.
class SyntheticSheetOptions {
  final OmrSheetLayoutSpec layoutSpec;
  final List<SheetQuestionSpec> questions;

  /// Map of 1-based questionNumber -> list of marked option keys (e.g. `['2']`, `[]` for BLANK, `['1','3']` for DOUBLE_MARK).
  final Map<int, List<String>> markedAnswers;

  /// Optional 6-digit academic number to shade when `layoutSpec.identityMode == studentIdBubbleGrid`.
  final String? shadedStudentId;

  /// Optional version code (`A`, `B`, `C`, `D`) to shade when `layoutSpec.identityMode == studentIdBubbleGrid`.
  final String? shadedVersionCode;

  /// Pixels per millimeter for the base A4 raster (e.g. `4.0` => `840 x 1188` px).
  final double pxPerMm;

  /// Simulate a dark diagonal hand shadow across half of the sheet to test Adaptive Thresholding.
  final bool applyHandShadow;

  /// Simulate camera perspective tilt & border padding to test 4-Corner Fiducials + 8x8 Homography.
  final bool applyPerspectiveSkew;

  /// Omit the bottom-right fiducial marker to verify missing-corner error handling.
  final bool omitBottomRightFiducial;

  const SyntheticSheetOptions({
    required this.layoutSpec,
    required this.questions,
    required this.markedAnswers,
    this.shadedStudentId,
    this.shadedVersionCode,
    this.pxPerMm = 4.0,
    this.applyHandShadow = false,
    this.applyPerspectiveSkew = false,
    this.omitBottomRightFiducial = false,
  });
}

/// Renders realistic synthetic A4 OMR sheet PNG images off the UI thread for testing & diagnostics.
final class SyntheticSheetRenderer {
  const SyntheticSheetRenderer._();

  static Future<Uint8List> renderPngAsync(SyntheticSheetOptions options) {
    return Isolate.run(() => renderPngSync(options));
  }

  static Uint8List renderPngSync(SyntheticSheetOptions options) {
    final spec = options.layoutSpec;
    final ppm = options.pxPerMm;
    final w = (OmrSheetLayoutSpec.pageWidthMm * ppm).round();
    final h = (OmrSheetLayoutSpec.pageHeightMm * ppm).round();

    final canvas = img.Image(width: w, height: h);
    img.fill(canvas, color: img.ColorRgb8(248, 248, 246)); // Natural paper white

    final black = img.ColorRgb8(12, 12, 12);
    final pencilDark = img.ColorRgb8(28, 28, 32);
    final outlineGray = img.ColorRgb8(140, 150, 165);

    // 1. Draw the 4 corner 8x8mm solid black fiducials
    final fids = spec.fiducialRectsMm;
    for (var i = 0; i < fids.length; i++) {
      if (i == 3 && options.omitBottomRightFiducial) continue;
      final r = fids[i];
      img.fillRect(
        canvas,
        x1: (r.x * ppm).round(),
        y1: (r.y * ppm).round(),
        x2: (r.right * ppm).round(),
        y2: (r.bottom * ppm).round(),
        color: black,
      );
    }

    // 2. If Student ID Bubble Grid mode, draw all 6x10 bubbles & shade requested digits + version
    if (spec.identityMode == SheetIdentityMode.studentIdBubbleGrid) {
      final grid = spec.studentIdGrid;
      final idRadiusPx = math.max(3, (grid.bubbleRadiusMm * ppm).round());
      final idDigits = options.shadedStudentId ?? '';

      for (var col = 0; col < grid.digitColumns; col++) {
        final expectedDigit = col < idDigits.length ? int.tryParse(idDigits[col]) : null;
        for (var digit = 0; digit <= 9; digit++) {
          final c = grid.digitBubbleCenter(col, digit);
          final cx = (c.x * ppm).round();
          final cy = (c.y * ppm).round();
          img.drawCircle(canvas, x: cx, y: cy, radius: idRadiusPx, color: outlineGray);
          if (expectedDigit == digit) {
            img.fillCircle(
              canvas,
              x: cx,
              y: cy,
              radius: math.max(2, (idRadiusPx * 0.90).round()),
              color: pencilDark,
            );
          }
        }
      }

      final verRadiusPx = math.max(4, (grid.versionBubbleRadiusMm * ppm).round());
      for (var vIdx = 0; vIdx < grid.versionCodes.length; vIdx++) {
        final c = grid.versionBubbleCenter(vIdx);
        final cx = (c.x * ppm).round();
        final cy = (c.y * ppm).round();
        img.drawCircle(canvas, x: cx, y: cy, radius: verRadiusPx, color: outlineGray);
        if (options.shadedVersionCode != null &&
            grid.versionCodes[vIdx] == options.shadedVersionCode!.toUpperCase()) {
          img.fillCircle(
            canvas,
            x: cx,
            y: cy,
            radius: math.max(3, (verRadiusPx * 0.90).round()),
            color: pencilDark,
          );
        }
      }
    }

    // 3. Draw answer bubbles and shade student marks
    final bubbleRadiusPx = math.max(5, (spec.bubbleRadiusMm * ppm).round());
    final fillRadiusPx = math.max(4, (bubbleRadiusPx * 0.90).round());

    for (var i = 0; i < options.questions.length; i++) {
      final q = options.questions[i];
      final keys = q.type.optionKeys;
      final marks = options.markedAnswers[q.questionNumber] ?? const <String>[];

      for (var optIdx = 0; optIdx < keys.length; optIdx++) {
        final center = spec.answerBubbleCenterMm(i, optIdx);
        final cx = (center.x * ppm).round();
        final cy = (center.y * ppm).round();
        img.drawCircle(canvas, x: cx, y: cy, radius: bubbleRadiusPx, color: outlineGray);
        if (marks.contains(keys[optIdx])) {
          img.fillCircle(canvas, x: cx, y: cy, radius: fillRadiusPx, color: pencilDark);
        }
      }
    }

    var resultImg = canvas;

    // 4. Optional perspective skew + desk margin (simulates handheld smartphone photo!)
    if (options.applyPerspectiveSkew) {
      resultImg = _warpPerspectiveToDeskPhoto(resultImg);
    }

    // 5. Optional heavy diagonal hand shadow (darkens lower-right region by ~45%)
    if (options.applyHandShadow) {
      final sw = resultImg.width;
      final sh = resultImg.height;
      for (var y = 0; y < sh; y++) {
        for (var x = 0; x < sw; x++) {
          final diagFactor = ((x / sw) * 0.65 + (y / sh) * 0.65 - 0.50).clamp(0.0, 1.0);
          if (diagFactor > 0.05) {
            final shade = 1.0 - (diagFactor * 0.48);
            final px = resultImg.getPixel(x, y);
            resultImg.setPixelRgb(
              x,
              y,
              (px.r * shade).round().clamp(0, 255),
              (px.g * shade).round().clamp(0, 255),
              (px.b * shade).round().clamp(0, 255),
            );
          }
        }
      }
    }

    return Uint8List.fromList(img.encodePng(resultImg));
  }

  /// Warps the canonical A4 sheet onto a slightly tilted trapezoid inside a wooden desk margin.
  static img.Image _warpPerspectiveToDeskPhoto(img.Image src) {
    final sw = src.width;
    final sh = src.height;
    final outW = (sw * 1.12).round();
    final outH = (sh * 1.12).round();
    final out = img.Image(width: outW, height: outH);
    img.fill(out, color: img.ColorRgb8(185, 175, 165)); // Desk surface background

    // Destination quad inside outW x outH with realistic keystone tilt & ~3° rotation
    final dstQuad = <List<double>>[
      [outW * 0.08, outH * 0.06], // TL
      [outW * 0.94, outH * 0.04], // TR
      [outW * 0.04, outH * 0.95], // BL
      [outW * 0.92, outH * 0.92], // BR
    ];
    final srcQuad = <List<double>>[
      [0.0, 0.0],
      [sw - 1.0, 0.0],
      [0.0, sh - 1.0],
      [sw - 1.0, sh - 1.0],
    ];

    // Inverse Homography: dst(x, y) -> src(u, v) for artifact-free backward sampling
    final invH = _solveHomography(dstQuad, srcQuad);
    if (invH == null) return src;

    for (var y = 0; y < outH; y++) {
      for (var x = 0; x < outW; x++) {
        final denom = invH[6] * x + invH[7] * y + 1.0;
        final u = (invH[0] * x + invH[1] * y + invH[2]) / denom;
        final v = (invH[3] * x + invH[4] * y + invH[5]) / denom;
        final ui = u.round();
        final vi = v.round();
        if (ui >= 0 && ui < sw && vi >= 0 && vi < sh) {
          final p = src.getPixel(ui, vi);
          out.setPixelRgb(x, y, p.r.toInt(), p.g.toInt(), p.b.toInt());
        }
      }
    }
    return out;
  }

  static List<double>? _solveHomography(List<List<double>> src, List<List<double>> dst) {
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
}
