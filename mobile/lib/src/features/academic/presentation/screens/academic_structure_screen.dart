import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/widgets/seas_modern_ui.dart';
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
  String? _selectedYearId;
  String _subjectScopeFilter = 'ALL';
  String? _selectedDirectoryGradeId;
  bool _showFlatAllSubjects = false;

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
    var templateType = 'full_k12';
    final yearCtrl = TextEditingController(text: '2026-2027');

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('تهيئة هيكل مدرسة جاهز بنقرة واحدة', 'One-Click Quick School Structure Setup')),
          content: SizedBox(
            width: 480,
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
                  isExpanded: true,
                  decoration: InputDecoration(labelText: s.t('قالب الهيكل التعليمي *', 'School Structure Template *')),
                  items: [
                    DropdownMenuItem<String>(
                      value: 'full_k12',
                      child: Text(s.t('مدرسة شاملة (ابتدائي 1–6 + إعدادي 7–9 + ثانوي 10–12 + المواد)', 'Full School (Primary 1–6 + Prep 7–9 + Secondary 10–12)'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                    DropdownMenuItem<String>(
                      value: 'basic_1_9',
                      child: Text(s.t('مدرسة أساسية (الابتدائية 1–6 + الإعدادية 7–9 + المواد)', 'Basic School (Primary 1–6 + Prep 7–9)'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                    DropdownMenuItem<String>(
                      value: 'primary_1_6',
                      child: Text(s.t('المرحلة الابتدائية فقط (6 صفوف 1–6 + شعبتان + المواد)', 'Primary Only (Grades 1–6)'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                    DropdownMenuItem<String>(
                      value: 'preparatory_7_9',
                      child: Text(s.t('المرحلة الإعدادية فقط (3 صفوف 7–9 + شعبتان + المواد)', 'Preparatory Only (Grades 7–9)'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                    DropdownMenuItem<String>(
                      value: 'secondary_10_12',
                      child: Text(s.t('المرحلة الثانوية فقط (3 صفوف 10–12 + المواد العلمية)', 'Secondary Only (Grades 10–12)'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                    DropdownMenuItem<String>(
                      value: 'institute_levels',
                      child: Text(s.t('معهد تدريبي (المستويات 1–4 + شعب + الجرس)', 'Training Institute (Levels 1–4)'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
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
                      'تمت التهيئة تلقائياً: ${res.unitsCreated} مرحلة/صف/شعبة، ${res.subjectsCreated} مادة، ${res.bellsCreated} توقيت جرس ✓',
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
                  isExpanded: true,
                  value: selectedYearId,
                  decoration: InputDecoration(labelText: s.t('العام الدراسي', 'Academic Year')),
                  items: [
                    for (final y in years)
                      DropdownMenuItem<String>(value: y.id, child: Text(y.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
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
                  isExpanded: true,
                  value: order,
                  decoration: InputDecoration(labelText: s.t('الترتيب', 'Order')),
                  items: const [
                    DropdownMenuItem<int>(value: 1, child: Text('1', maxLines: 1, overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem<int>(value: 2, child: Text('2', maxLines: 1, overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem<int>(value: 3, child: Text('3', maxLines: 1, overflow: TextOverflow.ellipsis)),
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
    String? initialUnitLevel,
    String? initialParentId,
    String? initialYearId,
  }) async {
    final s = SeasStrings.of(context);
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final codeCtrl = TextEditingController(text: existing?.code ?? '');
    var unitLevel = existing?.unitLevel ?? initialUnitLevel ?? 'stage';
    if (unitLevel == 'level') unitLevel = 'class';
    String? parentId = existing?.parentId ?? initialParentId;
    String? yearId = existing?.academicYearId ?? initialYearId ?? (years.isNotEmpty ? years.first.id : null);

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final allowedParents = switch (unitLevel) {
            'stage' => const <AcademicUnitEntity>[],
            'class' => allUnits.where((u) => u.unitLevel == 'stage' && u.id != existing?.id).toList(),
            'section' => allUnits
                .where((u) => (u.unitLevel == 'class' || u.unitLevel == 'level') && u.id != existing?.id)
                .toList(),
            _ => allUnits.where((u) => u.id != existing?.id).toList(),
          };
          if (parentId != null && !allowedParents.any((u) => u.id == parentId)) {
            parentId = allowedParents.isNotEmpty ? allowedParents.first.id : null;
          }

          return AlertDialog(
            title: Text(existing == null
                ? s.t('إضافة مرحلة / صف / شعبة', 'Add Stage / Grade / Section')
                : s.t('تعديل الوحدة الدراسية', 'Edit Academic Unit')),
            content: SizedBox(
              width: 450,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: unitLevel,
                      decoration: InputDecoration(labelText: s.t('النوع الهيكلي', 'Hierarchy Type')),
                      items: [
                        DropdownMenuItem<String>(value: 'stage', child: Text(s.t('مرحلة دراسية (ابتدائية / إعدادية / ثانوية)', 'Stage (Primary / Prep / Secondary)'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        DropdownMenuItem<String>(value: 'class', child: Text(s.t('صف دراسي (الصف الأول، السابع، الأول الثانوي...)', 'Grade / Class'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        DropdownMenuItem<String>(value: 'section', child: Text(s.t('شعبة (شعبة أ، شعبة ب...)', 'Section (A, B...)'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          setDialogState(() {
                            unitLevel = v;
                            parentId = null;
                          });
                        }
                      },
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: nameCtrl,
                      decoration: InputDecoration(
                        labelText: switch (unitLevel) {
                          'stage' => s.t('اسم المرحلة (مثال: المرحلة الابتدائية)', 'Stage Name'),
                          'class' => s.t('اسم الصف (مثال: الصف الأول الابتدائي)', 'Grade Name'),
                          _ => s.t('اسم الشعبة (مثال: الصف الأول - شعبة أ)', 'Section Name'),
                        },
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: codeCtrl,
                      decoration: InputDecoration(labelText: s.t('الرمز المختصر (اختياري)', 'Code (optional)')),
                    ),
                    if (unitLevel != 'stage') ...[
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String?>(
                        value: allowedParents.any((u) => u.id == parentId) ? parentId : null,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: unitLevel == 'class'
                              ? s.t('المرحلة التابع لها *', 'Parent Stage *')
                              : s.t('الصف التابع له *', 'Parent Grade *'),
                        ),
                        items: [
                          DropdownMenuItem<String?>(
                            value: null,
                            child: Text(s.t('بدون ربط (غير محدد)', 'Unassigned'), maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                          for (final u in allowedParents)
                            DropdownMenuItem<String?>(
                              value: u.id,
                              child: Text(u.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                            ),
                        ],
                        onChanged: (v) => setDialogState(() => parentId = v),
                      ),
                    ],
                    if (years.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String?>(
                        isExpanded: true,
                        value: years.any((y) => y.id == yearId) ? yearId : null,
                        decoration: InputDecoration(labelText: s.t('العام الدراسي', 'Academic Year')),
                        items: [
                          DropdownMenuItem<String?>(value: null, child: Text(s.t('عام لكل الأعوام', 'All Years'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                          for (final y in years)
                            DropdownMenuItem<String?>(value: y.id, child: Text(y.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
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
                        parentId: unitLevel == 'stage' ? null : parentId,
                        code: codeCtrl.text.trim().isEmpty ? null : codeCtrl.text.trim(),
                        name: nameCtrl.text.trim(),
                        unitLevel: unitLevel,
                        displayOrder: existing?.displayOrder ?? (allUnits.length + 1),
                      );
                  if (ctx.mounted) Navigator.of(ctx).pop();
                },
                child: Text(s.save),
              ),
            ],
          );
        },
      ),
    );

    nameCtrl.dispose();
    codeCtrl.dispose();
  }

  Future<void> _openSubjectDialog({
    required List<AcademicUnitEntity> stagesAndGrades,
    SubjectEntity? existing,
    String? initialTargetUnitId,
  }) async {
    final s = SeasStrings.of(context);
    final codeCtrl = TextEditingController(
      text: existing?.code ?? 'SUB-${DateTime.now().millisecondsSinceEpoch % 10000}',
    );
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final nameEnCtrl = TextEditingController(text: existing?.nameEn ?? '');

    final stageUnits = stagesAndGrades.where((u) => u.unitLevel == 'stage').toList();
    final gradeUnits =
        stagesAndGrades.where((u) => u.unitLevel == 'class' || u.unitLevel == 'level').toList();

    // Multi-grade / multi-stage selection! Allows picking 2, 3, or all grades at once.
    final selectedUnitIds = <String>{
      if (existing?.stageUnitId != null)
        existing!.stageUnitId!
      else if (initialTargetUnitId != null)
        initialTargetUnitId,
    };
    var isGeneralAllSchool = existing != null ? existing.stageUnitId == null : false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null
              ? s.t('إضافة مادة دراسية وتحديد الصفوف المقرّرة فيها', 'Add Subject (Multi-Grade Selection)')
              : s.t('تعديل المادة الدراسية أو تعميمها على صفوف إضافية', 'Edit Subject & Assign Grades')),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(labelText: s.t('اسم المادة بالعربية *', 'Subject Name (AR) *')),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: codeCtrl,
                          decoration: InputDecoration(
                            labelText: s.t('رمز المادة الأساسي * (مثال: MTH)', 'Base Subject Code *'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: nameEnCtrl,
                          decoration: InputDecoration(
                            labelText: s.t('الاسم بالإنجليزية (اختياري)', 'Subject Name (EN)'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (stagesAndGrades.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      s.t(
                        'حدّد الصفوف الدراسية المقرّر فيها هذه المادة (يمكنك اختيار صف واحد أو عدة صفوف معاً):',
                        'Select one or multiple grades for this subject:',
                      ),
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        FilterChip(
                          label: Text(s.t('تعميم كـ مادة عامة لكل المدرسة', 'General (All School)')),
                          selected: isGeneralAllSchool,
                          onSelected: (v) => setDialogState(() {
                            isGeneralAllSchool = v;
                            if (v) selectedUnitIds.clear();
                          }),
                        ),
                        if (gradeUnits.isNotEmpty)
                          ActionChip(
                            avatar: const Icon(Icons.done_all, size: 15),
                            label: Text(s.t('تحديد كل الصفوف (${gradeUnits.length})', 'Select All Grades')),
                            onPressed: () => setDialogState(() {
                              isGeneralAllSchool = false;
                              selectedUnitIds
                                ..clear()
                                ..addAll(gradeUnits.map((g) => g.id));
                            }),
                          ),
                        for (final st in stageUnits)
                          ActionChip(
                            avatar: const Icon(Icons.layers_outlined, size: 15),
                            label: Text('${s.t("صفوف", "Grades:")} ${st.name}'),
                            onPressed: () => setDialogState(() {
                              isGeneralAllSchool = false;
                              final childGrades = gradeUnits.where((g) => g.parentId == st.id).toList();
                              if (childGrades.isNotEmpty) {
                                final allSelected = childGrades.every((g) => selectedUnitIds.contains(g.id));
                                if (allSelected) {
                                  for (final g in childGrades) {
                                    selectedUnitIds.remove(g.id);
                                  }
                                } else {
                                  for (final g in childGrades) {
                                    selectedUnitIds.add(g.id);
                                  }
                                }
                              } else {
                                selectedUnitIds.add(st.id);
                              }
                            }),
                          ),
                        if (selectedUnitIds.isNotEmpty)
                          ActionChip(
                            label: Text(s.t('مسح التحديد', 'Clear')),
                            onPressed: () => setDialogState(selectedUnitIds.clear),
                          ),
                      ],
                    ),
                    if (!isGeneralAllSchool) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: SeasTheme.tokensOf(ctx).cardBorder),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final st in stageUnits) ...[
                              Padding(
                                padding: const EdgeInsets.only(top: 4, bottom: 4),
                                child: Text(
                                  st.name,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    color: SeasTheme.tokensOf(ctx).tealAccent,
                                  ),
                                ),
                              ),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final g in gradeUnits.where((u) => u.parentId == st.id))
                                    FilterChip(
                                      visualDensity: VisualDensity.compact,
                                      label: Text(g.name, style: const TextStyle(fontSize: 12)),
                                      selected: selectedUnitIds.contains(g.id),
                                      onSelected: (checked) => setDialogState(() {
                                        if (checked) {
                                          selectedUnitIds.add(g.id);
                                        } else {
                                          selectedUnitIds.remove(g.id);
                                        }
                                      }),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 6),
                            ],
                            if (gradeUnits.any((g) => g.parentId == null || !stageUnits.any((st) => st.id == g.parentId)))
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final g in gradeUnits.where(
                                    (u) => u.parentId == null || !stageUnits.any((st) => st.id == u.parentId),
                                  ))
                                    FilterChip(
                                      visualDensity: VisualDensity.compact,
                                      label: Text(g.name, style: const TextStyle(fontSize: 12)),
                                      selected: selectedUnitIds.contains(g.id),
                                      onSelected: (checked) => setDialogState(() {
                                        if (checked) {
                                          selectedUnitIds.add(g.id);
                                        } else {
                                          selectedUnitIds.remove(g.id);
                                        }
                                      }),
                                    ),
                                ],
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                final baseCode = codeCtrl.text.trim();
                final cleanName = nameCtrl.text.trim();
                final cleanEn = nameEnCtrl.text.trim().isEmpty ? null : nameEnCtrl.text.trim();
                if (baseCode.isEmpty || cleanName.isEmpty) return;

                final repo = ref.read(institutionalRepositoryProvider);
                final targets = isGeneralAllSchool || selectedUnitIds.isEmpty
                    ? <String?>[null]
                    : selectedUnitIds.toList().cast<String?>();

                if (existing != null) {
                  // Update the existing subject row on the first target, and create copies for any extra newly checked grades!
                  final primaryTarget = targets.first;
                  await repo.upsertSubject(
                    id: existing.id,
                    institutionId: widget.institutionId,
                    stageUnitId: primaryTarget,
                    code: baseCode,
                    name: cleanName,
                    nameEn: cleanEn,
                  );
                  for (var i = 1; i < targets.length; i++) {
                    final unitId = targets[i];
                    final gRank = unitId == null
                        ? i + 1
                        : AcademicUnitSorter.gradeRank(
                            stagesAndGrades.firstWhere((u) => u.id == unitId).name,
                            fallbackOrder: i + 1,
                          );
                    await repo.upsertSubject(
                      institutionId: widget.institutionId,
                      stageUnitId: unitId,
                      code: '$baseCode-G$gRank',
                      name: cleanName,
                      nameEn: cleanEn,
                    );
                  }
                } else {
                  for (var i = 0; i < targets.length; i++) {
                    final unitId = targets[i];
                    String itemCode = baseCode;
                    if (targets.length > 1 && unitId != null) {
                      final unitObj = stagesAndGrades.firstWhere((u) => u.id == unitId);
                      final gRank = AcademicUnitSorter.gradeRank(unitObj.name, fallbackOrder: i + 1);
                      itemCode = '$baseCode-G${gRank < 100 ? gRank : (i + 1)}';
                    }
                    await repo.upsertSubject(
                      institutionId: widget.institutionId,
                      stageUnitId: unitId,
                      code: itemCode,
                      name: cleanName,
                      nameEn: cleanEn,
                    );
                  }
                }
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
        final activeYear = years.isEmpty
            ? null
            : years.firstWhere(
                (y) => y.id == _selectedYearId,
                orElse: () => years.firstWhere((y) => y.isCurrent, orElse: () => years.first),
              );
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
                    final stagesAndGrades = <AcademicUnitEntity>[];
                    final stageNodes = units.where((u) => u.unitLevel == 'stage').toList();
                    final gradeNodes = units.where((u) => u.unitLevel == 'class' || u.unitLevel == 'level').toList();
                    for (final st in stageNodes) {
                      stagesAndGrades.add(st);
                      stagesAndGrades.addAll(gradeNodes.where((g) => g.parentId == st.id));
                    }
                    for (final g in gradeNodes.where((g) => g.parentId == null || !stageNodes.any((st) => st.id == g.parentId))) {
                      stagesAndGrades.add(g);
                    }

                    return Column(
                      children: [
                        Material(
                          color: tokens.cardSurface,
                          child: TabBar(
                            controller: _tabController,
                            tabs: [
                              Tab(
                                icon: const Icon(Icons.account_tree_outlined),
                                text: s.t('الهيكل الشجري والمواد', 'School Tree & Subjects'),
                              ),
                              Tab(
                                icon: const Icon(Icons.menu_book_outlined),
                                text: s.t('دليل المواد (${subjects.length})', 'Subjects (${subjects.length})'),
                              ),
                              Tab(
                                icon: const Icon(Icons.calendar_today_outlined),
                                text: s.t('الأعوام والفترات (${years.length})', 'Years & Terms (${years.length})'),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: TabBarView(
                            controller: _tabController,
                            children: [
                              _buildHierarchyTreeTab(
                                s,
                                tokens,
                                years: years,
                                activeYear: activeYear,
                                terms: terms,
                                allUnits: units,
                                subjects: subjects,
                                stagesAndGrades: stagesAndGrades,
                              ),
                              _buildSubjectsTab(s, tokens, subjects, stagesAndGrades, units),
                              _buildYearsAndTermsTab(s, tokens, years, terms),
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

  /// Cohesive Top-Down School Hierarchy:
  /// Academic Year -> Terms -> Stages (Primary 1-6 / Prep 7-9 / Secondary 10-12) -> Grades -> Sections & Linked Subjects!
  Widget _buildHierarchyTreeTab(
    SeasStrings s,
    SeasTokens tokens, {
    required List<AcademicYearEntity> years,
    required AcademicYearEntity? activeYear,
    required List<AcademicTermEntity> terms,
    required List<AcademicUnitEntity> allUnits,
    required List<SubjectEntity> subjects,
    required List<AcademicUnitEntity> stagesAndGrades,
  }) {
    final yearUnits = activeYear == null
        ? allUnits
        : allUnits.where((u) => u.academicYearId == null || u.academicYearId == activeYear.id).toList();
    final yearTerms = activeYear == null
        ? terms
        : terms.where((t) => t.academicYearId == activeYear.id).toList();

    final stages = yearUnits.where((u) => u.unitLevel == 'stage').toList();
    final grades = yearUnits.where((u) => u.unitLevel == 'class' || u.unitLevel == 'level').toList();
    final sections = yearUnits.where((u) => u.unitLevel == 'section').toList();

    final stageIds = stages.map((st) => st.id).toSet();
    final orphanGrades = grades.where((g) => g.parentId == null || !stageIds.contains(g.parentId)).toList();

    List<SubjectEntity> subjectsForGrade(AcademicUnitEntity grade, String? stageId) {
      return subjects.where((sb) {
        if (sb.stageUnitId == grade.id) return true;
        if (stageId != null && sb.stageUnitId == stageId) return true;
        if (sb.stageUnitId == null) return true;
        return false;
      }).toList();
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Step 1: Academic Year & Terms Header Card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.account_tree, color: tokens.tealAccent),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            s.t('الهيكل التعليمي المترابط (عام ← فصل ← مرحلة ← صف ← شعبة ← مواد)',
                                'Unified School Hierarchy'),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: () => unawaited(_openQuickTemplateDialog()),
                          icon: const Icon(Icons.auto_fix_high, size: 17),
                          label: Text(s.t('تهيئة مدرسة كاملة', 'Quick Full Setup')),
                        ),
                        FilledButton.icon(
                          onPressed: () => unawaited(
                            _openUnitDialog(
                              allUnits: yearUnits,
                              years: years,
                              initialUnitLevel: 'stage',
                              initialYearId: activeYear?.id,
                            ),
                          ),
                          icon: const Icon(Icons.add, size: 17),
                          label: Text(s.t('إضافة مرحلة', 'Add Stage')),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (years.isNotEmpty && activeYear != null)
                      SizedBox(
                        width: 240,
                        child: DropdownButtonFormField<String>(
                          isExpanded: true,
                          value: activeYear.id,
                          isDense: true,
                          decoration: InputDecoration(
                            labelText: s.t('العام الدراسي', 'Academic Year'),
                            prefixIcon: const Icon(Icons.calendar_today, size: 16),
                          ),
                          items: [
                            for (final y in years)
                              DropdownMenuItem<String>(
                                value: y.id,
                                child: Text(y.isCurrent ? '${y.name} (${s.t("الحالي", "Current")})' : y.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                              ),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _selectedYearId = v);
                          },
                        ),
                      )
                    else
                      OutlinedButton.icon(
                        onPressed: () => unawaited(_openYearDialog()),
                        icon: const Icon(Icons.add),
                        label: Text(s.t('إنشاء العام الدراسي الأول', 'Create First Academic Year')),
                      ),
                    if (years.isNotEmpty) ...[
                      for (final t in yearTerms)
                        Chip(
                          avatar: Icon(
                            t.isCurrent ? Icons.check_circle : Icons.schedule,
                            size: 16,
                            color: t.isCurrent ? tokens.tealAccent : tokens.textSecondary,
                          ),
                          label: Text('${t.termOrder}. ${t.name}'),
                        ),
                      ActionChip(
                        avatar: const Icon(Icons.add, size: 16),
                        label: Text(s.t('إضافة فصل دراسي (ترم)', 'Add Term')),
                        onPressed: () => unawaited(_openTermDialog(years)),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _miniStatPill(tokens, Icons.domain_outlined, '${stages.length} ${s.t("مراحل", "Stages")}'),
                    _miniStatPill(tokens, Icons.layers_outlined, '${grades.length} ${s.t("صفوف", "Grades")}'),
                    _miniStatPill(tokens, Icons.meeting_room_outlined, '${sections.length} ${s.t("شُعبة", "Sections")}'),
                    _miniStatPill(tokens, Icons.menu_book_outlined, '${subjects.length} ${s.t("مادة دراسية", "Subjects")}'),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Step 2: Interactive Stages -> Grades -> Sections + Subjects Tree
        if (stages.isEmpty && orphanGrades.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                children: [
                  Icon(Icons.account_tree_outlined, size: 46, color: tokens.textSecondary),
                  const SizedBox(height: 10),
                  Text(
                    s.t(
                      'لم يتم بناء الهيكل التعليمي بعد.',
                      'No school structure configured yet.',
                    ),
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    s.t(
                      'اضغط «تهيئة مدرسة كاملة» لإنشاء المراحل الثلاث (الابتدائية 1–6، الإعدادية 7–9، الثانوية 10–12) وشُعبها وموادها تلقائياً.',
                      'Click Quick Full Setup to generate Primary (1–6), Preparatory (7–9), Secondary (10–12), sections, and subjects.',
                    ),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: tokens.textSecondary, fontSize: 13),
                  ),
                ],
              ),
            ),
          ),

        for (final stage in stages) ...[
          Builder(
            builder: (context) {
              final stageGrades = grades.where((g) => g.parentId == stage.id).toList();
              final stageGradeIds = stageGrades.map((g) => g.id).toSet();
              final stageSectionsCount = sections.where((sc) => stageGradeIds.contains(sc.parentId)).length;
              final stageSubjects = subjects.where((sb) => sb.stageUnitId == stage.id).toList();

              return Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: ExpansionTile(
                  initiallyExpanded: true,
                  leading: CircleAvatar(
                    backgroundColor: tokens.primaryNavy,
                    foregroundColor: Colors.white,
                    child: const Icon(Icons.domain_outlined, size: 20),
                  ),
                  title: Text(stage.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  subtitle: Text(
                    '${stageGrades.length} ${s.t("صفوف", "Grades")}  •  '
                    '$stageSectionsCount ${s.t("شُعبة", "Sections")}  •  '
                    '${stageSubjects.length} ${s.t("مادة مخصّصة للمرحلة", "Stage Subjects")}',
                    style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                  ),
                  trailing: Wrap(
                    spacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      IconButton(
                        tooltip: s.t('إضافة صف داخل ${stage.name}', 'Add Grade'),
                        icon: const Icon(Icons.add_box_outlined, size: 20),
                        onPressed: () => unawaited(
                          _openUnitDialog(
                            allUnits: yearUnits,
                            years: years,
                            initialUnitLevel: 'class',
                            initialParentId: stage.id,
                            initialYearId: activeYear?.id,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: s.t('إضافة مادة لهذه المرحلة', 'Add Subject to Stage'),
                        icon: const Icon(Icons.library_add_outlined, size: 20),
                        onPressed: () => unawaited(
                          _openSubjectDialog(stagesAndGrades: stagesAndGrades, initialTargetUnitId: stage.id),
                        ),
                      ),
                      IconButton(
                        tooltip: s.t('تعديل المرحلة', 'Edit Stage'),
                        icon: const Icon(Icons.edit_outlined, size: 19),
                        onPressed: () => unawaited(
                          _openUnitDialog(allUnits: yearUnits, years: years, existing: stage),
                        ),
                      ),
                    ],
                  ),
                  children: [
                    if (stageGrades.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Text(
                          s.t('لا توجد صفوف مضافة لهذه المرحلة بعد — اضغط (+) لإضافة الصفوف.',
                              'No grades added in this stage yet.'),
                          style: TextStyle(color: tokens.textSecondary, fontSize: 12.5),
                        ),
                      )
                    else
                      for (final grade in stageGrades)
                        _buildGradeTreeRow(
                          s,
                          tokens,
                          grade: grade,
                          stageId: stage.id,
                          gradeSections: sections.where((sc) => sc.parentId == grade.id).toList(),
                          gradeSubjects: subjectsForGrade(grade, stage.id),
                          allUnits: yearUnits,
                          years: years,
                          activeYearId: activeYear?.id,
                          stagesAndGrades: stagesAndGrades,
                        ),
                  ],
                ),
              );
            },
          ),
        ],

        if (orphanGrades.isNotEmpty)
          Card(
            margin: const EdgeInsets.only(bottom: 12),
            child: ExpansionTile(
              initiallyExpanded: true,
              leading: CircleAvatar(
                backgroundColor: tokens.subtleSurface,
                foregroundColor: tokens.primaryNavy,
                child: const Icon(Icons.layers_outlined),
              ),
              title: Text(
                s.t('صفوف غير مرتبطة بمرحلة (${orphanGrades.length})', 'Unassigned Grades (${orphanGrades.length})'),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              children: [
                for (final grade in orphanGrades)
                  _buildGradeTreeRow(
                    s,
                    tokens,
                    grade: grade,
                    stageId: null,
                    gradeSections: sections.where((sc) => sc.parentId == grade.id).toList(),
                    gradeSubjects: subjectsForGrade(grade, null),
                    allUnits: yearUnits,
                    years: years,
                    activeYearId: activeYear?.id,
                    stagesAndGrades: stagesAndGrades,
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildGradeTreeRow(
    SeasStrings s,
    SeasTokens tokens, {
    required AcademicUnitEntity grade,
    required String? stageId,
    required List<AcademicUnitEntity> gradeSections,
    required List<SubjectEntity> gradeSubjects,
    required List<AcademicUnitEntity> allUnits,
    required List<AcademicYearEntity> years,
    required String? activeYearId,
    required List<AcademicUnitEntity> stagesAndGrades,
  }) {
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.subtleSurface.withAlpha(110),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.layers_outlined, size: 18, color: tokens.secondaryBlue),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  grade.name,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5),
                ),
              ),
              TextButton.icon(
                onPressed: () => unawaited(
                  _openUnitDialog(
                    allUnits: allUnits,
                    years: years,
                    initialUnitLevel: 'section',
                    initialParentId: grade.id,
                    initialYearId: activeYearId,
                  ),
                ),
                icon: const Icon(Icons.add, size: 15),
                label: Text(s.t('شعبة', 'Section'), style: const TextStyle(fontSize: 12)),
              ),
              TextButton.icon(
                onPressed: () => unawaited(
                  _openSubjectDialog(stagesAndGrades: stagesAndGrades, initialTargetUnitId: grade.id),
                ),
                icon: const Icon(Icons.menu_book_outlined, size: 15),
                label: Text(s.t('مادة للصف', 'Grade Subject'), style: const TextStyle(fontSize: 12)),
              ),
              IconButton(
                tooltip: s.t('تعديل الصف', 'Edit Grade'),
                icon: const Icon(Icons.edit_outlined, size: 17),
                onPressed: () => unawaited(
                  _openUnitDialog(allUnits: allUnits, years: years, existing: grade),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Sections Row
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '${s.t("الشُعب", "Sections")} (${gradeSections.length}):',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textSecondary),
              ),
              if (gradeSections.isEmpty)
                Text(s.t('لا توجد شُعب بعد', 'None'), style: TextStyle(fontSize: 12, color: tokens.textSecondary))
              else
                for (final sec in gradeSections)
                  InputChip(
                    visualDensity: VisualDensity.compact,
                    avatar: const Icon(Icons.meeting_room_outlined, size: 14),
                    label: Text(sec.name, style: const TextStyle(fontSize: 11.5)),
                    onPressed: () => unawaited(
                      _openUnitDialog(allUnits: allUnits, years: years, existing: sec),
                    ),
                  ),
            ],
          ),
          const SizedBox(height: 8),
          // Linked Subjects Row (Count + Exact Subject Names!)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '${s.t("المواد المقررة", "Subjects")} (${gradeSubjects.length}):',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.tealAccent),
              ),
              if (gradeSubjects.isEmpty)
                Text(
                  s.t('لا توجد مواد مرتبطة بهذا الصف بعد', 'No subjects assigned yet'),
                  style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                )
              else
                for (final sb in gradeSubjects)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    backgroundColor: sb.stageUnitId == grade.id
                        ? tokens.tealAccent.withAlpha(35)
                        : tokens.cardSurface,
                    label: Text(
                      sb.name,
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _miniStatPill(SeasTokens tokens, IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: tokens.subtleSurface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: tokens.cardBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: tokens.primaryNavy),
          const SizedBox(width: 5),
          Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        ],
      ),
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
                  label: Text(s.t('إضافة فصل دراسي (ترم)', 'Add Term')),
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

  Widget _buildSubjectsTab(
    SeasStrings s,
    SeasTokens tokens,
    List<SubjectEntity> subjects,
    List<AcademicUnitEntity> stagesAndGrades,
    List<AcademicUnitEntity> allUnits,
  ) {
    final unitById = <String, AcademicUnitEntity>{for (final u in allUnits) u.id: u};
    final stages = allUnits.where((u) => u.unitLevel == 'stage').toList();
    final grades = allUnits.where((u) => u.unitLevel == 'class' || u.unitLevel == 'level').toList();

    final selectedGrade = _selectedDirectoryGradeId != null ? unitById[_selectedDirectoryGradeId!] : null;

    // Drill-down View: Inside a Specific Grade!
    if (selectedGrade != null) {
      final gradeSubjects = AcademicUnitSorter.subjectsForUnit(
        unitId: selectedGrade.id,
        allUnits: allUnits,
        allSubjects: subjects,
        deduplicateByName: true,
      );
      final parentStage = selectedGrade.parentId != null ? unitById[selectedGrade.parentId!] : null;

      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => setState(() => _selectedDirectoryGradeId = null),
                        icon: const Icon(Icons.arrow_back, size: 17),
                        label: Text(s.t('رجوع لجميع الصفوف', 'Back to Grades')),
                      ),
                      const SizedBox(width: 12),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${s.t("مواد", "Subjects of")} ${selectedGrade.name} (${gradeSubjects.length})',
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                          ),
                          if (parentStage != null)
                            Text(
                              parentStage.name,
                              style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                            ),
                        ],
                      ),
                    ],
                  ),
                  FilledButton.icon(
                    onPressed: () => unawaited(
                      _openSubjectDialog(
                        stagesAndGrades: stagesAndGrades,
                        initialTargetUnitId: selectedGrade.id,
                      ),
                    ),
                    icon: const Icon(Icons.add),
                    label: Text(s.t('إضافة مادة لهذا الصف', 'Add Subject to Grade')),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (gradeSubjects.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Center(
                  child: Text(
                    s.t('لا توجد مواد مقررة لهذا الصف بعد — اضغط «إضافة مادة لهذا الصف».',
                        'No subjects assigned to this grade yet.'),
                  ),
                ),
              ),
            )
          else
            for (final subj in gradeSubjects)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: tokens.tealAccent.withAlpha(35),
                    foregroundColor: tokens.primaryNavy,
                    child: const Icon(Icons.menu_book_outlined),
                  ),
                  title: Text(subj.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(
                    '${subj.code}'
                    '${subj.nameEn != null ? " • ${subj.nameEn}" : ""}'
                    ' • ${subj.stageUnitId == selectedGrade.id ? s.t("مخصّصة لهذا الصف", "Grade-specific") : (subj.stageUnitId != null && unitById[subj.stageUnitId!] != null ? unitById[subj.stageUnitId!]!.name : s.t("عامة للمدرسة", "School-wide"))}',
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () => unawaited(
                      _openSubjectDialog(stagesAndGrades: stagesAndGrades, existing: subj),
                    ),
                  ),
                ),
              ),
        ],
      );
    }

    // Grades-First View when "الكل" (or a Stage) is selected and grades exist!
    final visibleGrades = _subjectScopeFilter == 'ALL'
        ? grades
        : grades.where((g) => g.parentId == _subjectScopeFilter).toList();

    final filtered = subjects.where((sb) {
      if (_subjectScopeFilter == 'ALL') return true;
      if (_subjectScopeFilter == 'GENERAL') return sb.stageUnitId == null;
      if (sb.stageUnitId == _subjectScopeFilter) return true;
      final linkedUnit = sb.stageUnitId != null ? unitById[sb.stageUnitId!] : null;
      return linkedUnit?.parentId == _subjectScopeFilter;
    }).toList();

    final showGradesDirectory =
        !_showFlatAllSubjects && _subjectScopeFilter != 'GENERAL' && visibleGrades.isNotEmpty;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              showGradesDirectory
                  ? s.t('دليل المواد حسب الصفوف الدراسية (${visibleGrades.length} صف)', 'Subjects Directory by Grade')
                  : s.t('دليل المواد الدراسية (${filtered.length})', 'Subjects Directory (${filtered.length})'),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (grades.isNotEmpty && _subjectScopeFilter != 'GENERAL')
                  FilterChip(
                    avatar: Icon(_showFlatAllSubjects ? Icons.grid_view_rounded : Icons.list_rounded, size: 16),
                    label: Text(
                      _showFlatAllSubjects
                          ? s.t('العرض حسب الصفوف', 'Group by Grades')
                          : s.t('عرض كل المواد كقائمة', 'Flat List View'),
                    ),
                    selected: _showFlatAllSubjects,
                    onSelected: (v) => setState(() => _showFlatAllSubjects = v),
                  ),
                FilledButton.icon(
                  onPressed: () => unawaited(_openSubjectDialog(stagesAndGrades: stagesAndGrades)),
                  icon: const Icon(Icons.add),
                  label: Text(s.t('إضافة مادة دراسية', 'Add Subject')),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            ChoiceChip(
              label: Text(s.t('الكل (${grades.isNotEmpty ? "${grades.length} صف" : "${subjects.length}"})', 'All')),
              selected: _subjectScopeFilter == 'ALL',
              onSelected: (_) => setState(() {
                _subjectScopeFilter = 'ALL';
                _selectedDirectoryGradeId = null;
              }),
            ),
            for (final st in stages)
              ChoiceChip(
                label: Text(st.name),
                selected: _subjectScopeFilter == st.id,
                onSelected: (_) => setState(() {
                  _subjectScopeFilter = st.id;
                  _selectedDirectoryGradeId = null;
                }),
              ),
            ChoiceChip(
              label: Text(s.t('عام لجميع المراحل', 'General')),
              selected: _subjectScopeFilter == 'GENERAL',
              onSelected: (_) => setState(() {
                _subjectScopeFilter = 'GENERAL';
                _selectedDirectoryGradeId = null;
              }),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (showGradesDirectory) ...[
          for (final g in visibleGrades)
            Builder(
              builder: (context) {
                final gSubjs = AcademicUnitSorter.subjectsForUnit(
                  unitId: g.id,
                  allUnits: allUnits,
                  allSubjects: subjects,
                  deduplicateByName: true,
                );
                final parentSt = g.parentId != null ? unitById[g.parentId!] : null;
                return Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => setState(() => _selectedDirectoryGradeId = g.id),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          CircleAvatar(
                            backgroundColor: tokens.primaryNavy.withAlpha(24),
                            foregroundColor: tokens.primaryNavy,
                            child: Text(
                              '${AcademicUnitSorter.gradeRank(g.name, fallbackOrder: 0) < 100 ? AcademicUnitSorter.gradeRank(g.name, fallbackOrder: 0) : "#"}',
                              style: const TextStyle(fontWeight: FontWeight.w800),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        g.name,
                                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                                      ),
                                    ),
                                    SeasStatusPill(
                                      label: '${gSubjs.length} ${s.t("مواد", "subjects")}',
                                      color: gSubjs.isEmpty ? tokens.warning : tokens.tealAccent,
                                      icon: Icons.menu_book_rounded,
                                    ),
                                  ],
                                ),
                                if (parentSt != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      parentSt.name,
                                      style: TextStyle(fontSize: 11.5, color: tokens.textSecondary),
                                    ),
                                  ),
                                if (gSubjs.isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 5,
                                    runSpacing: 4,
                                    children: [
                                      for (final sb in gSubjs.take(6))
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: tokens.subtleSurface,
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: Text(sb.name, style: const TextStyle(fontSize: 11)),
                                        ),
                                      if (gSubjs.length > 6)
                                        Text(
                                          '+${gSubjs.length - 6}',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                            color: tokens.tealAccent,
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Icon(Icons.arrow_forward_ios_rounded, size: 15, color: tokens.textSecondary),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
        ] else if (filtered.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(s.t('لا توجد مواد دراسية مطابقة لهذا التصنيف.', 'No subjects found for this filter.')),
              ),
            ),
          )
        else
          for (final subj in filtered)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: tokens.tealAccent.withAlpha(35),
                  foregroundColor: tokens.primaryNavy,
                  child: const Icon(Icons.menu_book_outlined),
                ),
                title: Text(subj.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text(
                  '${subj.code}'
                  '${subj.nameEn != null ? " • ${subj.nameEn}" : ""}'
                  ' • ${subj.stageUnitId != null && unitById[subj.stageUnitId!] != null ? unitById[subj.stageUnitId!]!.name : s.t("عام لجميع المراحل", "All Stages")}',
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => unawaited(
                    _openSubjectDialog(stagesAndGrades: stagesAndGrades, existing: subj),
                  ),
                ),
              ),
            ),
      ],
    );
  }
}
