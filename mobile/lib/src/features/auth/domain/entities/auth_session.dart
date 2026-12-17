import 'rbac_permissions.dart';

/// Pure domain entity representing the active authenticated **SEAS OMR** session.
///
/// Supports all 6 commercial roles (`platform_admin`, `institution_admin`,
/// `teacher`, `exam_officer`, `student`, `guardian`).
/// Tokens are persisted EXCLUSIVELY in OS Secure Storage (`S1` remediation).
class AuthSession {
  final String userId;
  final String institutionId;
  final String institutionCode;
  final String institutionName;
  final String institutionType;
  final String fullName;
  final String email;
  final String role;
  final UserPermissions permissions;
  final String? linkedStudentId;
  final String? linkedAcademicNumber;
  final String? accessToken;
  final String? refreshToken;
  final DateTime? expiresAtUtc;
  final bool isOfflineMode;

  AuthSession({
    required this.userId,
    required this.institutionId,
    required this.institutionCode,
    required this.institutionName,
    this.institutionType = 'SCHOOL',
    required this.fullName,
    required this.email,
    required this.role,
    UserPermissions? permissions,
    this.linkedStudentId,
    this.linkedAcademicNumber,
    this.accessToken,
    this.refreshToken,
    this.expiresAtUtc,
    this.isOfflineMode = false,
  }) : permissions = permissions ?? UserPermissions.defaultsForRole(AppRole.fromWire(role));

  AppRole get appRole => AppRole.fromWire(role);

  bool get isStudentOrGuardian => appRole.isStudentOrGuardian;

  bool get isPlatformAdmin => appRole.isPlatformAdmin;

  bool get isAdmin => appRole.isAdmin;

  bool get hasCloudToken =>
      !isOfflineMode && accessToken != null && accessToken!.trim().isNotEmpty;

  bool get isTokenExpired {
    if (expiresAtUtc == null) return false;
    return DateTime.now().toUtc().isAfter(expiresAtUtc!.subtract(const Duration(minutes: 1)));
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'user_id': userId,
        'institution_id': institutionId,
        'institution_code': institutionCode,
        'institution_name': institutionName,
        'institution_type': institutionType,
        'full_name': fullName,
        'email': email,
        'role': role,
        'permissions': permissions.toJson(),
        'linked_student_id': linkedStudentId,
        'linked_academic_number': linkedAcademicNumber,
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'expires_at_utc': expiresAtUtc?.toUtc().toIso8601String(),
        'is_offline_mode': isOfflineMode,
      };

  factory AuthSession.fromJson(Map<String, dynamic> json) {
    final roleStr = (json['role'] as String?) ?? AppRole.teacher.wireValue;
    final parsedRole = AppRole.fromWire(roleStr);
    final rawPerms = json['permissions'];
    final perms = rawPerms is Map<String, dynamic>
        ? UserPermissions.fromJsonMap(rawPerms, role: parsedRole)
        : UserPermissions.defaultsForRole(parsedRole);

    return AuthSession(
      userId: json['user_id'] as String,
      institutionId: (json['institution_id'] as String?) ?? '',
      institutionCode: (json['institution_code'] as String?) ?? 'seas',
      institutionName: (json['institution_name'] as String?) ?? 'SEAS OMR',
      institutionType: (json['institution_type'] as String?) ?? 'SCHOOL',
      fullName: (json['full_name'] as String?) ?? '',
      email: (json['email'] as String?) ?? '',
      role: parsedRole.wireValue,
      permissions: perms,
      linkedStudentId: json['linked_student_id'] as String?,
      linkedAcademicNumber: json['linked_academic_number'] as String?,
      accessToken: json['access_token'] as String?,
      refreshToken: json['refresh_token'] as String?,
      expiresAtUtc: json['expires_at_utc'] != null
          ? DateTime.tryParse(json['expires_at_utc'] as String)?.toUtc()
          : null,
      isOfflineMode: (json['is_offline_mode'] as bool?) ?? false,
    );
  }

  AuthSession copyWith({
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
    UserPermissions? permissions,
    String? linkedStudentId,
    String? linkedAcademicNumber,
  }) {
    final nextRole = role ?? this.role;
    return AuthSession(
      userId: userId,
      institutionId: institutionId ?? this.institutionId,
      institutionCode: institutionCode ?? this.institutionCode,
      institutionName: institutionName ?? this.institutionName,
      institutionType: institutionType ?? this.institutionType,
      fullName: fullName ?? this.fullName,
      email: email,
      role: nextRole,
      permissions: permissions ?? this.permissions,
      linkedStudentId: linkedStudentId ?? this.linkedStudentId,
      linkedAcademicNumber: linkedAcademicNumber ?? this.linkedAcademicNumber,
      accessToken: accessToken ?? this.accessToken,
      refreshToken: refreshToken ?? this.refreshToken,
      expiresAtUtc: expiresAtUtc ?? this.expiresAtUtc,
      isOfflineMode: isOfflineMode ?? this.isOfflineMode,
    );
  }
}
