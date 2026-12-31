import 'dart:convert';

import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';

/// Pure domain entity representing an Exam and its structured Answer Key(s) (`A`, `B`, `C`, `D`).
class ExamEntity {
  final String id;
  final String institutionId;
  final String? academicUnitId;
  final String? createdBy;
  final String title;
  final String subjectName;
  final String examDateIso; // YYYY-MM-DD
  final int questionCount;
  final double totalMarks;
  final Map<String, List<SheetQuestionSpec>> answerKeysByVersion;
  final SheetIdentityMode defaultIdentityMode;
  final String status; // draft | published | archived
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;
  final DateTime? deletedAtUtc;
  final String syncStatus;

  const ExamEntity({
    required this.id,
    required this.institutionId,
    this.academicUnitId,
    this.createdBy,
    required this.title,
    required this.subjectName,
    required this.examDateIso,
    required this.questionCount,
    required this.totalMarks,
    required this.answerKeysByVersion,
    this.defaultIdentityMode = SheetIdentityMode.studentIdBubbleGrid,
    this.status = 'published',
    required this.createdAtUtc,
    required this.updatedAtUtc,
    this.deletedAtUtc,
    this.syncStatus = 'pending',
  });

  List<SheetQuestionSpec> answerKeyForVersion(String versionCode) {
    final normalized = versionCode.trim().toUpperCase();
    return answerKeysByVersion[normalized] ??
        answerKeysByVersion['A'] ??
        (answerKeysByVersion.values.isNotEmpty ? answerKeysByVersion.values.first : const []);
  }

  Map<String, dynamic> encodeAnswerKeyPayload() {
    final versionsMap = <String, List<Map<String, dynamic>>>{};
    for (final entry in answerKeysByVersion.entries) {
      versionsMap[entry.key] = entry.value
          .map(
            (q) => <String, dynamic>{
              'q': q.questionNumber,
              'type': q.type.wireValue,
              'correct': q.correctOption,
              'marks': q.marks,
              if (q.questionText.trim().isNotEmpty) 'text': q.questionText.trim(),
              if (q.options.isNotEmpty) 'options': q.options,
              if (q.sourceQuestionId != null && q.sourceQuestionId!.isNotEmpty)
                'src_id': q.sourceQuestionId,
            },
          )
          .toList();
    }
    return {
      'schema_version': 2,
      'versions': versionsMap,
    };
  }

  String encodeAnswerKeyJson() => jsonEncode(encodeAnswerKeyPayload());

  Map<String, dynamic> encodeTemplateSpecPayload() => OmrSheetLayoutSpec.forQuestionCount(
        questionCount.clamp(1, 50),
        identityMode: defaultIdentityMode,
      ).toJson();

  String encodeTemplateSpecJson() => jsonEncode(encodeTemplateSpecPayload());

  Map<String, dynamic> toSupabaseJson() => {
        'id': id,
        'institution_id': institutionId,
        'academic_unit_id': academicUnitId,
        'created_by': createdBy,
        'title': title,
        'subject_name': subjectName,
        'exam_date': examDateIso,
        'question_count': questionCount,
        'total_marks': totalMarks,
        'answer_key': encodeAnswerKeyPayload(),
        'sheet_template_spec': encodeTemplateSpecPayload(),
        'status': status,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': deletedAtUtc?.toUtc().toIso8601String(),
      };

  static Map<String, List<SheetQuestionSpec>> decodeAnswerKeyJson(String rawJson) {
    final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    final rawVersions = (decoded['versions'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final result = <String, List<SheetQuestionSpec>>{};

    for (final entry in rawVersions.entries) {
      final list = (entry.value as List<dynamic>).map((item) {
        final m = item as Map<String, dynamic>;
        final rawOpts = m['options'];
        final parsedOpts = rawOpts is List<dynamic>
            ? rawOpts.map((e) => e.toString()).toList()
            : const <String>[];
        return SheetQuestionSpec(
          questionNumber: (m['q'] as num).toInt(),
          type: OmrQuestionType.fromWire((m['type'] as String?) ?? 'MCQ'),
          correctOption: m['correct'] as String,
          marks: (m['marks'] as num?)?.toDouble() ?? 1.0,
          questionText: ((m['text'] ?? m['question_text']) as String?) ?? '',
          options: parsedOpts,
          sourceQuestionId: (m['src_id'] ?? m['source_question_id']) as String?,
        );
      }).toList()
        ..sort((a, b) => a.questionNumber.compareTo(b.questionNumber));
      result[entry.key] = list;
    }
    return result;
  }

  static SheetIdentityMode decodeIdentityMode(String rawTemplateJson) {
    try {
      final decoded = jsonDecode(rawTemplateJson) as Map<String, dynamic>;
      final mode = decoded['identity_mode'] as String?;
      if (mode == SheetIdentityMode.qrCode.name) return SheetIdentityMode.qrCode;
    } catch (_) {
      // Fallback to generic Student ID Bubble Grid
    }
    return SheetIdentityMode.studentIdBubbleGrid;
  }
}
