import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../../database/app_database.dart';
import '../../../../database/tables/core_tables.dart';
import '../../../reports/data/exporters/offline_xlsx_gradebook_exporter.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../domain/entities/question_item_entity.dart';
import '../../domain/repositories/question_bank_repository.dart';

/// Offline-First Drift implementation of [QuestionBankRepository] + Automated CSV/TXT Importer.
class DriftQuestionBankRepository implements QuestionBankRepository {
  final AppDatabase _db;
  static const Uuid _uuid = Uuid();

  const DriftQuestionBankRepository(this._db);

  @override
  Stream<List<QuestionItemEntity>> watchQuestions(
    String institutionId, {
    Set<String>? createdByIds,
    Set<String>? allowedSubjectNames,
  }) {
    final normalizedSubjects = allowedSubjectNames
        ?.map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toSet();
    final query = _db.select(_db.questionBankItems)
      ..where((t) {
        var pred = t.institutionId.equals(institutionId) & t.deletedAt.isNull();
        if (createdByIds != null && createdByIds.isNotEmpty) {
          pred = pred & t.createdBy.isIn(createdByIds);
        }
        return pred;
      })
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]);
    return query.watch().map((rows) {
      final mapped = rows.map(_mapRow);
      if (normalizedSubjects == null || normalizedSubjects.isEmpty) {
        return mapped.toList();
      }
      return mapped
          .where((q) => normalizedSubjects.contains(q.subjectName.trim().toLowerCase()))
          .toList();
    });
  }

  @override
  Future<QuestionItemEntity> upsertQuestion({
    String? id,
    required String institutionId,
    String? createdBy,
    required String subjectName,
    String? topic,
    required String questionText,
    required OmrQuestionType questionType,
    required List<String> options,
    required String correctOption,
    double marks = 1.0,
    String difficulty = 'medium',
  }) async {
    final now = DateTime.now().toUtc();
    final qId = id ?? _uuid.v4();
    final cleanOptions = questionType == OmrQuestionType.trueFalse
        ? const ['صحيح', 'خطأ']
        : options.map((o) => o.trim()).toList();
    final cleanCorrect = _normalizeCorrectOption(correctOption, questionType);

    return _db.transaction(() async {
      final existing =
          await (_db.select(_db.questionBankItems)..where((t) => t.id.equals(qId))).getSingleOrNull();
      final createdAt = existing?.createdAt ?? now;

      final entity = QuestionItemEntity(
        id: qId,
        institutionId: institutionId,
        createdBy: createdBy,
        subjectName: subjectName.trim(),
        topic: topic?.trim().isEmpty ?? true ? null : topic!.trim(),
        questionText: questionText.trim(),
        questionType: questionType,
        options: cleanOptions,
        correctOption: cleanCorrect,
        marks: marks > 0 ? marks : 1.0,
        difficulty: _normalizeDifficulty(difficulty),
        createdAtUtc: createdAt.toUtc(),
        updatedAtUtc: now,
        syncStatus: SyncStateValues.pending,
      );

      await _db.into(_db.questionBankItems).insertOnConflictUpdate(
            QuestionBankItemsCompanion.insert(
              id: entity.id,
              institutionId: entity.institutionId,
              createdBy: Value(entity.createdBy),
              subjectName: entity.subjectName,
              topic: Value(entity.topic),
              questionText: entity.questionText,
              questionType: Value(entity.questionType.wireValue),
              optionsJson: Value(entity.encodeOptionsJson()),
              correctOption: entity.correctOption,
              marks: Value(entity.marks),
              difficulty: Value(entity.difficulty),
              createdAt: entity.createdAtUtc,
              updatedAt: entity.updatedAtUtc,
              deletedAt: const Value(null),
              syncStatus: const Value(SyncStateValues.pending),
            ),
          );

      await _db.enqueueOutboxChange(
        entityType: 'question_bank',
        entityId: entity.id,
        operation: 'UPSERT',
        timestampUtc: now,
        supabasePayload: entity.toSupabaseJson(),
      );

      return entity;
    });
  }

  @override
  Future<int> importQuestionsBatch({
    required String institutionId,
    String? createdBy,
    required List<ImportedQuestionDraft> drafts,
  }) async {
    var count = 0;
    for (final d in drafts) {
      await upsertQuestion(
        institutionId: institutionId,
        createdBy: createdBy,
        subjectName: d.subjectName,
        topic: d.topic,
        questionText: d.questionText,
        questionType: d.questionType,
        options: d.options,
        correctOption: d.correctOption,
        marks: d.marks,
        difficulty: d.difficulty,
      );
      count++;
    }
    return count;
  }

  @override
  Future<void> softDeleteQuestion(String questionId) async {
    final now = DateTime.now().toUtc();
    await _db.transaction<void>(() async {
      final existing = await (_db.select(_db.questionBankItems)
            ..where((t) => t.id.equals(questionId)))
          .getSingleOrNull();
      if (existing == null) return;

      await (_db.update(_db.questionBankItems)..where((t) => t.id.equals(questionId))).write(
        QuestionBankItemsCompanion(
          deletedAt: Value(now),
          updatedAt: Value(now),
          syncStatus: const Value(SyncStateValues.pending),
        ),
      );

      final entity = _mapRow(existing);
      await _db.enqueueOutboxChange(
        entityType: 'question_bank',
        entityId: questionId,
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

  /// Generates a ready-to-fill Arabic UTF-8 BOM CSV template for automated Question Bank upload.
  static Uint8List buildQuestionsCsvTemplate() {
    const csv = 'المقرر_المادة,النوع,نص_السؤال,الخيار_1,الخيار_2,الخيار_3,الخيار_4,الاجابة_الصحيحة,الدرجة,الصعوبة\r\n'
        'الرياضيات,MCQ,ما ناتج 7 × 8 ؟,54,56,64,48,2,1,easy\r\n'
        'العلوم,TRUE_FALSE,الماء مركب يتكون من الهيدروجين والأكسجين.,صحيح,خطأ,,,T,1,easy\r\n'
        'الحاسب الآلي,MCQ,أي مما يلي يُعد نظام تشغيل مفتوح المصدر؟,Windows,Linux,macOS,iOS,2,2,medium\r\n';
    return Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(csv)]);
  }

  /// Parses an automated CSV/TXT question file (UTF-8, UTF-16, or Windows-1256 Arabic ANSI).
  static List<ImportedQuestionDraft> parseQuestionsCsv(Uint8List bytes) {
    final content = OfflineXlsxGradebookExporter.decodeArabicTextBytes(bytes);

    final lines = const LineSplitter()
        .convert(content)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) return const [];

    final firstLine = lines.first;
    final delimiter = firstLine.contains('\t')
        ? '\t'
        : (firstLine.contains(';') && !firstLine.contains(',') ? ';' : ',');
    final drafts = <ImportedQuestionDraft>[];

    for (var i = 0; i < lines.length; i++) {
      final cols = _splitCsvLine(lines[i], delimiter);
      if (cols.length < 4) continue;
      final first = cols[0].trim();
      if (i == 0 &&
          (first.contains('المقرر') ||
              first.contains('المادة') ||
              first.toLowerCase().contains('subject'))) {
        continue;
      }

      final subject = first.isEmpty ? 'عام' : first;
      final typeToken = cols[1].trim().toUpperCase();
      final qType = (typeToken.contains('TRUE') || typeToken == 'TF' || typeToken.contains('صح'))
          ? OmrQuestionType.trueFalse
          : OmrQuestionType.mcq;
      final qText = cols[2].trim();
      if (qText.isEmpty) continue;

      final options = qType == OmrQuestionType.trueFalse
          ? const ['صحيح', 'خطأ']
          : [
              cols.length > 3 ? cols[3].trim() : '',
              cols.length > 4 ? cols[4].trim() : '',
              cols.length > 5 ? cols[5].trim() : '',
              cols.length > 6 ? cols[6].trim() : '',
            ];

      final rawCorrect = cols.length > 7 ? cols[7].trim() : (qType == OmrQuestionType.trueFalse ? 'T' : '1');
      final marks = cols.length > 8 ? (double.tryParse(cols[8].trim()) ?? 1.0) : 1.0;
      final difficulty = cols.length > 9 ? _normalizeDifficulty(cols[9].trim()) : 'medium';

      drafts.add(
        ImportedQuestionDraft(
          subjectName: subject,
          questionText: qText,
          questionType: qType,
          options: options,
          correctOption: _normalizeCorrectOption(rawCorrect, qType),
          marks: marks > 0 ? marks : 1.0,
          difficulty: difficulty,
        ),
      );
    }
    return drafts;
  }

  /// Auto-detects Microsoft Excel (`.xlsx`) vs CSV/TXT and parses question bank rows.
  static List<ImportedQuestionDraft> parseQuestionsFile(Uint8List bytes) {
    final isZip =
        bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04;
    if (!isZip) return parseQuestionsCsv(bytes);

    final tableRows = OfflineXlsxGradebookExporter.parseXlsxTableRows(bytes);
    final drafts = <ImportedQuestionDraft>[];
    for (var i = 0; i < tableRows.length; i++) {
      final cols = tableRows[i];
      if (cols.length < 3) continue;
      final first = cols[0].trim();
      if (i == 0 &&
          (first.contains('المقرر') ||
              first.contains('المادة') ||
              first.toLowerCase().contains('subject'))) {
        continue;
      }
      final subject = first.isEmpty ? 'عام' : first;
      final typeToken = cols[1].trim().toUpperCase();
      final qType = (typeToken.contains('TRUE') || typeToken == 'TF' || typeToken.contains('صح'))
          ? OmrQuestionType.trueFalse
          : OmrQuestionType.mcq;
      final qText = cols[2].trim();
      if (qText.isEmpty) continue;

      final options = qType == OmrQuestionType.trueFalse
          ? const ['صحيح', 'خطأ']
          : [
              cols.length > 3 ? cols[3].trim() : '',
              cols.length > 4 ? cols[4].trim() : '',
              cols.length > 5 ? cols[5].trim() : '',
              cols.length > 6 ? cols[6].trim() : '',
            ];
      final rawCorrect =
          cols.length > 7 && cols[7].trim().isNotEmpty ? cols[7].trim() : (qType == OmrQuestionType.trueFalse ? 'T' : '1');
      final marks = cols.length > 8 ? (double.tryParse(cols[8].trim()) ?? 1.0) : 1.0;
      final difficulty = cols.length > 9 ? _normalizeDifficulty(cols[9].trim()) : 'medium';

      drafts.add(
        ImportedQuestionDraft(
          subjectName: subject,
          questionText: qText,
          questionType: qType,
          options: options,
          correctOption: _normalizeCorrectOption(rawCorrect, qType),
          marks: marks > 0 ? marks : 1.0,
          difficulty: difficulty,
        ),
      );
    }
    return drafts;
  }

  static String _normalizeCorrectOption(String raw, OmrQuestionType type) {
    final up = raw.trim().toUpperCase();
    if (type == OmrQuestionType.trueFalse) {
      if (up == 'F' || up == 'FALSE' || up == '2' || up == 'خ' || up.contains('خطأ')) return 'F';
      return 'T';
    }
    return switch (up) {
      '1' || 'A' || 'أ' => '1',
      '2' || 'B' || 'ب' => '2',
      '3' || 'C' || 'ج' => '3',
      '4' || 'D' || 'د' => '4',
      _ => '1',
    };
  }

  static String _normalizeDifficulty(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower == 'easy' || lower.contains('سهل')) return 'easy';
    if (lower == 'hard' || lower.contains('صعب')) return 'hard';
    return 'medium';
  }

  static List<String> _splitCsvLine(String line, String delimiter) {
    final fields = <String>[];
    final current = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          current.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == delimiter && !inQuotes) {
        fields.add(current.toString());
        current.clear();
      } else {
        current.write(ch);
      }
    }
    fields.add(current.toString());
    return fields;
  }

  QuestionItemEntity _mapRow(QuestionBankRow row) => QuestionItemEntity(
        id: row.id,
        institutionId: row.institutionId,
        createdBy: row.createdBy,
        subjectName: row.subjectName,
        topic: row.topic,
        questionText: row.questionText,
        questionType: OmrQuestionType.fromWire(row.questionType),
        options: QuestionItemEntity.decodeOptionsJson(row.optionsJson),
        correctOption: row.correctOption,
        marks: row.marks,
        difficulty: row.difficulty,
        createdAtUtc: row.createdAt.toUtc(),
        updatedAtUtc: row.updatedAt.toUtc(),
        syncStatus: row.syncStatus,
      );
}
