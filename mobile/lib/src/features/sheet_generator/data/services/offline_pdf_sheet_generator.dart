import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../domain/entities/omr_sheet_spec.dart';
import '../../domain/repositories/sheet_pdf_generator.dart';

/// Raw TTF bytes loaded once and transferable across Dart Isolates.
class EmbeddedArabicFonts {
  final Uint8List regularTtf;
  final Uint8List boldTtf;

  const EmbeddedArabicFonts({
    required this.regularTtf,
    required this.boldTtf,
  });

  static const String regularAssetPath = 'assets/fonts/SeasArabic-Regular.ttf';
  static const String boldAssetPath = 'assets/fonts/SeasArabic-Bold.ttf';

  static Future<EmbeddedArabicFonts> loadFromAssets() async {
    final regularData = await rootBundle.load(regularAssetPath);
    final boldData = await rootBundle.load(boldAssetPath);
    return EmbeddedArabicFonts(
      regularTtf: regularData.buffer.asUint8List(
        regularData.offsetInBytes,
        regularData.lengthInBytes,
      ),
      boldTtf: boldData.buffer.asUint8List(
        boldData.offsetInBytes,
        boldData.lengthInBytes,
      ),
    );
  }
}

/// 100% Offline A4 OMR Bubble Sheet PDF Generator (SEAS_A4_OMR_V3.0 Hybrid).
///
/// Supports:
/// - Pre-assigned student sheets with HMAC-signed QR code (Reed-Solomon Level H).
/// - Generic blank sheets with a 6-digit (0..9) Student Academic ID Bubble Grid + Version selector.
/// - Deterministic millimeter parity (`0.00 mm` error) with [OmrSheetLayoutSpec].
/// - Full PDF layout & serialization inside a background [Isolate.run] to prevent UI jank.
class OfflinePdfSheetGenerator implements SheetPdfGenerator {
  final Future<EmbeddedArabicFonts> Function() _fontLoader;
  EmbeddedArabicFonts? _cachedFonts;

  OfflinePdfSheetGenerator({
    Future<EmbeddedArabicFonts> Function()? fontLoader,
  }) : _fontLoader = fontLoader ?? EmbeddedArabicFonts.loadFromAssets;

  @override
  Future<Uint8List> generateBubbleSheetsPdf({
    required List<BubbleSheetPageData> pages,
    String? documentTitle,
  }) async {
    if (pages.isEmpty) {
      throw ArgumentError.value(pages, 'pages', 'يجب توفير ورقة واحدة على الأقل لتوليد ملف PDF.');
    }

    final fonts = _cachedFonts ??= await _fontLoader();
    final title = documentTitle ?? 'SEAS OMR Sheets - ${pages.first.examTitle}';

    // Transfer pure immutable data & font bytes into a worker isolate for non-blocking PDF generation.
    return Isolate.run(
      () => _buildPdfBytesInIsolate(
        pages: pages,
        regularTtf: fonts.regularTtf,
        boldTtf: fonts.boldTtf,
        title: title,
      ),
    );
  }
}

const double _mm = PdfPageFormat.mm;
const PdfColor _navy = PdfColor.fromInt(0xFF1B365D);
const PdfColor _teal = PdfColor.fromInt(0xFF0D9488);
const PdfColor _lightBg = PdfColor.fromInt(0xFFF1F5F9);
const PdfColor _zebraBg = PdfColor.fromInt(0xFFF8FAFC);
const PdfColor _infoBg = PdfColor.fromInt(0xFFE0F2FE);
const PdfColor _borderGray = PdfColor.fromInt(0xFFCBD5E1);
const PdfColor _bubbleBorder = PdfColor.fromInt(0xFF475569);
const PdfColor _bubbleHintText = PdfColor.fromInt(0xFF94A3B8);
const PdfColor _textDark = PdfColor.fromInt(0xFF0F172A);
const PdfColor _textMuted = PdfColor.fromInt(0xFF475569);

const Map<String, String> _versionLabelsAr = {
  'A': 'أ',
  'B': 'ب',
  'C': 'ج',
  'D': 'د',
};

Future<Uint8List> _buildPdfBytesInIsolate({
  required List<BubbleSheetPageData> pages,
  required Uint8List regularTtf,
  required Uint8List boldTtf,
  required String title,
}) async {
  final regularFont = pw.Font.ttf(ByteData.sublistView(regularTtf));
  final boldFont = pw.Font.ttf(ByteData.sublistView(boldTtf));

  final doc = pw.Document(
    title: title,
    author: 'SEAS OMR Offline Engine v3.0',
    creator: 'SEAS Smart Exam Automation System',
  );

  final theme = pw.ThemeData.withFont(
    base: regularFont,
    bold: boldFont,
  );

  for (final pageData in pages) {
    final spec = pageData.layoutSpec;
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: pw.EdgeInsets.zero,
        theme: theme,
        build: (context) => _buildSingleA4Sheet(
          data: pageData,
          spec: spec,
          regularFont: regularFont,
          boldFont: boldFont,
        ),
      ),
    );
  }

  return doc.save();
}

pw.Widget _buildSingleA4Sheet({
  required BubbleSheetPageData data,
  required OmrSheetLayoutSpec spec,
  required pw.Font regularFont,
  required pw.Font boldFont,
}) {
  final children = <pw.Widget>[];

  // 1. Subtle outer alignment frame (keeps 20mm quiet zone clear around 12..20mm corner fiducials)
  children.add(
    pw.Positioned(
      left: 20.0 * _mm,
      top: 20.0 * _mm,
      child: pw.Container(
        width: (OmrSheetLayoutSpec.pageWidthMm - 40.0) * _mm,
        height: (OmrSheetLayoutSpec.pageHeightMm - 40.0) * _mm,
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: _borderGray, width: 0.5),
        ),
      ),
    ),
  );

  // 2. Four 8mm x 8mm solid black Corner Fiducial Anchor Markers (Sacred OMR Contract)
  for (final rect in spec.fiducialRectsMm) {
    children.add(
      pw.Positioned(
        left: rect.x * _mm,
        top: rect.y * _mm,
        child: pw.Container(
          width: rect.width * _mm,
          height: rect.height * _mm,
          color: PdfColors.black,
        ),
      ),
    );
  }

  // 3. Identity & Header Zone (QR Mode OR Generic Student ID Bubble Grid Mode)
  if (data.identityMode == SheetIdentityMode.qrCode) {
    _addQrIdentityHeader(
      children: children,
      data: data,
      regularFont: regularFont,
      boldFont: boldFont,
    );
  } else {
    _addStudentIdGridHeader(
      children: children,
      data: data,
      gridSpec: spec.studentIdGrid,
      regularFont: regularFont,
      boldFont: boldFont,
    );
  }

  // 4. Instructions Strip (Y: 75..82mm — leaves 4mm clean margin above answer grid at Y: 86mm)
  children.add(
    pw.Positioned(
      left: 24.0 * _mm,
      top: 75.0 * _mm,
      child: pw.Container(
        width: 162.0 * _mm,
        height: 7.5 * _mm,
        alignment: pw.Alignment.center,
        decoration: pw.BoxDecoration(
          color: _infoBg,
          borderRadius: pw.BorderRadius.circular(1.5 * _mm),
          border: pw.Border.all(color: _teal, width: 0.8),
        ),
        child: pw.Text(
          'ظلّل دائرة واحدة فقط لكل سؤال بقلم غامق بالكامل  |  ص/خ للصح والخطأ  |  1-4 للاختيار من متعدد',
          textDirection: pw.TextDirection.rtl,
          style: pw.TextStyle(font: boldFont, fontSize: 7.6, color: _navy),
        ),
      ),
    ),
  );

  // 5. Two-Column RTL Answer Bubble Grid (Exact millimeter parity with OMR Engine)
  _addAnswerBubbleGrid(
    children: children,
    data: data,
    spec: spec,
    regularFont: regularFont,
    boldFont: boldFont,
  );

  // 6. Footer Specification Tag (clear of bottom fiducials)
  children.add(
    pw.Positioned(
      left: 24.0 * _mm,
      top: 280.0 * _mm,
      child: pw.SizedBox(
        width: 162.0 * _mm,
        child: pw.Center(
          child: pw.Text(
            'SEAS Standardized A4 Sheet ${OmrSheetLayoutSpec.specVersion} (${data.identityMode == SheetIdentityMode.qrCode ? 'QR-H' : 'ID-GRID'})',
            style: pw.TextStyle(font: regularFont, fontSize: 6.8, color: _textMuted),
          ),
        ),
      ),
    ),
  );

  return pw.SizedBox(
    width: OmrSheetLayoutSpec.pageWidthMm * _mm,
    height: OmrSheetLayoutSpec.pageHeightMm * _mm,
    child: pw.Stack(children: children),
  );
}

void _addQrIdentityHeader({
  required List<pw.Widget> children,
  required BubbleSheetPageData data,
  required pw.Font regularFont,
  required pw.Font boldFont,
}) {
  const qrBox = OmrSheetLayoutSpec.qrBoxTopLeftMm;
  final qrPayload = data.qrPayload ?? 'SEAS3|DEMO|${data.versionCode}|${data.studentCode ?? '000000'}|00000000';

  // QR Container Frame
  children.add(
    pw.Positioned(
      left: (qrBox.x - 1.0) * _mm,
      top: (qrBox.y - 1.0) * _mm,
      child: pw.Container(
        width: (qrBox.width + 2.0) * _mm,
        height: (qrBox.height + 5.5) * _mm,
        decoration: pw.BoxDecoration(
          color: PdfColors.white,
          border: pw.Border.all(color: _navy, width: 1.0),
        ),
      ),
    ),
  );

  // Reed-Solomon Level H QR Code
  children.add(
    pw.Positioned(
      left: qrBox.x * _mm,
      top: qrBox.y * _mm,
      child: pw.BarcodeWidget(
        barcode: pw.Barcode.qrCode(
          errorCorrectLevel: pw.BarcodeQRCorrectionLevel.high,
        ),
        data: qrPayload,
        width: qrBox.width * _mm,
        height: qrBox.height * _mm,
        drawText: false,
        color: PdfColors.black,
      ),
    ),
  );

  // Compact QR Caption
  children.add(
    pw.Positioned(
      left: (qrBox.x - 1.0) * _mm,
      top: (qrBox.y + qrBox.height + 0.5) * _mm,
      child: pw.SizedBox(
        width: (qrBox.width + 2.0) * _mm,
        child: pw.Center(
          child: pw.Text(
            'ID: ${data.studentCode ?? '-'} | Ver: ${data.versionCode} | QR-H',
            style: pw.TextStyle(font: regularFont, fontSize: 5.5, color: _textMuted),
          ),
        ),
      ),
    ),
  );

  // Right Header Banner & Student Metadata Card (X: 65..186mm, Y: 24..64mm)
  const hdrLeft = 65.0;
  const hdrW = 121.0;

  children.add(
    pw.Positioned(
      left: hdrLeft * _mm,
      top: 23.0 * _mm,
      child: pw.Container(
        width: hdrW * _mm,
        height: 9.0 * _mm,
        alignment: pw.Alignment.center,
        decoration: pw.BoxDecoration(
          color: _navy,
          borderRadius: pw.BorderRadius.circular(2.0 * _mm),
        ),
        child: pw.Text(
          'نظام SEAS — ورقة الإجابة القياسية الموحّدة',
          textDirection: pw.TextDirection.rtl,
          style: pw.TextStyle(font: boldFont, fontSize: 9.8, color: PdfColors.white),
        ),
      ),
    ),
  );

  final versionAr = _versionLabelsAr[data.versionCode] ?? data.versionCode;
  children.add(
    pw.Positioned(
      left: hdrLeft * _mm,
      top: 34.0 * _mm,
      child: pw.Container(
        width: hdrW * _mm,
        height: 36.0 * _mm,
        padding: const pw.EdgeInsets.symmetric(horizontal: 3.0 * _mm, vertical: 2.0 * _mm),
        decoration: pw.BoxDecoration(
          color: _lightBg,
          borderRadius: pw.BorderRadius.circular(2.0 * _mm),
          border: pw.Border.all(color: _borderGray, width: 0.7),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          mainAxisAlignment: pw.MainAxisAlignment.spaceEvenly,
          children: [
            pw.Text(
              'المؤسسة: ${data.institutionName}',
              textDirection: pw.TextDirection.rtl,
              style: pw.TextStyle(font: boldFont, fontSize: 8.8, color: _textDark),
            ),
            pw.Text(
              'الاختبار: ${data.examTitle} — ${data.subjectName}',
              textDirection: pw.TextDirection.rtl,
              style: pw.TextStyle(font: regularFont, fontSize: 8.4, color: _textDark),
            ),
            pw.Text(
              'اسم الطالب: ${data.studentName ?? '................................'} (${data.studentCode ?? '-'})',
              textDirection: pw.TextDirection.rtl,
              style: pw.TextStyle(font: boldFont, fontSize: 8.6, color: _navy),
            ),
            pw.Text(
              'الصف/الشعبة: ${data.academicUnitName}   |   النموذج: ($versionAr)   |   التاريخ: ${data.examDateIso}',
              textDirection: pw.TextDirection.rtl,
              style: pw.TextStyle(font: regularFont, fontSize: 8.0, color: _textMuted),
            ),
          ],
        ),
      ),
    ),
  );
}

void _addStudentIdGridHeader({
  required List<pw.Widget> children,
  required BubbleSheetPageData data,
  required StudentIdGridSpec gridSpec,
  required pw.Font regularFont,
  required pw.Font boldFont,
}) {
  final box = gridSpec.boxMm;

  // 1. Left Box: 6-Digit Student Academic ID Bubble Grid (X: 24..72mm, Y: 24..73mm)
  children.add(
    pw.Positioned(
      left: box.x * _mm,
      top: box.y * _mm,
      child: pw.Container(
        width: box.width * _mm,
        height: box.height * _mm,
        decoration: pw.BoxDecoration(
          color: PdfColors.white,
          border: pw.Border.all(color: _navy, width: 0.9),
        ),
      ),
    ),
  );

  // Header strip inside Student ID Box
  children.add(
    pw.Positioned(
      left: box.x * _mm,
      top: box.y * _mm,
      child: pw.Container(
        width: box.width * _mm,
        height: 6.2 * _mm,
        color: _navy,
        alignment: pw.Alignment.center,
        child: pw.Text(
          'الرقم الأكاديمي (من اليسار لليمين)',
          textDirection: pw.TextDirection.rtl,
          style: pw.TextStyle(font: boldFont, fontSize: 6.8, color: PdfColors.white),
        ),
      ),
    ),
  );

  // Render exact 6 x 10 digit bubbles using gridSpec coordinates
  final r = gridSpec.bubbleRadiusMm;
  for (var col = 0; col < gridSpec.digitColumns; col++) {
    for (var digit = 0; digit <= 9; digit++) {
      final center = gridSpec.digitBubbleCenter(col, digit);
      children.add(
        pw.Positioned(
          left: (center.x - r) * _mm,
          top: (center.y - r) * _mm,
          child: pw.Container(
            width: (r * 2) * _mm,
            height: (r * 2) * _mm,
            alignment: pw.Alignment.center,
            decoration: pw.BoxDecoration(
              shape: pw.BoxShape.circle,
              color: PdfColors.white,
              border: pw.Border.all(color: _bubbleBorder, width: 0.65),
            ),
            child: pw.Text(
              '$digit',
              style: pw.TextStyle(font: regularFont, fontSize: 5.0, color: _bubbleHintText),
            ),
          ),
        ),
      );
    }
  }

  // 2. Right Header Banner (X: 76..186mm, Y: 24..32mm)
  const hdrLeft = 76.0;
  const hdrW = 110.0;
  children.add(
    pw.Positioned(
      left: hdrLeft * _mm,
      top: 24.0 * _mm,
      child: pw.Container(
        width: hdrW * _mm,
        height: 8.0 * _mm,
        alignment: pw.Alignment.center,
        decoration: pw.BoxDecoration(
          color: _navy,
          borderRadius: pw.BorderRadius.circular(1.8 * _mm),
        ),
        child: pw.Text(
          'نظام SEAS — ورقة الإجابة القياسية العامة',
          textDirection: pw.TextDirection.rtl,
          style: pw.TextStyle(font: boldFont, fontSize: 9.2, color: PdfColors.white),
        ),
      ),
    ),
  );

  // Exam & Write-in Student Metadata Card (X: 76..186mm, Y: 33.5..60mm)
  children.add(
    pw.Positioned(
      left: hdrLeft * _mm,
      top: 33.5 * _mm,
      child: pw.Container(
        width: hdrW * _mm,
        height: 26.5 * _mm,
        padding: const pw.EdgeInsets.symmetric(horizontal: 3.0 * _mm, vertical: 1.5 * _mm),
        decoration: pw.BoxDecoration(
          color: _lightBg,
          borderRadius: pw.BorderRadius.circular(1.8 * _mm),
          border: pw.Border.all(color: _borderGray, width: 0.7),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          mainAxisAlignment: pw.MainAxisAlignment.spaceEvenly,
          children: [
            pw.Text(
              'المؤسسة: ${data.institutionName}',
              textDirection: pw.TextDirection.rtl,
              style: pw.TextStyle(font: boldFont, fontSize: 8.2, color: _textDark),
            ),
            pw.Text(
              'الاختبار: ${data.examTitle} — ${data.subjectName}',
              textDirection: pw.TextDirection.rtl,
              style: pw.TextStyle(font: regularFont, fontSize: 7.8, color: _textDark),
            ),
            pw.Text(
              'اسم الطالب: ${data.studentName ?? '..................................................'}',
              textDirection: pw.TextDirection.rtl,
              style: pw.TextStyle(font: boldFont, fontSize: 8.0, color: _navy),
            ),
            pw.Text(
              'الشعبة: ${data.academicUnitName}   |   التاريخ: ${data.examDateIso}',
              textDirection: pw.TextDirection.rtl,
              style: pw.TextStyle(font: regularFont, fontSize: 7.5, color: _textMuted),
            ),
          ],
        ),
      ),
    ),
  );

  // 3. Exam Version Bubble Selector Strip (X: 76..186mm, Y: 62..73mm)
  final vBox = gridSpec.versionBoxMm;
  children.add(
    pw.Positioned(
      left: vBox.x * _mm,
      top: vBox.y * _mm,
      child: pw.Container(
        width: vBox.width * _mm,
        height: vBox.height * _mm,
        decoration: pw.BoxDecoration(
          color: PdfColors.white,
          borderRadius: pw.BorderRadius.circular(1.5 * _mm),
          border: pw.Border.all(color: _navy, width: 0.8),
        ),
      ),
    ),
  );

  children.add(
    pw.Positioned(
      left: 132.0 * _mm,
      top: (vBox.y + 2.5) * _mm,
      child: pw.SizedBox(
        width: 51.0 * _mm,
        child: pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text(
            'ظلّل رمز النموذج:',
            textDirection: pw.TextDirection.rtl,
            style: pw.TextStyle(font: boldFont, fontSize: 8.0, color: _navy),
          ),
        ),
      ),
    ),
  );

  final vr = gridSpec.versionBubbleRadiusMm;
  for (var vIdx = 0; vIdx < gridSpec.versionCodes.length; vIdx++) {
    final code = gridSpec.versionCodes[vIdx];
    final center = gridSpec.versionBubbleCenter(vIdx);
    final labelAr = _versionLabelsAr[code] ?? code;
    children.add(
      pw.Positioned(
        left: (center.x - vr) * _mm,
        top: (center.y - vr) * _mm,
        child: pw.Container(
          width: (vr * 2) * _mm,
          height: (vr * 2) * _mm,
          alignment: pw.Alignment.center,
          decoration: pw.BoxDecoration(
            shape: pw.BoxShape.circle,
            color: PdfColors.white,
            border: pw.Border.all(color: _bubbleBorder, width: 0.75),
          ),
          child: pw.Text(
            labelAr,
            textDirection: pw.TextDirection.rtl,
            style: pw.TextStyle(font: boldFont, fontSize: 6.5, color: _bubbleHintText),
          ),
        ),
      ),
    );
  }
}

void _addAnswerBubbleGrid({
  required List<pw.Widget> children,
  required BubbleSheetPageData data,
  required OmrSheetLayoutSpec spec,
  required pw.Font regularFont,
  required pw.Font boldFont,
}) {
  final rowsPerCol = spec.rowsPerCol;
  final rowPitch = spec.rowPitchMm;
  final radius = spec.bubbleRadiusMm;
  const gridTop = OmrSheetLayoutSpec.gridTopFromTopMm;
  const headerH = OmrSheetLayoutSpec.columnHeaderHeightMm;

  for (final col in spec.columns) {
    final startIdx = col.colIndex * rowsPerCol;
    if (startIdx >= data.questions.length) continue;
    final endIdx = (startIdx + rowsPerCol).clamp(0, data.questions.length);
    final colQuestions = data.questions.sublist(startIdx, endIdx);
    final bodyH = colQuestions.length * rowPitch + 3.0;

    // Column Header Bar
    children.add(
      pw.Positioned(
        left: col.leftXMm * _mm,
        top: gridTop * _mm,
        child: pw.Container(
          width: col.widthMm * _mm,
          height: headerH * _mm,
          color: _navy,
        ),
      ),
    );

    // Header Column Labels (س | 1 | 2 | 3 | 4)
    children.add(
      pw.Positioned(
        left: (col.questionNumberXMm - 5.0) * _mm,
        top: (gridTop + 1.4) * _mm,
        child: pw.SizedBox(
          width: 10.0 * _mm,
          child: pw.Center(
            child: pw.Text(
              'س',
              textDirection: pw.TextDirection.rtl,
              style: pw.TextStyle(font: boldFont, fontSize: 8.8, color: PdfColors.white),
            ),
          ),
        ),
      ),
    );

    const colHeaders = ['1', '2', '3', '4'];
    for (var b = 0; b < col.bubbleXsMm.length; b++) {
      children.add(
        pw.Positioned(
          left: (col.bubbleXsMm[b] - 4.0) * _mm,
          top: (gridTop + 1.5) * _mm,
          child: pw.SizedBox(
            width: 8.0 * _mm,
            child: pw.Center(
              child: pw.Text(
                colHeaders[b],
                style: pw.TextStyle(font: boldFont, fontSize: 8.5, color: PdfColors.white),
              ),
            ),
          ),
        ),
      );
    }

    // Column Outer Border
    children.add(
      pw.Positioned(
        left: col.leftXMm * _mm,
        top: (gridTop + headerH) * _mm,
        child: pw.Container(
          width: col.widthMm * _mm,
          height: bodyH * _mm,
          decoration: pw.BoxDecoration(
            border: pw.Border.all(color: _navy, width: 0.75),
          ),
        ),
      ),
    );

    // Rows & Bubbles positioned at exact deterministic millimeter centers
    for (var rowIdx = 0; rowIdx < colQuestions.length; rowIdx++) {
      final q = colQuestions[rowIdx];
      final qIndexZeroBased = startIdx + rowIdx;
      final cyMm = spec.rowCenterYMm(rowIdx);

      // Subtle alternating row shading for visual tracking
      if (rowIdx.isOdd) {
        children.add(
          pw.Positioned(
            left: (col.leftXMm + 0.4) * _mm,
            top: (cyMm - rowPitch / 2.0) * _mm,
            child: pw.Container(
              width: (col.widthMm - 0.8) * _mm,
              height: rowPitch * _mm,
              color: _zebraBg,
            ),
          ),
        );
      }

      // Question Number
      children.add(
        pw.Positioned(
          left: (col.questionNumberXMm - 5.5) * _mm,
          top: (cyMm - 2.3) * _mm,
          child: pw.SizedBox(
            width: 11.0 * _mm,
            child: pw.Center(
              child: pw.Text(
                q.questionNumber.toString().padLeft(2, '0'),
                style: pw.TextStyle(font: boldFont, fontSize: 8.4, color: _textDark),
              ),
            ),
          ),
        ),
      );

      // Answer Option Bubbles
      final labels = q.type.arabicLabels;
      for (var optIdx = 0; optIdx < labels.length; optIdx++) {
        final center = spec.answerBubbleCenterMm(qIndexZeroBased, optIdx);
        children.add(
          pw.Positioned(
            left: (center.x - radius) * _mm,
            top: (center.y - radius) * _mm,
            child: pw.Container(
              width: (radius * 2) * _mm,
              height: (radius * 2) * _mm,
              alignment: pw.Alignment.center,
              decoration: pw.BoxDecoration(
                shape: pw.BoxShape.circle,
                color: PdfColors.white,
                border: pw.Border.all(color: _bubbleBorder, width: 0.8),
              ),
              child: pw.Text(
                labels[optIdx],
                textDirection: pw.TextDirection.rtl,
                style: pw.TextStyle(font: regularFont, fontSize: 6.2, color: _bubbleHintText),
              ),
            ),
          ),
        );
      }
    }
  }
}
