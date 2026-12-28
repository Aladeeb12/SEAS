import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../domain/entities/pilot_entities.dart';

/// Unified Central Notification Center + Student Notes + Real DB Periodic Reports Screen.
class NotesAndNotificationsScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String currentUserId;
  final bool canManageNotes;
  final bool canViewSensitiveNotes;
  final bool canViewFinancialSummary;

  const NotesAndNotificationsScreen({
    super.key,
    required this.institutionId,
    required this.currentUserId,
    required this.canManageNotes,
    required this.canViewSensitiveNotes,
    this.canViewFinancialSummary = false,
  });

  @override
  ConsumerState<NotesAndNotificationsScreen> createState() => _NotesAndNotificationsScreenState();
}

class _NotesAndNotificationsScreenState extends ConsumerState<NotesAndNotificationsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  String? _selectedReportStudentId;
  StudentPeriodicReportSummary? _reportSummary;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPeriodicReport(String studentId) async {
    final summary = await ref.read(pilotOperationsRepositoryProvider).buildStudentPeriodicSummary(
          institutionId: widget.institutionId,
          studentId: studentId,
        );
    if (mounted) {
      setState(() {
        _selectedReportStudentId = studentId;
        _reportSummary = summary;
      });
    }
  }

  Future<void> _openAddNoteDialog(List<StudentEntity> students) async {
    final s = SeasStrings.of(context);
    if (students.isEmpty) return;
    var studentId = students.first.id;
    var noteType = 'educational';
    var privacy = 'guardian_visible';
    final titleCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('إضافة ملاحظة طالب', 'Add Student Note')),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    value: studentId,
                    decoration: InputDecoration(labelText: s.t('الطالب *', 'Student *')),
                    items: [
                      for (final st in students)
                        DropdownMenuItem<String>(value: st.id, child: Text('${st.fullName} (${st.academicNumber})', maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) {
                      if (v != null) setDlg(() => studentId = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    value: noteType,
                    decoration: InputDecoration(labelText: s.t('تصنيف الملاحظة', 'Note Type')),
                    items: [
                      DropdownMenuItem<String>(value: 'educational', child: Text(s.t('تربوية / تعليمية', 'Educational'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem<String>(value: 'behavioral', child: Text(s.t('سلوكية', 'Behavioral'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem<String>(value: 'general', child: Text(s.t('عامة', 'General'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) {
                      if (v != null) setDlg(() => noteType = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    value: privacy,
                    decoration: InputDecoration(labelText: s.t('مستوى الخصوصية', 'Privacy Level')),
                    items: [
                      DropdownMenuItem<String>(value: 'staff_only', child: Text(s.t('للكادر التعليمي فقط', 'Staff Only'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem<String>(value: 'admin_only', child: Text(s.t('سرية — للإدارة فقط', 'Admin Only (Sensitive)'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem<String>(value: 'guardian_visible', child: Text(s.t('مرئية لولي الأمر فقط', 'Guardian Visible'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem<String>(value: 'student_and_guardian', child: Text(s.t('مرئية للطالب وولي الأمر', 'Student & Guardian'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) {
                      if (v != null) setDlg(() => privacy = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: titleCtrl,
                    decoration: InputDecoration(labelText: s.t('عنوان الملاحظة *', 'Title *')),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: bodyCtrl,
                    maxLines: 3,
                    decoration: InputDecoration(labelText: s.t('نص الملاحظة *', 'Details *')),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                if (titleCtrl.text.trim().isEmpty || bodyCtrl.text.trim().isEmpty) return;
                await ref.read(pilotOperationsRepositoryProvider).addStudentNote(
                      institutionId: widget.institutionId,
                      studentId: studentId,
                      authorUserId: widget.currentUserId,
                      noteType: noteType,
                      privacyLevel: privacy,
                      title: titleCtrl.text.trim(),
                      body: bodyCtrl.text.trim(),
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: Text(s.save),
            ),
          ],
        ),
      ),
    );
    titleCtrl.dispose();
    bodyCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);
    final studentRepo = ref.watch(studentRepositoryProvider);

    return StreamBuilder<List<StudentEntity>>(
      stream: studentRepo.watchStudents(widget.institutionId),
      builder: (context, stuSnap) {
        final students = stuSnap.data ?? const <StudentEntity>[];
        final stuMap = {for (final st in students) st.id: st};
        return Column(
          children: [
            Material(
              color: tokens.cardSurface,
              child: TabBar(
                controller: _tabCtrl,
                tabs: [
                  Tab(icon: const Icon(Icons.notifications_outlined), text: s.t('مركز الإشعارات', 'Notifications')),
                  Tab(icon: const Icon(Icons.sticky_note_2_outlined), text: s.t('ملاحظات الطلاب', 'Student Notes')),
                  Tab(icon: const Icon(Icons.summarize_outlined), text: s.t('التقرير الدوري', 'Periodic Report')),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                controller: _tabCtrl,
                children: [
                  // Tab 1: Central Notification Center
                  StreamBuilder<List<AppNotificationEntity>>(
                    stream: pilotRepo.watchNotifications(widget.institutionId, widget.currentUserId),
                    builder: (context, nSnap) {
                      final items = nSnap.data ?? const <AppNotificationEntity>[];
                      if (items.isEmpty) {
                        return Center(child: Text(s.t('لا توجد إشعارات حالياً.', 'No notifications yet.')));
                      }
                      return ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (context, idx) {
                          final n = items[idx];
                          return Card(
                            color: n.isRead ? null : tokens.tealAccent.withAlpha(20),
                            child: ListTile(
                              leading: Icon(
                                n.isRead ? Icons.notifications_none : Icons.notifications_active,
                                color: n.isRead ? tokens.textSecondary : tokens.tealAccent,
                              ),
                              title: Text(n.title, style: const TextStyle(fontWeight: FontWeight.bold)),
                              subtitle: Text(
                                '${n.body}\n${n.createdAtUtc.toLocal().toIso8601String().replaceFirst("T", "  ").substring(0, 17)}',
                              ),
                              trailing: n.isRead
                                  ? null
                                  : TextButton(
                                      onPressed: () => unawaited(pilotRepo.markNotificationRead(n.id)),
                                      child: Text(s.t('كمقروء', 'Mark Read')),
                                    ),
                            ),
                          );
                        },
                      );
                    },
                  ),

                  // Tab 2: Student Notes
                  StreamBuilder<List<StudentNoteEntity>>(
                    stream: pilotRepo.watchStudentNotes(
                      widget.institutionId,
                      includeAdminOnly: widget.canViewSensitiveNotes,
                    ),
                    builder: (context, notesSnap) {
                      final notes = notesSnap.data ?? const <StudentNoteEntity>[];
                      return Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (widget.canManageNotes)
                              Align(
                                alignment: AlignmentDirectional.centerEnd,
                                child: FilledButton.icon(
                                  onPressed: () => unawaited(_openAddNoteDialog(students)),
                                  icon: const Icon(Icons.note_add_outlined),
                                  label: Text(s.t('إضافة ملاحظة', 'Add Note')),
                                ),
                              ),
                            const SizedBox(height: 10),
                            Expanded(
                              child: notes.isEmpty
                                  ? Center(child: Text(s.t('لا توجد ملاحظات مسجلة.', 'No student notes yet.')))
                                  : ListView.separated(
                                      itemCount: notes.length,
                                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                                      itemBuilder: (context, idx) {
                                        final nt = notes[idx];
                                        return Card(
                                          child: ListTile(
                                            title: Text('${nt.title} — ${stuMap[nt.studentId]?.fullName ?? nt.studentId}'),
                                            subtitle: Text('${nt.body}\n[${nt.noteType} • ${nt.privacyLevel}]'),
                                          ),
                                        );
                                      },
                                    ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),

                  // Tab 3: Periodic Report (Real DB Data Only)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        DropdownButtonFormField<String?>(
                          isExpanded: true,
                          value: students.any((st) => st.id == _selectedReportStudentId)
                              ? _selectedReportStudentId
                              : null,
                          decoration: InputDecoration(labelText: s.t('اختر الطالب لعرض التقرير الدوري الفعلي', 'Select Student for Periodic Report')),
                          items: [
                            for (final st in students)
                              DropdownMenuItem<String?>(
                                value: st.id,
                                child: Text('${st.fullName} (${st.academicNumber})', maxLines: 1, overflow: TextOverflow.ellipsis),
                              ),
                          ],
                          onChanged: (v) {
                            if (v != null) unawaited(_loadPeriodicReport(v));
                          },
                        ),
                        const SizedBox(height: 16),
                        if (_reportSummary == null)
                          Center(
                            child: Text(
                              s.t('اختر طالباً لعرض ملخص الحضور والواجبات والملاحظات والرسوم.',
                                  'Select a student to view attendance, homework, notes, and tuition summary.'),
                              style: TextStyle(color: tokens.textSecondary),
                            ),
                          )
                        else
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(_reportSummary!.studentName,
                                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                                  const Divider(height: 18),
                                  Text(s.t(
                                    'الحضور المعتمد: حاضر ${_reportSummary!.presentDays} • غائب ${_reportSummary!.absentDays} • متأخر ${_reportSummary!.lateDays} • بعذر ${_reportSummary!.excusedDays}',
                                    'Approved Attendance: Present ${_reportSummary!.presentDays} • Absent ${_reportSummary!.absentDays} • Late ${_reportSummary!.lateDays} • Excused ${_reportSummary!.excusedDays}',
                                  )),
                                  const SizedBox(height: 6),
                                  Text(s.t(
                                    'الواجبات: ${_reportSummary!.homeworkSubmitted}/${_reportSummary!.homeworkAssigned} مسلّمة • متوسط المعتمد: ${_reportSummary!.homeworkAveragePercent?.toString() ?? "غير مقيّم بعد"}%',
                                    'Homework: ${_reportSummary!.homeworkSubmitted}/${_reportSummary!.homeworkAssigned} submitted • Approved Avg: ${_reportSummary!.homeworkAveragePercent?.toString() ?? "N/A"}%',
                                  )),
                                  const SizedBox(height: 6),
                                  Text(
                                    widget.canViewFinancialSummary
                                        ? s.t(
                                            'الملاحظات المرئية: ${_reportSummary!.visibleNotesCount} • الرصيد المالي المتبقي: ${_reportSummary!.feeBalanceDue.toStringAsFixed(0)}',
                                            'Visible Notes: ${_reportSummary!.visibleNotesCount} • Fee Balance Due: ${_reportSummary!.feeBalanceDue.toStringAsFixed(0)}',
                                          )
                                        : s.t(
                                            'الملاحظات المرئية: ${_reportSummary!.visibleNotesCount}',
                                            'Visible Notes: ${_reportSummary!.visibleNotesCount}',
                                          ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
