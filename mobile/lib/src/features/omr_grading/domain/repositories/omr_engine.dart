import '../entities/omr_grading_models.dart';

/// Pure domain interface for Offline OMR Computer Vision Grading Engines.
///
/// Implementations (e.g. [PureDartIsolateOmrEngine] or a future native `OpenCvDartOmrEngine`)
/// MUST run image processing off the UI thread inside a Dart Isolate.
abstract interface class OmrEngine {
  String get engineName;

  /// Grade a single captured/scanned sheet image completely offline.
  Future<OmrSheetGradingResult> gradeSheet(OmrGradingInput input);

  /// Grade a batch of sheet images (Desktop scanner folders / PDF pages) with controlled concurrency.
  Future<List<OmrSheetGradingResult>> gradeBatch(
    List<OmrGradingInput> inputs, {
    int maxConcurrency = 4,
    void Function(int completed, int total)? onProgress,
  });
}
