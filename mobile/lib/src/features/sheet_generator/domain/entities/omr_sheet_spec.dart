import 'dart:math' as math;
import 'dart:typed_data';

/// Identity mode printed on the A4 OMR Bubble Sheet.
enum SheetIdentityMode {
  /// Pre-assigned student sheet carrying an HMAC-signed QR code (Reed-Solomon Level H).
  qrCode,

  /// Generic blank sheet carrying a 6-digit (0-9) Student Academic ID Bubble Grid
  /// plus an Exam Version selector row (A, B, C, D).
  studentIdBubbleGrid,
}

/// Supported objective question types.
enum OmrQuestionType {
  trueFalse,
  mcq;

  List<String> get optionKeys => this == trueFalse ? const ['T', 'F'] : const ['1', '2', '3', '4'];

  List<String> get arabicLabels => this == trueFalse ? const ['ص', 'خ'] : const ['1', '2', '3', '4'];

  static OmrQuestionType fromWire(String raw) {
    return raw.toUpperCase() == 'TRUE_FALSE' ? OmrQuestionType.trueFalse : OmrQuestionType.mcq;
  }

  String get wireValue => this == trueFalse ? 'TRUE_FALSE' : 'MCQ';
}

/// Millimeter coordinate on an A4 portrait page with origin (0, 0) at top-left.
class PointMm {
  final double x;
  final double y;

  const PointMm(this.x, this.y);

  List<double> toList() => [x, y];
}

/// Millimeter rectangle with origin at top-left.
class RectMm {
  final double x;
  final double y;
  final double width;
  final double height;

  const RectMm({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  double get right => x + width;
  double get bottom => y + height;
}

/// Millimeter specification for one RTL column in the answer grid.
class AnswerColumnSpec {
  final int colIndex;
  final double rightXMm;
  final double leftXMm;
  final double questionNumberXMm;
  final List<double> bubbleXsMm;

  const AnswerColumnSpec({
    required this.colIndex,
    required this.rightXMm,
    required this.leftXMm,
    required this.questionNumberXMm,
    required this.bubbleXsMm,
  });

  double get widthMm => rightXMm - leftXMm;
}

/// Exact millimeter geometry for the Generic Student Academic ID Bubble Grid (6 digits x 0..9)
/// and the Exam Version Bubble Selector (A, B, C, D).
class StudentIdGridSpec {
  final RectMm boxMm;
  final int digitColumns;
  final List<double> columnXsMm;
  final double firstDigitCenterYMm;
  final double digitRowPitchMm;
  final double bubbleRadiusMm;

  /// Horizontal row for exam version bubbles (`A`, `B`, `C`, `D` right-to-left).
  final RectMm versionBoxMm;
  final double versionRowCenterYMm;
  final List<double> versionBubbleXsMm;
  final double versionBubbleRadiusMm;
  final List<String> versionCodes;

  const StudentIdGridSpec({
    this.boxMm = const RectMm(x: 24.0, y: 24.0, width: 48.0, height: 49.0),
    this.digitColumns = 6,
    this.columnXsMm = const [29.0, 36.2, 43.4, 50.6, 57.8, 65.0],
    this.firstDigitCenterYMm = 33.2,
    this.digitRowPitchMm = 3.9,
    this.bubbleRadiusMm = 1.45,
    this.versionBoxMm = const RectMm(x: 76.0, y: 62.0, width: 110.0, height: 11.0),
    this.versionRowCenterYMm = 67.5,
    this.versionBubbleXsMm = const [122.0, 108.0, 94.0, 80.0],
    this.versionBubbleRadiusMm = 2.2,
    this.versionCodes = const ['A', 'B', 'C', 'D'],
  });

  PointMm digitBubbleCenter(int digitColIndex, int digitValue) {
    assert(digitColIndex >= 0 && digitColIndex < digitColumns);
    assert(digitValue >= 0 && digitValue <= 9);
    return PointMm(
      columnXsMm[digitColIndex],
      firstDigitCenterYMm + digitValue * digitRowPitchMm,
    );
  }

  PointMm versionBubbleCenter(int versionIndex) {
    assert(versionIndex >= 0 && versionIndex < versionCodes.length);
    return PointMm(versionBubbleXsMm[versionIndex], versionRowCenterYMm);
  }
}

/// Single question specification shared between the PDF generator, Question Paper PDF, and OMR grader.
class SheetQuestionSpec {
  final int questionNumber;
  final OmrQuestionType type;
  final String correctOption;
  final double marks;
  final String questionText;
  final List<String> options;
  final String? sourceQuestionId;

  const SheetQuestionSpec({
    required this.questionNumber,
    required this.type,
    required this.correctOption,
    this.marks = 1.0,
    this.questionText = '',
    this.options = const <String>[],
    this.sourceQuestionId,
  });

  SheetQuestionSpec copyWith({
    int? questionNumber,
    OmrQuestionType? type,
    String? correctOption,
    double? marks,
    String? questionText,
    List<String>? options,
    String? sourceQuestionId,
  }) {
    return SheetQuestionSpec(
      questionNumber: questionNumber ?? this.questionNumber,
      type: type ?? this.type,
      correctOption: correctOption ?? this.correctOption,
      marks: marks ?? this.marks,
      questionText: questionText ?? this.questionText,
      options: options ?? this.options,
      sourceQuestionId: sourceQuestionId ?? this.sourceQuestionId,
    );
  }
}

/// Deterministic A4 Millimeter Contract (`SEAS_A4_OMR_V3.0` Hybrid, 100% compatible with `V2.0`).
///
/// This pure domain class is the Single Source of Truth shared between:
/// 1. Offline Dart PDF Bubble Sheet Generator (`sheet_generator`)
/// 2. Offline Isolated OMR Computer Vision Grading Engine (`omr_grading`)
class OmrSheetLayoutSpec {
  static const String specVersion = 'SEAS_A4_OMR_V3.0';
  static const double pageWidthMm = 210.0;
  static const double pageHeightMm = 297.0;
  static const double fiducialSizeMm = 8.0;
  static const double fiducialMarginMm = 12.0;
  static const double gridTopFromTopMm = 86.0;
  static const double gridBottomFromTopMm = 272.0;
  static const double columnHeaderHeightMm = 8.0;
  static const RectMm qrBoxTopLeftMm = RectMm(x: 24.0, y: 24.0, width: 36.0, height: 36.0);

  final int questionCount;
  final SheetIdentityMode identityMode;
  final int rowsPerCol;
  final double rowPitchMm;
  final double bubbleRadiusMm;
  final List<AnswerColumnSpec> columns;
  final StudentIdGridSpec studentIdGrid;

  const OmrSheetLayoutSpec._({
    required this.questionCount,
    required this.identityMode,
    required this.rowsPerCol,
    required this.rowPitchMm,
    required this.bubbleRadiusMm,
    required this.columns,
    required this.studentIdGrid,
  });

  factory OmrSheetLayoutSpec.forQuestionCount(
    int questionCount, {
    SheetIdentityMode identityMode = SheetIdentityMode.qrCode,
  }) {
    if (questionCount < 1 || questionCount > 50) {
      throw RangeError.range(questionCount, 1, 50, 'questionCount', 'Single A4 sheet supports 1..50 questions');
    }

    final rawRows = (questionCount + 1) ~/ 2;
    final rowsPerCol = rawRows.clamp(12, 25);
    const availHeightMm = gridBottomFromTopMm - gridTopFromTopMm - 10.0;
    final rowPitchMm = double.parse(math.min(11.0, availHeightMm / rowsPerCol).toStringAsFixed(3));
    final bubbleRadiusMm = rowPitchMm >= 8.0 ? 2.6 : 2.2;

    const columns = [
      AnswerColumnSpec(
        colIndex: 0,
        rightXMm: 186.0,
        leftXMm: 110.0,
        questionNumberXMm: 178.0,
        bubbleXsMm: [162.0, 147.0, 132.0, 117.0],
      ),
      AnswerColumnSpec(
        colIndex: 1,
        rightXMm: 100.0,
        leftXMm: 24.0,
        questionNumberXMm: 92.0,
        bubbleXsMm: [76.0, 61.0, 46.0, 31.0],
      ),
    ];

    return OmrSheetLayoutSpec._(
      questionCount: questionCount,
      identityMode: identityMode,
      rowsPerCol: rowsPerCol,
      rowPitchMm: rowPitchMm,
      bubbleRadiusMm: bubbleRadiusMm,
      columns: columns,
      studentIdGrid: const StudentIdGridSpec(),
    );
  }

  /// Centers of the 4 solid black 8mm x 8mm corner fiducials in top-left mm coordinates.
  /// Order: [Top-Left, Top-Right, Bottom-Left, Bottom-Right].
  List<PointMm> get fiducialCentersMm => const [
        PointMm(fiducialMarginMm + fiducialSizeMm / 2, fiducialMarginMm + fiducialSizeMm / 2), // (16, 16)
        PointMm(pageWidthMm - fiducialMarginMm - fiducialSizeMm / 2, fiducialMarginMm + fiducialSizeMm / 2), // (194, 16)
        PointMm(fiducialMarginMm + fiducialSizeMm / 2, pageHeightMm - fiducialMarginMm - fiducialSizeMm / 2), // (16, 281)
        PointMm(pageWidthMm - fiducialMarginMm - fiducialSizeMm / 2, pageHeightMm - fiducialMarginMm - fiducialSizeMm / 2), // (194, 281)
      ];

  /// Top-left bounding boxes of the 4 solid black corner fiducials.
  List<RectMm> get fiducialRectsMm => const [
        RectMm(x: fiducialMarginMm, y: fiducialMarginMm, width: fiducialSizeMm, height: fiducialSizeMm),
        RectMm(
          x: pageWidthMm - fiducialMarginMm - fiducialSizeMm,
          y: fiducialMarginMm,
          width: fiducialSizeMm,
          height: fiducialSizeMm,
        ),
        RectMm(
          x: fiducialMarginMm,
          y: pageHeightMm - fiducialMarginMm - fiducialSizeMm,
          width: fiducialSizeMm,
          height: fiducialSizeMm,
        ),
        RectMm(
          x: pageWidthMm - fiducialMarginMm - fiducialSizeMm,
          y: pageHeightMm - fiducialMarginMm - fiducialSizeMm,
          width: fiducialSizeMm,
          height: fiducialSizeMm,
        ),
      ];

  /// Exact bubble center in millimeters for question index `questionIndexZeroBased` (0..questionCount-1)
  /// and option index `optionIndex` (0..3 for MCQ, 0..1 for True/False).
  PointMm answerBubbleCenterMm(int questionIndexZeroBased, int optionIndex) {
    final colIdx = questionIndexZeroBased ~/ rowsPerCol;
    final rowIdx = questionIndexZeroBased % rowsPerCol;
    final colSpec = columns[colIdx];
    final cyMm = gridTopFromTopMm + columnHeaderHeightMm + (rowIdx + 0.5) * rowPitchMm + 1.5;
    return PointMm(colSpec.bubbleXsMm[optionIndex], cyMm);
  }

  /// Exact Y center in millimeters for the row `rowIdx` (0..rowsPerCol-1).
  double rowCenterYMm(int rowIdx) => gridTopFromTopMm + columnHeaderHeightMm + (rowIdx + 0.5) * rowPitchMm + 1.5;

  Map<String, dynamic> toJson() => {
        'spec_version': specVersion,
        'identity_mode': identityMode.name,
        'page_mm': [pageWidthMm, pageHeightMm],
        'fiducial_size_mm': fiducialSizeMm,
        'fiducial_margin_mm': fiducialMarginMm,
        'fiducials_centers_top_left_mm': {
          'top_left': fiducialCentersMm[0].toList(),
          'top_right': fiducialCentersMm[1].toList(),
          'bottom_left': fiducialCentersMm[2].toList(),
          'bottom_right': fiducialCentersMm[3].toList(),
        },
        'rows_per_col': rowsPerCol,
        'grid_top_from_top_mm': gridTopFromTopMm,
        'row_pitch_mm': rowPitchMm,
        'bubble_radius_mm': bubbleRadiusMm,
        'columns': columns
            .map(
              (c) => {
                'col_index': c.colIndex,
                'right_x_mm': c.rightXMm,
                'left_x_mm': c.leftXMm,
                'q_num_x_mm': c.questionNumberXMm,
                'bubble_xs_mm': c.bubbleXsMm,
              },
            )
            .toList(),
      };
}

/// Request object for generating one or more A4 OMR Bubble Sheet PDF pages offline.
class BubbleSheetPageData {
  final String institutionName;
  final String examTitle;
  final String subjectName;
  final String academicUnitName;
  final String examDateIso;
  final String versionCode; // A | B | C | D
  final SheetIdentityMode identityMode;
  final String? qrPayload; // Required when identityMode == qrCode
  final String? studentName;
  final String? studentCode;
  final Uint8List? institutionLogoBytes;
  final List<SheetQuestionSpec> questions;

  const BubbleSheetPageData({
    required this.institutionName,
    required this.examTitle,
    required this.subjectName,
    required this.academicUnitName,
    required this.examDateIso,
    required this.versionCode,
    required this.identityMode,
    required this.questions,
    this.qrPayload,
    this.studentName,
    this.studentCode,
    this.institutionLogoBytes,
  });

  OmrSheetLayoutSpec get layoutSpec => OmrSheetLayoutSpec.forQuestionCount(
        questions.length,
        identityMode: identityMode,
      );
}
