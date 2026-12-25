import 'rbac_permissions.dart';

/// Pure domain value object representing one active institution membership for
/// a multi-institution user account (Stage 2 Identity Integration).
class InstitutionMembershipSummary {
  final String institutionId;
  final String institutionCode;
  final String institutionName;
  final String membershipStatus;
  final bool isDefault;

  const InstitutionMembershipSummary({
    required this.institutionId,
    required this.institutionCode,
    required this.institutionName,
    this.membershipStatus = 'active',
    this.isDefault = false,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'institution_id': institutionId,
        'institution_code': institutionCode,
        'institution_name': institutionName,
        'membership_status': membershipStatus,
        'is_default': isDefault,
      };

  factory InstitutionMembershipSummary.fromJson(Map<String, dynamic> json) {
    final inst = json['institutions'] is Map<String, dynamic>
        ? json['institutions'] as Map<String, dynamic>
        : const <String, dynamic>{};
    return InstitutionMembershipSummary(
      institutionId: (json['institution_id'] ?? inst['id'] ?? '').toString(),
      institutionCode: (json['institution_code'] ?? inst['code'] ?? 'seas').toString(),
      institutionName: (json['institution_name'] ?? inst['name'] ?? 'SEAS OMR').toString(),
      membershipStatus: (json['membership_status'] ?? 'active').toString(),
      isDefault: (json['is_default'] as bool?) ?? false,
    );
  }
}

/// Pure domain entity representing the active authenticated **SEAS OMR** session.
///
/// Supports multi-role RBAC across all 15 commercial roles (`4 Platform` + `11 Institution`
/// including `accountant`, `student`, `guardian`), Single-Tenant-Per-Account binding,
/// Remember Me persistence policy, and forced password change state.
class AuthSession {
  final String userId;
  final String userScope; // 'platform' | 'institution'
  final String institutionId;
  final String institutionCode;
  final String institutionName;
  final String institutionType;
  final String fullName;
  final String email;
  final String role;
  final List<String> activeRoles;
  final Set<String> effectivePermissions;
  final UserPermissions permissions;
  final String? linkedStudentId;
  final String? linkedAcademicNumber;
  final String? accessToken;
  final String? refreshToken;
  final DateTime? expiresAtUtc;
  final bool isOfflineMode;
  final bool mustChangePassword;
  final bool rememberMe;
  final String? sessionKey;
  final List<InstitutionMembershipSummary> memberships;

  AuthSession({
    required this.userId,
    this.userScope = 'institution',
    required this.institutionId,
    required this.institutionCode,
    required this.institutionName,
    this.institutionType = 'SCHOOL',
    required this.fullName,
    required this.email,
    required this.role,
    List<String>? activeRoles,
    Set<String>? effectivePermissions,
    UserPermissions? permissions,
    this.linkedStudentId,
    this.linkedAcademicNumber,
    this.accessToken,
    this.refreshToken,
    this.expiresAtUtc,
    this.isOfflineMode = false,
    this.mustChangePassword = false,
    this.rememberMe = true,
    this.sessionKey,
    this.memberships = const <InstitutionMembershipSummary>[],
  })  : activeRoles = activeRoles ?? <String>[role],
        effectivePermissions = effectivePermissions ??
            RbacEvaluator.computeEffectivePermissions(activeRoles: activeRoles ?? <String>[role]),
        permissions = permissions ??
            (effectivePermissions != null && effectivePermissions.isNotEmpty
                ? UserPermissions.fromEffectiveCodes(effectivePermissions)
                : UserPermissions.defaultsForRole(AppRole.fromWire(role)));

  AppRole get appRole => AppRole.fromWire(role);

  bool get isPlatformScope => userScope == 'platform' || appRole.isPlatformRole;

  bool get isStudentOrGuardian => appRole.isStudentOrGuardian && activeRoles.every(
        (r) => r == 'student' || r == 'guardian',
      );

  bool get isPlatformAdmin =>
      userScope == 'platform' &&
      (activeRoles.contains('platform_super_admin') || appRole.isPlatformAdmin);

  /// Institutional administration is deliberately distinct from platform
  /// administration. Platform staff must never enter institution operations
  /// merely because their role is an administrative role at platform scope.
  bool get isInstitutionAdmin =>
      userScope == 'institution' &&
      (activeRoles.contains('institution_owner') ||
          activeRoles.contains('institution_admin') ||
          appRole.isInstitutionAdmin);

  /// Compatibility alias for screens that mean institution administration.
  bool get isAdmin => isInstitutionAdmin;

  bool hasRole(String roleCode) => activeRoles.contains(roleCode) || role == roleCode;

  bool hasPermission(String permissionCode) => effectivePermissions.contains(permissionCode);

  bool get hasCloudToken =>
      !isOfflineMode && accessToken != null && accessToken!.trim().isNotEmpty;

  bool get isTokenExpired {
    if (expiresAtUtc == null) return false;
    return DateTime.now().toUtc().isAfter(expiresAtUtc!.subtract(const Duration(minutes: 1)));
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'user_id': userId,
        'user_scope': userScope,
        'institution_id': institutionId,
        'institution_code': institutionCode,
        'institution_name': institutionName,
        'institution_type': institutionType,
        'full_name': fullName,
        'email': email,
        'role': role,
        'active_roles': activeRoles,
        'effective_permissions': effectivePermissions.toList(),
        'permissions': permissions.toJson(),
        'linked_student_id': linkedStudentId,
        'linked_academic_number': linkedAcademicNumber,
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'expires_at_utc': expiresAtUtc?.toUtc().toIso8601String(),
        'is_offline_mode': isOfflineMode,
        'must_change_password': mustChangePassword,
        'remember_me': rememberMe,
        'session_key': sessionKey,
        'memberships': memberships.map((m) => m.toJson()).toList(),
      };

  factory AuthSession.fromJson(Map<String, dynamic> json) {
    final roleStr = (json['role'] as String?) ?? AppRole.teacher.wireValue;
    final parsedRole = AppRole.fromWire(roleStr);
    final rawRoles = (json['active_roles'] as List<dynamic>?)
            ?.map((e) => e.toString())
            .toList() ??
        <String>[parsedRole.wireValue];
    final rawEffective = (json['effective_permissions'] as List<dynamic>?)
        ?.map((e) => e.toString())
        .toSet();
    final rawPerms = json['permissions'];
    final perms = rawPerms is Map<String, dynamic>
        ? UserPermissions.fromJsonMap(rawPerms, role: parsedRole)
        : (rawEffective != null
            ? UserPermissions.fromEffectiveCodes(rawEffective)
            : UserPermissions.defaultsForRole(parsedRole));

    return AuthSession(
      userId: json['user_id'] as String,
      userScope: (json['user_scope'] as String?) ?? parsedRole.scope,
      institutionId: (json['institution_id'] as String?) ?? '',
      institutionCode: (json['institution_code'] as String?) ?? 'seas',
      institutionName: (json['institution_name'] as String?) ?? 'SEAS OMR',
      institutionType: (json['institution_type'] as String?) ?? 'SCHOOL',
      fullName: (json['full_name'] as String?) ?? '',
      email: (json['email'] as String?) ?? '',
      role: parsedRole.wireValue,
      activeRoles: rawRoles,
      effectivePermissions: rawEffective,
      permissions: perms,
      linkedStudentId: json['linked_student_id'] as String?,
      linkedAcademicNumber: json['linked_academic_number'] as String?,
      accessToken: json['access_token'] as String?,
      refreshToken: json['refresh_token'] as String?,
      expiresAtUtc: json['expires_at_utc'] != null
          ? DateTime.tryParse(json['expires_at_utc'] as String)?.toUtc()
          : null,
      isOfflineMode: (json['is_offline_mode'] as bool?) ?? false,
      mustChangePassword: (json['must_change_password'] as bool?) ?? false,
      rememberMe: (json['remember_me'] as bool?) ?? true,
      sessionKey: json['session_key'] as String?,
      memberships: (json['memberships'] as List<dynamic>?)
              ?.whereType<Map<String, dynamic>>()
              .map(InstitutionMembershipSummary.fromJson)
              .toList() ??
          const <InstitutionMembershipSummary>[],
    );
  }

  AuthSession copyWith({
    String? userScope,
    String? accessToken,
    String? refreshToken,
    DateTime? expiresAtUtc,
    bool? isOfflineMode,
    String? institutionId,
    String? institutionCode,
    String? institutionName,
    String? institutionType,
    String? fullName,
    String? role,
    List<String>? activeRoles,
    Set<String>? effectivePermissions,
    UserPermissions? permissions,
    String? linkedStudentId,
    String? linkedAcademicNumber,
    bool? mustChangePassword,
    bool? rememberMe,
    String? sessionKey,
    List<InstitutionMembershipSummary>? memberships,
  }) {
    return AuthSession(
      userId: userId,
      userScope: userScope ?? this.userScope,
      institutionId: institutionId ?? this.institutionId,
      institutionCode: institutionCode ?? this.institutionCode,
      institutionName: institutionName ?? this.institutionName,
      institutionType: institutionType ?? this.institutionType,
      fullName: fullName ?? this.fullName,
      email: email,
      role: role ?? this.role,
      activeRoles: activeRoles ?? this.activeRoles,
      effectivePermissions: effectivePermissions ?? this.effectivePermissions,
      permissions: permissions ?? this.permissions,
      linkedStudentId: linkedStudentId ?? this.linkedStudentId,
      linkedAcademicNumber: linkedAcademicNumber ?? this.linkedAcademicNumber,
      accessToken: accessToken ?? this.accessToken,
      refreshToken: refreshToken ?? this.refreshToken,
      expiresAtUtc: expiresAtUtc ?? this.expiresAtUtc,
      isOfflineMode: isOfflineMode ?? this.isOfflineMode,
      mustChangePassword: mustChangePassword ?? this.mustChangePassword,
      rememberMe: rememberMe ?? this.rememberMe,
      sessionKey: sessionKey ?? this.sessionKey,
      memberships: memberships ?? this.memberships,
    );
  }
}
