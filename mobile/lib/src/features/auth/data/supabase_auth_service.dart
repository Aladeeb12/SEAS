import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../../../core/backend/backend_gateway.dart';
import '../../../core/config/app_platform.dart';
import '../../../core/config/supabase_config.dart';
import '../../../core/security/secure_token_store.dart';
import '../../../infrastructure/backends/supabase/supabase_backend_adapter.dart';
import '../../academic/domain/repositories/student_repository.dart';
import '../domain/entities/auth_session.dart';
import '../domain/entities/rbac_permissions.dart';
import '../domain/entities/user_account_entity.dart';
import '../domain/repositories/user_management_repository.dart';

/// Authenticated Session Manager implementing Stage A + Pilot security invariants:
/// - `RC-2`: Never unmounts login UI during submission errors.
/// - `RC-3`: Strictly Fail-Closed when `public.users` profile is missing or inactive.
/// - `RC-4`: Single-flight JWT refresh lock + automatic startup refresh.
/// - `RC-5`: Remember Me persistence policy + Forgot Password + Portal Activation.
class SupabaseAuthService {
  static const String _secureSessionKey = 'seas_omr_v4_secure_session';
  static const Uuid _uuid = Uuid();

  final BackendGateway _backend;
  final SecureTokenStore _tokenStore;
  Future<AuthSession>? _activeRefreshFuture;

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

  /// Restores a previously authenticated session from OS-encrypted [SecureTokenStore]
  /// and transparently refreshes expired Cloud JWTs on startup (`RC-4` fix).
  Future<AuthSession?> loadSavedSession({
    required StudentRepository studentRepo,
  }) async {
    final raw = await _tokenStore.read(_secureSessionKey);
    if (raw == null || raw.isEmpty) return null;

    try {
      var session = AuthSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      if (session.hasCloudToken && session.isTokenExpired) {
        try {
          session = await refreshIfNeeded(session);
        } catch (_) {
          // Network unavailable on startup: preserve offline access instead of logging user out!
        }
      }
      _backend.auth.setSessionContext(
        sessionKey: session.sessionKey,
        activeInstitutionId: session.institutionId.isEmpty ? null : session.institutionId,
      );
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
    if (!session.rememberMe) {
      await _tokenStore.delete(_secureSessionKey);
      return;
    }
    await _tokenStore.write(_secureSessionKey, jsonEncode(session.toJson()));
  }

  Future<void> clearSession({String? accessToken}) async {
    if (accessToken != null && accessToken.trim().isNotEmpty) {
      await _backend.auth.signOut(accessToken: accessToken);
    }
    _backend.auth.setSessionContext(sessionKey: null, activeInstitutionId: null);
    await _tokenStore.delete(_secureSessionKey);
  }

  Future<void> sendPasswordResetEmail({required String email}) async {
    if (email.trim().isEmpty || !email.contains('@')) {
      throw Exception('يرجى إدخال بريد إلكتروني صحيح لاستعادة كلمة المرور.');
    }
    await _backend.auth.sendPasswordResetEmail(email: email.trim());
  }

  /// Activates a Student or Guardian account via the anti-enumeration Edge Function.
  Future<Map<String, dynamic>> activatePortalAccount({
    required String institutionCode,
    required String academicOrSeatingNumber,
    required String activationCode,
    required String newPassword,
  }) async {
    if (newPassword.length < 8) {
      throw Exception('يجب أن لا تقل كلمة المرور الجديدة عن 8 أحرف.');
    }
    return _backend.workflows.invokeWorkflow(
      workflowName: 'portal-activate-account',
      payload: <String, dynamic>{
        'institution_code': institutionCode.trim().toLowerCase(),
        'academic_or_seating_number': academicOrSeatingNumber.trim(),
        'activation_code': activationCode.trim().toUpperCase(),
        'new_password': newPassword,
      },
      accessToken: '',
    );
  }

  static String _resolvedServerPlatform() {
    final code = AppPlatform.platformCode;
    return switch (code) {
      'windows' || 'android' || 'ios' || 'linux' || 'web' => code,
      _ => 'windows',
    };
  }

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

    final rawCode = institutionCode.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]'), '');
    final baseCode = rawCode.isEmpty ? 'school' : rawCode;
    final uniqueCode = '$baseCode-${_uuid.v4().substring(0, 6)}';

    final inst = await studentRepo.upsertInstitution(
      id: _uuid.v4(),
      code: uniqueCode,
      name: institutionName.trim(),
      institutionType: institutionType,
      academicYear: '${DateTime.now().year}-${DateTime.now().year + 1}',
    );

    final user = await userRepo.upsertUser(
      institutionId: inst.id,
      fullName: adminFullName.trim(),
      emailOrUsername: adminEmail.trim(),
      role: AppRole.institutionOwner,
      permissions: UserPermissions.fullAdmin,
      newLocalPin: strongPin.trim(),
      isActive: true,
    );

    final session = AuthSession(
      userId: user.id,
      userScope: 'institution',
      institutionId: inst.id,
      institutionCode: inst.code,
      institutionName: inst.name,
      institutionType: inst.institutionType,
      fullName: user.fullName,
      email: user.emailOrUsername,
      role: user.role.wireValue,
      activeRoles: <String>[user.role.wireValue],
      permissions: user.permissions,
      isOfflineMode: true,
      rememberMe: true,
    );
    await saveSession(session);
    return session;
  }

  static bool _isNetworkOrTimeoutError(Object err) {
    if (err is SocketException || err is TimeoutException || err is HandshakeException || err is http.ClientException) {
      return true;
    }
    final msg = err.toString().toLowerCase();
    return msg.contains('timeoutexception') ||
        msg.contains('socketexception') ||
        msg.contains('handshakeexception') ||
        msg.contains('clientexception') ||
        msg.contains('failed host lookup') ||
        msg.contains('connection refused') ||
        msg.contains('network is unreachable');
  }

  Future<AuthSession> signInLocalAccount({
    required String emailOrUsername,
    required String pinOrPassword,
    required StudentRepository studentRepo,
    required UserManagementRepository userRepo,
    String? preferredInstitutionCode,
    bool rememberMe = true,
  }) async {
    final matches = await userRepo.authenticateLocalAll(
      emailOrUsername: emailOrUsername,
      pinOrPassword: pinOrPassword,
    );
    if (matches.isEmpty) {
      throw Exception('بيانات الدخول المحلية غير صحيحة، أو أن الحساب موقوف من قِبل الإدارة.');
    }

    final localMemberships = <InstitutionMembershipSummary>[];
    final instByUserId = <String, dynamic>{};
    for (final u in matches) {
      final inst = await studentRepo.watchInstitution(u.institutionId).first;
      instByUserId[u.id] = inst;
      if (!localMemberships.any((m) => m.institutionId == u.institutionId)) {
        localMemberships.add(
          InstitutionMembershipSummary(
            institutionId: u.institutionId,
            institutionCode: inst?.code ?? 'seas',
            institutionName: inst?.name ?? 'SEAS OMR',
            membershipStatus: 'active',
            isDefault: localMemberships.isEmpty,
          ),
        );
      }
    }

    var chosenUser = matches.first;
    final cleanCode = preferredInstitutionCode?.trim().toLowerCase() ?? '';
    if (cleanCode.isNotEmpty) {
      for (final u in matches) {
        final inst = instByUserId[u.id];
        final code = (inst?.code as String?)?.trim().toLowerCase() ?? '';
        final name = (inst?.name as String?)?.trim().toLowerCase() ?? '';
        if (code == cleanCode || name == cleanCode) {
          chosenUser = u;
          break;
        }
      }
    }

    final chosenInst = instByUserId[chosenUser.id];
    final session = AuthSession(
      userId: chosenUser.id,
      userScope: chosenUser.role.scope,
      institutionId: chosenUser.institutionId,
      institutionCode: (chosenInst?.code as String?) ?? 'seas',
      institutionName: (chosenInst?.name as String?) ?? 'SEAS OMR',
      institutionType: (chosenInst?.institutionType as String?) ?? 'SCHOOL',
      fullName: chosenUser.fullName,
      email: chosenUser.emailOrUsername,
      role: chosenUser.role.wireValue,
      activeRoles: <String>[chosenUser.role.wireValue],
      permissions: chosenUser.permissions,
      linkedStudentId: chosenUser.linkedStudentId,
      isOfflineMode: true,
      rememberMe: rememberMe,
      memberships: localMemberships,
    );
    await saveSession(session);
    return session;
  }

  /// Smart Unified Sign-In: ONE single login flow for Cloud AND Local/Offline accounts!
  /// - Tries Cloud Sign-In when an email is entered; if successful, returns the Cloud Session.
  /// - Supports optional [preferredInstitutionCode] for teachers/staff who work across >1 school.
  /// - Preserves real network/timeout errors instead of disguising slow internet as wrong password!
  Future<AuthSession> signInUnified({
    required String identifier,
    required String password,
    required StudentRepository studentRepo,
    required UserManagementRepository userRepo,
    String? preferredInstitutionCode,
    bool rememberMe = true,
    AuthSession? fallbackLocalSession,
  }) async {
    final cleanId = identifier.trim();
    if (cleanId.isEmpty || password.isEmpty) {
      throw Exception('يرجى إدخال البريد الإلكتروني أو اسم المستخدم وكلمة المرور.');
    }

    Object? cloudError;
    if (cleanId.contains('@')) {
      try {
        return await signInWithCloud(
          email: cleanId,
          password: password,
          preferredInstitutionCode: preferredInstitutionCode,
          rememberMe: rememberMe,
          studentRepo: studentRepo,
          fallbackLocalSession: fallbackLocalSession,
        ).timeout(const Duration(seconds: 25));
      } catch (e) {
        final msg = e.toString();
        // Fail-Closed Security Guard: NEVER fall back to local cached PIN when the Cloud
        // explicitly rejected the account as suspended or missing profile!
        if (msg.contains('موقوف') || msg.contains('ملف المستخدم') || msg.contains('رمز المدرسة المحدد')) {
          rethrow;
        }
        cloudError = e;
      }
    }

    // Transparently verify against local device accounts (never forces user to switch tabs!)
    try {
      return await signInLocalAccount(
        emailOrUsername: cleanId,
        pinOrPassword: password,
        preferredInstitutionCode: preferredInstitutionCode,
        rememberMe: rememberMe,
        studentRepo: studentRepo,
        userRepo: userRepo,
      );
    } catch (localErr) {
      final localMsg = localErr.toString();
      if (localMsg.contains('ACCOUNT_TEMPORARILY_LOCKED')) {
        rethrow;
      }
      if (cloudError != null) {
        final msg = cloudError.toString();
        if (msg.contains('موقوف') || msg.contains('ملف المستخدم') || msg.contains('رمز المدرسة المحدد')) {
          throw cloudError;
        }
        if (_isNetworkOrTimeoutError(cloudError)) {
          throw Exception(
            'انتهت مهلة الاتصال بالخادم السحابي أو أن اتصال الإنترنت ضعيف حالياً. تحقق من الشبكة وحاول مرة أخرى.',
          );
        }
      }
      throw Exception('بيانات الدخول غير صحيحة. تأكد من البريد الإلكتروني وكلمة المرور.');
    }
  }

  /// Primary Cloud SaaS Sign-In (Fail-Closed on missing profile + Parallel Multi-Role RBAC loading).
  Future<AuthSession> signInWithCloud({
    required String email,
    required String password,
    required StudentRepository studentRepo,
    String? preferredInstitutionCode,
    bool rememberMe = true,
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

    // RC-3 Fail-Closed Fix: NEVER synthesize a fallback teacher session if profile is missing!
    if (profile == null) {
      await _backend.auth.signOut(accessToken: tokens.accessToken);
      throw Exception(
        'لم يتم العثور على ملف المستخدم في قاعدة بيانات المؤسسة. تواصل مع مدير النظام لإكمال تفعيل الحساب.',
      );
    }

    if (profile['is_active'] == false) {
      await _backend.auth.signOut(accessToken: tokens.accessToken);
      throw Exception('هذا الحساب موقوف حالياً من قِبل إدارة المؤسسة.');
    }

    final userScope = (profile['user_scope'] as String?) ?? 'institution';
    var instId = (profile['institution_id'] as String?) ?? '';
    final fullName = (profile['full_name'] as String?) ?? email.split('@').first;
    final primaryRoleWire = (profile['role'] as String?) ?? AppRole.teacher.wireValue;
    final mustChangePassword = (profile['must_change_password'] as bool?) ?? false;

    var instCode = 'seas';
    var instName = 'SEAS OMR';
    var instType = 'SCHOOL';
    String? logoBase64;
    final instMap = profile['institutions'] as Map<String, dynamic>?;
    if (instMap != null) {
      instCode = (instMap['code'] as String?) ?? instCode;
      instName = (instMap['name'] as String?) ?? instName;
      instType = (instMap['institution_type'] as String?) ?? instType;
      logoBase64 = instMap['logo_base64'] as String?;
    }

    final candidateSessionKey = _uuid.v4();
    final membershipRows = userScope == 'institution'
        ? await _backend.auth.fetchUserMemberships(
            userId: tokens.userId,
            accessToken: tokens.accessToken,
          )
        : const <Map<String, dynamic>>[];

    final memberships = membershipRows
        .map(InstitutionMembershipSummary.fromJson)
        .where((m) => m.institutionId.isNotEmpty)
        .toList();

    // If user specified a school code (e.g. multi-school teacher), resolve target institution directly!
    final wantedCode = preferredInstitutionCode?.trim().toLowerCase() ?? '';
    if (wantedCode.isNotEmpty && memberships.isNotEmpty) {
      final matched = memberships.where(
        (m) =>
            m.institutionCode.trim().toLowerCase() == wantedCode ||
            m.institutionName.trim().toLowerCase() == wantedCode,
      );
      if (matched.isEmpty) {
        await _backend.auth.signOut(accessToken: tokens.accessToken);
        throw Exception('رمز المدرسة المحدد «$preferredInstitutionCode» غير مرتبط بهذا الحساب.');
      }
      final target = matched.first;
      instId = target.institutionId;
      instCode = target.institutionCode;
      instName = target.institutionName;
    }

    String? registeredSessionKey;
    if (userScope == 'institution' && instId.isNotEmpty) {
      // Clear any stale session key first; send only verified activeInstitutionId while registering
      _backend.auth.setSessionContext(sessionKey: null, activeInstitutionId: instId);
      try {
        await _backend.workflows.invokeWorkflow(
          workflowName: 'auth-switch-institution',
          payload: <String, dynamic>{
            'action': 'switch',
            'session_key': candidateSessionKey,
            'target_institution_id': instId,
            'device_label': 'SEAS ${_resolvedServerPlatform()}',
            'platform': _resolvedServerPlatform(),
          },
          accessToken: tokens.accessToken,
        );
        registeredSessionKey = candidateSessionKey;
      } catch (_) {
        // Fallback cleanly to Priority-2 `x-seas-institution-id` without poisoning RLS
        registeredSessionKey = null;
      }
      _backend.auth.setSessionContext(
        sessionKey: registeredSessionKey,
        activeInstitutionId: instId,
      );
    } else {
      _backend.auth.setSessionContext(sessionKey: null, activeInstitutionId: null);
    }

    // Fetch RBAC roles & overrides AFTER session registration so PostgREST carries `x-seas-session-id`!
    final rbacBundle = await _backend.auth.fetchUserRbac(
      userId: tokens.userId,
      accessToken: tokens.accessToken,
    );

    final roleRows = (rbacBundle['roles'] as List<dynamic>?) ?? const <dynamic>[];
    final overrideRows = (rbacBundle['overrides'] as List<dynamic>?) ?? const <dynamic>[];

    final activeRoles = roleRows
        .whereType<Map<String, dynamic>>()
        .where((r) {
          final scope = r['role_scope']?.toString();
          final roleInst = r['institution_id']?.toString() ?? '';
          if (scope != null && scope != userScope) return false;
          if (userScope == 'institution' && instId.isNotEmpty && roleInst.isNotEmpty) {
            return roleInst == instId;
          }
          return true;
        })
        .map((r) => r['role_code']?.toString() ?? '')
        .where((c) => c.isNotEmpty)
        .toList();
    if (activeRoles.isEmpty && primaryRoleWire.isNotEmpty) {
      activeRoles.add(primaryRoleWire);
    }

    final allowOverrides = <String>[];
    final denyOverrides = <String>[];
    for (final ov in overrideRows) {
      final m = ov as Map<String, dynamic>;
      final ovScope = m['permission_scope']?.toString();
      final ovInst = m['institution_id']?.toString() ?? '';
      if (ovScope != null && ovScope != userScope) continue;
      if (userScope == 'institution' && instId.isNotEmpty && ovInst.isNotEmpty && ovInst != instId) {
        continue;
      }
      final code = m['permission_code']?.toString() ?? '';
      final effect = m['effect']?.toString() ?? '';
      if (code.isEmpty) continue;
      if (effect == 'allow') allowOverrides.add(code);
      if (effect == 'deny') denyOverrides.add(code);
    }

    final effectiveCodes = RbacEvaluator.computeEffectivePermissions(
      activeRoles: activeRoles,
      allowOverrides: allowOverrides,
      denyOverrides: denyOverrides,
    );
    final parsedRole = AppRole.fromWire(activeRoles.first);
    final resolvedPerms = parsedRole.isStudentOrGuardian
        ? UserPermissions.readOnlyPortal
        : UserPermissions.fromEffectiveCodes(effectiveCodes);

    String? linkedStudentId;
    String? linkedAcademicNumber;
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

    if (parsedRole.isStaff && instId.isNotEmpty) {
      // Cache institution branding locally WITHOUT enqueuing an `institutions` UPSERT
      // (INSERT on `public.institutions` is strictly restricted to platform admins by RLS!)
      await studentRepo.upsertInstitution(
        id: instId,
        code: instCode,
        name: instName,
        institutionType: instType,
        logoBase64: logoBase64,
        enqueueOutbox: false,
      );
    }

    final session = AuthSession(
      userId: tokens.userId,
      userScope: userScope,
      institutionId: instId,
      institutionCode: instCode,
      institutionName: instName,
      institutionType: instType,
      fullName: fullName,
      email: tokens.email,
      role: parsedRole.wireValue,
      activeRoles: activeRoles,
      effectivePermissions: effectiveCodes,
      permissions: resolvedPerms,
      linkedStudentId: linkedStudentId,
      linkedAcademicNumber: linkedAcademicNumber,
      accessToken: tokens.accessToken,
      refreshToken: tokens.refreshToken,
      expiresAtUtc: tokens.expiresAtUtc,
      isOfflineMode: false,
      mustChangePassword: mustChangePassword,
      rememberMe: rememberMe,
      sessionKey: registeredSessionKey,
      memberships: memberships,
    );

    await saveSession(session);
    return session;
  }

  /// Stage 2: Switches active institution strictly for THIS device session via
  /// `auth-switch-institution` (never mutates `users.institution_id` or other devices!).
  Future<AuthSession> switchActiveInstitution({
    required AuthSession currentSession,
    required String targetInstitutionId,
    StudentRepository? studentRepo,
    String deviceLabel = 'SEAS Client',
    String? platform,
  }) async {
    if (!currentSession.hasCloudToken) {
      throw StateError('CLOUD_SESSION_REQUIRED: Switching institutions requires an active cloud session.');
    }
    final activeSessionKey = currentSession.sessionKey ?? _uuid.v4();
    final resolvedPlatform = platform ?? _resolvedServerPlatform();
    final response = await _backend.workflows.invokeWorkflow(
      workflowName: 'auth-switch-institution',
      payload: <String, dynamic>{
        'action': 'switch',
        'session_key': activeSessionKey,
        'target_institution_id': targetInstitutionId,
        'device_label': deviceLabel,
        'platform': resolvedPlatform,
      },
      accessToken: currentSession.accessToken!,
    );

    final instMap = (response['active_institution'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final switchedRoles = ((response['active_roles'] as List<dynamic>?) ?? const <dynamic>[])
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toList();
    final switchedPerms = ((response['effective_permissions'] as List<dynamic>?) ?? const <dynamic>[])
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toSet();
    final primaryRole = switchedRoles.isNotEmpty ? switchedRoles.first : currentSession.role;
    final parsedRole = AppRole.fromWire(primaryRole);

    _backend.auth.setSessionContext(
      sessionKey: activeSessionKey,
      activeInstitutionId: targetInstitutionId,
    );

    final nextCode = (instMap['code'] as String?) ?? currentSession.institutionCode;
    final nextName = (instMap['name'] as String?) ?? currentSession.institutionName;
    final nextType = (instMap['institution_type'] as String?) ?? currentSession.institutionType;

    if (studentRepo != null && parsedRole.isStaff && targetInstitutionId.isNotEmpty) {
      await studentRepo.upsertInstitution(
        id: targetInstitutionId,
        code: nextCode,
        name: nextName,
        institutionType: nextType,
        enqueueOutbox: false,
      );
    }

    final updated = AuthSession(
      userId: currentSession.userId,
      userScope: currentSession.userScope,
      institutionId: targetInstitutionId,
      institutionCode: nextCode,
      institutionName: nextName,
      institutionType: nextType,
      fullName: currentSession.fullName,
      email: currentSession.email,
      role: parsedRole.wireValue,
      activeRoles: switchedRoles,
      effectivePermissions: switchedPerms,
      permissions: parsedRole.isStudentOrGuardian
          ? UserPermissions.readOnlyPortal
          : UserPermissions.fromEffectiveCodes(switchedPerms),
      linkedStudentId: null,
      linkedAcademicNumber: null,
      accessToken: currentSession.accessToken,
      refreshToken: currentSession.refreshToken,
      expiresAtUtc: currentSession.expiresAtUtc,
      isOfflineMode: currentSession.isOfflineMode,
      mustChangePassword: currentSession.mustChangePassword,
      rememberMe: currentSession.rememberMe,
      sessionKey: activeSessionKey,
      memberships: currentSession.memberships,
    );
    await saveSession(updated);
    return updated;
  }

  /// Single-flight JWT refresh (`RC-4` fix) preventing concurrent refresh token races.
  Future<AuthSession> refreshIfNeeded(AuthSession session) {
    if (!session.hasCloudToken || !session.isTokenExpired || session.refreshToken == null) {
      return Future<AuthSession>.value(session);
    }
    if (_activeRefreshFuture != null) {
      return _activeRefreshFuture!;
    }
    final future = _performRefresh(session).whenComplete(() => _activeRefreshFuture = null);
    _activeRefreshFuture = future;
    return future;
  }

  Future<AuthSession> _performRefresh(AuthSession session) async {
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
    _backend.auth.setSessionContext(sessionKey: null, activeInstitutionId: null);
    final offline = AuthSession(
      userId: current.userId,
      userScope: current.userScope,
      institutionId: current.institutionId,
      institutionCode: current.institutionCode,
      institutionName: current.institutionName,
      institutionType: current.institutionType,
      fullName: current.fullName,
      email: current.email,
      role: current.role,
      activeRoles: current.activeRoles,
      effectivePermissions: current.effectivePermissions,
      permissions: current.permissions,
      linkedStudentId: current.linkedStudentId,
      linkedAcademicNumber: current.linkedAcademicNumber,
      isOfflineMode: true,
      rememberMe: current.rememberMe,
    );
    await saveSession(offline);
    return offline;
  }
}
