import 'package:flutter/material.dart';

/// Semantic Design Tokens for **SEAS OMR** (Light & Dark Modes).
///
/// Palette approved in Phase 2 Rev 5:
/// - Primary Navy:   `#10283F`
/// - Secondary Blue: `#1C4963`
/// - Teal Accent:    `#20B89A`
/// - Accent Gold:    `#F2B84B`
@immutable
class SeasTokens extends ThemeExtension<SeasTokens> {
  final Color primaryNavy;
  final Color secondaryBlue;
  final Color tealAccent;
  final Color goldAccent;
  final Color pageBackground;
  final Color cardSurface;
  final Color cardBorder;
  final Color subtleSurface;
  final Color textPrimary;
  final Color textSecondary;
  final Color success;
  final Color warning;
  final Color danger;
  final Color info;

  const SeasTokens({
    required this.primaryNavy,
    required this.secondaryBlue,
    required this.tealAccent,
    required this.goldAccent,
    required this.pageBackground,
    required this.cardSurface,
    required this.cardBorder,
    required this.subtleSurface,
    required this.textPrimary,
    required this.textSecondary,
    required this.success,
    required this.warning,
    required this.danger,
    required this.info,
  });

  static const SeasTokens light = SeasTokens(
    primaryNavy: Color(0xFF0B1F33),
    secondaryBlue: Color(0xFF163D5C),
    tealAccent: Color(0xFF14B8A6),
    goldAccent: Color(0xFFF59E0B),
    pageBackground: Color(0xFFF3F6FB),
    cardSurface: Color(0xFFFFFFFF),
    cardBorder: Color(0xFFE2E8F0),
    subtleSurface: Color(0xFFEDF2F8),
    textPrimary: Color(0xFF0B192C),
    textSecondary: Color(0xFF52657A),
    success: Color(0xFF10B981),
    warning: Color(0xFFF59E0B),
    danger: Color(0xFFEF4444),
    info: Color(0xFF0EA5E9),
  );

  static const SeasTokens dark = SeasTokens(
    primaryNavy: Color(0xFF081624),
    secondaryBlue: Color(0xFF13314A),
    tealAccent: Color(0xFF2DD4BF),
    goldAccent: Color(0xFFFBBF24),
    pageBackground: Color(0xFF06101B),
    cardSurface: Color(0xFF0E1E2F),
    cardBorder: Color(0xFF1E364F),
    subtleSurface: Color(0xFF15293E),
    textPrimary: Color(0xFFF8FAFC),
    textSecondary: Color(0xFF94A9BF),
    success: Color(0xFF34D399),
    warning: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    info: Color(0xFF38BDF8),
  );

  LinearGradient get heroGradient => LinearGradient(
        colors: [
          primaryNavy,
          secondaryBlue,
          Color.lerp(secondaryBlue, tealAccent, 0.28) ?? secondaryBlue,
        ],
        stops: const [0.0, 0.58, 1.0],
        begin: AlignmentDirectional.topStart,
        end: AlignmentDirectional.bottomEnd,
      );

  @override
  SeasTokens copyWith({
    Color? primaryNavy,
    Color? secondaryBlue,
    Color? tealAccent,
    Color? goldAccent,
    Color? pageBackground,
    Color? cardSurface,
    Color? cardBorder,
    Color? subtleSurface,
    Color? textPrimary,
    Color? textSecondary,
    Color? success,
    Color? warning,
    Color? danger,
    Color? info,
  }) {
    return SeasTokens(
      primaryNavy: primaryNavy ?? this.primaryNavy,
      secondaryBlue: secondaryBlue ?? this.secondaryBlue,
      tealAccent: tealAccent ?? this.tealAccent,
      goldAccent: goldAccent ?? this.goldAccent,
      pageBackground: pageBackground ?? this.pageBackground,
      cardSurface: cardSurface ?? this.cardSurface,
      cardBorder: cardBorder ?? this.cardBorder,
      subtleSurface: subtleSurface ?? this.subtleSurface,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      info: info ?? this.info,
    );
  }

  @override
  SeasTokens lerp(ThemeExtension<SeasTokens>? other, double t) {
    if (other is! SeasTokens) return this;
    return SeasTokens(
      primaryNavy: Color.lerp(primaryNavy, other.primaryNavy, t) ?? primaryNavy,
      secondaryBlue: Color.lerp(secondaryBlue, other.secondaryBlue, t) ?? secondaryBlue,
      tealAccent: Color.lerp(tealAccent, other.tealAccent, t) ?? tealAccent,
      goldAccent: Color.lerp(goldAccent, other.goldAccent, t) ?? goldAccent,
      pageBackground: Color.lerp(pageBackground, other.pageBackground, t) ?? pageBackground,
      cardSurface: Color.lerp(cardSurface, other.cardSurface, t) ?? cardSurface,
      cardBorder: Color.lerp(cardBorder, other.cardBorder, t) ?? cardBorder,
      subtleSurface: Color.lerp(subtleSurface, other.subtleSurface, t) ?? subtleSurface,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t) ?? textPrimary,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t) ?? textSecondary,
      success: Color.lerp(success, other.success, t) ?? success,
      warning: Color.lerp(warning, other.warning, t) ?? warning,
      danger: Color.lerp(danger, other.danger, t) ?? danger,
      info: Color.lerp(info, other.info, t) ?? info,
    );
  }
}

/// Commercial **SEAS OMR** Theme System (Windows Desktop & Android Mobile, Arabic RTL & English LTR).
final class SeasTheme {
  const SeasTheme._();

  // Official Commercial Brand Colors
  static const Color navyPrimary = Color(0xFF10283F);
  static const Color secondaryBlue = Color(0xFF1C4963);
  static const Color tealSecondary = Color(0xFF20B89A);
  static const Color goldAccent = Color(0xFFF2B84B);

  static const Color surfaceLight = Color(0xFFF4F7FA);
  static const Color warningAmber = Color(0xFFD9820B);
  static const Color successGreen = Color(0xFF148F77);
  static const Color dangerRed = Color(0xFFC82828);

  static SeasTokens tokensOf(BuildContext context) {
    return Theme.of(context).extension<SeasTokens>() ?? SeasTokens.light;
  }

  static ThemeData light({
    bool isDesktop = false,
    Locale locale = const Locale('ar'),
  }) {
    return _buildTheme(
      brightness: Brightness.light,
      tokens: SeasTokens.light,
      isDesktop: isDesktop,
      locale: locale,
    );
  }

  static ThemeData dark({
    bool isDesktop = false,
    Locale locale = const Locale('ar'),
  }) {
    return _buildTheme(
      brightness: Brightness.dark,
      tokens: SeasTokens.dark,
      isDesktop: isDesktop,
      locale: locale,
    );
  }

  static ThemeData _buildTheme({
    required Brightness brightness,
    required SeasTokens tokens,
    required bool isDesktop,
    required Locale locale,
  }) {
    final isDark = brightness == Brightness.dark;
    final primaryFont = locale.languageCode == 'en' ? 'Inter' : 'IBMPlexSansArabic';
    final fallbackFonts = locale.languageCode == 'en'
        ? const <String>['IBMPlexSansArabic']
        : const <String>['Inter'];

    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: isDark ? tokens.tealAccent : tokens.primaryNavy,
      onPrimary: isDark ? tokens.primaryNavy : Colors.white,
      primaryContainer: isDark ? tokens.secondaryBlue : const Color(0xFFD9E6F2),
      onPrimaryContainer: isDark ? Colors.white : tokens.primaryNavy,
      secondary: tokens.tealAccent,
      onSecondary: tokens.primaryNavy,
      secondaryContainer: isDark ? const Color(0xFF13443C) : const Color(0xFFDDF6F0),
      onSecondaryContainer: isDark ? const Color(0xFFB5F2E4) : const Color(0xFF0A4D40),
      tertiary: tokens.goldAccent,
      onTertiary: tokens.primaryNavy,
      error: tokens.danger,
      onError: Colors.white,
      surface: tokens.cardSurface,
      onSurface: tokens.textPrimary,
      onSurfaceVariant: tokens.textSecondary,
      outline: tokens.cardBorder,
      outlineVariant: tokens.subtleSurface,
    );

    final baseTextTheme = (isDark ? ThemeData.dark() : ThemeData.light()).textTheme.apply(
          fontFamily: primaryFont,
          fontFamilyFallback: fallbackFonts,
          bodyColor: tokens.textPrimary,
          displayColor: tokens.textPrimary,
        );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      fontFamily: primaryFont,
      fontFamilyFallback: fallbackFonts,
      colorScheme: colorScheme,
      textTheme: baseTextTheme,
      visualDensity: isDesktop ? VisualDensity.compact : VisualDensity.standard,
      scaffoldBackgroundColor: tokens.pageBackground,
      extensions: <ThemeExtension<dynamic>>[tokens],
      appBarTheme: AppBarTheme(
        backgroundColor: tokens.primaryNavy,
        foregroundColor: Colors.white,
        centerTitle: false,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          fontFamily: primaryFont,
          fontFamilyFallback: fallbackFonts,
          fontSize: isDesktop ? 16.5 : 17.5,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: isDark ? 0 : 0.4,
        shadowColor: tokens.primaryNavy.withAlpha(18),
        color: tokens.cardSurface,
        surfaceTintColor: Colors.transparent,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: tokens.cardBorder.withAlpha(isDark ? 180 : 210)),
        ),
      ),
      tabBarTheme: TabBarThemeData(
        indicatorSize: TabBarIndicatorSize.tab,
        dividerColor: Colors.transparent,
        labelColor: isDark ? tokens.primaryNavy : Colors.white,
        unselectedLabelColor: tokens.textSecondary,
        labelStyle: TextStyle(
          fontFamily: primaryFont,
          fontFamilyFallback: fallbackFonts,
          fontWeight: FontWeight.w700,
          fontSize: 13,
        ),
        unselectedLabelStyle: TextStyle(
          fontFamily: primaryFont,
          fontFamilyFallback: fallbackFonts,
          fontWeight: FontWeight.w600,
          fontSize: 13,
        ),
        indicator: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: isDark ? tokens.tealAccent : tokens.primaryNavy,
        ),
        indicatorPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: tokens.cardSurface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: tokens.tealAccent.withAlpha(isDark ? 45 : 35),
        height: 68,
        labelTextStyle: WidgetStateProperty.resolveWith<TextStyle>((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontFamily: primaryFont,
            fontFamilyFallback: fallbackFonts,
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected
                ? (isDark ? tokens.tealAccent : tokens.primaryNavy)
                : tokens.textSecondary,
          );
        }),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: isDark ? tokens.tealAccent : tokens.primaryNavy,
          foregroundColor: isDark ? tokens.primaryNavy : Colors.white,
          elevation: 0,
          padding: EdgeInsets.symmetric(
            horizontal: isDesktop ? 20 : 18,
            vertical: isDesktop ? 13 : 14,
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
          textStyle: TextStyle(
            fontFamily: primaryFont,
            fontFamilyFallback: fallbackFonts,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: isDark ? tokens.tealAccent : tokens.primaryNavy,
          side: BorderSide(color: tokens.cardBorder, width: 1.2),
          padding: EdgeInsets.symmetric(
            horizontal: isDesktop ? 18 : 16,
            vertical: isDesktop ? 12 : 13,
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
          textStyle: TextStyle(
            fontFamily: primaryFont,
            fontFamilyFallback: fallbackFonts,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? tokens.subtleSurface.withAlpha(180) : Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: tokens.cardBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: tokens.cardBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: tokens.tealAccent, width: 1.8),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: tokens.subtleSurface,
        selectedColor: tokens.tealAccent.withAlpha(isDark ? 65 : 42),
        side: BorderSide(color: tokens.cardBorder),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        labelStyle: TextStyle(
          fontFamily: primaryFont,
          fontFamilyFallback: fallbackFonts,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: tokens.textPrimary,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      dividerTheme: DividerThemeData(color: tokens.cardBorder, thickness: 1),
      dataTableTheme: DataTableThemeData(
        headingRowColor: WidgetStatePropertyAll<Color>(tokens.subtleSurface),
        headingTextStyle: TextStyle(
          fontFamily: primaryFont,
          fontFamilyFallback: fallbackFonts,
          fontWeight: FontWeight.w700,
          color: tokens.textPrimary,
          fontSize: 13,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: tokens.cardSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      ),
    );
  }
}
