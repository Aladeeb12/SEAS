import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../../database/app_database.dart';
import '../../../../database/tables/core_tables.dart';
import '../../domain/entities/rbac_permissions.dart';
import '../../domain/entities/user_account_entity.dart';
import '../../domain/repositories/user_management_repository.dart';

/// Offline-First Drift implementation of [UserManagementRepository].
class DriftUserManagementRepository implements UserManagementRepository {
  final AppDatabase _db;
  static const Uuid _uuid = Uuid();

  const DriftUserManagementRepository(this._db);

  static String hashPin(String rawPin) {
    final normalized = rawPin.trim();
    return sha256.convert(utf8.encode('SEAS_PIN_V3::$normalized')).toString();
  }

  @override
  Future<UserAccountEntity> ensureDefaultAdminAccount({
    required String institutionId,
    String adminName = 'مسؤول النظام',
    String adminUsername = 'admin',
    String defaultPin = '1234',
  }) async {
    final existingAdmins = await (_db.select(_db.appUsers)
          ..where(
            (t) =>
                t.institutionId.equals(institutionId) &
                t.role.equals(AppRole.admin.wireValue) &
                t.deletedAt.isNull(),
          ))
        .get();
    if (existingAdmins.isNotEmpty) {
      return _mapRow(existingAdmins.first);
    }

    return upsertUser(
      institutionId: institutionId,
      fullName: adminName,
      emailOrUsername: adminUsername,
      role: AppRole.admin,
      permissions: UserPermissions.fullAdmin,
      newLocalPin: defaultPin,
      isActive: true,
    );
  }

  @override
  Stream<List<UserAccountEntity>> watchUsers(String institutionId) {
    final query = _db.select(_db.appUsers)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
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
    required AppRole role,
    UserPermissions? permissions,
    String? linkedStudentId,
    String? newLocalPin,
    bool isActive = true,
  }) async {
    final now = DateTime.now().toUtc();
    final cleanLogin = emailOrUsername.trim().toLowerCase();
    final effectivePerms = role.isReadOnlyPortal
        ? UserPermissions.readOnlyPortal
        : (permissions ?? UserPermissions.defaultsForRole(role));

    return _db.transaction(() async {
      AppUserRow? existing;
      if (id != null) {
        existing = await (_db.select(_db.appUsers)..where((t) => t.id.equals(id))).getSingleOrNull();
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

      final entity = UserAccountEntity(
        id: userId,
        institutionId: institutionId,
        fullName: fullName.trim(),
        emailOrUsername: cleanLogin,
        role: role,
        permissions: effectivePerms,
        linkedStudentId: linkedStudentId ?? existing?.linkedStudentId,
        hasLocalPin: pinHash != null && pinHash.isNotEmpty,
        isActive: isActive,
        createdAtUtc: createdAt.toUtc(),
        updatedAtUtc: now,
        syncStatus: SyncStateValues.pending,
      );

      return entity;
    });
  }

  @override
  Future<UserAccountEntity> updateUserPermissions({
    required String userId,
    required UserPermissions permissions,
  }) async {
    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final row =
          await (_db.select(_db.appUsers)..where((t) => t.id.equals(userId))).getSingleOrNull();
      if (row == null) {
        throw StateError('حساب المستخدم غير موجود: $userId');
      }
      final role = AppRole.fromWire(row.role);
      final enforcedPerms = role.isReadOnlyPortal ? UserPermissions.readOnlyPortal : permissions;

      await (_db.update(_db.appUsers)..where((t) => t.id.equals(userId))).write(
        AppUsersCompanion(
          permissionsJson: Value(enforcedPerms.toJsonString()),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      final entity = UserAccountEntity(
        id: row.id,
        institutionId: row.institutionId,
        fullName: row.fullName,
        emailOrUsername: row.emailOrUsername,
        role: role,
        permissions: enforcedPerms,
        linkedStudentId: row.linkedStudentId,
        hasLocalPin: row.localPinHash != null && row.localPinHash!.isNotEmpty,
        isActive: row.isActive,
        createdAtUtc: row.createdAt.toUtc(),
        updatedAtUtc: now,
        syncStatus: SyncStateValues.pending,
      );

      return entity;
    });
  }

  @override
  Future<void> setUserActive({
    required String userId,
    required bool isActive,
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
    });
  }

  @override
  Future<UserAccountEntity?> authenticateLocal({
    required String emailOrUsername,
    required String pinOrPassword,
  }) async {
    final cleanLogin = emailOrUsername.trim().toLowerCase();
    final row = await (_db.select(_db.appUsers)
          ..where(
            (t) =>
                t.emailOrUsername.equals(cleanLogin) &
                t.isActive.equals(true) &
                t.deletedAt.isNull(),
          ))
        .getSingleOrNull();
    if (row == null) return null;

    if (row.localPinHash != null && row.localPinHash!.isNotEmpty) {
      if (hashPin(pinOrPassword) != row.localPinHash) {
        return null;
      }
    }
    return _mapRow(row);
  }

  UserAccountEntity _mapRow(AppUserRow row) {
    final role = AppRole.fromWire(row.role);
    return UserAccountEntity(
      id: row.id,
      institutionId: row.institutionId,
      fullName: row.fullName,
      emailOrUsername: row.emailOrUsername,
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
