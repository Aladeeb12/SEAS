import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/widgets/seas_modern_ui.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';
import '../../domain/entities/pilot_entities.dart';

/// Unified Daily Attendance + Lesson Attendance Screen with Approval Workflow
/// and one-click "Today's Timetable Slots" quick opener for teachers.
/// Enforces strict Pilot rule: absence notifications are ONLY sent AFTER approval!
class AttendanceScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String currentUserId;
  final bool canApprove;
  final String? filterTeacherId;

  const AttendanceScreen({
    super.key,
    required this.institutionId,
    required this.currentUserId,
    required this.canApprove,
    this.filterTeacherId,
  });

  @override
  ConsumerState<AttendanceScreen> createState() => _AttendanceScreenState();
}

class _AttendanceScreenState extends ConsumerState<AttendanceScreen> {
  String _mode = 'daily'; // daily | lesson
  String _dateIso = DateTime.now().toIso8601String().substring(0, 10);
  String? _selectedUnitId;
  String? _selectedSlotId;
  String? _activeSessionId;

  Future<void> _openSession({
    required List<AcademicYearEntity> years,
    required List<TimetableSlotEntity> slots,
  }) async {
    final s = SeasStrings.of(context);
    if (years.isEmpty || _selectedUnitId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.t('يرجى اختيار الفصل أولاً.', 'Please select a class first.'))),
      );
      return;
    }
    if (_mode == 'lesson' && _selectedSlotId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.t('يرجى اختيار الحصة من الجدول.', 'Please select a timetable slot.'))),
      );
      return;
    }

    TimetableSlotEntity? slot;
    if (_selectedSlotId != null) {
      for (final sl in slots) {
        if (sl.id == _selectedSlotId) slot = sl;
      }
    }

    final sess = await ref.read(pilotOperationsRepositoryProvider).createOrOpenAttendanceSession(
          institutionId: widget.institutionId,
          academicYearId: years.first.id,
          academicUnitId: _selectedUnitId!,
          attendanceMode: _mode,
          timetableSlotId: _mode == 'lesson' ? _selectedSlotId : null,
          subjectId: slot?.subjectId,
          teacherId: slot?.teacherId ?? widget.currentUserId,
          attendanceDateIso: _dateIso,
          recordedBy: widget.currentUserId,
        );
    if (mounted) setState(() => _activeSessionId = sess.id);
  }

  Future<void> _approveActiveSession(String sessionId) async {
    final s = SeasStrings.of(context);
    final notified = await ref.read(pilotOperationsRepositoryProvider).approveAttendanceSessionAndNotify(
          sessionId: sessionId,
          approvedBy: widget.currentUserId,
        );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t(
            'تم اعتماد وإغلاق كشف الحضور وإرسال $notified إشعار غياب معتمد ✓',
            'Attendance approved & locked ($notified absence notifications dispatched) ✓',
          )),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final studentRepo = ref.watch(studentRepositoryProvider);
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);

    final parsedDate = DateTime.tryParse(_dateIso) ?? DateTime.now();
    // Map Dart DateTime.weekday (1=Mon..6=Sat,7=Sun) -> SEAS dayOfWeek (0=Sat,1=Sun..5=Thu,6=Fri)
    final seasDayOfWeek = parsedDate.weekday == DateTime.saturday
        ? 0
        : (parsedDate.weekday == DateTime.sunday ? 1 : parsedDate.weekday + 1);

    return StreamBuilder<List<AcademicYearEntity>>(
      stream: instRepo.watchAcademicYears(widget.institutionId),
      builder: (context, yearsSnap) {
        final years = yearsSnap.data ?? const <AcademicYearEntity>[];
        return StreamBuilder<List<AcademicUnitEntity>>(
          stream: instRepo.watchAcademicUnits(widget.institutionId),
          builder: (context, unitsSnap) {
            final allUnits = unitsSnap.data ?? const <AcademicUnitEntity>[];
            final units = allUnits.where((u) => u.unitLevel != 'stage').toList();
            final unitMap = {for (final u in allUnits) u.id: u.name};
            return StreamBuilder<List<SubjectEntity>>(
              stream: instRepo.watchSubjects(widget.institutionId),
              builder: (context, subjSnap) {
                final subjMap = {for (final sb in (subjSnap.data ?? const <SubjectEntity>[])) sb.id: sb.name};
                return StreamBuilder<List<TeacherProfileEntity>>(
                  stream: s2Repo.watchTeacherProfiles(widget.institutionId),
                  builder: (context, profSnap) {
                    final profiles = profSnap.data ?? const <TeacherProfileEntity>[];
                    Set<String>? myTeacherIds;
                    if (widget.filterTeacherId != null) {
                      myTeacherIds = <String>{widget.filterTeacherId!};
                      for (final tp in profiles) {
                        if (tp.userId == widget.filterTeacherId || tp.id == widget.filterTeacherId) {
                          myTeacherIds.add(tp.id);
                          if (tp.userId != null) myTeacherIds.add(tp.userId!);
                        }
                      }
                    }
                    return StreamBuilder<List<TeacherAssignmentEntity>>(
                      stream: instRepo.watchTeacherAssignments(widget.institutionId),
                      builder: (context, assignSnap) {
                        final assignments = assignSnap.data ?? const <TeacherAssignmentEntity>[];
                        return StreamBuilder<List<TimetableSlotEntity>>(
                          stream: pilotRepo.watchTimetable(widget.institutionId, teacherIds: myTeacherIds),
                          builder: (context, allSlotsSnap) {
                            final allTeacherSlots = allSlotsSnap.data ?? const <TimetableSlotEntity>[];
                            final todaySlots = allTeacherSlots.where((sl) => sl.dayOfWeek == seasDayOfWeek).toList();
                            final List<AcademicUnitEntity> visibleUnits;
                            if (myTeacherIds == null) {
                              visibleUnits = units;
                            } else {
                              final directAssigned = <String>{
                                ...assignments
                                    .where((a) => a.isActive && myTeacherIds!.contains(a.teacherId))
                                    .map((a) => a.academicUnitId),
                                ...allTeacherSlots.map((sl) => sl.academicUnitId),
                              };
                              final expanded = AcademicUnitSorter.expandAssignedUnitIds(
                                directUnitIds: directAssigned,
                                allUnits: allUnits,
                              );
                              visibleUnits = units.where((u) => expanded.contains(u.id)).toList();
                            }
                            final slots = _selectedUnitId == null
                                ? allTeacherSlots
                                : allTeacherSlots.where((sl) => sl.academicUnitId == _selectedUnitId).toList();
                        return StreamBuilder<List<StudentEntity>>(
                          stream: studentRepo.watchStudents(widget.institutionId),
                          builder: (context, stuSnap) {
                            final stuMap = {for (final st in (stuSnap.data ?? const <StudentEntity>[])) st.id: st};
                            return StreamBuilder<List<AttendanceSessionEntity>>(
                              stream: pilotRepo.watchAttendanceSessions(widget.institutionId, dateIso: _dateIso),
                              builder: (context, sessSnap) {
                                final sessions = sessSnap.data ?? const <AttendanceSessionEntity>[];
                                AttendanceSessionEntity? activeSession;
                                for (final se in sessions) {
                                  if (se.id == _activeSessionId) activeSession = se;
                                }
                                return Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      if (todaySlots.isNotEmpty) ...[
                                        Text(
                                          widget.filterTeacherId != null
                                              ? s.t('حصصك اليوم من الجدول (اضغط لفتح كشف الحضور مباشرة):',
                                                  'Your classes today (tap to open attendance immediately):')
                                              : s.t('حصص اليوم من الجدول (فتح سريع):', 'Today\'s scheduled lessons (quick open):'),
                                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                                        ),
                                        const SizedBox(height: 6),
                                        SingleChildScrollView(
                                          scrollDirection: Axis.horizontal,
                                          child: Row(
                                            children: [
                                              for (final ts in todaySlots)
                                                Padding(
                                                  padding: const EdgeInsetsDirectional.only(end: 8),
                                                  child: ActionChip(
                                                    avatar: const Icon(Icons.play_circle_outline, size: 16),
                                                    label: Text(
                                                      '${s.t("ح", "P")}${ts.periodNumber} • ${subjMap[ts.subjectId] ?? ""} — ${unitMap[ts.academicUnitId] ?? ""} (${ts.startTime})',
                                                      style: const TextStyle(fontSize: 12),
                                                    ),
                                                    onPressed: () {
                                                      setState(() {
                                                        _mode = 'lesson';
                                                        _selectedUnitId = ts.academicUnitId;
                                                        _selectedSlotId = ts.id;
                                                      });
                                                      unawaited(_openSession(years: years, slots: allTeacherSlots));
                                                    },
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                      ],
                              Wrap(
                                spacing: 10,
                                runSpacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  SegmentedButton<String>(
                                    segments: [
                                      ButtonSegment<String>(
                                        value: 'daily',
                                        icon: const Icon(Icons.today_outlined),
                                        label: Text(s.t('الحضور اليومي', 'Daily Attendance')),
                                      ),
                                      ButtonSegment<String>(
                                        value: 'lesson',
                                        icon: const Icon(Icons.class_outlined),
                                        label: Text(s.t('حضور الحصص', 'Lesson Attendance')),
                                      ),
                                    ],
                                    selected: <String>{_mode},
                                    onSelectionChanged: (sel) => setState(() {
                                      _mode = sel.first;
                                      _activeSessionId = null;
                                    }),
                                  ),
                                  SizedBox(
                                    width: 230,
                                    child: SeasSearchableSelect<String?>(
                                      isDense: true,
                                      labelText: s.t('الصف / الشعبة *', 'Grade / Section *'),
                                      value: visibleUnits.any((u) => u.id == _selectedUnitId) ? _selectedUnitId : null,
                                      options: [
                                        for (final u in visibleUnits)
                                          SeasSelectOption<String?>(
                                            value: u.id,
                                            label: u.name,
                                            subtitle: u.levelLabelAr,
                                          ),
                                      ],
                                      onChanged: (v) => setState(() {
                                        _selectedUnitId = v;
                                        _selectedSlotId = null;
                                        _activeSessionId = null;
                                      }),
                                    ),
                                  ),
                                  if (_mode == 'lesson')
                                    SizedBox(
                                      width: 220,
                                      child: DropdownButtonFormField<String?>(
                                        isExpanded: true,
                                        value: slots.any((sl) => sl.id == _selectedSlotId) ? _selectedSlotId : null,
                                        isDense: true,
                                        decoration: InputDecoration(labelText: s.t('الحصة *', 'Lesson Slot *')),
                                        items: [
                                          for (final sl in slots)
                                            DropdownMenuItem<String?>(
                                              value: sl.id,
                                              child: Text(
                                                '${TimetableSlotEntity.dayLabelAr(sl.dayOfWeek)} • P${sl.periodNumber} (${sl.startTime})',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                        ],
                                        onChanged: (v) => setState(() => _selectedSlotId = v),
                                      ),
                                    ),
                                  OutlinedButton.icon(
                                    onPressed: () async {
                                      final picked = await showDatePicker(
                                        context: context,
                                        initialDate: DateTime.tryParse(_dateIso) ?? DateTime.now(),
                                        firstDate: DateTime(2025),
                                        lastDate: DateTime(2029),
                                      );
                                      if (picked != null) {
                                        setState(() {
                                          _dateIso = picked.toIso8601String().substring(0, 10);
                                          _activeSessionId = null;
                                        });
                                      }
                                    },
                                    icon: const Icon(Icons.date_range_outlined),
                                    label: Text(_dateIso),
                                  ),
                                  FilledButton.icon(
                                    onPressed: () => unawaited(_openSession(years: years, slots: slots)),
                                    icon: const Icon(Icons.fact_check_outlined),
                                    label: Text(s.t('فتح / إنشاء كشف الحضور', 'Open Attendance Sheet')),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              if (activeSession == null)
                                Expanded(
                                  child: Center(
                                    child: Text(
                                      s.t(
                                        'اختر الفصل والتاريخ ثم اضغط "فتح كشف الحضور". لن تُرسل إشعارات الغياب قبل اعتماد الكشف.',
                                        'Select class & date to open attendance sheet. Absence notifications are only sent after approval.',
                                      ),
                                      textAlign: TextAlign.center,
                                      style: TextStyle(color: tokens.textSecondary),
                                    ),
                                  ),
                                )
                              else
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Card(
                                        color: activeSession.isApproved
                                            ? tokens.success.withAlpha(24)
                                            : tokens.warning.withAlpha(24),
                                        child: Padding(
                                          padding: const EdgeInsets.all(12),
                                          child: Row(
                                            children: [
                                              Icon(
                                                activeSession.isApproved ? Icons.verified : Icons.edit_note,
                                                color: activeSession.isApproved ? tokens.success : tokens.warning,
                                              ),
                                              const SizedBox(width: 10),
                                              Expanded(
                                                child: Text(
                                                  activeSession.isApproved
                                                      ? s.t('كشف معتمد ومقفل — تم إرسال إشعارات الغياب ✓',
                                                          'Approved & Locked — Absence notifications dispatched ✓')
                                                      : s.t('مسودة حضور — لم تُرسل إشعارات الغياب بعد حتى الاعتماد.',
                                                          'Draft Sheet — No absence alerts sent until approved.'),
                                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                                ),
                                              ),
                                              if (!activeSession.isApproved && widget.canApprove)
                                                FilledButton.icon(
                                                  onPressed: () =>
                                                      unawaited(_approveActiveSession(activeSession!.id)),
                                                  icon: const Icon(Icons.check_circle_outline),
                                                  label: Text(s.t('اعتماد وإشعار الغياب', 'Approve & Notify')),
                                                ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      Expanded(
                                        child: StreamBuilder<List<AttendanceEntryEntity>>(
                                          stream: pilotRepo.watchAttendanceEntries(activeSession.id),
                                          builder: (context, entSnap) {
                                            final entries = entSnap.data ?? const <AttendanceEntryEntity>[];
                                            if (entries.isEmpty) {
                                              return Center(
                                                child: Text(s.t('لا يوجد طلاب مسجلون في هذا الفصل.',
                                                    'No students enrolled in this class.')),
                                              );
                                            }
                                            return ListView.separated(
                                              itemCount: entries.length,
                                              separatorBuilder: (_, __) => const SizedBox(height: 8),
                                              itemBuilder: (context, idx) {
                                                final e = entries[idx];
                                                final st = stuMap[e.studentId];
                                                return Card(
                                                  child: Padding(
                                                    padding: const EdgeInsets.symmetric(
                                                        horizontal: 12, vertical: 8),
                                                    child: Wrap(
                                                      spacing: 10,
                                                      runSpacing: 6,
                                                      alignment: WrapAlignment.spaceBetween,
                                                      crossAxisAlignment: WrapCrossAlignment.center,
                                                      children: [
                                                        Column(
                                                          crossAxisAlignment: CrossAxisAlignment.start,
                                                          children: [
                                                            Text(
                                                              st?.fullName ?? e.studentId,
                                                              style: const TextStyle(fontWeight: FontWeight.bold),
                                                            ),
                                                            Text(
                                                              '${st?.academicNumber ?? ""}'
                                                              '${e.inheritedFromDaily ? " • ${s.t("موروث من الغياب اليومي", "Inherited from daily")}" : ""}',
                                                              style: TextStyle(
                                                                  fontSize: 11.5, color: tokens.textSecondary),
                                                            ),
                                                          ],
                                                        ),
                                                        SegmentedButton<String>(
                                                          segments: [
                                                            ButtonSegment<String>(
                                                                value: 'present',
                                                                label: Text(s.t('حاضر', 'Present'))),
                                                            ButtonSegment<String>(
                                                                value: 'absent',
                                                                label: Text(s.t('غائب', 'Absent'))),
                                                            ButtonSegment<String>(
                                                                value: 'late',
                                                                label: Text(s.t('متأخر', 'Late'))),
                                                            ButtonSegment<String>(
                                                                value: 'excused',
                                                                label: Text(s.t('بعذر', 'Excused'))),
                                                          ],
                                                          selected: <String>{e.status},
                                                          onSelectionChanged: activeSession!.isApproved
                                                              ? null
                                                              : (sel) => unawaited(
                                                                    pilotRepo.recordAttendanceStatus(
                                                                      institutionId: widget.institutionId,
                                                                      sessionId: activeSession!.id,
                                                                      attendanceMode: _mode,
                                                                      timetableSlotId: activeSession.timetableSlotId,
                                                                      studentId: e.studentId,
                                                                      academicUnitId: e.academicUnitId,
                                                                      attendanceDateIso: _dateIso,
                                                                      status: sel.first,
                                                                      recordedBy: widget.currentUserId,
                                                                    ),
                                                                  ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                );
                                              },
                                            );
                                          },
                                        ),
                                      ),
                                    ],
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
},
);
  }
}
