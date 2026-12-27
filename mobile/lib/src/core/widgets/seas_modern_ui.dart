import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/seas_theme.dart';

/// SEAS OMR Design System v2.0 — Modern Commercial Visual Component Kit.
///
/// Provides elevated mesh-gradient hero cards, glowing radial gauges, interactive
/// executive KPI tiles, status pills, section headers, and a native-grade floating
/// mobile bottom navigation dock shared across Android Mobile & Windows Desktop.

/// Deep multi-stop executive hero banner with subtle geometric light arcs.
class SeasHeroBanner extends StatelessWidget {
  final Widget leading;
  final String title;
  final String subtitle;
  final String? accentNote;
  final Widget? trailing;
  final Widget? bottomContent;
  final EdgeInsetsGeometry padding;

  const SeasHeroBanner({
    super.key,
    required this.leading,
    required this.title,
    required this.subtitle,
    this.accentNote,
    this.trailing,
    this.bottomContent,
    this.padding = const EdgeInsets.all(20),
  });

  @override
  Widget build(BuildContext context) {
    final tokens = SeasTheme.tokensOf(context);
    return Container(
      decoration: BoxDecoration(
        gradient: tokens.heroGradient,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: tokens.primaryNavy.withAlpha(48),
            blurRadius: 22,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Stack(
          children: [
            Positioned.directional(
              textDirection: Directionality.of(context),
              end: -36,
              top: -42,
              child: Container(
                width: 150,
                height: 150,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: tokens.tealAccent.withAlpha(36),
                ),
              ),
            ),
            Positioned.directional(
              textDirection: Directionality.of(context),
              start: -28,
              bottom: -54,
              child: Container(
                width: 135,
                height: 135,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: tokens.goldAccent.withAlpha(24),
                ),
              ),
            ),
            Padding(
              padding: padding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      leading,
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.2,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              subtitle,
                              style: TextStyle(
                                color: Colors.white.withAlpha(210),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (accentNote != null) ...[
                              const SizedBox(height: 5),
                              Text(
                                accentNote!,
                                style: const TextStyle(
                                  color: SeasTheme.goldAccent,
                                  fontSize: 11.8,
                                  fontWeight: FontWeight.w700,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (trailing != null) ...[
                        const SizedBox(width: 8),
                        trailing!,
                      ],
                    ],
                  ),
                  if (bottomContent != null) ...[
                    const SizedBox(height: 16),
                    bottomContent!,
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Executive KPI metric card with glowing icon halo, bold value, and optional action.
class SeasMetricTile extends StatelessWidget {
  final String label;
  final String value;
  final String? sublabel;
  final IconData icon;
  final Color accentColor;
  final VoidCallback? onTap;
  final double? width;

  const SeasMetricTile({
    super.key,
    required this.label,
    required this.value,
    this.sublabel,
    required this.icon,
    required this.accentColor,
    this.onTap,
    this.width,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = SeasTheme.tokensOf(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final card = Container(
      width: width,
      decoration: BoxDecoration(
        color: tokens.cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: tokens.cardBorder.withAlpha(isDark ? 185 : 220)),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: tokens.primaryNavy.withAlpha(11),
                  blurRadius: 14,
                  offset: const Offset(0, 5),
                ),
              ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.all(15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            accentColor.withAlpha(isDark ? 65 : 36),
                            accentColor.withAlpha(isDark ? 35 : 18),
                          ],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(icon, color: accentColor, size: 20),
                    ),
                    const Spacer(),
                    if (onTap != null)
                      Icon(
                        Icons.arrow_forward_ios_rounded,
                        size: 13,
                        color: tokens.textSecondary.withAlpha(140),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w800,
                    color: tokens.textPrimary,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w600,
                    color: tokens.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (sublabel != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    sublabel!,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: accentColor,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return card;
  }
}

/// Custom-painted glowing circular progress gauge for Collection %, Pass Rate %, and Attendance %.
class SeasCircularGauge extends StatelessWidget {
  final double progress; // 0.0 .. 1.0
  final String centerLabel;
  final String caption;
  final Color color;
  final double size;

  const SeasCircularGauge({
    super.key,
    required this.progress,
    required this.centerLabel,
    required this.caption,
    required this.color,
    this.size = 76,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = SeasTheme.tokensOf(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: size,
          height: size,
          child: CustomPaint(
            painter: _RadialGaugePainter(
              progress: progress.clamp(0.0, 1.0),
              trackColor: tokens.subtleSurface,
              fillColor: color,
              strokeWidth: 7.5,
            ),
            child: Center(
              child: Text(
                centerLabel,
                style: TextStyle(
                  fontSize: size * 0.21,
                  fontWeight: FontWeight.w800,
                  color: tokens.textPrimary,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          caption,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: tokens.textSecondary,
          ),
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }
}

class _RadialGaugePainter extends CustomPainter {
  final double progress;
  final Color trackColor;
  final Color fillColor;
  final double strokeWidth;

  const _RadialGaugePainter({
    required this.progress,
    required this.trackColor,
    required this.fillColor,
    required this.strokeWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;
    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    canvas.drawCircle(center, radius, trackPaint);

    if (progress > 0.001) {
      final fillPaint = Paint()
        ..color = fillColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round;

      final rect = Rect.fromCircle(center: center, radius: radius);
      canvas.drawArc(rect, -math.pi / 2, 2 * math.pi * progress, false, fillPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _RadialGaugePainter old) =>
      old.progress != progress || old.fillColor != fillColor || old.trackColor != trackColor;
}

/// Crisp section heading with a vertical accent pill and optional trailing action.
class SeasSectionHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? trailing;

  const SeasSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = SeasTheme.tokensOf(context);
    return Row(
      children: [
        Container(
          width: 4,
          height: subtitle != null ? 28 : 18,
          decoration: BoxDecoration(
            color: tokens.tealAccent,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w800,
                  color: tokens.textPrimary,
                ),
              ),
              if (subtitle != null)
                Text(
                  subtitle!,
                  style: TextStyle(fontSize: 11.8, color: tokens.textSecondary),
                ),
            ],
          ),
        ),
        if (trailing != null) trailing!,
      ],
    );
  }
}

/// Modern tinted status pill badge.
class SeasStatusPill extends StatelessWidget {
  final String label;
  final Color color;
  final IconData? icon;

  const SeasStatusPill({
    super.key,
    required this.label,
    required this.color,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withAlpha(28),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withAlpha(80)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
          ] else ...[
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(shape: BoxShape.circle, color: color),
            ),
            const SizedBox(width: 6),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11.2,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// Native-grade floating bottom navigation dock for Android Mobile (NOT a desktop rail!).
class SeasMobileDockItem {
  final String keyId;
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final int badgeCount;

  const SeasMobileDockItem({
    required this.keyId,
    required this.label,
    required this.icon,
    required this.selectedIcon,
    this.badgeCount = 0,
  });
}

class SeasFloatingMobileDock extends StatelessWidget {
  final List<SeasMobileDockItem> items;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  const SeasFloatingMobileDock({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = SeasTheme.tokensOf(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF0E2136) : Colors.white,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: tokens.cardBorder.withAlpha(isDark ? 160 : 210)),
          boxShadow: [
            BoxShadow(
              color: tokens.primaryNavy.withAlpha(isDark ? 90 : 28),
              blurRadius: 20,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            for (var i = 0; i < items.length; i++)
              Expanded(
                child: _DockButton(
                  item: items[i],
                  selected: i == selectedIndex,
                  tokens: tokens,
                  isDark: isDark,
                  onTap: () => onSelect(i),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _DockButton extends StatelessWidget {
  final SeasMobileDockItem item;
  final bool selected;
  final SeasTokens tokens;
  final bool isDark;
  final VoidCallback onTap;

  const _DockButton({
    required this.item,
    required this.selected,
    required this.tokens,
    required this.isDark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final activeColor = isDark ? tokens.tealAccent : tokens.primaryNavy;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? (isDark ? tokens.tealAccent.withAlpha(32) : tokens.primaryNavy.withAlpha(18))
              : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Badge(
              isLabelVisible: item.badgeCount > 0,
              label: Text('${item.badgeCount}', style: const TextStyle(fontSize: 9.5)),
              child: Icon(
                selected ? item.selectedIcon : item.icon,
                size: 22,
                color: selected ? activeColor : tokens.textSecondary,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                color: selected ? activeColor : tokens.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Modern centered empty state with luminous icon halo.
class SeasModernEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? action;

  const SeasModernEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = SeasTheme.tokensOf(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 74,
              height: 74,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  colors: [
                    tokens.tealAccent.withAlpha(42),
                    tokens.primaryNavy.withAlpha(18),
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
              child: Icon(icon, size: 34, color: tokens.primaryNavy),
            ),
            const SizedBox(height: 14),
            Text(
              title,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: tokens.textPrimary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              style: TextStyle(fontSize: 13, color: tokens.textSecondary),
              textAlign: TextAlign.center,
            ),
            if (action != null) ...[
              const SizedBox(height: 16),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}
