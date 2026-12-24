import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../../core/backend/backend_gateway.dart';
import '../../../core/config/supabase_config.dart';

/// v1.0 Cloud-First SaaS Adapter implementing all 4 [BackendGateway] contracts
/// against Supabase (`GoTrue Auth`, `PostgREST`, `Private Storage`, `Edge Functions`).
///
/// All Supabase HTTP specifics are strictly isolated inside this adapter so
/// Domain & Application layers remain clean and testable via injectable [http.Client].
class SupabaseBackendAdapter
    implements AuthGateway, DataGateway, StorageGateway, ServerWorkflowGateway {
  final http.Client _httpClient;
  final String _baseUrl;
  final String _publishableKey;
  String? _sessionKey;
  String? _activeInstitutionId;

  SupabaseBackendAdapter({
    http.Client? httpClient,
    String baseUrl = SupabaseEnvConfig.url,
    String publishableKey = SupabaseEnvConfig.publishableKey,
  })  : _httpClient = httpClient ?? http.Client(),
        _baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), ''),
        _publishableKey = publishableKey;

  BackendGateway asBackendGateway() => BackendGateway(
        auth: this,
        data: this,
        storage: this,
        workflows: this,
      );

  @override
  void setSessionContext({
    String? sessionKey,
    String? activeInstitutionId,
  }) {
    _sessionKey = sessionKey?.trim().isEmpty ?? true ? null : sessionKey!.trim();
    _activeInstitutionId =
        activeInstitutionId?.trim().isEmpty ?? true ? null : activeInstitutionId!.trim();
  }

  Map<String, String> _headers({String? bearerToken, Map<String, String>? extra}) => {
        'apikey': _publishableKey,
        'Content-Type': 'application/json',
        if (bearerToken != null) 'Authorization': 'Bearer $bearerToken',
        if (_sessionKey != null) 'x-seas-session-id': _sessionKey!,
        if (_activeInstitutionId != null) 'x-seas-institution-id': _activeInstitutionId!,
        ...?extra,
      };

  // --------------------------------------------------------------------------
  // AuthGateway
  // --------------------------------------------------------------------------

  String _normalizePhoneForAuth(String raw) {
    final trimmed = raw.trim();
    final digits = trimmed.replaceAll(RegExp(r'\D'), '');
    if (trimmed.startsWith('+') && digits.length >= 9) return '+$digits';
    if (digits.startsWith('00') && digits.length >= 11) return '+${digits.substring(2)}';
    if (digits.startsWith('967') && digits.length == 12) return '+$digits';
    if (digits.length == 10 && digits.startsWith('07')) return '+967${digits.substring(1)}';
    if (digits.length == 9 && digits.startsWith('7')) return '+967$digits';
    return trimmed;
  }

  @override
  Future<CloudAuthTokens> signInWithEmailPassword({
    required String email,
    required String password,
  }) async {
    final identifier = email.trim();
    final isEmail = identifier.contains('@');
    final authPhone = isEmail ? null : _normalizePhoneForAuth(identifier);
    final uri = Uri.parse('$_baseUrl/auth/v1/token?grant_type=password');
    final res = await _httpClient
        .post(
          uri,
          headers: _headers(),
          body: jsonEncode(<String, dynamic>{
            if (isEmail) 'email': identifier else 'phone': authPhone,
            'password': password,
          }),
        )
        .timeout(const Duration(seconds: 15));

    final body = _decodeJsonMap(res.bodyBytes);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final msg =
          (body['error_description'] ?? body['msg'] ?? body['message'] ?? 'فشل تسجيل الدخول السحابي')
              .toString();
      throw Exception(msg);
    }

    final accessToken = body['access_token'] as String;
    final refreshToken = body['refresh_token'] as String?;
    final expiresIn = (body['expires_in'] as num?)?.toInt() ?? 3600;
    final userObj = (body['user'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final userId = (userObj['id'] as String?) ?? '';
    if (userId.isEmpty) {
      throw Exception('استجابة مصادقة غير صالحة من الخادم السحابي.');
    }

    return CloudAuthTokens(
      userId: userId,
      email: (userObj['email'] as String?) ?? (userObj['phone'] as String?) ?? email.trim(),
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAtUtc: DateTime.now().toUtc().add(Duration(seconds: expiresIn)),
    );
  }

  @override
  Future<CloudAuthTokens?> refreshSession({
    required String refreshToken,
    required String fallbackUserId,
    required String fallbackEmail,
  }) async {
    final uri = Uri.parse('$_baseUrl/auth/v1/token?grant_type=refresh_token');
    final res = await _httpClient
        .post(
          uri,
          headers: _headers(),
          body: jsonEncode(<String, dynamic>{'refresh_token': refreshToken}),
        )
        .timeout(const Duration(seconds: 12));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      return null;
    }

    final body = _decodeJsonMap(res.bodyBytes);
    final accessToken = body['access_token'] as String?;
    if (accessToken == null || accessToken.isEmpty) return null;

    final expiresIn = (body['expires_in'] as num?)?.toInt() ?? 3600;
    final userObj = (body['user'] as Map<String, dynamic>?) ?? const <String, dynamic>{};

    return CloudAuthTokens(
      userId: (userObj['id'] as String?) ?? fallbackUserId,
      email: (userObj['email'] as String?) ?? fallbackEmail,
      accessToken: accessToken,
      refreshToken: (body['refresh_token'] as String?) ?? refreshToken,
      expiresAtUtc: DateTime.now().toUtc().add(Duration(seconds: expiresIn)),
    );
  }

  @override
  Future<void> signOut({required String accessToken}) async {
    try {
      final uri = Uri.parse('$_baseUrl/auth/v1/logout');
      await _httpClient
          .post(uri, headers: _headers(bearerToken: accessToken))
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      // Best-effort remote revocation; local secure store is always cleared immediately.
    }
  }

  @override
  Future<void> sendPasswordResetEmail({
    required String email,
    String? redirectTo,
  }) async {
    final uri = Uri.parse('$_baseUrl/auth/v1/recover');
    final payload = <String, dynamic>{
      'email': email.trim(),
      if (redirectTo != null && redirectTo.isNotEmpty) 'redirect_to': redirectTo,
    };
    final res = await _httpClient
        .post(uri, headers: _headers(), body: jsonEncode(payload))
        .timeout(const Duration(seconds: 15));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final body = _decodeJsonMap(res.bodyBytes);
      throw Exception(
        (body['error_description'] ?? body['msg'] ?? body['message'] ?? 'تعذر إرسال رابط استعادة كلمة المرور')
            .toString(),
      );
    }
  }

  @override
  Future<Map<String, dynamic>?> fetchUserProfile({
    required String userId,
    required String accessToken,
  }) async {
    final rows = await selectRows(
      table: 'users',
      accessToken: accessToken,
      filters: <String, String>{'id': 'eq.$userId'},
      select:
          'id,institution_id,user_scope,full_name,email_or_username,role,permissions,preferred_locale,is_active,must_change_password,institutions(id,code,name,institution_type,logo_base64,primary_color,secondary_color,accent_color,default_locale,subscription_status)',
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  @override
  Future<Map<String, dynamic>> fetchUserRbac({
    required String userId,
    required String accessToken,
  }) async {
    try {
      final roleRows = await selectRows(
        table: 'user_roles',
        accessToken: accessToken,
        filters: <String, String>{'user_id': 'eq.$userId', 'is_active': 'eq.true'},
        select: 'role_code,role_scope,institution_id',
      );
      final overrideRows = await selectRows(
        table: 'user_permission_overrides',
        accessToken: accessToken,
        filters: <String, String>{'user_id': 'eq.$userId'},
        select: 'permission_code,effect,permission_scope,institution_id',
      );
      return <String, dynamic>{
        'roles': roleRows,
        'overrides': overrideRows,
      };
    } catch (_) {
      return const <String, dynamic>{'roles': <dynamic>[], 'overrides': <dynamic>[]};
    }
  }

  @override
  Future<List<Map<String, dynamic>>> fetchUserMemberships({
    required String userId,
    required String accessToken,
  }) async {
    try {
      return await selectRows(
        table: 'institution_memberships',
        accessToken: accessToken,
        filters: <String, String>{
          'user_id': 'eq.$userId',
          'membership_status': 'eq.active',
          'deleted_at': 'is.null',
        },
        select:
            'id,institution_id,membership_status,is_default,institutions(id,code,name,institution_type)',
      );
    } catch (_) {
      return const <Map<String, dynamic>>[];
    }
  }

  // --------------------------------------------------------------------------
  // DataGateway
  // --------------------------------------------------------------------------

  @override
  Future<void> upsertBatch({
    required String table,
    required List<Map<String, dynamic>> rows,
    required String accessToken,
  }) async {
    if (rows.isEmpty) return;
    final uri = Uri.parse('$_baseUrl/rest/v1/$table?on_conflict=id');
    final res = await _httpClient
        .post(
          uri,
          headers: _headers(
            bearerToken: accessToken,
            extra: const <String, String>{'Prefer': 'resolution=merge-duplicates,return=minimal'},
          ),
          body: jsonEncode(rows),
        )
        .timeout(const Duration(seconds: 20));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Upsert ($table) failed [${res.statusCode}]: ${utf8.decode(res.bodyBytes)}');
    }
  }

  @override
  Future<List<Map<String, dynamic>>> pullSince({
    required String table,
    required String institutionId,
    required DateTime sinceUtc,
    required String accessToken,
    String? afterId,
    int limit = 200,
  }) async {
    final filterColumn = table == 'institutions' ? 'id' : 'institution_id';
    final sinceIso = sinceUtc.toUtc().toIso8601String();
    final query = <String, String>{
      filterColumn: 'eq.$institutionId',
      'order': 'updated_at.asc,id.asc',
      'limit': '$limit',
      if (afterId == null)
        'updated_at': 'gt.$sinceIso'
      else
        'or': '(updated_at.gt.$sinceIso,and(updated_at.eq.$sinceIso,id.gt.$afterId))',
    };
    final uri = Uri.parse('$_baseUrl/rest/v1/$table').replace(queryParameters: query);
    final res = await _httpClient
        .get(uri, headers: _headers(bearerToken: accessToken))
        .timeout(const Duration(seconds: 20));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Pull ($table) failed [${res.statusCode}]: ${utf8.decode(res.bodyBytes)}');
    }

    final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as List<dynamic>;
    return decoded.cast<Map<String, dynamic>>();
  }

  @override
  Future<List<Map<String, dynamic>>> selectRows({
    required String table,
    required String accessToken,
    Map<String, String> filters = const <String, String>{},
    String select = '*',
    String? orderBy,
    int? limit,
  }) async {
    final params = <String, String>{
      'select': select,
      ...filters,
      if (orderBy != null) 'order': orderBy,
      if (limit != null) 'limit': '$limit',
    };
    final uri = Uri.parse('$_baseUrl/rest/v1/$table').replace(queryParameters: params);
    final res = await _httpClient
        .get(uri, headers: _headers(bearerToken: accessToken))
        .timeout(const Duration(seconds: 15));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Select ($table) failed [${res.statusCode}]: ${utf8.decode(res.bodyBytes)}');
    }

    final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as List<dynamic>;
    return decoded.cast<Map<String, dynamic>>();
  }

  @override
  Future<void> deleteRows({
    required String table,
    required Map<String, String> filters,
    required String accessToken,
  }) async {
    if (filters.isEmpty) {
      throw ArgumentError('Unfiltered delete is strictly forbidden.');
    }
    final uri = Uri.parse('$_baseUrl/rest/v1/$table').replace(queryParameters: filters);
    final res = await _httpClient
        .delete(uri, headers: _headers(bearerToken: accessToken))
        .timeout(const Duration(seconds: 15));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Delete ($table) failed [${res.statusCode}]: ${utf8.decode(res.bodyBytes)}');
    }
  }

  // --------------------------------------------------------------------------
  // StorageGateway
  // --------------------------------------------------------------------------

  @override
  Future<void> uploadPrivateObject({
    required String bucket,
    required String remotePath,
    required Uint8List bytes,
    required String contentType,
    required String accessToken,
  }) async {
    final cleanPath = remotePath.replaceFirst(RegExp(r'^/+'), '');
    final uri = Uri.parse('$_baseUrl/storage/v1/object/$bucket/$cleanPath');
    final res = await _httpClient
        .post(
          uri,
          headers: <String, String>{
            'apikey': _publishableKey,
            'Authorization': 'Bearer $accessToken',
            'Content-Type': contentType,
            'x-upsert': 'true',
          },
          body: bytes,
        )
        .timeout(const Duration(seconds: 30));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Storage upload failed [${res.statusCode}]: ${utf8.decode(res.bodyBytes)}');
    }
  }

  @override
  Future<String> createSignedUrl({
    required String bucket,
    required String remotePath,
    required String accessToken,
    int expiresInSeconds = 300,
  }) async {
    final cleanPath = remotePath.replaceFirst(RegExp(r'^/+'), '');
    final uri = Uri.parse('$_baseUrl/storage/v1/object/sign/$bucket/$cleanPath');
    final res = await _httpClient
        .post(
          uri,
          headers: _headers(bearerToken: accessToken),
          body: jsonEncode(<String, dynamic>{'expiresIn': expiresInSeconds}),
        )
        .timeout(const Duration(seconds: 12));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Signed URL creation failed [${res.statusCode}]');
    }
    final body = _decodeJsonMap(res.bodyBytes);
    final signed = (body['signedURL'] ?? body['signedUrl']) as String?;
    if (signed == null || signed.isEmpty) {
      throw Exception('Invalid signed URL response.');
    }
    return signed.startsWith('http') ? signed : '$_baseUrl/storage/v1$signed';
  }

  // --------------------------------------------------------------------------
  // ServerWorkflowGateway
  // --------------------------------------------------------------------------

  @override
  Future<Map<String, dynamic>> invokeWorkflow({
    required String workflowName,
    required Map<String, dynamic> payload,
    required String accessToken,
  }) async {
    final uri = Uri.parse('$_baseUrl/functions/v1/$workflowName');
    final res = await _httpClient
        .post(
          uri,
          headers: _headers(bearerToken: accessToken),
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 25));

    final body = _decodeJsonMap(res.bodyBytes);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final msg = (body['error'] ?? body['message'] ?? 'Server workflow failed [${res.statusCode}]')
          .toString();
      throw Exception(msg);
    }
    return body;
  }

  Map<String, dynamic> _decodeJsonMap(Uint8List bytes) {
    if (bytes.isEmpty) return const <String, dynamic>{};
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return const <String, dynamic>{};
  }
}
