import 'dart:isolate';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../domain/entities/omr_sheet_spec.dart';
import 'offline_pdf_sheet_generator.dart';

const PdfColor _navy = PdfColor.fromInt(0xFF1B365D);
const PdfColor _teal = PdfColor.fromInt(0xFF0D9488);
const PdfColor _lightBg = PdfColor.fromInt(0xFFF8FAFC);
const PdfColor _border = PdfColor.fromInt(0xFFCBD5E1);
const PdfColor _textDark = PdfColor.fromInt(0xFF0F172A);

/// Single Question Paper copy to render inside the A4 PDF document.
/// Matches its paired OMR Answer Sheet (`versionCode`: A/B/C/D) question-for-question!
class QuestionPaperPrintEntry {
  final String versionCode; // A | B | C | D
  final List<SheetQuestionSpec> questions;
  final String? studentName;
  final String? academicNumber;
  final String? className;

  const QuestionPaperPrintEntry({
    required this.versionCode,
    required this.questions,
    this.studentName,
    this.academicNumber,
    this.className,
  });
}

/// 100% Offline Pure-Dart Background-Isolate Arabic RTL Question Paper PDF Generator.
///
/// Generates official printable Exam Question Papers (`ورقة الأسئلة`) for Models `A`, `B`, `C`, `D`
/// (either 1 master copy per Model or personalized per-student Question Papers) whose question
/// numbering and choice labels (`ص / خ` and `1 / 2 / 3 / 4`) match the `SEAS_A4_OMR_V3.0`
/// Bubble Answer Sheet 100%.
class OfflineQuestionPaperPdfGenerator {
  final Future<EmbeddedArabicFonts> Function() _fontLoader;
  EmbeddedArabicFonts? _cachedFonts;

  OfflineQuestionPaperPdfGenerator({
    Future<EmbeddedArabicFonts> Function()? fontLoader,
  }) : _fontLoader = fontLoader ?? EmbeddedArabicFonts.loadFromAssets;

  Future<Uint8List> generateQuestionPapersPdf({
    required String institutionName,
    Uint8List? institutionLogoBytes,
    required String examTitle,
    required String subjectName,
    required String examDateIso,
    String? className,
    String? teacherName,
    required List<QuestionPaperPrintEntry> papers,
  }) async {
    if (papers.isEmpty) {
      throw ArgumentError.value(papers, 'papers', 'At least one question paper entry is required.');
    }
    final fonts = _cachedFonts ??= await _fontLoader();
    final regularTtf = fonts.regularTtf;
    final boldTtf = fonts.boldTtf;

    return Isolate.run(
      () => _buildQuestionPapersInIsolate(
        institutionName: institutionName,
        logoBytes: institutionLogoBytes,
        examTitle: examTitle,
        subjectName: subjectName,
        examDateIso: examDateIso,
        defaultClassName: className,
        teacherName: teacherName,
        papers: papers,
        regularTtf: regularTtf,
        boldTtf: boldTtf,
      ),
    );
  }
}

String _arabicVersionLabel(String code) => switch (code.trim().toUpperCase()) {
      'A' => 'أ (A)',
      'B' => 'ب (B)',
      'C' => 'ج (C)',
      'D' => 'د (D)',
      _ => code.trim().toUpperCase(),
    };

String _fmtMark(double m) => (m - m.roundToDouble()).abs() < 0.01 ? m.round().toString() : m.toStringAsFixed(1);

Future<Uint8List> _buildQuestionPapersInIsolate({
  required String institutionName,
  required Uint8List? logoBytes,
  required String examTitle,
  required String subjectName,
  required String examDateIso,
  required String? defaultClassName,
  required String? teacherName,
  required List<QuestionPaperPrintEntry> papers,
  required Uint8List regularTtf,
  required Uint8List boldTtf,
}) async {
  final regularFont = pw.Font.ttf(ByteData.sublistView(regularTtf));
  final boldFont = pw.Font.ttf(ByteData.sublistView(boldTtf));
  final theme = pw.ThemeData.withFont(base: regularFont, bold: boldFont);

  final doc = pw.Document(
    title: 'ورقة الأسئلة - $examTitle',
    author: 'SEAS OMR Offline Question Paper Generator',
  );

  for (final paper in papers) {
    final totalMarks = paper.questions.fold<double>(0.0, (s, q) => s + q.marks);
    final verLabel = _arabicVersionLabel(paper.versionCode);
    final resolvedClass = paper.className ?? defaultClassName ?? '—';

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(26, 24, 26, 26),
        theme: theme,
        textDirection: pw.TextDirection.rtl,
        footer: (ctx) => pw.Container(
          padding: const pw.EdgeInsets.only(top: 6),
          decoration: const pw.BoxDecoration(
            border: pw.Border(top: pw.BorderSide(color: _border, width: 0.6)),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'صفحة ${ctx.pageNumber} من ${ctx.pagesCount}',
                textDirection: pw.TextDirection.rtl,
                style: pw.TextStyle(font: regularFont, fontSize: 8.5, color: _textDark),
              ),
              pw.Text(
                '$examTitle • $subjectName • نموذج $verLabel',
                textDirection: pw.TextDirection.rtl,
                style: pw.TextStyle(font: boldFont, fontSize: 8.5, color: _navy),
              ),
            ],
          ),
        ),
        build: (_) => [
          // Official Header Box
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: _navy, width: 1.4),
              borderRadius: pw.BorderRadius.circular(8),
              color: _lightBg,
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    pw.Container(
                      padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: pw.BoxDecoration(
                        color: _navy,
                        borderRadius: pw.BorderRadius.circular(6),
                      ),
                      child: pw.Column(
                        children: [
                          pw.Text(
                            'نموذج الأسئلة',
                            textDirection: pw.TextDirection.rtl,
                            style: pw.TextStyle(font: regularFont, fontSize: 8, color: PdfColors.white),
                          ),
                          pw.Text(
                            verLabel,
                            textDirection: pw.TextDirection.rtl,
                            style: pw.TextStyle(font: boldFont, fontSize: 13, color: PdfColors.white),
                          ),
                        ],
                      ),
                    ),
                    pw.SizedBox(width: 12),
                    pw.Expanded(
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.center,
                        children: [
                          pw.Text(
                            institutionName,
                            textDirection: pw.TextDirection.rtl,
                            style: pw.TextStyle(font: boldFont, fontSize: 14, color: _navy),
                          ),
                          pw.SizedBox(height: 2),
                          pw.Text(
                            'ورقة أسئلة: $examTitle',
                            textDirection: pw.TextDirection.rtl,
                            style: pw.TextStyle(font: boldFont, fontSize: 11.5, color: _teal),
                          ),
                          pw.SizedBox(height: 2),
                          pw.Text(
                            'المادة: $subjectName   •   الصف: $resolvedClass   •   التاريخ: $examDateIso',
                            textDirection: pw.TextDirection.rtl,
                            style: pw.TextStyle(font: regularFont, fontSize: 9.2, color: _textDark),
                          ),
                        ],
                      ),
                    ),
                    if (logoBytes != null && logoBytes.isNotEmpty) ...[
                      pw.SizedBox(width: 10),
                      pw.Container(
                        width: 44,
                        height: 44,
                        padding: const pw.EdgeInsets.all(2),
                        decoration: pw.BoxDecoration(
                          color: PdfColors.white,
                          borderRadius: pw.BorderRadius.circular(6),
                          border: pw.Border.all(color: _border),
                        ),
                        child: pw.Image(pw.MemoryImage(logoBytes), fit: pw.BoxFit.contain),
                      ),
                    ],
                  ],
                ),
                pw.Divider(color: _border, height: 12),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                      'مجموع الدرجات: ${_fmtMark(totalMarks)} درجة (${paper.questions.length} سؤال)',
                      textDirection: pw.TextDirection.rtl,
                      style: pw.TextStyle(font: boldFont, fontSize: 9.2, color: _navy),
                    ),
                    if (teacherName != null && teacherName.trim().isNotEmpty)
                      pw.Text(
                        'معلم المادة: $teacherName',
                        textDirection: pw.TextDirection.rtl,
                        style: pw.TextStyle(font: regularFont, fontSize: 9.2, color: _textDark),
                      ),
                    pw.Text(
                      paper.studentName != null && paper.studentName!.isNotEmpty
                          ? 'الطالب: ${paper.studentName!} (${paper.academicNumber ?? ""})'
                          : 'اسم الطالب: ...........................................   الرقم: .................',
                      textDirection: pw.TextDirection.rtl,
                      style: pw.TextStyle(font: boldFont, fontSize: 9.2, color: _textDark),
                    ),
                  ],
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 6),
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: pw.BoxDecoration(
              color: const PdfColor.fromInt(0xFFF0FDFA),
              borderRadius: pw.BorderRadius.circular(6),
              border: pw.Border.all(color: _teal, width: 0.6),
            ),
            child: pw.Text(
              'تعليمات هامة: أجب في ورقة الإجابة الآلية المرفقة (تأكد من مطابقة نموذج $verLabel)، وظلل دائرة الإجابة الصحيحة بالكامل بالقلم الغامق دون وضع أكثر من علامة للسؤال الواحد.',
              textDirection: pw.TextDirection.rtl,
              style: pw.TextStyle(font: regularFont, fontSize: 8.6, color: _textDark),
            ),
          ),
          pw.SizedBox(height: 12),

          // Questions List 1..N (Exact Version Order!)
          for (final q in paper.questions)
            _buildQuestionBlock(
              q: q,
              regularFont: regularFont,
              boldFont: boldFont,
            ),
        ],
      ),
    );
  }

  return doc.save();
}

pw.Widget _buildQuestionBlock({
  required SheetQuestionSpec q,
  required pw.Font regularFont,
  required pw.Font boldFont,
}) {
  final stemText = q.questionText.trim().isNotEmpty
      ? q.questionText.trim()
      : (q.type == OmrQuestionType.trueFalse
          ? 'السؤال رقم ${q.questionNumber} (صح أم خطأ)'
          : 'السؤال رقم ${q.questionNumber} (اختر الإجابة الصحيحة)');

  return pw.Container(
    margin: const pw.EdgeInsets.only(bottom: 9),
    padding: const pw.EdgeInsets.fromLTRB(10, 8, 10, 8),
    decoration: pw.BoxDecoration(
      borderRadius: pw.BorderRadius.circular(6),
      border: pw.Border.all(color: _border, width: 0.7),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: pw.BoxDecoration(
                color: _lightBg,
                borderRadius: pw.BorderRadius.circular(4),
                border: pw.Border.all(color: _border),
              ),
              child: pw.Text(
                '${_fmtMark(q.marks)} د',
                textDirection: pw.TextDirection.rtl,
                style: pw.TextStyle(font: boldFont, fontSize: 8.2, color: _navy),
              ),
            ),
            pw.SizedBox(width: 8),
            pw.Expanded(
              child: pw.Text(
                'س${q.questionNumber})  $stemText',
                textDirection: pw.TextDirection.rtl,
                style: pw.TextStyle(font: boldFont, fontSize: 10.2, color: _textDark),
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 6),
        if (q.type == OmrQuestionType.trueFalse)
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.end,
            children: [
              _optionPill('خ', q.options.length > 1 && q.options[1].trim().isNotEmpty ? q.options[1] : 'خطأ',
                  regularFont, boldFont),
              pw.SizedBox(width: 24),
              _optionPill('ص', q.options.isNotEmpty && q.options[0].trim().isNotEmpty ? q.options[0] : 'صحيح',
                  regularFont, boldFont),
            ],
          )
        else
          _buildMcqOptionsLayout(q.options, regularFont, boldFont),
      ],
    ),
  );
}

pw.Widget _buildMcqOptionsLayout(
  List<String> rawOptions,
  pw.Font regularFont,
  pw.Font boldFont,
) {
  final opts = List<String>.generate(
    4,
    (i) => i < rawOptions.length && rawOptions[i].trim().isNotEmpty
        ? rawOptions[i].trim()
        : 'الخيار ${i + 1}',
  );
  final anyLong = opts.any((o) => o.length > 36);
  if (anyLong) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < 4; i++)
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 3),
            child: _optionPill('${i + 1}', opts[i], regularFont, boldFont),
          ),
      ],
    );
  }
  return pw.Column(
    children: [
      pw.Row(
        children: [
          pw.Expanded(child: pw.Align(alignment: pw.Alignment.centerRight, child: _optionPill('2', opts[1], regularFont, boldFont))),
          pw.SizedBox(width: 10),
          pw.Expanded(child: pw.Align(alignment: pw.Alignment.centerRight, child: _optionPill('1', opts[0], regularFont, boldFont))),
        ],
      ),
      pw.SizedBox(height: 4),
      pw.Row(
        children: [
          pw.Expanded(child: pw.Align(alignment: pw.Alignment.centerRight, child: _optionPill('4', opts[3], regularFont, boldFont))),
          pw.SizedBox(width: 10),
          pw.Expanded(child: pw.Align(alignment: pw.Alignment.centerRight, child: _optionPill('3', opts[2], regularFont, boldFont))),
        ],
      ),
    ],
  );
}

pw.Widget _optionPill(String bubbleKey, String text, pw.Font regularFont, pw.Font boldFont) {
  return pw.Row(
    mainAxisSize: pw.MainAxisSize.min,
    children: [
      pw.Flexible(
        child: pw.Text(
          text,
          textDirection: pw.TextDirection.rtl,
          style: pw.TextStyle(font: regularFont, fontSize: 9.5, color: _textDark),
        ),
      ),
      pw.SizedBox(width: 6),
      pw.Container(
        width: 17,
        height: 17,
        alignment: pw.Alignment.center,
        decoration: pw.BoxDecoration(
          shape: pw.BoxShape.circle,
          border: pw.Border.all(color: _navy, width: 1.0),
        ),
        child: pw.Text(
          bubbleKey,
          textDirection: pw.TextDirection.rtl,
          style: pw.TextStyle(font: boldFont, fontSize: 8.2, color: _navy),
        ),
      ),
    ],
  );
}
