import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../../core/config/supabase_config.dart';
import '../../academic/domain/repositories/student_repository.dart';
import '../domain/entities/auth_session.dart';

/// Pure-HTTP Supabase Auth (GoTrue) & Offline Session Manager.
/// Supports full offline-first bootstrapping plus cloud Sign-In / Sign-Up / Token Refresh
/// with zero native C++ desktop build issues across Windows, Linux, Android, and iOS.
class SupabaseAuthService {
  static const String _sessionPrefsKey = 'seas_v3_auth_session_json';
  static const Uuid _uuid = Uuid();

  final http.Client _httpClient;
  final String _baseUrl;
  final String _publishableKey;

  SupabaseAuthService({
    http.Client? httpClient,
    String baseUrl = SupabaseEnvConfig.url,
    String publishableKey = SupabaseEnvConfig.publishableKey,
  })  : _httpClient = httpClient ?? http.Client(),
        _baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), ''),
        _publishableKey = publishableKey;

  Map<String, String> _headers({String? bearerToken}) => {
        'apikey': _publishableKey,
        'Content-Type': 'application/json',
        if (bearerToken != null) 'Authorization': 'Bearer $bearerToken',
      };

  /// Loads cached session or initializes a ready-to-use local offline workspace immediately.
  Future<AuthSession> loadOrCreateOfflineSession(StudentRepository studentRepo) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_sessionPrefsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final session = AuthSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
        await studentRepo.upsertInstitution(
          id: session.institutionId,
          code: session.institutionCode,
          name: session.institutionName,
        );
        return session;
      } catch (_) {
        // Corrupted cached session: recreate cleanly below
      }
    }

    final instId = _uuid.v4();
    await studentRepo.upsertInstitution(
      id: instId,
      code: 'seas_local',
      name: 'مدرسة الأمل النموذجية',
      academicYear: '2026-2027',
    );

    final offlineSession = AuthSession(
      userId: _uuid.v4(),
      institutionId: instId,
      institutionCode: 'seas_local',
      institutionName: 'مدرسة الأمل النموذجية',
      fullName: 'المدرس (وضع أوفلاين)',
      email: 'offline@seas.local',
      role: 'admin',
      isOfflineMode: true,
    );
    await saveSession(offlineSession);
    return offlineSession;
  }

  Future<void> saveSession(AuthSession session) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_sessionPrefsKey, jsonEncode(session.toJson()));
  }

  /// Signs into Supabase Auth (GoTrue) and loads the user's institution & RBAC profile.
  Future<AuthSession> signInWithCloud({
    required String email,
    required String password,
    required StudentRepository studentRepo,
    required AuthSession fallbackLocalSession,
  }) async {
    final uri = Uri.parse('$_baseUrl/auth/v1/token?grant_type=password');
    final res = await _httpClient
        .post(
          uri,
          headers: _headers(),
          body: jsonEncode({
            'email': email.trim(),
            'password': password,
          }),
        )
        .timeout(const Duration(seconds: 15));

    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final msg = (body['error_description'] ?? body['msg'] ?? body['message'] ?? 'فشل تسجيل الدخول السحابي')
          .toString();
      throw Exception(msg);
    }

    final accessToken = body['access_token'] as String;
    final refreshToken = body['refresh_token'] as String?;
    final expiresIn = (body['expires_in'] as num?)?.toInt() ?? 3600;
    final userObj = (body['user'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final userId = (userObj['id'] as String?) ?? fallbackLocalSession.userId;

    // Fetch tenant profile from `public.users` (strictly RLS-scoped)
    var instId = fallbackLocalSession.institutionId;
    var instName = fallbackLocalSession.institutionName;
    var instCode = fallbackLocalSession.institutionCode;
    var fullName = email.split('@').first;
    var role = 'teacher';

    final profileUri = Uri.parse(
      '$_baseUrl/rest/v1/users?id=eq.$userId&select=id,institution_id,full_name,role,institutions(id,code,name)',
    );
    final profRes = await _httpClient
        .get(profileUri, headers: _headers(bearerToken: accessToken))
        .timeout(const Duration(seconds: 12));

    if (profRes.statusCode == 200) {
      final rows = jsonDecode(utf8.decode(profRes.bodyBytes)) as List<dynamic>;
      if (rows.isNotEmpty) {
        final row = rows.first as Map<String, dynamic>;
        instId = (row['institution_id'] as String?) ?? instId;
        fullName = (row['full_name'] as String?) ?? fullName;
        role = (row['role'] as String?) ?? role;
        final instMap = row['institutions'] as Map<String, dynamic>?;
        if (instMap != null) {
          instCode = (instMap['code'] as String?) ?? instCode;
          instName = (instMap['name'] as String?) ?? instName;
        }
      }
    }

    await studentRepo.upsertInstitution(
      id: instId,
      code: instCode,
      name: instName,
    );

    final session = AuthSession(
      userId: userId,
      institutionId: instId,
      institutionCode: instCode,
      institutionName: instName,
      fullName: fullName,
      email: email.trim(),
      role: role,
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAtUtc: DateTime.now().toUtc().add(Duration(seconds: expiresIn)),
      isOfflineMode: false,
    );

    await saveSession(session);
    return session;
  }

  /// Refreshes an expired cloud access token transparently before background sync.
  Future<AuthSession> refreshIfNeeded(AuthSession session) async {
    if (!session.hasCloudToken || !session.isTokenExpired || session.refreshToken == null) {
      return session;
    }

    final uri = Uri.parse('$_baseUrl/auth/v1/token?grant_type=refresh_token');
    final res = await _httpClient
        .post(
          uri,
          headers: _headers(),
          body: jsonEncode({'refresh_token': session.refreshToken}),
        )
        .timeout(const Duration(seconds: 12));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      return session;
    }

    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final updated = session.copyWith(
      accessToken: body['access_token'] as String?,
      refreshToken: (body['refresh_token'] as String?) ?? session.refreshToken,
      expiresAtUtc: DateTime.now()
          .toUtc()
          .add(Duration(seconds: (body['expires_in'] as num?)?.toInt() ?? 3600)),
      isOfflineMode: false,
    );
    await saveSession(updated);
    return updated;
  }

  Future<AuthSession> signOutToOfflineMode(AuthSession current) async {
    final offline = AuthSession(
      userId: current.userId,
      institutionId: current.institutionId,
      institutionCode: current.institutionCode,
      institutionName: current.institutionName,
      fullName: '${current.fullName} (أوفلاين)',
      email: current.email,
      role: current.role,
      isOfflineMode: true,
    );
    await saveSession(offline);
    return offline;
  }
}
