import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../core/backend/backend_gateway.dart';
import '../../core/config/supabase_config.dart';
import '../../infrastructure/backends/supabase/supabase_backend_adapter.dart';

/// Thin sync-oriented facade delegating all Cloud SaaS operations to [BackendGateway].
///
/// All unauthenticated `anon` portal access has been permanently removed (`S2` remediation).
class SupabaseRestGateway {
  final BackendGateway _backend;
  final String _sheetsBucket;

  SupabaseRestGateway({
    BackendGateway? backend,
    http.Client? httpClient,
    String baseUrl = SupabaseEnvConfig.url,
    String publishableKey = SupabaseEnvConfig.publishableKey,
    String sheetsBucket = SupabaseEnvConfig.sheetsBucket,
  })  : _backend = backend ??
            SupabaseBackendAdapter(
              httpClient: httpClient,
              baseUrl: baseUrl,
              publishableKey: publishableKey,
            ).asBackendGateway(),
        _sheetsBucket = sheetsBucket;

  BackendGateway get backend => _backend;

  /// Idempotent batch upsert (`on_conflict=id`) via [DataGateway].
  Future<void> upsertBatch({
    required String table,
    required List<Map<String, dynamic>> rows,
    required String accessToken,
  }) {
    return _backend.data.upsertBatch(
      table: table,
      rows: rows,
      accessToken: accessToken,
    );
  }

  /// Incremental watermark pull via [DataGateway].
  Future<List<Map<String, dynamic>>> pullSince({
    required String table,
    required String institutionId,
    required DateTime sinceUtc,
    required String accessToken,
    String? afterId,
    int limit = 200,
  }) {
    return _backend.data.pullSince(
      table: table,
      institutionId: institutionId,
      sinceUtc: sinceUtc,
      accessToken: accessToken,
      afterId: afterId,
      limit: limit,
    );
  }

  /// Invokes an authenticated Supabase Edge Function via [ServerWorkflowGateway].
  Future<Map<String, dynamic>> invokeWorkflow({
    required String workflowName,
    required Map<String, dynamic> payload,
    required String accessToken,
  }) {
    return _backend.workflows.invokeWorkflow(
      workflowName: workflowName,
      payload: payload,
      accessToken: accessToken,
    );
  }

  /// Uploads a compressed OMR visual audit JPEG into private Storage via [StorageGateway].
  Future<void> uploadAuditImage({
    required String remoteStoragePath,
    required Uint8List imageBytes,
    required String accessToken,
  }) {
    return _backend.storage.uploadPrivateObject(
      bucket: _sheetsBucket,
      remotePath: remoteStoragePath,
      bytes: imageBytes,
      contentType: 'image/jpeg',
      accessToken: accessToken,
    );
  }
}
