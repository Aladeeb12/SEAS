import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persists non-sensitive UI preferences ONLY (locale `ar`/`en` and ThemeMode).
/// Sensitive tokens and session credentials NEVER touch SharedPreferences (`S1` fix).
class AppLocaleNotifier extends StateNotifier<Locale> {
  static const String _key = 'seas_ui_locale';

  AppLocaleNotifier() : super(const Locale('ar'));

  Future<void> loadSaved() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final code = prefs.getString(_key);
      if (code == 'en') {
        state = const Locale('en');
      } else if (code == 'ar') {
        state = const Locale('ar');
      }
    } catch (_) {
      // Keep default Arabic RTL locale in tests or restricted environments.
    }
  }

  Future<void> setLocale(Locale locale) async {
    state = locale;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, locale.languageCode);
    } catch (_) {}
  }

  Future<void> toggleLocale() async {
    final next = state.languageCode == 'ar' ? const Locale('en') : const Locale('ar');
    await setLocale(next);
  }
}

class AppThemeModeNotifier extends StateNotifier<ThemeMode> {
  static const String _key = 'seas_ui_theme_mode';

  AppThemeModeNotifier() : super(ThemeMode.light);

  Future<void> loadSaved() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == 'dark') {
        state = ThemeMode.dark;
      } else if (raw == 'light') {
        state = ThemeMode.light;
      }
    } catch (_) {}
  }

  Future<void> toggleThemeMode() async {
    final next = state == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    state = next;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, next == ThemeMode.dark ? 'dark' : 'light');
    } catch (_) {}
  }
}

final appLocaleProvider = StateNotifierProvider<AppLocaleNotifier, Locale>(
  (ref) => AppLocaleNotifier(),
);

final appThemeModeProvider = StateNotifierProvider<AppThemeModeNotifier, ThemeMode>(
  (ref) => AppThemeModeNotifier(),
);
