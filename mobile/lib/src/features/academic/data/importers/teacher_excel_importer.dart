import 'dart:isolate';
import 'dart:typed_data';

import 'package:excel_community/excel_community.dart';

import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';

/// Reads and validates a teacher-profile workbook without creating login accounts.
class TeacherExcelImporter {
  const TeacherExcelImporter();

  static Uint8List buildTemplate() {
    final workbook = Excel.createExcel();
    workbook.rename('Sheet1', 'المعلمون');
    final sheet = workbook['المعلمون'];
    const headers = ['اسم_المعلم', 'الرقم_الوظيفي', 'التخصص', 'رقم_الهاتف', 'البريد_الإلكتروني'];
    const sample = ['أ. أحمد محمد', 'T-1001', 'الرياضيات', '777123456', ''];
    for (var col = 0; col < headers.length; col++) {
      sheet.updateCell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 0), TextCellValue(headers[col]));
      sheet.updateCell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 1), TextCellValue(sample[col]));
      sheet.setColumnWidth(col, col == 0 || col == 2 ? 28 : 22);
    }
    final bytes = workbook.save();
    if (bytes == null || bytes.isEmpty) throw StateError('تعذر إنشاء نموذج استيراد المعلمين.');
    return Uint8List.fromList(bytes);
  }

  static Future<List<TeacherProfileImportDraft>> parse(Uint8List bytes) {
    return Isolate.run(() => _parseSync(bytes));
  }

  static List<TeacherProfileImportDraft> _parseSync(Uint8List bytes) {
    final workbook = Excel.decodeBytes(bytes);
    if (workbook.tables.isEmpty) return const <TeacherProfileImportDraft>[];
    final rows = workbook[workbook.tables.keys.first].rows;
    if (rows.isEmpty) return const <TeacherProfileImportDraft>[];

    String norm(String value) => value
        .toLowerCase()
        .replaceAll(RegExp(r'[\s_\-:/().]+'), '')
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ة', 'ه');
    String cell(List<dynamic> row, int index) =>
        index >= 0 && index < row.length ? (row[index]?.displayText.toString().trim() ?? '') : '';

    final headers = rows.first.map((c) => norm(c?.displayText.toString() ?? '')).toList(growable: false);
    const known = <String>{
      'اسمالمعلم', 'fullname', 'teachername', 'name',
      'الرقمالوظيفي', 'رقموظيفي', 'employeenumber', 'employeecode', 'staffid',
    };
    final hasHeader = headers.any(known.contains);
    int col(List<String> aliases, int fallback) {
      final found = headers.indexWhere(aliases.contains);
      return found >= 0 ? found : fallback;
    }
    final nameCol = col(const ['اسمالمعلم', 'الاسم', 'fullname', 'teachername', 'name'], 0);
    final codeCol = col(const ['الرقمالوظيفي', 'رقموظيفي', 'employeenumber', 'employeecode', 'staffid'], 1);
    final specializationCol = col(const ['التخصص', 'specialization', 'subject'], 2);
    final phoneCol = col(const ['رقمالهاتف', 'الهاتف', 'phone', 'mobile'], 3);
    final emailCol = col(const ['البريدالالكتروني', 'email', 'emailaddress'], 4);

    final output = <TeacherProfileImportDraft>[];
    for (var i = hasHeader ? 1 : 0; i < rows.length; i++) {
      final row = rows[i];
      final name = cell(row, nameCol);
      final code = cell(row, codeCol);
      final specialization = cell(row, specializationCol);
      final phone = cell(row, phoneCol);
      final email = cell(row, emailCol);
      if ([name, code, specialization, phone, email].every((value) => value.isEmpty)) continue;
      final errors = <String>[];
      if (name.trim().length < 2) errors.add('اسم المعلم مطلوب');
      output.add(TeacherProfileImportDraft(
        sourceRow: i + 1,
        fullName: name,
        employeeCode: code.isEmpty ? null : code,
        specialization: specialization.isEmpty ? null : specialization,
        phone: phone.isEmpty ? null : phone,
        email: email.isEmpty ? null : email,
        validationError: errors.isEmpty ? null : errors.join('، '),
      ));
    }
    return output;
  }
}
