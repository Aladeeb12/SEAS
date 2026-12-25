import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:excel_community/excel_community.dart';

import '../../domain/entities/exam_analytics.dart';

/// Parsed student row extracted from an imported UTF-8 CSV roster file.
class ImportedStudentRow {
  final int sourceRow;
  final String academicNumber;
  final String fullName;
  final String? seatingNumber;
  final String? classSection;
  final String? guardianPhone;
  final String? validationError;

  const ImportedStudentRow({
    this.sourceRow = 0,
    required this.academicNumber,
    required this.fullName,
    this.seatingNumber,
    this.classSection,
    this.guardianPhone,
    this.validationError,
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

  /// Creates a native XLSX student-roster template for Windows and Android.
  static Uint8List buildStudentImportXlsxTemplate() {
    final workbook = Excel.createExcel();
    workbook.rename('Sheet1', 'الطلاب');
    final sheet = workbook['الطلاب'];
    const headers = <String>[
      'الرقم_الأكاديمي',
      'اسم_الطالب',
      'رقم_الجلوس',
      'الصف_الشعبة',
      'جوال_ولي_الأمر',
    ];
    const example = <String>[
      '240918',
      'أحمد محمد العتيبي',
      '918',
      'الثالث الثانوي - أ',
      '0500000001',
    ];
    for (var col = 0; col < headers.length; col++) {
      sheet.updateCell(
        CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 0),
        TextCellValue(headers[col]),
      );
      sheet.updateCell(
        CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 1),
        TextCellValue(example[col]),
      );
      sheet.setColumnWidth(col, col == 1 || col == 3 ? 28 : 20);
    }
    sheet.setDefaultRowHeight(22);
    final bytes = workbook.save();
    if (bytes == null || bytes.isEmpty) {
      throw StateError('تعذر إنشاء نموذج Excel للطلاب.');
    }
    return Uint8List.fromList(bytes);
  }

  /// Reads XLSX/XLS workbooks without blocking the UI and maps Arabic/English headers.
  static Future<List<ImportedStudentRow>> parseStudentsSpreadsheet(Uint8List bytes) {
    // Decode and map rows inside a worker isolate; only plain parsed values
    // return to the UI isolate.
    return Isolate.run(() => _parseStudentsSpreadsheetSync(bytes));
  }

  static List<ImportedStudentRow> _parseStudentsSpreadsheetSync(Uint8List bytes) {
    final workbook = Excel.decodeBytes(bytes);
    if (workbook.tables.isEmpty) return const <ImportedStudentRow>[];

    final sheetName = workbook.tables.keys.first;
    final rows = workbook[sheetName].rows;
    if (rows.isEmpty) return const <ImportedStudentRow>[];

    String cellText(List<dynamic> row, int index) {
      if (index < 0 || index >= row.length) return '';
      final cell = row[index];
      return cell?.displayText.toString().trim() ?? '';
    }

    const normalizeHeader = _normalizeImportHeader;

    final headers = <String>[];
    for (final cell in rows.first) {
      headers.add(normalizeHeader(cell?.displayText.toString() ?? ''));
    }
    const recognizedHeaders = <String>{
      'الرقمالاكاديمي', 'رقمالطالب', 'academicnumber', 'academicid', 'studentid',
      'اسمالطالب', 'الاسم', 'fullname', 'studentname', 'name',
    };
    final hasHeader = headers.any(recognizedHeaders.contains);
    int column(List<String> aliases, int fallback) {
      final index = headers.indexWhere(aliases.contains);
      return index >= 0 ? index : fallback;
    }

    final academicCol = column(
      const ['الرقمالاكاديمي', 'رقمالطالب', 'academicnumber', 'academicid', 'studentid'],
      0,
    );
    final nameCol = column(
      const ['اسمالطالب', 'الاسم', 'الاسمكاملا', 'fullname', 'studentname', 'name'],
      1,
    );
    final seatCol = column(const ['رقمالجلوس', 'seatingnumber', 'seatnumber', 'seatno'], 2);
    final classCol = column(const ['الصفالشعبه', 'الفصلالشعبه', 'classsection', 'class', 'section'], 3);
    final guardianCol = column(
      const ['جوالوليالامر', 'هاتفوليالامر', 'رقمولياالامر', 'guardianphone', 'parentphone'],
      4,
    );

    final output = <ImportedStudentRow>[];
    for (var index = hasHeader ? 1 : 0; index < rows.length; index++) {
      final row = rows[index];
      final code = cellText(row, academicCol);
      final name = cellText(row, nameCol);
      final seat = cellText(row, seatCol);
      final section = cellText(row, classCol);
      final phone = cellText(row, guardianCol);
      if ([code, name, seat, section, phone].every((value) => value.isEmpty)) continue;

      final errors = <String>[];
      if (code.isEmpty) errors.add('الرقم الأكاديمي مفقود');
      if (name.isEmpty) errors.add('اسم الطالب مفقود');
      output.add(ImportedStudentRow(
        sourceRow: index + 1,
        academicNumber: code,
        fullName: name,
        seatingNumber: seat.isEmpty ? null : seat,
        classSection: section.isEmpty ? null : section,
        guardianPhone: phone.isEmpty ? null : phone,
        validationError: errors.isEmpty ? null : errors.join('، '),
      ));
    }
    return output;
  }

  /// Generates a ready-to-fill Arabic UTF-8 BOM CSV template for bulk student import.
  static Uint8List buildStudentImportCsvTemplate() {
    const csv = 'الرقم_الاكاديمي,اسم_الطالب,الصف_الشعبة,جوال_ولي_الامر\r\n'
        '240918,أحمد محمد العتيبي,الثالث الثانوي - أ,0500000001\r\n'
        '240919,سالم عبدالله الحربي,الثالث الثانوي - أ,0500000002\r\n';
    return Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(csv)]);
  }

  /// Parses a UTF-8 CSV roster file (with or without BOM, comma or semicolon delimited).
  static List<ImportedStudentRow> parseStudentsCsv(Uint8List bytes) {
    var content = utf8.decode(bytes, allowMalformed: true);
    if (content.startsWith('\uFEFF')) {
      content = content.substring(1);
    }

    final lines = const LineSplitter().convert(content);
    final firstDataLine = lines.indexWhere((line) => line.trim().isNotEmpty);
    if (firstDataLine < 0) return const <ImportedStudentRow>[];

    final firstCells = _splitCsvLine(
      lines[firstDataLine],
      lines[firstDataLine].contains(';') && !lines[firstDataLine].contains(',') ? ';' : ',',
    );
    final firstCode = firstCells.isNotEmpty ? _normalizeImportHeader(firstCells.first) : '';
    final hasHeader = firstCode.contains('الرقمالاكاديمي') ||
        firstCode.contains('رقمالطالب') ||
        firstCode.contains('academicnumber') ||
        firstCode == 'studentid' ||
        firstCode == 'id';
    final delimiter = lines[firstDataLine].contains(';') && !lines[firstDataLine].contains(',') ? ';' : ',';
    final result = <ImportedStudentRow>[];

    for (var i = 0; i < lines.length; i++) {
      if (lines[i].trim().isEmpty || (hasHeader && i == firstDataLine)) continue;
      final cols = _splitCsvLine(lines[i], delimiter);
      final code = cols.isNotEmpty ? cols[0].trim() : '';
      final name = cols.length > 1 ? cols[1].trim() : '';
      final hasSeatColumn = cols.length >= 5;
      final seat = hasSeatColumn && cols[2].trim().isNotEmpty ? cols[2].trim() : null;
      final classValue = hasSeatColumn ? (cols.length > 3 ? cols[3].trim() : '') : (cols.length > 2 ? cols[2].trim() : '');
      final guardianValue = hasSeatColumn ? (cols.length > 4 ? cols[4].trim() : '') : (cols.length > 3 ? cols[3].trim() : '');
      final errors = <String>[];
      if (code.isEmpty) errors.add('الرقم الأكاديمي مفقود');
      if (name.isEmpty) errors.add('اسم الطالب مفقود');

      result.add(ImportedStudentRow(
        sourceRow: i + 1,
        academicNumber: code,
        fullName: name,
        seatingNumber: seat,
        classSection: classValue.isEmpty ? null : classValue,
        guardianPhone: guardianValue.isEmpty ? null : guardianValue,
        validationError: errors.isEmpty ? null : errors.join('، '),
      ));
    }
    return result;
  }

  static String _normalizeImportHeader(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[\s_\-:/().]+'), '')
      .replaceAll('أ', 'ا')
      .replaceAll('إ', 'ا')
      .replaceAll('آ', 'ا')
      .replaceAll('ة', 'ه');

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
          final text = _xmlEscape((val ?? '').toString());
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
