import 'dart:typed_data';

import '../entities/omr_sheet_spec.dart';

/// Contract for generating printable A4 OMR Bubble Sheet PDFs completely offline.
abstract interface class SheetPdfGenerator {
  /// Generate a single-page or multi-page A4 PDF byte buffer for the requested sheets.
  /// Must execute PDF layout and encoding off the main UI isolate.
  Future<Uint8List> generateBubbleSheetsPdf({
    required List<BubbleSheetPageData> pages,
    String? documentTitle,
  });
}
