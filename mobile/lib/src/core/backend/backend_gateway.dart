import 'dart:typed_data';

/// Authenticated cloud token bundle returned by [AuthGateway].
class CloudAuthTokens {
  final String userId;
  final String email;
  final String accessToken;
  final String? refreshToken;
  final DateTime expiresAtUtc;

  const CloudAuthTokens({
    required this.userId,
    required this.email,
    required this.accessToken,
    this.refreshToken,
    required this.expiresAtUtc,
  });
}

/// 1. Authentication Contract (Provider-Independent).
abstract interface class AuthGateway {
  Future<CloudAuthTokens> signInWithEmailPassword({
    required String email,
    required String password,
  });

  Future<CloudAuthTokens?> refreshSession({
    required String refreshToken,
    required String fallbackUserId,
    required String fallbackEmail,
  });

  Future<void> signOut({required String accessToken});

  Future<void> sendPasswordResetEmail({
    required String email,
    String? redirectTo,
  });

  Future<Map<String, dynamic>?> fetchUserProfile({
    required String userId,
    required String accessToken,
  });

  Future<Map<String, dynamic>> fetchUserRbac({
    required String userId,
    required String accessToken,
  });

  /// Stage 2: Lists active institution memberships for multi-institution accounts.
  Future<List<Map<String, dynamic>>> fetchUserMemberships({
    required String userId,
    required String accessToken,
  });

  /// Stage 2: Binds session-scoped tenant headers (`x-seas-session-id` /
  /// `x-seas-institution-id`) for all subsequent PostgREST & Edge Function calls.
  void setSessionContext({
    String? sessionKey,
    String? activeInstitutionId,
  });
}

/// 2. Structured Data Contract (Provider-Independent Multi-Tenant CRUD & Incremental Pull).
abstract interface class DataGateway {
  Future<void> upsertBatch({
    required String table,
    required List<Map<String, dynamic>> rows,
    required String accessToken,
  });

  Future<List<Map<String, dynamic>>> pullSince({
    required String table,
    required String institutionId,
    required DateTime sinceUtc,
    required String accessToken,
    String? afterId,
    int limit = 200,
  });

  Future<List<Map<String, dynamic>>> selectRows({
    required String table,
    required String accessToken,
    Map<String, String> filters = const <String, String>{},
    String select = '*',
    String? orderBy,
    int? limit,
  });

  Future<void> deleteRows({
    required String table,
    required Map<String, String> filters,
    required String accessToken,
  });
}

/// 3. Private Object Storage Contract (Provider-Independent Signed-URL & Private Upload).
abstract interface class StorageGateway {
  Future<void> uploadPrivateObject({
    required String bucket,
    required String remotePath,
    required Uint8List bytes,
    required String contentType,
    required String accessToken,
  });

  Future<String> createSignedUrl({
    required String bucket,
    required String remotePath,
    required String accessToken,
    int expiresInSeconds = 300,
  });
}

/// 4. Server-Authoritative Workflow Contract (Edge Functions / Server APIs).
abstract interface class ServerWorkflowGateway {
  Future<Map<String, dynamic>> invokeWorkflow({
    required String workflowName,
    required Map<String, dynamic> payload,
    required String accessToken,
  });
}

/// Unified 4-Contract Backend Abstraction isolating Domain & Application layers
/// from the v1.0 Cloud SaaS provider (Supabase) and preserving future extensibility.
class BackendGateway {
  final AuthGateway auth;
  final DataGateway data;
  final StorageGateway storage;
  final ServerWorkflowGateway workflows;

  const BackendGateway({
    required this.auth,
    required this.data,
    required this.storage,
    required this.workflows,
  });
}
