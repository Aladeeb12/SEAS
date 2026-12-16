import 'dart:convert';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'local_db.dart';

/// Multi-Tenant Offline-First Sync Service (Username-only Login, Dynamic Permissions, 3 Mobile Roles).
class SyncService {
  SyncService._();
  static final SyncService instance = SyncService._();

  static const _kServerUrl = 'seas_server_url';
  static const _kTenant = 'seas_tenant_username';
  static const _kToken = 'seas_jwt_token';
  static const _kUserName = 'seas_user_name';
  static const _kUserRole = 'seas_user_role';
  static const _kPermsJson = 'seas_user_perms';

  Future<String> getServerUrl() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kServerUrl) ?? 'http://192.168.1.10:8000';
  }

  Future<String> getTenantUsername() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kTenant) ?? 'alamal';
  }

  Future<String?> getToken() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kToken);
  }

  Future<String> getUserRole() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kUserRole) ?? 'TEACHER';
  }

  Future<Map<String, bool>> getPermissions() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kPermsJson) ?? '{}';
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    return decoded.map((k, v) => MapEntry(k, v == true));
  }

  Future<Map<String, dynamic>> login({
    required String serverUrl,
    required String institutionUsername,
    required String username,
    required String password,
  }) async {
    final cleanUrl = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.parse('$cleanUrl/api/auth/login');
    final res = await http
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'institution_username': institutionUsername.trim(),
            'username': username.trim().isEmpty ? institutionUsername.trim() : username.trim(),
            'password': password,
          }),
        )
        .timeout(const Duration(seconds: 10));

    if (res.statusCode != 200) {
      final err = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      throw Exception(err['detail'] ?? 'فشل تسجيل الدخول');
    }

    final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final user = data['user'] as Map<String, dynamic>;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kServerUrl, cleanUrl);
    await prefs.setString(_kTenant, institutionUsername.trim());
    await prefs.setString(_kToken, data['access_token'] as String);
    await prefs.setString(_kUserName, (user['full_name'] as String?) ?? username);
    await prefs.setString(_kUserRole, (user['role'] as String?) ?? 'TEACHER');
    await prefs.setString(_kPermsJson, jsonEncode(user['permissions'] ?? const <String, dynamic>{}));
    return data;
  }

  Future<List<Map<String, dynamic>>> fetchRemoteExams() async {
    final base = await getServerUrl();
    final token = await getToken();
    final res = await http
        .get(Uri.parse('$base/api/exams'), headers: {'Authorization': 'Bearer $token'})
        .timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) throw Exception('تعذر جلب قائمة الاختبارات من الخادم');
    return (jsonDecode(utf8.decode(res.bodyBytes)) as List<dynamic>).cast<Map<String, dynamic>>();
  }

  Future<Map<String, dynamic>> fetchStudentPortalResults() async {
    final base = await getServerUrl();
    final token = await getToken();
    final res = await http
        .get(Uri.parse('$base/api/portal/my-results'), headers: {'Authorization': 'Bearer $token'})
        .timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) {
      final err = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      throw Exception(err['detail'] ?? 'تعذر جلب نتائج الطالب');
    }
    return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
  }

  Future<void> downloadExamBundleForOffline(String examId) async {
    final base = await getServerUrl();
    final token = await getToken();
    final res = await http
        .get(Uri.parse('$base/api/exams/$examId/bundle'), headers: {'Authorization': 'Bearer $token'})
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) throw Exception('تعذر تنزيل حزمة الاختبار');
    final bundle = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    await LocalDb.instance.saveExamBundle(bundle);
  }

  Future<int> pushPendingSheets() async {
    final conn = await Connectivity().checkConnectivity();
    if (conn.contains(ConnectivityResult.none)) return 0;

    final pending = await LocalDb.instance.getPendingSheets();
    if (pending.isEmpty) return 0;

    final base = await getServerUrl();
    final token = await getToken();
    if (token == null) return 0;

    final sheetsPayload = pending.map((row) {
      return {
        'qr_payload': row['qr_payload'],
        'device_id': 'flutter-mobile-offline',
        'answers': jsonDecode(row['answers_json'] as String) as List<dynamic>,
      };
    }).toList();

    final res = await http
        .post(
          Uri.parse('$base/api/sync/sheets'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'sheets': sheetsPayload}),
        )
        .timeout(const Duration(seconds: 15));

    if (res.statusCode == 200) {
      final syncedQrs = pending.map((r) => r['qr_payload'] as String).toList();
      await LocalDb.instance.markSynced(syncedQrs);
      return syncedQrs.length;
    }
    return 0;
  }
}
