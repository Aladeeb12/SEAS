import '../l10n/seas_strings.dart';

/// Converts raw technical exceptions (network, HTTP, SQL, Dart StateError) into
/// polite, clear commercial messages in Arabic or English for school users.
///
/// Never exposes internal infrastructure names (Supabase, Drift, PostgREST, SQL,
/// stack traces, or raw URLs) to end users.
final class UserFriendlyErrors {
  const UserFriendlyErrors._();

  static String format(Object error, {required bool isArabic}) {
    var raw = error.toString().trim();
    for (final prefix in const <String>[
      'Exception: ',
      'Bad state: ',
      'StateError: ',
      'FormatException: ',
    ]) {
      if (raw.startsWith(prefix)) {
        raw = raw.substring(prefix.length).trim();
      }
    }

    final lower = raw.toLowerCase();

    // Already a clean Arabic domain message without internal engine leaks
    if (_containsArabic(raw) && !_containsTechnicalLeak(lower)) {
      return raw;
    }

    // Network / connectivity errors
    if (lower.contains('socketexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('clientexception') ||
        lower.contains('connection refused') ||
        lower.contains('network is unreachable') ||
        lower.contains('timed out') ||
        lower.contains('timeout')) {
      return isArabic
          ? 'تعذر الاتصال بالخادم حالياً. تحقق من اتصال الإنترنت وحاول مرة أخرى.'
          : 'Unable to reach the server right now. Please check your internet connection and try again.';
    }

    // Auth / credentials
    if (lower.contains('invalid login credentials') ||
        lower.contains('invalid_grant') ||
        lower.contains('wrong password') ||
        lower.contains('[401]')) {
      return isArabic
          ? 'بيانات الدخول غير صحيحة. تأكد من البريد الإلكتروني وكلمة المرور.'
          : 'Invalid credentials. Please verify your email and password.';
    }

    if (lower.contains('[403]') ||
        lower.contains('permission') ||
        lower.contains('unauthorized') ||
        lower.contains('forbidden') ||
        lower.contains('rls')) {
      return isArabic
          ? 'ليس لديك صلاحية لتنفيذ هذا الإجراء.'
          : 'You do not have permission to perform this action.';
    }

    if (lower.contains('duplicate') || lower.contains('unique constraint') || lower.contains('[409]')) {
      return isArabic
          ? 'هذا السجل موجود مسبقاً ولا يمكن تكراره.'
          : 'This record already exists and cannot be duplicated.';
    }

    if (lower.contains('[500]') ||
        lower.contains('[502]') ||
        lower.contains('[503]') ||
        lower.contains('[504]')) {
      return isArabic
          ? 'الخدمة غير متاحة مؤقتاً. يرجى المحاولة بعد قليل.'
          : 'The service is temporarily unavailable. Please try again shortly.';
    }

    if (lower.contains('not found') || lower.contains('[404]')) {
      return isArabic
          ? 'تعذر العثور على البيانات المطلوبة.'
          : 'The requested item could not be found.';
    }

    return isArabic
        ? 'حدث خطأ غير متوقع أثناء تنفيذ العملية. يرجى المحاولة مرة أخرى.'
        : 'An unexpected error occurred while completing this action. Please try again.';
  }

  static String formatFor(Object error, SeasStrings s) => format(error, isArabic: s.isArabic);

  static bool _containsArabic(String text) => RegExp(r'[\u0600-\u06FF]').hasMatch(text);

  static bool _containsTechnicalLeak(String lower) {
    const forbidden = <String>[
      'supabase',
      'postgrest',
      'sqlite',
      'drift',
      'socketexception',
      'clientexception',
      'http://',
      'https://',
      'sqlstate',
      'pg_',
      'stacktrace',
      'null check operator',
    ];
    for (final term in forbidden) {
      if (lower.contains(term)) return true;
    }
    return false;
  }
}
