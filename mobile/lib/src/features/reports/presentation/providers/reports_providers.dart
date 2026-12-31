import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/exporters/offline_pdf_gradebook_exporter.dart';
import '../../data/exporters/offline_school_reports_pdf_exporter.dart';
import '../../data/exporters/offline_xlsx_gradebook_exporter.dart';

final xlsxGradebookExporterProvider = Provider<OfflineXlsxGradebookExporter>((ref) {
  return const OfflineXlsxGradebookExporter();
});

final pdfGradebookExporterProvider = Provider<OfflinePdfGradebookExporter>((ref) {
  return OfflinePdfGradebookExporter();
});

final schoolReportsPdfExporterProvider = Provider<OfflineSchoolReportsPdfExporter>((ref) {
  return OfflineSchoolReportsPdfExporter();
});
