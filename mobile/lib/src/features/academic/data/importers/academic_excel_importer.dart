import 'dart:isolate';
import 'dart:typed_data';

import 'package:excel_community/excel_community.dart';

import '../../domain/entities/institutional_entities.dart';

class AcademicExcelImporter {
  const AcademicExcelImporter();

  static Uint8List buildStructureTemplate() {
    final workbook = Excel.createExcel();
    workbook.rename('Sheet1', 'الهيكل');
    final sheet = workbook['الهيكل'];
    const headers = ['المرحلة', 'الصف_أو_المستوى', 'الفصل', 'الشعبة'];
    const samples = [
      ['المرحلة الثانوية', 'الصف الثالث الثانوي', 'الفصل 3', 'أ'],
      ['المرحلة الثانوية', 'الصف الثالث الثانوي', 'الفصل 3', 'ب'],
      ['المرحلة الأساسية', 'الصف التاسع', 'الفصل 9', 'أ'],
    ];
    for (var col = 0; col < headers.length; col++) {
      sheet.updateCell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 0), TextCellValue(headers[col]));
      sheet.setColumnWidth(col, 28);
    }
    for (var row = 0; row < samples.length; row++) {
      for (var col = 0; col < samples[row].length; col++) {
        sheet.updateCell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row + 1), TextCellValue(samples[row][col]));
      }
    }
    final bytes = workbook.save();
    if (bytes == null || bytes.isEmpty) throw StateError('تعذر إنشاء نموذج الهيكل التعليمي.');
    return Uint8List.fromList(bytes);
  }

  static Uint8List buildSubjectsTemplate() {
    final workbook = Excel.createExcel();
    workbook.rename('Sheet1', 'المواد');
    final sheet = workbook['المواد'];
    const headers = ['رمز_المادة', 'اسم_المادة', 'الاسم_بالإنجليزية', 'المرحلة'];
    const samples = [
      ['MATH101', 'الرياضيات', 'Mathematics', 'المرحلة الثانوية'],
      ['SCI101', 'العلوم', 'Science', 'المرحلة الثانوية'],
    ];
    for (var col = 0; col < headers.length; col++) {
      sheet.updateCell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 0), TextCellValue(headers[col]));
      sheet.setColumnWidth(col, col == 1 || col == 3 ? 28 : 22);
    }
    for (var row = 0; row < samples.length; row++) {
      for (var col = 0; col < samples[row].length; col++) {
        sheet.updateCell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row + 1), TextCellValue(samples[row][col]));
      }
    }
    final bytes = workbook.save();
    if (bytes == null || bytes.isEmpty) throw StateError('تعذر إنشاء نموذج المواد الدراسية.');
    return Uint8List.fromList(bytes);
  }

  static String _normalize(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[\s_\-:/().]+'), '')
      .replaceAll('أ', 'ا')
      .replaceAll('إ', 'ا')
      .replaceAll('آ', 'ا')
      .replaceAll('ة', 'ه');

  static String _cell(List<dynamic> row, int index) =>
      index >= 0 && index < row.length ? (row[index]?.displayText.toString().trim() ?? '') : '';

  static Future<List<AcademicStructureImportDraft>> parseStructure(Uint8List bytes) =>
      Isolate.run(() => _parseStructureSync(bytes));

  static List<AcademicStructureImportDraft> _parseStructureSync(Uint8List bytes) {
    final workbook = Excel.decodeBytes(bytes);
    if (workbook.tables.isEmpty) return const <AcademicStructureImportDraft>[];
    final rows = workbook[workbook.tables.keys.first].rows;
    if (rows.isEmpty) return const <AcademicStructureImportDraft>[];
    final headers = rows.first.map((c) => _normalize(c?.displayText.toString() ?? '')).toList(growable: false);
    final hasHeader = headers.isNotEmpty &&
        (headers.first.contains('المرحله') || headers.first == 'stage' || headers.first == 'stagename');
    int col(List<String> aliases, int fallback) {
      final index = headers.indexWhere(aliases.contains);
      return index >= 0 ? index : fallback;
    }
    final stageCol = col(const ['المرحله', 'stage', 'stagename'], 0);
    final levelCol = col(const ['الصفاوالمستوى', 'الصفاوالمنه', 'المستوى', 'الصف', 'level', 'levelname'], 1);
    final classCol = col(const ['الفصل', 'class', 'classname'], 2);
    final sectionCol = col(const ['الشعبه', 'section', 'sectionname'], 3);

    final output = <AcademicStructureImportDraft>[];
    for (var i = hasHeader ? 1 : 0; i < rows.length; i++) {
      final row = rows[i];
      final stage = _cell(row, stageCol);
      final level = _cell(row, levelCol);
      final className = _cell(row, classCol);
      final section = _cell(row, sectionCol);
      if ([stage, level, className, section].every((value) => value.isEmpty)) continue;
      final errors = <String>[];
      if (level.isNotEmpty && stage.isEmpty) errors.add('المرحلة مطلوبة قبل الصف');
      if (className.isNotEmpty && level.isEmpty) errors.add('الصف/المستوى مطلوب قبل الفصل');
      if (section.isNotEmpty && className.isEmpty) errors.add('الفصل مطلوب قبل الشعبة');
      output.add(AcademicStructureImportDraft(
        sourceRow: i + 1,
        stageName: stage.isEmpty ? null : stage,
        levelName: level.isEmpty ? null : level,
        className: className.isEmpty ? null : className,
        sectionName: section.isEmpty ? null : section,
        validationError: errors.isEmpty ? null : errors.join('، '),
      ));
    }
    return output;
  }

  static Future<List<SubjectImportDraft>> parseSubjects(Uint8List bytes) =>
      Isolate.run(() => _parseSubjectsSync(bytes));

  static List<SubjectImportDraft> _parseSubjectsSync(Uint8List bytes) {
    final workbook = Excel.decodeBytes(bytes);
    if (workbook.tables.isEmpty) return const <SubjectImportDraft>[];
    final rows = workbook[workbook.tables.keys.first].rows;
    if (rows.isEmpty) return const <SubjectImportDraft>[];
    final headers = rows.first.map((c) => _normalize(c?.displayText.toString() ?? '')).toList(growable: false);
    final hasHeader = headers.isNotEmpty &&
        (headers.first.contains('رمزالماده') || headers.first == 'subjectcode' || headers.first == 'code');
    int col(List<String> aliases, int fallback) {
      final index = headers.indexWhere(aliases.contains);
      return index >= 0 ? index : fallback;
    }
    final codeCol = col(const ['رمزالماده', 'subjectcode', 'code', 'رمز'], 0);
    final nameCol = col(const ['اسمالماده', 'subjectname', 'subject', 'name'], 1);
    final nameEnCol = col(const ['الاسمالانجليزيه', 'nameen', 'subjecten', 'englishname'], 2);
    final stageCol = col(const ['المرحله', 'stage', 'stagename'], 3);

    final output = <SubjectImportDraft>[];
    for (var i = hasHeader ? 1 : 0; i < rows.length; i++) {
      final row = rows[i];
      final code = _cell(row, codeCol);
      final name = _cell(row, nameCol);
      final nameEn = _cell(row, nameEnCol);
      final stage = _cell(row, stageCol);
      if ([code, name, nameEn, stage].every((value) => value.isEmpty)) continue;
      final errors = <String>[];
      if (code.isEmpty) errors.add('رمز المادة مطلوب');
      if (name.isEmpty) errors.add('اسم المادة مطلوب');
      output.add(SubjectImportDraft(
        sourceRow: i + 1,
        code: code,
        name: name,
        nameEn: nameEn.isEmpty ? null : nameEn,
        stageName: stage.isEmpty ? null : stage,
        validationError: errors.isEmpty ? null : errors.join('، '),
      ));
    }
    return output;
  }
}
