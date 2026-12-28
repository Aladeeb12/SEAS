import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../domain/entities/omr_sheet_spec.dart';

const double _mm = PdfPageFormat.mm;
const PdfColor _navy = PdfColor.fromInt(0xFF1B365D);
const PdfColor _teal = PdfColor.fromInt(0xFF0D9488);
const PdfColor _lightBg = PdfColor.fromInt(0xFFF1F5F9);
const PdfColor _zebraBg = PdfColor.fromInt(0xFFF8FAFC);
const PdfColor _infoBg = PdfColor.fromInt(0xFFE0F2FE);
const PdfColor _borderGray = PdfColor.fromInt(0xFFCBD5E1);
const PdfColor _bubbleBorder = PdfColor.fromInt(0xFF64748B);
const PdfColor _bubbleHintText = PdfColor.fromInt(0xFFCBD5E1);
const PdfColor _textDark = PdfColor.fromInt(0xFF0F172A);
const PdfColor _textMuted = PdfColor.fromInt(0xFF475569);

const Map<String, String> _versionLabelsAr = {
  'A': 'أ',
  'B': 'ب',
  'C': 'ج',
  'D': 'د',
};

/// Pure-Dart PDF isolate entrypoint (zero `package:flutter/*` dependency for safe headless & isolate execution).
Future<Uint8List> buildBubbleSheetsPdfInIsolate({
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

  // 1. Subtle horizontal framing rules keeping >= 6mm pure-white quiet zone around all 4 corner fiducials
  //    (NEVER draw borders at 20mm touching the 12..20mm corner anchor squares!)
  children.add(
    pw.Positioned(
      left: 28.0 * _mm,
      top: 22.0 * _mm,
      child: pw.Container(
        width: (OmrSheetLayoutSpec.pageWidthMm - 56.0) * _mm,
        height: 0.4 * _mm,
        color: _borderGray,
      ),
    ),
  );
  children.add(
    pw.Positioned(
      left: 28.0 * _mm,
      top: 273.0 * _mm,
      child: pw.Container(
        width: (OmrSheetLayoutSpec.pageWidthMm - 56.0) * _mm,
        height: 0.4 * _mm,
        color: _borderGray,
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

  // 6. Footer Specification Tag (strictly clear of 12..20mm & 190..198mm bottom fiducial quiet zones!)
  children.add(
    pw.Positioned(
      left: 40.0 * _mm,
      top: 274.5 * _mm,
      child: pw.SizedBox(
        width: 130.0 * _mm,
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
  final qrPayload =
      data.qrPayload ?? 'SEAS3|DEMO|${data.versionCode}|${data.studentCode ?? '000000'}|00000000';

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
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            if (data.institutionLogoBytes != null && data.institutionLogoBytes!.isNotEmpty) ...[
              pw.Container(
                width: 24.0 * _mm,
                height: 24.0 * _mm,
                padding: const pw.EdgeInsets.all(1.5),
                decoration: pw.BoxDecoration(
                  color: PdfColors.white,
                  borderRadius: pw.BorderRadius.circular(4),
                  border: pw.Border.all(color: _borderGray, width: 0.5),
                ),
                child: pw.Image(pw.MemoryImage(data.institutionLogoBytes!), fit: pw.BoxFit.contain),
              ),
              pw.SizedBox(width: 3.0 * _mm),
            ],
            pw.Expanded(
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
                    'الاسم: ${data.studentName ?? '................................'} (${data.studentCode ?? '-'})',
                    textDirection: pw.TextDirection.rtl,
                    style: pw.TextStyle(font: boldFont, fontSize: 8.6, color: _navy),
                  ),
                  pw.Text(
                    'المجموعة / الشعبة: ${data.academicUnitName}   |   النموذج: ($versionAr)   |   التاريخ: ${data.examDateIso}',
                    textDirection: pw.TextDirection.rtl,
                    style: pw.TextStyle(font: regularFont, fontSize: 8.0, color: _textMuted),
                  ),
                ],
              ),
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
          'الرقم التعريفي / الأكاديمي (يسار ← يمين)',
          textDirection: pw.TextDirection.rtl,
          style: pw.TextStyle(font: boldFont, fontSize: 6.4, color: PdfColors.white),
        ),
      ),
    ),
  );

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
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            if (data.institutionLogoBytes != null && data.institutionLogoBytes!.isNotEmpty) ...[
              pw.Container(
                width: 19.0 * _mm,
                height: 19.0 * _mm,
                padding: const pw.EdgeInsets.all(1.2),
                decoration: pw.BoxDecoration(
                  color: PdfColors.white,
                  borderRadius: pw.BorderRadius.circular(3.5),
                  border: pw.Border.all(color: _borderGray, width: 0.5),
                ),
                child: pw.Image(pw.MemoryImage(data.institutionLogoBytes!), fit: pw.BoxFit.contain),
              ),
              pw.SizedBox(width: 2.5 * _mm),
            ],
            pw.Expanded(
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
                    'الاسم: ${data.studentName ?? '..................................................'}',
                    textDirection: pw.TextDirection.rtl,
                    style: pw.TextStyle(font: boldFont, fontSize: 8.0, color: _navy),
                  ),
                  pw.Text(
                    'المجموعة / الشعبة: ${data.academicUnitName}   |   التاريخ: ${data.examDateIso}',
                    textDirection: pw.TextDirection.rtl,
                    style: pw.TextStyle(font: regularFont, fontSize: 7.5, color: _textMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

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

    final allTf = colQuestions.every((q) => q.type == OmrQuestionType.trueFalse);
    final hasTf = colQuestions.any((q) => q.type == OmrQuestionType.trueFalse);
    final colHeaders = allTf
        ? const ['ص', 'خ', '', '']
        : (hasTf ? const ['1/ص', '2/خ', '3', '4'] : const ['1', '2', '3', '4']);
    for (var b = 0; b < col.bubbleXsMm.length; b++) {
      if (colHeaders[b].isEmpty) continue;
      children.add(
        pw.Positioned(
          left: (col.bubbleXsMm[b] - 4.5) * _mm,
          top: (gridTop + 1.5) * _mm,
          child: pw.SizedBox(
            width: 9.0 * _mm,
            child: pw.Center(
              child: pw.Text(
                colHeaders[b],
                textDirection: pw.TextDirection.rtl,
                style: pw.TextStyle(font: boldFont, fontSize: hasTf && !allTf ? 7.4 : 8.5, color: PdfColors.white),
              ),
            ),
          ),
        ),
      );
    }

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

    for (var rowIdx = 0; rowIdx < colQuestions.length; rowIdx++) {
      final q = colQuestions[rowIdx];
      final qIndexZeroBased = startIdx + rowIdx;
      final cyMm = spec.rowCenterYMm(rowIdx);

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
                border: pw.Border.all(color: _bubbleBorder, width: 0.6),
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
