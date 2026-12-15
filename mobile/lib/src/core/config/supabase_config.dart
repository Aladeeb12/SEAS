/// Compile-time Supabase environment configuration supplied via `--dart-define-from-file=.env`.
/// Never embeds service_role keys or secrets inside source code.
final class SupabaseEnvConfig {
  const SupabaseEnvConfig._();

  static const String url = String.fromEnvironment('SUPABASE_URL');
  static const String publishableKey = String.fromEnvironment('SUPABASE_ANON_KEY');
  static const String sheetsBucket = String.fromEnvironment(
    'SUPABASE_SHEETS_BUCKET',
    defaultValue: 'exam-sheets',
  );

  static bool get isConfigured => url.trim().isNotEmpty && publishableKey.trim().isNotEmpty;
}
