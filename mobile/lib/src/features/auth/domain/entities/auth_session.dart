/// Pure domain entity representing the active user session (Cloud Authenticated or Offline Local).
class AuthSession {
  final String userId;
  final String institutionId;
  final String institutionCode;
  final String institutionName;
  final String fullName;
  final String email;
  final String role; // admin | teacher | grader
  final String? accessToken;
  final String? refreshToken;
  final DateTime? expiresAtUtc;
  final bool isOfflineMode;

  const AuthSession({
    required this.userId,
    required this.institutionId,
    required this.institutionCode,
    required this.institutionName,
    required this.fullName,
    required this.email,
    required this.role,
    this.accessToken,
    this.refreshToken,
    this.expiresAtUtc,
    this.isOfflineMode = true,
  });

  bool get hasCloudToken =>
      !isOfflineMode && accessToken != null && accessToken!.trim().isNotEmpty;

  bool get isTokenExpired {
    if (expiresAtUtc == null) return false;
    return DateTime.now().toUtc().isAfter(expiresAtUtc!.subtract(const Duration(minutes: 1)));
  }

  Map<String, dynamic> toJson() => {
        'user_id': userId,
        'institution_id': institutionId,
        'institution_code': institutionCode,
        'institution_name': institutionName,
        'full_name': fullName,
        'email': email,
        'role': role,
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'expires_at_utc': expiresAtUtc?.toUtc().toIso8601String(),
        'is_offline_mode': isOfflineMode,
      };

  factory AuthSession.fromJson(Map<String, dynamic> json) => AuthSession(
        userId: json['user_id'] as String,
        institutionId: json['institution_id'] as String,
        institutionCode: (json['institution_code'] as String?) ?? 'seas_local',
        institutionName: (json['institution_name'] as String?) ?? 'مؤسسة SEAS التعليمية',
        fullName: (json['full_name'] as String?) ?? 'المدرس',
        email: (json['email'] as String?) ?? '',
        role: (json['role'] as String?) ?? 'teacher',
        accessToken: json['access_token'] as String?,
        refreshToken: json['refresh_token'] as String?,
        expiresAtUtc: json['expires_at_utc'] != null
            ? DateTime.tryParse(json['expires_at_utc'] as String)?.toUtc()
            : null,
        isOfflineMode: (json['is_offline_mode'] as bool?) ?? true,
      );

  AuthSession copyWith({
    String? accessToken,
    String? refreshToken,
    DateTime? expiresAtUtc,
    bool? isOfflineMode,
    String? institutionId,
    String? institutionName,
    String? fullName,
    String? role,
  }) {
    return AuthSession(
      userId: userId,
      institutionId: institutionId ?? this.institutionId,
      institutionCode: institutionCode,
      institutionName: institutionName ?? this.institutionName,
      fullName: fullName ?? this.fullName,
      email: email,
      role: role ?? this.role,
      accessToken: accessToken ?? this.accessToken,
      refreshToken: refreshToken ?? this.refreshToken,
      expiresAtUtc: expiresAtUtc ?? this.expiresAtUtc,
      isOfflineMode: isOfflineMode ?? this.isOfflineMode,
    );
  }
}
