import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import '../../domain/entities/omr_sheet_spec.dart';
import '../../domain/repositories/sheet_pdf_generator.dart';
import 'offline_pdf_isolate_worker.dart';

/// Raw TTF bytes loaded once and transferable across Dart Isolates.
class EmbeddedArabicFonts {
  final Uint8List regularTtf;
  final Uint8List boldTtf;

  const EmbeddedArabicFonts({
    required this.regularTtf,
    required this.boldTtf,
  });

  static const String regularAssetPath = 'assets/fonts/IBMPlexSansArabic-Regular.ttf';
  static const String boldAssetPath = 'assets/fonts/IBMPlexSansArabic-Bold.ttf';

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
/// Delegates PDF layout & encoding to [buildBubbleSheetsPdfInIsolate] inside a pure-Dart
/// background [Isolate.run] (zero `dart:ui` binding required in worker isolate).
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
    final regularTtf = fonts.regularTtf;
    final boldTtf = fonts.boldTtf;

    return Isolate.run(
      () => buildBubbleSheetsPdfInIsolate(
        pages: pages,
        regularTtf: regularTtf,
        boldTtf: boldTtf,
        title: title,
      ),
    );
  }
}
