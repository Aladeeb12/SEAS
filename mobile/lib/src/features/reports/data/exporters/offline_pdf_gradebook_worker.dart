import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../domain/entities/exam_analytics.dart';

const PdfColor _navy = PdfColor.fromInt(0xFF1B365D);
const PdfColor _teal = PdfColor.fromInt(0xFF0D9488);
const PdfColor _lightBg = PdfColor.fromInt(0xFFF1F5F9);
const PdfColor _border = PdfColor.fromInt(0xFFCBD5E1);
const PdfColor _textDark = PdfColor.fromInt(0xFF0F172A);

/// Pure-Dart background isolate worker for generating Official Arabic RTL PDF Gradebooks.
Future<Uint8List> buildGradebookPdfInIsolate({
  required ExamFullAnalyticsReport report,
  required Uint8List regularTtf,
  required Uint8List boldTtf,
}) async {
  final regularFont = pw.Font.ttf(ByteData.sublistView(regularTtf));
  final boldFont = pw.Font.ttf(ByteData.sublistView(boldTtf));

  final doc = pw.Document(
    title: 'كشف درجات - ${report.exam.title}',
    author: 'SEAS OMR Offline Reports v3.0',
  );

  final theme = pw.ThemeData.withFont(base: regularFont, bold: boldFont);
  final s = report.summary;

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(24),
      theme: theme,
      textDirection: pw.TextDirection.rtl,
      build: (context) => [
        // Header Banner
        pw.Container(
          width: double.infinity,
          padding: const pw.EdgeInsets.all(14),
          decoration: pw.BoxDecoration(
            color: _navy,
            borderRadius: pw.BorderRadius.circular(8),
          ),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              if (report.institutionLogoBytes != null &&
                  report.institutionLogoBytes!.isNotEmpty) ...[
                pw.Container(
                  width: 42,
                  height: 42,
                  padding: const pw.EdgeInsets.all(3),
                  decoration: pw.BoxDecoration(
                    color: PdfColors.white,
                    borderRadius: pw.BorderRadius.circular(6),
                  ),
                  child: pw.Image(
                    pw.MemoryImage(report.institutionLogoBytes!),
                    fit: pw.BoxFit.contain,
                  ),
                ),
                pw.SizedBox(width: 12),
              ],
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(
                      report.institutionName,
                      textDirection: pw.TextDirection.rtl,
                      style: pw.TextStyle(font: boldFont, fontSize: 14, color: PdfColors.white),
                    ),
                    pw.SizedBox(height: 4),
                    pw.Text(
                      'كشف الدرجات والتحليل الإحصائي: ${report.exam.title} — ${report.exam.subjectName} (${report.exam.examDateIso})',
                      textDirection: pw.TextDirection.rtl,
                      style: pw.TextStyle(font: regularFont, fontSize: 10.5, color: PdfColors.white),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        pw.SizedBox(height: 12),

        // KPI Row
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            _kpiBox('إجمالي الأوراق', '${s.totalSubmissions}', boldFont, regularFont),
            _kpiBox('نسبة النجاح', '${s.passRatePercent}%', boldFont, regularFont),
            _kpiBox('متوسط الدرجات', '${s.averageScore} / ${s.maxPossibleMarks}', boldFont, regularFont),
            _kpiBox('أعلى / أدنى درجة', '${s.highestScore} / ${s.lowestScore}', boldFont, regularFont),
          ],
        ),
        pw.SizedBox(height: 16),

        // Learner Gradebook Table
        pw.Text(
          'أولاً: كشف درجات المتعلّمين',
          textDirection: pw.TextDirection.rtl,
          style: pw.TextStyle(font: boldFont, fontSize: 12, color: _navy),
        ),
        pw.SizedBox(height: 6),
        pw.Table(
          border: pw.TableBorder.all(color: _border, width: 0.6),
          columnWidths: const <int, pw.TableColumnWidth>{
            0: pw.FlexColumnWidth(1.4),
            1: pw.FlexColumnWidth(1.2),
            2: pw.FlexColumnWidth(1.4),
            3: pw.FlexColumnWidth(1.4),
            4: pw.FlexColumnWidth(1.0),
            5: pw.FlexColumnWidth(3.0),
            6: pw.FlexColumnWidth(1.6),
            7: pw.FlexColumnWidth(0.7),
          },
          children: [
            pw.TableRow(
              decoration: const pw.BoxDecoration(color: _navy),
              children: [
                _hdrCell('التقدير', boldFont),
                _hdrCell('النسبة', boldFont),
                _hdrCell('الدرجة', boldFont),
                _hdrCell('صحيح/خطأ', boldFont),
                _hdrCell('نموذج', boldFont),
                _hdrCell('الاسم', boldFont),
                _hdrCell('الرقم التعريفي', boldFont),
                _hdrCell('م', boldFont),
              ],
            ),
            for (var i = 0; i < report.gradeRows.length; i++)
              pw.TableRow(
                decoration: pw.BoxDecoration(color: i.isOdd ? _lightBg : PdfColors.white),
                children: [
                  _dataCell(report.gradeRows[i].gradeLabelAr, regularFont),
                  _dataCell('${report.gradeRows[i].percentage}%', regularFont),
                  _dataCell(
                    '${report.gradeRows[i].submission.finalScore} / ${report.gradeRows[i].submission.totalMarks}',
                    boldFont,
                  ),
                  _dataCell(
                    '${report.gradeRows[i].submission.correctCount} / ${report.gradeRows[i].submission.wrongCount}',
                    regularFont,
                  ),
                  _dataCell(report.gradeRows[i].submission.versionCode, regularFont),
                  _dataCell(report.gradeRows[i].studentName, boldFont),
                  _dataCell(report.gradeRows[i].academicNumber, regularFont),
                  _dataCell('${i + 1}', regularFont),
                ],
              ),
          ],
        ),

        if (report.itemAnalyses.isNotEmpty) ...[
          pw.SizedBox(height: 18),
          pw.Text(
            'ثانياً: تحليل صعوبة الأسئلة (Item Analysis)',
            textDirection: pw.TextDirection.rtl,
            style: pw.TextStyle(font: boldFont, fontSize: 12, color: _navy),
          ),
          pw.SizedBox(height: 6),
          pw.Table(
            border: pw.TableBorder.all(color: _border, width: 0.6),
            children: [
              pw.TableRow(
                decoration: const pw.BoxDecoration(color: _teal),
                children: [
                  _hdrCell('التصنيف التربوي', boldFont),
                  _hdrCell('التمييز D', boldFont),
                  _hdrCell('نسبة الإجابة الصحيحة P%', boldFont),
                  _hdrCell('المفتاح', boldFont),
                  _hdrCell('رقم السؤال', boldFont),
                ],
              ),
              for (var i = 0; i < report.itemAnalyses.length; i++)
                pw.TableRow(
                  decoration: pw.BoxDecoration(color: i.isOdd ? _lightBg : PdfColors.white),
                  children: [
                    _dataCell(report.itemAnalyses[i].difficultyBandAr, regularFont),
                    _dataCell(
                      report.itemAnalyses[i].discriminationIndex?.toStringAsFixed(2) ?? '-',
                      regularFont,
                    ),
                    _dataCell('${report.itemAnalyses[i].difficultyIndexPercent}%', boldFont),
                    _dataCell(report.itemAnalyses[i].correctOption, regularFont),
                    _dataCell('${report.itemAnalyses[i].questionNumber}', boldFont),
                  ],
                ),
            ],
          ),
        ],
      ],
    ),
  );

  return doc.save();
}

pw.Widget _kpiBox(String label, String value, pw.Font bold, pw.Font regular) {
  return pw.Expanded(
    child: pw.Container(
      margin: const pw.EdgeInsets.symmetric(horizontal: 4),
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
            style: pw.TextStyle(font: bold, fontSize: 12, color: _navy),
          ),
          pw.SizedBox(height: 2),
          pw.Text(
            label,
            textDirection: pw.TextDirection.rtl,
            style: pw.TextStyle(font: regular, fontSize: 8.5, color: _textDark),
          ),
        ],
      ),
    ),
  );
}

pw.Widget _hdrCell(String text, pw.Font bold) {
  return pw.Padding(
    padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 5),
    child: pw.Center(
      child: pw.Text(
        text,
        textDirection: pw.TextDirection.rtl,
        style: pw.TextStyle(font: bold, fontSize: 8.5, color: PdfColors.white),
      ),
    ),
  );
}

pw.Widget _dataCell(String text, pw.Font font) {
  return pw.Padding(
    padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4),
    child: pw.Center(
      child: pw.Text(
        text,
        textDirection: pw.TextDirection.rtl,
        style: pw.TextStyle(font: font, fontSize: 8.2, color: _textDark),
      ),
    ),
  );
}
