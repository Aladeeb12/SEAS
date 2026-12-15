import 'package:flutter/material.dart';

/// Unified Arabic RTL Material 3 Theme for Mobile & Desktop (Windows / Linux).
final class SeasTheme {
  const SeasTheme._();

  static const Color navyPrimary = Color(0xFF1B365D);
  static const Color tealSecondary = Color(0xFF0D9488);
  static const Color surfaceLight = Color(0xFFF8FAFC);
  static const Color warningAmber = Color(0xFFD97706);
  static const Color successGreen = Color(0xFF059669);
  static const Color dangerRed = Color(0xFFDC2626);

  static ThemeData light({bool isDesktop = false}) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: navyPrimary,
      primary: navyPrimary,
      secondary: tealSecondary,
      surface: Colors.white,
    );

    return ThemeData(
      useMaterial3: true,
      fontFamily: 'SeasArabic',
      colorScheme: colorScheme,
      visualDensity: isDesktop ? VisualDensity.compact : VisualDensity.standard,
      scaffoldBackgroundColor: surfaceLight,
      appBarTheme: const AppBarTheme(
        backgroundColor: navyPrimary,
        foregroundColor: Colors.white,
        centerTitle: true,
        elevation: 0,
      ),
      cardTheme: CardThemeData(
        elevation: 1,
        color: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
    );
  }
}
