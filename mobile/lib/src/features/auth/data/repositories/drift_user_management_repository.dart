import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/security/password_kdf.dart';
import '../../../../database/app_database.dart';
import '../../../../database/tables/core_tables.dart';
import '../../domain/entities/rbac_permissions.dart';
import '../../domain/entities/user_account_entity.dart';
import '../../domain/repositories/user_management_repository.dart';

/// Drift implementation of [UserManagementRepository] with PBKDF2-HMAC-SHA256
/// local PIN hashing (`S3` remediation) and append-only audit logging (`S7`).
class DriftUserManagementRepository implements UserManagementRepository {
  final AppDatabase _db;
  static const Uuid _uuid = Uuid();

  const DriftUserManagementRepository(this._db);

  /// Derives a salted PBKDF2-HMAC-SHA256 hash (`S3` fix — replaces legacy unsalted SHA-256).
  static String hashPin(String rawPin) => PasswordKdf.hashSecret(rawPin);

  static bool verifyPin(String rawPin, String storedHash) =>
      PasswordKdf.verifySecret(rawPin, storedHash);

  @override
  Stream<List<UserAccountEntity>> watchUsers(String institutionId) {
    final query = _db.select(_db.appUsers)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.asc(t.fullName)]);
    return query.watch().map((rows) => rows.map(_mapRow).toList());
  }

  @override
  Stream<List<UserAccountEntity>> watchTeachers(String institutionId) {
    final query = _db.select(_db.appUsers)
      ..where(
        (t) =>
            t.institutionId.equals(institutionId) &
            t.role.equals(AppRole.teacher.wireValue) &
            t.deletedAt.isNull(),
      )
      ..orderBy([(t) => OrderingTerm.asc(t.fullName)]);
    return query.watch().map((rows) => rows.map(_mapRow).toList());
  }

  @override
  Future<List<UserAccountEntity>> listActiveAccounts(String institutionId) async {
    final rows = await (_db.select(_db.appUsers)
          ..where(
            (t) =>
                t.institutionId.equals(institutionId) &
                t.isActive.equals(true) &
                t.deletedAt.isNull(),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.fullName)]))
        .get();
    return rows.map(_mapRow).toList();
  }

  @override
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
  }) async {
    if (role.isPlatformRole) {
      throw StateError('FORBIDDEN_ROLE: لا يمكن منح أدوار إدارة المنصة من داخل لوحة المؤسسة.');
    }
    final now = DateTime.now().toUtc();
    final cleanLogin = emailOrUsername.trim().toLowerCase();
    final effectivePerms = role.isStudentOrGuardian
        ? UserPermissions.readOnlyPortal
        : (role.isAdmin
            ? UserPermissions.fullAdmin
            : (permissions ?? UserPermissions.defaultsForRole(role)));

    return _db.transaction(() async {
      AppUserRow? existing;
      if (id != null) {
        existing = await (_db.select(_db.appUsers)..where((t) => t.id.equals(id))).getSingleOrNull();
        if (existing != null && existing.institutionId != institutionId) {
          throw StateError('CROSS_TENANT_USER_FORBIDDEN: لا يمكن تعديل مستخدم يتبع مؤسسة أخرى.');
        }
      }
      existing ??= await (_db.select(_db.appUsers)
            ..where(
              (t) =>
                  t.institutionId.equals(institutionId) &
                  t.emailOrUsername.equals(cleanLogin),
            ))
          .getSingleOrNull();

      final userId = existing?.id ?? id ?? _uuid.v4();
      final createdAt = existing?.createdAt ?? now;
      final pinHash = (newLocalPin != null && newLocalPin.trim().isNotEmpty)
          ? hashPin(newLocalPin)
          : existing?.localPinHash;

      await _db.into(_db.appUsers).insertOnConflictUpdate(
            AppUsersCompanion.insert(
              id: userId,
              institutionId: institutionId,
              fullName: fullName.trim(),
              emailOrUsername: cleanLogin,
              phone: Value(phone ?? existing?.phone),
              preferredLocale: Value(preferredLocale),
              role: Value(role.wireValue),
              permissionsJson: Value(effectivePerms.toJsonString()),
              linkedStudentId: Value(linkedStudentId ?? existing?.linkedStudentId),
              localPinHash: Value(pinHash),
              isActive: Value(isActive),
              createdAt: createdAt,
              updatedAt: now,
              deletedAt: const Value(null),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: actorUserId,
        actorRole: actorRole,
        action: existing == null ? 'user_created' : 'user_updated',
        entityType: 'users',
        entityId: userId,
        metadata: <String, dynamic>{
          'email_or_username': cleanLogin,
          'role': role.wireValue,
          'is_active': isActive,
        },
      );

      return UserAccountEntity(
        id: userId,
        institutionId: institutionId,
        fullName: fullName.trim(),
        emailOrUsername: cleanLogin,
        phone: phone ?? existing?.phone,
        preferredLocale: preferredLocale,
        role: role,
        permissions: effectivePerms,
        linkedStudentId: linkedStudentId ?? existing?.linkedStudentId,
        hasLocalPin: pinHash != null && pinHash.isNotEmpty,
        isActive: isActive,
        createdAtUtc: createdAt.toUtc(),
        updatedAtUtc: now,
        syncStatus: SyncStateValues.pending,
      );
    });
  }

  @override
  Future<UserAccountEntity> updateUserPermissions({
    required String userId,
    required UserPermissions permissions,
    String? actorUserId,
    String actorRole = 'institution_admin',
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final row =
          await (_db.select(_db.appUsers)..where((t) => t.id.equals(userId))).getSingleOrNull();
      if (row == null) {
        throw StateError('حساب المستخدم غير موجود: $userId');
      }
      final role = AppRole.fromWire(row.role);
      final enforcedPerms = role.isStudentOrGuardian
          ? UserPermissions.readOnlyPortal
          : (role.isAdmin ? UserPermissions.fullAdmin : permissions);

      await (_db.update(_db.appUsers)..where((t) => t.id.equals(userId))).write(
        AppUsersCompanion(
          permissionsJson: Value(enforcedPerms.toJsonString()),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      await _db.appendAuditLog(
        institutionId: row.institutionId,
        actorUserId: actorUserId,
        actorRole: actorRole,
        action: 'user_permissions_updated',
        entityType: 'users',
        entityId: userId,
        metadata: enforcedPerms.toJson(),
      );

      return UserAccountEntity(
        id: row.id,
        institutionId: row.institutionId,
        fullName: row.fullName,
        emailOrUsername: row.emailOrUsername,
        phone: row.phone,
        preferredLocale: row.preferredLocale,
        role: role,
        permissions: enforcedPerms,
        linkedStudentId: row.linkedStudentId,
        hasLocalPin: row.localPinHash != null && row.localPinHash!.isNotEmpty,
        isActive: row.isActive,
        createdAtUtc: row.createdAt.toUtc(),
        updatedAtUtc: now,
        syncStatus: SyncStateValues.pending,
      );
    });
  }

  @override
  Future<void> setUserActive({
    required String userId,
    required bool isActive,
    String? actorUserId,
    String actorRole = 'institution_admin',
  }) async {
    final now = DateTime.now().toUtc();
    await _db.transaction<void>(() async {
      final row =
          await (_db.select(_db.appUsers)..where((t) => t.id.equals(userId))).getSingleOrNull();
      if (row == null) return;

      await (_db.update(_db.appUsers)..where((t) => t.id.equals(userId))).write(
        AppUsersCompanion(
          isActive: Value(isActive),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      await _db.appendAuditLog(
        institutionId: row.institutionId,
        actorUserId: actorUserId,
        actorRole: actorRole,
        action: isActive ? 'user_activated' : 'user_suspended',
        entityType: 'users',
        entityId: userId,
      );
    });
  }

  static final Map<String, ({int failures, DateTime? lockedUntilUtc})> _localLockouts =
      <String, ({int failures, DateTime? lockedUntilUtc})>{};
  static const int _maxLocalFailures = 5;
  static const Duration _localLockoutDuration = Duration(minutes: 5);

  /// Clears in-memory lockout state (used in isolated unit tests).
  static void resetLocalLockoutsForTest() => _localLockouts.clear();

  @override
  Future<UserAccountEntity?> authenticateLocal({
    required String emailOrUsername,
    required String pinOrPassword,
  }) async {
    final matches = await authenticateLocalAll(
      emailOrUsername: emailOrUsername,
      pinOrPassword: pinOrPassword,
    );
    return matches.isEmpty ? null : matches.first;
  }

  @override
  Future<List<UserAccountEntity>> authenticateLocalAll({
    required String emailOrUsername,
    required String pinOrPassword,
  }) async {
    final cleanLogin = emailOrUsername.trim().toLowerCase();
    final now = DateTime.now().toUtc();
    final lockState = _localLockouts[cleanLogin];
    if (lockState != null && lockState.lockedUntilUtc != null && lockState.lockedUntilUtc!.isAfter(now)) {
      throw StateError(
        'ACCOUNT_TEMPORARILY_LOCKED: تم إيقاف المحاولات مؤقتاً لمدة 5 دقائق بسبب تكرار كلمة المرور الخاطئة.',
      );
    }

    // Use `.get()` ordered by most recently updated instead of `.getSingleOrNull()`
    // so having the same email in multiple local institutions never throws `Too many elements`!
    final rows = await (_db.select(_db.appUsers)
          ..where(
            (t) =>
                t.emailOrUsername.equals(cleanLogin) &
                t.isActive.equals(true) &
                t.deletedAt.isNull(),
          )
          ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
        .get();
    final matched = <UserAccountEntity>[];
    for (final row in rows) {
      final stored = row.localPinHash;
      if (stored != null && stored.isNotEmpty && verifyPin(pinOrPassword, stored)) {
        matched.add(_mapRow(row));
      }
    }
    if (matched.isNotEmpty) {
      _localLockouts.remove(cleanLogin);
      return matched;
    }
    final nextFailures = (lockState?.failures ?? 0) + 1;
    _localLockouts[cleanLogin] = (
      failures: nextFailures,
      lockedUntilUtc: nextFailures >= _maxLocalFailures ? now.add(_localLockoutDuration) : null,
    );
    return const <UserAccountEntity>[];
  }

  UserAccountEntity _mapRow(AppUserRow row) {
    final role = AppRole.fromWire(row.role);
    return UserAccountEntity(
      id: row.id,
      institutionId: row.institutionId,
      fullName: row.fullName,
      emailOrUsername: row.emailOrUsername,
      phone: row.phone,
      preferredLocale: row.preferredLocale,
      role: role,
      permissions: UserPermissions.fromJsonString(row.permissionsJson, role: role),
      linkedStudentId: row.linkedStudentId,
      hasLocalPin: row.localPinHash != null && row.localPinHash!.isNotEmpty,
      isActive: row.isActive,
      createdAtUtc: row.createdAt.toUtc(),
      updatedAtUtc: row.updatedAt.toUtc(),
      syncStatus: row.syncStatus,
    );
  }
}
