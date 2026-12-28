import 'dart:typed_data';

/// Verified metadata preview decrypted from a `.seasbackup` archive BEFORE touching local SQLite.
class TenantBackupPreview {
  final int formatVersion;
  final int schemaVersion;
  final String institutionId;
  final String institutionCode;
  final String institutionName;
  final DateTime exportedAtUtc;
  final String? exportedByUserId;
  final int totalRows;
  final Map<String, int> tableRowCounts;

  const TenantBackupPreview({
    required this.formatVersion,
    required this.schemaVersion,
    required this.institutionId,
    required this.institutionCode,
    required this.institutionName,
    required this.exportedAtUtc,
    this.exportedByUserId,
    required this.totalRows,
    required this.tableRowCounts,
  });

  int countFor(String table) => tableRowCounts[table] ?? 0;
}

/// Output produced by [TenantBackupService.exportEncryptedBackup].
class BackupExportResult {
  final Uint8List encryptedBytes;
  final String suggestedFileName;
  final TenantBackupPreview preview;
  final String payloadSha256Hex;

  const BackupExportResult({
    required this.encryptedBytes,
    required this.suggestedFileName,
    required this.preview,
    required this.payloadSha256Hex,
  });
}

/// Outcome returned after an atomic [TenantBackupService.restoreEncryptedBackup] transaction.
class BackupRestoreResult {
  final TenantBackupPreview preview;
  final int restoredRowsCount;
  final int restoredTablesCount;
  final String? preRestoreSafetySnapshotPath;

  const BackupRestoreResult({
    required this.preview,
    required this.restoredRowsCount,
    required this.restoredTablesCount,
    this.preRestoreSafetySnapshotPath,
  });
}

/// Domain-level exception thrown on wrong passphrase, tampered archive, or tenant mismatch.
class TenantBackupException implements Exception {
  final String code;
  final String messageAr;
  final String messageEn;

  const TenantBackupException({
    required this.code,
    required this.messageAr,
    required this.messageEn,
  });

  @override
  String toString() => messageAr;
}
