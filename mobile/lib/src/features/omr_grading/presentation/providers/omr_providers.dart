import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../sheet_generator/data/services/offline_pdf_sheet_generator.dart';
import '../../../sheet_generator/data/services/offline_question_paper_pdf_generator.dart';
import '../../../sheet_generator/domain/repositories/sheet_pdf_generator.dart';
import '../../data/engine/pure_dart_isolate_omr_engine.dart';
import '../../domain/repositories/omr_engine.dart';

/// Dependency Injection provider for the Offline A4 OMR Bubble Sheet PDF Generator.
final sheetPdfGeneratorProvider = Provider<SheetPdfGenerator>((ref) {
  return OfflinePdfSheetGenerator();
});

/// Dependency Injection provider for the Offline A4 Printable Exam Question Paper PDF Generator.
final questionPaperPdfGeneratorProvider = Provider<OfflineQuestionPaperPdfGenerator>((ref) {
  return OfflineQuestionPaperPdfGenerator();
});

/// Dependency Injection provider for the Isolated Cross-Platform OMR Vision Engine.
/// Can be swapped to an `OpenCvDartOmrEngine` implementation in one line without touching UI.
final omrEngineProvider = Provider<OmrEngine>((ref) {
  return const PureDartIsolateOmrEngine();
});
