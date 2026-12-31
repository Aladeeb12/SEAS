import '../entities/rbac_permissions.dart';
import '../entities/user_account_entity.dart';

/// Pure domain contract for Admin User Management, 6-Role RBAC, and Local PBKDF2 PIN Unlock.
abstract interface class UserManagementRepository {
  /// Watches all active/inactive user accounts inside an institution.
  Stream<List<UserAccountEntity>> watchUsers(String institutionId);

  /// Watches teachers within an institution (for Teacher Assignments & Exam management).
  Stream<List<UserAccountEntity>> watchTeachers(String institutionId);

  /// Lists active staff accounts for cached offline unlock selection.
  Future<List<UserAccountEntity>> listActiveAccounts(String institutionId);

  /// Creates or updates a user account along with role, granular permissions, and optional PBKDF2 PIN.
  Future<UserAccountEntity> upsertUser({
    String? id,
    required String institutionId,
    required String fullName,
    required String emailOrUsername,
    String? phone,
    String preferredLocale = 'ar',
    required AppRole role,
    UserPermissions? permissions,
    String? linkedStudentId,
    String? newLocalPin,
    bool isActive = true,
    String? actorUserId,
    String actorRole = 'institution_admin',
  });

  /// Updates only the granular permission flags of an existing user (Admin action + Audit Log).
  Future<UserAccountEntity> updateUserPermissions({
    required String userId,
    required UserPermissions permissions,
    String? actorUserId,
    String actorRole = 'institution_admin',
  });

  /// Enables or disables a user account (Admin action + Audit Log).
  Future<void> setUserActive({
    required String userId,
    required bool isActive,
    String? actorUserId,
    String actorRole = 'institution_admin',
  });

  /// Authenticates a local cached account using PBKDF2-HMAC-SHA256 verification.
  Future<UserAccountEntity?> authenticateLocal({
    required String emailOrUsername,
    required String pinOrPassword,
  });

  /// Returns ALL verified local accounts matching [emailOrUsername] & [pinOrPassword]
  /// across multiple local institutions on this device (supports multi-school teachers/staff).
  Future<List<UserAccountEntity>> authenticateLocalAll({
    required String emailOrUsername,
    required String pinOrPassword,
  }) async {
    final single = await authenticateLocal(
      emailOrUsername: emailOrUsername,
      pinOrPassword: pinOrPassword,
    );
    return single == null ? const <UserAccountEntity>[] : <UserAccountEntity>[single];
  }
}
