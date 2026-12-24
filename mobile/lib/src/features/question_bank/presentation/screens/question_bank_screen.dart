import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../data/repositories/drift_question_bank_repository.dart';
import '../../domain/entities/question_item_entity.dart';

/// Instructor Question Bank Screen — supports both Manual Question Entry & Automated CSV/TXT Bulk Upload.
class QuestionBankScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String userId;

  const QuestionBankScreen({
    super.key,
    required this.institutionId,
    required this.userId,
  });

  @override
  ConsumerState<QuestionBankScreen> createState() => _QuestionBankScreenState();
}

class _QuestionBankScreenState extends ConsumerState<QuestionBankScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  String _selectedSubject = 'الكل';
  bool _importing = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openCreateQuestionGroupDialog() async {
    final messenger = ScaffoldMessenger.of(context);
    final instRepo = ref.read(institutionalRepositoryProvider);
    final s2Repo = ref.read(stage2IntegrationRepositoryProvider);
    final years = await instRepo.watchAcademicYears(widget.institutionId).first;
    final subjects = await instRepo.watchSubjects(widget.institutionId).first;
    final units = await instRepo.watchAcademicUnits(widget.institutionId).first;
    final teachers = await s2Repo.listTeacherProfiles(widget.institutionId);
    if (!mounted) return;
    if (years.isEmpty || subjects.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(content: Text('أضف سنة دراسية ومادة واحدة على الأقل قبل إنشاء مجموعة أسئلة.')),
      );
      return;
    }

    var yearId = years.first.id;
    var subjectId = subjects.first.id;
    String? unitId = units.isNotEmpty ? units.first.id : null;
    String? teacherProfileId = teachers.isNotEmpty ? teachers.first.id : null;
    final titleCtrl = TextEditingController();
    final periodCtrl = TextEditingController(text: 'الشهر الأول');

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('إنشاء مجموعة أسئلة OMR (MCQ / صح وخطأ فقط)'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: titleCtrl,
                    decoration: const InputDecoration(labelText: 'اسم المجموعة * (مثال: اختبار أكتوبر - الوحدة 1)'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: periodCtrl,
                    decoration: const InputDecoration(labelText: 'الفترة / الشهر'),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: yearId,
                    decoration: const InputDecoration(labelText: 'السنة الدراسية *'),
                    items: [for (final y in years) DropdownMenuItem<String>(value: y.id, child: Text(y.name))],
                    onChanged: (v) {
                      if (v != null) setDlg(() => yearId = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: subjectId,
                    decoration: const InputDecoration(labelText: 'المادة الدراسية *'),
                    items: [for (final sb in subjects) DropdownMenuItem<String>(value: sb.id, child: Text(sb.name))],
                    onChanged: (v) {
                      if (v != null) setDlg(() => subjectId = v);
                    },
                  ),
                  if (units.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      value: unitId,
                      decoration: const InputDecoration(labelText: 'الصف / الشعبة'),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('عام')),
                        for (final u in units) DropdownMenuItem<String?>(value: u.id, child: Text(u.name)),
                      ],
                      onChanged: (v) => setDlg(() => unitId = v),
                    ),
                  ],
                  if (teachers.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      value: teacherProfileId,
                      decoration: const InputDecoration(labelText: 'المعلم المسؤول'),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('مشترك')),
                        for (final t in teachers) DropdownMenuItem<String?>(value: t.id, child: Text(t.fullName)),
                      ],
                      onChanged: (v) => setDlg(() => teacherProfileId = v),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء')),
            FilledButton(
              onPressed: () async {
                if (titleCtrl.text.trim().isEmpty) return;
                await s2Repo.createQuestionGroup(
                  institutionId: widget.institutionId,
                  academicYearId: yearId,
                  academicUnitId: unitId,
                  subjectId: subjectId,
                  teacherProfileId: teacherProfileId,
                  title: titleCtrl.text.trim(),
                  periodLabel: periodCtrl.text.trim(),
                );
                if (ctx.mounted) Navigator.of(ctx).pop();
                messenger.showSnackBar(
                  const SnackBar(content: Text('تم إنشاء مجموعة الأسئلة وربطها بالهيكل الأكاديمي ✓')),
                );
              },
              child: const Text('إنشاء المجموعة'),
            ),
          ],
        ),
      ),
    );
    titleCtrl.dispose();
    periodCtrl.dispose();
  }

  Future<void> _openManualQuestionDialog({QuestionItemEntity? existing}) async {
    final subjectCtrl = TextEditingController(text: existing?.subjectName ?? '');
    final topicCtrl = TextEditingController(text: existing?.topic ?? '');
    final textCtrl = TextEditingController(text: existing?.questionText ?? '');
    final opt1Ctrl = TextEditingController(
      text: existing != null && existing.options.isNotEmpty ? existing.options[0] : '',
    );
    final opt2Ctrl = TextEditingController(
      text: existing != null && existing.options.length > 1 ? existing.options[1] : '',
    );
    final opt3Ctrl = TextEditingController(
      text: existing != null && existing.options.length > 2 ? existing.options[2] : '',
    );
    final opt4Ctrl = TextEditingController(
      text: existing != null && existing.options.length > 3 ? existing.options[3] : '',
    );

    var qType = existing?.questionType ?? OmrQuestionType.mcq;
    var correct = existing?.correctOption ?? '1';
    var marks = existing?.marks ?? 1.0;
    var difficulty = existing?.difficulty ?? 'medium';

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? 'إضافة سؤال يدوياً إلى بنك الأسئلة' : 'تعديل السؤال'),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: subjectCtrl,
                    decoration: const InputDecoration(labelText: 'المادة الدراسية'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: topicCtrl,
                    decoration: const InputDecoration(labelText: 'الوحدة / الموضوع (اختياري)'),
                  ),
                  const SizedBox(height: 10),
                  SegmentedButton<OmrQuestionType>(
                    segments: const [
                      ButtonSegment<OmrQuestionType>(
                        value: OmrQuestionType.mcq,
                        label: Text('اختيار من متعدد (4 خيارات)'),
                      ),
                      ButtonSegment<OmrQuestionType>(
                        value: OmrQuestionType.trueFalse,
                        label: Text('صح / خطأ'),
                      ),
                    ],
                    selected: <OmrQuestionType>{qType},
                    onSelectionChanged: (s) => setDialogState(() {
                      qType = s.first;
                      correct = qType == OmrQuestionType.trueFalse ? 'T' : '1';
                    }),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: textCtrl,
                    maxLines: 3,
                    decoration: const InputDecoration(labelText: 'نص السؤال'),
                  ),
                  if (qType == OmrQuestionType.mcq) ...[
                    const SizedBox(height: 10),
                    TextField(controller: opt1Ctrl, decoration: const InputDecoration(labelText: 'الخيار 1')),
                    const SizedBox(height: 6),
                    TextField(controller: opt2Ctrl, decoration: const InputDecoration(labelText: 'الخيار 2')),
                    const SizedBox(height: 6),
                    TextField(controller: opt3Ctrl, decoration: const InputDecoration(labelText: 'الخيار 3')),
                    const SizedBox(height: 6),
                    TextField(controller: opt4Ctrl, decoration: const InputDecoration(labelText: 'الخيار 4')),
                  ],
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Text('الإجابة الصحيحة:', style: TextStyle(fontWeight: FontWeight.bold)),
                      for (final opt in (qType == OmrQuestionType.trueFalse
                          ? const [('T', 'صحيح (ص)'), ('F', 'خطأ (خ)')]
                          : const [('1', '1'), ('2', '2'), ('3', '3'), ('4', '4')]))
                        ChoiceChip(
                          label: Text(opt.$2),
                          selected: correct == opt.$1,
                          onSelected: (_) => setDialogState(() => correct = opt.$1),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Text('الدرجة:', style: TextStyle(fontWeight: FontWeight.bold)),
                      for (final m in const [1.0, 2.0, 5.0])
                        ChoiceChip(
                          label: Text('${m.toInt()}'),
                          selected: marks == m,
                          onSelected: (_) => setDialogState(() => marks = m),
                        ),
                      const Text('الصعوبة:', style: TextStyle(fontWeight: FontWeight.bold)),
                      for (final d in const [('easy', 'سهل'), ('medium', 'متوسط'), ('hard', 'صعب')])
                        ChoiceChip(
                          label: Text(d.$2),
                          selected: difficulty == d.$1,
                          onSelected: (_) => setDialogState(() => difficulty = d.$1),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () async {
                if (subjectCtrl.text.trim().isEmpty || textCtrl.text.trim().isEmpty) return;
                await ref.read(questionBankRepositoryProvider).upsertQuestion(
                      id: existing?.id,
                      institutionId: widget.institutionId,
                      createdBy: widget.userId,
                      subjectName: subjectCtrl.text.trim(),
                      topic: topicCtrl.text.trim(),
                      questionText: textCtrl.text.trim(),
                      questionType: qType,
                      options: qType == OmrQuestionType.trueFalse
                          ? const ['صحيح', 'خطأ']
                          : [opt1Ctrl.text, opt2Ctrl.text, opt3Ctrl.text, opt4Ctrl.text],
                      correctOption: correct,
                      marks: marks,
                      difficulty: difficulty,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop(true);
              },
              child: const Text('حفظ السؤال'),
            ),
          ],
        ),
      ),
    );

    subjectCtrl.dispose();
    topicCtrl.dispose();
    textCtrl.dispose();
    opt1Ctrl.dispose();
    opt2Ctrl.dispose();
    opt3Ctrl.dispose();
    opt4Ctrl.dispose();

    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حفظ السؤال في بنك الأسئلة المحلي وجدولته للمزامنة ✓')),
      );
    }
  }

  Future<void> _downloadXlsxTemplate() async {
    try {
      final bytes = DriftQuestionBankRepository.buildQuestionsXlsxTemplate();
      final savePath = await FilePicker.platform.saveFile(
        dialogTitle: 'حفظ نموذج بنك الأسئلة Excel',
        fileName: 'seas_question_bank_template.xlsx',
        bytes: bytes,
        allowedExtensions: const ['xlsx'],
      );
      if (mounted && savePath != null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم حفظ نموذج Excel ✓')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذر حفظ النموذج: $e')));
    }
  }

  Future<void> _importQuestionsFile() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx', 'csv', 'txt'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;
    setState(() => _importing = true);
    try {
      final file = picked.files.single;
      Uint8List? bytes = file.bytes;
      if (bytes == null && file.path != null) bytes = await File(file.path!).readAsBytes();
      if (bytes == null || bytes.isEmpty) throw const FormatException('الملف فارغ أو لا يمكن قراءته.');

      final extension = (file.extension ?? '').toLowerCase();
      final parsed = extension == 'csv' || extension == 'txt'
          ? DriftQuestionBankRepository.parseQuestionsCsv(bytes)
          : await DriftQuestionBankRepository.parseQuestionsSpreadsheet(bytes);
      if (parsed.isEmpty) throw const FormatException('لم نعثر على أسئلة في الملف.');

      final existing = await ref.read(questionBankRepositoryProvider).watchQuestions(widget.institutionId).first;
      final seen = <String>{};
      final existingKeys = existing
          .map((q) => '${q.subjectName.trim().toLowerCase()}|${q.questionText.trim().toLowerCase()}')
          .toSet();
      final preview = <({ImportedQuestionDraft draft, String? error})>[];
      final valid = <ImportedQuestionDraft>[];
      for (var i = 0; i < parsed.length; i++) {
        final draft = parsed[i];
        String? error = draft.validationError;
        final key = '${draft.subjectName.trim().toLowerCase()}|${draft.questionText.trim().toLowerCase()}';
        if (error == null && (draft.subjectName.trim().isEmpty || draft.questionText.trim().isEmpty)) {
          error = 'المادة ونص السؤال مطلوبان';
        }
        if (error == null && existingKeys.contains(key)) error = 'السؤال موجود مسبقاً في البنك';
        if (error == null && !seen.add(key)) error = 'السؤال مكرر داخل الملف';
        if (error == null) valid.add(draft);
        preview.add((draft: draft, error: error));
      }

      if (!mounted) return;
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('معاينة استيراد بنك الأسئلة'),
          content: SizedBox(
            width: 650,
            height: 420,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('عدد الصفوف: ${preview.length} • صالح: ${valid.length} • متجاوز: ${preview.length - valid.length}'),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView.builder(
                    itemCount: preview.length,
                    itemBuilder: (context, index) {
                      final item = preview[index];
                      return ListTile(
                        dense: true,
                        leading: Icon(item.error == null ? Icons.check_circle_outline : Icons.error_outline,
                            color: item.error == null ? SeasTheme.successGreen : SeasTheme.warningAmber),
                        title: Text(
                          item.draft.questionText.isEmpty ? 'سؤال بلا نص' : item.draft.questionText,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(item.error ?? '${item.draft.subjectName} • ${item.draft.questionType.wireValue}'),
                        trailing: Text('#${item.draft.sourceRow == 0 ? index + 1 : item.draft.sourceRow}'),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),
                const Text('لن يُحفظ أي سؤال قبل التأكيد. الصفوف المكررة أو غير المكتملة ستُتجاوز.'),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء')),
            FilledButton(
              onPressed: valid.isEmpty ? null : () => Navigator.of(ctx).pop(true),
              child: Text('استيراد ${valid.length} سؤال'),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;

      final imported = await ref.read(questionBankRepositoryProvider).importQuestionsBatch(
        institutionId: widget.institutionId,
        createdBy: widget.userId,
        drafts: valid,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تم حفظ ${imported} سؤال في عملية واحدة داخل قاعدة البيانات ✓')),
        );
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذر استيراد الأسئلة: $e')));
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(questionBankRepositoryProvider);

    return StreamBuilder<List<QuestionItemEntity>>(
      stream: repo.watchQuestions(widget.institutionId),
      builder: (context, snapshot) {
        final all = snapshot.data ?? const <QuestionItemEntity>[];
        final subjects = <String>{'الكل', ...all.map((q) => q.subjectName)}.toList();
        final filtered = all.where((q) {
          final subjectMatch = _selectedSubject == 'الكل' || q.subjectName == _selectedSubject;
          if (!subjectMatch) return false;
          if (_query.isEmpty) return true;
          final low = _query.toLowerCase();
          return q.questionText.toLowerCase().contains(low) ||
              q.subjectName.toLowerCase().contains(low) ||
              (q.topic?.toLowerCase().contains(low) ?? false);
        }).toList();

        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'بنك الأسئلة (${all.length})',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: SeasTheme.navyPrimary,
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => unawaited(_openCreateQuestionGroupDialog()),
                        icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                        label: const Text('مجموعة أسئلة'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => unawaited(_downloadXlsxTemplate()),
                        icon: const Icon(Icons.table_view_outlined, size: 18),
                        label: const Text('نموذج Excel'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _importing ? null : () => unawaited(_importQuestionsFile()),
                        icon: const Icon(Icons.upload_file, size: 18),
                        label: Text(_importing ? 'جاري الاستيراد...' : 'استيراد Excel / CSV'),
                      ),
                      FilledButton.icon(
                        onPressed: () => unawaited(_openManualQuestionDialog()),
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('إضافة سؤال يدوياً'),
                        style: FilledButton.styleFrom(backgroundColor: SeasTheme.navyPrimary),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _searchCtrl,
                decoration: const InputDecoration(
                  hintText: 'ابحث في نص السؤال أو المادة الدراسية...',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (v) => setState(() => _query = v.trim()),
              ),
              if (subjects.length > 1) ...[
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final subj in subjects)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 6),
                          child: ChoiceChip(
                            label: Text(subj),
                            selected: _selectedSubject == subj,
                            onSelected: (_) => setState(() => _selectedSubject = subj),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Expanded(
                child: filtered.isEmpty
                    ? const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.quiz_outlined, size: 56, color: SeasTheme.tealSecondary),
                            SizedBox(height: 10),
                            Text(
                              'بنك الأسئلة فارغ حالياً',
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                            SizedBox(height: 6),
                            Text(
                              'أضف أسئلتك يدوياً أو ارفعها آلياً من ملف CSV لتوليد الاختبارات ومفاتيح الإجابة بضغطة زر.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Colors.black54),
                            ),
                          ],
                        ),
                      )
                    : ListView.separated(
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (context, idx) {
                          final q = filtered[idx];
                          return Card(
                            child: ListTile(
                              title: Text(
                                q.questionText,
                                style: const TextStyle(fontWeight: FontWeight.bold),
                              ),
                              subtitle: Text(
                                '${q.subjectName} • '
                                '${q.questionType == OmrQuestionType.trueFalse ? 'صح/خطأ' : 'اختيار متعدد'} • '
                                'الإجابة الصحيحة: (${q.correctOption}) • الدرجة: ${q.marks} • ${q.difficultyLabelAr}',
                              ),
                              trailing: Wrap(
                                spacing: 2,
                                children: [
                                  IconButton(
                                    icon: const Icon(Icons.edit_outlined),
                                    onPressed: () =>
                                        unawaited(_openManualQuestionDialog(existing: q)),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.delete_outline, color: SeasTheme.dangerRed),
                                    onPressed: () => unawaited(repo.softDeleteQuestion(q.id)),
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
  }
}
