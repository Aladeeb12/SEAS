import 'rbac_permissions.dart';

/// Pure domain entity representing a managed Institution User account with 6-Role RBAC.
class UserAccountEntity {
  final String id;
  final String institutionId;
  final String fullName;
  final String emailOrUsername;
  final String? phone;
  final String preferredLocale;
  final AppRole role;
  final UserPermissions permissions;
  final String? linkedStudentId;
  final bool hasLocalPin;
  final bool isActive;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;
  final String syncStatus;

  const UserAccountEntity({
    required this.id,
    required this.institutionId,
    required this.fullName,
    required this.emailOrUsername,
    this.phone,
    this.preferredLocale = 'ar',
    required this.role,
    required this.permissions,
    this.linkedStudentId,
    this.hasLocalPin = false,
    this.isActive = true,
    required this.createdAtUtc,
    required this.updatedAtUtc,
    this.syncStatus = 'pending',
  });

  Map<String, dynamic> toSupabaseJson() => <String, dynamic>{
        'id': id,
        'institution_id': institutionId,
        'full_name': fullName,
        'email_or_username': emailOrUsername,
        'phone': phone,
        'preferred_locale': preferredLocale,
        'role': role.wireValue,
        'permissions': permissions.toJson(),
        'linked_student_id': linkedStudentId,
        'is_active': isActive,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': null,
      };
}
