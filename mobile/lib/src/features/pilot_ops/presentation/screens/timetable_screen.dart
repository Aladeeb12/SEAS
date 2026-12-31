import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/app_preferences_providers.dart';
import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/widgets/seas_modern_ui.dart';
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
  final ScrollController _horizontalCtrl = ScrollController();
  final ScrollController _verticalCtrl = ScrollController();
  String? _selectedYearId;
  String? _selectedStageId;
  String? _selectedClassId;
  String? _selectedSectionId;

  @override
  void dispose() {
    _horizontalCtrl.dispose();
    _verticalCtrl.dispose();
    super.dispose();
  }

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
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: labelCtrl, decoration: InputDecoration(labelText: s.t('التسمية', 'Label'))),
              const SizedBox(height: 10),
              SeasTimePickerField(
                controller: startCtrl,
                labelText: s.t('وقت بداية الحصة (اختيار تفاعلي)', 'Start Time'),
              ),
              const SizedBox(height: 10),
              SeasTimePickerField(
                controller: endCtrl,
                labelText: s.t('وقت نهاية الحصة (اختيار تفاعلي)', 'End Time'),
              ),
            ],
          ),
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

  Future<void> _openScheduleFreedomDialog(SchoolScheduleConfig current) async {
    final s = SeasStrings.of(context);
    final selectedDays = Set<int>.from(current.workDays);
    var periods = current.periodsPerDay;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('تخصيص أيام الدوام وعدد الحصص اليومية', 'Customize Workdays & Daily Periods')),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  s.t('اختر أيام الدوام الأسبوعي بحرية حسب نظام مؤسستك:', 'Select active school workdays:'),
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (var d = 0; d < 7; d++)
                      FilterChip(
                        label: Text(
                          s.isArabic ? TimetableSlotEntity.dayLabelAr(d) : TimetableSlotEntity.dayLabelEn(d),
                        ),
                        selected: selectedDays.contains(d),
                        onSelected: (on) {
                          setDlg(() {
                            if (on) {
                              selectedDays.add(d);
                            } else if (selectedDays.length > 1) {
                              selectedDays.remove(d);
                            }
                          });
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  '${s.t("عدد الحصص اليومية", "Daily Periods")}: $periods',
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
                Slider(
                  value: periods.toDouble(),
                  min: 4,
                  max: 10,
                  divisions: 6,
                  label: '$periods',
                  onChanged: (v) => setDlg(() => periods = v.round()),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                await ref.read(schoolScheduleConfigProvider.notifier).updateConfig(
                      workDays: selectedDays.toList()..sort(),
                      periodsPerDay: periods,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: Text(s.save),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openAddOrEditSlotDialog({
    required String yearId,
    required String? defaultUnitId,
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
    final assignableUnits = units.where((u) => u.unitLevel != 'stage').toList();
    final usableUnits = assignableUnits.isNotEmpty ? assignableUnits : units;
    if (usableUnits.isEmpty || subjects.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t(
            'يرجى إضافة فصل/شعبة ومادة في الهيكل التعليمي أولاً.',
            'Add at least one class/section and subject first.',
          )),
        ),
      );
      return;
    }

    final unitById = <String, AcademicUnitEntity>{for (final u in units) u.id: u};
    final allActiveTeachers = allTeacherProfiles.where((p) => p.isActive).toList();
    var unitId = existing?.academicUnitId ??
        (defaultUnitId != null && usableUnits.any((u) => u.id == defaultUnitId)
            ? defaultUnitId
            : usableUnits.first.id);
    var dayOfWeek = existing?.dayOfWeek ?? initialDay;
    var periodNumber = existing?.periodNumber ?? initialPeriod;
    var allowExtraGradeSubjects = false;

    // Deduplicated subjects strictly for the selected Grade / Section (ZERO duplicate names!)
    List<SubjectEntity> gradeSubjectsFor(String targetUnitId) {
      final resolved = AcademicUnitSorter.subjectsForUnit(
        unitId: targetUnitId,
        allUnits: units,
        allSubjects: subjects,
        deduplicateByName: true,
      );
      return resolved.isNotEmpty
          ? resolved
          : AcademicUnitSorter.subjectsForUnit(
              unitId: null,
              allUnits: units,
              allSubjects: subjects,
              deduplicateByName: true,
            );
    }

    // Subjects linked to a specific Teacher in this Grade/Section (by active assignment OR specialization!)
    List<SubjectEntity> teacherSubjectsFor(TeacherProfileEntity? teacher, String targetUnitId) {
      final gradeSubs = gradeSubjectsFor(targetUnitId);
      if (teacher == null || allowExtraGradeSubjects) return gradeSubs;

      final teacherKeys = <String>{
        teacher.id,
        if (teacher.userId != null) teacher.userId!,
      };
      final assignedSubIds = <String>{
        for (final a in allAssignments)
          if (a.isActive &&
              a.academicYearId == yearId &&
              teacherKeys.contains(a.teacherId) &&
              AcademicUnitSorter.assignmentCoversUnit(
                assignedUnitId: a.academicUnitId,
                targetUnitId: targetUnitId,
                unitById: unitById,
              ))
            a.subjectId,
      };
      final assignedNormNames = <String>{
        for (final sb in subjects)
          if (assignedSubIds.contains(sb.id)) AcademicUnitSorter.normalizeArabic(sb.name),
      };

      final matchedByAssignment = gradeSubs
          .where(
            (sb) =>
                assignedSubIds.contains(sb.id) ||
                assignedNormNames.contains(AcademicUnitSorter.normalizeArabic(sb.name)),
          )
          .toList();
      if (matchedByAssignment.isNotEmpty) return matchedByAssignment;

      final spec = teacher.specialization ?? '';
      if (spec.contains('مربي')) return gradeSubs;
      if (spec.trim().isNotEmpty) {
        final normSpec = AcademicUnitSorter.normalizeArabic(spec);
        final matchedBySpec = gradeSubs
            .where((sb) => normSpec.contains(AcademicUnitSorter.normalizeArabic(sb.name)))
            .toList();
        if (matchedBySpec.isNotEmpty) return matchedBySpec;
      }
      return gradeSubs;
    }

    TeacherProfileEntity? findTeacherByKey(String? key) {
      if (key == null) return null;
      for (final t in allActiveTeachers) {
        if (t.id == key || t.userId == key) return t;
      }
      return null;
    }

    String? selectedTeacherKey = existing?.teacherId ??
        (allActiveTeachers.isNotEmpty
            ? (allActiveTeachers.first.userId ?? allActiveTeachers.first.id)
            : null);
    var visibleSubjects = teacherSubjectsFor(findTeacherByKey(selectedTeacherKey), unitId);
    var subjectId = existing?.subjectId != null && visibleSubjects.any((sb) => sb.id == existing!.subjectId)
        ? existing!.subjectId
        : (existing?.subjectId ?? visibleSubjects.first.id);
    if (!visibleSubjects.any((sb) => sb.id == subjectId)) {
      allowExtraGradeSubjects = true;
      visibleSubjects = gradeSubjectsFor(unitId);
      if (!visibleSubjects.any((sb) => sb.id == subjectId)) {
        subjectId = visibleSubjects.first.id;
      }
    }

    final scheduleCfg = ref.read(schoolScheduleConfigProvider);
    TimetableBellScheduleEntity? findBell(int p) {
      final matches = bells.where((b) => !b.isBreak && b.periodNumber == p);
      return matches.isNotEmpty ? matches.first : null;
    }
    final defaultBell = findBell(periodNumber);
    final startCtrl = TextEditingController(text: existing?.startTime ?? defaultBell?.startTime ?? '07:45');
    final endCtrl = TextEditingController(text: existing?.endTime ?? defaultBell?.endTime ?? '08:30');
    final roomCtrl = TextEditingController(text: existing?.roomName ?? '');
    String? err;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final currentTeacher = findTeacherByKey(selectedTeacherKey);
          visibleSubjects = teacherSubjectsFor(currentTeacher, unitId);
          if (!visibleSubjects.any((sb) => sb.id == subjectId) && visibleSubjects.isNotEmpty) {
            subjectId = visibleSubjects.first.id;
          }

          return AlertDialog(
            title: Text(
              existing == null
                  ? s.t('إضافة حصة إلى الجدول الدراسي', 'Add Timetable Slot')
                  : s.t('تفاصيل / تعديل الحصة', 'Slot Details / Edit'),
            ),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SeasSearchableSelect<String>(
                      labelText: s.t('الفصل / الشعبة *', 'Class / Section *'),
                      value: usableUnits.any((u) => u.id == unitId) ? unitId : usableUnits.first.id,
                      prefixIcon: Icons.meeting_room_outlined,
                      options: [
                        for (final u in usableUnits)
                          SeasSelectOption<String>(
                            value: u.id,
                            label: u.name,
                            subtitle: u.levelLabelAr,
                          ),
                      ],
                      onChanged: widget.canManage
                          ? (v) => setDlg(() {
                                unitId = v;
                                visibleSubjects = teacherSubjectsFor(findTeacherByKey(selectedTeacherKey), unitId);
                                if (visibleSubjects.isNotEmpty) {
                                  subjectId = visibleSubjects.first.id;
                                }
                              })
                          : null,
                    ),
                    const SizedBox(height: 10),
                    if (allActiveTeachers.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: SeasTheme.warningAmber.withAlpha(35),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          s.t(
                            'لا يوجد معلمون نشطون في المؤسسة بعد. أضف معلماً من شاشة «المعلمين» أولاً.',
                            'No active teachers exist yet. Add a teacher in the Teachers screen first.',
                          ),
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                        ),
                      )
                    else
                      SeasSearchableSelect<String>(
                        labelText: s.t('المعلم / المعلمة * (يختار مواده تلقائياً)', 'Teacher * (Auto-selects assigned subjects)'),
                        value: allActiveTeachers.any((t) => (t.userId ?? t.id) == selectedTeacherKey)
                            ? selectedTeacherKey
                            : (allActiveTeachers.first.userId ?? allActiveTeachers.first.id),
                        prefixIcon: Icons.person_outline_rounded,
                        options: [
                          for (final t in allActiveTeachers)
                            SeasSelectOption<String>(
                              value: t.userId ?? t.id,
                              label: t.fullName,
                              subtitle: t.specialization ?? s.t('معلم', 'Teacher'),
                              searchKeywords: '${t.employeeCode ?? ""} ${t.specialization ?? ""}',
                            ),
                        ],
                        onChanged: widget.canManage
                            ? (v) => setDlg(() {
                                  selectedTeacherKey = v;
                                  final tSubjs = teacherSubjectsFor(findTeacherByKey(v), unitId);
                                  if (tSubjs.isNotEmpty) {
                                    subjectId = tSubjs.first.id;
                                  }
                                })
                            : null,
                      ),
                    const SizedBox(height: 10),
                    SeasSearchableSelect<String>(
                      labelText: allowExtraGradeSubjects
                          ? s.t('المادة الدراسية (جميع مواد الصف — بدون تكرار) *', 'Subject (All Grade Subjects) *')
                          : s.t('المادة الدراسية (مواد المعلم المكلّف بها) *', 'Subject (Teacher Assigned Subjects) *'),
                      value: visibleSubjects.any((sb) => sb.id == subjectId)
                          ? subjectId
                          : (visibleSubjects.isNotEmpty ? visibleSubjects.first.id : subjects.first.id),
                      prefixIcon: Icons.menu_book_outlined,
                      options: [
                        for (final sub in visibleSubjects)
                          SeasSelectOption<String>(
                            value: sub.id,
                            label: sub.name,
                            subtitle: sub.code,
                          ),
                      ],
                      onChanged: widget.canManage ? (v) => setDlg(() => subjectId = v) : null,
                    ),
                    if (widget.canManage && allActiveTeachers.isNotEmpty)
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          s.t('ربط المعلم بمادة إضافية من مواد هذا الصف',
                              'Allow linking teacher to another subject of this grade'),
                          style: const TextStyle(fontSize: 12.2, fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          s.t('يحفظ التكليف التدريسي للمعلم تلقائياً عند إضافة الحصة دون الحاجة للرجوع لشاشة المعلمين.',
                              'Auto-creates the teaching assignment on save.'),
                          style: const TextStyle(fontSize: 11),
                        ),
                        value: allowExtraGradeSubjects,
                        onChanged: (v) => setDlg(() {
                          allowExtraGradeSubjects = v;
                          final nextSubs = teacherSubjectsFor(findTeacherByKey(selectedTeacherKey), unitId);
                          if (nextSubs.isNotEmpty && !nextSubs.any((sb) => sb.id == subjectId)) {
                            subjectId = nextSubs.first.id;
                          }
                        }),
                      ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<int>(
                            isExpanded: true,
                            value: scheduleCfg.workDays.contains(dayOfWeek) ? dayOfWeek : scheduleCfg.workDays.first,
                            decoration: InputDecoration(labelText: s.t('اليوم', 'Day')),
                            items: [
                              for (final d in scheduleCfg.workDays)
                                DropdownMenuItem<int>(
                                  value: d,
                                  child: Text(
                                    s.isArabic ? TimetableSlotEntity.dayLabelAr(d) : TimetableSlotEntity.dayLabelEn(d),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: widget.canManage
                                ? (v) {
                                    if (v != null) setDlg(() => dayOfWeek = v);
                                  }
                                : null,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: DropdownButtonFormField<int>(
                            isExpanded: true,
                            value: periodNumber.clamp(1, scheduleCfg.periodsPerDay),
                            decoration: InputDecoration(
                              labelText: '${s.t("الحصة", "Period")} (1–${scheduleCfg.periodsPerDay})',
                            ),
                            items: [
                              for (var p = 1; p <= scheduleCfg.periodsPerDay; p++)
                                DropdownMenuItem<int>(
                                  value: p,
                                  child: Text(
                                    '${s.t("الحصة", "P")} $p',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: widget.canManage
                                ? (v) {
                                    if (v == null) return;
                                    final b = findBell(v);
                                    setDlg(() {
                                      periodNumber = v;
                                      if (b != null) {
                                        startCtrl.text = b.startTime;
                                        endCtrl.text = b.endTime;
                                      }
                                    });
                                  }
                                : null,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: SeasTimePickerField(
                            controller: startCtrl,
                            labelText: s.t('وقت البداية', 'Start Time'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: SeasTimePickerField(
                            controller: endCtrl,
                            labelText: s.t('وقت النهاية', 'End Time'),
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
                  onPressed: allActiveTeachers.isEmpty || selectedTeacherKey == null
                      ? null
                      : () async {
                          try {
                            final chosenProfile = allActiveTeachers.firstWhere(
                              (t) => (t.userId ?? t.id) == selectedTeacherKey,
                            );
                            var eligible = await ref
                                .read(stage2IntegrationRepositoryProvider)
                                .isTeacherEligibleForTimetable(
                                  institutionId: widget.institutionId,
                                  academicUnitId: unitId,
                                  subjectId: subjectId,
                                  teacherProfileId: chosenProfile.id,
                                );
                            if (!eligible) {
                              // Auto-link teacher to this subject & class/section seamlessly!
                              await ref.read(institutionalRepositoryProvider).upsertTeacherAssignment(
                                    institutionId: widget.institutionId,
                                    teacherId: chosenProfile.userId ?? chosenProfile.id,
                                    subjectId: subjectId,
                                    academicUnitId: unitId,
                                    academicYearId: yearId,
                                  );
                              eligible = true;
                            }

                            await ref.read(pilotOperationsRepositoryProvider).upsertTimetableSlot(
                                  id: existing?.id,
                                  institutionId: widget.institutionId,
                                  academicYearId: yearId,
                                  academicUnitId: unitId,
                                  subjectId: subjectId,
                                  teacherId: chosenProfile.userId ?? chosenProfile.id,
                                  teacherProfileId: chosenProfile.id,
                                  dayOfWeek: dayOfWeek,
                                  periodNumber: periodNumber,
                                  startTime: startCtrl.text.trim(),
                                  endTime: endCtrl.text.trim(),
                                  roomName: roomCtrl.text.trim().isEmpty ? null : roomCtrl.text.trim(),
                                );
                            if (ctx.mounted) Navigator.of(ctx).pop();
                          } catch (e) {
                            setDlg(() => err = e.toString().replaceFirst('Bad state: ', ''));
                          }
                        },
                  child: Text(s.save),
                ),
            ],
          );
        },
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

            // Hierarchical cascading filters: Stage -> Class (1..12) -> Section (أ، ب...)
            // Dedicated to a specific Class/Section for school management (NO "الكل" clutter!).
            final isTeacherPersonalView = widget.filterTeacherId != null;
            final stages = yearUnits.where((u) => u.unitLevel == 'stage' || u.parentId == null).toList();
            final effectiveStageId = isTeacherPersonalView
                ? (stages.any((u) => u.id == _selectedStageId) ? _selectedStageId : null)
                : (stages.any((u) => u.id == _selectedStageId)
                    ? _selectedStageId
                    : (stages.isNotEmpty ? stages.first.id : null));

            final classes = effectiveStageId == null
                ? yearUnits.where((u) => u.unitLevel == 'class' || u.unitLevel == 'level').toList()
                : yearUnits.where((u) => u.parentId == effectiveStageId).toList();
            final effectiveClassId = isTeacherPersonalView
                ? (classes.any((u) => u.id == _selectedClassId) ? _selectedClassId : null)
                : (classes.any((u) => u.id == _selectedClassId)
                    ? _selectedClassId
                    : (classes.isNotEmpty ? classes.first.id : null));

            final sections = effectiveClassId == null
                ? const <AcademicUnitEntity>[]
                : yearUnits.where((u) => u.parentId == effectiveClassId).toList();
            final effectiveSectionId = isTeacherPersonalView
                ? (sections.any((u) => u.id == _selectedSectionId) ? _selectedSectionId : null)
                : (sections.any((u) => u.id == _selectedSectionId)
                    ? _selectedSectionId
                    : (sections.isNotEmpty ? sections.first.id : null));

            final resolvedUnitFilter = effectiveSectionId ?? effectiveClassId ?? effectiveStageId;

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
                            final scheduleCfg = ref.watch(schoolScheduleConfigProvider);
                            // Unified teacher ID resolution: matches BOTH userId AND linked teacher_profile.id!
                            Set<String>? resolvedTeacherIds;
                            if (widget.filterTeacherId != null) {
                              resolvedTeacherIds = <String>{widget.filterTeacherId!};
                              for (final tp in teacherProfiles) {
                                if (tp.userId == widget.filterTeacherId || tp.id == widget.filterTeacherId) {
                                  resolvedTeacherIds.add(tp.id);
                                  if (tp.userId != null) resolvedTeacherIds.add(tp.userId!);
                                }
                              }
                            }
                            return StreamBuilder<List<TimetableSlotEntity>>(
                              stream: pilotRepo.watchTimetable(
                                widget.institutionId,
                                academicUnitId: resolvedUnitFilter,
                                teacherIds: resolvedTeacherIds,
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
                                final myAssignments = resolvedTeacherIds == null
                                    ? const <TeacherAssignmentEntity>[]
                                    : assignments
                                        .where((a) => a.isActive && resolvedTeacherIds!.contains(a.teacherId))
                                        .toList();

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
                                            widget.filterTeacherId != null
                                                ? s.t('جدولي الدراسي الأسبوعي الشخصي (الفصول والمواد المكلّف بها)', 'My Personal Weekly Teaching Timetable')
                                                : s.t('الجدول الدراسي الأسبوعي', 'Weekly School Timetable'),
                                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                                          ),
                                          Wrap(
                                            spacing: 8,
                                            runSpacing: 6,
                                            children: [
                                              if (widget.canManage)
                                                OutlinedButton.icon(
                                                  onPressed: () => unawaited(_openScheduleFreedomDialog(scheduleCfg)),
                                                  icon: const Icon(Icons.tune, size: 18),
                                                  label: Text(s.t('أيام الدوام والحصص', 'Workdays & Periods')),
                                                ),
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
                                                      defaultUnitId: resolvedUnitFilter,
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
                                      if (widget.filterTeacherId != null && myAssignments.isNotEmpty) ...[
                                        const SizedBox(height: 10),
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 6,
                                          children: [
                                            for (final ma in myAssignments)
                                              Chip(
                                                visualDensity: VisualDensity.compact,
                                                avatar: const Icon(Icons.class_outlined, size: 15),
                                                label: Text(
                                                  '${unitMap[ma.academicUnitId] ?? ""} — ${subjMap[ma.subjectId] ?? ""}',
                                                  style: const TextStyle(fontSize: 12),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ],
                                      const SizedBox(height: 12),

                                      // Cascading Hierarchical Filters: Year -> Stage -> Class -> Section
                                      // School timetable is ALWAYS scoped to a dedicated Class/Section (no "الكل")!
                                      if (!isTeacherPersonalView)
                                        Wrap(
                                          spacing: 10,
                                          runSpacing: 8,
                                          children: [
                                            if (years.isNotEmpty)
                                              SizedBox(
                                                width: 185,
                                                child: DropdownButtonFormField<String>(
                                                  isExpanded: true,
                                                  value: activeYearId,
                                                  isDense: true,
                                                  decoration: InputDecoration(labelText: s.t('السنة الدراسية', 'Academic Year')),
                                                  items: [
                                                    for (final y in years)
                                                      DropdownMenuItem<String>(
                                                        value: y.id,
                                                        child: Text(y.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                                                      ),
                                                  ],
                                                  onChanged: (v) => setState(() {
                                                    _selectedYearId = v;
                                                    _selectedStageId = null;
                                                    _selectedClassId = null;
                                                    _selectedSectionId = null;
                                                  }),
                                                ),
                                              ),
                                            if (stages.isNotEmpty && effectiveStageId != null)
                                              SizedBox(
                                                width: 205,
                                                child: DropdownButtonFormField<String>(
                                                  isExpanded: true,
                                                  value: effectiveStageId,
                                                  isDense: true,
                                                  decoration: InputDecoration(labelText: s.t('المرحلة الدراسية', 'Stage')),
                                                  items: [
                                                    for (final st in stages)
                                                      DropdownMenuItem<String>(
                                                        value: st.id,
                                                        child: Text(st.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                                                      ),
                                                  ],
                                                  onChanged: (v) => setState(() {
                                                    _selectedStageId = v;
                                                    _selectedClassId = null;
                                                    _selectedSectionId = null;
                                                  }),
                                                ),
                                              ),
                                            if (classes.isNotEmpty && effectiveClassId != null)
                                              SizedBox(
                                                width: 215,
                                                child: SeasSearchableSelect<String>(
                                                  isDense: true,
                                                  labelText: s.t('الصف الدراسي', 'Grade'),
                                                  value: effectiveClassId,
                                                  options: [
                                                    for (final c in classes)
                                                      SeasSelectOption<String>(value: c.id, label: c.name),
                                                  ],
                                                  onChanged: (v) => setState(() {
                                                    _selectedClassId = v;
                                                    _selectedSectionId = null;
                                                  }),
                                                ),
                                              ),
                                            if (sections.isNotEmpty && effectiveSectionId != null)
                                              SizedBox(
                                                width: 235,
                                                child: SeasSearchableSelect<String>(
                                                  isDense: true,
                                                  labelText: s.t('الشعبة', 'Section'),
                                                  value: effectiveSectionId,
                                                  options: [
                                                    for (final sec in sections)
                                                      SeasSelectOption<String>(value: sec.id, label: sec.name),
                                                  ],
                                                  onChanged: (v) => setState(() => _selectedSectionId = v),
                                                ),
                                              ),
                                          ],
                                        ),
                                      const SizedBox(height: 12),

                                      // Responsive Weekly Matrix Grid (Fits ALL 7+ Periods cleanly + visible Scrollbar!)
                                      Expanded(
                                        child: LayoutBuilder(
                                          builder: (context, gridConstraints) {
                                            const dayColWidth = 86.0;
                                            const colSpacing = 10.0;
                                            const horizMargin = 10.0;
                                            final pCount = math.max(1, scheduleCfg.periodsPerDay);
                                            final availForPeriods = gridConstraints.maxWidth -
                                                dayColWidth -
                                                (horizMargin * 2) -
                                                (colSpacing * pCount) -
                                                6;
                                            final cellWidth = math.max(96.0, availForPeriods / pCount);

                                            return Scrollbar(
                                              controller: _verticalCtrl,
                                              thumbVisibility: true,
                                              child: SingleChildScrollView(
                                                controller: _verticalCtrl,
                                                scrollDirection: Axis.vertical,
                                                child: Scrollbar(
                                                  controller: _horizontalCtrl,
                                                  thumbVisibility: true,
                                                  notificationPredicate: (n) => n.metrics.axis == Axis.horizontal,
                                                  child: SingleChildScrollView(
                                                    controller: _horizontalCtrl,
                                                    scrollDirection: Axis.horizontal,
                                                    child: DataTable(
                                                      columnSpacing: colSpacing,
                                                      horizontalMargin: horizMargin,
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
                                                          label: SizedBox(
                                                            width: dayColWidth,
                                                            child: Text(
                                                              s.t('اليوم / الحصة', 'Day / Period'),
                                                              style: const TextStyle(
                                                                fontWeight: FontWeight.bold,
                                                                fontSize: 12.5,
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                        for (var p = 1; p <= scheduleCfg.periodsPerDay; p++)
                                                          DataColumn(
                                                            label: SizedBox(
                                                              width: cellWidth,
                                                              child: Column(
                                                                mainAxisAlignment: MainAxisAlignment.center,
                                                                children: [
                                                                  Text(
                                                                    '${s.t("الحصة", "P")} $p',
                                                                    style: const TextStyle(
                                                                      fontWeight: FontWeight.bold,
                                                                      fontSize: 12.5,
                                                                    ),
                                                                  ),
                                                                  if (bellByPeriod[p] != null)
                                                                    Text(
                                                                      '${bellByPeriod[p]!.startTime}-${bellByPeriod[p]!.endTime}',
                                                                      style: TextStyle(
                                                                        fontSize: 10.2,
                                                                        color: tokens.textSecondary,
                                                                      ),
                                                                    ),
                                                                ],
                                                              ),
                                                            ),
                                                          ),
                                                      ],
                                                      rows: [
                                                        for (final d in scheduleCfg.workDays)
                                                          DataRow(
                                                            cells: [
                                                              DataCell(
                                                                SizedBox(
                                                                  width: dayColWidth,
                                                                  child: Text(
                                                                    s.isArabic
                                                                        ? TimetableSlotEntity.dayLabelAr(d)
                                                                        : TimetableSlotEntity.dayLabelEn(d),
                                                                    style: const TextStyle(
                                                                      fontWeight: FontWeight.bold,
                                                                      fontSize: 12.5,
                                                                    ),
                                                                  ),
                                                                ),
                                                              ),
                                                              for (var p = 1; p <= scheduleCfg.periodsPerDay; p++)
                                                                _buildMatrixCell(
                                                                  context: context,
                                                                  day: d,
                                                                  period: p,
                                                                  cellWidth: cellWidth,
                                                                  defaultUnitId: resolvedUnitFilter,
                                                                  showUnitBadge: isTeacherPersonalView,
                                                                  cellSlots: slots
                                                                      .where(
                                                                        (sl) =>
                                                                            sl.dayOfWeek == d && sl.periodNumber == p,
                                                                      )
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
    required double cellWidth,
    required String? defaultUnitId,
    required bool showUnitBadge,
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
                      defaultUnitId: defaultUnitId,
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
            width: cellWidth,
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
                    defaultUnitId: defaultUnitId,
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
          width: cellWidth,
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
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11.8),
              ),
              Text(
                teacherName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10.8, color: tokens.textSecondary),
              ),
              if (showUnitBadge && unitName.isNotEmpty)
                Text(
                  cellSlots.length > 1 ? '$unitName (+${cellSlots.length - 1})' : unitName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, color: tokens.tealAccent, fontWeight: FontWeight.w600),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
