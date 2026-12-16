import 'dart:isolate';
import 'dart:typed_data';

import '../../../sheet_generator/data/services/offline_pdf_sheet_generator.dart';
import '../../domain/entities/exam_analytics.dart';
import 'offline_pdf_gradebook_worker.dart';

/// 100% Offline Official Arabic RTL PDF Gradebook & Psychometric Report Exporter.
class OfflinePdfGradebookExporter {
  final Future<EmbeddedArabicFonts> Function() _fontLoader;
  EmbeddedArabicFonts? _cachedFonts;

  OfflinePdfGradebookExporter({
    Future<EmbeddedArabicFonts> Function()? fontLoader,
  }) : _fontLoader = fontLoader ?? EmbeddedArabicFonts.loadFromAssets;

  Future<Uint8List> exportGradebookPdf(ExamFullAnalyticsReport report) async {
    final fonts = _cachedFonts ??= await _fontLoader();
    final regularTtf = fonts.regularTtf;
    final boldTtf = fonts.boldTtf;

    return Isolate.run(
      () => buildGradebookPdfInIsolate(
        report: report,
        regularTtf: regularTtf,
        boldTtf: boldTtf,
      ),
    );
  }
}
