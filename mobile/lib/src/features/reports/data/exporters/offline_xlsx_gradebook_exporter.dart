import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import '../../domain/entities/exam_analytics.dart';

/// Parsed student row extracted from an imported UTF-8 CSV or Microsoft Excel (`.xlsx`) file.
class ImportedStudentRow {
  final String academicNumber;
  final String fullName;
  final String? classSection;
  final String? guardianPhone;

  const ImportedStudentRow({
    required this.academicNumber,
    required this.fullName,
    this.classSection,
    this.guardianPhone,
  });
}

/// Parsed teacher row extracted from an imported Microsoft Excel (`.xlsx`) or UTF-8 CSV file.
class ImportedTeacherRow {
  final String fullName;
  final String? employeeCode;
  final String? specialization;
  final String? phone;
  final String? email;

  const ImportedTeacherRow({
    required this.fullName,
    this.employeeCode,
    this.specialization,
    this.phone,
    this.email,
  });
}

/// Parsed manual/coursework grade row imported from Excel (`.xlsx`) or CSV.
class ImportedSubjectGradeRow {
  final String academicNumber;
  final String? studentName;
  final double? homeworkScore;
  final double? courseworkScore;
  final double? examScore;
  final String? notes;

  const ImportedSubjectGradeRow({
    required this.academicNumber,
    this.studentName,
    this.homeworkScore,
    this.courseworkScore,
    this.examScore,
    this.notes,
  });
}

/// 100% Pure-Dart Offline Microsoft Excel (`.xlsx` OOXML) Gradebook Exporter & Arabic CSV Roster Tool.
///
/// Zero external `excel` / `archive` dependency conflict -> compiles cleanly on Android, iOS, Windows, and Linux!
/// Produces genuine multi-sheet `.xlsx` files with native Arabic RTL (`rightToLeft="1"`):
/// - Sheet 1: `كشف الدرجات`
/// - Sheet 2: `تحليل الأسئلة`
final class OfflineXlsxGradebookExporter {
  const OfflineXlsxGradebookExporter();

  /// Generates a genuine `.xlsx` Microsoft Excel workbook off the UI thread.
  Future<Uint8List> exportGradebookXlsx(ExamFullAnalyticsReport report) {
    return Isolate.run(() => exportGradebookXlsxSync(report));
  }

  static Uint8List exportGradebookXlsxSync(ExamFullAnalyticsReport report) {
    final gradesRows = <List<Object?>>[
      [
        'م',
        'الرقم الأكاديمي',
        'اسم الطالب',
        'الصف / الشعبة',
        'النموذج',
        'صحيح',
        'خطأ',
        'فارغ',
        'مزدوج',
        'الدرجة النهائية',
        'الدرجة الكلية',
        'النسبة %',
        'التقدير',
        'حالة المراجعة',
      ],
      for (var i = 0; i < report.gradeRows.length; i++)
        [
          i + 1,
          report.gradeRows[i].academicNumber,
          report.gradeRows[i].studentName,
          report.gradeRows[i].classSection,
          report.gradeRows[i].submission.versionCode,
          report.gradeRows[i].submission.correctCount,
          report.gradeRows[i].submission.wrongCount,
          report.gradeRows[i].submission.blankCount,
          report.gradeRows[i].submission.doubleMarkCount,
          report.gradeRows[i].submission.finalScore,
          report.gradeRows[i].submission.totalMarks,
          report.gradeRows[i].percentage,
          report.gradeRows[i].gradeLabelAr,
          report.gradeRows[i].submission.requiresReview ? 'يحتاج مراجعة' : 'معتمد',
        ],
    ];

    final analysisRows = <List<Object?>>[
      [
        'رقم السؤال',
        'النوع',
        'الإجابة الصحيحة',
        'إجابات صحيحة',
        'إجمالي الطلاب',
        'معامل السهولة P%',
        'التصنيف التربوي',
        'معامل التمييز D',
        'توزيع البدائل',
      ],
      for (final item in report.itemAnalyses)
        [
          item.questionNumber,
          item.questionType.wireValue == 'TRUE_FALSE' ? 'صح / خطأ' : 'اختيار متعدد',
          item.correctOption,
          item.correctCount,
          item.totalAttempts,
          item.difficultyIndexPercent,
          item.difficultyBandAr,
          item.discriminationIndex ?? '-',
          item.distractorCounts.entries.map((e) => '${e.key}:${e.value}').join(' | '),
        ],
    ];

    final files = <String, Uint8List>{
      '[Content_Types].xml': _utf8(_contentTypesXml),
      '_rels/.rels': _utf8(_rootRelsXml),
      'xl/workbook.xml': _utf8(_workbookXml),
      'xl/_rels/workbook.xml.rels': _utf8(_workbookRelsXml),
      'xl/styles.xml': _utf8(_stylesXml),
      'xl/worksheets/sheet1.xml': _utf8(_buildWorksheetXml(gradesRows)),
      'xl/worksheets/sheet2.xml': _utf8(_buildWorksheetXml(analysisRows)),
    };

    return _buildStoredZip(files);
  }

  /// Generates a ready-to-fill Arabic UTF-8 BOM CSV template for bulk student import.
  static Uint8List buildStudentImportCsvTemplate() {
    const csv = 'الرقم_الاكاديمي,اسم_الطالب,الصف_الشعبة,جوال_ولي_الامر\r\n'
        '240918,أحمد محمد العتيبي,الصف السابع - شعبة أ,777000001\r\n'
        '240919,سالم عبدالله الحربي,الصف السابع - شعبة أ,777000002\r\n';
    return Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(csv)]);
  }

  /// Exports a ready-to-fill Arabic RTL Microsoft Excel (`.xlsx`) template for bulk student import.
  /// Using `.xlsx` prevents Windows Microsoft Excel from corrupting Arabic CSV encoding.
  static Uint8List exportStudentsTemplateXlsx() {
    final rows = <List<Object?>>[
      const <Object?>['الرقم الأكاديمي', 'اسم الطالب الكامل', 'الصف / الشعبة', 'جوال ولي الأمر'],
      const <Object?>['240918', 'أحمد محمد الصالح', 'الصف السابع - شعبة أ', '777000001'],
      const <Object?>['240919', 'سالم عبدالله المنصور', 'الصف السابع - شعبة أ', '777000002'],
    ];
    return _buildSingleSheetXlsx('الطلاب', rows);
  }

  /// Exports any custom single-sheet Arabic RTL `.xlsx` workbook (Rosters, Tuition Fees, Gradebooks, Broadsheets).
  static Uint8List exportCustomSingleSheetXlsx({
    required String sheetName,
    required List<List<Object?>> rows,
  }) {
    final safeName = sheetName.trim().isEmpty
        ? 'SEAS_Report'
        : (sheetName.trim().length > 31 ? sheetName.trim().substring(0, 31) : sheetName.trim());
    return _buildSingleSheetXlsx(safeName, rows);
  }

  /// Exports a ready-to-fill Arabic RTL Excel (`.xlsx`) template for Manual & Coursework Grade entry.
  static Uint8List exportManualGradebookTemplateXlsx({
    required String subjectName,
    required String homeworkLabel,
    required double homeworkMax,
    required String courseworkLabel,
    required double courseworkMax,
    required String examLabel,
    required double examMax,
    required List<({String academicNumber, String fullName, double hw, double cw, double ex, String? notes})>
        students,
  }) {
    final rows = <List<Object?>>[
      <Object?>[
        'الرقم الأكاديمي',
        'اسم الطالب',
        '$homeworkLabel ($homeworkMax)',
        '$courseworkLabel ($courseworkMax)',
        '$examLabel ($examMax)',
        'ملاحظات',
      ],
      for (final st in students)
        <Object?>[
          st.academicNumber,
          st.fullName,
          st.hw,
          st.cw,
          st.ex,
          st.notes ?? '',
        ],
    ];
    return exportCustomSingleSheetXlsx(sheetName: 'رصد_$subjectName', rows: rows);
  }

  /// Parses an uploaded Excel (`.xlsx`) or CSV manual/coursework grade sheet.
  static List<ImportedSubjectGradeRow> parseManualGradesFile(Uint8List bytes) {
    final tableRows = _isZipArchive(bytes) ? parseXlsxTableRows(bytes) : _parseCsvTableRows(bytes);
    if (tableRows.isEmpty) return const <ImportedSubjectGradeRow>[];

    double? parseOptNum(List<String> cols, int idx) {
      if (idx < 0 || idx >= cols.length) return null;
      final clean = cols[idx].trim().replaceAll('،', '.').replaceAll(',', '.');
      if (clean.isEmpty) return null;
      return double.tryParse(clean);
    }

    var startRow = 0;
    final firstRow = tableRows.first.map((c) => c.trim()).toList();
    if (firstRow.any(
      (c) =>
          c.contains('الرقم') ||
          c.contains('اسم') ||
          c.toLowerCase().contains('academic') ||
          c.toLowerCase().contains('name'),
    )) {
      startRow = 1;
    }

    final result = <ImportedSubjectGradeRow>[];
    for (var i = startRow; i < tableRows.length; i++) {
      final cols = tableRows[i];
      if (cols.isEmpty) continue;
      var code = cols[0].trim();
      if (RegExp(r'^\d+\.0+$').hasMatch(code)) {
        code = code.substring(0, code.indexOf('.'));
      }
      if (code.isEmpty) continue;
      result.add(
        ImportedSubjectGradeRow(
          academicNumber: code,
          studentName: cols.length > 1 ? cols[1].trim() : null,
          homeworkScore: parseOptNum(cols, 2),
          courseworkScore: parseOptNum(cols, 3),
          examScore: parseOptNum(cols, 4),
          notes: cols.length > 5 && cols[5].trim().isNotEmpty ? cols[5].trim() : null,
        ),
      );
    }
    return result;
  }

  static Uint8List _buildSingleSheetXlsx(String sheetName, List<List<Object?>> rows) {
    const singleSheetContentTypes =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
        '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        '</Types>';
    final singleSheetWb =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets><sheet name="${_xmlEscape(sheetName)}" sheetId="1" r:id="rId1"/></sheets>'
        '</workbook>';
    const singleSheetRels =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
        '</Relationships>';

    return _buildStoredZip(<String, Uint8List>{
      '[Content_Types].xml': _utf8(singleSheetContentTypes),
      '_rels/.rels': _utf8(_rootRelsXml),
      'xl/workbook.xml': _utf8(singleSheetWb),
      'xl/_rels/workbook.xml.rels': _utf8(singleSheetRels),
      'xl/styles.xml': _utf8(_stylesXml),
      'xl/worksheets/sheet1.xml': _utf8(_buildWorksheetXml(rows)),
    });
  }

  /// Exports a ready-to-fill Arabic RTL Microsoft Excel (`.xlsx`) template for bulk teacher import.
  static Uint8List exportTeachersTemplateXlsx() {
    final rows = <List<Object?>>[
      const <Object?>['الاسم الكامل للمعلم', 'الرقم الوظيفي', 'التخصص', 'رقم الهاتف', 'البريد الإلكتروني'],
      const <Object?>['أ. محمد أحمد الصالح', 'T-101', 'الرياضيات', '+967777111222', 'mohammed@school.edu'],
      const <Object?>['أ. سارة علي المنصور', 'T-102', 'اللغة العربية', '+967777333444', 'sara@school.edu'],
    ];
    const singleSheetContentTypes =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
        '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        '</Types>';
    const singleSheetWb =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets><sheet name="المعلمون" sheetId="1" r:id="rId1"/></sheets>'
        '</workbook>';
    const singleSheetRels =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
        '</Relationships>';

    return _buildStoredZip(<String, Uint8List>{
      '[Content_Types].xml': _utf8(singleSheetContentTypes),
      '_rels/.rels': _utf8(_rootRelsXml),
      'xl/workbook.xml': _utf8(singleSheetWb),
      'xl/_rels/workbook.xml.rels': _utf8(singleSheetRels),
      'xl/styles.xml': _utf8(_stylesXml),
      'xl/worksheets/sheet1.xml': _utf8(_buildWorksheetXml(rows)),
    });
  }

  /// Exports a ready-to-fill Arabic RTL Microsoft Excel (`.xlsx`) template for bulk Question Bank import.
  static Uint8List exportQuestionBankTemplateXlsx() {
    final rows = <List<Object?>>[
      const <Object?>[
        'المادة',
        'النوع (MCQ/TF)',
        'نص السؤال',
        'الخيار 1',
        'الخيار 2',
        'الخيار 3',
        'الخيار 4',
        'الإجابة الصحيحة',
        'الدرجة',
        'الصعوبة',
      ],
      const <Object?>[
        'الرياضيات',
        'MCQ',
        'ما ناتج 7 × 8 ؟',
        '54',
        '56',
        '58',
        '64',
        '2',
        1,
        'سهل',
      ],
      const <Object?>[
        'العلوم',
        'TF',
        'يدور القمر حول الأرض.',
        'صحيح',
        'خطأ',
        '',
        '',
        'T',
        1,
        'سهل',
      ],
    ];
    const singleSheetContentTypes =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
        '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        '</Types>';
    const singleSheetWb =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets><sheet name="بنك الأسئلة" sheetId="1" r:id="rId1"/></sheets>'
        '</workbook>';
    const singleSheetRels =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
        '</Relationships>';

    return _buildStoredZip(<String, Uint8List>{
      '[Content_Types].xml': _utf8(singleSheetContentTypes),
      '_rels/.rels': _utf8(_rootRelsXml),
      'xl/workbook.xml': _utf8(singleSheetWb),
      'xl/_rels/workbook.xml.rels': _utf8(singleSheetRels),
      'xl/styles.xml': _utf8(_stylesXml),
      'xl/worksheets/sheet1.xml': _utf8(_buildWorksheetXml(rows)),
    });
  }

  /// Auto-detects Microsoft Excel (`.xlsx`) vs UTF-8 CSV/TSV and parses teachers.
  static List<ImportedTeacherRow> parseTeachersFile(Uint8List bytes) {
    final tableRows = _isZipArchive(bytes) ? parseXlsxTableRows(bytes) : _parseCsvTableRows(bytes);
    if (tableRows.isEmpty) return const <ImportedTeacherRow>[];

    final result = <ImportedTeacherRow>[];
    for (var i = 0; i < tableRows.length; i++) {
      final cols = tableRows[i];
      if (cols.isEmpty) continue;
      final first = cols[0].trim();
      if (first.isEmpty) continue;
      // Skip Arabic/English header row automatically
      final low = first.toLowerCase();
      if (i == 0 &&
          (first.contains('الاسم') ||
              first.contains('اسم') ||
              low.contains('name') ||
              low.contains('teacher') ||
              low.contains('full_name'))) {
        continue;
      }
      String? optAt(int idx) => idx < cols.length && cols[idx].trim().isNotEmpty ? cols[idx].trim() : null;
      result.add(
        ImportedTeacherRow(
          fullName: first,
          employeeCode: optAt(1),
          specialization: optAt(2),
          phone: optAt(3),
          email: optAt(4),
        ),
      );
    }
    return result;
  }

  /// Auto-detects Microsoft Excel (`.xlsx`) vs CSV/TSV (UTF-8, UTF-16LE/BE, or Windows-1256 Arabic)
  /// and parses student rosters cleanly without garbled symbols.
  static List<ImportedStudentRow> parseStudentsFile(Uint8List bytes) {
    final tableRows = _isZipArchive(bytes) ? parseXlsxTableRows(bytes) : _parseCsvTableRows(bytes);
    return _parseStudentTableRows(tableRows);
  }

  static List<ImportedStudentRow> _parseStudentTableRows(List<List<String>> tableRows) {
    if (tableRows.isEmpty) return const <ImportedStudentRow>[];

    var codeCol = 0;
    var nameCol = 1;
    var classCol = 2;
    var phoneCol = 3;
    var startRow = 0;

    final firstRow = tableRows.first.map((c) => c.trim()).toList();
    final headerJoined = firstRow.join(' ').toLowerCase();
    final hasHeader = firstRow.any((cell) {
      final low = cell.toLowerCase();
      return cell.contains('الرقم') ||
          cell.contains('اسم') ||
          cell.contains('الطالب') ||
          low.contains('academic') ||
          low.contains('student') ||
          low.contains('name') ||
          low == 'id' ||
          low == 'code';
    });

    if (hasHeader) {
      startRow = 1;
      for (var c = 0; c < firstRow.length; c++) {
        final cell = firstRow[c];
        final low = cell.toLowerCase();
        if (cell.contains('الرقم') || low.contains('academic') || low == 'id' || low == 'code' || low.contains('number')) {
          codeCol = c;
        } else if (cell.contains('اسم') || cell.contains('الطالب') || low.contains('name')) {
          nameCol = c;
        } else if (cell.contains('الصف') || cell.contains('الشعبة') || cell.contains('الفصل') || low.contains('class') || low.contains('grade') || low.contains('section')) {
          classCol = c;
        } else if (cell.contains('جوال') || cell.contains('هاتف') || cell.contains('ولي') || low.contains('phone') || low.contains('mobile') || low.contains('guardian')) {
          phoneCol = c;
        }
      }
      if (codeCol == nameCol && headerJoined.isNotEmpty) {
        codeCol = 0;
        nameCol = 1;
      }
    }

    String cleanCell(List<String> cols, int idx, {bool stripDecimalZero = false}) {
      if (idx < 0 || idx >= cols.length) return '';
      var v = cols[idx].trim();
      if (stripDecimalZero && RegExp(r'^\d+\.0+$').hasMatch(v)) {
        v = v.substring(0, v.indexOf('.'));
      }
      return v;
    }

    final result = <ImportedStudentRow>[];
    for (var i = startRow; i < tableRows.length; i++) {
      final cols = tableRows[i];
      if (cols.length < 2) continue;
      final code = cleanCell(cols, codeCol, stripDecimalZero: true);
      final name = cleanCell(cols, nameCol);
      if (code.isEmpty || name.isEmpty) continue;
      if (code.contains('\uFFFD') || name.contains('\uFFFD')) continue;
      final cls = cleanCell(cols, classCol);
      final phone = cleanCell(cols, phoneCol, stripDecimalZero: true);
      result.add(
        ImportedStudentRow(
          academicNumber: code,
          fullName: name,
          classSection: cls.isNotEmpty ? cls : null,
          guardianPhone: phone.isNotEmpty ? phone : null,
        ),
      );
    }
    return result;
  }

  static bool _isZipArchive(Uint8List bytes) =>
      bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04;

  static bool _isLegacyOle2Xls(Uint8List bytes) =>
      bytes.length >= 4 && bytes[0] == 0xD0 && bytes[1] == 0xCF && bytes[2] == 0x11 && bytes[3] == 0xE0;

  static bool _isPdfDocument(Uint8List bytes) =>
      bytes.length >= 4 && bytes[0] == 0x25 && bytes[1] == 0x50 && bytes[2] == 0x44 && bytes[3] == 0x46;

  /// Official Microsoft Windows-1256 (Arabic ANSI) codepage mapping for bytes `0x80..0xFF`.
  static const List<int> _cp1256Upper = <int>[
    0x20AC, 0x067E, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0679, 0x2039, 0x0152, 0x0686, 0x0698, 0x0688,
    0x06AF, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x06A9, 0x2122, 0x0691, 0x203A, 0x0153, 0x200C, 0x200D, 0x06BA,
    0x00A0, 0x060C, 0x00A2, 0x00A3, 0x00A4, 0x00A5, 0x00A6, 0x00A7,
    0x00A8, 0x00A9, 0x06BE, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x00AF,
    0x00B0, 0x00B1, 0x00B2, 0x00B3, 0x00B4, 0x00B5, 0x00B6, 0x00B7,
    0x00B8, 0x00B9, 0x061B, 0x00BB, 0x00BC, 0x00BD, 0x00BE, 0x061F,
    0x06C1, 0x0621, 0x0622, 0x0623, 0x0624, 0x0625, 0x0626, 0x0627,
    0x0628, 0x0629, 0x062A, 0x062B, 0x062C, 0x062D, 0x062E, 0x062F,
    0x0630, 0x0631, 0x0632, 0x0633, 0x0634, 0x0635, 0x0636, 0x00D7,
    0x0637, 0x0638, 0x0639, 0x063A, 0x0640, 0x0641, 0x0642, 0x0643,
    0x00E0, 0x0644, 0x00E2, 0x0645, 0x0646, 0x0647, 0x0648, 0x00E7,
    0x00E8, 0x00E9, 0x00EA, 0x00EB, 0x0649, 0x064A, 0x00EE, 0x00EF,
    0x064B, 0x064C, 0x064D, 0x064E, 0x00F4, 0x064F, 0x0650, 0x00F7,
    0x0651, 0x00F9, 0x0652, 0x00FB, 0x00FC, 0x200E, 0x200F, 0x06D2,
  ];

  /// Decodes Arabic/English CSV or TXT bytes reliably across UTF-8 (with/without BOM),
  /// UTF-16LE/UTF-16BE (Excel Unicode Text), and Windows-1256 (Excel Arabic CSV on Windows).
  /// Rejects legacy binary `.xls` and non-text files cleanly instead of producing garbled text.
  static String decodeArabicTextBytes(Uint8List bytes) {
    if (bytes.isEmpty) return '';
    if (_isLegacyOle2Xls(bytes)) {
      throw const FormatException(
        'ملف Excel القديم (.xls) غير مدعوم مباشرة — افتحه في Excel واحفظه بصيغة Excel حديث (.xlsx) أو CSV UTF-8.',
      );
    }
    if (_isPdfDocument(bytes)) {
      throw const FormatException(
        'لا يمكن استيراد ملفات PDF ككشف بيانات — استخدم ملف Excel (.xlsx) أو CSV.',
      );
    }

    // 1. UTF-8 with BOM
    if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: false);
    }

    // 2. UTF-16LE BOM (Microsoft Excel "Unicode Text")
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      final units = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        units.add(bytes[i] | (bytes[i + 1] << 8));
      }
      return String.fromCharCodes(units);
    }

    // 3. UTF-16BE BOM
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      final units = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        units.add((bytes[i] << 8) | bytes[i + 1]);
      }
      return String.fromCharCodes(units);
    }

    // 4. Reject unknown binary files (null bytes without UTF-16 BOM)
    var nullCount = 0;
    final sampleLen = bytes.length < 512 ? bytes.length : 512;
    for (var i = 0; i < sampleLen; i++) {
      if (bytes[i] == 0) nullCount++;
    }
    if (nullCount > 4) {
      throw const FormatException(
        'صيغة الملف غير مدعومة أو الملف تالف — يرجى استخدام ملف Excel (.xlsx) أو CSV نصي.',
      );
    }

    // 5. Try strict UTF-8 first
    try {
      var decoded = utf8.decode(bytes, allowMalformed: false);
      if (decoded.startsWith('\uFEFF')) decoded = decoded.substring(1);
      return decoded;
    } on FormatException {
      // 6. Fallback to exact Windows-1256 (Arabic ANSI saved by Excel on Windows!)
      final units = List<int>.filled(bytes.length, 0);
      for (var i = 0; i < bytes.length; i++) {
        final b = bytes[i];
        units[i] = b < 0x80 ? b : _cp1256Upper[b - 0x80];
      }
      return String.fromCharCodes(units);
    }
  }

  static List<List<String>> _parseCsvTableRows(Uint8List bytes) {
    final content = decodeArabicTextBytes(bytes);
    final lines = const LineSplitter()
        .convert(content)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) return const <List<String>>[];
    final first = lines.first;
    final delimiter = first.contains('\t')
        ? '\t'
        : (first.contains(';') && !first.contains(',') ? ';' : ',');
    return <List<String>>[for (final l in lines) _splitCsvLine(l, delimiter)];
  }

  /// Pure-Dart OOXML `.xlsx` worksheet reader (supports STORE & DEFLATE ZIP entries,
  /// `sharedStrings.xml`, `inlineStr`, numeric cells, and XML character entities).
  static List<List<String>> parseXlsxTableRows(Uint8List bytes) {
    final entries = _readZipEntries(bytes);
    if (entries.isEmpty) return const <List<String>>[];
    final lowerEntries = <String, Uint8List>{
      for (final e in entries.entries) e.key.toLowerCase(): e.value,
    };

    final sharedStrings = <String>[];
    final sstBytes = lowerEntries['xl/sharedstrings.xml'];
    if (sstBytes != null) {
      final sstXml = utf8.decode(sstBytes, allowMalformed: true);
      final siRx = RegExp(r'<si\b[^>]*>([\s\S]*?)</si>');
      final rPhRx = RegExp(r'<rPh\b[^>]*>[\s\S]*?</rPh>');
      final tRx = RegExp(r'<t\b[^>]*>([\s\S]*?)</t>');
      for (final si in siRx.allMatches(sstXml)) {
        final cleanedSi = (si.group(1) ?? '').replaceAll(rPhRx, '');
        final buf = StringBuffer();
        for (final t in tRx.allMatches(cleanedSi)) {
          buf.write(_xmlUnescape(t.group(1) ?? ''));
        }
        sharedStrings.add(buf.toString());
      }
    }

    Uint8List? sheetBytes = lowerEntries['xl/worksheets/sheet1.xml'];
    if (sheetBytes == null) {
      final sheetKeys = lowerEntries.keys
          .where((k) => k.startsWith('xl/worksheets/sheet') && k.endsWith('.xml'))
          .toList()
        ..sort();
      if (sheetKeys.isNotEmpty) {
        sheetBytes = lowerEntries[sheetKeys.first];
      }
    }
    if (sheetBytes == null) return const <List<String>>[];

    final xml = utf8.decode(sheetBytes, allowMalformed: true);
    final rowsOut = <List<String>>[];
    final rowRx = RegExp(r'<row\b[^>]*>([\s\S]*?)</row>');
    final cellRx = RegExp(r'<c\b([^>]*)>([\s\S]*?)</c>');
    final refRx = RegExp(r'r="([A-Z]+)\d+"');
    final typeRx = RegExp(r't="([^"]+)"');
    final vRx = RegExp(r'<v>([\s\S]*?)</v>');
    final tRx = RegExp(r'<t\b[^>]*>([\s\S]*?)</t>');

    for (final rm in rowRx.allMatches(xml)) {
      final rowContent = rm.group(1) ?? '';
      final cells = <int, String>{};
      var maxCol = -1;
      for (final cm in cellRx.allMatches(rowContent)) {
        final attrs = cm.group(1) ?? '';
        final inner = cm.group(2) ?? '';
        final refMatch = refRx.firstMatch(attrs);
        final colIdx = refMatch != null ? _colLettersToIndex(refMatch.group(1)!) : maxCol + 1;
        if (colIdx < 0 || colIdx > 255) continue; // Cap column index to prevent OOM from crafted cell refs
        if (colIdx > maxCol) maxCol = colIdx;

        final cType = typeRx.firstMatch(attrs)?.group(1) ?? '';
        String value = '';
        if (cType == 's') {
          final idx = int.tryParse(vRx.firstMatch(inner)?.group(1)?.trim() ?? '');
          if (idx != null && idx >= 0 && idx < sharedStrings.length) {
            value = sharedStrings[idx];
          }
        } else if (cType == 'inlineStr' || cType == 'str') {
          final buf = StringBuffer();
          for (final tm in tRx.allMatches(inner)) {
            buf.write(_xmlUnescape(tm.group(1) ?? ''));
          }
          value = buf.isNotEmpty ? buf.toString() : _xmlUnescape(vRx.firstMatch(inner)?.group(1) ?? '');
        } else {
          value = _xmlUnescape(vRx.firstMatch(inner)?.group(1) ?? '');
        }
        cells[colIdx] = value;
      }
      if (maxCol >= 0) {
        rowsOut.add(List<String>.generate(maxCol + 1, (c) => cells[c] ?? ''));
      }
    }
    return rowsOut;
  }

  static int _colLettersToIndex(String letters) {
    var result = 0;
    for (var i = 0; i < letters.length; i++) {
      result = result * 26 + (letters.codeUnitAt(i) - 64);
    }
    return result - 1;
  }

  static String _xmlUnescape(String s) {
    if (!s.contains('&')) return s;
    var out = s.replaceAllMapped(RegExp(r'&#x([0-9A-Fa-f]+);'), (m) {
      final code = int.tryParse(m.group(1)!, radix: 16);
      return code != null ? String.fromCharCode(code) : m.group(0)!;
    });
    out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1)!);
      return code != null ? String.fromCharCode(code) : m.group(0)!;
    });
    return out
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&amp;', '&');
  }

  /// Pure-Dart ZIP reader using Central Directory (handles Excel data-descriptor entries cleanly!).
  static Map<String, Uint8List> _readZipEntries(Uint8List bytes) {
    final bd = ByteData.sublistView(bytes);
    final entries = <String, Uint8List>{};
    // Locate End of Central Directory (0x06054b50) scanning backwards
    var eocdOffset = -1;
    final minSearch = bytes.length > 65557 ? bytes.length - 65557 : 0;
    for (var i = bytes.length - 22; i >= minSearch; i--) {
      if (bd.getUint32(i, Endian.little) == 0x06054B50) {
        eocdOffset = i;
        break;
      }
    }
    if (eocdOffset < 0) return entries;

    final totalEntries = bd.getUint16(eocdOffset + 10, Endian.little);
    var cdPos = bd.getUint32(eocdOffset + 16, Endian.little);
    const maxZipEntries = 100;
    const maxTotalUncompressedBytes = 20 * 1024 * 1024; // 20 MB ZIP-bomb cap
    var totalUncompressed = 0;

    for (var i = 0; i < totalEntries && i < maxZipEntries && cdPos + 46 <= bytes.length; i++) {
      if (bd.getUint32(cdPos, Endian.little) != 0x02014B50) break;
      final method = bd.getUint16(cdPos + 10, Endian.little);
      final compSize = bd.getUint32(cdPos + 20, Endian.little);
      final uncompSize = bd.getUint32(cdPos + 24, Endian.little);
      final nameLen = bd.getUint16(cdPos + 28, Endian.little);
      final extraLen = bd.getUint16(cdPos + 30, Endian.little);
      final commentLen = bd.getUint16(cdPos + 32, Endian.little);
      final localHeaderOffset = bd.getUint32(cdPos + 42, Endian.little);

      final name = utf8.decode(bytes.sublist(cdPos + 46, cdPos + 46 + nameLen), allowMalformed: true);
      cdPos += 46 + nameLen + extraLen + commentLen;

      if (uncompSize > maxTotalUncompressedBytes ||
          totalUncompressed + uncompSize > maxTotalUncompressedBytes) {
        continue;
      }
      if (localHeaderOffset + 30 > bytes.length) continue;
      final lNameLen = bd.getUint16(localHeaderOffset + 26, Endian.little);
      final lExtraLen = bd.getUint16(localHeaderOffset + 28, Endian.little);
      final dataStart = localHeaderOffset + 30 + lNameLen + lExtraLen;
      if (dataStart + compSize > bytes.length) continue;

      final rawSlice = bytes.sublist(dataStart, dataStart + compSize);
      if (method == 0) {
        if (totalUncompressed + rawSlice.length > maxTotalUncompressedBytes) continue;
        totalUncompressed += rawSlice.length;
        entries[name] = rawSlice;
      } else if (method == 8) {
        try {
          final inflated = Uint8List.fromList(ZLibDecoder(raw: true).convert(rawSlice));
          if (totalUncompressed + inflated.length > maxTotalUncompressedBytes) continue;
          totalUncompressed += inflated.length;
          entries[name] = inflated;
        } catch (_) {}
      }
    }
    return entries;
  }

  /// Parses a CSV/TSV roster file (UTF-8, UTF-16LE/BE, or Windows-1256 Arabic ANSI; comma, semicolon, or tab delimited).
  static List<ImportedStudentRow> parseStudentsCsv(Uint8List bytes) {
    return _parseStudentTableRows(_parseCsvTableRows(bytes));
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

  static Uint8List _utf8(String s) => Uint8List.fromList(utf8.encode(s));

  static String _xmlEscape(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static String _colLetters(int zeroBasedCol) {
    var n = zeroBasedCol + 1;
    final sb = StringBuffer();
    while (n > 0) {
      final rem = (n - 1) % 26;
      sb.writeCharCode(65 + rem);
      n = (n - 1) ~/ 26;
    }
    return sb.toString().split('').reversed.join();
  }

  static String _sanitizeFormulaCell(String raw) {
    if (raw.isEmpty) return raw;
    final first = raw[0];
    if (first == '=' || first == '+' || first == '-' || first == '@' || first == '\t' || first == '\r') {
      return "'$raw";
    }
    return raw;
  }

  static String _buildWorksheetXml(List<List<Object?>> rows) {
    final sb = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..write(
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<sheetViews><sheetView workbookViewId="0" rightToLeft="1"/></sheetViews>'
        '<sheetData>',
      );

    for (var rIdx = 0; rIdx < rows.length; rIdx++) {
      final rowNum = rIdx + 1;
      final isHeader = rIdx == 0;
      sb.write('<row r="$rowNum">');
      final row = rows[rIdx];
      for (var cIdx = 0; cIdx < row.length; cIdx++) {
        final ref = '${_colLetters(cIdx)}$rowNum';
        final val = row[cIdx];
        final styleAttr = isHeader ? ' s="1"' : '';
        if (val is num) {
          sb.write('<c r="$ref"$styleAttr><v>$val</v></c>');
        } else {
          final rawStr = (val ?? '').toString();
          final safeStr = isHeader ? rawStr : _sanitizeFormulaCell(rawStr);
          final text = _xmlEscape(safeStr);
          sb.write('<c r="$ref" t="inlineStr"$styleAttr><is><t>$text</t></is></c>');
        }
      }
      sb.write('</row>');
    }

    sb.write('</sheetData></worksheet>');
    return sb.toString();
  }

  static const String _contentTypesXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/>'
      '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
      '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
      '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
      '<Override PartName="/xl/worksheets/sheet2.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
      '</Types>';

  static const String _rootRelsXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
      '</Relationships>';

  static const String _workbookXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
      '<sheets>'
      '<sheet name="كشف الدرجات" sheetId="1" r:id="rId1"/>'
      '<sheet name="تحليل الأسئلة" sheetId="2" r:id="rId2"/>'
      '</sheets>'
      '</workbook>';

  static const String _workbookRelsXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
      '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet2.xml"/>'
      '<Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
      '</Relationships>';

  static const String _stylesXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
      '<fonts count="2">'
      '<font><sz val="11"/><name val="Calibri"/></font>'
      '<font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font>'
      '</fonts>'
      '<fills count="3">'
      '<fill><patternFill patternType="none"/></fill>'
      '<fill><patternFill patternType="gray125"/></fill>'
      '<fill><patternFill patternType="solid"><fgColor rgb="FF1B365D"/></patternFill></fill>'
      '</fills>'
      '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
      '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
      '<cellXfs count="2">'
      '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
      '<xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/>'
      '</cellXfs>'
      '</styleSheet>';

  /// Pure-Dart PKZIP 2.0 writer (STORE method with exact IEEE CRC-32) producing standard `.xlsx` archives.
  static Uint8List _buildStoredZip(Map<String, Uint8List> entries) {
    final out = BytesBuilder(copy: false);
    final centralDir = BytesBuilder(copy: false);
    var offset = 0;

    for (final entry in entries.entries) {
      final nameBytes = utf8.encode(entry.key);
      final data = entry.value;
      final crc = _crc32(data);
      final size = data.length;

      // Local File Header (30 bytes + filename)
      final localHeader = ByteData(30)
        ..setUint32(0, 0x04034B50, Endian.little)
        ..setUint16(4, 20, Endian.little) // version needed: 2.0
        ..setUint16(6, 0x0800, Endian.little) // UTF-8 filename flag
        ..setUint16(8, 0, Endian.little) // compression: STORE
        ..setUint16(10, 0, Endian.little) // mod time
        ..setUint16(12, 0, Endian.little) // mod date
        ..setUint32(14, crc, Endian.little)
        ..setUint32(18, size, Endian.little)
        ..setUint32(22, size, Endian.little)
        ..setUint16(26, nameBytes.length, Endian.little)
        ..setUint16(28, 0, Endian.little);

      out
        ..add(localHeader.buffer.asUint8List())
        ..add(nameBytes)
        ..add(data);

      // Central Directory File Header (46 bytes + filename)
      final cdHeader = ByteData(46)
        ..setUint32(0, 0x02014B50, Endian.little)
        ..setUint16(4, 20, Endian.little)
        ..setUint16(6, 20, Endian.little)
        ..setUint16(8, 0x0800, Endian.little)
        ..setUint16(10, 0, Endian.little)
        ..setUint16(12, 0, Endian.little)
        ..setUint16(14, 0, Endian.little)
        ..setUint32(16, crc, Endian.little)
        ..setUint32(20, size, Endian.little)
        ..setUint32(24, size, Endian.little)
        ..setUint16(28, nameBytes.length, Endian.little)
        ..setUint16(30, 0, Endian.little)
        ..setUint16(32, 0, Endian.little)
        ..setUint16(34, 0, Endian.little)
        ..setUint16(36, 0, Endian.little)
        ..setUint32(38, 0, Endian.little)
        ..setUint32(42, offset, Endian.little);

      centralDir
        ..add(cdHeader.buffer.asUint8List())
        ..add(nameBytes);

      offset += 30 + nameBytes.length + size;
    }

    final cdBytes = centralDir.takeBytes();
    final eocd = ByteData(22)
      ..setUint32(0, 0x06054B50, Endian.little)
      ..setUint16(4, 0, Endian.little)
      ..setUint16(6, 0, Endian.little)
      ..setUint16(8, entries.length, Endian.little)
      ..setUint16(10, entries.length, Endian.little)
      ..setUint32(12, cdBytes.length, Endian.little)
      ..setUint32(16, offset, Endian.little)
      ..setUint16(20, 0, Endian.little);

    out
      ..add(cdBytes)
      ..add(eocd.buffer.asUint8List());
    return out.takeBytes();
  }

  static int _crc32(Uint8List bytes) {
    var crc = 0xFFFFFFFF;
    for (final b in bytes) {
      crc ^= b;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
      }
    }
    return (~crc) & 0xFFFFFFFF;
  }
}
