import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../../database/app_database.dart';
import '../../../../database/tables/core_tables.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../domain/entities/exam_entity.dart';
import '../../domain/repositories/exam_repository.dart';

/// Offline-First Drift implementation of [ExamRepository].
class DriftExamRepository implements ExamRepository {
  final AppDatabase _db;
  static const Uuid _uuid = Uuid();

  const DriftExamRepository(this._db);

  @override
  Stream<List<ExamEntity>> watchExams(String institutionId) {
    final query = _db.select(_db.exams)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]);
    return query.watch().map((rows) => rows.map(_mapRow).toList());
  }

  @override
  Future<ExamEntity?> getExamById(String examId) async {
    final row = await (_db.select(_db.exams)
          ..where((t) => t.id.equals(examId) & t.deletedAt.isNull()))
        .getSingleOrNull();
    return row == null ? null : _mapRow(row);
  }

  @override
  Future<ExamEntity> upsertExam({
    String? id,
    required String institutionId,
    String? academicUnitId,
    String? createdBy,
    required String title,
    required String subjectName,
    required String examDateIso,
    required Map<String, List<SheetQuestionSpec>> answerKeysByVersion,
    SheetIdentityMode defaultIdentityMode = SheetIdentityMode.studentIdBubbleGrid,
    String status = 'published',
  }) async {
    if (answerKeysByVersion.isEmpty || answerKeysByVersion.values.first.isEmpty) {
      throw ArgumentError('يجب أن يحتوي الاختبار على نموذج إجابة واحد على الأقل.');
    }

    final primaryVersion = answerKeysByVersion['A'] ?? answerKeysByVersion.values.first;
    final questionCount = primaryVersion.length;
    final totalMarks = primaryVersion.fold<double>(0.0, (sum, q) => sum + q.marks);
    final now = DateTime.now().toUtc();
    final examId = id ?? _uuid.v4();

    return _db.transaction(() async {
      final existing =
          await (_db.select(_db.exams)..where((t) => t.id.equals(examId))).getSingleOrNull();
      final createdAt = existing?.createdAt ?? now;

      final entity = ExamEntity(
        id: examId,
        institutionId: institutionId,
        academicUnitId: academicUnitId,
        createdBy: createdBy,
        title: title.trim(),
        subjectName: subjectName.trim(),
        examDateIso: examDateIso.trim(),
        questionCount: questionCount,
        totalMarks: double.parse(totalMarks.toStringAsFixed(2)),
        answerKeysByVersion: answerKeysByVersion,
        defaultIdentityMode: defaultIdentityMode,
        status: status,
        createdAtUtc: createdAt,
        updatedAtUtc: now,
        syncStatus: SyncStateValues.pending,
      );

      await _db.into(_db.exams).insertOnConflictUpdate(
            ExamsCompanion.insert(
              id: entity.id,
              institutionId: entity.institutionId,
              academicUnitId: Value(entity.academicUnitId),
              createdBy: Value(entity.createdBy),
              title: entity.title,
              subjectName: entity.subjectName,
              examDateIso: entity.examDateIso,
              questionCount: entity.questionCount,
              totalMarks: Value(entity.totalMarks),
              answerKeyJson: entity.encodeAnswerKeyJson(),
              sheetTemplateSpecJson: Value(entity.encodeTemplateSpecJson()),
              status: Value(entity.status),
              createdAt: entity.createdAtUtc,
              updatedAt: entity.updatedAtUtc,
              deletedAt: const Value(null),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      await _db.enqueueOutboxChange(
        entityType: 'exams',
        entityId: entity.id,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: entity.toSupabaseJson(),
      );

      return entity;
    });
  }

  @override
  Future<void> softDeleteExam(String examId) async {
    final now = DateTime.now().toUtc();
    await _db.transaction<void>(() async {
      final existing =
          await (_db.select(_db.exams)..where((t) => t.id.equals(examId))).getSingleOrNull();
      if (existing == null) return;

      await (_db.update(_db.exams)..where((t) => t.id.equals(examId))).write(
        ExamsCompanion(
          deletedAt: Value(now),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      final entity = _mapRow(existing);
      await _db.enqueueOutboxChange(
        entityType: 'exams',
        entityId: examId,
        operation: 'DELETE',
        timestampUtc: now,
        supabasePayload: {
          ...entity.toSupabaseJson(),
          'updated_at': now.toIso8601String(),
          'deleted_at': now.toIso8601String(),
        },
      );
    });
  }

  ExamEntity _mapRow(ExamRow row) => ExamEntity(
        id: row.id,
        institutionId: row.institutionId,
        academicUnitId: row.academicUnitId,
        createdBy: row.createdBy,
        title: row.title,
        subjectName: row.subjectName,
        examDateIso: row.examDateIso,
        questionCount: row.questionCount,
        totalMarks: row.totalMarks,
        answerKeysByVersion: ExamEntity.decodeAnswerKeyJson(row.answerKeyJson),
        defaultIdentityMode: ExamEntity.decodeIdentityMode(row.sheetTemplateSpecJson),
        status: row.status,
        createdAtUtc: row.createdAt.toUtc(),
        updatedAtUtc: row.updatedAt.toUtc(),
        deletedAtUtc: row.deletedAt?.toUtc(),
        syncStatus: row.syncStatus,
      );
}
