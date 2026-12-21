import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../domain/entities/pilot_entities.dart';

/// Unified Daily Attendance + Lesson Attendance Screen with Approval Workflow.
/// Enforces strict Pilot rule: absence notifications are ONLY sent AFTER approval!
class AttendanceScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String currentUserId;
  final bool canApprove;

  const AttendanceScreen({
    super.key,
    required this.institutionId,
    required this.currentUserId,
    required this.canApprove,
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

    return StreamBuilder<List<AcademicYearEntity>>(
      stream: instRepo.watchAcademicYears(widget.institutionId),
      builder: (context, yearsSnap) {
        final years = yearsSnap.data ?? const <AcademicYearEntity>[];
        return StreamBuilder<List<AcademicUnitEntity>>(
          stream: instRepo.watchAcademicUnits(widget.institutionId),
          builder: (context, unitsSnap) {
            final units = unitsSnap.data ?? const <AcademicUnitEntity>[];
            return StreamBuilder<List<TimetableSlotEntity>>(
              stream: pilotRepo.watchTimetable(widget.institutionId, academicUnitId: _selectedUnitId),
              builder: (context, slotsSnap) {
                final slots = slotsSnap.data ?? const <TimetableSlotEntity>[];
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
                                    width: 210,
                                    child: DropdownButtonFormField<String?>(
                                      value: units.any((u) => u.id == _selectedUnitId) ? _selectedUnitId : null,
                                      isDense: true,
                                      decoration: InputDecoration(labelText: s.t('الفصل *', 'Class *')),
                                      items: [
                                        for (final u in units)
                                          DropdownMenuItem<String?>(value: u.id, child: Text(u.name)),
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
                                        value: slots.any((sl) => sl.id == _selectedSlotId) ? _selectedSlotId : null,
                                        isDense: true,
                                        decoration: InputDecoration(labelText: s.t('الحصة *', 'Lesson Slot *')),
                                        items: [
                                          for (final sl in slots)
                                            DropdownMenuItem<String?>(
                                              value: sl.id,
                                              child: Text(
                                                '${TimetableSlotEntity.dayLabelAr(sl.dayOfWeek)} • P${sl.periodNumber} (${sl.startTime})',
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
  }
}
