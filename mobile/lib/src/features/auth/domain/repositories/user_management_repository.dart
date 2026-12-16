import '../entities/rbac_permissions.dart';
import '../entities/user_account_entity.dart';

/// Pure domain contract for Admin User Management, Granular RBAC Permissions & Offline Local Login.
abstract interface class UserManagementRepository {
  /// Ensures a default Admin account exists locally on first run so the Admin can immediately log in offline.
  Future<UserAccountEntity> ensureDefaultAdminAccount({
    required String institutionId,
    String adminName = 'مسؤول النظام',
    String adminUsername = 'admin',
    String defaultPin = '1234',
  });

  /// Watches all active/inactive user accounts inside an institution.
  Stream<List<UserAccountEntity>> watchUsers(String institutionId);

  /// Lists active staff accounts for the Offline Login screen selector.
  Future<List<UserAccountEntity>> listActiveAccounts(String institutionId);

  /// Creates or updates a user account along with their role, granular permissions, and optional local PIN.
  Future<UserAccountEntity> upsertUser({
    String? id,
    required String institutionId,
    required String fullName,
    required String emailOrUsername,
    required AppRole role,
    UserPermissions? permissions,
    String? linkedStudentId,
    String? newLocalPin,
    bool isActive = true,
  });

  /// Updates only the granular permission flags of an existing user (Admin action).
  Future<UserAccountEntity> updateUserPermissions({
    required String userId,
    required UserPermissions permissions,
  });

  /// Enables or disables a user account (Admin action).
  Future<void> setUserActive({
    required String userId,
    required bool isActive,
  });

  /// Authenticates a local offline account using username/email and PIN/password.
  Future<UserAccountEntity?> authenticateLocal({
    required String emailOrUsername,
    required String pinOrPassword,
  });
}
