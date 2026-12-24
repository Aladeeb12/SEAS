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
              children: [
                FilledButton.icon(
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
    final byId = <String, AcademicUnitEntity>{for (final unit in units) unit.id: unit};
    final childrenByParent = <String, List<AcademicUnitEntity>>{};
    for (final unit in units) {
      final parentId = unit.parentId;
      if (parentId != null && byId.containsKey(parentId)) {
        (childrenByParent[parentId] ??= <AcademicUnitEntity>[]).add(unit);
      }
    }
    for (final children in childrenByParent.values) {
      children.sort((a, b) {
        final order = a.displayOrder.compareTo(b.displayOrder);
        return order != 0 ? order : a.name.compareTo(b.name);
      });
    }

    final roots = units
        .where((unit) => unit.parentId == null || !byId.containsKey(unit.parentId))
        .toList()
      ..sort((a, b) {
        final order = a.displayOrder.compareTo(b.displayOrder);
        return order != 0 ? order : a.name.compareTo(b.name);
      });
    final visited = <String>{};

    Widget buildNode(AcademicUnitEntity unit, int depth) {
      if (!visited.add(unit.id)) {
        return Card(
          margin: EdgeInsetsDirectional.only(start: depth * 14.0, bottom: 6),
          child: ListTile(
            leading: Icon(Icons.warning_amber_rounded, color: tokens.warning),
            title: Text(unit.name),
            subtitle: Text(s.t(
              'يوجد ارتباط دائري في الهيكل. راجع الوحدة مع المسؤول.',
              'A circular parent link was detected. Ask an administrator to review this unit.',
            )),
          ),
        );
      }

      final children = childrenByParent[unit.id] ?? const <AcademicUnitEntity>[];
      final icon = switch (unit.unitLevel) {
        'stage' => Icons.account_tree_outlined,
        'level' => Icons.layers_outlined,
        'class' => Icons.class_outlined,
        'section' => Icons.groups_outlined,
        _ => Icons.folder_outlined,
      };
      final subtitleParts = <String>[unit.levelLabelAr];
      if (unit.code != null && unit.code!.trim().isNotEmpty) {
        subtitleParts.add(unit.code!);
      }
      if (unit.academicYearId != null) {
        final matchingYears = years.where((item) => item.id == unit.academicYearId).toList(growable: false);
        if (matchingYears.isNotEmpty) subtitleParts.add(matchingYears.first.name);
      }

      final title = Row(
        children: [
          Expanded(
            child: Text(
              unit.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          IconButton(
            tooltip: s.t('تعديل الوحدة', 'Edit unit'),
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.edit_outlined, size: 19),
            onPressed: () => unawaited(
              _openUnitDialog(allUnits: units, years: years, existing: unit),
            ),
          ),
        ],
      );

      final leading = CircleAvatar(
        backgroundColor: tokens.subtleSurface,
        foregroundColor: tokens.primaryNavy,
        child: Icon(icon, size: 19),
      );
      final subtitle = Text(subtitleParts.join(' • '));

      if (children.isEmpty) {
        return Card(
          margin: EdgeInsetsDirectional.only(start: depth * 14.0, bottom: 6),
          child: ListTile(
            leading: leading,
            title: title,
            subtitle: subtitle,
            minVerticalPadding: 8,
          ),
        );
      }

      return Card(
        margin: EdgeInsetsDirectional.only(start: depth * 14.0, bottom: 6),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: PageStorageKey<String>('academic-unit-${unit.id}'),
          initiallyExpanded: depth == 0,
          leading: leading,
          title: title,
          subtitle: subtitle,
          childrenPadding: const EdgeInsetsDirectional.only(start: 12, end: 8, bottom: 8),
          children: [
            for (final child in children) buildNode(child, depth + 1),
          ],
        ),
      );
    }

    final treeWidgets = <Widget>[];
    for (final root in roots) {
      treeWidgets.add(buildNode(root, 0));
    }

    // Keep malformed/cyclic legacy records visible instead of silently hiding them.
    final unvisited = units.where((unit) => !visited.contains(unit.id)).toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    if (unvisited.isNotEmpty) {
      treeWidgets.add(
        Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 8),
          child: Text(
            s.t('وحدات تحتاج مراجعة الارتباط', 'Units needing relationship review'),
            style: TextStyle(color: tokens.warning, fontWeight: FontWeight.bold),
          ),
        ),
      );
      for (final unit in unvisited) {
        treeWidgets.add(
          Card(
            child: ListTile(
              leading: Icon(Icons.warning_amber_rounded, color: tokens.warning),
              title: Text(unit.name),
              subtitle: Text(
                '${unit.levelLabelAr} • ${s.t("الأب غير متاح أو يوجد ارتباط دائري", "Missing parent or circular link")}',
              ),
              trailing: IconButton(
                tooltip: s.t('تعديل الوحدة', 'Edit unit'),
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => unawaited(
                  _openUnitDialog(allUnits: units, years: years, existing: unit),
                ),
              ),
            ),
          ),
        );
      }
    }

    return ListView(
      padding: const EdgeInsets.all(16),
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
                  s.t('الهيكل التعليمي', 'Educational Structure'),
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
                Text(
                  s.t(
                    'افتح المرحلة لعرض الصفوف، ثم افتح الصف لعرض الفصول والشعب التابعة له.',
                    'Expand a stage to see its levels, then expand a level to see its classes and sections.',
                  ),
                  style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                ),
              ],
            ),
            FilledButton.icon(
              onPressed: () => unawaited(_openUnitDialog(allUnits: units, years: years)),
              icon: const Icon(Icons.add),
              label: Text(s.t('إضافة وحدة تعليمية', 'Add Unit')),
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
                  'ابدأ بإضافة مرحلة تعليمية، ثم أضف الصفوف والفصول داخلها.',
                  'Start by adding a stage, then add the levels and classes beneath it.',
                )),
              ),
            ),
          )
        else
          ...treeWidgets,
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
