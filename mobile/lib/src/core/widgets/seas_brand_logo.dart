import 'package:flutter/material.dart';

import '../theme/seas_theme.dart';

enum SeasLogoVariant { onLight, onDark }

/// Geometric Vector Emblem for **SEAS OMR** (*Smart Examination & Assessment System*).
///
/// Renders a crisp institutional exam-sheet badge with:
/// - Navy (`#10283F`) & Secondary Blue (`#1C4963`) structured emblem
/// - 4 precision OMR corner registration dots
/// - Teal (`#20B89A`) optical bubble rows
/// - Gold (`#F2B84B`) precision verification mark
class SeasBrandMark extends StatelessWidget {
  final double size;
  final SeasLogoVariant variant;

  const SeasBrandMark({
    super.key,
    this.size = 44,
    this.variant = SeasLogoVariant.onLight,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _SeasBrandMarkPainter(variant: variant),
      ),
    );
  }
}

/// Complete **SEAS OMR** Commercial Logo Lockup (Mark + Wordmark + Subtitle/Tagline).
class SeasBrandLockup extends StatelessWidget {
  final SeasLogoVariant variant;
  final bool compact;
  final bool showTagline;
  final bool isArabic;

  const SeasBrandLockup({
    super.key,
    this.variant = SeasLogoVariant.onLight,
    this.compact = false,
    this.showTagline = false,
    this.isArabic = true,
  });

  @override
  Widget build(BuildContext context) {
    final titleColor = variant == SeasLogoVariant.onDark ? Colors.white : SeasTheme.navyPrimary;
    final subtitleColor =
        variant == SeasLogoVariant.onDark ? Colors.white70 : SeasTheme.secondaryBlue;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SeasBrandMark(size: compact ? 32 : 48, variant: variant),
        SizedBox(width: compact ? 8 : 12),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'SEAS',
                    style: TextStyle(
                      fontFamily: 'Inter',
                      fontSize: compact ? 16 : 21,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.0,
                      color: titleColor,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: compact ? 5 : 7,
                      vertical: compact ? 1.5 : 2.5,
                    ),
                    decoration: BoxDecoration(
                      color: SeasTheme.tealSecondary,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      'OMR',
                      style: TextStyle(
                        fontFamily: 'Inter',
                        fontSize: compact ? 10 : 12,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                        color: SeasTheme.navyPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              if (!compact) ...[
                const SizedBox(height: 1),
                Text(
                  isArabic
                      ? 'نظام أتمتة الاختبارات والتصحيح الذكي'
                      : 'Smart Examination & Assessment System',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: subtitleColor,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              if (showTagline) ...[
                const SizedBox(height: 3),
                Text(
                  isArabic
                      ? 'من إعداد الاختبار إلى النتيجة، دقة وثقة في كل خطوة.'
                      : 'Exams. Simplified. Results. Trusted.',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: variant == SeasLogoVariant.onDark
                        ? SeasTheme.goldAccent
                        : SeasTheme.tealSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SeasBrandMarkPainter extends CustomPainter {
  final SeasLogoVariant variant;

  const _SeasBrandMarkPainter({required this.variant});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final r = Radius.circular(w * 0.22);

    // 1. Rounded Shield Container with Gradient
    final rect = Rect.fromLTWH(0, 0, w, h);
    final bgPaint = Paint()
      ..shader = LinearGradient(
        colors: variant == SeasLogoVariant.onDark
            ? const [SeasTheme.secondaryBlue, SeasTheme.navyPrimary]
            : const [SeasTheme.navyPrimary, SeasTheme.secondaryBlue],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ).createShader(rect);
    canvas.drawRRect(RRect.fromRectAndRadius(rect, r), bgPaint);

    // Subtle crisp border on dark surfaces
    if (variant == SeasLogoVariant.onDark) {
      final borderPaint = Paint()
        ..color = SeasTheme.tealSecondary.withAlpha(115)
        ..style = PaintingStyle.stroke
        ..strokeWidth = w * 0.03;
      canvas.drawRRect(RRect.fromRectAndRadius(rect.deflate(w * 0.015), r), borderPaint);
    }

    // 2. Four OMR Corner Fiducial Registration Squares
    final anchorPaint = Paint()..color = Colors.white.withAlpha(200);
    final aSize = w * 0.085;
    final aPad = w * 0.13;
    for (final pt in <Offset>[
      Offset(aPad, aPad),
      Offset(w - aPad - aSize, aPad),
      Offset(aPad, h - aPad - aSize),
      Offset(w - aPad - aSize, h - aPad - aSize),
    ]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(pt.dx, pt.dy, aSize, aSize),
          Radius.circular(w * 0.02),
        ),
        anchorPaint,
      );
    }

    // 3. Optical Bubble Grid (2 rows x 3 bubbles, one filled in Teal per row)
    final ringPaint = Paint()
      ..color = Colors.white.withAlpha(165)
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.04;
    final tealFill = Paint()..color = SeasTheme.tealSecondary;

    final rad = w * 0.068;
    final cols = [w * 0.30, w * 0.50, w * 0.70];
    final rows = [h * 0.36, h * 0.56];
    const filledCols = [1, 0];

    for (var ri = 0; ri < rows.length; ri++) {
      for (var ci = 0; ci < cols.length; ci++) {
        final center = Offset(cols[ci], rows[ri]);
        if (filledCols[ri] == ci) {
          canvas.drawCircle(center, rad, tealFill);
        } else {
          canvas.drawCircle(center, rad * 0.85, ringPaint);
        }
      }
    }

    // 4. Gold Precision Verification Accent Checkmark (Bottom-Right)
    final checkPaint = Paint()
      ..color = SeasTheme.goldAccent
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.08
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final path = Path()
      ..moveTo(w * 0.43, h * 0.73)
      ..lineTo(w * 0.53, h * 0.82)
      ..lineTo(w * 0.75, h * 0.62);
    canvas.drawPath(path, checkPaint);
  }

  @override
  bool shouldRepaint(covariant _SeasBrandMarkPainter oldDelegate) =>
      oldDelegate.variant != variant;
}
