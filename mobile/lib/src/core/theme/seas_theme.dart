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
    primaryNavy: Color(0xFF10283F),
    secondaryBlue: Color(0xFF1C4963),
    tealAccent: Color(0xFF20B89A),
    goldAccent: Color(0xFFF2B84B),
    pageBackground: Color(0xFFF4F7FA),
    cardSurface: Color(0xFFFFFFFF),
    cardBorder: Color(0xFFDCE5EE),
    subtleSurface: Color(0xFFEBF2F7),
    textPrimary: Color(0xFF0F2233),
    textSecondary: Color(0xFF4A6075),
    success: Color(0xFF148F77),
    warning: Color(0xFFD9820B),
    danger: Color(0xFFC82828),
    info: Color(0xFF1C4963),
  );

  static const SeasTokens dark = SeasTokens(
    primaryNavy: Color(0xFF10283F),
    secondaryBlue: Color(0xFF1C4963),
    tealAccent: Color(0xFF20B89A),
    goldAccent: Color(0xFFF2B84B),
    pageBackground: Color(0xFF0A1926),
    cardSurface: Color(0xFF12273B),
    cardBorder: Color(0xFF23405B),
    subtleSurface: Color(0xFF18344E),
    textPrimary: Color(0xFFF1F5F9),
    textSecondary: Color(0xFFA6BDD1),
    success: Color(0xFF26C9A8),
    warning: Color(0xFFF2B84B),
    danger: Color(0xFFEF5350),
    info: Color(0xFF56B4E9),
  );

  LinearGradient get heroGradient => LinearGradient(
        colors: [primaryNavy, secondaryBlue],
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
        elevation: isDark ? 0 : 0.6,
        color: tokens.cardSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: tokens.cardBorder),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: isDark ? tokens.tealAccent : tokens.primaryNavy,
          foregroundColor: isDark ? tokens.primaryNavy : Colors.white,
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
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: isDark ? tokens.tealAccent : tokens.primaryNavy,
          side: BorderSide(color: tokens.cardBorder),
          padding: EdgeInsets.symmetric(
            horizontal: isDesktop ? 16 : 14,
            vertical: isDesktop ? 11 : 12,
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? tokens.subtleSurface : Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: tokens.cardBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: tokens.cardBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: tokens.tealAccent, width: 1.8),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: tokens.subtleSurface,
        selectedColor: tokens.tealAccent.withAlpha(50),
        side: BorderSide(color: tokens.cardBorder),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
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
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 72,
        backgroundColor: tokens.cardSurface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: tokens.tealAccent.withAlpha(34),
        labelTextStyle: WidgetStateProperty.resolveWith<TextStyle?>(
          (states) => TextStyle(
            fontFamily: primaryFont,
            fontFamilyFallback: fallbackFonts,
            fontSize: 11.5,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
            color: states.contains(WidgetState.selected)
                ? (isDark ? tokens.tealAccent : tokens.primaryNavy)
                : tokens.textSecondary,
          ),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: tokens.cardSurface,
        indicatorColor: tokens.tealAccent.withAlpha(34),
        selectedIconTheme: IconThemeData(
          color: isDark ? tokens.tealAccent : tokens.primaryNavy,
        ),
        unselectedIconTheme: IconThemeData(color: tokens.textSecondary),
        selectedLabelTextStyle: TextStyle(
          fontFamily: primaryFont,
          fontFamilyFallback: fallbackFonts,
          fontWeight: FontWeight.w700,
          color: tokens.textPrimary,
        ),
      ),
    );
  }
}
