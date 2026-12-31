import 'dart:isolate';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../sheet_generator/data/services/offline_pdf_sheet_generator.dart';

const PdfColor _navy = PdfColor.fromInt(0xFF1B365D);
const PdfColor _teal = PdfColor.fromInt(0xFF0D9488);
const PdfColor _gold = PdfColor.fromInt(0xFFB45309);
const PdfColor _lightBg = PdfColor.fromInt(0xFFF8FAFC);
const PdfColor _border = PdfColor.fromInt(0xFFCBD5E1);
const PdfColor _textDark = PdfColor.fromInt(0xFF0F172A);
const PdfColor _danger = PdfColor.fromInt(0xFFDC2626);
const PdfColor _success = PdfColor.fromInt(0xFF15803D);

/// Single subject line inside a Student Report Card (`كشف درجات الطالب`).
class ReportCardSubjectLine {
  final String subjectName;
  final double homeworkScore;
  final double homeworkMax;
  final double courseworkScore;
  final double courseworkMax;
  final double examScore;
  final double examMax;
  final double totalScore;
  final double maxTotalScore;
  final double passPercentage;

  const ReportCardSubjectLine({
    required this.subjectName,
    required this.homeworkScore,
    required this.homeworkMax,
    required this.courseworkScore,
    required this.courseworkMax,
    required this.examScore,
    required this.examMax,
    required this.totalScore,
    required this.maxTotalScore,
    this.passPercentage = 50.0,
  });

  double get percentage =>
      maxTotalScore <= 0 ? 0.0 : double.parse(((totalScore / maxTotalScore) * 100.0).toStringAsFixed(1));

  bool get isPassed => percentage >= passPercentage;

  String get gradeLabelAr {
    final p = percentage;
    if (p >= 90) return 'ممتاز';
    if (p >= 80) return 'جيد جداً';
    if (p >= 70) return 'جيد';
    if (p >= passPercentage) return 'مقبول';
    return 'ضعيف';
  }
}

/// Complete Student Report Card payload (`شهادة / كشف درجات طالب`).
class StudentReportCardPayload {
  final String studentName;
  final String academicNumber;
  final String className;
  final List<ReportCardSubjectLine> subjects;

  const StudentReportCardPayload({
    required this.studentName,
    required this.academicNumber,
    required this.className,
    required this.subjects,
  });

  double get grandTotal => subjects.fold<double>(0.0, (s, e) => s + e.totalScore);
  double get grandMax => subjects.fold<double>(0.0, (s, e) => s + e.maxTotalScore);
  double get overallPercentage =>
      grandMax <= 0 ? 0.0 : double.parse(((grandTotal / grandMax) * 100.0).toStringAsFixed(1));
  bool get passedAll => subjects.isNotEmpty && subjects.every((s) => s.isPassed);

  String get overallGradeAr {
    final p = overallPercentage;
    if (p >= 90) return 'ممتاز';
    if (p >= 80) return 'جيد جداً';
    if (p >= 70) return 'جيد';
    if (p >= 50) return 'مقبول';
    return 'راسب';
  }
}

/// Class summary row for the Academic Year & Classes Report (`تقرير الأعوام والفصول`).
class YearClassSummaryRow {
  final String className;
  final String stageName;
  final int studentCount;
  final int subjectCount;
  final double attendancePercent;
  final double averageScorePercent;
  final double passRatePercent;

  const YearClassSummaryRow({
    required this.className,
    required this.stageName,
    required this.studentCount,
    required this.subjectCount,
    required this.attendancePercent,
    required this.averageScorePercent,
    required this.passRatePercent,
  });
}

/// Student row for Class Roster PDF (`كشف قوائم الطلاب`).
class RosterStudentPdfRow {
  final String academicNumber;
  final String seatingNumber;
  final String fullName;
  final String classSection;
  final String guardianPhone;
  final String statusLabel;

  const RosterStudentPdfRow({
    required this.academicNumber,
    required this.seatingNumber,
    required this.fullName,
    required this.classSection,
    required this.guardianPhone,
    required this.statusLabel,
  });
}

/// Tuition account row for Tuition Fees Report PDF (`تقرير وكشف الرسوم الدراسية`).
class TuitionFeePdfRow {
  final String academicNumber;
  final String studentName;
  final String className;
  final double totalCharged;
  final double totalDiscounts;
  final double totalPaid;
  final double balanceDue;
  final String currencyCode;
  final String statusLabel;

  const TuitionFeePdfRow({
    required this.academicNumber,
    required this.studentName,
    required this.className,
    required this.totalCharged,
    required this.totalDiscounts,
    required this.totalPaid,
    required this.balanceDue,
    required this.currencyCode,
    required this.statusLabel,
  });
}

/// 100% Offline Arabic RTL PDF Exporter for:
/// 1. Student Report Cards (`شهادات وكشوف درجات الطلاب`)
/// 2. Academic Years & Classes Reports (`تقارير الأعوام والفصول`)
/// 3. Printable Student Rosters (`كشوفات قوائم الطلاب`)
/// 4. Tuition Fee Statements & Collection Reports (`تقارير وكشوفات الرسوم الدراسية`)
class OfflineSchoolReportsPdfExporter {
  final Future<EmbeddedArabicFonts> Function() _fontLoader;
  EmbeddedArabicFonts? _cachedFonts;

  OfflineSchoolReportsPdfExporter({
    Future<EmbeddedArabicFonts> Function()? fontLoader,
  }) : _fontLoader = fontLoader ?? EmbeddedArabicFonts.loadFromAssets;

  Future<EmbeddedArabicFonts> _fonts() async => _cachedFonts ??= await _fontLoader();

  Future<Uint8List> exportStudentReportCardsPdf({
    required String institutionName,
    Uint8List? institutionLogoBytes,
    required String academicYearName,
    required String termLabel,
    required String homeworkColumnLabel,
    required String courseworkColumnLabel,
    required String examColumnLabel,
    required List<StudentReportCardPayload> cards,
  }) async {
    final f = await _fonts();
    final reg = f.regularTtf;
    final bold = f.boldTtf;
    return Isolate.run(
      () => _buildReportCardsIsolate(
        institutionName: institutionName,
        logoBytes: institutionLogoBytes,
        yearName: academicYearName,
        termLabel: termLabel,
        hwLabel: homeworkColumnLabel,
        cwLabel: courseworkColumnLabel,
        exLabel: examColumnLabel,
        cards: cards,
        regularTtf: reg,
        boldTtf: bold,
      ),
    );
  }

  Future<Uint8List> exportAcademicYearAndClassesPdf({
    required String institutionName,
    Uint8List? institutionLogoBytes,
    required String academicYearName,
    required String termLabel,
    required int totalStudents,
    required int totalTeachers,
    required int totalClasses,
    required double overallAttendancePercent,
    required double overallPassRatePercent,
    required List<YearClassSummaryRow> classRows,
  }) async {
    final f = await _fonts();
    final reg = f.regularTtf;
    final bold = f.boldTtf;
    return Isolate.run(
      () => _buildYearAndClassesIsolate(
        institutionName: institutionName,
        logoBytes: institutionLogoBytes,
        yearName: academicYearName,
        termLabel: termLabel,
        totalStudents: totalStudents,
        totalTeachers: totalTeachers,
        totalClasses: totalClasses,
        overallAttendancePercent: overallAttendancePercent,
        overallPassRatePercent: overallPassRatePercent,
        classRows: classRows,
        regularTtf: reg,
        boldTtf: bold,
      ),
    );
  }

  Future<Uint8List> exportClassRosterPdf({
    required String institutionName,
    Uint8List? institutionLogoBytes,
    required String academicYearName,
    required String classTitle,
    required List<RosterStudentPdfRow> students,
  }) async {
    final f = await _fonts();
    final reg = f.regularTtf;
    final bold = f.boldTtf;
    return Isolate.run(
      () => _buildClassRosterIsolate(
        institutionName: institutionName,
        logoBytes: institutionLogoBytes,
        yearName: academicYearName,
        classTitle: classTitle,
        students: students,
        regularTtf: reg,
        boldTtf: bold,
      ),
    );
  }

  Future<Uint8List> exportTuitionFeesReportPdf({
    required String institutionName,
    Uint8List? institutionLogoBytes,
    required String academicYearName,
    required String filterLabel,
    required List<TuitionFeePdfRow> rows,
  }) async {
    final f = await _fonts();
    final reg = f.regularTtf;
    final bold = f.boldTtf;
    return Isolate.run(
      () => _buildTuitionReportIsolate(
        institutionName: institutionName,
        logoBytes: institutionLogoBytes,
        yearName: academicYearName,
        filterLabel: filterLabel,
        rows: rows,
        regularTtf: reg,
        boldTtf: bold,
      ),
    );
  }
}

String _fmtNum(double v) =>
    (v - v.roundToDouble()).abs() < 0.01 ? v.round().toString() : v.toStringAsFixed(1);

pw.Widget _buildSchoolBanner({
  required String institutionName,
  required Uint8List? logoBytes,
  required String reportTitle,
  required String subtitle,
  required pw.Font regularFont,
  required pw.Font boldFont,
}) {
  return pw.Container(
    width: double.infinity,
    padding: const pw.EdgeInsets.all(14),
    decoration: pw.BoxDecoration(
      color: _navy,
      borderRadius: pw.BorderRadius.circular(8),
    ),
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.center,
      children: [
        if (logoBytes != null && logoBytes.isNotEmpty) ...[
          pw.Container(
            width: 46,
            height: 46,
            padding: const pw.EdgeInsets.all(3),
            decoration: pw.BoxDecoration(
              color: PdfColors.white,
              borderRadius: pw.BorderRadius.circular(6),
            ),
            child: pw.Image(pw.MemoryImage(logoBytes), fit: pw.BoxFit.contain),
          ),
          pw.SizedBox(width: 12),
        ],
        pw.Expanded(
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                institutionName,
                textDirection: pw.TextDirection.rtl,
                style: pw.TextStyle(font: boldFont, fontSize: 15, color: PdfColors.white),
              ),
              pw.SizedBox(height: 3),
              pw.Text(
                reportTitle,
                textDirection: pw.TextDirection.rtl,
                style: pw.TextStyle(font: boldFont, fontSize: 11.5, color: const PdfColor.fromInt(0xFF99F6E4)),
              ),
              pw.SizedBox(height: 2),
              pw.Text(
                subtitle,
                textDirection: pw.TextDirection.rtl,
                style: pw.TextStyle(font: regularFont, fontSize: 9.5, color: PdfColors.white),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

pw.Widget _hdr(String text, pw.Font bold) {
  return pw.Padding(
    padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 6),
    child: pw.Center(
      child: pw.Text(
        text,
        textDirection: pw.TextDirection.rtl,
        textAlign: pw.TextAlign.center,
        style: pw.TextStyle(font: bold, fontSize: 8.8, color: PdfColors.white),
      ),
    ),
  );
}

pw.Widget _cell(String text, pw.Font font, {PdfColor color = _textDark}) {
  return pw.Padding(
    padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
    child: pw.Center(
      child: pw.Text(
        text,
        textDirection: pw.TextDirection.rtl,
        textAlign: pw.TextAlign.center,
        style: pw.TextStyle(font: font, fontSize: 8.6, color: color),
      ),
    ),
  );
}

pw.Widget _kpiBox(String label, String value, pw.Font bold, pw.Font regular) {
  return pw.Expanded(
    child: pw.Container(
      margin: const pw.EdgeInsets.symmetric(horizontal: 3),
      padding: const pw.EdgeInsets.all(8),
      decoration: pw.BoxDecoration(
        color: _lightBg,
        borderRadius: pw.BorderRadius.circular(6),
        border: pw.Border.all(color: _border),
      ),
      child: pw.Column(
        children: [
          pw.Text(
            value,
            textDirection: pw.TextDirection.rtl,
            style: pw.TextStyle(font: bold, fontSize: 11.5, color: _navy),
          ),
          pw.SizedBox(height: 2),
          pw.Text(
            label,
            textDirection: pw.TextDirection.rtl,
            style: pw.TextStyle(font: regular, fontSize: 8.3, color: _textDark),
          ),
        ],
      ),
    ),
  );
}

Future<Uint8List> _buildReportCardsIsolate({
  required String institutionName,
  required Uint8List? logoBytes,
  required String yearName,
  required String termLabel,
  required String hwLabel,
  required String cwLabel,
  required String exLabel,
  required List<StudentReportCardPayload> cards,
  required Uint8List regularTtf,
  required Uint8List boldTtf,
}) async {
  final regularFont = pw.Font.ttf(ByteData.sublistView(regularTtf));
  final boldFont = pw.Font.ttf(ByteData.sublistView(boldTtf));
  final theme = pw.ThemeData.withFont(base: regularFont, bold: boldFont);
  final doc = pw.Document(title: 'كشوف درجات الطلاب - $institutionName', author: 'SEAS OMR');

  for (final card in cards) {
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        theme: theme,
        textDirection: pw.TextDirection.rtl,
        build: (_) => [
          _buildSchoolBanner(
            institutionName: institutionName,
            logoBytes: logoBytes,
            reportTitle: 'شهادة وكشف درجات الطالب الرسمي',
            subtitle: 'العام الدراسي: $yearName  •  الفترة: $termLabel',
            regularFont: regularFont,
            boldFont: boldFont,
          ),
          pw.SizedBox(height: 12),
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              color: _lightBg,
              borderRadius: pw.BorderRadius.circular(8),
              border: pw.Border.all(color: _border),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Expanded(
                  flex: 4,
                  child: pw.Text(
                    'اسم الطالب: ${card.studentName}',
                    textDirection: pw.TextDirection.rtl,
                    style: pw.TextStyle(font: boldFont, fontSize: 11, color: _navy),
                  ),
                ),
                pw.Expanded(
                  flex: 3,
                  child: pw.Text(
                    'الصف: ${card.className}',
                    textDirection: pw.TextDirection.rtl,
                    style: pw.TextStyle(font: boldFont, fontSize: 10.5, color: _textDark),
                  ),
                ),
                pw.Expanded(
                  flex: 3,
                  child: pw.Text(
                    'الرقم الأكاديمي: ${card.academicNumber}',
                    textDirection: pw.TextDirection.rtl,
                    style: pw.TextStyle(font: regularFont, fontSize: 10, color: _textDark),
                  ),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 12),
          // Note: In `pdf` RTL tables, children order in TableRow renders Left-to-Right visually unless reversed,
          // matching `offline_pdf_gradebook_worker.dart` where rightmost column is placed last!
          pw.Table(
            border: pw.TableBorder.all(color: _border, width: 0.7),
            columnWidths: const <int, pw.TableColumnWidth>{
              0: pw.FlexColumnWidth(1.3), // التقدير
              1: pw.FlexColumnWidth(1.2), // النسبة
              2: pw.FlexColumnWidth(1.4), // المجموع
              3: pw.FlexColumnWidth(1.5), // اختبار
              4: pw.FlexColumnWidth(1.6), // أعمال
              5: pw.FlexColumnWidth(1.5), // واجبات
              6: pw.FlexColumnWidth(2.6), // المادة (Rightmost in Arabic RTL)
            },
            children: [
              pw.TableRow(
                decoration: const pw.BoxDecoration(color: _navy),
                children: [
                  _hdr('التقدير', boldFont),
                  _hdr('النسبة %', boldFont),
                  _hdr('المجموع', boldFont),
                  _hdr(exLabel, boldFont),
                  _hdr(cwLabel, boldFont),
                  _hdr(hwLabel, boldFont),
                  _hdr('المادة الدراسية', boldFont),
                ],
              ),
              for (var i = 0; i < card.subjects.length; i++)
                pw.TableRow(
                  decoration: pw.BoxDecoration(color: i.isOdd ? _lightBg : PdfColors.white),
                  children: [
                    _cell(
                      card.subjects[i].gradeLabelAr,
                      boldFont,
                      color: card.subjects[i].isPassed ? _success : _danger,
                    ),
                    _cell('${card.subjects[i].percentage}%', regularFont),
                    _cell(
                      '${_fmtNum(card.subjects[i].totalScore)} / ${_fmtNum(card.subjects[i].maxTotalScore)}',
                      boldFont,
                    ),
                    _cell(
                      '${_fmtNum(card.subjects[i].examScore)} / ${_fmtNum(card.subjects[i].examMax)}',
                      regularFont,
                    ),
                    _cell(
                      '${_fmtNum(card.subjects[i].courseworkScore)} / ${_fmtNum(card.subjects[i].courseworkMax)}',
                      regularFont,
                    ),
                    _cell(
                      '${_fmtNum(card.subjects[i].homeworkScore)} / ${_fmtNum(card.subjects[i].homeworkMax)}',
                      regularFont,
                    ),
                    _cell(card.subjects[i].subjectName, boldFont),
                  ],
                ),
            ],
          ),
          pw.SizedBox(height: 14),
          pw.Row(
            children: [
              _kpiBox(
                'النتيجة النهائية',
                card.passedAll ? 'ناجح' : 'بحاجة متابعة',
                boldFont,
                regularFont,
              ),
              _kpiBox('التقدير العام', card.overallGradeAr, boldFont, regularFont),
              _kpiBox('المعدل العام', '${card.overallPercentage}%', boldFont, regularFont),
              _kpiBox(
                'المجموع الكلي',
                '${_fmtNum(card.grandTotal)} / ${_fmtNum(card.grandMax)}',
                boldFont,
                regularFont,
              ),
            ],
          ),
          pw.SizedBox(height: 28),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
            children: [
              pw.Text('توقيع مدير المدرسة والختم الرسمي', style: pw.TextStyle(font: boldFont, fontSize: 9.5)),
              pw.Text('شؤون الاختبارات والكنترول', style: pw.TextStyle(font: boldFont, fontSize: 9.5)),
              pw.Text('مربي / رائد الفصل', style: pw.TextStyle(font: boldFont, fontSize: 9.5)),
            ],
          ),
        ],
      ),
    );
  }
  return doc.save();
}

Future<Uint8List> _buildYearAndClassesIsolate({
  required String institutionName,
  required Uint8List? logoBytes,
  required String yearName,
  required String termLabel,
  required int totalStudents,
  required int totalTeachers,
  required int totalClasses,
  required double overallAttendancePercent,
  required double overallPassRatePercent,
  required List<YearClassSummaryRow> classRows,
  required Uint8List regularTtf,
  required Uint8List boldTtf,
}) async {
  final regularFont = pw.Font.ttf(ByteData.sublistView(regularTtf));
  final boldFont = pw.Font.ttf(ByteData.sublistView(boldTtf));
  final theme = pw.ThemeData.withFont(base: regularFont, bold: boldFont);
  final doc = pw.Document(title: 'تقرير العام والفصول - $yearName', author: 'SEAS OMR');

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(24),
      theme: theme,
      textDirection: pw.TextDirection.rtl,
      build: (_) => [
        _buildSchoolBanner(
          institutionName: institutionName,
          logoBytes: logoBytes,
          reportTitle: 'التقرير الإحصائي الشامل للعام الدراسي والفصول',
          subtitle: 'العام الدراسي: $yearName  •  الفترة: $termLabel',
          regularFont: regularFont,
          boldFont: boldFont,
        ),
        pw.SizedBox(height: 12),
        pw.Row(
          children: [
            _kpiBox('نسبة النجاح العامة', '${overallPassRatePercent.toStringAsFixed(1)}%', boldFont, regularFont),
            _kpiBox('نسبة الحضور العامة', '${overallAttendancePercent.toStringAsFixed(1)}%', boldFont, regularFont),
            _kpiBox('المعلمون النشطون', '$totalTeachers', boldFont, regularFont),
            _kpiBox('الصفوف والشعب', '$totalClasses', boldFont, regularFont),
            _kpiBox('إجمالي الطلاب', '$totalStudents', boldFont, regularFont),
          ],
        ),
        pw.SizedBox(height: 16),
        pw.Text(
          'تفصيل الأداء حسب الصفوف والفصول الدراسية:',
          style: pw.TextStyle(font: boldFont, fontSize: 11.5, color: _navy),
        ),
        pw.SizedBox(height: 6),
        pw.Table(
          border: pw.TableBorder.all(color: _border, width: 0.6),
          columnWidths: const <int, pw.TableColumnWidth>{
            0: pw.FlexColumnWidth(1.3),
            1: pw.FlexColumnWidth(1.3),
            2: pw.FlexColumnWidth(1.3),
            3: pw.FlexColumnWidth(1.1),
            4: pw.FlexColumnWidth(1.1),
            5: pw.FlexColumnWidth(1.6),
            6: pw.FlexColumnWidth(2.4),
            7: pw.FlexColumnWidth(0.7),
          },
          children: [
            pw.TableRow(
              decoration: const pw.BoxDecoration(color: _navy),
              children: [
                _hdr('نسبة النجاح', boldFont),
                _hdr('متوسط الدرجات', boldFont),
                _hdr('نسبة الحضور', boldFont),
                _hdr('المواد', boldFont),
                _hdr('الطلاب', boldFont),
                _hdr('المرحلة', boldFont),
                _hdr('الصف / الشعبة', boldFont),
                _hdr('م', boldFont),
              ],
            ),
            for (var i = 0; i < classRows.length; i++)
              pw.TableRow(
                decoration: pw.BoxDecoration(color: i.isOdd ? _lightBg : PdfColors.white),
                children: [
                  _cell('${classRows[i].passRatePercent.toStringAsFixed(1)}%', boldFont, color: _teal),
                  _cell('${classRows[i].averageScorePercent.toStringAsFixed(1)}%', regularFont),
                  _cell('${classRows[i].attendancePercent.toStringAsFixed(1)}%', regularFont),
                  _cell('${classRows[i].subjectCount}', regularFont),
                  _cell('${classRows[i].studentCount}', boldFont),
                  _cell(classRows[i].stageName, regularFont),
                  _cell(classRows[i].className, boldFont),
                  _cell('${i + 1}', regularFont),
                ],
              ),
          ],
        ),
      ],
    ),
  );
  return doc.save();
}

Future<Uint8List> _buildClassRosterIsolate({
  required String institutionName,
  required Uint8List? logoBytes,
  required String yearName,
  required String classTitle,
  required List<RosterStudentPdfRow> students,
  required Uint8List regularTtf,
  required Uint8List boldTtf,
}) async {
  final regularFont = pw.Font.ttf(ByteData.sublistView(regularTtf));
  final boldFont = pw.Font.ttf(ByteData.sublistView(boldTtf));
  final theme = pw.ThemeData.withFont(base: regularFont, bold: boldFont);
  final doc = pw.Document(title: 'كشف طلاب - $classTitle', author: 'SEAS OMR');

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(24),
      theme: theme,
      textDirection: pw.TextDirection.rtl,
      build: (_) => [
        _buildSchoolBanner(
          institutionName: institutionName,
          logoBytes: logoBytes,
          reportTitle: 'كشف قوائم الطلاب الرسمي — $classTitle',
          subtitle: 'العام الدراسي: $yearName  •  إجمالي الطلاب في الكشف: ${students.length}',
          regularFont: regularFont,
          boldFont: boldFont,
        ),
        pw.SizedBox(height: 14),
        pw.Table(
          border: pw.TableBorder.all(color: _border, width: 0.6),
          columnWidths: const <int, pw.TableColumnWidth>{
            0: pw.FlexColumnWidth(1.5),
            1: pw.FlexColumnWidth(1.7),
            2: pw.FlexColumnWidth(2.1),
            3: pw.FlexColumnWidth(3.0),
            4: pw.FlexColumnWidth(1.1),
            5: pw.FlexColumnWidth(1.5),
            6: pw.FlexColumnWidth(0.7),
          },
          children: [
            pw.TableRow(
              decoration: const pw.BoxDecoration(color: _navy),
              children: [
                _hdr('ملاحظات / توقيع', boldFont),
                _hdr('جوال ولي الأمر', boldFont),
                _hdr('الصف / الشعبة', boldFont),
                _hdr('اسم الطالب الكامل', boldFont),
                _hdr('رقم الجلوس', boldFont),
                _hdr('الرقم الأكاديمي', boldFont),
                _hdr('م', boldFont),
              ],
            ),
            for (var i = 0; i < students.length; i++)
              pw.TableRow(
                decoration: pw.BoxDecoration(color: i.isOdd ? _lightBg : PdfColors.white),
                children: [
                  _cell('', regularFont),
                  _cell(students[i].guardianPhone, regularFont),
                  _cell(students[i].classSection, regularFont),
                  _cell(students[i].fullName, boldFont),
                  _cell(students[i].seatingNumber, regularFont),
                  _cell(students[i].academicNumber, boldFont),
                  _cell('${i + 1}', regularFont),
                ],
              ),
          ],
        ),
      ],
    ),
  );
  return doc.save();
}

Future<Uint8List> _buildTuitionReportIsolate({
  required String institutionName,
  required Uint8List? logoBytes,
  required String yearName,
  required String filterLabel,
  required List<TuitionFeePdfRow> rows,
  required Uint8List regularTtf,
  required Uint8List boldTtf,
}) async {
  final regularFont = pw.Font.ttf(ByteData.sublistView(regularTtf));
  final boldFont = pw.Font.ttf(ByteData.sublistView(boldTtf));
  final theme = pw.ThemeData.withFont(base: regularFont, bold: boldFont);
  final doc = pw.Document(title: 'تقرير الرسوم الدراسية - $yearName', author: 'SEAS OMR');

  final totalCharged = rows.fold<double>(0.0, (s, r) => s + r.totalCharged);
  final totalDiscount = rows.fold<double>(0.0, (s, r) => s + r.totalDiscounts);
  final totalPaid = rows.fold<double>(0.0, (s, r) => s + r.totalPaid);
  final totalDue = rows.fold<double>(0.0, (s, r) => s + r.balanceDue);
  final netRequired = (totalCharged - totalDiscount) <= 0 ? 0.0 : (totalCharged - totalDiscount);
  final collectionPct = netRequired <= 0 ? 100.0 : ((totalPaid / netRequired) * 100.0).clamp(0.0, 100.0);
  final currency = rows.isNotEmpty ? rows.first.currencyCode : 'YER';

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(24),
      theme: theme,
      textDirection: pw.TextDirection.rtl,
      build: (_) => [
        _buildSchoolBanner(
          institutionName: institutionName,
          logoBytes: logoBytes,
          reportTitle: 'تقرير وكشف تحصيل الرسوم الدراسية والمستحقات',
          subtitle: 'العام الدراسي: $yearName  •  النطاق: $filterLabel  •  العملة: $currency',
          regularFont: regularFont,
          boldFont: boldFont,
        ),
        pw.SizedBox(height: 12),
        pw.Row(
          children: [
            _kpiBox('نسبة التحصيل', '${collectionPct.toStringAsFixed(1)}%', boldFont, regularFont),
            _kpiBox('المتبقي المستحق', _fmtNum(totalDue), boldFont, regularFont),
            _kpiBox('إجمالي المحصّل', _fmtNum(totalPaid), boldFont, regularFont),
            _kpiBox('إجمالي الخصومات', _fmtNum(totalDiscount), boldFont, regularFont),
            _kpiBox('إجمالي الرسوم', _fmtNum(totalCharged), boldFont, regularFont),
          ],
        ),
        pw.SizedBox(height: 14),
        pw.Table(
          border: pw.TableBorder.all(color: _border, width: 0.6),
          columnWidths: const <int, pw.TableColumnWidth>{
            0: pw.FlexColumnWidth(1.2),
            1: pw.FlexColumnWidth(1.4),
            2: pw.FlexColumnWidth(1.4),
            3: pw.FlexColumnWidth(1.2),
            4: pw.FlexColumnWidth(1.4),
            5: pw.FlexColumnWidth(2.0),
            6: pw.FlexColumnWidth(2.6),
            7: pw.FlexColumnWidth(1.4),
            8: pw.FlexColumnWidth(0.7),
          },
          children: [
            pw.TableRow(
              decoration: const pw.BoxDecoration(color: _navy),
              children: [
                _hdr('الحالة', boldFont),
                _hdr('المتبقي', boldFont),
                _hdr('المدفوع', boldFont),
                _hdr('الخصم', boldFont),
                _hdr('المقرر', boldFont),
                _hdr('الصف / الشعبة', boldFont),
                _hdr('اسم الطالب', boldFont),
                _hdr('الرقم الأكاديمي', boldFont),
                _hdr('م', boldFont),
              ],
            ),
            for (var i = 0; i < rows.length; i++)
              pw.TableRow(
                decoration: pw.BoxDecoration(color: i.isOdd ? _lightBg : PdfColors.white),
                children: [
                  _cell(
                    rows[i].statusLabel,
                    boldFont,
                    color: rows[i].balanceDue <= 0 ? _success : _gold,
                  ),
                  _cell(_fmtNum(rows[i].balanceDue), boldFont, color: rows[i].balanceDue > 0 ? _danger : _success),
                  _cell(_fmtNum(rows[i].totalPaid), regularFont),
                  _cell(_fmtNum(rows[i].totalDiscounts), regularFont),
                  _cell(_fmtNum(rows[i].totalCharged), regularFont),
                  _cell(rows[i].className, regularFont),
                  _cell(rows[i].studentName, boldFont),
                  _cell(rows[i].academicNumber, regularFont),
                  _cell('${i + 1}', regularFont),
                ],
              ),
          ],
        ),
      ],
    ),
  );
  return doc.save();
}
