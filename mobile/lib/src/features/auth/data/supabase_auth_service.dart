import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../../core/config/supabase_config.dart';
import '../../academic/domain/entities/student_entity.dart';
import '../../academic/domain/repositories/student_repository.dart';
import '../../portal/domain/entities/learner_portal_models.dart';
import '../domain/entities/auth_session.dart';
import '../domain/entities/rbac_permissions.dart';
import '../domain/entities/user_account_entity.dart';
import '../domain/repositories/user_management_repository.dart';

/// Pure-HTTP Supabase Auth (GoTrue) + Local Offline Multi-Role RBAC Session Manager.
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

  /// Ensures a default offline Institution + Admin account exist so first-time users can log in immediately.
  Future<InstitutionEntity> ensureLocalWorkspaceBootstrapped({
    required StudentRepository studentRepo,
    required UserManagementRepository userRepo,
  }) async {
    final existing = await studentRepo.listInstitutions();
    final inst = existing.isNotEmpty
        ? existing.first
        : await studentRepo.upsertInstitution(
            id: _uuid.v4(),
            code: 'seas2026',
            name: 'المؤسسة التعليمية النموذجية',
            institutionType: 'SCHOOL',
            academicYear: '2026-2027',
          );

    await userRepo.ensureDefaultAdminAccount(
      institutionId: inst.id,
      adminName: 'مسؤول النظام',
      adminUsername: 'admin',
      defaultPin: '1234',
    );

    return inst;
  }

  /// Restores a previously signed-in session (or returns `null` to display the Unified Login Screen).
  Future<AuthSession?> loadSavedSession({
    required StudentRepository studentRepo,
    required UserManagementRepository userRepo,
  }) async {
    await ensureLocalWorkspaceBootstrapped(studentRepo: studentRepo, userRepo: userRepo);

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_sessionPrefsKey);
    if (raw == null || raw.isEmpty) return null;

    try {
      final session = AuthSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      if (!session.isReadOnlyPortal) {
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
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_sessionPrefsKey, jsonEncode(session.toJson()));
  }

  Future<void> clearSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_sessionPrefsKey);
  }

  /// Authenticates a local offline account managed by the Institution Admin (`admin` / `teacher` / `grader` / etc.).
  Future<AuthSession> signInLocalAccount({
    required String emailOrUsername,
    required String pinOrPassword,
    required StudentRepository studentRepo,
    required UserManagementRepository userRepo,
  }) async {
    await ensureLocalWorkspaceBootstrapped(studentRepo: studentRepo, userRepo: userRepo);

    final UserAccountEntity? user = await userRepo.authenticateLocal(
      emailOrUsername: emailOrUsername,
      pinOrPassword: pinOrPassword,
    );
    if (user == null) {
      throw Exception('اسم المستخدم أو رمز الدخول غير صحيح، أو أن الحساب موقوف من قِبل الإدارة.');
    }

    final inst = await studentRepo.watchInstitution(user.institutionId).first;
    final session = AuthSession(
      userId: user.id,
      institutionId: user.institutionId,
      institutionCode: inst?.code ?? 'seas2026',
      institutionName: inst?.name ?? 'المؤسسة التعليمية',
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

  /// Creates a strict Read-Only Learner/Guardian Portal session after verification.
  Future<AuthSession> createLearnerPortalSession(LearnerPortalSnapshot snapshot) async {
    final session = AuthSession(
      userId: snapshot.learnerId,
      institutionId: snapshot.institutionId,
      institutionCode: snapshot.institutionCode,
      institutionName: snapshot.institutionName,
      institutionType: snapshot.institutionType,
      fullName: snapshot.learnerName,
      email: snapshot.academicNumber,
      role: AppRole.student.wireValue,
      permissions: UserPermissions.readOnlyPortal,
      linkedStudentId: snapshot.learnerId,
      linkedAcademicNumber: snapshot.academicNumber,
      isOfflineMode: !snapshot.isFromCloud,
    );
    await saveSession(session);
    return session;
  }

  /// Signs into Supabase Auth (GoTrue) and loads the user's institution, branding, and granular RBAC permissions.
  Future<AuthSession> signInWithCloud({
    required String email,
    required String password,
    required StudentRepository studentRepo,
    AuthSession? fallbackLocalSession,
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
      final msg =
          (body['error_description'] ?? body['msg'] ?? body['message'] ?? 'فشل تسجيل الدخول السحابي')
              .toString();
      throw Exception(msg);
    }

    final accessToken = body['access_token'] as String;
    final refreshToken = body['refresh_token'] as String?;
    final expiresIn = (body['expires_in'] as num?)?.toInt() ?? 3600;
    final userObj = (body['user'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final userId = (userObj['id'] as String?) ?? fallbackLocalSession?.userId ?? _uuid.v4();

    var instId = fallbackLocalSession?.institutionId ?? _uuid.v4();
    var instName = fallbackLocalSession?.institutionName ?? 'المؤسسة التعليمية';
    var instCode = fallbackLocalSession?.institutionCode ?? 'seas2026';
    var instType = fallbackLocalSession?.institutionType ?? 'SCHOOL';
    String? logoBase64;
    var fullName = email.split('@').first;
    var role = 'teacher';
    String? linkedStudentId;
    Map<String, dynamic> rawPerms = const <String, dynamic>{};

    final profileUri = Uri.parse(
      '$_baseUrl/rest/v1/users?id=eq.$userId&select=id,institution_id,full_name,role,permissions,linked_student_id,institutions(id,code,name,institution_type,logo_base64)',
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
        linkedStudentId = row['linked_student_id'] as String?;
        if (row['permissions'] is Map<String, dynamic>) {
          rawPerms = row['permissions'] as Map<String, dynamic>;
        }
        final instMap = row['institutions'] as Map<String, dynamic>?;
        if (instMap != null) {
          instCode = (instMap['code'] as String?) ?? instCode;
          instName = (instMap['name'] as String?) ?? instName;
          instType = (instMap['institution_type'] as String?) ?? instType;
          logoBase64 = instMap['logo_base64'] as String?;
        }
      }
    }

    final parsedRole = AppRole.fromWire(role);
    if (!parsedRole.isReadOnlyPortal) {
      await studentRepo.upsertInstitution(
        id: instId,
        code: instCode,
        name: instName,
        institutionType: instType,
        logoBase64: logoBase64,
      );
    }

    final session = AuthSession(
      userId: userId,
      institutionId: instId,
      institutionCode: instCode,
      institutionName: instName,
      institutionType: instType,
      fullName: fullName,
      email: email.trim(),
      role: parsedRole.wireValue,
      permissions: UserPermissions.fromJsonMap(rawPerms, role: parsedRole),
      linkedStudentId: linkedStudentId,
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
      institutionType: current.institutionType,
      fullName: current.fullName,
      email: current.email,
      role: current.role,
      permissions: current.permissions,
      linkedStudentId: current.linkedStudentId,
      isOfflineMode: true,
    );
    await saveSession(offline);
    return offline;
  }
}
