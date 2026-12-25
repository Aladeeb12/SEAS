import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';
import '../../domain/entities/pilot_entities.dart';

/// Stage 3 **Real School Weekly Timetable Matrix** (`Saturday–Thursday × Periods 1–7`).
///
/// Enforces:
/// 1. Cascading Hierarchical Filters: `Academic Year -> Stage/Level -> Class -> Section`.
/// 2. Eligible Teachers ONLY: add-slot dropdown lists strictly active `TeacherProfiles`
///    with an active matching `(subject, academic_unit, academic_year)` assignment —
///    NEVER exposing institution owners, admins, or accountants!
/// 3. Dual conflict prevention (Teacher double-booking + Class/Section clash).
/// 4. Configurable Bell Schedule (`Periods 1–7 + Break`) per academic year.
class TimetableScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final bool canManage;
  final String? filterTeacherId;

  const TimetableScreen({
    super.key,
    required this.institutionId,
    required this.canManage,
    this.filterTeacherId,
  });

  @override
  ConsumerState<TimetableScreen> createState() => _TimetableScreenState();
}

class _TimetableScreenState extends ConsumerState<TimetableScreen> {
  String? _selectedYearId;
  String? _selectedStageId;
  String? _selectedClassId;
  String? _selectedSectionId;

  String? get _effectiveUnitFilter => _selectedSectionId ?? _selectedClassId ?? _selectedStageId;

  Future<void> _openBellScheduleDialog(
    String yearId,
    List<TimetableBellScheduleEntity> currentBells,
  ) async {
    final s = SeasStrings.of(context);
    final s2Repo = ref.read(stage2IntegrationRepositoryProvider);
    if (currentBells.isEmpty) {
      await s2Repo.seedDefaultSevenPeriodBellSchedule(
        institutionId: widget.institutionId,
        academicYearId: yearId,
      );
    }
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('إعدادات أوقات الحصص والجرس (1–7 + الاستراحة)', 'Bell Schedule Settings (Periods 1–7)')),
        content: SizedBox(
          width: 520,
          height: 380,
          child: StreamBuilder<List<TimetableBellScheduleEntity>>(
            stream: s2Repo.watchBellSchedules(widget.institutionId, academicYearId: yearId),
            builder: (context, snap) {
              final bells = snap.data ?? const <TimetableBellScheduleEntity>[];
              if (bells.isEmpty) {
                return Center(child: Text(s.t('جاري تهيئة أوقات الحصص الافتراضية...', 'Initializing bell schedule...')));
              }
              return ListView.separated(
                itemCount: bells.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, i) {
                  final b = bells[i];
                  return ListTile(
                    dense: true,
                    leading: Icon(
                      b.isBreak ? Icons.free_breakfast_outlined : Icons.access_time,
                      color: b.isBreak ? SeasTheme.goldAccent : SeasTheme.navyPrimary,
                    ),
                    title: Text(b.label, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text('${b.startTime} — ${b.endTime}'),
                    trailing: widget.canManage
                        ? IconButton(
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            onPressed: () => unawaited(_editSingleBell(b)),
                          )
                        : null,
                  );
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.t('إغلاق', 'Close'))),
        ],
      ),
    );
  }

  Future<void> _editSingleBell(TimetableBellScheduleEntity bell) async {
    final s = SeasStrings.of(context);
    final labelCtrl = TextEditingController(text: bell.label);
    final startCtrl = TextEditingController(text: bell.startTime);
    final endCtrl = TextEditingController(text: bell.endTime);

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${s.t("تعديل توقيت", "Edit Time")} — ${bell.label}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: labelCtrl, decoration: InputDecoration(labelText: s.t('التسمية', 'Label'))),
            const SizedBox(height: 8),
            TextField(controller: startCtrl, decoration: InputDecoration(labelText: s.t('وقت البداية (HH:mm)', 'Start'))),
            const SizedBox(height: 8),
            TextField(controller: endCtrl, decoration: InputDecoration(labelText: s.t('وقت النهاية (HH:mm)', 'End'))),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
          FilledButton(
            onPressed: () async {
              await ref.read(stage2IntegrationRepositoryProvider).upsertBellSchedule(
                    id: bell.id,
                    institutionId: bell.institutionId,
                    academicYearId: bell.academicYearId,
                    periodNumber: bell.periodNumber,
                    label: labelCtrl.text.trim().isEmpty ? bell.label : labelCtrl.text.trim(),
                    startTime: startCtrl.text.trim(),
                    endTime: endCtrl.text.trim(),
                    isBreak: bell.isBreak,
                  );
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: Text(s.save),
          ),
        ],
      ),
    );
    labelCtrl.dispose();
    startCtrl.dispose();
    endCtrl.dispose();
  }

  Future<void> _openAddOrEditSlotDialog({
    required String yearId,
    required List<AcademicUnitEntity> units,
    required List<SubjectEntity> subjects,
    required List<TeacherProfileEntity> allTeacherProfiles,
    required List<TeacherAssignmentEntity> allAssignments,
    required List<TimetableBellScheduleEntity> bells,
    int initialDay = 0,
    int initialPeriod = 1,
    TimetableSlotEntity? existing,
  }) async {
    final s = SeasStrings.of(context);
    if (units.isEmpty || subjects.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t(
            'يرجى إضافة فصل/شعبة ومادة وتكليف معلم مؤهل أولاً.',
            'Add at least one class/section, subject, and eligible teacher assignment first.',
          )),
        ),
      );
      return;
    }

    var unitId = existing?.academicUnitId ?? _effectiveUnitFilter ?? units.first.id;
    var subjectId = existing?.subjectId ?? subjects.first.id;
    var dayOfWeek = existing?.dayOfWeek ?? initialDay;
    var periodNumber = existing?.periodNumber ?? initialPeriod;

    List<TeacherProfileEntity> computeEligible(String uId, String sbId) {
      final assignedKeys = <String>{
        for (final a in allAssignments)
          if (a.isActive && a.academicUnitId == uId && a.subjectId == sbId && a.academicYearId == yearId)
            a.teacherId,
      };
      return allTeacherProfiles
          .where(
            (p) =>
                p.isActive &&
                (assignedKeys.contains(p.id) || (p.userId != null && assignedKeys.contains(p.userId!))),
          )
          .toList();
    }

    var eligibleTeachers = computeEligible(unitId, subjectId);
    String? selectedTeacherKey = existing?.teacherId ??
        (eligibleTeachers.isNotEmpty
            ? (eligibleTeachers.first.userId ?? eligibleTeachers.first.id)
            : null);

    TimetableBellScheduleEntity? findBell(int p) {
      final matches = bells.where((b) => !b.isBreak && b.periodNumber == p);
      return matches.isNotEmpty ? matches.first : null;
    }
    final defaultBell = findBell(periodNumber);
    final startCtrl = TextEditingController(text: existing?.startTime ?? defaultBell?.startTime ?? '08:00');
    final endCtrl = TextEditingController(text: existing?.endTime ?? defaultBell?.endTime ?? '08:45');
    final roomCtrl = TextEditingController(text: existing?.roomName ?? '');
    String? err;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(
            existing == null
                ? s.t('إضافة حصة إلى الجدول الدراسي', 'Add Timetable Slot')
                : s.t('تفاصيل / تعديل الحصة', 'Slot Details / Edit'),
          ),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<String>(
                    value: units.any((u) => u.id == unitId) ? unitId : units.first.id,
                    decoration: InputDecoration(labelText: s.t('الفصل / الشعبة *', 'Class / Section *')),
                    items: [for (final u in units) DropdownMenuItem<String>(value: u.id, child: Text('${u.name} (${u.levelLabelAr})'))],
                    onChanged: (v) {
                      if (v == null) return;
                      setDlg(() {
                        unitId = v;
                        eligibleTeachers = computeEligible(unitId, subjectId);
                        selectedTeacherKey = eligibleTeachers.isNotEmpty
                            ? (eligibleTeachers.first.userId ?? eligibleTeachers.first.id)
                            : null;
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: subjects.any((sb) => sb.id == subjectId) ? subjectId : subjects.first.id,
                    decoration: InputDecoration(labelText: s.t('المادة الدراسية *', 'Subject *')),
                    items: [for (final sub in subjects) DropdownMenuItem<String>(value: sub.id, child: Text(sub.name))],
                    onChanged: (v) {
                      if (v == null) return;
                      setDlg(() {
                        subjectId = v;
                        eligibleTeachers = computeEligible(unitId, subjectId);
                        selectedTeacherKey = eligibleTeachers.isNotEmpty
                            ? (eligibleTeachers.first.userId ?? eligibleTeachers.first.id)
                            : null;
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  if (eligibleTeachers.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: SeasTheme.warningAmber.withAlpha(35),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        s.t(
                          'لا يوجد معلم مكلّف بنشاط لهذه المادة في هذه الشعبة/السنة. عيّن معلماً مؤهلاً من شاشة «المعلمين والتكليفات» أولاً.',
                          'No eligible teacher has an active assignment for this subject/section/year. Assign a qualified teacher first.',
                        ),
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                    )
                  else
                    DropdownButtonFormField<String>(
                      value: eligibleTeachers.any((t) => (t.userId ?? t.id) == selectedTeacherKey)
                          ? selectedTeacherKey
                          : (eligibleTeachers.first.userId ?? eligibleTeachers.first.id),
                      decoration: InputDecoration(labelText: s.t('المعلم المؤهل (حسب التكليف النشط فقط) *', 'Eligible Assigned Teacher *')),
                      items: [
                        for (final t in eligibleTeachers)
                          DropdownMenuItem<String>(
                            value: t.userId ?? t.id,
                            child: Text(t.fullName),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) setDlg(() => selectedTeacherKey = v);
                      },
                    ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          value: dayOfWeek,
                          decoration: InputDecoration(labelText: s.t('اليوم', 'Day')),
                          items: [
                            for (var d = 0; d < 6; d++)
                              DropdownMenuItem<int>(
                                value: d,
                                child: Text(
                                  s.isArabic ? TimetableSlotEntity.dayLabelAr(d) : TimetableSlotEntity.dayLabelEn(d),
                                ),
                              ),
                          ],
                          onChanged: (v) {
                            if (v != null) setDlg(() => dayOfWeek = v);
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          value: periodNumber.clamp(1, 7),
                          decoration: InputDecoration(labelText: s.t('الحصة (1–7)', 'Period (1–7)')),
                          items: [
                            for (var p = 1; p <= 7; p++)
                              DropdownMenuItem<int>(value: p, child: Text('${s.t("الحصة", "P")} $p')),
                          ],
                          onChanged: (v) {
                            if (v == null) return;
                            final b = findBell(v);
                            setDlg(() {
                              periodNumber = v;
                              if (b != null) {
                                startCtrl.text = b.startTime;
                                endCtrl.text = b.endTime;
                              }
                            });
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: startCtrl,
                          decoration: InputDecoration(labelText: s.t('من (HH:mm)', 'Start')),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: endCtrl,
                          decoration: InputDecoration(labelText: s.t('إلى (HH:mm)', 'End')),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: roomCtrl,
                    decoration: InputDecoration(labelText: s.t('القاعة (اختياري)', 'Room (optional)')),
                  ),
                  if (err != null) ...[
                    const SizedBox(height: 10),
                    Text(err!, style: const TextStyle(color: SeasTheme.dangerRed, fontSize: 12.5)),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            if (existing != null && widget.canManage)
              TextButton(
                onPressed: () async {
                  await ref.read(pilotOperationsRepositoryProvider).deleteTimetableSlot(existing.id);
                  if (ctx.mounted) Navigator.of(ctx).pop();
                },
                style: TextButton.styleFrom(foregroundColor: SeasTheme.dangerRed),
                child: Text(s.t('حذف الحصة', 'Delete')),
              ),
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            if (widget.canManage)
              FilledButton(
                onPressed: eligibleTeachers.isEmpty || selectedTeacherKey == null
                    ? null
                    : () async {
                        try {
                          // Enforce Stage 2/3 teacher eligibility check locally before write
                          final chosenProfile = eligibleTeachers.firstWhere(
                            (t) => (t.userId ?? t.id) == selectedTeacherKey,
                          );
                          final eligible = await ref
                              .read(stage2IntegrationRepositoryProvider)
                              .isTeacherEligibleForTimetable(
                                institutionId: widget.institutionId,
                                academicUnitId: unitId,
                                subjectId: subjectId,
                                teacherProfileId: chosenProfile.id,
                              );
                          if (!eligible) {
                            setDlg(() => err = s.t(
                                  'المعلم المحدد غير مؤهل أو لا يملك تكليفاً نشطاً لهذه المادة/الشعبة.',
                                  'Selected teacher is not actively assigned to this subject/section.',
                                ));
                            return;
                          }

                          await ref.read(pilotOperationsRepositoryProvider).upsertTimetableSlot(
                                id: existing?.id,
                                institutionId: widget.institutionId,
                                academicYearId: yearId,
                                academicUnitId: unitId,
                                subjectId: subjectId,
                                teacherId: selectedTeacherKey!,
                                dayOfWeek: dayOfWeek,
                                periodNumber: periodNumber,
                                startTime: startCtrl.text.trim(),
                                endTime: endCtrl.text.trim(),
                                roomName: roomCtrl.text.trim().isEmpty ? null : roomCtrl.text.trim(),
                              );
                          if (ctx.mounted) Navigator.of(ctx).pop();
                        } catch (e) {
                          setDlg(() => err = s.t('تعذر حفظ الحصة. تحقق من تعارض الوقت وصلاحياتك ثم حاول مجدداً.', 'Could not save the lesson. Check for a time conflict and verify your permissions.'));
                        }
                      },
                child: Text(s.save),
              ),
          ],
        ),
      ),
    );
    startCtrl.dispose();
    endCtrl.dispose();
    roomCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);

    return StreamBuilder<List<AcademicYearEntity>>(
      stream: instRepo.watchAcademicYears(widget.institutionId),
      builder: (context, yearsSnap) {
        final years = yearsSnap.data ?? const <AcademicYearEntity>[];
        final activeYearId = (_selectedYearId != null && years.any((y) => y.id == _selectedYearId))
            ? _selectedYearId!
            : (years.isNotEmpty ? years.first.id : null);

        return StreamBuilder<List<AcademicUnitEntity>>(
          stream: instRepo.watchAcademicUnits(widget.institutionId),
          builder: (context, unitsSnap) {
            final allUnits = unitsSnap.data ?? const <AcademicUnitEntity>[];
            final yearUnits = activeYearId == null
                ? allUnits
                : allUnits.where((u) => u.academicYearId == null || u.academicYearId == activeYearId).toList();

            // Hierarchical cascading filters: Stage/Level -> Class -> Section
            final stages = yearUnits.where((u) => u.parentId == null).toList();
            final classes = _selectedStageId == null
                ? const <AcademicUnitEntity>[]
                : yearUnits.where((u) => u.parentId == _selectedStageId).toList();
            final sections = _selectedClassId == null
                ? const <AcademicUnitEntity>[]
                : yearUnits.where((u) => u.parentId == _selectedClassId).toList();

            return StreamBuilder<List<SubjectEntity>>(
              stream: instRepo.watchSubjects(widget.institutionId),
              builder: (context, subjSnap) {
                final subjects = subjSnap.data ?? const <SubjectEntity>[];
                return StreamBuilder<List<TeacherProfileEntity>>(
                  stream: s2Repo.watchTeacherProfiles(widget.institutionId),
                  builder: (context, profSnap) {
                    final teacherProfiles = profSnap.data ?? const <TeacherProfileEntity>[];
                    return StreamBuilder<List<TeacherAssignmentEntity>>(
                      stream: instRepo.watchTeacherAssignments(widget.institutionId),
                      builder: (context, assignSnap) {
                        final assignments = assignSnap.data ?? const <TeacherAssignmentEntity>[];
                        return StreamBuilder<List<TimetableBellScheduleEntity>>(
                          stream: s2Repo.watchBellSchedules(widget.institutionId, academicYearId: activeYearId),
                          builder: (context, bellSnap) {
                            final bells = bellSnap.data ?? const <TimetableBellScheduleEntity>[];
                            return StreamBuilder<List<TimetableSlotEntity>>(
                              stream: pilotRepo.watchTimetable(
                                widget.institutionId,
                                academicUnitId: _effectiveUnitFilter,
                                teacherId: widget.filterTeacherId,
                              ),
                              builder: (context, slotsSnap) {
                                final slots = slotsSnap.data ?? const <TimetableSlotEntity>[];
                                final subjMap = {for (final sb in subjects) sb.id: sb.name};
                                final unitMap = {for (final u in allUnits) u.id: u.name};
                                final teachMap = <String, String>{
                                  for (final t in teacherProfiles) t.id: t.fullName,
                                  for (final t in teacherProfiles)
                                    if (t.userId != null) t.userId!: t.fullName,
                                };
                                final bellByPeriod = <int, TimetableBellScheduleEntity>{
                                  for (final b in bells)
                                    if (!b.isBreak) b.periodNumber: b,
                                };

                                return Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      // Header & Actions
                                      Wrap(
                                        spacing: 10,
                                        runSpacing: 8,
                                        alignment: WrapAlignment.spaceBetween,
                                        crossAxisAlignment: WrapCrossAlignment.center,
                                        children: [
                                          Text(
                                            s.t('الجدول الدراسي الأسبوعي (السبت – الخميس × الحصص 1–7)', 'Weekly School Timetable (Sat–Thu × Periods 1–7)'),
                                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                                          ),
                                          Wrap(
                                            spacing: 8,
                                            children: [
                                              if (activeYearId != null)
                                                OutlinedButton.icon(
                                                  onPressed: () => unawaited(_openBellScheduleDialog(activeYearId, bells)),
                                                  icon: const Icon(Icons.notifications_active_outlined, size: 18),
                                                  label: Text(s.t('أوقات الجرس', 'Bell Schedule')),
                                                ),
                                              if (widget.canManage && activeYearId != null)
                                                FilledButton.icon(
                                                  onPressed: () => unawaited(
                                                    _openAddOrEditSlotDialog(
                                                      yearId: activeYearId,
                                                      units: yearUnits,
                                                      subjects: subjects,
                                                      allTeacherProfiles: teacherProfiles,
                                                      allAssignments: assignments,
                                                      bells: bells,
                                                    ),
                                                  ),
                                                  icon: const Icon(Icons.add),
                                                  label: Text(s.t('إضافة حصة', 'Add Slot')),
                                                ),
                                            ],
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 12),

                                      // Cascading Hierarchical Filters: Year -> Level -> Class -> Section
                                      Wrap(
                                        spacing: 10,
                                        runSpacing: 8,
                                        children: [
                                          if (years.isNotEmpty)
                                            SizedBox(
                                              width: 190,
                                              child: DropdownButtonFormField<String>(
                                                value: activeYearId,
                                                isDense: true,
                                                decoration: InputDecoration(labelText: s.t('السنة الدراسية', 'Academic Year')),
                                                items: [
                                                  for (final y in years)
                                                    DropdownMenuItem<String>(value: y.id, child: Text(y.name)),
                                                ],
                                                onChanged: (v) => setState(() {
                                                  _selectedYearId = v;
                                                  _selectedStageId = null;
                                                  _selectedClassId = null;
                                                  _selectedSectionId = null;
                                                }),
                                              ),
                                            ),
                                          SizedBox(
                                            width: 190,
                                            child: DropdownButtonFormField<String?>(
                                              value: stages.any((u) => u.id == _selectedStageId) ? _selectedStageId : null,
                                              isDense: true,
                                              decoration: InputDecoration(labelText: s.t('المرحلة / المستوى', 'Stage / Level')),
                                              items: [
                                                DropdownMenuItem<String?>(value: null, child: Text(s.t('الكل', 'All'))),
                                                for (final st in stages)
                                                  DropdownMenuItem<String?>(value: st.id, child: Text(st.name)),
                                              ],
                                              onChanged: (v) => setState(() {
                                                _selectedStageId = v;
                                                _selectedClassId = null;
                                                _selectedSectionId = null;
                                              }),
                                            ),
                                          ),
                                          if (classes.isNotEmpty)
                                            SizedBox(
                                              width: 190,
                                              child: DropdownButtonFormField<String?>(
                                                value: classes.any((u) => u.id == _selectedClassId) ? _selectedClassId : null,
                                                isDense: true,
                                                decoration: InputDecoration(labelText: s.t('الصف', 'Class')),
                                                items: [
                                                  DropdownMenuItem<String?>(value: null, child: Text(s.t('الكل', 'All'))),
                                                  for (final c in classes)
                                                    DropdownMenuItem<String?>(value: c.id, child: Text(c.name)),
                                                ],
                                                onChanged: (v) => setState(() {
                                                  _selectedClassId = v;
                                                  _selectedSectionId = null;
                                                }),
                                              ),
                                            ),
                                          if (sections.isNotEmpty)
                                            SizedBox(
                                              width: 190,
                                              child: DropdownButtonFormField<String?>(
                                                value: sections.any((u) => u.id == _selectedSectionId) ? _selectedSectionId : null,
                                                isDense: true,
                                                decoration: InputDecoration(labelText: s.t('الشعبة', 'Section')),
                                                items: [
                                                  DropdownMenuItem<String?>(value: null, child: Text(s.t('الكل', 'All'))),
                                                  for (final sec in sections)
                                                    DropdownMenuItem<String?>(value: sec.id, child: Text(sec.name)),
                                                ],
                                                onChanged: (v) => setState(() => _selectedSectionId = v),
                                              ),
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 14),

                                      // Real Weekly Matrix Grid (Saturday..Thursday rows x Periods 1..7 columns)
                                      Expanded(
                                        child: SingleChildScrollView(
                                          scrollDirection: Axis.vertical,
                                          child: SingleChildScrollView(
                                            scrollDirection: Axis.horizontal,
                                            child: DataTable(
                                              headingRowColor: WidgetStatePropertyAll(
                                                tokens.primaryNavy.withAlpha(24),
                                              ),
                                              border: TableBorder.all(
                                                color: tokens.cardBorder,
                                                borderRadius: BorderRadius.circular(8),
                                              ),
                                              dataRowMinHeight: 68,
                                              dataRowMaxHeight: 84,
                                              columns: [
                                                DataColumn(
                                                  label: Text(
                                                    s.t('اليوم / الحصة', 'Day / Period'),
                                                    style: const TextStyle(fontWeight: FontWeight.bold),
                                                  ),
                                                ),
                                                for (var p = 1; p <= 7; p++)
                                                  DataColumn(
                                                    label: Column(
                                                      mainAxisAlignment: MainAxisAlignment.center,
                                                      children: [
                                                        Text(
                                                          '${s.t("الحصة", "P")} $p',
                                                          style: const TextStyle(fontWeight: FontWeight.bold),
                                                        ),
                                                        if (bellByPeriod[p] != null)
                                                          Text(
                                                            '${bellByPeriod[p]!.startTime}-${bellByPeriod[p]!.endTime}',
                                                            style: TextStyle(fontSize: 10.5, color: tokens.textSecondary),
                                                          ),
                                                      ],
                                                    ),
                                                  ),
                                              ],
                                              rows: [
                                                for (var d = 0; d < 6; d++)
                                                  DataRow(
                                                    cells: [
                                                      DataCell(
                                                        Text(
                                                          s.isArabic
                                                              ? TimetableSlotEntity.dayLabelAr(d)
                                                              : TimetableSlotEntity.dayLabelEn(d),
                                                          style: const TextStyle(fontWeight: FontWeight.bold),
                                                        ),
                                                      ),
                                                      for (var p = 1; p <= 7; p++)
                                                        _buildMatrixCell(
                                                          context: context,
                                                          day: d,
                                                          period: p,
                                                          cellSlots: slots
                                                              .where((sl) => sl.dayOfWeek == d && sl.periodNumber == p)
                                                              .toList(),
                                                          subjMap: subjMap,
                                                          teachMap: teachMap,
                                                          unitMap: unitMap,
                                                          activeYearId: activeYearId,
                                                          yearUnits: yearUnits,
                                                          subjects: subjects,
                                                          teacherProfiles: teacherProfiles,
                                                          assignments: assignments,
                                                          bells: bells,
                                                        ),
                                                    ],
                                                  ),
                                              ],
                                            ),
                                          ),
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
              },
            );
          },
        );
      },
    );
  }

  DataCell _buildMatrixCell({
    required BuildContext context,
    required int day,
    required int period,
    required List<TimetableSlotEntity> cellSlots,
    required Map<String, String> subjMap,
    required Map<String, String> teachMap,
    required Map<String, String> unitMap,
    required String? activeYearId,
    required List<AcademicUnitEntity> yearUnits,
    required List<SubjectEntity> subjects,
    required List<TeacherProfileEntity> teacherProfiles,
    required List<TeacherAssignmentEntity> assignments,
    required List<TimetableBellScheduleEntity> bells,
  }) {
    final tokens = SeasTheme.tokensOf(context);
    if (cellSlots.isEmpty) {
      return DataCell(
        InkWell(
          onTap: widget.canManage && activeYearId != null
              ? () => unawaited(
                    _openAddOrEditSlotDialog(
                      yearId: activeYearId,
                      units: yearUnits,
                      subjects: subjects,
                      allTeacherProfiles: teacherProfiles,
                      allAssignments: assignments,
                      bells: bells,
                      initialDay: day,
                      initialPeriod: period,
                    ),
                  )
              : null,
          child: SizedBox(
            width: 132,
            height: 60,
            child: Center(
              child: Icon(
                widget.canManage ? Icons.add_circle_outline : Icons.remove,
                size: 16,
                color: tokens.textSecondary.withAlpha(110),
              ),
            ),
          ),
        ),
      );
    }

    final slot = cellSlots.first;
    final subjectName = subjMap[slot.subjectId] ?? slot.subjectId;
    final teacherName = teachMap[slot.teacherId] ?? slot.teacherId;
    final unitName = unitMap[slot.academicUnitId] ?? '';
    return DataCell(
      InkWell(
        onTap: activeYearId == null
            ? null
            : () => unawaited(
                  _openAddOrEditSlotDialog(
                    yearId: activeYearId,
                    units: yearUnits,
                    subjects: subjects,
                    allTeacherProfiles: teacherProfiles,
                    allAssignments: assignments,
                    bells: bells,
                    initialDay: day,
                    initialPeriod: period,
                    existing: slot,
                  ),
                ),
        child: Container(
          width: 132,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          decoration: BoxDecoration(
            color: tokens.tealAccent.withAlpha(24),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: tokens.tealAccent.withAlpha(90)),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                subjectName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
              ),
              Text(
                teacherName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: tokens.textSecondary),
              ),
              if (_effectiveUnitFilter == null && unitName.isNotEmpty)
                Text(
                  unitName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, color: tokens.primaryNavy),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
