import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../../../core/backend/backend_gateway.dart';
import '../../../core/config/supabase_config.dart';
import '../../../core/security/secure_token_store.dart';
import '../../../infrastructure/backends/supabase/supabase_backend_adapter.dart';
import '../../academic/domain/repositories/student_repository.dart';
import '../domain/entities/auth_session.dart';
import '../domain/entities/rbac_permissions.dart';
import '../domain/entities/user_account_entity.dart';
import '../domain/repositories/user_management_repository.dart';

/// Authenticated Session Manager implementing Phase 2 Rev 5 security invariants:
/// - `S1`: Persists JWT tokens and session state ONLY inside [SecureTokenStore]
///   (Windows DPAPI / Android Keystore), NEVER in `SharedPreferences`.
/// - `S2`: Authenticates ALL 6 roles (including Students & Guardians) via [AuthGateway]
///   (Supabase Auth JWT) — ZERO unauthenticated `anon` portal access.
/// - `S3`: Eliminates hardcoded `admin/1234` credentials; local offline unlock uses
///   salted PBKDF2-HMAC-SHA256 verification against explicitly provisioned local accounts.
class SupabaseAuthService {
  static const String _secureSessionKey = 'seas_omr_v4_secure_session';
  static const Uuid _uuid = Uuid();

  final BackendGateway _backend;
  final SecureTokenStore _tokenStore;

  SupabaseAuthService({
    BackendGateway? backend,
    SecureTokenStore? tokenStore,
    http.Client? httpClient,
    String baseUrl = SupabaseEnvConfig.url,
    String publishableKey = SupabaseEnvConfig.publishableKey,
  })  : _backend = backend ??
            SupabaseBackendAdapter(
              httpClient: httpClient,
              baseUrl: baseUrl,
              publishableKey: publishableKey,
            ).asBackendGateway(),
        _tokenStore = tokenStore ?? const OsSecureTokenStore();

  /// Restores a previously authenticated session from OS-encrypted [SecureTokenStore].
  /// Returns `null` on fresh launch so [UnifiedLoginScreen] is displayed cleanly.
  Future<AuthSession?> loadSavedSession({
    required StudentRepository studentRepo,
  }) async {
    final raw = await _tokenStore.read(_secureSessionKey);
    if (raw == null || raw.isEmpty) return null;

    try {
      final session = AuthSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      if (!session.isStudentOrGuardian && session.institutionId.isNotEmpty) {
        final inst = await studentRepo.watchInstitution(session.institutionId).first;
        if (inst != null) {
          return session.copyWith(
            institutionCode: inst.code,
            institutionName: inst.name,
            institutionType: inst.institutionType,
          );
        }
      }
      return session;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveSession(AuthSession session) async {
    await _tokenStore.write(_secureSessionKey, jsonEncode(session.toJson()));
  }

  Future<void> clearSession({String? accessToken}) async {
    if (accessToken != null && accessToken.trim().isNotEmpty) {
      await _backend.auth.signOut(accessToken: accessToken);
    }
    await _tokenStore.delete(_secureSessionKey);
  }

  /// Explicit initial offline workspace provisioning (requires user-chosen strong PIN >= 6 chars).
  /// Replaces insecure hardcoded `admin/1234` auto-seeding (`S3` fix).
  Future<AuthSession> provisionInitialLocalAdmin({
    required String institutionName,
    required String institutionCode,
    required String institutionType,
    required String adminFullName,
    required String adminEmail,
    required String strongPin,
    required StudentRepository studentRepo,
    required UserManagementRepository userRepo,
  }) async {
    if (strongPin.trim().length < 6) {
      throw Exception('يجب أن لا يقل رمز الدخول المحلي عن 6 أحرف أو أرقام.');
    }

    final inst = await studentRepo.upsertInstitution(
      id: _uuid.v4(),
      code: institutionCode.trim(),
      name: institutionName.trim(),
      institutionType: institutionType,
      academicYear: '2026-2027',
    );

    final user = await userRepo.upsertUser(
      institutionId: inst.id,
      fullName: adminFullName.trim(),
      emailOrUsername: adminEmail.trim(),
      role: AppRole.institutionAdmin,
      permissions: UserPermissions.fullAdmin,
      newLocalPin: strongPin.trim(),
      isActive: true,
    );

    final session = AuthSession(
      userId: user.id,
      institutionId: inst.id,
      institutionCode: inst.code,
      institutionName: inst.name,
      institutionType: inst.institutionType,
      fullName: user.fullName,
      email: user.emailOrUsername,
      role: user.role.wireValue,
      permissions: user.permissions,
      isOfflineMode: true,
    );
    await saveSession(session);
    return session;
  }

  /// Unlocks a previously provisioned local offline account using PBKDF2-HMAC-SHA256.
  Future<AuthSession> signInLocalAccount({
    required String emailOrUsername,
    required String pinOrPassword,
    required StudentRepository studentRepo,
    required UserManagementRepository userRepo,
  }) async {
    final UserAccountEntity? user = await userRepo.authenticateLocal(
      emailOrUsername: emailOrUsername,
      pinOrPassword: pinOrPassword,
    );
    if (user == null) {
      throw Exception('بيانات الدخول المحلية غير صحيحة، أو أن الحساب موقوف من قِبل الإدارة.');
    }

    final inst = await studentRepo.watchInstitution(user.institutionId).first;
    final session = AuthSession(
      userId: user.id,
      institutionId: user.institutionId,
      institutionCode: inst?.code ?? 'seas',
      institutionName: inst?.name ?? 'SEAS OMR',
      institutionType: inst?.institutionType ?? 'SCHOOL',
      fullName: user.fullName,
      email: user.emailOrUsername,
      role: user.role.wireValue,
      permissions: user.permissions,
      linkedStudentId: user.linkedStudentId,
      isOfflineMode: true,
    );
    await saveSession(session);
    return session;
  }

  /// Primary Cloud SaaS Sign-In for ALL 6 Roles (Platform Admin, Institution Admin,
  /// Teacher, Exam Officer, Student, and Guardian) via [AuthGateway] (Supabase Auth JWT).
  Future<AuthSession> signInWithCloud({
    required String email,
    required String password,
    required StudentRepository studentRepo,
    AuthSession? fallbackLocalSession,
  }) async {
    final tokens = await _backend.auth.signInWithEmailPassword(
      email: email,
      password: password,
    );

    final profile = await _backend.auth.fetchUserProfile(
      userId: tokens.userId,
      accessToken: tokens.accessToken,
    );

    var instId = fallbackLocalSession?.institutionId ?? '';
    var instName = fallbackLocalSession?.institutionName ?? 'SEAS OMR';
    var instCode = fallbackLocalSession?.institutionCode ?? 'seas';
    var instType = fallbackLocalSession?.institutionType ?? 'SCHOOL';
    String? logoBase64;
    var fullName = email.split('@').first;
    var roleWire = AppRole.teacher.wireValue;
    Map<String, dynamic> rawPerms = const <String, dynamic>{};

    if (profile != null) {
      if (profile['is_active'] == false) {
        await _backend.auth.signOut(accessToken: tokens.accessToken);
        throw Exception('هذا الحساب موقوف حالياً من قِبل إدارة المؤسسة.');
      }
      instId = (profile['institution_id'] as String?) ?? instId;
      fullName = (profile['full_name'] as String?) ?? fullName;
      roleWire = (profile['role'] as String?) ?? roleWire;
      if (profile['permissions'] is Map<String, dynamic>) {
        rawPerms = profile['permissions'] as Map<String, dynamic>;
      }
      final instMap = profile['institutions'] as Map<String, dynamic>?;
      if (instMap != null) {
        instCode = (instMap['code'] as String?) ?? instCode;
        instName = (instMap['name'] as String?) ?? instName;
        instType = (instMap['institution_type'] as String?) ?? instType;
        logoBase64 = instMap['logo_base64'] as String?;
      }
    }

    final parsedRole = AppRole.fromWire(roleWire);
    String? linkedStudentId;
    String? linkedAcademicNumber;

    // For authenticated Student role, resolve their own linked student record via RLS-protected query
    if (parsedRole == AppRole.student) {
      final studentRows = await _backend.data.selectRows(
        table: 'students',
        accessToken: tokens.accessToken,
        filters: <String, String>{'user_id': 'eq.${tokens.userId}'},
        select: 'id,academic_number,full_name',
        limit: 1,
      );
      if (studentRows.isNotEmpty) {
        linkedStudentId = studentRows.first['id'] as String?;
        linkedAcademicNumber = studentRows.first['academic_number'] as String?;
      }
    }

    // Cache institution profile locally for staff offline workflows
    if (parsedRole.isStaff && instId.isNotEmpty) {
      await studentRepo.upsertInstitution(
        id: instId,
        code: instCode,
        name: instName,
        institutionType: instType,
        logoBase64: logoBase64,
      );
    }

    final session = AuthSession(
      userId: tokens.userId,
      institutionId: instId,
      institutionCode: instCode,
      institutionName: instName,
      institutionType: instType,
      fullName: fullName,
      email: tokens.email,
      role: parsedRole.wireValue,
      permissions: UserPermissions.fromJsonMap(rawPerms, role: parsedRole),
      linkedStudentId: linkedStudentId,
      linkedAcademicNumber: linkedAcademicNumber,
      accessToken: tokens.accessToken,
      refreshToken: tokens.refreshToken,
      expiresAtUtc: tokens.expiresAtUtc,
      isOfflineMode: false,
    );

    await saveSession(session);
    return session;
  }

  /// Refreshes an expired cloud access token transparently via [AuthGateway].
  Future<AuthSession> refreshIfNeeded(AuthSession session) async {
    if (!session.hasCloudToken || !session.isTokenExpired || session.refreshToken == null) {
      return session;
    }

    final refreshed = await _backend.auth.refreshSession(
      refreshToken: session.refreshToken!,
      fallbackUserId: session.userId,
      fallbackEmail: session.email,
    );
    if (refreshed == null) return session;

    final updated = session.copyWith(
      accessToken: refreshed.accessToken,
      refreshToken: refreshed.refreshToken ?? session.refreshToken,
      expiresAtUtc: refreshed.expiresAtUtc,
      isOfflineMode: false,
    );
    await saveSession(updated);
    return updated;
  }

  Future<AuthSession> signOutToOfflineMode(AuthSession current) async {
    if (current.accessToken != null) {
      await _backend.auth.signOut(accessToken: current.accessToken!);
    }
    final offline = AuthSession(
      userId: current.userId,
      institutionId: current.institutionId,
      institutionCode: current.institutionCode,
      institutionName: current.institutionName,
      institutionType: current.institutionType,
      fullName: current.fullName,
      email: current.email,
      role: current.role,
      permissions: current.permissions,
      linkedStudentId: current.linkedStudentId,
      linkedAcademicNumber: current.linkedAcademicNumber,
      isOfflineMode: true,
    );
    await saveSession(offline);
    return offline;
  }
}
