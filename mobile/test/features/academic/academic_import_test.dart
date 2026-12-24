import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/features/academic/data/importers/academic_excel_importer.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_institutional_repository.dart';
import 'package:seas_mobile/src/database/tables/core_tables.dart';
import 'package:seas_mobile/src/features/academic/domain/entities/institutional_entities.dart';

void main() {
  late AppDatabase db;
  late DriftInstitutionalRepository repo;
  const institutionId = 'academic-import-test-institution';

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = DriftInstitutionalRepository(db);
    final now = DateTime.now().toUtc();
    await db.into(db.institutions).insert(
      InstitutionsCompanion.insert(
        id: institutionId,
        code: 'academic-import-test',
        name: 'مدرسة اختبار الاستيراد',
        createdAt: now,
        updatedAt: now,
      ),
    );
  });

  tearDown(() async {
    await db.close();
  });

  test('academic hierarchy template parses paths and reuses nodes on re-import', () async {
    final bytes = AcademicExcelImporter.buildStructureTemplate();
    final parsed = await AcademicExcelImporter.parseStructure(bytes);
    expect(parsed, hasLength(3));
    expect(parsed.every((row) => row.validationError == null), isTrue);

    final year = await repo.upsertAcademicYear(
      institutionId: institutionId,
      name: '2026-2027',
      startDateIso: '2026-09-01',
      endDateIso: '2027-06-30',
      isCurrent: true,
    );
    final created = await repo.importAcademicStructureBatch(
      institutionId: institutionId,
      academicYearId: year.id,
      drafts: parsed,
    );
    expect(created, 9);
    final units = await repo.watchAcademicUnits(institutionId).first;
    expect(units.where((unit) => unit.unitLevel == 'stage'), hasLength(2));
    final classThree = units.firstWhere((unit) => unit.unitLevel == 'class' && unit.name == 'الفصل 3');
    final sectionA = units.firstWhere(
      (unit) => unit.unitLevel == 'section' && unit.name == 'أ' && unit.parentId == classThree.id,
    );
    expect(sectionA.parentId, classThree.id);
    expect(classThree.parentId, isNotNull);

    final secondImport = await repo.importAcademicStructureBatch(
      institutionId: institutionId,
      academicYearId: year.id,
      drafts: parsed,
    );
    expect(secondImport, 0);
    expect((await repo.watchAcademicUnits(institutionId).first), hasLength(9));
  });

  test('subjects template parses and imports with a linked stage', () async {
    final year = await repo.upsertAcademicYear(
      institutionId: institutionId,
      name: '2026-2027',
      startDateIso: '2026-09-01',
      endDateIso: '2027-06-30',
      isCurrent: true,
    );
    await repo.importAcademicStructureBatch(
      institutionId: institutionId,
      academicYearId: year.id,
      drafts: const [AcademicStructureImportDraft(stageName: 'المرحلة الثانوية')],
    );
    final stage = (await repo.watchAcademicUnits(institutionId).first).single;

    final bytes = AcademicExcelImporter.buildSubjectsTemplate();
    final parsed = await AcademicExcelImporter.parseSubjects(bytes);
    expect(parsed, hasLength(2));
    expect(parsed.every((row) => row.validationError == null), isTrue);
    final created = await repo.importSubjectsBatch(institutionId: institutionId, drafts: parsed);
    expect(created, 2);

    final subjects = await repo.watchSubjects(institutionId).first;
    expect(subjects, hasLength(2));
    expect(subjects.every((subject) => subject.stageUnitId == stage.id), isTrue);

    await expectLater(
      repo.importSubjectsBatch(institutionId: institutionId, drafts: parsed),
      throwsA(isA<FormatException>()),
    );
    expect((await repo.watchSubjects(institutionId).first), hasLength(2));
  });
}
