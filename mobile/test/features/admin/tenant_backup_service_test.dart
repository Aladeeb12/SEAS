import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection, Uint8List;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_institutional_repository.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_student_repository.dart';
import 'package:seas_mobile/src/features/admin/data/services/tenant_backup_service.dart';
import 'package:seas_mobile/src/features/admin/domain/entities/tenant_backup_models.dart';
import 'package:seas_mobile/src/features/exams/data/repositories/drift_exam_repository.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';

AppDatabase _openMemoryDb() {
  return AppDatabase.forTesting(
    DatabaseConnection(
      NativeDatabase.memory(),
      closeStreamsSynchronously: true,
    ),
  );
}

void main() {
  group('TenantBackupService — Encrypted Tenant-Scoped Backup & Restore', () {
    test('exports encrypted .seasbackup, verifies preview, restores deleted rows, and preserves other tenants', () async {
      final db = _openMemoryDb();
      addTearDown(db.close);

      final stuRepo = DriftStudentRepository(db);
      final instRepo = DriftInstitutionalRepository(db);
      final examRepo = DriftExamRepository(db);
      final backupSvc = TenantBackupService(db);

      // Seed Tenant A and Tenant B in the same shared local SQLite database
      await stuRepo.upsertInstitution(id: 'inst-a', code: 'scha', name: 'مدرسة النور', enqueueOutbox: false);
      await stuRepo.upsertInstitution(id: 'inst-b', code: 'schb', name: 'مدرسة الأمل', enqueueOutbox: false);

      final yrA = await instRepo.upsertAcademicYear(
        institutionId: 'inst-a',
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      await stuRepo.upsertStudent(
        institutionId: 'inst-a',
        academicNumber: 'A-101',
        fullName: 'أحمد علي',
      );
      await examRepo.upsertExam(
        institutionId: 'inst-a',
        title: 'اختبار الرياضيات',
        subjectName: 'الرياضيات',
        examDateIso: '2026-12-28',
        answerKeysByVersion: const <String, List<SheetQuestionSpec>>{
          'A': <SheetQuestionSpec>[
            SheetQuestionSpec(questionNumber: 1, type: OmrQuestionType.mcq, correctOption: '2', marks: 5),
          ],
        },
        defaultIdentityMode: SheetIdentityMode.studentIdBubbleGrid,
      );

      // Tenant B data that MUST NEVER leak into Tenant A backup or be affected by Tenant A restore!
      await stuRepo.upsertStudent(
        institutionId: 'inst-b',
        academicNumber: 'B-999',
        fullName: 'طالب مؤسسة أخرى',
      );

      // 1. Export encrypted backup for Tenant A
      final exported = await backupSvc.exportEncryptedBackup(
        institutionId: 'inst-a',
        passphrase: 'StrongSchoolPassword#2026',
        actorUserId: 'owner-a',
      );
      expect(exported.encryptedBytes.length, greaterThan(100));
      expect(exported.suggestedFileName.endsWith('.seasbackup'), isTrue);
      expect(exported.preview.institutionId, 'inst-a');
      expect(exported.preview.countFor('students'), 1); // ONLY Tenant A's 1 student!
      expect(exported.preview.countFor('exams'), 1);
      expect(exported.preview.countFor('academic_years'), 1);

      // 2. Inspect archive without touching DB
      final preview = await backupSvc.inspectEncryptedBackup(
        archiveBytes: exported.encryptedBytes,
        passphrase: 'StrongSchoolPassword#2026',
      );
      expect(preview.institutionName, 'مدرسة النور');
      expect(preview.countFor('students'), 1);

      // 3. Simulate local data loss in Tenant A (wipe Tenant A's students & exams)
      await db.customStatement('DELETE FROM students WHERE institution_id = ?', <Object?>['inst-a']);
      await db.customStatement('DELETE FROM exams WHERE institution_id = ?', <Object?>['inst-a']);
      expect((await stuRepo.watchStudents('inst-a').first), isEmpty);

      // 4. Restore Tenant A from encrypted backup (with automatic safety snapshot)
      final restored = await backupSvc.restoreEncryptedBackup(
        archiveBytes: exported.encryptedBytes,
        passphrase: 'StrongSchoolPassword#2026',
        expectedInstitutionId: 'inst-a',
        actorUserId: 'owner-a',
      );
      expect(restored.restoredRowsCount, greaterThanOrEqualTo(4));
      expect(restored.preRestoreSafetySnapshotPath, isNotNull);
      final snapFile = File(restored.preRestoreSafetySnapshotPath!);
      expect(await snapFile.exists(), isTrue);
      addTearDown(() async {
        if (await snapFile.exists()) await snapFile.delete();
      });

      // Verify Tenant A restored completely
      final studentsA = await stuRepo.watchStudents('inst-a').first;
      expect(studentsA.length, 1);
      expect(studentsA.first.fullName, 'أحمد علي');
      final yearsA = await instRepo.watchAcademicYears('inst-a').first;
      expect(yearsA.single.id, yrA.id);

      // Verify Tenant B is 100% untouched!
      final studentsB = await stuRepo.watchStudents('inst-b').first;
      expect(studentsB.length, 1);
      expect(studentsB.first.academicNumber, 'B-999');
    });

    test('rejects weak passphrase, wrong passphrase, bit-flip tampering, and cross-institution restore', () async {
      final db = _openMemoryDb();
      addTearDown(db.close);

      final stuRepo = DriftStudentRepository(db);
      final backupSvc = TenantBackupService(db);

      await stuRepo.upsertInstitution(id: 'inst-sec-1', code: 's1', name: 'School 1', enqueueOutbox: false);
      await stuRepo.upsertInstitution(id: 'inst-sec-2', code: 's2', name: 'School 2', enqueueOutbox: false);

      // Weak passphrase (< 8 chars) rejected
      await expectLater(
        () => backupSvc.exportEncryptedBackup(institutionId: 'inst-sec-1', passphrase: '12345'),
        throwsA(isA<TenantBackupException>().having((e) => e.code, 'code', 'WEAK_BACKUP_PASSPHRASE')),
      );

      final exported = await backupSvc.exportEncryptedBackup(
        institutionId: 'inst-sec-1',
        passphrase: 'CorrectPassword#99',
      );

      // Wrong passphrase rejected by Encrypt-then-MAC before decryption
      await expectLater(
        () => backupSvc.inspectEncryptedBackup(
          archiveBytes: exported.encryptedBytes,
          passphrase: 'WrongPassword#99',
        ),
        throwsA(isA<TenantBackupException>().having((e) => e.code, 'code', 'INVALID_PASSPHRASE_OR_TAMPERED')),
      );

      // Single bit flip in ciphertext rejected in constant time
      final tampered = Uint8List.fromList(exported.encryptedBytes);
      tampered[60] ^= 0x01;
      await expectLater(
        () => backupSvc.inspectEncryptedBackup(
          archiveBytes: tampered,
          passphrase: 'CorrectPassword#99',
        ),
        throwsA(isA<TenantBackupException>().having((e) => e.code, 'code', 'INVALID_PASSPHRASE_OR_TAMPERED')),
      );

      // Cross-institution overwrite blocked by default
      await expectLater(
        () => backupSvc.restoreEncryptedBackup(
          archiveBytes: exported.encryptedBytes,
          passphrase: 'CorrectPassword#99',
          expectedInstitutionId: 'inst-sec-2',
        ),
        throwsA(isA<TenantBackupException>().having((e) => e.code, 'code', 'INSTITUTION_MISMATCH')),
      );
    });
  });
}
