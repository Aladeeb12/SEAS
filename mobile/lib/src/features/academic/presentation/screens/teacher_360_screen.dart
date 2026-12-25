import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../exams/domain/entities/exam_entity.dart';
import '../../../pilot_ops/domain/entities/pilot_entities.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';
import '../../domain/entities/institutional_entities.dart';

/// Unified **Teacher 360°** Profile Screen (Stage 3 Functional Workflow).
///
/// Aggregates live database streams for a single [TeacherProfileEntity]:
/// - Personal & Employment Data + Account Link Status
/// - Multi-Subject / Multi-Class / Multi-Section Assignments (Active / Paused / Ended)
/// - Weekly Timetable Slots
/// - Question Groups & Exams
/// - Homework Assignments & Attendance Sessions
class Teacher360Screen extends ConsumerStatefulWidget {
  final String institutionId;
  final String currentUserId;
  final TeacherProfileEntity teacher;
  final bool canManage;

  const Teacher360Screen({
    super.key,
    required this.institutionId,
    required this.currentUserId,
    required this.teacher,
    required this.canManage,
  });

  @override
  ConsumerState<Teacher360Screen> createState() => _Teacher360ScreenState();
}

class _Teacher360ScreenState extends ConsumerState<Teacher360Screen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 5, vsync: this);
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    super.dispose();
  }

  Future<void> _openLinkExistingUserDialog(TeacherProfileEntity profile) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final users = await ref.read(userManagementRepositoryProvider).watchUsers(widget.institutionId).first;
    final candidates = users
        .where(
          (u) =>
              u.isActive &&
              u.institutionId == widget.institutionId &&
              u.role.wireValue == 'teacher',
        )
        .toList();
    if (!mounted) return;
    if (candidates.isEmpty) {
      messenger.showSnackBar(
        SnackBar(content: Text(s.t('لا توجد حسابات موظفين نشطة متاحة للربط.', 'No active staff accounts available to link.'))),
      );
      return;
    }

    var selectedUserId = candidates.first.id;
    String? err;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('ربط ملف المعلم بحساب دخول موجود', 'Link Teacher Profile to Existing Account')),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<String>(
                  value: selectedUserId,
                  decoration: InputDecoration(labelText: s.t('اختر حساب المستخدم *', 'Select User Account *')),
                  items: [
                    for (final u in candidates)
                      DropdownMenuItem<String>(
                        value: u.id,
                        child: Text('${u.fullName} (${u.emailOrUsername})'),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) setDlg(() => selectedUserId = v);
                  },
                ),
                if (err != null) ...[
                  const SizedBox(height: 8),
                  Text(err!, style: const TextStyle(color: SeasTheme.dangerRed, fontSize: 12.5)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                try {
                  await ref.read(stage2IntegrationRepositoryProvider).linkTeacherProfileToUser(
                        institutionId: widget.institutionId,
                        teacherProfileId: profile.id,
                        userId: selectedUserId,
                      );
                  if (ctx.mounted) Navigator.of(ctx).pop();
                  messenger.showSnackBar(
                    SnackBar(content: Text(s.t('تم ربط ملف المعلم بحساب الدخول بنجاح ✓', 'Teacher profile linked ✓'))),
                  );
                } catch (e) {
                  setDlg(() => err = e.toString().replaceFirst('Bad state: ', ''));
                }
              },
              child: Text(s.t('ربط الحساب', 'Link Account')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);
    final examRepo = ref.watch(examRepositoryProvider);

    return StreamBuilder<List<TeacherProfileEntity>>(
      stream: s2Repo.watchTeacherProfiles(widget.institutionId),
      builder: (context, profSnap) {
        final profiles = profSnap.data ?? const <TeacherProfileEntity>[];
        final matches = profiles.where((p) => p.id == widget.teacher.id);
        final profile = matches.isNotEmpty ? matches.first : widget.teacher;
        final teacherKeys = <String>{profile.id, if (profile.userId != null) profile.userId!};

        return Scaffold(
          appBar: AppBar(
            title: Text('${s.t("ملف المعلم 360", "Teacher 360")} — ${profile.fullName}'),
            bottom: TabBar(
              controller: _tabCtrl,
              isScrollable: true,
              tabs: [
                Tab(icon: const Icon(Icons.badge_outlined), text: s.t('البيانات والحساب', 'Profile & Account')),
                Tab(icon: const Icon(Icons.assignment_ind_outlined), text: s.t('التكليفات', 'Assignments')),
                Tab(icon: const Icon(Icons.calendar_view_week_outlined), text: s.t('الجدول', 'Timetable')),
                Tab(icon: const Icon(Icons.quiz_outlined), text: s.t('الأسئلة والاختبارات', 'QBank & Exams')),
                Tab(icon: const Icon(Icons.fact_check_outlined), text: s.t('الواجبات والحضور', 'Homework & Attendance')),
              ],
            ),
          ),
          body: TabBarView(
            controller: _tabCtrl,
            children: [
              // Tab 1: Profile & Account Link Status
              ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              CircleAvatar(
                                radius: 28,
                                backgroundColor: tokens.primaryNavy,
                                foregroundColor: Colors.white,
                                child: Text(
                                  profile.fullName.isNotEmpty ? profile.fullName.characters.first : 'T',
                                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      profile.fullName,
                                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                                    ),
                                    const SizedBox(height: 4),
                                    Wrap(
                                      spacing: 8,
                                      children: [
                                        Chip(
                                          label: Text(
                                            profile.isActive ? s.t('نشط', 'Active') : s.t('غير نشط', 'Inactive'),
                                          ),
                                          backgroundColor: profile.isActive
                                              ? tokens.tealAccent.withAlpha(35)
                                              : tokens.danger.withAlpha(35),
                                        ),
                                        Chip(
                                          label: Text(
                                            profile.hasLinkedAccount
                                                ? s.t('مرتبط بحساب دخول ✓', 'Account Linked ✓')
                                                : s.t('ملف فقط (بدون حساب دخول)', 'Profile Only (No Login)'),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const Divider(height: 24),
                          _infoRow(s.t('الرقم الوظيفي', 'Employee #'), profile.employeeCode ?? '—'),
                          _infoRow(s.t('التخصص', 'Specialization'), profile.specialization ?? '—'),
                          _infoRow(s.t('رقم الهاتف', 'Phone'), profile.phone ?? '—'),
                          _infoRow(s.t('البريد الإلكتروني', 'Email'), profile.email ?? '—'),
                          if (widget.canManage && !profile.hasLinkedAccount) ...[
                            const SizedBox(height: 14),
                            FilledButton.icon(
                              onPressed: () => unawaited(_openLinkExistingUserDialog(profile)),
                              icon: const Icon(Icons.link),
                              label: Text(s.t('ربط بحساب مستخدم موجود', 'Link to Existing User Account')),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),

              // Tab 2: Multi-Class / Multi-Subject Assignments
              StreamBuilder<List<TeacherAssignmentEntity>>(
                stream: instRepo.watchTeacherAssignments(widget.institutionId),
                builder: (context, assignSnap) {
                  final list = (assignSnap.data ?? const <TeacherAssignmentEntity>[])
                      .where((a) => teacherKeys.contains(a.teacherId))
                      .toList();
                  return StreamBuilder<List<SubjectEntity>>(
                    stream: instRepo.watchSubjects(widget.institutionId),
                    builder: (context, subjSnap) {
                      final subjMap = {for (final sb in subjSnap.data ?? const <SubjectEntity>[]) sb.id: sb.name};
                      return StreamBuilder<List<AcademicUnitEntity>>(
                        stream: instRepo.watchAcademicUnits(widget.institutionId),
                        builder: (context, unitSnap) {
                          final unitMap = {for (final u in unitSnap.data ?? const <AcademicUnitEntity>[]) u.id: u.name};
                          if (list.isEmpty) {
                            return Center(
                              child: Text(s.t('لا توجد تكليفات تدريسية مسجلة لهذا المعلم بعد.', 'No teaching assignments yet.')),
                            );
                          }
                          return ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: list.length,
                            itemBuilder: (context, i) {
                              final a = list[i];
                              return Card(
                                margin: const EdgeInsets.only(bottom: 8),
                                child: ListTile(
                                  leading: Icon(
                                    a.isActive ? Icons.check_circle : Icons.pause_circle_outline,
                                    color: a.isActive ? tokens.tealAccent : tokens.goldAccent,
                                  ),
                                  title: Text(subjMap[a.subjectId] ?? a.subjectId),
                                  subtitle: Text(unitMap[a.academicUnitId] ?? a.academicUnitId),
                                  trailing: widget.canManage
                                      ? TextButton(
                                          onPressed: () => unawaited(
                                            s2Repo.setTeacherAssignmentActiveState(
                                              institutionId: widget.institutionId,
                                              assignmentId: a.id,
                                              isActive: !a.isActive,
                                              actorUserId: widget.currentUserId,
                                            ),
                                          ),
                                          child: Text(a.isActive ? s.t('إيقاف مؤقت', 'Pause') : s.t('تفعيل', 'Activate')),
                                        )
                                      : null,
                                ),
                              );
                            },
                          );
                        },
                      );
                    },
                  );
                },
              ),

              // Tab 3: Teacher Timetable Slots
              StreamBuilder<List<TimetableSlotEntity>>(
                stream: pilotRepo.watchTimetable(widget.institutionId),
                builder: (context, slotSnap) {
                  final slots = (slotSnap.data ?? const <TimetableSlotEntity>[])
                      .where((sl) => teacherKeys.contains(sl.teacherId))
                      .toList();
                  if (slots.isEmpty) {
                    return Center(child: Text(s.t('لا توجد حصص مجدولة لهذا المعلم.', 'No timetable slots assigned.')));
                  }
                  return ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: slots.length,
                    itemBuilder: (context, i) {
                      final sl = slots[i];
                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          leading: CircleAvatar(child: Text('${sl.periodNumber}')),
                          title: Text(
                            '${s.isArabic ? TimetableSlotEntity.dayLabelAr(sl.dayOfWeek) : TimetableSlotEntity.dayLabelEn(sl.dayOfWeek)} • ${sl.startTime}-${sl.endTime}',
                          ),
                          subtitle: Text(sl.roomName ?? s.t('قاعة الفصل', 'Classroom')),
                        ),
                      );
                    },
                  );
                },
              ),

              // Tab 4: Question Groups & Exams
              StreamBuilder<List<QuestionGroupEntity>>(
                stream: s2Repo.watchQuestionGroups(widget.institutionId, teacherProfileId: profile.id),
                builder: (context, qgSnap) {
                  final groups = qgSnap.data ?? const <QuestionGroupEntity>[];
                  return StreamBuilder<List<ExamEntity>>(
                    stream: examRepo.watchExams(widget.institutionId),
                    builder: (context, exSnap) {
                      final exams = (exSnap.data ?? const <ExamEntity>[])
                          .where((e) => e.createdBy != null && teacherKeys.contains(e.createdBy!))
                          .toList();
                      return ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          Text(
                            s.t('مجموعات الأسئلة (${groups.length})', 'Question Groups (${groups.length})'),
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          const SizedBox(height: 8),
                          if (groups.isEmpty)
                            Text(s.t('لا توجد مجموعات أسئلة مرتبطة بهذا المعلم.', 'No question groups yet.'))
                          else
                            for (final g in groups)
                              Card(
                                child: ListTile(
                                  leading: const Icon(Icons.folder_special_outlined),
                                  title: Text(g.title),
                                  subtitle: Text(g.periodLabel ?? 'عام'),
                                ),
                              ),
                          const Divider(height: 24),
                          Text(
                            s.t('الاختبارات المنشأة (${exams.length})', 'Created Exams (${exams.length})'),
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          const SizedBox(height: 8),
                          if (exams.isEmpty)
                            Text(s.t('لا توجد اختبارات مسجلة لهذا المعلم.', 'No exams yet.'))
                          else
                            for (final ex in exams)
                              Card(
                                child: ListTile(
                                  leading: const Icon(Icons.assignment_outlined),
                                  title: Text(ex.title),
                                  subtitle: Text('${ex.subjectName} • ${ex.questionCount} سؤال'),
                                ),
                              ),
                        ],
                      );
                    },
                  );
                },
              ),

              // Tab 5: Homework & Attendance
              StreamBuilder<List<HomeworkAssignmentEntity>>(
                stream: pilotRepo.watchHomeworkAssignments(widget.institutionId),
                builder: (context, hwSnap) {
                  final hws = (hwSnap.data ?? const <HomeworkAssignmentEntity>[])
                      .where((h) => teacherKeys.contains(h.teacherId))
                      .toList();
                  return StreamBuilder<List<AttendanceSessionEntity>>(
                    stream: pilotRepo.watchAttendanceSessions(widget.institutionId),
                    builder: (context, attSnap) {
                      final sessions = (attSnap.data ?? const <AttendanceSessionEntity>[])
                          .where((a) => teacherKeys.contains(a.recordedBy) || (a.teacherId != null && teacherKeys.contains(a.teacherId!)))
                          .toList();
                      return ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          Text(
                            s.t('الواجبات (${hws.length})', 'Homework (${hws.length})'),
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          const SizedBox(height: 8),
                          for (final h in hws)
                            Card(
                              child: ListTile(
                                leading: const Icon(Icons.menu_book_outlined),
                                title: Text(h.title),
                                subtitle: Text('${h.homeworkType} • ${h.maxScore}'),
                              ),
                            ),
                          if (hws.isEmpty) Text(s.t('لا توجد واجبات بعد.', 'No homework yet.')),
                          const Divider(height: 24),
                          Text(
                            s.t('جلسات الحضور (${sessions.length})', 'Attendance Sessions (${sessions.length})'),
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          const SizedBox(height: 8),
                          for (final at in sessions)
                            Card(
                              child: ListTile(
                                leading: const Icon(Icons.fact_check_outlined),
                                title: Text('${at.attendanceDateIso} (${at.attendanceMode})'),
                                subtitle: Text(at.approvalStatus),
                              ),
                            ),
                          if (sessions.isEmpty) Text(s.t('لا توجد جلسات حضور بعد.', 'No attendance sessions yet.')),
                        ],
                      );
                    },
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 150,
            child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }
}
