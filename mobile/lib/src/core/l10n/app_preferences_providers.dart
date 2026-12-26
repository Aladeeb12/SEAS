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

/// Customizable institutional schedule preferences (grants schools full operational
/// freedom over active workdays and daily periods without hardcoded constraints).
class SchoolScheduleConfig {
  /// 0=Sat, 1=Sun, 2=Mon, 3=Tue, 4=Wed, 5=Thu, 6=Fri
  final List<int> workDays;
  final int periodsPerDay;

  const SchoolScheduleConfig({
    this.workDays = const <int>[0, 1, 2, 3, 4, 5],
    this.periodsPerDay = 7,
  });

  SchoolScheduleConfig copyWith({List<int>? workDays, int? periodsPerDay}) => SchoolScheduleConfig(
        workDays: workDays ?? this.workDays,
        periodsPerDay: periodsPerDay ?? this.periodsPerDay,
      );
}

class SchoolScheduleConfigNotifier extends StateNotifier<SchoolScheduleConfig> {
  static const String _daysKey = 'seas_schedule_workdays';
  static const String _periodsKey = 'seas_schedule_periods';

  SchoolScheduleConfigNotifier() : super(const SchoolScheduleConfig()) {
    loadSaved();
  }

  Future<void> loadSaved() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final daysRaw = prefs.getString(_daysKey);
      final periods = prefs.getInt(_periodsKey);
      List<int>? parsedDays;
      if (daysRaw != null && daysRaw.isNotEmpty) {
        parsedDays = daysRaw
            .split(',')
            .map((e) => int.tryParse(e.trim()))
            .whereType<int>()
            .where((d) => d >= 0 && d <= 6)
            .toList();
      }
      state = SchoolScheduleConfig(
        workDays: (parsedDays != null && parsedDays.isNotEmpty) ? parsedDays : state.workDays,
        periodsPerDay: (periods != null && periods >= 4 && periods <= 10) ? periods : state.periodsPerDay,
      );
    } catch (_) {}
  }

  Future<void> updateConfig({List<int>? workDays, int? periodsPerDay}) async {
    final nextDays = (workDays != null && workDays.isNotEmpty) ? (List<int>.from(workDays)..sort()) : state.workDays;
    final nextPeriods =
        (periodsPerDay != null && periodsPerDay >= 4 && periodsPerDay <= 10) ? periodsPerDay : state.periodsPerDay;
    state = SchoolScheduleConfig(workDays: nextDays, periodsPerDay: nextPeriods);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_daysKey, nextDays.join(','));
      await prefs.setInt(_periodsKey, nextPeriods);
    } catch (_) {}
  }
}

final schoolScheduleConfigProvider =
    StateNotifierProvider<SchoolScheduleConfigNotifier, SchoolScheduleConfig>(
  (ref) => SchoolScheduleConfigNotifier(),
);
