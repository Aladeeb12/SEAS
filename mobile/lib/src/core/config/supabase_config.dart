/// Supabase environment configuration with safe public publishable defaults
/// (strictly protected by PostgreSQL Row-Level Security policies on `seas-omr`).
/// Can be overridden at build time via `--dart-define-from-file=.env`.
final class SupabaseEnvConfig {
  const SupabaseEnvConfig._();

  static const String url = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://unoqmiqsuuzwowxpdvab.supabase.co',
  );

  static const String publishableKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_QEY04Go7LUiYfhTfnG-xug_BS-SYua2',
  );

  static const String sheetsBucket = String.fromEnvironment(
    'SUPABASE_SHEETS_BUCKET',
    defaultValue: 'exam-sheets',
  );

  static bool get isConfigured => url.trim().isNotEmpty && publishableKey.trim().isNotEmpty;
}
