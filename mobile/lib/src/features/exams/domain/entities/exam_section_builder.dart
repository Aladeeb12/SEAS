import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';

/// Configurable exam section ("فقرة اختبار") with its own question type,
/// custom question count, and default marks per question (supports decimals e.g. 0.5, 1.5).
class ExamSectionDraft {
  final String title;
  final OmrQuestionType type;
  final int questionCount;
  final double marksPerQuestion;

  const ExamSectionDraft({
    required this.title,
    required this.type,
    required this.questionCount,
    required this.marksPerQuestion,
  });

  ExamSectionDraft copyWith({
    String? title,
    OmrQuestionType? type,
    int? questionCount,
    double? marksPerQuestion,
  }) =>
      ExamSectionDraft(
        title: title ?? this.title,
        type: type ?? this.type,
        questionCount: questionCount ?? this.questionCount,
        marksPerQuestion: marksPerQuestion ?? this.marksPerQuestion,
      );
}

/// Editable answer-key & individual-mark row for a single exam question.
class ExamQuestionRowDraft {
  final int questionNumber;
  final int sectionIndex;
  final int indexInSection;
  final OmrQuestionType type;
  final String correctOption;
  final double marks;
  final bool hasCustomMark;

  const ExamQuestionRowDraft({
    required this.questionNumber,
    required this.sectionIndex,
    required this.indexInSection,
    required this.type,
    required this.correctOption,
    required this.marks,
    this.hasCustomMark = false,
  });

  ExamQuestionRowDraft copyWith({
    int? questionNumber,
    int? sectionIndex,
    int? indexInSection,
    OmrQuestionType? type,
    String? correctOption,
    double? marks,
    bool? hasCustomMark,
  }) =>
      ExamQuestionRowDraft(
        questionNumber: questionNumber ?? this.questionNumber,
        sectionIndex: sectionIndex ?? this.sectionIndex,
        indexInSection: indexInSection ?? this.indexInSection,
        type: type ?? this.type,
        correctOption: correctOption ?? this.correctOption,
        marks: marks ?? this.marks,
        hasCustomMark: hasCustomMark ?? this.hasCustomMark,
      );
}

/// Pure domain builder that keeps Exam Sections and per-question answer/mark rows
/// synchronized, computes total marks, and supports editing existing exams seamlessly.
final class ExamSectionBuilder {
  static const int maxOmrQuestions = 50;

  const ExamSectionBuilder._();

  static List<ExamSectionDraft> defaultSections() => const <ExamSectionDraft>[
        ExamSectionDraft(
          title: 'الفقرة 1',
          type: OmrQuestionType.trueFalse,
          questionCount: 5,
          marksPerQuestion: 1.0,
        ),
        ExamSectionDraft(
          title: 'الفقرة 2',
          type: OmrQuestionType.mcq,
          questionCount: 15,
          marksPerQuestion: 1.0,
        ),
      ];

  /// Rebuilds numbered question rows `1..N` from [sections], preserving user answers
  /// and explicit per-question mark overrides while capping total count at [maxQuestions].
  static List<ExamQuestionRowDraft> synchronizeRows({
    required List<ExamSectionDraft> sections,
    required List<ExamQuestionRowDraft> previousRows,
    int maxQuestions = maxOmrQuestions,
  }) {
    final prevByKey = <(int, int), ExamQuestionRowDraft>{
      for (final r in previousRows) (r.sectionIndex, r.indexInSection): r,
    };

    final out = <ExamQuestionRowDraft>[];
    var qNo = 1;
    for (var sIdx = 0; sIdx < sections.length && qNo <= maxQuestions; sIdx++) {
      final sec = sections[sIdx];
      final safeCount = sec.questionCount.clamp(0, maxQuestions - out.length);
      final safeMarks = sec.marksPerQuestion > 0 ? sec.marksPerQuestion : 1.0;

      for (var i = 0; i < safeCount; i++) {
        final prev = prevByKey[(sIdx, i)];
        final sameType = prev != null && prev.type == sec.type;
        final correct = sameType
            ? prev.correctOption
            : (sec.type == OmrQuestionType.trueFalse
                ? (i.isEven ? 'T' : 'F')
                : '${(i % 4) + 1}');
        final useCustomMark = prev != null && prev.hasCustomMark;
        out.add(
          ExamQuestionRowDraft(
            questionNumber: qNo++,
            sectionIndex: sIdx,
            indexInSection: i,
            type: sec.type,
            correctOption: correct,
            marks: useCustomMark ? prev.marks : safeMarks,
            hasCustomMark: useCustomMark,
          ),
        );
      }
    }
    return out;
  }

  /// Reconstructs sections and per-question rows from an existing exam's answer key
  /// (or from questions imported from the Question Bank).
  static ({List<ExamSectionDraft> sections, List<ExamQuestionRowDraft> rows}) fromExistingSpecs(
    List<SheetQuestionSpec> specs,
  ) {
    if (specs.isEmpty) {
      final defaults = defaultSections();
      return (
        sections: defaults,
        rows: synchronizeRows(sections: defaults, previousRows: const <ExamQuestionRowDraft>[]),
      );
    }

    final sorted = List<SheetQuestionSpec>.from(specs)
      ..sort((a, b) => a.questionNumber.compareTo(b.questionNumber));
    final sections = <ExamSectionDraft>[];
    final rows = <ExamQuestionRowDraft>[];

    var start = 0;
    var secIdx = 0;
    while (start < sorted.length && rows.length < maxOmrQuestions) {
      final baseType = sorted[start].type;
      final baseMark = sorted[start].marks > 0 ? sorted[start].marks : 1.0;
      var end = start + 1;
      while (end < sorted.length && sorted[end].type == baseType && (rows.length + (end - start)) < maxOmrQuestions) {
        end++;
      }
      final count = end - start;
      sections.add(
        ExamSectionDraft(
          title: 'الفقرة ${secIdx + 1}',
          type: baseType,
          questionCount: count,
          marksPerQuestion: baseMark,
        ),
      );
      for (var i = 0; i < count; i++) {
        final sp = sorted[start + i];
        final mark = sp.marks > 0 ? sp.marks : baseMark;
        rows.add(
          ExamQuestionRowDraft(
            questionNumber: rows.length + 1,
            sectionIndex: secIdx,
            indexInSection: i,
            type: sp.type,
            correctOption: sp.correctOption,
            marks: mark,
            hasCustomMark: (mark - baseMark).abs() > 0.001,
          ),
        );
      }
      start = end;
      secIdx++;
    }

    return (sections: sections, rows: rows);
  }

  static double computeTotalMarks(List<ExamQuestionRowDraft> rows) {
    var total = 0.0;
    for (final r in rows) {
      total += r.marks > 0 ? r.marks : 0.0;
    }
    return double.parse(total.toStringAsFixed(2));
  }

  static List<SheetQuestionSpec> toSheetQuestionSpecs(List<ExamQuestionRowDraft> rows) {
    return List<SheetQuestionSpec>.generate(
      rows.length,
      (i) => SheetQuestionSpec(
        questionNumber: i + 1,
        type: rows[i].type,
        correctOption: rows[i].correctOption,
        marks: rows[i].marks > 0 ? rows[i].marks : 1.0,
      ),
    );
  }
}
