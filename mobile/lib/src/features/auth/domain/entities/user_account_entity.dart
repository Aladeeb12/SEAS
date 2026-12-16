import 'rbac_permissions.dart';

/// Pure domain entity representing a managed Institution User account with Granular RBAC permissions.
class UserAccountEntity {
  final String id;
  final String institutionId;
  final String fullName;
  final String emailOrUsername;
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
    required this.role,
    required this.permissions,
    this.linkedStudentId,
    this.hasLocalPin = false,
    this.isActive = true,
    required this.createdAtUtc,
    required this.updatedAtUtc,
    this.syncStatus = 'pending',
  });

  Map<String, dynamic> toSupabaseJson() => {
        'id': id,
        'institution_id': institutionId,
        'full_name': fullName,
        'email_or_username': emailOrUsername,
        'role': role.wireValue,
        'permissions': permissions.toJson(),
        'linked_student_id': linkedStudentId,
        'is_active': isActive,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': null,
      };
}
