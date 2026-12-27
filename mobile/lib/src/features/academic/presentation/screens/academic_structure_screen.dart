import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../domain/entities/institutional_entities.dart';

/// Phase 3 Educational Structure Management Screen:
/// - Tab 1: Academic Years & Terms
/// - Tab 2: Stages -> Levels -> Classes -> Sections Hierarchy
/// - Tab 3: Subjects
class AcademicStructureScreen extends ConsumerStatefulWidget {
  final String institutionId;

  const AcademicStructureScreen({super.key, required this.institutionId});

  @override
  ConsumerState<AcademicStructureScreen> createState() => _AcademicStructureScreenState();
}

class _AcademicStructureScreenState extends ConsumerState<AcademicStructureScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _openQuickTemplateDialog() async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    var templateType = 'basic_1_9';
    final yearCtrl = TextEditingController(text: '2026-2027');

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('تهيئة هيكل مدرسة جاهز بنقرة واحدة', 'One-Click Quick School Structure Setup')),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: yearCtrl,
                  decoration: InputDecoration(labelText: s.t('اسم العام الدراسي *', 'Academic Year Name *')),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: templateType,
                  decoration: InputDecoration(labelText: s.t('قالب المؤسسة *', 'Institution Template *')),
                  items: [
                    DropdownMenuItem<String>(value: 'primary_1_6', child: Text(s.t('مدرسة ابتدائية (الصف 1–6 + شعبتان + المواد الأساسية + الجرس)', 'Primary School (Grades 1–6)'))),
                    DropdownMenuItem<String>(value: 'basic_1_9', child: Text(s.t('مدرسة أساسية (الصف 1–9 + شعبتان + المواد الأساسية + الجرس)', 'Basic School (Grades 1–9)'))),
                    DropdownMenuItem<String>(value: 'secondary_10_12', child: Text(s.t('مدرسة ثانوية (الأول–الثالث الثانوي + شعب + المواد + الجرس)', 'Secondary School (Grades 10–12)'))),
                    DropdownMenuItem<String>(value: 'full_k12', child: Text(s.t('أساسي وثانوي (7–12 + شعب + المواد الأساسية + الجرس)', 'Middle & Secondary (Grades 7–12)'))),
                    DropdownMenuItem<String>(value: 'institute_levels', child: Text(s.t('معهد تدريبي (المستويات 1–4 + شعب + الجرس)', 'Training Institute (Levels 1–4)'))),
                  ],
                  onChanged: (v) {
                    if (v != null) setDlg(() => templateType = v);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton.icon(
              onPressed: () async {
                final res = await ref.read(stage2IntegrationRepositoryProvider).seedQuickSchoolTemplate(
                      institutionId: widget.institutionId,
                      templateType: templateType,
                      academicYearName: yearCtrl.text.trim().isEmpty ? '2026-2027' : yearCtrl.text.trim(),
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
                messenger.showSnackBar(
                  SnackBar(
                    content: Text(s.t(
                      'تمت التهيئة تلقائياً: ${res.unitsCreated} وحدة صفية، ${res.subjectsCreated} مادة، ${res.bellsCreated} توقيت جرس ✓',
                      'Quick setup complete: ${res.unitsCreated} units, ${res.subjectsCreated} subjects, ${res.bellsCreated} bells ✓',
                    )),
                  ),
                );
              },
              icon: const Icon(Icons.auto_fix_high),
              label: Text(s.t('تهيئة الآن', 'Seed Structure Now')),
            ),
          ],
        ),
      ),
    );
    yearCtrl.dispose();
  }

  Future<void> _openRolloverWizardDialog(List<AcademicYearEntity> years) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (years.isEmpty) {
      messenger.showSnackBar(
        SnackBar(content: Text(s.t('أضف عاماً دراسياً حالياً أولاً قبل بدء الترحيل.', 'Create a current academic year first.'))),
      );
      return;
    }

    final currentYear = years.firstWhere((y) => y.isCurrent, orElse: () => years.first);
    final activeStudents = await ref
        .read(studentRepositoryProvider)
        .watchStudents(widget.institutionId, includeArchived: false)
        .first;
    if (!mounted) return;

    final newNameCtrl = TextEditingController(text: '2027-2028');
    final startCtrl = TextEditingController(text: '2027-09-01');
    final endCtrl = TextEditingController(text: '2028-06-30');
    var copyBells = true;
    var copyAssignments = true;
    final retainedIds = <String>{};

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('معالج بدء عام دراسي جديد وترحيل الطلاب تلقائياً', 'Automatic Academic Year Rollover & Student Promotion')),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    s.t(
                      'سينسخ النظام الصفوف والشعب تلقائياً من «${currentYear.name}»، ويرقّي جميع الطلاب النشطين (${activeStudents.length}) تلقائياً للصف التالي ويُخرّج طلاب الصف النهائي مع حفظ جميع درجاتهم ورسومهم وأولياء أمورهم دون إعادة إدخال!',
                      'Clones classes/sections from "${currentYear.name}", auto-promotes ${activeStudents.length} active students, and graduates final-grade students while preserving history and guardian links.',
                    ),
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: newNameCtrl,
                    decoration: InputDecoration(labelText: s.t('اسم العام الدراسي الجديد *', 'New Academic Year Name *')),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: startCtrl,
                          readOnly: true,
                          decoration: InputDecoration(
                            labelText: s.t('تاريخ البداية', 'Start Date'),
                            suffixIcon: const Icon(Icons.calendar_today_outlined, size: 18),
                          ),
                          onTap: () async {
                            final initial = DateTime.tryParse(startCtrl.text) ?? DateTime.now();
                            final picked = await showDatePicker(
                              context: ctx,
                              initialDate: initial,
                              firstDate: DateTime(2020),
                              lastDate: DateTime(2040),
                            );
                            if (picked != null) {
                              setDlg(() => startCtrl.text = picked.toIso8601String().substring(0, 10));
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: endCtrl,
                          readOnly: true,
                          decoration: InputDecoration(
                            labelText: s.t('تاريخ النهاية', 'End Date'),
                            suffixIcon: const Icon(Icons.calendar_today_outlined, size: 18),
                          ),
                          onTap: () async {
                            final initial = DateTime.tryParse(endCtrl.text) ?? DateTime.now();
                            final picked = await showDatePicker(
                              context: ctx,
                              initialDate: initial,
                              firstDate: DateTime(2020),
                              lastDate: DateTime(2040),
                            );
                            if (picked != null) {
                              setDlg(() => endCtrl.text = picked.toIso8601String().substring(0, 10));
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.t('نسخ أوقات الجرس والحصص للعام الجديد', 'Copy bell schedule to new year')),
                    value: copyBells,
                    onChanged: (v) => setDlg(() => copyBells = v),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.t('نسخ تكليفات المعلمين النشطة للعام الجديد', 'Copy active teacher assignments to new year')),
                    value: copyAssignments,
                    onChanged: (v) => setDlg(() => copyAssignments = v),
                  ),
                  if (activeStudents.isNotEmpty) ...[
                    const Divider(),
                    Text(
                      s.t(
                        'استثناءات الإعادة فقط (حدّد الطلاب الراسبين للبقاء في نفس الصف — البقية سيُرقّون تلقائياً):',
                        'Retention exceptions only (check repeating students — all others auto-promote):',
                      ),
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 150,
                      child: ListView.builder(
                        itemCount: activeStudents.length,
                        itemBuilder: (context, idx) {
                          final st = activeStudents[idx];
                          final isRetained = retainedIds.contains(st.id);
                          return CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            value: isRetained,
                            title: Text('${st.fullName} (${st.classSection ?? "-"})', style: const TextStyle(fontSize: 12.5)),
                            subtitle: Text(
                              isRetained ? s.t('سيبقى في نفس الصف (إعادة)', 'Retained in same grade') : s.t('ترقية تلقائية', 'Auto-promote'),
                              style: const TextStyle(fontSize: 11),
                            ),
                            onChanged: (checked) {
                              setDlg(() {
                                if (checked == true) {
                                  retainedIds.add(st.id);
                                } else {
                                  retainedIds.remove(st.id);
                                }
                              });
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton.icon(
              onPressed: () async {
                if (newNameCtrl.text.trim().isEmpty) return;
                final summary = await ref.read(stage2IntegrationRepositoryProvider).executeAcademicYearRollover(
                      institutionId: widget.institutionId,
                      sourceAcademicYearId: currentYear.id,
                      newYearName: newNameCtrl.text.trim(),
                      newStartDateIso: startCtrl.text.trim(),
                      newEndDateIso: endCtrl.text.trim(),
                      retainedStudentIds: retainedIds,
                      copyBellSchedule: copyBells,
                      copyTeacherAssignments: copyAssignments,
                      actorUserId: 'institution_admin',
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
                messenger.showSnackBar(
                  SnackBar(
                    duration: const Duration(seconds: 6),
                    content: Text(s.t(
                      'تم ترحيل العام «${summary.newYearName}» ✓ — ترقية ${summary.promotedStudentsCount}، تخرج ${summary.graduatedStudentsCount}، إعادة ${summary.retainedStudentsCount}، نسخ ${summary.clonedUnitsCount} صف/شعبة و${summary.clonedAssignmentsCount} تكليفاً!',
                      'Rollover "${summary.newYearName}" ✓ — ${summary.promotedStudentsCount} promoted, ${summary.graduatedStudentsCount} graduated, ${summary.retainedStudentsCount} retained!',
                    )),
                  ),
                );
              },
              icon: const Icon(Icons.upgrade),
              label: Text(s.t('تنفيذ الترحيل التلقائي', 'Execute Rollover')),
            ),
          ],
        ),
      ),
    );
    newNameCtrl.dispose();
    startCtrl.dispose();
    endCtrl.dispose();
  }

  Future<void> _openYearDialog({AcademicYearEntity? existing}) async {
    final s = SeasStrings.of(context);
    final nameCtrl = TextEditingController(text: existing?.name ?? '2026-2027');
    final startCtrl = TextEditingController(text: existing?.startDateIso ?? '2026-09-01');
    final endCtrl = TextEditingController(text: existing?.endDateIso ?? '2027-06-30');
    var isCurrent = existing?.isCurrent ?? true;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null
              ? s.t('إضافة عام دراسي', 'Add Academic Year')
              : s.t('تعديل العام الدراسي', 'Edit Academic Year')),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(labelText: s.t('اسم العام الدراسي', 'Year Name')),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: startCtrl,
                  decoration: InputDecoration(
                    labelText: s.t('تاريخ البداية (YYYY-MM-DD)', 'Start Date (YYYY-MM-DD)'),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: endCtrl,
                  decoration: InputDecoration(
                    labelText: s.t('تاريخ النهاية (YYYY-MM-DD)', 'End Date (YYYY-MM-DD)'),
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.t('العام الدراسي الحالي', 'Current Academic Year')),
                  value: isCurrent,
                  onChanged: (v) => setDialogState(() => isCurrent = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                if (nameCtrl.text.trim().isEmpty) return;
                await ref.read(institutionalRepositoryProvider).upsertAcademicYear(
                      id: existing?.id,
                      institutionId: widget.institutionId,
                      name: nameCtrl.text.trim(),
                      startDateIso: startCtrl.text.trim(),
                      endDateIso: endCtrl.text.trim(),
                      isCurrent: isCurrent,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: Text(s.save),
            ),
          ],
        ),
      ),
    );

    nameCtrl.dispose();
    startCtrl.dispose();
    endCtrl.dispose();
  }

  Future<void> _openTermDialog(List<AcademicYearEntity> years) async {
    final s = SeasStrings.of(context);
    if (years.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.t('أضف عاماً دراسياً أولاً.', 'Create an academic year first.'))),
      );
      return;
    }
    final nameCtrl = TextEditingController(text: 'الفصل الدراسي الأول');
    var selectedYearId = years.first.id;
    var order = 1;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.t('إضافة فصل / فترة دراسية', 'Add Term / Semester')),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: selectedYearId,
                  decoration: InputDecoration(labelText: s.t('العام الدراسي', 'Academic Year')),
                  items: [
                    for (final y in years)
                      DropdownMenuItem<String>(value: y.id, child: Text(y.name)),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => selectedYearId = v);
                  },
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(labelText: s.t('اسم الفصل الدراسي', 'Term Name')),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<int>(
                  value: order,
                  decoration: InputDecoration(labelText: s.t('الترتيب', 'Order')),
                  items: const [
                    DropdownMenuItem<int>(value: 1, child: Text('1')),
                    DropdownMenuItem<int>(value: 2, child: Text('2')),
                    DropdownMenuItem<int>(value: 3, child: Text('3')),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => order = v);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                if (nameCtrl.text.trim().isEmpty) return;
                await ref.read(institutionalRepositoryProvider).upsertTerm(
                      institutionId: widget.institutionId,
                      academicYearId: selectedYearId,
                      name: nameCtrl.text.trim(),
                      termOrder: order,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: Text(s.save),
            ),
          ],
        ),
      ),
    );

    nameCtrl.dispose();
  }

  Future<void> _openUnitDialog({
    required List<AcademicUnitEntity> allUnits,
    required List<AcademicYearEntity> years,
    AcademicUnitEntity? existing,
  }) async {
    final s = SeasStrings.of(context);
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final codeCtrl = TextEditingController(text: existing?.code ?? '');
    var unitLevel = existing?.unitLevel ?? 'stage';
    String? parentId = existing?.parentId;
    String? yearId = existing?.academicYearId ?? (years.isNotEmpty ? years.first.id : null);

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null
              ? s.t('إضافة وحدة تعليمية (مرحلة / صف / فصل)', 'Add Educational Unit')
              : s.t('تعديل الوحدة التعليمية', 'Edit Educational Unit')),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    value: unitLevel,
                    decoration: InputDecoration(labelText: s.t('المستوى الهيكلي', 'Hierarchy Level')),
                    items: [
                      DropdownMenuItem<String>(value: 'stage', child: Text(s.t('مرحلة تعليمية', 'Stage'))),
                      DropdownMenuItem<String>(value: 'level', child: Text(s.t('صف / مستوى', 'Level / Grade'))),
                      DropdownMenuItem<String>(value: 'class', child: Text(s.t('فصل دراسي', 'Class'))),
                      DropdownMenuItem<String>(value: 'section', child: Text(s.t('شعبة', 'Section'))),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => unitLevel = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('الاسم (مثال: المرحلة الثانوية / الصف الثالث / فصل 3-أ)', 'Unit Name'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: codeCtrl,
                    decoration: InputDecoration(labelText: s.t('الرمز المختصر (اختياري)', 'Code (optional)')),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    value: allUnits.any((u) => u.id == parentId) ? parentId : null,
                    decoration: InputDecoration(labelText: s.t('الوحدة الأب (اختياري)', 'Parent Unit')),
                    items: [
                      DropdownMenuItem<String?>(
                        value: null,
                        child: Text(s.t('بدون وحدة أب (جذر)', 'None (Top Level)')),
                      ),
                      for (final u in allUnits.where((u) => u.id != existing?.id))
                        DropdownMenuItem<String?>(
                          value: u.id,
                          child: Text('${u.name} (${u.levelLabelAr})'),
                        ),
                    ],
                    onChanged: (v) => setDialogState(() => parentId = v),
                  ),
                  if (years.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      value: years.any((y) => y.id == yearId) ? yearId : null,
                      decoration: InputDecoration(labelText: s.t('العام الدراسي', 'Academic Year')),
                      items: [
                        DropdownMenuItem<String?>(value: null, child: Text(s.t('غير محدد', 'Unassigned'))),
                        for (final y in years)
                          DropdownMenuItem<String?>(value: y.id, child: Text(y.name)),
                      ],
                      onChanged: (v) => setDialogState(() => yearId = v),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                if (nameCtrl.text.trim().isEmpty) return;
                await ref.read(institutionalRepositoryProvider).upsertAcademicUnit(
                      id: existing?.id,
                      institutionId: widget.institutionId,
                      academicYearId: yearId,
                      parentId: parentId,
                      code: codeCtrl.text.trim().isEmpty ? null : codeCtrl.text.trim(),
                      name: nameCtrl.text.trim(),
                      unitLevel: unitLevel,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: Text(s.save),
            ),
          ],
        ),
      ),
    );

    nameCtrl.dispose();
    codeCtrl.dispose();
  }

  Future<void> _openSubjectDialog({
    required List<AcademicUnitEntity> stages,
    SubjectEntity? existing,
  }) async {
    final s = SeasStrings.of(context);
    final codeCtrl = TextEditingController(text: existing?.code ?? '');
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final nameEnCtrl = TextEditingController(text: existing?.nameEn ?? '');
    String? stageId = existing?.stageUnitId;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null
              ? s.t('إضافة مادة دراسية', 'Add Subject')
              : s.t('تعديل المادة الدراسية', 'Edit Subject')),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: codeCtrl,
                  decoration: InputDecoration(
                    labelText: s.t('رمز المادة الفريد (مثال: MATH101)', 'Subject Code'),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(labelText: s.t('اسم المادة بالعربية', 'Subject Name (AR)')),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: nameEnCtrl,
                  decoration: InputDecoration(labelText: s.t('اسم المادة بالإنجليزية (اختياري)', 'Subject Name (EN)')),
                ),
                if (stages.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    value: stages.any((u) => u.id == stageId) ? stageId : null,
                    decoration: InputDecoration(labelText: s.t('المرحلة المرتبطة', 'Linked Stage')),
                    items: [
                      DropdownMenuItem<String?>(value: null, child: Text(s.t('عام لجميع المراحل', 'All Stages'))),
                      for (final st in stages)
                        DropdownMenuItem<String?>(value: st.id, child: Text(st.name)),
                    ],
                    onChanged: (v) => setDialogState(() => stageId = v),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                if (codeCtrl.text.trim().isEmpty || nameCtrl.text.trim().isEmpty) return;
                await ref.read(institutionalRepositoryProvider).upsertSubject(
                      id: existing?.id,
                      institutionId: widget.institutionId,
                      stageUnitId: stageId,
                      code: codeCtrl.text.trim(),
                      name: nameCtrl.text.trim(),
                      nameEn: nameEnCtrl.text.trim().isEmpty ? null : nameEnCtrl.text.trim(),
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: Text(s.save),
            ),
          ],
        ),
      ),
    );

    codeCtrl.dispose();
    nameCtrl.dispose();
    nameEnCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final repo = ref.watch(institutionalRepositoryProvider);

    return StreamBuilder<List<AcademicYearEntity>>(
      stream: repo.watchAcademicYears(widget.institutionId),
      builder: (context, yearsSnap) {
        final years = yearsSnap.data ?? const <AcademicYearEntity>[];
        return StreamBuilder<List<AcademicTermEntity>>(
          stream: repo.watchTerms(widget.institutionId),
          builder: (context, termsSnap) {
            final terms = termsSnap.data ?? const <AcademicTermEntity>[];
            return StreamBuilder<List<AcademicUnitEntity>>(
              stream: repo.watchAcademicUnits(widget.institutionId),
              builder: (context, unitsSnap) {
                final units = unitsSnap.data ?? const <AcademicUnitEntity>[];
                return StreamBuilder<List<SubjectEntity>>(
                  stream: repo.watchSubjects(widget.institutionId),
                  builder: (context, subjSnap) {
                    final subjects = subjSnap.data ?? const <SubjectEntity>[];
                    final stages = units.where((u) => u.unitLevel == 'stage').toList();

                    return Column(
                      children: [
                        Material(
                          color: tokens.cardSurface,
                          child: TabBar(
                            controller: _tabController,
                            tabs: [
                              Tab(
                                icon: const Icon(Icons.calendar_today_outlined),
                                text: s.t('الأعوام والفصول (${years.length})', 'Years & Terms (${years.length})'),
                              ),
                              Tab(
                                icon: const Icon(Icons.account_tree_outlined),
                                text: s.t('المراحل والصفوف والفصول (${units.length})', 'Structure (${units.length})'),
                              ),
                              Tab(
                                icon: const Icon(Icons.menu_book_outlined),
                                text: s.t('المواد الدراسية (${subjects.length})', 'Subjects (${subjects.length})'),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: TabBarView(
                            controller: _tabController,
                            children: [
                              _buildYearsAndTermsTab(s, tokens, years, terms),
                              _buildUnitsTab(s, tokens, units, years),
                              _buildSubjectsTab(s, tokens, subjects, stages),
                            ],
                          ),
                        ),
                      ],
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

  Widget _buildYearsAndTermsTab(
    SeasStrings s,
    SeasTokens tokens,
    List<AcademicYearEntity> years,
    List<AcademicTermEntity> terms,
  ) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(
              s.t('الأعوام والفترات الدراسية', 'Academic Years & Terms'),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () => unawaited(_openQuickTemplateDialog()),
                  icon: const Icon(Icons.auto_fix_high, size: 18),
                  label: Text(s.t('تهيئة مدرسة جاهزة', 'Quick Setup')),
                ),
                if (years.isNotEmpty)
                  FilledButton.icon(
                    onPressed: () => unawaited(_openRolloverWizardDialog(years)),
                    icon: const Icon(Icons.upgrade, size: 18),
                    label: Text(s.t('ترحيل عام جديد تلقائياً', 'Auto Year Rollover')),
                  ),
                OutlinedButton.icon(
                  onPressed: () => unawaited(_openYearDialog()),
                  icon: const Icon(Icons.add),
                  label: Text(s.t('إضافة عام دراسي', 'Add Year')),
                ),
                OutlinedButton.icon(
                  onPressed: () => unawaited(_openTermDialog(years)),
                  icon: const Icon(Icons.add_circle_outline),
                  label: Text(s.t('إضافة فصل/فترة', 'Add Term')),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (years.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(s.t(
                  'لم يتم إضافة أعوام دراسية بعد. أضف العام الدراسي الحالي للبدء.',
                  'No academic years configured yet.',
                )),
              ),
            ),
          )
        else
          for (final y in years) ...[
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.date_range, color: tokens.tealAccent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            y.name,
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15.5),
                          ),
                        ),
                        if (y.isCurrent)
                          Chip(
                            label: Text(
                              s.t('العام الحالي', 'Current'),
                              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                            ),
                          ),
                        IconButton(
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () => unawaited(_openYearDialog(existing: y)),
                        ),
                      ],
                    ),
                    Text(
                      '${y.startDateIso} → ${y.endDateIso}',
                      style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final t in terms.where((t) => t.academicYearId == y.id))
                          Chip(
                            avatar: const Icon(Icons.schedule, size: 15),
                            label: Text('${t.termOrder}. ${t.name}'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
      ],
    );
  }

  Widget _buildUnitsTab(
    SeasStrings s,
    SeasTokens tokens,
    List<AcademicUnitEntity> units,
    List<AcademicYearEntity> years,
  ) {
    final byId = <String, AcademicUnitEntity>{for (final u in units) u.id: u};
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(
              s.t('الهيكل التعليمي (المراحل ← الصفوف ← الفصول والشعب)',
                  'Educational Structure (Stages -> Levels -> Classes)'),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            FilledButton.icon(
              onPressed: () => unawaited(_openUnitDialog(allUnits: units, years: years)),
              icon: const Icon(Icons.add),
              label: Text(s.t('إضافة مرحلة / صف / فصل', 'Add Unit')),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (units.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(s.t(
                  'أضف المراحل والصفوف والفصول لربط الطلاب والمعلمين بها.',
                  'Add stages, levels, and classes to organize students and teachers.',
                )),
              ),
            ),
          )
        else
          for (final u in units)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: tokens.subtleSurface,
                  foregroundColor: tokens.primaryNavy,
                  child: Icon(
                    u.unitLevel == 'stage'
                        ? Icons.domain_outlined
                        : (u.unitLevel == 'level' ? Icons.layers_outlined : Icons.meeting_room_outlined),
                  ),
                ),
                title: Text(u.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text(
                  '${u.levelLabelAr}'
                  '${u.parentId != null && byId[u.parentId!] != null ? " • ${s.t("تابع لـ", "Parent")}: ${byId[u.parentId!]!.name}" : ""}'
                  '${u.code != null ? " • ${u.code}" : ""}',
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => unawaited(_openUnitDialog(allUnits: units, years: years, existing: u)),
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildSubjectsTab(
    SeasStrings s,
    SeasTokens tokens,
    List<SubjectEntity> subjects,
    List<AcademicUnitEntity> stages,
  ) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(
              s.t('المواد الدراسية المعتمدة', 'Subjects Directory'),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            FilledButton.icon(
              onPressed: () => unawaited(_openSubjectDialog(stages: stages)),
              icon: const Icon(Icons.add),
              label: Text(s.t('إضافة مادة دراسية', 'Add Subject')),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (subjects.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(s.t('لا توجد مواد دراسية بعد.', 'No subjects configured yet.')),
              ),
            ),
          )
        else
          for (final subj in subjects)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: tokens.tealAccent.withAlpha(35),
                  foregroundColor: tokens.primaryNavy,
                  child: const Icon(Icons.menu_book_outlined),
                ),
                title: Text(subj.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text('${subj.code}${subj.nameEn != null ? " • ${subj.nameEn}" : ""}'),
                trailing: IconButton(
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => unawaited(_openSubjectDialog(stages: stages, existing: subj)),
                ),
              ),
            ),
      ],
    );
  }
}
