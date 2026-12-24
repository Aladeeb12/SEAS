import 'package:flutter/material.dart';

import '../theme/seas_theme.dart';

enum SeasLogoVariant { onLight, onDark }

/// Modern precision mark for **SEAS OMR** (*Smart Examination & Assessment System*).
///
/// Renders a friendly, modern answer-sheet and verification symbol with:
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
    final scale = size.width / 100;
    canvas.save();
    canvas.scale(scale);

    final outer = RRect.fromRectAndRadius(
      const Rect.fromLTWH(1.5, 1.5, 97, 97),
      const Radius.circular(27),
    );

    // A calm, confident navy-to-blue foundation with a subtle teal edge.
    final background = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF1C4963), Color(0xFF10283F)],
      ).createShader(const Rect.fromLTWH(0, 0, 100, 100));
    canvas.drawRRect(outer, background);

    final edge = Paint()
      ..color = SeasTheme.tealSecondary.withAlpha(variant == SeasLogoVariant.onDark ? 190 : 90)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(3, 3, 94, 94), const Radius.circular(24)),
      edge,
    );

    // A clean answer-sheet silhouette.
    final sheet = Path()
      ..moveTo(29, 18)
      ..lineTo(59, 18)
      ..lineTo(73, 32)
      ..lineTo(73, 70)
      ..quadraticBezierTo(73, 76, 67, 76)
      ..lineTo(29, 76)
      ..quadraticBezierTo(23, 76, 23, 70)
      ..lineTo(23, 24)
      ..quadraticBezierTo(23, 18, 29, 18)
      ..close();

    canvas.drawPath(
      sheet,
      Paint()..color = Colors.white.withAlpha(variant == SeasLogoVariant.onDark ? 255 : 245),
    );

    // Folded page corner.
    final fold = Path()
      ..moveTo(59, 18)
      ..lineTo(59, 29)
      ..quadraticBezierTo(59, 32, 62, 32)
      ..lineTo(73, 32)
      ..close();
    canvas.drawPath(fold, Paint()..color = const Color(0xFFDDEAEF));

    // OMR answer rows: three crisp rings and a single selected response.
    final linePaint = Paint()
      ..color = const Color(0xFFB8C9D4)
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    final ringPaint = Paint()
      ..color = const Color(0xFF7891A2)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.1;
    final selectedPaint = Paint()..color = SeasTheme.tealSecondary;

    for (var row = 0; row < 3; row++) {
      final y = 42.0 + row * 10;
      canvas.drawLine(32.0 == 32 ? Offset(32, y) : Offset.zero, Offset(42, y), linePaint);
      for (var col = 0; col < 3; col++) {
        final center = Offset(49 + col * 9.5, y);
        if (row == 1 && col == 1) {
          canvas.drawCircle(center, 3.2, selectedPaint);
        } else {
          canvas.drawCircle(center, 3.1, ringPaint);
        }
      }
    }

    // Verification seal overlapping the sheet corner.
    canvas.drawCircle(const Offset(70, 70), 16, Paint()..color = SeasTheme.goldAccent);
    final check = Path()
      ..moveTo(62.5, 70)
      ..lineTo(67.5, 75)
      ..lineTo(77.5, 64.5);
    canvas.drawPath(
      check,
      Paint()
        ..color = SeasTheme.navyPrimary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SeasBrandMarkPainter oldDelegate) =>
      oldDelegate.variant != variant;
}
