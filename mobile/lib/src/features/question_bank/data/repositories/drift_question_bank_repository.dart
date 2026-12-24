import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:excel_community/excel_community.dart';
import 'package:uuid/uuid.dart';

import '../../../../database/app_database.dart';
import '../../../../database/tables/core_tables.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../domain/entities/question_item_entity.dart';
import '../../domain/repositories/question_bank_repository.dart';

/// Offline-First Drift implementation of [QuestionBankRepository] + Automated CSV/TXT Importer.
class DriftQuestionBankRepository implements QuestionBankRepository {
  final AppDatabase _db;
  static const Uuid _uuid = Uuid();

  const DriftQuestionBankRepository(this._db);

  @override
  Stream<List<QuestionItemEntity>> watchQuestions(String institutionId) {
    final query = _db.select(_db.questionBankItems)
      ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]);
    return query.watch().map((rows) => rows.map(_mapRow).toList());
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
    return _db.transaction(() => _upsertQuestionInTransaction(
          id: id,
          institutionId: institutionId,
          createdBy: createdBy,
          subjectName: subjectName,
          topic: topic,
          questionText: questionText,
          questionType: questionType,
          options: options,
          correctOption: correctOption,
          marks: marks,
          difficulty: difficulty,
          now: now,
        ));
  }

  Future<QuestionItemEntity> _upsertQuestionInTransaction({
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
    required DateTime now,
  }) async {
    final cleanSubject = subjectName.trim();
    final cleanText = questionText.trim();
    if (cleanSubject.isEmpty || cleanText.isEmpty) {
      throw FormatException('المادة ونص السؤال مطلوبان.');
    }
    if (questionType != OmrQuestionType.mcq && questionType != OmrQuestionType.trueFalse) {
      throw FormatException('نوع السؤال غير مدعوم في بنك أسئلة OMR.');
    }
    final cleanOptions = questionType == OmrQuestionType.trueFalse
        ? const ['صحيح', 'خطأ']
        : options.map((o) => o.trim()).toList(growable: false);
    if (questionType == OmrQuestionType.mcq && (cleanOptions.length != 4 || cleanOptions.any((o) => o.isEmpty))) {
      throw FormatException('سؤال الاختيار من متعدد يجب أن يحتوي أربعة خيارات مكتملة.');
    }
    if (!_isValidCorrectOption(correctOption, questionType)) {
      throw FormatException('الإجابة الصحيحة يجب أن تكون أحد الخيارات المسموحة للسؤال.');
    }
    final cleanCorrect = _normalizeCorrectOption(correctOption, questionType);
    if (marks <= 0) throw FormatException('درجة السؤال يجب أن تكون أكبر من صفر.');
    final qId = id ?? _uuid.v4();
    final existing = await (_db.select(_db.questionBankItems)..where((t) => t.id.equals(qId))).getSingleOrNull();
    final createdAt = existing?.createdAt ?? now;

    final entity = QuestionItemEntity(
      id: qId,
      institutionId: institutionId,
      createdBy: createdBy,
      subjectName: cleanSubject,
      topic: topic?.trim().isEmpty ?? true ? null : topic!.trim(),
      questionText: cleanText,
      questionType: questionType,
      options: cleanOptions,
      correctOption: cleanCorrect,
      marks: marks,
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
  }

  @override
  Future<int> importQuestionsBatch({
    required String institutionId,
    String? createdBy,
    required List<ImportedQuestionDraft> drafts,
  }) async {
    if (drafts.isEmpty) return 0;

    final seen = <String>{};
    for (var i = 0; i < drafts.length; i++) {
      final draft = drafts[i];
      if (draft.validationError != null) {
        throw FormatException('صف السؤال ${draft.sourceRow == 0 ? i + 1 : draft.sourceRow}: ${draft.validationError}');
      }
      final signature = '${draft.subjectName.trim().toLowerCase()}|${draft.questionText.trim().toLowerCase()}';
      if (!seen.add(signature)) {
        throw FormatException('السؤال «${draft.questionText}» مكرر داخل ملف الاستيراد.');
      }
      // Re-check the file at the persistence boundary; UI previews are advisory.
      if (draft.subjectName.trim().isEmpty || draft.questionText.trim().isEmpty ||
          draft.marks <= 0 ||
          !_isValidCorrectOption(draft.correctOption, draft.questionType) ||
          (draft.questionType == OmrQuestionType.mcq &&
          (draft.options.length != 4 || draft.options.any((option) => option.trim().isEmpty)))) {
        throw FormatException('بيانات السؤال في الصف ${draft.sourceRow == 0 ? i + 1 : draft.sourceRow} غير مكتملة.');
      }
    }

    final now = DateTime.now().toUtc();
    return _db.transaction(() async {
      final existingRows = await (_db.select(_db.questionBankItems)
            ..where((t) => t.institutionId.equals(institutionId) & t.deletedAt.isNull()))
          .get();
      final existingSignatures = existingRows
          .map((row) => '${row.subjectName.trim().toLowerCase()}|${row.questionText.trim().toLowerCase()}')
          .toSet();
      for (final draft in drafts) {
        final signature = '${draft.subjectName.trim().toLowerCase()}|${draft.questionText.trim().toLowerCase()}';
        if (existingSignatures.contains(signature)) {
          throw FormatException('السؤال «${draft.questionText}» موجود مسبقاً في بنك الأسئلة.');
        }
      }

      for (final draft in drafts) {
        await _upsertQuestionInTransaction(
          institutionId: institutionId,
          createdBy: createdBy,
          subjectName: draft.subjectName,
          topic: draft.topic,
          questionText: draft.questionText,
          questionType: draft.questionType,
          options: draft.options,
          correctOption: draft.correctOption,
          marks: draft.marks,
          difficulty: draft.difficulty,
          now: now,
        );
      }
      return drafts.length;
    });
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

  /// Builds an editable Arabic Excel workbook for importing MCQ and True/False questions.
  static Uint8List buildQuestionsXlsxTemplate() {
    final workbook = Excel.createExcel();
    workbook.rename('Sheet1', 'بنك الأسئلة');
    final sheet = workbook['بنك الأسئلة'];
    const headers = <String>[
      'المادة',
      'الموضوع',
      'نوع_السؤال',
      'نص_السؤال',
      'الخيار_1',
      'الخيار_2',
      'الخيار_3',
      'الخيار_4',
      'الإجابة_الصحيحة',
      'الدرجة',
      'الصعوبة',
    ];
    const samples = <List<String>>[
      ['الرياضيات', 'الضرب', 'MCQ', 'ما ناتج 7 × 8 ؟', '54', '56', '64', '48', '2', '1', 'easy'],
      ['العلوم', 'الماء', 'TRUE_FALSE', 'الماء مركب من الهيدروجين والأكسجين.', 'صحيح', 'خطأ', '', '', 'T', '1', 'easy'],
    ];
    for (var col = 0; col < headers.length; col++) {
      sheet.updateCell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 0), TextCellValue(headers[col]));
      sheet.setColumnWidth(col, col == 3 ? 42 : (col == 0 || col == 1 ? 24 : 18));
    }
    for (var row = 0; row < samples.length; row++) {
      for (var col = 0; col < samples[row].length; col++) {
        sheet.updateCell(
          CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row + 1),
          TextCellValue(samples[row][col]),
        );
      }
    }
    final bytes = workbook.save();
    if (bytes == null || bytes.isEmpty) throw StateError('تعذر إنشاء نموذج بنك الأسئلة Excel.');
    return Uint8List.fromList(bytes);
  }

  /// Decodes the first XLSX worksheet away from the UI isolate.
  static Future<List<ImportedQuestionDraft>> parseQuestionsSpreadsheet(Uint8List bytes) {
    return Isolate.run(() => _parseQuestionsSpreadsheetSync(bytes));
  }

  static List<ImportedQuestionDraft> _parseQuestionsSpreadsheetSync(Uint8List bytes) {
    final workbook = Excel.decodeBytes(bytes);
    if (workbook.tables.isEmpty) return const <ImportedQuestionDraft>[];
    final rows = workbook[workbook.tables.keys.first].rows;
    if (rows.isEmpty) return const <ImportedQuestionDraft>[];

    String cell(List<dynamic> row, int index) =>
        index >= 0 && index < row.length ? (row[index]?.displayText.toString().trim() ?? '') : '';
    String header(String value) => value
        .toLowerCase()
        .replaceAll(RegExp(r'[\s_\-:/().]+'), '')
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ة', 'ه');

    final headers = rows.first.map((c) => header(c?.displayText.toString() ?? '')).toList(growable: false);
    const known = <String>{
      'الماده', 'المقرر', 'subject', 'subjectname',
      'نوعالسؤال', 'النوع', 'questiontype', 'type',
      'نصالسؤال', 'السؤال', 'questiontext', 'question',
    };
    final hasHeader = headers.any(known.contains);
    int col(List<String> aliases, int fallback) {
      final found = headers.indexWhere(aliases.contains);
      return found >= 0 ? found : fallback;
    }
    final subjectCol = col(const ['الماده', 'المقرر', 'subject', 'subjectname'], 0);
    final topicCol = col(const ['الموضوع', 'topic', 'unit'], 1);
    final typeCol = col(const ['نوعالسؤال', 'النوع', 'questiontype', 'type'], 2);
    final textCol = col(const ['نصالسؤال', 'السؤال', 'questiontext', 'question'], 3);
    final option1Col = col(const ['الخيار1', 'option1', 'optiona'], 4);
    final option2Col = col(const ['الخيار2', 'option2', 'optionb'], 5);
    final option3Col = col(const ['الخيار3', 'option3', 'optionc'], 6);
    final option4Col = col(const ['الخيار4', 'option4', 'optiond'], 7);
    final correctCol = col(const ['الاجابهالصحيحه', 'الاجابه', 'correctoption', 'answer'], 8);
    final marksCol = col(const ['الدرجه', 'العلامه', 'marks', 'score'], 9);
    final difficultyCol = col(const ['الصعوبه', 'difficulty', 'level'], 10);

    final output = <ImportedQuestionDraft>[];
    for (var i = hasHeader ? 1 : 0; i < rows.length; i++) {
      final row = rows[i];
      final subject = cell(row, subjectCol);
      final topic = cell(row, topicCol);
      final typeToken = cell(row, typeCol).trim().toUpperCase();
      final text = cell(row, textCol);
      final rawCorrect = cell(row, correctCol);
      final rawMarks = cell(row, marksCol);
      final difficulty = cell(row, difficultyCol);
      final rawOptions = [
        cell(row, option1Col), cell(row, option2Col), cell(row, option3Col), cell(row, option4Col),
      ];
      if ([subject, topic, typeToken, text, rawCorrect, rawMarks, difficulty, ...rawOptions]
          .every((value) => value.isEmpty)) continue;

      final errors = <String>[];
      final isTrueFalse = typeToken == 'TRUE_FALSE' || typeToken == 'TF' ||
          typeToken.contains('صح') || typeToken.contains('خطا') || typeToken.contains('خطأ');
      final isMcq = typeToken == 'MCQ' || typeToken.contains('اختيار') || typeToken.isEmpty;
      if (subject.isEmpty) errors.add('المادة مفقودة');
      if (text.isEmpty) errors.add('نص السؤال مفقود');
      if (!isTrueFalse && !isMcq) errors.add('نوع السؤال غير مدعوم؛ المسموح MCQ أو TRUE_FALSE');
      if (isMcq && rawOptions.any((option) => option.isEmpty)) errors.add('يجب إدخال الخيارات الأربعة');
      final marksValue = double.tryParse(rawMarks);
      if (rawMarks.isNotEmpty && (marksValue == null || marksValue <= 0)) errors.add('درجة السؤال غير صحيحة');
      final correct = _normalizeCorrectOption(rawCorrect, isTrueFalse
          ? OmrQuestionType.trueFalse : OmrQuestionType.mcq);
      if (rawCorrect.isEmpty) errors.add('الإجابة الصحيحة مفقودة');
      output.add(ImportedQuestionDraft(
        sourceRow: i + 1,
        subjectName: subject,
        topic: topic.isEmpty ? null : topic,
        questionText: text,
        questionType: isTrueFalse ? OmrQuestionType.trueFalse : OmrQuestionType.mcq,
        options: isTrueFalse ? const ['صحيح', 'خطأ'] : rawOptions,
        correctOption: correct,
        marks: marksValue ?? 1.0,
        difficulty: difficulty.isEmpty ? 'medium' : _normalizeDifficulty(difficulty),
        validationError: errors.isEmpty ? null : errors.join('، '),
      ));
    }
    return output;
  }

  /// Generates a ready-to-fill Arabic UTF-8 BOM CSV template for automated Question Bank upload.
  static Uint8List buildQuestionsCsvTemplate() {
    const csv = 'المقرر_المادة,النوع,نص_السؤال,الخيار_1,الخيار_2,الخيار_3,الخيار_4,الاجابة_الصحيحة,الدرجة,الصعوبة\r\n'
        'الرياضيات,MCQ,ما ناتج 7 × 8 ؟,54,56,64,48,2,1,easy\r\n'
        'العلوم,TRUE_FALSE,الماء مركب يتكون من الهيدروجين والأكسجين.,صحيح,خطأ,,,T,1,easy\r\n'
        'الحاسب الآلي,MCQ,أي مما يلي يُعد نظام تشغيل مفتوح المصدر؟,Windows,Linux,macOS,iOS,2,2,medium\r\n';
    return Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(csv)]);
  }

  /// Parses an automated CSV/TXT question file (supports MCQ & TRUE_FALSE in Arabic or English).
  static List<ImportedQuestionDraft> parseQuestionsCsv(Uint8List bytes) {
    var content = utf8.decode(bytes, allowMalformed: true);
    if (content.startsWith('\uFEFF')) content = content.substring(1);

    final lines = const LineSplitter()
        .convert(content)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) return const [];

    final delimiter = lines.first.contains(';') && !lines.first.contains(',') ? ';' : ',';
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

      final rawCorrect = cols.length > 7 ? cols[7].trim() : '';
      final rawMarks = cols.length > 8 ? cols[8].trim() : '1';
      final marks = double.tryParse(rawMarks);
      final difficulty = cols.length > 9 ? _normalizeDifficulty(cols[9].trim()) : 'medium';
      final errors = <String>[];
      if (subject.trim().isEmpty) errors.add('المادة مفقودة');
      if (qText.isEmpty) errors.add('نص السؤال مفقود');
      if (qType == OmrQuestionType.mcq && options.any((option) => option.trim().isEmpty)) {
        errors.add('يجب إدخال الخيارات الأربعة');
      }
      if (!_isValidCorrectOption(rawCorrect, qType)) errors.add('الإجابة الصحيحة غير صالحة');
      if (marks == null || marks <= 0) errors.add('درجة السؤال غير صحيحة');

      drafts.add(
        ImportedQuestionDraft(
          sourceRow: i + 1,
          subjectName: subject,
          questionText: qText,
          questionType: qType,
          options: options,
          correctOption: _isValidCorrectOption(rawCorrect, qType)
              ? _normalizeCorrectOption(rawCorrect, qType)
              : (qType == OmrQuestionType.trueFalse ? 'T' : '1'),
          marks: marks ?? 1.0,
          difficulty: difficulty,
          validationError: errors.isEmpty ? null : errors.join('، '),
        ),
      );
    }
    return drafts;
  }

  static bool _isValidCorrectOption(String raw, OmrQuestionType type) {
    final value = raw.trim().toUpperCase();
    if (type == OmrQuestionType.trueFalse) {
      return const {'T', 'F', 'TRUE', 'FALSE', '1', '2', 'ص', 'خ', 'صحيح', 'خطأ'}.contains(value);
    }
    return const {'1', '2', '3', '4', 'A', 'B', 'C', 'D', 'أ', 'ب', 'ج', 'د'}.contains(value);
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
