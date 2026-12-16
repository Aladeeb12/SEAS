import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../core/config/supabase_config.dart';

/// Pure-HTTP gateway for Supabase PostgREST (`UPSERT` / Incremental `Pull`) and Storage v1.
/// Injectable [http.Client] allows 100% deterministic offline unit testing via `MockClient`.
class SupabaseRestGateway {
  final http.Client _httpClient;
  final String _baseUrl;
  final String _publishableKey;
  final String _sheetsBucket;

  SupabaseRestGateway({
    http.Client? httpClient,
    String baseUrl = SupabaseEnvConfig.url,
    String publishableKey = SupabaseEnvConfig.publishableKey,
    String sheetsBucket = SupabaseEnvConfig.sheetsBucket,
  })  : _httpClient = httpClient ?? http.Client(),
        _baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), ''),
        _publishableKey = publishableKey,
        _sheetsBucket = sheetsBucket;

  Map<String, String> _authHeaders(String accessToken, {Map<String, String>? extra}) => {
        'apikey': _publishableKey,
        'Authorization': 'Bearer $accessToken',
        'Content-Type': 'application/json',
        ...?extra,
      };

  /// Idempotent batch upsert to a Supabase PostgreSQL table (`on_conflict=id`).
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
          headers: _authHeaders(
            accessToken,
            extra: const {'Prefer': 'resolution=merge-duplicates,return=minimal'},
          ),
          body: jsonEncode(rows),
        )
        .timeout(const Duration(seconds: 20));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Supabase upsert ($table) failed [${res.statusCode}]: ${utf8.decode(res.bodyBytes)}');
    }
  }

  /// Incremental watermark pull: retrieves all tenant rows modified after [sinceUtc].
  Future<List<Map<String, dynamic>>> pullSince({
    required String table,
    required String institutionId,
    required DateTime sinceUtc,
    required String accessToken,
    int limit = 200,
  }) async {
    final filterColumn = table == 'institutions' ? 'id' : 'institution_id';
    final sinceIso = Uri.encodeQueryComponent(sinceUtc.toUtc().toIso8601String());
    final uri = Uri.parse(
      '$_baseUrl/rest/v1/$table?$filterColumn=eq.$institutionId&updated_at=gt.$sinceIso&order=updated_at.asc&limit=$limit',
    );

    final res = await _httpClient
        .get(uri, headers: _authHeaders(accessToken))
        .timeout(const Duration(seconds: 20));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Supabase pull ($table) failed [${res.statusCode}]: ${utf8.decode(res.bodyBytes)}');
    }

    final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as List<dynamic>;
    return decoded.cast<Map<String, dynamic>>();
  }

  /// Uploads a compressed OMR visual audit JPEG into the private `exam-sheets` bucket with upsert.
  Future<void> uploadAuditImage({
    required String remoteStoragePath,
    required Uint8List imageBytes,
    required String accessToken,
  }) async {
    final cleanPath = remoteStoragePath.replaceFirst(RegExp(r'^/+'), '');
    final uri = Uri.parse('$_baseUrl/storage/v1/object/$_sheetsBucket/$cleanPath');
    final res = await _httpClient
        .post(
          uri,
          headers: {
            'apikey': _publishableKey,
            'Authorization': 'Bearer $accessToken',
            'Content-Type': 'image/jpeg',
            'x-upsert': 'true',
          },
          body: imageBytes,
        )
        .timeout(const Duration(seconds: 30));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Supabase Storage upload failed [${res.statusCode}]: ${utf8.decode(res.bodyBytes)}');
    }
  }

  /// Calls the hardened Read-Only Learner / Guardian Portal RPC (`get_learner_portal_results`).
  Future<Map<String, dynamic>> fetchLearnerPortalResults({
    required String institutionCode,
    required String academicNumber,
    String? guardianPhone,
  }) async {
    final uri = Uri.parse('$_baseUrl/rest/v1/rpc/get_learner_portal_results');
    final res = await _httpClient
        .post(
          uri,
          headers: {
            'apikey': _publishableKey,
            'Authorization': 'Bearer $_publishableKey',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'p_institution_code': institutionCode,
            'p_academic_number': academicNumber,
            'p_guardian_phone': guardianPhone,
          }),
        )
        .timeout(const Duration(seconds: 15));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('تعذر الاستعلام السحابي عن النتائج [${res.statusCode}]');
    }
    return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
  }
}
