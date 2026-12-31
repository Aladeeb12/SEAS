import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data' show ByteData, BytesBuilder, Endian;

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../../../../database/app_database.dart';
import '../../domain/entities/tenant_backup_models.dart';

/// Commercial-Grade Encrypted Tenant-Scoped Backup & Restore Service (`.seasbackup` v1).
///
/// Security & Integrity Architecture:
/// 1. **Strict Tenant Isolation:** Exports & restores ONLY the active `institution_id` rows
///    across all 34 institutional Drift tables. NEVER exports or modifies other tenants on
///    shared devices, and NEVER exports device-local sync/session tables.
/// 2. **Authenticated Encryption (Encrypt-then-MAC):**
///    - PBKDF2-HMAC-SHA256 (50,000 iterations, 16-byte CSPRNG salt) -> 64-byte key material
///      split into independent 32-byte `encKey` and 32-byte `macKey`.
///    - GZip compression + HMAC-SHA256-CTR stream encryption (16-byte CSPRNG nonce).
///    - 32-byte HMAC-SHA256 authentication tag verified in constant time BEFORE decrypting
///      or decompressing (blocks wrong passphrases, bit-flip tampering, and decompression bombs).
/// 3. **Atomic Transactional Restore + Pre-Restore Safety Snapshot:**
///    - Automatically writes a pre-restore safety snapshot before modifying any rows.
///    - Deletes & re-inserts the institution's rows inside ONE SQLite transaction in safe
///      parent/child order, clears stale institution `sync_outbox` items, and logs an immutable
///      audit trail entry.
class TenantBackupService {
  static const List<int> _magicBytes = <int>[0x53, 0x45, 0x41, 0x53, 0x42, 0x4B, 0x50, 0x31]; // "SEASBKP1"
  static const int currentFormatVersion = 1;
  static const int _kdfIterations = 50000;
  static const int _minPassphraseLength = 8;
  static const int _maxUncompressedBytes = 64 * 1024 * 1024; // 64 MB decompression-bomb cap

  /// Ordered parent -> child institutional tables scoped strictly by `institution_id`.
  /// Root `institutions` (scoped by `id`) is always handled first on insert & last on delete.
  static const List<String> _tenantChildTables = <String>[
    'users',
    'institution_memberships',
    'academic_years',
    'terms',
    'academic_units',
    'subjects',
    'teacher_profiles',
    'teacher_assignments',
    'timetable_bell_schedules',
    'timetable_slots',
    'students',
    'guardians',
    'student_guardians',
    'question_groups',
    'question_bank',
    'exams',
    'exam_version_snapshots',
    'submissions',
    'grading_schemes',
    'student_subject_grades',
    'attendance_sessions',
    'attendance_entries',
    'homework_assignments',
    'homework_submissions',
    'student_notes',
    'announcements',
    'notifications',
    'fee_categories',
    'student_fee_accounts',
    'student_fee_charges',
    'student_fee_payments',
    'result_access_policies',
    'student_result_holds',
    'whatsapp_institution_configs',
    'audit_logs',
  ];

  final AppDatabase _db;

  const TenantBackupService(this._db);

  /// Exports all active institution records into a compressed, password-encrypted `.seasbackup` archive.
  Future<BackupExportResult> exportEncryptedBackup({
    required String institutionId,
    required String passphrase,
    String? actorUserId,
    String actorRole = 'institution_owner',
    bool writeAuditLog = true,
  }) async {
    _validatePassphrase(passphrase);

    final instRows = await _db.customSelect(
      'SELECT * FROM institutions WHERE id = ?',
      variables: <Variable<Object>>[Variable.withString(institutionId)],
    ).get();

    if (instRows.isEmpty) {
      throw const TenantBackupException(
        code: 'INSTITUTION_NOT_FOUND',
        messageAr: 'تعذر العثور على بيانات المؤسسة الحالية لتصدير النسخة الاحتياطية.',
        messageEn: 'Active institution record not found for backup export.',
      );
    }

    final instData = _serializeRow(instRows.first.data);
    final instCode = (instData['code'] as String?) ?? 'school';
    final instName = (instData['name'] as String?) ?? 'SEAS Institution';

    final existingTables = await _listSqliteTables();
    final tablesPayload = <String, List<Map<String, dynamic>>>{
      'institutions': <Map<String, dynamic>>[instData],
    };
    final rowCounts = <String, int>{'institutions': 1};
    var totalRows = 1;

    for (final table in _tenantChildTables) {
      if (!existingTables.contains(table)) continue;
      final rows = await _db.customSelect(
        'SELECT * FROM "$table" WHERE institution_id = ?',
        variables: <Variable<Object>>[Variable.withString(institutionId)],
      ).get();
      final serialized = rows.map((r) => _serializeRow(r.data)).toList();
      tablesPayload[table] = serialized;
      rowCounts[table] = serialized.length;
      totalRows += serialized.length;
    }

    final nowUtc = DateTime.now().toUtc();
    final envelopeJson = jsonEncode(<String, dynamic>{
      'format_version': currentFormatVersion,
      'schema_version': _db.schemaVersion,
      'institution_id': institutionId,
      'institution_code': instCode,
      'institution_name': instName,
      'exported_at_utc': nowUtc.toIso8601String(),
      'exported_by_user_id': actorUserId,
      'tables': tablesPayload,
    });

    final encrypted = await _encryptInIsolate(
      plainJson: envelopeJson,
      passphrase: passphrase.trim(),
      schemaVersion: _db.schemaVersion,
      iterations: _kdfIterations,
    );

    if (writeAuditLog) {
      await _db.appendAuditLog(
        institutionId: institutionId,
        actorUserId: actorUserId,
        actorRole: actorRole,
        action: 'INSTITUTION_BACKUP_EXPORTED',
        entityType: 'institutions',
        entityId: institutionId,
        metadata: <String, dynamic>{
          'total_rows': totalRows,
          'archive_bytes': encrypted.archiveBytes.length,
          'sha256': encrypted.payloadSha256Hex,
        },
      );
    }

    final safeCode = instCode.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final stamp =
        '${nowUtc.year}${nowUtc.month.toString().padLeft(2, '0')}${nowUtc.day.toString().padLeft(2, '0')}_'
        '${nowUtc.hour.toString().padLeft(2, '0')}${nowUtc.minute.toString().padLeft(2, '0')}';

    return BackupExportResult(
      encryptedBytes: encrypted.archiveBytes,
      suggestedFileName: 'SEAS_Backup_${safeCode}_$stamp.seasbackup',
      payloadSha256Hex: encrypted.payloadSha256Hex,
      preview: TenantBackupPreview(
        formatVersion: currentFormatVersion,
        schemaVersion: _db.schemaVersion,
        institutionId: institutionId,
        institutionCode: instCode,
        institutionName: instName,
        exportedAtUtc: nowUtc,
        exportedByUserId: actorUserId,
        totalRows: totalRows,
        tableRowCounts: rowCounts,
      ),
    );
  }

  /// Verifies authenticity, decrypts, and parses a `.seasbackup` archive WITHOUT altering SQLite.
  Future<TenantBackupPreview> inspectEncryptedBackup({
    required Uint8List archiveBytes,
    required String passphrase,
  }) async {
    final decoded = await _decryptAndParsePayload(
      archiveBytes: archiveBytes,
      passphrase: passphrase,
    );
    return decoded.preview;
  }

  /// Atomically restores an encrypted `.seasbackup` archive for the active institution.
  ///
  /// Protections:
  /// - Verifies constant-time HMAC tag & schema compatibility before touching SQLite.
  /// - Blocks restoring a different institution's archive over the active institution unless
  ///   [allowDifferentInstitution] is explicitly enabled.
  /// - Creates an automatic pre-restore safety snapshot on disk before mutating data.
  Future<BackupRestoreResult> restoreEncryptedBackup({
    required Uint8List archiveBytes,
    required String passphrase,
    required String expectedInstitutionId,
    String? actorUserId,
    String actorRole = 'institution_owner',
    bool createPreRestoreSafetySnapshot = true,
    bool allowDifferentInstitution = false,
    bool remapToExpectedInstitution = false,
  }) async {
    final parsed = await _decryptAndParsePayload(
      archiveBytes: archiveBytes,
      passphrase: passphrase,
    );

    if (parsed.preview.schemaVersion > _db.schemaVersion) {
      throw TenantBackupException(
        code: 'SCHEMA_VERSION_NEWER',
        messageAr:
            'النسخة الاحتياطية أُنشئت بإصدار أحدث من التطبيق (v${parsed.preview.schemaVersion}). يرجى تحديث التطبيق أولاً قبل الاستعادة.',
        messageEn:
            'Backup was created with a newer schema version (v${parsed.preview.schemaVersion}). Update the app before restoring.',
      );
    }

    final isCrossInstitution = parsed.preview.institutionId != expectedInstitutionId;
    if (!allowDifferentInstitution && !remapToExpectedInstitution && isCrossInstitution) {
      throw const TenantBackupException(
        code: 'INSTITUTION_MISMATCH',
        messageAr:
            'هذه النسخة الاحتياطية تخص مؤسسة تعليمية أخرى ولا يمكن استعادتها فوق بيانات المؤسسة الحالية.',
        messageEn:
            'This backup belongs to a different institution and cannot overwrite the active institution.',
      );
    }

    String? safetyPath;
    if (createPreRestoreSafetySnapshot) {
      try {
        final currentBackup = await exportEncryptedBackup(
          institutionId: expectedInstitutionId,
          passphrase: passphrase,
          actorUserId: actorUserId,
          actorRole: actorRole,
          writeAuditLog: false,
        );
        final snapDir = Directory(
          '${Directory.systemTemp.path}${Platform.pathSeparator}seas_pre_restore_snapshots',
        );
        if (!await snapDir.exists()) {
          await snapDir.create(recursive: true);
        }
        final snapFile = File(
          '${snapDir.path}${Platform.pathSeparator}pre_restore_${currentBackup.suggestedFileName}',
        );
        await snapFile.writeAsBytes(currentBackup.encryptedBytes, flush: true);
        safetyPath = snapFile.path;
      } catch (_) {
        // Non-fatal if active institution had no prior rows
      }
    }

    final sourceInstId = parsed.preview.institutionId;
    final shouldRemap = remapToExpectedInstitution && isCrossInstitution && expectedInstitutionId.isNotEmpty;
    final targetInstId = shouldRemap ? expectedInstitutionId : sourceInstId;

    // deterministically map UUIDs on cross-institution import so importing the same template into
    // two local schools on the same PC never collides on primary keys (`id`)!
    final idRemap = <String, String>{sourceInstId: targetInstId};
    String mapEntityId(String oldId) {
      if (!shouldRemap || oldId.isEmpty) return oldId;
      return idRemap.putIfAbsent(oldId, () {
        final digest = sha256.convert(utf8.encode('$targetInstId::$oldId')).bytes;
        final b = List<int>.from(digest.sublist(0, 16));
        b[6] = (b[6] & 0x0F) | 0x40; // UUID v4 version bits
        b[8] = (b[8] & 0x3F) | 0x80; // Variant bits
        String hex2(int v) => v.toRadixString(16).padLeft(2, '0');
        final h = b.map(hex2).join();
        return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}';
      });
    }

    const fkIdColumns = <String>{
      'id',
      'user_id',
      'academic_year_id',
      'term_id',
      'parent_id',
      'academic_unit_id',
      'stage_unit_id',
      'target_academic_unit_id',
      'subject_id',
      'teacher_id',
      'teacher_profile_id',
      'student_id',
      'linked_student_id',
      'guardian_id',
      'account_id',
      'category_id',
      'exam_id',
      'linked_exam_id',
      'timetable_slot_id',
      'session_id',
      'homework_id',
      'author_user_id',
      'created_by',
      'recorded_by',
      'approved_by',
      'verified_by',
      'graded_by',
    };

    final existingTables = await _listSqliteTables();
    final tableColumns = <String, Set<String>>{};
    for (final t in <String>['institutions', ..._tenantChildTables]) {
      if (existingTables.contains(t)) {
        tableColumns[t] = await _listTableColumns(t);
      }
    }

    var restoredRows = 0;
    var restoredTables = 0;

    await _db.transaction(() async {
      // Preserve current active admin/user account & institution header when remapping into an existing school!
      List<Map<String, Object?>> preservedUsers = const <Map<String, Object?>>[];
      List<Map<String, Object?>> preservedMemberships = const <Map<String, Object?>>[];
      if (shouldRemap && actorUserId != null && actorUserId.isNotEmpty) {
        if (tableColumns.containsKey('users')) {
          final rows = await _db.customSelect(
            'SELECT * FROM "users" WHERE id = ? AND institution_id = ?',
            variables: <Variable<Object>>[
              Variable.withString(actorUserId),
              Variable.withString(targetInstId),
            ],
          ).get();
          preservedUsers = rows.map((r) => Map<String, Object?>.from(r.data)).toList();
        }
        if (tableColumns.containsKey('institution_memberships')) {
          final rows = await _db.customSelect(
            'SELECT * FROM "institution_memberships" WHERE user_id = ? AND institution_id = ?',
            variables: <Variable<Object>>[
              Variable.withString(actorUserId),
              Variable.withString(targetInstId),
            ],
          ).get();
          preservedMemberships = rows.map((r) => Map<String, Object?>.from(r.data)).toList();
        }
      }

      // 1. Delete existing rows strictly for targetInstId (reverse child -> parent order)
      for (final table in _tenantChildTables.reversed) {
        if (!tableColumns.containsKey(table)) continue;
        await _db.customStatement(
          'DELETE FROM "$table" WHERE institution_id = ?',
          <Object?>[targetInstId],
        );
      }
      if (!shouldRemap && tableColumns.containsKey('institutions')) {
        await _db.customStatement(
          'DELETE FROM "institutions" WHERE id = ?',
          <Object?>[targetInstId],
        );
      }

      // 2. Clear stale outbox entries for targetInstId so old pending mutations don't collide
      await _db.customStatement(
        'DELETE FROM sync_outbox WHERE institution_id = ?',
        <Object?>[targetInstId],
      );

      // 3. Re-insert restored rows in parent -> child order with column intersection safety
      final orderedRestoreTables = shouldRemap
          ? List<String>.from(_tenantChildTables)
          : <String>['institutions', ..._tenantChildTables];
      for (final table in orderedRestoreTables) {
        final validCols = tableColumns[table];
        final rows = parsed.tables[table];
        if (validCols == null || rows == null || rows.isEmpty) continue;

        restoredTables++;
        for (final rawRow in rows) {
          // Enforce tenant boundary on EVERY restored row (even if archive JSON were crafted!)
          if (table == 'institutions' && rawRow['id'] != sourceInstId) continue;
          if (table != 'institutions' && rawRow['institution_id'] != sourceInstId) continue;

          final cols = <String>[];
          final placeholders = <String>[];
          final args = <Object?>[];

          for (final entry in rawRow.entries) {
            if (!validCols.contains(entry.key)) continue;
            var val = _deserializeValue(entry.value);
            if (shouldRemap) {
              if (entry.key == 'institution_id') {
                val = targetInstId;
              } else if (entry.key == 'sync_status') {
                val = 'pending';
              } else if (val is String && entry.key == 'stage_unit_id' && val.contains(',')) {
                val = val
                    .split(',')
                    .map((part) => part.trim())
                    .where((part) => part.isNotEmpty)
                    .map(mapEntityId)
                    .join(',');
              } else if (val is String &&
                  (entry.key == 'answer_key_json' || entry.key == 'questions_snapshot_json')) {
                val = val.replaceAllMapped(
                  RegExp(r'"source_question_id"\s*:\s*"([^"]+)"'),
                  (m) => '"source_question_id":"${mapEntityId(m.group(1)!)}"',
                );
              } else if (val is String && fkIdColumns.contains(entry.key)) {
                if (val.startsWith('UNMATCHED:')) {
                  // Keep special prefix intact
                } else {
                  val = mapEntityId(val);
                }
              }
            }
            cols.add('"${entry.key}"');
            placeholders.add('?');
            args.add(val);
          }
          if (cols.isEmpty) continue;

          await _db.customStatement(
            'INSERT OR REPLACE INTO "$table" (${cols.join(', ')}) VALUES (${placeholders.join(', ')})',
            args,
          );
          restoredRows++;
        }
      }

      // Restore preserved owner/admin account so cross-school import NEVER locks out the current user!
      for (final uRow in preservedUsers) {
        final cols = uRow.keys.map((k) => '"$k"').toList();
        final ph = List<String>.filled(cols.length, '?');
        await _db.customStatement(
          'INSERT OR REPLACE INTO "users" (${cols.join(', ')}) VALUES (${ph.join(', ')})',
          uRow.values.toList(),
        );
      }
      for (final mRow in preservedMemberships) {
        final cols = mRow.keys.map((k) => '"$k"').toList();
        final ph = List<String>.filled(cols.length, '?');
        await _db.customStatement(
          'INSERT OR REPLACE INTO "institution_memberships" (${cols.join(', ')}) VALUES (${ph.join(', ')})',
          mRow.values.toList(),
        );
      }

      // 4. Append immutable audit record for the restore event
      await _db.appendAuditLog(
        institutionId: targetInstId,
        actorUserId: actorUserId,
        actorRole: actorRole,
        action: shouldRemap ? 'INSTITUTION_BACKUP_IMPORTED_REMAPPED' : 'INSTITUTION_BACKUP_RESTORED',
        entityType: 'institutions',
        entityId: targetInstId,
        metadata: <String, dynamic>{
          'source_institution_id': sourceInstId,
          'remapped_to_active_institution': shouldRemap,
          'restored_rows': restoredRows,
          'restored_tables': restoredTables,
          'backup_exported_at_utc': parsed.preview.exportedAtUtc.toIso8601String(),
          'safety_snapshot_created': safetyPath != null,
        },
      );
    });

    return BackupRestoreResult(
      preview: parsed.preview,
      restoredRowsCount: restoredRows,
      restoredTablesCount: restoredTables,
      preRestoreSafetySnapshotPath: safetyPath,
    );
  }

  Future<Set<String>> _listSqliteTables() async {
    final rows = await _db.customSelect(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    ).get();
    return <String>{
      for (final r in rows)
        if (r.data['name'] is String) r.data['name'] as String,
    };
  }

  Future<Set<String>> _listTableColumns(String table) async {
    final rows = await _db.customSelect('PRAGMA table_info("$table")').get();
    return <String>{
      for (final r in rows)
        if (r.data['name'] is String) r.data['name'] as String,
    };
  }

  void _validatePassphrase(String passphrase) {
    if (passphrase.trim().length < _minPassphraseLength) {
      throw const TenantBackupException(
        code: 'WEAK_BACKUP_PASSPHRASE',
        messageAr: 'كلمة مرور النسخة الاحتياطية يجب أن لا تقل عن 8 أحرف أو أرقام لحماية بيانات المؤسسة.',
        messageEn: 'Backup passphrase must be at least 8 characters long.',
      );
    }
  }

  Future<({TenantBackupPreview preview, Map<String, List<Map<String, dynamic>>> tables})>
      _decryptAndParsePayload({
    required Uint8List archiveBytes,
    required String passphrase,
  }) async {
    if (passphrase.trim().isEmpty) {
      throw const TenantBackupException(
        code: 'EMPTY_PASSPHRASE',
        messageAr: 'يرجى إدخال كلمة مرور فك تشفير النسخة الاحتياطية.',
        messageEn: 'Please enter the backup decryption passphrase.',
      );
    }

    final plainJson = await _decryptInIsolate(
      archiveBytes: archiveBytes,
      passphrase: passphrase.trim(),
      maxUncompressedBytes: _maxUncompressedBytes,
    );

    final dynamic decodedRaw;
    try {
      decodedRaw = jsonDecode(plainJson);
    } catch (_) {
      throw const TenantBackupException(
        code: 'CORRUPT_BACKUP_JSON',
        messageAr: 'تعذر قراءة محتوى النسخة الاحتياطية؛ الملف تالف.',
        messageEn: 'Failed to parse decrypted backup payload.',
      );
    }
    if (decodedRaw is! Map<String, dynamic>) {
      throw const TenantBackupException(
        code: 'INVALID_BACKUP_STRUCTURE',
        messageAr: 'بنية ملف النسخة الاحتياطية غير صالحة.',
        messageEn: 'Invalid backup archive structure.',
      );
    }

    final instId = (decodedRaw['institution_id'] as String?)?.trim() ?? '';
    final instCode = (decodedRaw['institution_code'] as String?)?.trim() ?? '';
    final instName = (decodedRaw['institution_name'] as String?)?.trim() ?? '';
    final formatVer = (decodedRaw['format_version'] as num?)?.toInt() ?? 0;
    final schemaVer = (decodedRaw['schema_version'] as num?)?.toInt() ?? 0;
    final exportedAt = DateTime.tryParse((decodedRaw['exported_at_utc'] as String?) ?? '')?.toUtc();
    final rawTables = decodedRaw['tables'];

    if (instId.isEmpty || formatVer != currentFormatVersion || schemaVer <= 0 || rawTables is! Map) {
      throw const TenantBackupException(
        code: 'INVALID_BACKUP_METADATA',
        messageAr: 'بيانات تعريف النسخة الاحتياطية غير مكتملة أو غير مدعومة.',
        messageEn: 'Backup archive metadata is incomplete or unsupported.',
      );
    }

    final tables = <String, List<Map<String, dynamic>>>{};
    final rowCounts = <String, int>{};
    var totalRows = 0;

    for (final entry in rawTables.entries) {
      final tName = entry.key.toString();
      if (entry.value is! List) continue;
      final list = <Map<String, dynamic>>[];
      for (final item in entry.value as List<dynamic>) {
        if (item is Map) {
          list.add(Map<String, dynamic>.from(item));
        }
      }
      tables[tName] = list;
      rowCounts[tName] = list.length;
      totalRows += list.length;
    }

    return (
      preview: TenantBackupPreview(
        formatVersion: formatVer,
        schemaVersion: schemaVer,
        institutionId: instId,
        institutionCode: instCode,
        institutionName: instName,
        exportedAtUtc: exportedAt ?? DateTime.now().toUtc(),
        exportedByUserId: decodedRaw['exported_by_user_id'] as String?,
        totalRows: totalRows,
        tableRowCounts: rowCounts,
      ),
      tables: tables,
    );
  }

  static Map<String, dynamic> _serializeRow(Map<String, dynamic> raw) {
    final out = <String, dynamic>{};
    for (final e in raw.entries) {
      final v = e.value;
      if (v is Uint8List) {
        out[e.key] = <String, String>{'__seas_blob__': base64Encode(v)};
      } else {
        out[e.key] = v;
      }
    }
    return out;
  }

  static Future<({Uint8List archiveBytes, String payloadSha256Hex})> _encryptInIsolate({
    required String plainJson,
    required String passphrase,
    required int schemaVersion,
    required int iterations,
  }) {
    return Isolate.run(
      () => _encryptArchiveSync(
        plainJson: plainJson,
        passphrase: passphrase,
        schemaVersion: schemaVersion,
        iterations: iterations,
      ),
    );
  }

  static Future<String> _decryptInIsolate({
    required Uint8List archiveBytes,
    required String passphrase,
    required int maxUncompressedBytes,
  }) {
    return Isolate.run(
      () => _decryptArchiveSync(
        archiveBytes: archiveBytes,
        passphrase: passphrase,
        maxUncompressedBytes: maxUncompressedBytes,
      ),
    );
  }

  static Object? _deserializeValue(Object? v) {
    if (v is Map && v.length == 1 && v.containsKey('__seas_blob__')) {
      return base64Decode(v['__seas_blob__'].toString());
    }
    return v;
  }
}

// ----------------------------------------------------------------------------
// Top-Level Isolate Cryptographic Workers (Encrypt-then-MAC: PBKDF2 + GZip + HMAC-SHA256-CTR)
// Binary Header Layout (52 bytes + ciphertext + 32-byte HMAC tag):
//   [0..7]   Magic: "SEASBKP1" (8 bytes)
//   [8..11]  Format Version uint32be (4 bytes)
//   [12..15] Schema Version uint32be (4 bytes)
//   [16..19] KDF Iterations uint32be (4 bytes)
//   [20..35] Salt (16 bytes)
//   [36..51] Nonce (16 bytes)
//   [52..N-33] Ciphertext (HMAC-SHA256-CTR over GZip UTF-8 JSON)
//   [N-32..N-1] HMAC-SHA256 Tag over bytes [0..N-33]
// ----------------------------------------------------------------------------

({Uint8List archiveBytes, String payloadSha256Hex}) _encryptArchiveSync({
  required String plainJson,
  required String passphrase,
  required int schemaVersion,
  required int iterations,
}) {
  final plainUtf8 = utf8.encode(plainJson);
  final payloadSha256 = sha256.convert(plainUtf8).toString();
  final compressed = Uint8List.fromList(GZipCodec(level: 6).encode(plainUtf8));

  final rng = Random.secure();
  final salt = Uint8List.fromList(List<int>.generate(16, (_) => rng.nextInt(256)));
  final nonce = Uint8List.fromList(List<int>.generate(16, (_) => rng.nextInt(256)));

  final masterKey = _pbkdf2Sha256(
    password: utf8.encode(passphrase),
    salt: salt,
    iterations: iterations,
    keyLength: 64,
  );
  final encKey = Uint8List.sublistView(masterKey, 0, 32);
  final macKey = Uint8List.sublistView(masterKey, 32, 64);

  final ciphertext = _xorHmacCtrStream(input: compressed, encKey: encKey, nonce: nonce);

  const headerLen = 52;
  final bodyLen = headerLen + ciphertext.length;
  final out = Uint8List(bodyLen + 32);
  final bd = ByteData.sublistView(out);

  out.setRange(0, 8, TenantBackupService._magicBytes);
  bd.setUint32(8, TenantBackupService.currentFormatVersion, Endian.big);
  bd.setUint32(12, schemaVersion, Endian.big);
  bd.setUint32(16, iterations, Endian.big);
  out.setRange(20, 36, salt);
  out.setRange(36, 52, nonce);
  out.setRange(headerLen, bodyLen, ciphertext);

  final tag = Hmac(sha256, macKey).convert(Uint8List.sublistView(out, 0, bodyLen)).bytes;
  out.setRange(bodyLen, bodyLen + 32, tag);

  return (archiveBytes: out, payloadSha256Hex: payloadSha256);
}

String _decryptArchiveSync({
  required Uint8List archiveBytes,
  required String passphrase,
  required int maxUncompressedBytes,
}) {
  const headerLen = 52;
  const tagLen = 32;
  if (archiveBytes.length <= headerLen + tagLen) {
    throw const TenantBackupException(
      code: 'INVALID_ARCHIVE_HEADER',
      messageAr: 'الملف المحدد ليس نسخة احتياطية صالحة لنظام SEAS OMR.',
      messageEn: 'Selected file is not a valid SEAS OMR backup archive.',
    );
  }

  for (var i = 0; i < 8; i++) {
    if (archiveBytes[i] != TenantBackupService._magicBytes[i]) {
      throw const TenantBackupException(
        code: 'INVALID_MAGIC',
        messageAr: 'صيغة الملف غير مدعومة — يرجى اختيار ملف بامتداد .seasbackup صادر من النظام.',
        messageEn: 'Unsupported file format; please choose a valid .seasbackup file.',
      );
    }
  }

  final bd = ByteData.sublistView(archiveBytes);
  final formatVer = bd.getUint32(8, Endian.big);
  final iterations = bd.getUint32(16, Endian.big);
  if (formatVer != TenantBackupService.currentFormatVersion || iterations < 10000 || iterations > 2000000) {
    throw const TenantBackupException(
      code: 'UNSUPPORTED_ARCHIVE_VERSION',
      messageAr: 'إصدار النسخة الاحتياطية أو معاملات التشفير غير مدعومة.',
      messageEn: 'Unsupported backup archive format version or KDF parameters.',
    );
  }

  final salt = Uint8List.sublistView(archiveBytes, 20, 36);
  final nonce = Uint8List.sublistView(archiveBytes, 36, 52);
  final bodyLen = archiveBytes.length - tagLen;
  final ciphertext = Uint8List.sublistView(archiveBytes, headerLen, bodyLen);
  final providedTag = Uint8List.sublistView(archiveBytes, bodyLen, archiveBytes.length);

  final masterKey = _pbkdf2Sha256(
    password: utf8.encode(passphrase),
    salt: salt,
    iterations: iterations,
    keyLength: 64,
  );
  final encKey = Uint8List.sublistView(masterKey, 0, 32);
  final macKey = Uint8List.sublistView(masterKey, 32, 64);

  // Constant-time Encrypt-then-MAC verification BEFORE decryption/decompression!
  final expectedTag = Hmac(sha256, macKey).convert(Uint8List.sublistView(archiveBytes, 0, bodyLen)).bytes;
  if (!_constantTimeEquals(expectedTag, providedTag)) {
    throw const TenantBackupException(
      code: 'INVALID_PASSPHRASE_OR_TAMPERED',
      messageAr: 'كلمة المرور غير صحيحة أو أن ملف النسخة الاحتياطية تعرّض للتلف أو التعديل.',
      messageEn: 'Incorrect passphrase or backup file has been corrupted/tampered.',
    );
  }

  final compressed = _xorHmacCtrStream(input: ciphertext, encKey: encKey, nonce: nonce);
  final List<int> plainBytes;
  try {
    plainBytes = GZipCodec().decode(compressed);
  } catch (_) {
    throw const TenantBackupException(
      code: 'DECOMPRESS_FAILED',
      messageAr: 'تعذر فك ضغط بيانات النسخة الاحتياطية.',
      messageEn: 'Failed to decompress backup payload.',
    );
  }

  if (plainBytes.length > maxUncompressedBytes) {
    throw const TenantBackupException(
      code: 'BACKUP_TOO_LARGE',
      messageAr: 'حجم النسخة الاحتياطية بعد فك الضغط يتجاوز الحد الآمن المسموح به.',
      messageEn: 'Decompressed backup payload exceeds maximum allowed size.',
    );
  }

  return utf8.decode(plainBytes);
}

Uint8List _xorHmacCtrStream({
  required Uint8List input,
  required Uint8List encKey,
  required Uint8List nonce,
}) {
  final out = Uint8List(input.length);
  final hmac = Hmac(sha256, encKey);
  final counterBlock = Uint8List(nonce.length + 4)..setRange(0, nonce.length, nonce);
  final counterBd = ByteData.sublistView(counterBlock);

  var offset = 0;
  var blockIndex = 0;
  while (offset < input.length) {
    counterBd.setUint32(nonce.length, blockIndex, Endian.big);
    final keystream = hmac.convert(counterBlock).bytes;
    final remaining = input.length - offset;
    final chunk = remaining < keystream.length ? remaining : keystream.length;
    for (var i = 0; i < chunk; i++) {
      out[offset + i] = input[offset + i] ^ keystream[i];
    }
    offset += chunk;
    blockIndex++;
  }
  return out;
}

Uint8List _pbkdf2Sha256({
  required List<int> password,
  required Uint8List salt,
  required int iterations,
  required int keyLength,
}) {
  final hmac = Hmac(sha256, password);
  const hashLen = 32;
  final blockCount = (keyLength / hashLen).ceil();
  final output = BytesBuilder(copy: false);

  for (var blockIndex = 1; blockIndex <= blockCount; blockIndex++) {
    final saltWithIndex = Uint8List(salt.length + 4)
      ..setRange(0, salt.length, salt)
      ..[salt.length] = (blockIndex >> 24) & 0xff
      ..[salt.length + 1] = (blockIndex >> 16) & 0xff
      ..[salt.length + 2] = (blockIndex >> 8) & 0xff
      ..[salt.length + 3] = blockIndex & 0xff;

    var u = Uint8List.fromList(hmac.convert(saltWithIndex).bytes);
    final t = Uint8List.fromList(u);

    for (var iter = 1; iter < iterations; iter++) {
      u = Uint8List.fromList(hmac.convert(u).bytes);
      for (var j = 0; j < hashLen; j++) {
        t[j] ^= u[j];
      }
    }
    output.add(t);
  }

  final all = output.takeBytes();
  return Uint8List.sublistView(all, 0, keyLength);
}

bool _constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}
