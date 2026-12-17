import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/src/core/utils/qr_payload_signer.dart';
import 'package:seas_mobile/src/features/sheet_generator/data/services/offline_pdf_sheet_generator.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';

Future<EmbeddedArabicFonts> _loadDiskFonts() async {
  final reg = await File('assets/fonts/IBMPlexSansArabic-Regular.ttf').readAsBytes();
  final bold = await File('assets/fonts/IBMPlexSansArabic-Bold.ttf').readAsBytes();
  return EmbeddedArabicFonts(regularTtf: reg, boldTtf: bold);
}

List<SheetQuestionSpec> _makeQuestions(int count) {
  return List.generate(count, (idx) {
    final qNo = idx + 1;
    final isTf = qNo <= 5;
    return SheetQuestionSpec(
      questionNumber: qNo,
      type: isTf ? OmrQuestionType.trueFalse : OmrQuestionType.mcq,
      correctOption: isTf ? 'T' : '${(idx % 4) + 1}',
    );
  });
}

void main() {
  group('OfflinePdfSheetGenerator (Background Isolate A4 PDF)', () {
    test('generates valid A4 PDF offline for QR-H mode (20 questions)', () async {
      final generator = OfflinePdfSheetGenerator(fontLoader: _loadDiskFonts);
      final qr = QrPayloadSigner.signV3(
        examId: 'exam-20q-test',
        versionCode: 'A',
        studentCode: '100201',
      );

      final bytes = await generator.generateBubbleSheetsPdf(
        pages: [
          BubbleSheetPageData(
            institutionName: 'مدرسة الأمل الثانوية',
            examTitle: 'اختبار الرياضيات النصفي',
            subjectName: 'الرياضيات',
            academicUnitName: 'الصف الثالث - أ',
            examDateIso: '2026-12-15',
            versionCode: 'A',
            identityMode: SheetIdentityMode.qrCode,
            qrPayload: qr,
            studentName: 'سالم عبدالله الحربي',
            studentCode: '100201',
            questions: _makeQuestions(20),
          ),
        ],
      );

      expect(bytes.length, greaterThan(5000));
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
      final tail = latin1.decode(bytes.sublist(bytes.length - 20));
      expect(tail.contains('%%EOF'), isTrue);
    });

    test('generates valid multi-page A4 PDF offline for Student ID Bubble Grid mode (50 questions)', () async {
      final generator = OfflinePdfSheetGenerator(fontLoader: _loadDiskFonts);
      final questions = _makeQuestions(50);

      final bytes = await generator.generateBubbleSheetsPdf(
        pages: List.generate(
          3,
          (_) => BubbleSheetPageData(
            institutionName: 'معهد التقنية الحديث',
            examTitle: 'الاختبار النهائي الشامل',
            subjectName: 'علوم الحاسب',
            academicUnitName: 'المستوى الثاني',
            examDateIso: '2026-12-15',
            versionCode: 'A',
            identityMode: SheetIdentityMode.studentIdBubbleGrid,
            questions: questions,
          ),
        ),
      );

      expect(bytes.length, greaterThan(8000));
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
    });
  });
}
