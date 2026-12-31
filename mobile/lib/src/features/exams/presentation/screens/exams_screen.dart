import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/qr_payload_signer.dart';
import '../../../../core/utils/user_friendly_errors.dart';
import '../../../../core/widgets/seas_modern_ui.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';
import '../../../omr_grading/presentation/providers/omr_providers.dart';
import '../../../question_bank/data/repositories/drift_question_bank_repository.dart';
import '../../../question_bank/domain/entities/question_item_entity.dart';
import '../../../question_bank/presentation/screens/question_bank_screen.dart';
import '../../../sheet_generator/data/services/offline_question_paper_pdf_generator.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';
import '../../domain/entities/exam_entity.dart';
import '../../domain/entities/exam_section_builder.dart';

/// Integrated Exams, Question Authoring, Multi-Form (`A–D`) Locking & Matched PDF Printing Hub:
/// - Custom sections (فقرات): any number of sections, any count (1..50 total), and custom marks per section.
/// - Full Question Text & 4-Option MCQ Authoring / Excel-CSV Import / Selective Bank Picker right inside the Exam!
/// - Duplicate-on-edit prevention + automatic locked-snapshot refresh when editing an existing exam.
/// - Cohesive Teacher → School workflow: Teacher prepares questions, keys & marks and submits (`submitted_to_school`) →
///   School receives `اختبار • معلم • صف`, distributes shuffled Models (`A–D`), and prints **Matched Question Papers (`ورقة الأسئلة`)**
///   paired 1:1 with **Matched OMR Answer Sheets (`ورقة الإجابة`)**.
class ExamsScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String institutionName;
  final Uint8List? institutionLogoBytes;
  final String userId;
  final bool canManageAllExams;
  final bool includeQuestionBankTab;
  final bool canViewAllQuestionBanks;
  final int initialTabIndex;

  const ExamsScreen({
    super.key,
    required this.institutionId,
    required this.institutionName,
    this.institutionLogoBytes,
    required this.userId,
    this.canManageAllExams = false,
    this.includeQuestionBankTab = false,
    this.canViewAllQuestionBanks = false,
    this.initialTabIndex = 0,
  });

  @override
  ConsumerState<ExamsScreen> createState() => _ExamsScreenState();
}

class _ExamsScreenState extends ConsumerState<ExamsScreen> with TickerProviderStateMixin {
  final TextEditingController _searchCtrl = TextEditingController();
  TabController? _hubTabCtrl;
  String _searchQuery = '';
  String _selectedSubjectFilter = 'الكل';
  String _selectedWorkflowFilter = 'ALL'; // ALL | SUBMITTED_TO_SCHOOL
  bool _generatingPdf = false;

  @override
  void initState() {
    super.initState();
    if (widget.includeQuestionBankTab) {
      _hubTabCtrl = TabController(
        length: 2,
        vsync: this,
        initialIndex: widget.initialTabIndex.clamp(0, 1),
      );
    }
  }

  @override
  void didUpdateWidget(covariant ExamsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.includeQuestionBankTab &&
        _hubTabCtrl != null &&
        oldWidget.initialTabIndex != widget.initialTabIndex) {
      _hubTabCtrl!.animateTo(widget.initialTabIndex.clamp(0, 1));
    }
  }

  @override
  void dispose() {
    _hubTabCtrl?.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _buildSourceQuestionMapsFromSpecs(
    List<SheetQuestionSpec> baseKey,
    Map<String, QuestionItemEntity> bankById,
  ) {
    return List<Map<String, dynamic>>.generate(baseKey.length, (i) {
      final q = baseKey[i];
      final linkedBank =
          (q.sourceQuestionId != null && q.sourceQuestionId!.isNotEmpty) ? bankById[q.sourceQuestionId!] : null;
      final resolvedText =
          q.questionText.trim().isNotEmpty ? q.questionText.trim() : (linkedBank?.questionText.trim() ?? '');
      final resolvedOpts = q.options.isNotEmpty
          ? q.options
          : (linkedBank != null && linkedBank.options.isNotEmpty ? linkedBank.options : const <String>[]);
      return <String, dynamic>{
        if (q.sourceQuestionId != null && q.sourceQuestionId!.isNotEmpty)
          'source_question_id': q.sourceQuestionId,
        'question_number': q.questionNumber,
        'canonical_question_number': q.questionNumber,
        'question_type': q.type == OmrQuestionType.trueFalse ? 'TRUE_FALSE' : 'MCQ',
        'question_text': resolvedText,
        'options': resolvedOpts,
        'correct_answer': q.correctOption,
        'max_marks': q.marks,
      };
    });
  }

  Future<void> _openCreateOrEditExamDialog({
    ExamEntity? existing,
    String? presetTitle,
    String? presetSubjectName,
    String? presetAcademicUnitId,
    String? presetGroupTopic,
  }) async {
    final s = SeasStrings.of(context);
    final instRepo = ref.read(institutionalRepositoryProvider);
    final s2Repo = ref.read(stage2IntegrationRepositoryProvider);

    final allSubjects = await instRepo.watchSubjects(widget.institutionId).first;
    final allUnits = AcademicUnitSorter.sortUnits(
      await instRepo.watchAcademicUnits(widget.institutionId).first,
    );
    final profiles = await s2Repo.watchTeacherProfiles(widget.institutionId).first;
    final allAssigns = await instRepo.watchTeacherAssignments(widget.institutionId).first;

    final myIds = <String>{widget.userId};
    for (final tp in profiles) {
      if (tp.userId == widget.userId || tp.id == widget.userId) {
        myIds.add(tp.id);
        if (tp.userId != null) myIds.add(tp.userId!);
      }
    }
    final myAssigns = allAssigns.where((a) => a.isActive && myIds.contains(a.teacherId)).toList();
    final mySubjectIds = myAssigns.map((a) => a.subjectId).toSet();
    final rawMyUnitIds = myAssigns.map((a) => a.academicUnitId).toSet();
    final expandedMyUnitIds = AcademicUnitSorter.expandAssignedUnitIds(
      directUnitIds: rawMyUnitIds,
      allUnits: allUnits,
    );

    // STRICT TEACHER ISOLATION: Teachers can ONLY create exams for subjects and classes assigned to them!
    final allowedSubjects = widget.canManageAllExams
        ? allSubjects
        : allSubjects.where((sb) => mySubjectIds.contains(sb.id)).toList();
    final allowedUnits = widget.canManageAllExams
        ? allUnits.where((u) => u.unitLevel != 'stage').toList()
        : allUnits.where((u) => u.unitLevel != 'stage' && expandedMyUnitIds.contains(u.id)).toList();

    if (!widget.canManageAllExams && (allowedSubjects.isEmpty || allowedUnits.isEmpty) && existing == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.t(
              'لم يتم تكليفك بمادة وصف دراسي بعد — تواصل مع إدارة المدرسة لتحديد موادك وصفوفك.',
              'No subjects/classes assigned to you yet — please contact school administration.',
            )),
          ),
        );
      }
      return;
    }

    final bankItems = await ref
        .read(questionBankRepositoryProvider)
        .watchQuestions(
          widget.institutionId,
          createdByIds: widget.canManageAllExams ? null : myIds,
          allowedSubjectNames: widget.canManageAllExams
              ? null
              : allowedSubjects.map((sb) => sb.name).toSet(),
        )
        .first;
    if (!mounted) return;

    final subjectNames = allowedSubjects.map((sb) => sb.name).toSet().toList();
    String? selectedSubjectName = existing?.subjectName ?? presetSubjectName;
    if (selectedSubjectName == null && subjectNames.isNotEmpty) {
      selectedSubjectName = subjectNames.first;
    } else if (selectedSubjectName != null &&
        subjectNames.isNotEmpty &&
        !subjectNames.contains(selectedSubjectName)) {
      subjectNames.insert(0, selectedSubjectName);
    }

    final titleCtrl = TextEditingController(
      text: existing?.title ?? presetTitle ?? s.t('الاختبار النصفي', 'Midterm Exam'),
    );
    final subjectCtrl = TextEditingController(
      text: selectedSubjectName ?? s.t('الرياضيات', 'Mathematics'),
    );
    final dateCtrl = TextEditingController(
      text: existing?.examDateIso ?? DateTime.now().toIso8601String().substring(0, 10),
    );
    final importCountCtrl = TextEditingController(text: '20');

    String? selectedUnitId = existing?.academicUnitId ?? presetAcademicUnitId;
    // Teachers MUST bind their exam to an assigned class/section (never null "عام")
    if (!widget.canManageAllExams &&
        allowedUnits.isNotEmpty &&
        (selectedUnitId == null || !allowedUnits.any((u) => u.id == selectedUnitId))) {
      selectedUnitId = allowedUnits.first.id;
    }

    final identityMode = existing?.defaultIdentityMode ?? SheetIdentityMode.studentIdBubbleGrid;
    var showAllQuestionTexts = existing != null &&
        existing.answerKeyForVersion('A').any((q) => q.questionText.trim().isNotEmpty);
    final expandedRowIndices = <int>{};
    var autoSyncNewQuestionsToBank = true;
    var isSaving = false;

    // If launched directly from a Period Question Bank group, pre-load full questions + options!
    final presetMatchedBank =
        (existing == null && presetGroupTopic != null && presetGroupTopic.trim().isNotEmpty)
            ? bankItems
                .where((q) => (q.topic?.trim() ?? '') == presetGroupTopic.trim())
                .take(50)
                .toList()
            : bankItems.take(0).toList();

    final initialBuilt = existing != null
        ? ExamSectionBuilder.fromExistingSpecs(existing.answerKeyForVersion('A'))
        : (presetMatchedBank.isNotEmpty
            ? ExamSectionBuilder.fromExistingSpecs([
                for (var i = 0; i < presetMatchedBank.length; i++)
                  presetMatchedBank[i].toSheetQuestionSpec(i + 1),
              ])
            : (
                sections: ExamSectionBuilder.defaultSections(),
                rows: ExamSectionBuilder.synchronizeRows(
                  sections: ExamSectionBuilder.defaultSections(),
                  previousRows: const <ExamQuestionRowDraft>[],
                ),
              ));
    var sections = List<ExamSectionDraft>.from(initialBuilt.sections);
    var rows = List<ExamQuestionRowDraft>.from(initialBuilt.rows);
    if (presetMatchedBank.isNotEmpty) {
      showAllQuestionTexts = true;
    }
    String? bankImportNotice = presetMatchedBank.isNotEmpty
        ? s.t(
            'تم تحميل ${presetMatchedBank.length} سؤالاً بنصوصها وخياراتها من بنك «$presetGroupTopic» ✓',
            'Auto-loaded ${presetMatchedBank.length} question(s) with text & options from "$presetGroupTopic" ✓',
          )
        : null;

    String fmtNum(double v) => v == v.roundToDouble() ? '${v.toInt()}' : '$v';

    Future<void> pickSpecificQuestionsFromBank(
      BuildContext dlgCtx,
      List<QuestionItemEntity> matchingBank,
      void Function(void Function()) setDlg,
    ) async {
      final selectedIds = <String>{
        for (final r in rows)
          if (r.sourceQuestionId != null && r.sourceQuestionId!.isNotEmpty) r.sourceQuestionId!,
      };
      String filterQ = '';
      final chosen = await showDialog<List<QuestionItemEntity>>(
        context: dlgCtx,
        builder: (pickCtx) => StatefulBuilder(
          builder: (pickCtx, setPick) {
            final normFilter = AcademicUnitSorter.normalizeArabic(filterQ);
            final visible = matchingBank.where((item) {
              if (normFilter.isEmpty) return true;
              final hay = AcademicUnitSorter.normalizeArabic(
                '${item.questionText} ${item.topic ?? ""}',
              );
              return hay.contains(normFilter);
            }).toList();
            return AlertDialog(
              title: Text(
                s.t(
                  'اختيار أسئلة للاختبار (${selectedIds.length} محددة / بحد أقصى 50)',
                  'Select Questions (${selectedIds.length} / max 50)',
                ),
              ),
              content: SizedBox(
                width: 600,
                height: 440,
                child: Column(
                  children: [
                    TextField(
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(Icons.search),
                        hintText: s.t('ابحث في نص السؤال أو الوحدة...', 'Search question text or topic...'),
                      ),
                      onChanged: (v) => setPick(() => filterQ = v),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: ListView.builder(
                        itemCount: visible.length,
                        itemBuilder: (_, idx) {
                          final qItem = visible[idx];
                          final checked = selectedIds.contains(qItem.id);
                          return CheckboxListTile(
                            dense: true,
                            value: checked,
                            title: Text(
                              qItem.questionText,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                            ),
                            subtitle: Text(
                              '${qItem.topic ?? s.t("عام", "General")} • '
                              '${qItem.questionType == OmrQuestionType.trueFalse ? s.t("صح/خطأ", "T/F") : s.t("اختيار متعدد", "MCQ")} • '
                              '${qItem.marks} ${s.t("درجة", "pts")}',
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            onChanged: (val) {
                              setPick(() {
                                if (val == true) {
                                  if (selectedIds.length < ExamSectionBuilder.maxOmrQuestions) {
                                    selectedIds.add(qItem.id);
                                  }
                                } else {
                                  selectedIds.remove(qItem.id);
                                }
                              });
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(pickCtx).pop(),
                  child: Text(s.cancel),
                ),
                FilledButton(
                  onPressed: selectedIds.isEmpty
                      ? null
                      : () {
                          final picked = matchingBank.where((q) => selectedIds.contains(q.id)).toList();
                          Navigator.of(pickCtx).pop(picked);
                        },
                  child: Text(s.t('اعتماد الأسئلة المحددة', 'Apply Selected')),
                ),
              ],
            );
          },
        ),
      );
      if (chosen != null && chosen.isNotEmpty) {
        final specs = List<SheetQuestionSpec>.generate(
          chosen.length,
          (i) => chosen[i].toSheetQuestionSpec(i + 1),
        );
        final rebuilt = ExamSectionBuilder.fromExistingSpecs(specs);
        setDlg(() {
          sections = List<ExamSectionDraft>.from(rebuilt.sections);
          rows = List<ExamQuestionRowDraft>.from(rebuilt.rows);
          showAllQuestionTexts = true;
          bankImportNotice = s.t(
            'تم إدراج ${rows.length} سؤالاً بنصوصها وخياراتها في الاختبار ✓',
            'Inserted ${rows.length} question(s) with text & options ✓',
          );
        });
      }
    }

    Future<void> importQuestionsDirectlyFromFile(
      BuildContext dlgCtx,
      void Function(void Function()) setDlg,
    ) async {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['xlsx', 'csv', 'txt'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      try {
        final pf = picked.files.single;
        Uint8List? bytes = pf.bytes;
        if (bytes == null && pf.path != null) {
          bytes = await File(pf.path!).readAsBytes();
        }
        if (bytes == null) return;
        final drafts = DriftQuestionBankRepository.parseQuestionsFile(bytes)
            .take(ExamSectionBuilder.maxOmrQuestions)
            .toList();
        if (drafts.isEmpty) return;
        final specs = List<SheetQuestionSpec>.generate(
          drafts.length,
          (i) => SheetQuestionSpec(
            questionNumber: i + 1,
            type: drafts[i].questionType,
            correctOption: drafts[i].correctOption,
            marks: drafts[i].marks > 0 ? drafts[i].marks : 1.0,
            questionText: drafts[i].questionText,
            options: drafts[i].options,
          ),
        );
        final rebuilt = ExamSectionBuilder.fromExistingSpecs(specs);
        setDlg(() {
          sections = List<ExamSectionDraft>.from(rebuilt.sections);
          rows = List<ExamQuestionRowDraft>.from(rebuilt.rows);
          showAllQuestionTexts = true;
          bankImportNotice = s.t(
            'تم استيراد ${rows.length} سؤالاً من الملف مباشرة إلى هذا الاختبار ✓',
            'Imported ${rows.length} question(s) from file directly into this exam ✓',
          );
        });
      } catch (e) {
        if (dlgCtx.mounted) {
          ScaffoldMessenger.of(dlgCtx).showSnackBar(
            SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
          );
        }
      }
    }

    Future<void> performSave({
      required BuildContext dlgCtx,
      required void Function(void Function()) setDlg,
      required bool submitToSchool,
    }) async {
      if (isSaving) return;
      if (titleCtrl.text.trim().isEmpty || subjectCtrl.text.trim().isEmpty) return;
      if (!widget.canManageAllExams && (selectedUnitId == null || selectedUnitId!.isEmpty)) {
        ScaffoldMessenger.of(dlgCtx).showSnackBar(
          SnackBar(
            content: Text(s.t('يرجى تحديد الصف أو الشعبة للاختبار.', 'Please select the class/section.')),
          ),
        );
        return;
      }

      setDlg(() => isSaving = true);
      try {
        final qBankRepo = ref.read(questionBankRepositoryProvider);
        final authoredRows = List<ExamQuestionRowDraft>.from(rows);

        // Optionally persist newly typed in-exam questions into the teacher's Question Bank so nothing is typed twice!
        if (autoSyncNewQuestionsToBank) {
          for (var idx = 0; idx < authoredRows.length; idx++) {
            final r = authoredRows[idx];
            if (r.questionText.trim().isNotEmpty &&
                (r.sourceQuestionId == null || r.sourceQuestionId!.isEmpty)) {
              final savedQ = await qBankRepo.upsertQuestion(
                institutionId: widget.institutionId,
                createdBy: existing?.createdBy ?? widget.userId,
                subjectName: subjectCtrl.text.trim(),
                topic: titleCtrl.text.trim(),
                questionText: r.questionText.trim(),
                questionType: r.type,
                options: r.type == OmrQuestionType.trueFalse
                    ? const <String>['صحيح', 'خطأ']
                    : List<String>.generate(
                        4,
                        (oIdx) => oIdx < r.options.length ? r.options[oIdx].trim() : '',
                      ),
                correctOption: r.correctOption,
                marks: r.marks,
              );
              authoredRows[idx] = r.copyWith(sourceQuestionId: savedQ.id);
            }
          }
        }

        final keySpecs = ExamSectionBuilder.toSheetQuestionSpecs(authoredRows);
        final mergedVersions = <String, List<SheetQuestionSpec>>{
          if (existing != null) ...existing.answerKeysByVersion,
          'A': keySpecs,
        };

        final targetStatus = submitToSchool
            ? 'submitted_to_school'
            : (existing?.status ?? (widget.canManageAllExams ? 'published' : 'draft'));

        final savedExam = await ref.read(examRepositoryProvider).upsertExam(
              id: existing?.id,
              institutionId: widget.institutionId,
              academicUnitId: selectedUnitId,
              createdBy: existing?.createdBy ?? widget.userId,
              title: titleCtrl.text.trim(),
              subjectName: subjectCtrl.text.trim(),
              examDateIso: dateCtrl.text.trim().isEmpty
                  ? DateTime.now().toIso8601String().substring(0, 10)
                  : dateCtrl.text.trim(),
              answerKeysByVersion: mergedVersions,
              defaultIdentityMode: identityMode,
              status: targetStatus,
            );

        // If this existing exam already had generated Form Snapshots (A/B/C/D), refresh them immediately
        // so edits to questions/options/keys/marks never get ignored by stale snapshots!
        if (existing != null) {
          final existingSnaps = await s2Repo
              .watchExamVersionSnapshots(widget.institutionId, examId: savedExam.id)
              .first;
          if (existingSnaps.isNotEmpty) {
            final bankById = <String, QuestionItemEntity>{for (final b in bankItems) b.id: b};
            final sourceMaps = _buildSourceQuestionMapsFromSpecs(keySpecs, bankById);
            await s2Repo.generateMultipleLockedExamVersions(
              institutionId: widget.institutionId,
              examId: savedExam.id,
              sourceQuestions: sourceMaps,
              versionCount: existingSnaps.length.clamp(1, 4),
              actorUserId: widget.userId,
            );
          }
        }

        if (dlgCtx.mounted) Navigator.of(dlgCtx).pop(true);
      } catch (e) {
        setDlg(() => isSaving = false);
        if (dlgCtx.mounted) {
          ScaffoldMessenger.of(dlgCtx).showSnackBar(
            SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
          );
        }
      }
    }

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final totalQ = rows.length;
          final totalMarks = ExamSectionBuilder.computeTotalMarks(rows);
          final authoredCount = rows.where((r) => r.questionText.trim().isNotEmpty).length;
          final matchingBank = bankItems.where((q) {
            final subj = subjectCtrl.text.trim().toLowerCase();
            return subj.isEmpty || q.subjectName.trim().toLowerCase() == subj;
          }).toList();

          void syncFromSections() {
            rows = ExamSectionBuilder.synchronizeRows(
              sections: sections,
              previousRows: rows,
            );
          }

          return AlertDialog(
            title: Text(existing == null
                ? s.t('إعداد الاختبار والأسئلة ومفتاح الإجابة', 'Create Exam, Questions & Answer Key')
                : s.t('تعديل الاختبار والأسئلة ومفتاح الإجابة', 'Edit Exam, Questions & Answer Key')),
            content: SizedBox(
              width: 720,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Live Summary Pill
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: SeasTheme.navyPrimary.withAlpha(18),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        alignment: WrapAlignment.spaceBetween,
                        children: [
                          Text(
                            s.t('إجمالي الأسئلة: $totalQ / 50', 'Total Questions: $totalQ / 50'),
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                          Text(
                            s.t(
                              'أسئلة بنص كامل للطباعة: $authoredCount / $totalQ',
                              'Questions with text: $authoredCount / $totalQ',
                            ),
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                          ),
                          Text(
                            s.t('الدرجة الكلية: ${fmtNum(totalMarks)} درجة', 'Total Marks: ${fmtNum(totalMarks)}'),
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                              color: SeasTheme.tealSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: titleCtrl,
                            decoration: InputDecoration(labelText: s.t('عنوان الاختبار *', 'Exam Title *')),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: dateCtrl,
                            readOnly: true,
                            decoration: InputDecoration(
                              labelText: s.t('تاريخ الاختبار', 'Exam Date'),
                              suffixIcon: const Icon(Icons.calendar_today_outlined, size: 17),
                            ),
                            onTap: () async {
                              final initial = DateTime.tryParse(dateCtrl.text) ?? DateTime.now();
                              final picked = await showDatePicker(
                                context: ctx,
                                initialDate: initial,
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2040),
                              );
                              if (picked != null) {
                                setDlg(() => dateCtrl.text = picked.toIso8601String().substring(0, 10));
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: subjectNames.isNotEmpty
                              ? SeasSearchableSelect<String>(
                                  labelText: s.t('المادة الدراسية *', 'Subject *'),
                                  value: selectedSubjectName,
                                  options: [
                                    for (final name in subjectNames)
                                      SeasSelectOption<String>(value: name, label: name),
                                  ],
                                  onChanged: (v) {
                                    if (v != null) {
                                      setDlg(() {
                                        selectedSubjectName = v;
                                        subjectCtrl.text = v;
                                      });
                                    }
                                  },
                                )
                              : TextField(
                                  controller: subjectCtrl,
                                  decoration: InputDecoration(labelText: s.t('المادة الدراسية *', 'Subject *')),
                                ),
                        ),
                        if (allowedUnits.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Expanded(
                            child: SeasSearchableSelect<String?>(
                              labelText: widget.canManageAllExams
                                  ? s.t('الصف / الشعبة', 'Class / Section')
                                  : s.t('الصف / الشعبة *', 'Class / Section *'),
                              value: allowedUnits.any((u) => u.id == selectedUnitId)
                                  ? selectedUnitId
                                  : (widget.canManageAllExams ? null : allowedUnits.first.id),
                              options: [
                                if (widget.canManageAllExams)
                                  SeasSelectOption<String?>(
                                    value: null,
                                    label: s.t('عام لجميع الصفوف', 'General'),
                                  ),
                                for (final u in allowedUnits)
                                  SeasSelectOption<String?>(value: u.id, label: u.name),
                              ],
                              onChanged: (v) => setDlg(() => selectedUnitId = v),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 10),

                    // Direct Question Import & Bank Selection Toolbar
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: SeasTheme.tealSecondary.withAlpha(18),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: SeasTheme.tealSecondary.withAlpha(70)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            bankImportNotice ??
                                s.t(
                                  'إدراج الأسئلة: يمكنك كتابة الأسئلة مباشرة أدناه، أو استيراد ملف Excel/CSV، أو السحب من بنك المادة (${matchingBank.length} سؤالاً متاحاً).',
                                  'Author questions below, import an Excel/CSV file directly, or pull from your subject bank (${matchingBank.length} available).',
                                ),
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              OutlinedButton.icon(
                                onPressed: () => unawaited(importQuestionsDirectlyFromFile(ctx, setDlg)),
                                icon: const Icon(Icons.upload_file_outlined, size: 17),
                                label: Text(s.t('استيراد أسئلة Excel / CSV', 'Import Excel / CSV')),
                              ),
                              if (matchingBank.isNotEmpty) ...[
                                OutlinedButton.icon(
                                  onPressed: () =>
                                      unawaited(pickSpecificQuestionsFromBank(ctx, matchingBank, setDlg)),
                                  icon: const Icon(Icons.checklist_rtl, size: 17),
                                  label: Text(s.t('اختيار أسئلة محددة من البنك', 'Pick from Bank')),
                                ),
                                SizedBox(
                                  width: 68,
                                  child: TextField(
                                    controller: importCountCtrl,
                                    keyboardType: TextInputType.number,
                                    decoration: InputDecoration(
                                      isDense: true,
                                      labelText: s.t('العدد', 'Count'),
                                    ),
                                  ),
                                ),
                                FilledButton.tonalIcon(
                                  onPressed: () {
                                    final wanted =
                                        (int.tryParse(importCountCtrl.text.trim()) ?? 20).clamp(1, 50);
                                    final picked = matchingBank.take(wanted).toList();
                                    final specs = List<SheetQuestionSpec>.generate(
                                      picked.length,
                                      (i) => picked[i].toSheetQuestionSpec(i + 1),
                                    );
                                    final rebuilt = ExamSectionBuilder.fromExistingSpecs(specs);
                                    setDlg(() {
                                      sections = List<ExamSectionDraft>.from(rebuilt.sections);
                                      rows = List<ExamQuestionRowDraft>.from(rebuilt.rows);
                                      showAllQuestionTexts = true;
                                      bankImportNotice = s.t(
                                        'تم سحب ${rows.length} سؤالاً بنصوصها ودرجاتها من بنك المادة ✓',
                                        'Pulled ${rows.length} question(s) with text & marks ✓',
                                      );
                                    });
                                  },
                                  icon: const Icon(Icons.auto_awesome, size: 16),
                                  label: Text(s.t('سحب تلقائي', 'Auto Pull')),
                                ),
                              ],
                              FilterChip(
                                label: Text(
                                  s.t(
                                    'كتابة / تعديل نصوص الأسئلة والخيارات',
                                    'Show & Edit Question Texts',
                                  ),
                                  style: const TextStyle(fontSize: 12),
                                ),
                                selected: showAllQuestionTexts,
                                onSelected: (v) => setDlg(() => showAllQuestionTexts = v),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),

                    // Flexible Sections Builder ("فقرات الاختبار")
                    const Divider(height: 22),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            s.t('فقرات الاختبار (خصّص عدد الأسئلة والدرجة لكل فقرة):',
                                'Exam Sections (Custom count & marks per section):'),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton.icon(
                          onPressed: totalQ >= ExamSectionBuilder.maxOmrQuestions
                              ? null
                              : () {
                                  setDlg(() {
                                    final rem = ExamSectionBuilder.maxOmrQuestions - totalQ;
                                    sections.add(
                                      ExamSectionDraft(
                                        title: 'الفقرة ${sections.length + 1}',
                                        type: OmrQuestionType.mcq,
                                        questionCount: rem >= 5 ? 5 : rem,
                                        marksPerQuestion: 1.0,
                                      ),
                                    );
                                    syncFromSections();
                                  });
                                },
                          icon: const Icon(Icons.add_circle_outline, size: 18),
                          label: Text(s.t('إضافة فقرة', 'Add Section')),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    for (var sIdx = 0; sIdx < sections.length; sIdx++)
                      Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Chip(
                                visualDensity: VisualDensity.compact,
                                label: Text(
                                  s.t('الفقرة ${sIdx + 1}', 'Sec ${sIdx + 1}'),
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                                ),
                              ),
                              DropdownButton<OmrQuestionType>(
                                value: sections[sIdx].type,
                                underline: const SizedBox.shrink(),
                                items: [
                                  DropdownMenuItem<OmrQuestionType>(
                                    value: OmrQuestionType.trueFalse,
                                    child: Text(
                                      s.t('صح / خطأ', 'True / False'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  DropdownMenuItem<OmrQuestionType>(
                                    value: OmrQuestionType.mcq,
                                    child: Text(
                                      s.t('اختيار متعدد', 'MCQ (4)'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                                onChanged: (v) {
                                  if (v == null) return;
                                  setDlg(() {
                                    sections[sIdx] = sections[sIdx].copyWith(type: v);
                                    syncFromSections();
                                  });
                                },
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(s.t('الأسئلة:', 'Qty:'), style: const TextStyle(fontSize: 12)),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(Icons.remove_circle_outline, size: 18),
                                    onPressed: sections[sIdx].questionCount <= 1
                                        ? null
                                        : () => setDlg(() {
                                              sections[sIdx] = sections[sIdx].copyWith(
                                                questionCount: sections[sIdx].questionCount - 1,
                                              );
                                              syncFromSections();
                                            }),
                                  ),
                                  Text(
                                    '${sections[sIdx].questionCount}',
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(Icons.add_circle_outline, size: 18),
                                    onPressed: totalQ >= ExamSectionBuilder.maxOmrQuestions
                                        ? null
                                        : () => setDlg(() {
                                              sections[sIdx] = sections[sIdx].copyWith(
                                                questionCount: sections[sIdx].questionCount + 1,
                                              );
                                              syncFromSections();
                                            }),
                                  ),
                                ],
                              ),
                              SizedBox(
                                width: 112,
                                child: TextFormField(
                                  key: ValueKey<String>('sec_mark_$sIdx'),
                                  initialValue: fmtNum(sections[sIdx].marksPerQuestion),
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                  decoration: InputDecoration(
                                    isDense: true,
                                    labelText: s.t('درجة السؤال', 'Mark/Q'),
                                  ),
                                  onChanged: (val) {
                                    final parsed = double.tryParse(val.trim());
                                    if (parsed != null && parsed > 0) {
                                      setDlg(() {
                                        sections[sIdx] = sections[sIdx].copyWith(marksPerQuestion: parsed);
                                        syncFromSections();
                                      });
                                    }
                                  },
                                ),
                              ),
                              Text(
                                '= ${fmtNum(sections[sIdx].questionCount * sections[sIdx].marksPerQuestion)}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                  color: SeasTheme.tealSecondary,
                                ),
                              ),
                              if (sections.length > 1)
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  tooltip: s.t('حذف الفقرة', 'Remove Section'),
                                  icon: const Icon(Icons.delete_outline, size: 18, color: SeasTheme.dangerRed),
                                  onPressed: () => setDlg(() {
                                    sections.removeAt(sIdx);
                                    syncFromSections();
                                  }),
                                ),
                            ],
                          ),
                        ),
                      ),

                    // Per-Question Answer Key, Marks & Optional In-Exam Question Text/Choices Editor
                    const Divider(height: 20),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            s.t(
                              'مفتاح الإجابة ونص ودرجة كل سؤال (اضغط أيقونة القلم لإدخال نص السؤال وخياراته لطباعة ورقة الأسئلة):',
                              'Answer Key, Marks & Printable Question Text:',
                            ),
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                    if (showAllQuestionTexts || expandedRowIndices.isNotEmpty)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: autoSyncNewQuestionsToBank,
                        onChanged: (v) => setDlg(() => autoSyncNewQuestionsToBank = v ?? true),
                        title: Text(
                          s.t(
                            'حفظ الأسئلة المكتوبة هنا تلقائياً في بنك أسئلة المادة لعدم إدخالها مرتين',
                            'Automatically save newly typed questions into Subject Question Bank',
                          ),
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    const SizedBox(height: 8),
                    for (var i = 0; i < rows.length; i++)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: rows[i].questionText.trim().isNotEmpty
                                ? SeasTheme.tealSecondary.withAlpha(90)
                                : Colors.black12,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                SizedBox(
                                  width: 72,
                                  child: Text(
                                    'س ${(i + 1).toString().padLeft(2, '0')} (ف${rows[i].sectionIndex + 1})',
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                                  ),
                                ),
                                Expanded(
                                  child: Wrap(
                                    spacing: 5,
                                    children: [
                                      for (final opt in (rows[i].type == OmrQuestionType.trueFalse
                                          ? const [('T', 'ص'), ('F', 'خ')]
                                          : const [('1', '1'), ('2', '2'), ('3', '3'), ('4', '4')]))
                                        ChoiceChip(
                                          visualDensity: VisualDensity.compact,
                                          label: Text(opt.$2),
                                          selected: rows[i].correctOption == opt.$1,
                                          onSelected: (_) => setDlg(() {
                                            rows[i] = rows[i].copyWith(correctOption: opt.$1);
                                          }),
                                        ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  tooltip: s.t('كتابة نص السؤال والخيارات', 'Edit Question Text & Choices'),
                                  icon: Icon(
                                    rows[i].questionText.trim().isNotEmpty
                                        ? Icons.article
                                        : Icons.edit_note_outlined,
                                    size: 19,
                                    color: rows[i].questionText.trim().isNotEmpty
                                        ? SeasTheme.tealSecondary
                                        : SeasTheme.navyPrimary,
                                  ),
                                  onPressed: () => setDlg(() {
                                    if (expandedRowIndices.contains(i)) {
                                      expandedRowIndices.remove(i);
                                    } else {
                                      expandedRowIndices.add(i);
                                    }
                                  }),
                                ),
                                SizedBox(
                                  width: 76,
                                  child: TextFormField(
                                    key: ValueKey<String>(
                                      'q_mark_${rows[i].sectionIndex}_${rows[i].indexInSection}_${rows[i].hasCustomMark ? "custom" : sections[rows[i].sectionIndex].marksPerQuestion}',
                                    ),
                                    initialValue: fmtNum(rows[i].marks),
                                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                    decoration: InputDecoration(
                                      isDense: true,
                                      labelText: s.t('درجة', 'Pts'),
                                      contentPadding:
                                          const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                    ),
                                    onChanged: (val) {
                                      final parsed = double.tryParse(val.trim());
                                      if (parsed != null && parsed > 0) {
                                        setDlg(() {
                                          rows[i] = rows[i].copyWith(marks: parsed, hasCustomMark: true);
                                        });
                                      }
                                    },
                                  ),
                                ),
                              ],
                            ),
                            if (showAllQuestionTexts || expandedRowIndices.contains(i)) ...[
                              const SizedBox(height: 6),
                              TextFormField(
                                key: ValueKey<String>('q_txt_${i}_${rows[i].sourceQuestionId ?? "manual"}'),
                                initialValue: rows[i].questionText,
                                maxLines: 2,
                                decoration: InputDecoration(
                                  isDense: true,
                                  labelText: s.t('نص السؤال ${i + 1}', 'Question ${i + 1} Text'),
                                ),
                                onChanged: (val) {
                                  rows[i] = rows[i].copyWith(questionText: val);
                                },
                              ),
                              if (rows[i].type == OmrQuestionType.mcq) ...[
                                const SizedBox(height: 6),
                                Row(
                                  children: [
                                    for (var oIdx = 0; oIdx < 4; oIdx++) ...[
                                      if (oIdx > 0) const SizedBox(width: 6),
                                      Expanded(
                                        child: TextFormField(
                                          key: ValueKey<String>(
                                            'q_opt_${i}_${oIdx}_${rows[i].sourceQuestionId ?? "manual"}',
                                          ),
                                          initialValue:
                                              oIdx < rows[i].options.length ? rows[i].options[oIdx] : '',
                                          decoration: InputDecoration(
                                            isDense: true,
                                            labelText: s.t('خيار ${oIdx + 1}', 'Opt ${oIdx + 1}'),
                                          ),
                                          onChanged: (val) {
                                            final nextOpts = List<String>.generate(
                                              4,
                                              (k) => k == oIdx
                                                  ? val
                                                  : (k < rows[i].options.length ? rows[i].options[k] : ''),
                                            );
                                            rows[i] = rows[i].copyWith(options: nextOpts);
                                          },
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ] else if (rows[i].questionText.trim().isNotEmpty) ...[
                              Padding(
                                padding: const EdgeInsets.only(top: 2, right: 4, left: 4),
                                child: Text(
                                  rows[i].questionText.trim(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 11.5, color: Colors.black54),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: isSaving ? null : () => Navigator.of(ctx).pop(false),
                child: Text(s.cancel),
              ),
              if (!widget.canManageAllExams)
                FilledButton.tonalIcon(
                  onPressed: (rows.isEmpty || isSaving)
                      ? null
                      : () => unawaited(
                            performSave(dlgCtx: ctx, setDlg: setDlg, submitToSchool: true),
                          ),
                  icon: const Icon(Icons.send_outlined, size: 17),
                  label: Text(
                    s.t('حفظ ورفع للإدارة للطباعة', 'Save & Submit to School for Printing'),
                  ),
                ),
              FilledButton(
                onPressed: (rows.isEmpty || isSaving)
                    ? null
                    : () => unawaited(
                          performSave(dlgCtx: ctx, setDlg: setDlg, submitToSchool: false),
                        ),
                child: Text(
                  isSaving
                      ? s.t('جاري الحفظ...', 'Saving...')
                      : s.t('حفظ الاختبار', 'Save Exam'),
                ),
              ),
            ],
          );
        },
      ),
    );

    titleCtrl.dispose();
    subjectCtrl.dispose();
    dateCtrl.dispose();
    importCountCtrl.dispose();

    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t('تم حفظ الاختبار والأسئلة ومفتاح الإجابة بنجاح ✓', 'Exam & questions saved ✓')),
        ),
      );
    }
  }

  Future<void> _submitExamToSchoolForPrinting(ExamEntity exam) async {
    final s = SeasStrings.of(context);
    try {
      await ref.read(examRepositoryProvider).upsertExam(
            id: exam.id,
            institutionId: exam.institutionId,
            academicUnitId: exam.academicUnitId,
            createdBy: exam.createdBy ?? widget.userId,
            title: exam.title,
            subjectName: exam.subjectName,
            examDateIso: exam.examDateIso,
            answerKeysByVersion: exam.answerKeysByVersion,
            defaultIdentityMode: exam.defaultIdentityMode,
            status: 'submitted_to_school',
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              s.t(
                'تم رفع الاختبار لإدارة المدرسة لتوزيع النماذج وطباعة أوراق الأسئلة والإجابة ✓',
                'Exam submitted to school administration for model distribution & printing ✓',
              ),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
        );
      }
    }
  }

  Future<void> _generateLockedVersionsDialog(ExamEntity exam) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    var versionCount = 2;
    var isLocking = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text('${s.t("توليد وتوزيع نماذج الاختبار", "Generate & Distribute Exam Forms")} — ${exam.title}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                s.t(
                  'سيتم خلط ترتيب الأسئلة تلقائياً لكل نموذج (A, B, C, D) مع مطابقة 100% بين ورقة الأسئلة وورقة الإجابة OMR ومفتاح التصحيح الآلي.',
                  'Automatically shuffles questions per form (A–D) keeping Question Paper, OMR Answer Sheet, and Auto-Grading Key 100% aligned.',
                ),
                style: const TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment<int>(value: 1, label: Text('A')),
                  ButtonSegment<int>(value: 2, label: Text('A, B')),
                  ButtonSegment<int>(value: 3, label: Text('A, B, C')),
                  ButtonSegment<int>(value: 4, label: Text('A–D')),
                ],
                selected: <int>{versionCount},
                onSelectionChanged: (sel) => setDlg(() => versionCount = sel.first),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: isLocking ? null : () => Navigator.of(ctx).pop(),
              child: Text(s.cancel),
            ),
            FilledButton.icon(
              onPressed: isLocking
                  ? null
                  : () async {
                      setDlg(() => isLocking = true);
                      try {
                        final baseKey = exam.answerKeyForVersion('A');
                        final bankItems = await ref
                            .read(questionBankRepositoryProvider)
                            .watchQuestions(
                              widget.institutionId,
                              allowedSubjectNames: <String>{exam.subjectName},
                            )
                            .first;
                        final bankById = <String, QuestionItemEntity>{
                          for (final b in bankItems) b.id: b,
                        };
                        final sourceMaps = _buildSourceQuestionMapsFromSpecs(baseKey, bankById);
                        final created = await ref
                            .read(stage2IntegrationRepositoryProvider)
                            .generateMultipleLockedExamVersions(
                              institutionId: widget.institutionId,
                              examId: exam.id,
                              sourceQuestions: sourceMaps,
                              versionCount: versionCount,
                              actorUserId: widget.userId,
                            );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        messenger.showSnackBar(
                          SnackBar(
                            content: Text(
                              s.t(
                                'تم توليد وتثبيت ${created.length} نماذج متطابقة (${created.map((v) => v.versionCode).join(", ")}) للأسئلة والإجابة ✓',
                                'Generated ${created.length} matched form(s) (${created.map((v) => v.versionCode).join(", ")}) ✓',
                              ),
                            ),
                          ),
                        );
                      } catch (e) {
                        setDlg(() => isLocking = false);
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        messenger.showSnackBar(
                          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
                        );
                      }
                    },
              icon: const Icon(Icons.lock_outline),
              label: Text(s.t('توليد وتثبيت النماذج', 'Generate & Lock Forms')),
            ),
          ],
        ),
      ),
    );
  }

  Future<Map<String, List<SheetQuestionSpec>>> _loadVersionKeys(ExamEntity exam) async {
    final map = <String, List<SheetQuestionSpec>>{
      for (final e in exam.answerKeysByVersion.entries) e.key.trim().toUpperCase(): e.value,
    };
    final locked = await ref
        .read(stage2IntegrationRepositoryProvider)
        .watchExamVersionSnapshots(widget.institutionId, examId: exam.id)
        .first;
    final formABySourceId = <String, SheetQuestionSpec>{
      for (final q in exam.answerKeyForVersion('A'))
        if (q.sourceQuestionId != null && q.sourceQuestionId!.isNotEmpty) q.sourceQuestionId!: q,
    };
    for (final snap in locked) {
      final specs = snap.toSheetQuestionSpecs();
      if (specs.isNotEmpty) {
        // Enrich any older snapshot missing `options`/`questionText` from Form A if `sourceQuestionId` matches
        final enriched = specs.map((sp) {
          if (sp.questionText.trim().isNotEmpty && sp.options.isNotEmpty) return sp;
          final fallback = sp.sourceQuestionId != null ? formABySourceId[sp.sourceQuestionId!] : null;
          if (fallback == null) return sp;
          return sp.copyWith(
            questionText: sp.questionText.trim().isNotEmpty ? sp.questionText : fallback.questionText,
            options: sp.options.isNotEmpty ? sp.options : fallback.options,
          );
        }).toList();
        map[snap.versionCode.trim().toUpperCase()] = enriched;
      }
    }
    if (map.isEmpty) {
      map['A'] = exam.answerKeyForVersion('A');
    }
    return map;
  }

  Future<void> _printQuestionPapers(
    ExamEntity exam, {
    required Map<String, AcademicUnitEntity> unitById,
    required Map<String, String> teacherNameById,
    bool perStudent = false,
    Set<String>? teacherExpandedUnitIds,
  }) async {
    setState(() => _generatingPdf = true);
    try {
      final versionKeys = await _loadVersionKeys(exam);
      final sortedCodes = versionKeys.keys.toList()..sort();
      final allUnits = unitById.values.toList();
      final classLabel =
          (exam.academicUnitId != null && unitById[exam.academicUnitId!] != null)
              ? unitById[exam.academicUnitId!]!.name
              : 'عام';
      final teacherLabel = exam.createdBy != null ? teacherNameById[exam.createdBy!] : null;

      List<QuestionPaperPrintEntry> papers;
      if (!perStudent) {
        papers = <QuestionPaperPrintEntry>[
          for (final verCode in sortedCodes)
            QuestionPaperPrintEntry(
              versionCode: verCode,
              questions: versionKeys[verCode]!,
              className: classLabel,
            ),
        ];
      } else {
        final activeStudents = await ref
            .read(studentRepositoryProvider)
            .watchStudents(widget.institutionId, includeArchived: false)
            .first;
        final targetUnitIds = (exam.academicUnitId != null && exam.academicUnitId!.isNotEmpty)
            ? AcademicUnitSorter.expandAssignedUnitIds(
                directUnitIds: <String>{exam.academicUnitId!},
                allUnits: allUnits,
              )
            : null;
        final students = activeStudents.where((st) {
          if (targetUnitIds != null) {
            if (st.academicUnitId == null || !targetUnitIds.contains(st.academicUnitId)) {
              return false;
            }
          }
          if (!widget.canManageAllExams && teacherExpandedUnitIds != null) {
            if (st.academicUnitId == null || !teacherExpandedUnitIds.contains(st.academicUnitId)) {
              return false;
            }
          }
          return true;
        }).toList();

        papers = students.isEmpty
            ? <QuestionPaperPrintEntry>[
                for (final verCode in sortedCodes)
                  QuestionPaperPrintEntry(
                    versionCode: verCode,
                    questions: versionKeys[verCode]!,
                    className: classLabel,
                  ),
              ]
            : List<QuestionPaperPrintEntry>.generate(students.length, (idx) {
                final st = students[idx];
                final verCode = sortedCodes[idx % sortedCodes.length];
                final stClass = (st.academicUnitId != null && unitById[st.academicUnitId!] != null)
                    ? unitById[st.academicUnitId!]!.name
                    : (st.classSection ?? classLabel);
                return QuestionPaperPrintEntry(
                  versionCode: verCode,
                  questions: versionKeys[verCode]!,
                  studentName: st.fullName,
                  academicNumber: st.academicNumber,
                  className: stClass,
                );
              });
      }

      final safeTitle = exam.title.replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), '_');
      final pdfBytes = await ref.read(questionPaperPdfGeneratorProvider).generateQuestionPapersPdf(
            institutionName: widget.institutionName,
            institutionLogoBytes: widget.institutionLogoBytes,
            examTitle: exam.title,
            subjectName: exam.subjectName,
            examDateIso: exam.examDateIso,
            className: classLabel,
            teacherName: teacherLabel,
            papers: papers,
          );
      await Printing.layoutPdf(
        name: 'SEAS_Questions_${safeTitle}_${sortedCodes.join("")}.pdf',
        onLayout: (_) async => pdfBytes,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, SeasStrings.of(context)))),
        );
      }
    } finally {
      if (mounted) setState(() => _generatingPdf = false);
    }
  }

  Future<void> _printGenericSheet(
    ExamEntity exam, {
    required Map<String, AcademicUnitEntity> unitById,
  }) async {
    setState(() => _generatingPdf = true);
    try {
      final versionKeys = await _loadVersionKeys(exam);
      final sortedCodes = versionKeys.keys.toList()..sort();
      final classLabel =
          (exam.academicUnitId != null && unitById[exam.academicUnitId!] != null)
              ? unitById[exam.academicUnitId!]!.name
              : 'عام';
      final pages = <BubbleSheetPageData>[
        for (final verCode in sortedCodes)
          BubbleSheetPageData(
            institutionName: widget.institutionName,
            institutionLogoBytes: widget.institutionLogoBytes,
            examTitle: exam.title,
            subjectName: exam.subjectName,
            academicUnitName: classLabel,
            examDateIso: exam.examDateIso,
            versionCode: verCode,
            identityMode: SheetIdentityMode.studentIdBubbleGrid,
            questions: versionKeys[verCode]!,
          ),
      ];
      final safeTitle = exam.title.replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), '_');
      final pdfBytes = await ref.read(sheetPdfGeneratorProvider).generateBubbleSheetsPdf(
            pages: pages,
            documentTitle: 'SEAS_Sheet_$safeTitle',
          );
      await Printing.layoutPdf(
        name: 'SEAS_${safeTitle}_AnswerSheets_${sortedCodes.join("")}.pdf',
        onLayout: (_) async => pdfBytes,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, SeasStrings.of(context)))),
        );
      }
    } finally {
      if (mounted) setState(() => _generatingPdf = false);
    }
  }

  Future<void> _printBatchQrSheets(
    ExamEntity exam, {
    required Map<String, AcademicUnitEntity> unitById,
    Set<String>? teacherExpandedUnitIds,
  }) async {
    setState(() => _generatingPdf = true);
    try {
      final allUnits = unitById.values.toList();
      final activeStudents = await ref
          .read(studentRepositoryProvider)
          .watchStudents(widget.institutionId, includeArchived: false)
          .first;
      final targetUnitIds = (exam.academicUnitId != null && exam.academicUnitId!.isNotEmpty)
          ? AcademicUnitSorter.expandAssignedUnitIds(
              directUnitIds: <String>{exam.academicUnitId!},
              allUnits: allUnits,
            )
          : null;
      final students = activeStudents.where((st) {
        if (targetUnitIds != null) {
          if (st.academicUnitId == null || !targetUnitIds.contains(st.academicUnitId)) {
            return false;
          }
        }
        if (!widget.canManageAllExams && teacherExpandedUnitIds != null) {
          if (st.academicUnitId == null || !teacherExpandedUnitIds.contains(st.academicUnitId)) {
            return false;
          }
        }
        return true;
      }).toList();

      final versionKeys = await _loadVersionKeys(exam);
      final sortedCodes = versionKeys.keys.toList()..sort();
      final defaultClassLabel =
          (exam.academicUnitId != null && unitById[exam.academicUnitId!] != null)
              ? unitById[exam.academicUnitId!]!.name
              : 'نموذج عام';

      final pages = students.isEmpty
          ? <BubbleSheetPageData>[
              for (final verCode in sortedCodes)
                BubbleSheetPageData(
                  institutionName: widget.institutionName,
                  institutionLogoBytes: widget.institutionLogoBytes,
                  examTitle: exam.title,
                  subjectName: exam.subjectName,
                  academicUnitName: defaultClassLabel,
                  examDateIso: exam.examDateIso,
                  versionCode: verCode,
                  identityMode: SheetIdentityMode.qrCode,
                  qrPayload: QrPayloadSigner.signV3(
                    examId: exam.id,
                    versionCode: verCode,
                    studentCode: '000001',
                  ),
                  studentName: 'نموذج اختبار ($verCode)',
                  studentCode: '000001',
                  questions: versionKeys[verCode]!,
                ),
            ]
          : List<BubbleSheetPageData>.generate(students.length, (idx) {
              final st = students[idx];
              final verCode = sortedCodes[idx % sortedCodes.length];
              final stClass = (st.academicUnitId != null && unitById[st.academicUnitId!] != null)
                  ? unitById[st.academicUnitId!]!.name
                  : (st.classSection ?? defaultClassLabel);
              return BubbleSheetPageData(
                institutionName: widget.institutionName,
                institutionLogoBytes: widget.institutionLogoBytes,
                examTitle: exam.title,
                subjectName: exam.subjectName,
                academicUnitName: stClass,
                examDateIso: exam.examDateIso,
                versionCode: verCode,
                identityMode: SheetIdentityMode.qrCode,
                qrPayload: QrPayloadSigner.signV3(
                  examId: exam.id,
                  versionCode: verCode,
                  studentCode: st.academicNumber,
                ),
                studentName: st.fullName,
                studentCode: st.academicNumber,
                questions: versionKeys[verCode]!,
              );
            });

      final safeTitle = exam.title.replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), '_');
      final pdfBytes = await ref.read(sheetPdfGeneratorProvider).generateBubbleSheetsPdf(
            pages: pages,
            documentTitle: 'SEAS_QR_Batch_$safeTitle',
          );
      await Printing.layoutPdf(
        name: 'SEAS_${safeTitle}_QR_${pages.length}Sheets.pdf',
        onLayout: (_) async => pdfBytes,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, SeasStrings.of(context)))),
        );
      }
    } finally {
      if (mounted) setState(() => _generatingPdf = false);
    }
  }

  Future<void> _openMatchedStudentBatchPrintDialog(
    ExamEntity exam, {
    required Map<String, AcademicUnitEntity> unitById,
    required Map<String, String> teacherNameById,
    Set<String>? teacherExpandedUnitIds,
  }) async {
    final s = SeasStrings.of(context);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          s.t(
            'طباعة دفعة الطلاب المتطابقة (ورقة الأسئلة + ورقة الإجابة)',
            'Matched Student Batch Printing (Questions + OMR Sheets)',
          ),
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Text(
            s.t(
              'يتم توزيع النماذج (A, B, C, D) بالتناوب على طلاب الصف بنفس الترتيب تماماً؛ بحيث يحصل كل طالب على ورقة أسئلة مطابقة لرمز النموذج المطبوع في ورقة إجابته (QR).',
              'Distributes Forms (A–D) deterministically across class students so each student receives the exact Question Paper matching their QR OMR Answer Sheet.',
            ),
            style: const TextStyle(fontSize: 13),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(s.cancel),
          ),
          OutlinedButton.icon(
            onPressed: () {
              Navigator.of(ctx).pop();
              unawaited(
                _printQuestionPapers(
                  exam,
                  unitById: unitById,
                  teacherNameById: teacherNameById,
                  perStudent: true,
                  teacherExpandedUnitIds: teacherExpandedUnitIds,
                ),
              );
            },
            icon: const Icon(Icons.description_outlined, size: 18),
            label: Text(s.t('1. أوراق أسئلة الطلاب (PDF)', '1. Student Question Papers')),
          ),
          FilledButton.icon(
            onPressed: () {
              Navigator.of(ctx).pop();
              unawaited(
                _printBatchQrSheets(
                  exam,
                  unitById: unitById,
                  teacherExpandedUnitIds: teacherExpandedUnitIds,
                ),
              );
            },
            icon: const Icon(Icons.qr_code_2, size: 18),
            label: Text(s.t('2. أوراق الإجابة QR للطلاب (PDF)', '2. Student QR OMR Sheets')),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDeleteExam(ExamEntity exam) async {
    final s = SeasStrings.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('تأكيد حذف الاختبار', 'Confirm Delete Exam')),
        content: Text(
          s.t(
            'هل أنت متأكد من حذف اختبار «${exam.title}»؟',
            'Are you sure you want to delete "${exam.title}"?',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(s.cancel)),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SeasTheme.dangerRed),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(s.t('حذف', 'Delete')),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(examRepositoryProvider).softDeleteExam(exam.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);

    if (!widget.includeQuestionBankTab || _hubTabCtrl == null) {
      return _buildExamsListTab(context, s);
    }

    return Column(
      children: [
        Material(
          color: tokens.cardSurface,
          child: TabBar(
            controller: _hubTabCtrl,
            tabs: [
              Tab(
                icon: const Icon(Icons.assignment_outlined),
                text: s.t('الاختبارات والطباعة المتطابقة', 'Examinations & Matched Printing'),
              ),
              Tab(
                icon: const Icon(Icons.quiz_outlined),
                text: s.t('بنوك الأسئلة (حسب المادة والفترة)', 'Question Banks (By Subject & Cycle)'),
              ),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _hubTabCtrl,
            children: [
              _buildExamsListTab(context, s),
              QuestionBankScreen(
                institutionId: widget.institutionId,
                userId: widget.userId,
                canViewAllTeachers: widget.canViewAllQuestionBanks,
                onCreateExamFromBank: ({
                  required String title,
                  required String subjectName,
                  String? academicUnitId,
                  String? groupTopic,
                }) async {
                  _hubTabCtrl?.animateTo(0);
                  // Prevent duplicate exam creation if an exam with this title + subject already exists!
                  final existingExams = await ref
                      .read(examRepositoryProvider)
                      .watchExams(widget.institutionId)
                      .first;
                  final normTitle = title.trim().toLowerCase();
                  final normSubj = subjectName.trim().toLowerCase();
                  ExamEntity? matched;
                  for (final ex in existingExams) {
                    final ownerOk = widget.canManageAllExams || ex.createdBy == widget.userId;
                    if (ownerOk &&
                        ex.title.trim().toLowerCase() == normTitle &&
                        ex.subjectName.trim().toLowerCase() == normSubj) {
                      matched = ex;
                      break;
                    }
                  }
                  if (!mounted) return;
                  await _openCreateOrEditExamDialog(
                    existing: matched,
                    presetTitle: title,
                    presetSubjectName: subjectName,
                    presetAcademicUnitId: academicUnitId,
                    presetGroupTopic: groupTopic,
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildExamsListTab(BuildContext context, SeasStrings s) {
    final repo = ref.watch(examRepositoryProvider);
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);

    return StreamBuilder<List<AcademicUnitEntity>>(
      stream: instRepo.watchAcademicUnits(widget.institutionId),
      builder: (context, unitSnap) {
        final allUnits = AcademicUnitSorter.sortUnits(unitSnap.data ?? const <AcademicUnitEntity>[]);
        final unitById = <String, AcademicUnitEntity>{for (final u in allUnits) u.id: u};

        return StreamBuilder<List<TeacherProfileEntity>>(
          stream: s2Repo.watchTeacherProfiles(widget.institutionId),
          builder: (context, profSnap) {
            final profiles = profSnap.data ?? const <TeacherProfileEntity>[];
            final myIds = <String>{widget.userId};
            final teacherNameById = <String, String>{};
            for (final tp in profiles) {
              teacherNameById[tp.id] = tp.fullName;
              if (tp.userId != null) teacherNameById[tp.userId!] = tp.fullName;
              if (tp.userId == widget.userId || tp.id == widget.userId) {
                myIds.add(tp.id);
                if (tp.userId != null) myIds.add(tp.userId!);
              }
            }

            return StreamBuilder<List<TeacherAssignmentEntity>>(
              stream: instRepo.watchTeacherAssignments(widget.institutionId),
              builder: (context, assignSnap) {
                final allAssigns = assignSnap.data ?? const <TeacherAssignmentEntity>[];
                final rawMyUnits = allAssigns
                    .where((a) => a.isActive && myIds.contains(a.teacherId))
                    .map((a) => a.academicUnitId)
                    .toSet();
                final expandedMyUnits = AcademicUnitSorter.expandAssignedUnitIds(
                  directUnitIds: rawMyUnits,
                  allUnits: allUnits,
                );

                return StreamBuilder<List<ExamEntity>>(
                  stream: repo.watchExams(widget.institutionId),
                  builder: (context, snapshot) {
                    final rawExams = snapshot.data ?? const <ExamEntity>[];
                    // Teachers see exams linked to their userId or teacherProfileId; School Admins see all.
                    final scopedExams = widget.canManageAllExams
                        ? rawExams
                        : rawExams
                            .where((e) => e.createdBy != null && myIds.contains(e.createdBy))
                            .toList();

                    final incomingCount =
                        scopedExams.where((e) => e.status == 'submitted_to_school').length;
                    final examSubjects = <String>{
                      'الكل',
                      ...scopedExams.map((e) => e.subjectName),
                    }.toList();
                    final activeSubject = examSubjects.contains(_selectedSubjectFilter)
                        ? _selectedSubjectFilter
                        : 'الكل';
                    final q = _searchQuery.trim().toLowerCase();

                    final exams = scopedExams.where((e) {
                      if (_selectedWorkflowFilter == 'SUBMITTED_TO_SCHOOL' &&
                          e.status != 'submitted_to_school') {
                        return false;
                      }
                      if (activeSubject != 'الكل' && e.subjectName != activeSubject) {
                        return false;
                      }
                      if (q.isEmpty) return true;
                      final teacherLabel =
                          (e.createdBy != null ? teacherNameById[e.createdBy!] : '') ?? '';
                      final unitLabel =
                          (e.academicUnitId != null ? unitById[e.academicUnitId!]?.name : '') ?? '';
                      return e.title.toLowerCase().contains(q) ||
                          e.subjectName.toLowerCase().contains(q) ||
                          teacherLabel.toLowerCase().contains(q) ||
                          unitLabel.toLowerCase().contains(q);
                    }).toList();

                    return Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    s.t(
                                      'الاختبارات وأوراق الأسئلة والإجابة (${exams.length})',
                                      'Exams, Question Papers & Answer Sheets (${exams.length})',
                                    ),
                                    style: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                      color: SeasTheme.navyPrimary,
                                    ),
                                  ),
                                  Text(
                                    widget.canManageAllExams
                                        ? s.t(
                                            'استقبال اختبارات المعلمين وتوزيع النماذج (A–D) وطباعة ورقة الأسئلة مطابقةً لورقة الإجابة OMR.',
                                            'Receive teacher exams, generate Models A–D, and print matched Question Papers & OMR Answer Sheets.',
                                          )
                                        : s.t(
                                            'إعداد أسئلة الاختبار ومفتاح الإجابة والدرجات ورفعها لإدارة المدرسة للطباعة.',
                                            'Author exam questions, answer keys & marks and submit to school administration for printing.',
                                          ),
                                    style: const TextStyle(fontSize: 12, color: Colors.black54),
                                  ),
                                ],
                              ),
                              FilledButton.icon(
                                onPressed: () => unawaited(_openCreateOrEditExamDialog()),
                                icon: const Icon(Icons.add_circle_outline),
                                label: Text(s.t('إنشاء اختبار جديد', 'New Exam')),
                                style: FilledButton.styleFrom(backgroundColor: SeasTheme.navyPrimary),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _searchCtrl,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    prefixIcon: const Icon(Icons.search),
                                    hintText: s.t(
                                      'ابحث بعنوان الاختبار أو المادة أو المعلم أو الصف...',
                                      'Search by exam title, subject, teacher, or class...',
                                    ),
                                    suffixIcon: _searchQuery.isEmpty
                                        ? null
                                        : IconButton(
                                            icon: const Icon(Icons.clear),
                                            onPressed: () {
                                              _searchCtrl.clear();
                                              setState(() => _searchQuery = '');
                                            },
                                          ),
                                  ),
                                  onChanged: (v) => setState(() => _searchQuery = v),
                                ),
                              ),
                              if (widget.canManageAllExams && incomingCount > 0) ...[
                                const SizedBox(width: 8),
                                FilterChip(
                                  avatar: const Icon(Icons.print_outlined, size: 16),
                                  label: Text(
                                    s.t(
                                      'بانتظار الطباعة من المعلمين ($incomingCount)',
                                      'Submitted for Print ($incomingCount)',
                                    ),
                                  ),
                                  selected: _selectedWorkflowFilter == 'SUBMITTED_TO_SCHOOL',
                                  onSelected: (sel) => setState(
                                    () => _selectedWorkflowFilter = sel ? 'SUBMITTED_TO_SCHOOL' : 'ALL',
                                  ),
                                ),
                              ],
                            ],
                          ),
                          if (examSubjects.length > 2) ...[
                            const SizedBox(height: 8),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  for (final subj in examSubjects)
                                    Padding(
                                      padding: const EdgeInsetsDirectional.only(end: 6),
                                      child: ChoiceChip(
                                        label: Text(subj),
                                        selected: activeSubject == subj,
                                        onSelected: (_) => setState(() => _selectedSubjectFilter = subj),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                          if (_generatingPdf) ...[
                            const SizedBox(height: 10),
                            const LinearProgressIndicator(),
                          ],
                          const SizedBox(height: 12),
                          Expanded(
                            child: exams.isEmpty
                                ? Center(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(
                                          Icons.assignment_outlined,
                                          size: 56,
                                          color: SeasTheme.tealSecondary,
                                        ),
                                        const SizedBox(height: 10),
                                        Text(
                                          s.t('لا توجد اختبارات بعد', 'No exams yet'),
                                          style:
                                              const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          s.t(
                                            'أنشئ اختبارك الأول بنصوص الأسئلة وفقرات ودرجات مخصّصة لطباعة ورقة الأسئلة وورقة الإجابة القياسية A4.',
                                            'Create your first exam with questions, sections and marks to print matched Question Papers & A4 OMR sheets.',
                                          ),
                                          style: const TextStyle(color: Colors.black54),
                                          textAlign: TextAlign.center,
                                        ),
                                        const SizedBox(height: 12),
                                        FilledButton.icon(
                                          onPressed: () => unawaited(_openCreateOrEditExamDialog()),
                                          icon: const Icon(Icons.add),
                                          label: Text(s.t('إنشاء أول اختبار', 'Create First Exam')),
                                        ),
                                      ],
                                    ),
                                  )
                                : ListView.separated(
                                    itemCount: exams.length,
                                    separatorBuilder: (_, __) => const SizedBox(height: 10),
                                    itemBuilder: (context, idx) {
                                      final exam = exams[idx];
                                      final unitName = (exam.academicUnitId != null &&
                                              unitById[exam.academicUnitId!] != null)
                                          ? unitById[exam.academicUnitId!]!.name
                                          : s.t('عام', 'General');
                                      final teacherName = exam.createdBy != null
                                          ? teacherNameById[exam.createdBy!]
                                          : null;
                                      final hasQuestionStems = exam
                                          .answerKeyForVersion('A')
                                          .any((q) => q.questionText.trim().isNotEmpty);

                                      return Card(
                                        child: Padding(
                                          padding: const EdgeInsets.all(14),
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment: CrossAxisAlignment.start,
                                                      children: [
                                                        Wrap(
                                                          spacing: 8,
                                                          runSpacing: 4,
                                                          crossAxisAlignment: WrapCrossAlignment.center,
                                                          children: [
                                                            Text(
                                                              exam.title,
                                                              style: const TextStyle(
                                                                fontSize: 16,
                                                                fontWeight: FontWeight.bold,
                                                                color: SeasTheme.navyPrimary,
                                                              ),
                                                            ),
                                                            if (exam.status == 'submitted_to_school')
                                                              Container(
                                                                padding: const EdgeInsets.symmetric(
                                                                  horizontal: 8,
                                                                  vertical: 2,
                                                                ),
                                                                decoration: BoxDecoration(
                                                                  color:
                                                                      SeasTheme.warningAmber.withAlpha(30),
                                                                  borderRadius: BorderRadius.circular(12),
                                                                  border: Border.all(
                                                                    color: SeasTheme.warningAmber,
                                                                  ),
                                                                ),
                                                                child: Text(
                                                                  s.t(
                                                                    'وارد من المعلم للطباعة',
                                                                    'Submitted for Print',
                                                                  ),
                                                                  style: const TextStyle(
                                                                    fontSize: 11,
                                                                    fontWeight: FontWeight.bold,
                                                                    color: Color(0xFF92400E),
                                                                  ),
                                                                ),
                                                              ),
                                                            if (hasQuestionStems)
                                                              Container(
                                                                padding: const EdgeInsets.symmetric(
                                                                  horizontal: 8,
                                                                  vertical: 2,
                                                                ),
                                                                decoration: BoxDecoration(
                                                                  color: SeasTheme.tealSecondary
                                                                      .withAlpha(24),
                                                                  borderRadius: BorderRadius.circular(12),
                                                                ),
                                                                child: Text(
                                                                  s.t(
                                                                    'شامل ورقة الأسئلة',
                                                                    'Includes Question Paper',
                                                                  ),
                                                                  style: const TextStyle(
                                                                    fontSize: 11,
                                                                    fontWeight: FontWeight.w600,
                                                                    color: SeasTheme.tealSecondary,
                                                                  ),
                                                                ),
                                                              ),
                                                          ],
                                                        ),
                                                        const SizedBox(height: 3),
                                                        Text(
                                                          '${exam.subjectName} • $unitName'
                                                          '${teacherName != null ? " • ${s.t("المعلم", "Teacher")}: $teacherName" : ""}'
                                                          ' • ${exam.questionCount} ${s.t("سؤالاً", "Qs")}'
                                                          ' • ${s.t("الدرجة الكلية", "Total")}: ${exam.totalMarks}'
                                                          ' • ${exam.examDateIso}',
                                                          style: const TextStyle(
                                                            fontSize: 12.5,
                                                            color: Colors.black54,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                  IconButton(
                                                    icon: const Icon(
                                                      Icons.edit_outlined,
                                                      color: SeasTheme.navyPrimary,
                                                    ),
                                                    tooltip: s.t(
                                                      'تعديل الاختبار والأسئلة والدرجات',
                                                      'Edit Exam, Questions & Marks',
                                                    ),
                                                    onPressed: () => unawaited(
                                                      _openCreateOrEditExamDialog(existing: exam),
                                                    ),
                                                  ),
                                                  Icon(
                                                    exam.syncStatus == 'synced'
                                                        ? Icons.cloud_done
                                                        : Icons.cloud_upload_outlined,
                                                    color: exam.syncStatus == 'synced'
                                                        ? SeasTheme.successGreen
                                                        : SeasTheme.warningAmber,
                                                    size: 20,
                                                  ),
                                                  IconButton(
                                                    icon: const Icon(
                                                      Icons.delete_outline,
                                                      color: SeasTheme.dangerRed,
                                                    ),
                                                    tooltip: s.t('حذف الاختبار', 'Delete Exam'),
                                                    onPressed: () => unawaited(_confirmDeleteExam(exam)),
                                                  ),
                                                ],
                                              ),
                                              const SizedBox(height: 8),
                                              StreamBuilder<List<ExamVersionSnapshotEntity>>(
                                                stream: s2Repo.watchExamVersionSnapshots(
                                                  widget.institutionId,
                                                  examId: exam.id,
                                                ),
                                                builder: (context, verSnap) {
                                                  final versions =
                                                      verSnap.data ?? const <ExamVersionSnapshotEntity>[];
                                                  if (versions.isEmpty) return const SizedBox.shrink();
                                                  return Padding(
                                                    padding: const EdgeInsets.only(bottom: 8),
                                                    child: Wrap(
                                                      spacing: 6,
                                                      children: [
                                                        for (final v in versions)
                                                          Chip(
                                                            visualDensity: VisualDensity.compact,
                                                            avatar: Icon(
                                                              v.isLocked
                                                                  ? Icons.lock
                                                                  : Icons.hourglass_top,
                                                              size: 14,
                                                              color: v.isLocked
                                                                  ? SeasTheme.navyPrimary
                                                                  : SeasTheme.warningAmber,
                                                            ),
                                                            label: Text(
                                                              v.isLocked
                                                                  ? s.t(
                                                                      'نموذج ${v.versionCode} (${v.totalMarks.toStringAsFixed(0)} درجة)',
                                                                      'Form ${v.versionCode} (${v.totalMarks.toStringAsFixed(0)} pts)',
                                                                    )
                                                                  : s.t(
                                                                      'نموذج ${v.versionCode} — مسودة',
                                                                      'Form ${v.versionCode} — Draft',
                                                                    ),
                                                            ),
                                                          ),
                                                      ],
                                                    ),
                                                  );
                                                },
                                              ),
                                              Wrap(
                                                spacing: 8,
                                                runSpacing: 8,
                                                children: [
                                                  if (!widget.canManageAllExams &&
                                                      exam.status != 'submitted_to_school')
                                                    FilledButton.icon(
                                                      onPressed: () => unawaited(
                                                        _submitExamToSchoolForPrinting(exam),
                                                      ),
                                                      icon: const Icon(Icons.send_outlined, size: 17),
                                                      label: Text(
                                                        s.t(
                                                          'رفع للإدارة للطباعة',
                                                          'Submit to School for Print',
                                                        ),
                                                      ),
                                                    ),
                                                  if (widget.canManageAllExams)
                                                    FilledButton.icon(
                                                      onPressed: () => unawaited(
                                                        _generateLockedVersionsDialog(exam),
                                                      ),
                                                      icon: const Icon(Icons.layers, size: 18),
                                                      label: Text(
                                                        s.t(
                                                          'توليد النماذج (A–D)',
                                                          'Generate Forms (A–D)',
                                                        ),
                                                      ),
                                                    ),
                                                  FilledButton.tonalIcon(
                                                    onPressed: _generatingPdf
                                                        ? null
                                                        : () => unawaited(
                                                              _printQuestionPapers(
                                                                exam,
                                                                unitById: unitById,
                                                                teacherNameById: teacherNameById,
                                                                teacherExpandedUnitIds: expandedMyUnits,
                                                              ),
                                                            ),
                                                    icon: const Icon(Icons.description_outlined, size: 18),
                                                    label: Text(
                                                      s.t(
                                                        'طباعة ورقة الأسئلة (PDF)',
                                                        'Print Question Paper (PDF)',
                                                      ),
                                                    ),
                                                  ),
                                                  OutlinedButton.icon(
                                                    onPressed: _generatingPdf
                                                        ? null
                                                        : () => unawaited(
                                                              _printGenericSheet(
                                                                exam,
                                                                unitById: unitById,
                                                              ),
                                                            ),
                                                    icon: const Icon(Icons.grid_on, size: 18),
                                                    label: Text(
                                                      s.t(
                                                        'ورقة الإجابة العامة OMR (PDF)',
                                                        'Generic OMR Sheet (PDF)',
                                                      ),
                                                    ),
                                                  ),
                                                  if (widget.canManageAllExams ||
                                                      (exam.academicUnitId != null &&
                                                          expandedMyUnits.contains(exam.academicUnitId)))
                                                    OutlinedButton.icon(
                                                      onPressed: _generatingPdf
                                                          ? null
                                                          : () => unawaited(
                                                                _openMatchedStudentBatchPrintDialog(
                                                                  exam,
                                                                  unitById: unitById,
                                                                  teacherNameById: teacherNameById,
                                                                  teacherExpandedUnitIds: expandedMyUnits,
                                                                ),
                                                              ),
                                                      icon: const Icon(Icons.qr_code_2, size: 18),
                                                      label: Text(
                                                        s.t(
                                                          'طباعة دفعة الطلاب المتطابقة (أسئلة + إجابة)',
                                                          'Matched Student Batch (Questions + QR)',
                                                        ),
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}
