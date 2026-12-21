import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';
import '../../../auth/domain/entities/user_account_entity.dart';
import '../../domain/entities/pilot_entities.dart';

/// Timetable Management Screen (Weekly Class & Teacher Schedule with Conflict Prevention).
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
  String? _selectedUnitFilter;

  Future<void> _openAddSlotDialog({
    required List<AcademicYearEntity> years,
    required List<AcademicUnitEntity> units,
    required List<SubjectEntity> subjects,
    required List<UserAccountEntity> teachers,
  }) async {
    final s = SeasStrings.of(context);
    if (years.isEmpty || units.isEmpty || subjects.isEmpty || teachers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t(
            'يرجى إضافة سنة دراسية وفصل ومادة ومعلم واحد على الأقل قبل بناء الجدول.',
            'Add at least one academic year, class, subject, and teacher first.',
          )),
        ),
      );
      return;
    }

    final yearId = years.first.id;
    var unitId = _selectedUnitFilter ?? units.first.id;
    var subjectId = subjects.first.id;
    var teacherId = teachers.first.id;
    var dayOfWeek = 0;
    var periodNumber = 1;
    final startCtrl = TextEditingController(text: '08:00');
    final endCtrl = TextEditingController(text: '08:45');
    final roomCtrl = TextEditingController();
    String? err;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('إضافة حصة إلى الجدول الدراسي', 'Add Timetable Slot')),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    value: unitId,
                    decoration: InputDecoration(labelText: s.t('الفصل / الشعبة *', 'Class *')),
                    items: [for (final u in units) DropdownMenuItem<String>(value: u.id, child: Text(u.name))],
                    onChanged: (v) {
                      if (v != null) setDlg(() => unitId = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: subjectId,
                    decoration: InputDecoration(labelText: s.t('المادة *', 'Subject *')),
                    items: [for (final sub in subjects) DropdownMenuItem<String>(value: sub.id, child: Text(sub.name))],
                    onChanged: (v) {
                      if (v != null) setDlg(() => subjectId = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: teacherId,
                    decoration: InputDecoration(labelText: s.t('المعلم *', 'Teacher *')),
                    items: [for (final t in teachers) DropdownMenuItem<String>(value: t.id, child: Text(t.fullName))],
                    onChanged: (v) {
                      if (v != null) setDlg(() => teacherId = v);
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
                                child: Text(s.isArabic
                                    ? TimetableSlotEntity.dayLabelAr(d)
                                    : TimetableSlotEntity.dayLabelEn(d)),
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
                          value: periodNumber,
                          decoration: InputDecoration(labelText: s.t('رقم الحصة', 'Period')),
                          items: [
                            for (var p = 1; p <= 8; p++)
                              DropdownMenuItem<int>(value: p, child: Text('${s.t("الحصة", "P")} $p')),
                          ],
                          onChanged: (v) {
                            if (v != null) setDlg(() => periodNumber = v);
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
                    decoration: InputDecoration(labelText: s.t('القاعة / الفصل (اختياري)', 'Room (optional)')),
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
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                try {
                  await ref.read(pilotOperationsRepositoryProvider).upsertTimetableSlot(
                        institutionId: widget.institutionId,
                        academicYearId: yearId,
                        academicUnitId: unitId,
                        subjectId: subjectId,
                        teacherId: teacherId,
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
    final userRepo = ref.watch(userManagementRepositoryProvider);
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);

    return StreamBuilder<List<AcademicYearEntity>>(
      stream: instRepo.watchAcademicYears(widget.institutionId),
      builder: (context, yearsSnap) {
        final years = yearsSnap.data ?? const <AcademicYearEntity>[];
        return StreamBuilder<List<AcademicUnitEntity>>(
          stream: instRepo.watchAcademicUnits(widget.institutionId),
          builder: (context, unitsSnap) {
            final units = unitsSnap.data ?? const <AcademicUnitEntity>[];
            return StreamBuilder<List<SubjectEntity>>(
              stream: instRepo.watchSubjects(widget.institutionId),
              builder: (context, subjSnap) {
                final subjects = subjSnap.data ?? const <SubjectEntity>[];
                return StreamBuilder<List<UserAccountEntity>>(
                  stream: userRepo.watchUsers(widget.institutionId),
                  builder: (context, usersSnap) {
                    final teachers = (usersSnap.data ?? const <UserAccountEntity>[])
                        .where((u) => !u.role.isStudentOrGuardian)
                        .toList();
                    final unitMap = {for (final u in units) u.id: u.name};
                    final subjMap = {for (final sb in subjects) sb.id: sb.name};
                    final teachMap = {for (final t in teachers) t.id: t.fullName};

                    return StreamBuilder<List<TimetableSlotEntity>>(
                      stream: pilotRepo.watchTimetable(
                        widget.institutionId,
                        academicUnitId: _selectedUnitFilter,
                        teacherId: widget.filterTeacherId,
                      ),
                      builder: (context, slotsSnap) {
                        final slots = slotsSnap.data ?? const <TimetableSlotEntity>[];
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
                                  Text(
                                    s.t('الجدول الدراسي الأسبوعي (${slots.length} حصة)',
                                        'Weekly Timetable (${slots.length} slots)'),
                                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                                  ),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      SizedBox(
                                        width: 200,
                                        child: DropdownButtonFormField<String?>(
                                          value: units.any((u) => u.id == _selectedUnitFilter)
                                              ? _selectedUnitFilter
                                              : null,
                                          isDense: true,
                                          decoration: InputDecoration(
                                            labelText: s.t('تصفية بالفصل', 'Filter Class'),
                                          ),
                                          items: [
                                            DropdownMenuItem<String?>(
                                              value: null,
                                              child: Text(s.t('جميع الفصول', 'All Classes')),
                                            ),
                                            for (final u in units)
                                              DropdownMenuItem<String?>(value: u.id, child: Text(u.name)),
                                          ],
                                          onChanged: (v) => setState(() => _selectedUnitFilter = v),
                                        ),
                                      ),
                                      if (widget.canManage) ...[
                                        const SizedBox(width: 10),
                                        FilledButton.icon(
                                          onPressed: () => unawaited(_openAddSlotDialog(
                                            years: years,
                                            units: units,
                                            subjects: subjects,
                                            teachers: teachers,
                                          )),
                                          icon: const Icon(Icons.add),
                                          label: Text(s.t('إضافة حصة', 'Add Slot')),
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                              const SizedBox(height: 14),
                              Expanded(
                                child: slots.isEmpty
                                    ? Center(
                                        child: Text(
                                          s.t('لا توجد حصص مسجلة في الجدول بعد.', 'No timetable slots yet.'),
                                          style: TextStyle(color: tokens.textSecondary),
                                        ),
                                      )
                                    : ListView.separated(
                                        itemCount: slots.length,
                                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                                        itemBuilder: (context, idx) {
                                          final sl = slots[idx];
                                          final dayLabel = s.isArabic
                                              ? TimetableSlotEntity.dayLabelAr(sl.dayOfWeek)
                                              : TimetableSlotEntity.dayLabelEn(sl.dayOfWeek);
                                          return Card(
                                            child: ListTile(
                                              leading: CircleAvatar(
                                                backgroundColor: tokens.primaryNavy,
                                                foregroundColor: Colors.white,
                                                child: Text('P${sl.periodNumber}'),
                                              ),
                                              title: Text(
                                                '${subjMap[sl.subjectId] ?? sl.subjectId} — ${unitMap[sl.academicUnitId] ?? sl.academicUnitId}',
                                                style: const TextStyle(fontWeight: FontWeight.bold),
                                              ),
                                              subtitle: Text(
                                                '$dayLabel • ${sl.startTime} - ${sl.endTime} • '
                                                '${s.t("المعلم", "Teacher")}: ${teachMap[sl.teacherId] ?? sl.teacherId}'
                                                '${sl.roomName != null ? " • ${sl.roomName}" : ""}',
                                              ),
                                              trailing: widget.canManage
                                                  ? IconButton(
                                                      icon: Icon(Icons.delete_outline, color: tokens.danger),
                                                      onPressed: () => unawaited(
                                                        pilotRepo.deleteTimetableSlot(sl.id),
                                                      ),
                                                    )
                                                  : null,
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
  }
}
