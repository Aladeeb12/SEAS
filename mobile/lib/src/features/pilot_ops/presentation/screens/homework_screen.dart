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

/// Homework & Exercises Management Screen (All 4 Types + Split Completion & Grading Status).
/// Enforces logical RBAC & responsive layout:
/// - ONLY Teachers with active assignments create & grade homework (filtered strictly to their classes & subjects!).
/// - Institution Owner / Admin / Academic Manager get a read-only Oversight & Results view.
/// - Fully responsive: Split-View on Windows/Tablets (>= 760px) and Master-Detail on Android phones (< 760px).
class HomeworkScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String currentUserId;
  final bool canManage;
  final bool canGrade;
  final bool isOversightOnly;

  const HomeworkScreen({
    super.key,
    required this.institutionId,
    required this.currentUserId,
    required this.canManage,
    required this.canGrade,
    this.isOversightOnly = false,
  });

  @override
  ConsumerState<HomeworkScreen> createState() => _HomeworkScreenState();
}

class _HomeworkScreenState extends ConsumerState<HomeworkScreen> {
  String? _selectedHomeworkId;
  bool _mobileShowingDetails = false;

  Future<void> _openCreateHomeworkDialog({
    required List<AcademicYearEntity> years,
    required List<AcademicUnitEntity> units,
    required List<SubjectEntity> subjects,
    required List<TeacherAssignmentEntity> myAssignments,
  }) async {
    final s = SeasStrings.of(context);
    final unitById = <String, AcademicUnitEntity>{for (final u in units) u.id: u};
    final allowedUnitIds = AcademicUnitSorter.expandAssignedUnitIds(
      directUnitIds: myAssignments.map((a) => a.academicUnitId),
      allUnits: units,
    );
    final allowedSubjectIds = myAssignments.map((a) => a.subjectId).toSet();
    final filteredUnits = units
        .where((u) => u.unitLevel != 'stage' && allowedUnitIds.contains(u.id))
        .toList();
    final filteredSubjects = subjects.where((sb) => allowedSubjectIds.contains(sb.id)).toList();
    if (years.isEmpty || filteredUnits.isEmpty || filteredSubjects.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t(
            'لا توجد صفوف أو مواد مكلّف بتدريسها حالياً. تواصل مع إدارة المدرسة لتكليفك بالصف والمادة.',
            'No assigned classes/subjects found for your teacher profile.',
          )),
        ),
      );
      return;
    }

    final titleCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final maxScoreCtrl = TextEditingController(text: '10');
    var unitId = filteredUnits.first.id;
    List<SubjectEntity> subjectsForUnit(String uId) {
      final sIds = myAssignments
          .where(
            (a) => AcademicUnitSorter.assignmentCoversUnit(
              assignedUnitId: a.academicUnitId,
              targetUnitId: uId,
              unitById: unitById,
            ),
          )
          .map((a) => a.subjectId)
          .toSet();
      final matched = filteredSubjects.where((sb) => sIds.contains(sb.id)).toList();
      return matched.isNotEmpty ? matched : filteredSubjects;
    }
    var availableSubjects = subjectsForUnit(unitId);
    var subjectId = availableSubjects.first.id;
    var hwType = 'electronic';
    var requireApproval = true;
    String? err;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('إنشاء واجب جديد (فصولك وموادك المكلّف بها)', 'Create Homework Assignment')),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: titleCtrl,
                    decoration: InputDecoration(labelText: s.t('عنوان الواجب *', 'Homework Title *')),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    value: hwType,
                    decoration: InputDecoration(labelText: s.t('نوع الواجب *', 'Homework Type *')),
                    items: [
                      for (final t in const ['electronic', 'paper', 'paper_photo', 'practical_oral'])
                        DropdownMenuItem<String>(
                          value: t,
                          child: Text(s.isArabic
                              ? HomeworkAssignmentEntity.typeLabelAr(t)
                              : HomeworkAssignmentEntity.typeLabelEn(t),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) setDlg(() => hwType = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  SeasSearchableSelect<String>(
                    labelText: s.t('الفصل المستهدف *', 'Target Class *'),
                    value: unitId,
                    options: [
                      for (final u in filteredUnits)
                        SeasSelectOption<String>(value: u.id, label: u.name, subtitle: u.levelLabelAr),
                    ],
                    onChanged: (v) {
                      setDlg(() {
                        unitId = v;
                        availableSubjects = subjectsForUnit(unitId);
                        if (!availableSubjects.any((sb) => sb.id == subjectId)) {
                          subjectId = availableSubjects.first.id;
                        }
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  SeasSearchableSelect<String>(
                    labelText: s.t('المادة *', 'Subject *'),
                    value: availableSubjects.any((sb) => sb.id == subjectId) ? subjectId : availableSubjects.first.id,
                    options: [
                      for (final sb in availableSubjects)
                        SeasSelectOption<String>(value: sb.id, label: sb.name, subtitle: sb.code),
                    ],
                    onChanged: (v) => setDlg(() => subjectId = v),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: maxScoreCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(labelText: s.t('الدرجة القصوى', 'Max Score')),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: descCtrl,
                    maxLines: 3,
                    decoration: InputDecoration(labelText: s.t('التعليمات والوصف', 'Instructions')),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.t('يتطلب اعتماد الدرجة قبل عرضها للطالب', 'Require grade approval before release')),
                    value: requireApproval,
                    onChanged: (v) => setDlg(() => requireApproval = v),
                  ),
                  if (err != null) ...[
                    const SizedBox(height: 8),
                    Text(err!, style: const TextStyle(color: SeasTheme.dangerRed, fontSize: 12)),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                if (titleCtrl.text.trim().isEmpty) return;
                try {
                  final created = await ref.read(pilotOperationsRepositoryProvider).createHomeworkAssignment(
                        institutionId: widget.institutionId,
                        academicYearId: years.first.id,
                        academicUnitId: unitId,
                        subjectId: subjectId,
                        teacherId: widget.currentUserId,
                        title: titleCtrl.text.trim(),
                        description: descCtrl.text.trim(),
                        homeworkType: hwType,
                        maxScore: double.tryParse(maxScoreCtrl.text.trim()) ?? 10.0,
                        dueAtUtc: DateTime.now().toUtc().add(const Duration(days: 3)),
                        requireGradeApproval: requireApproval,
                        enforceTeacherScope: myAssignments.isNotEmpty,
                      );
                  if (mounted) {
                    setState(() {
                      _selectedHomeworkId = created.id;
                      _mobileShowingDetails = true;
                    });
                  }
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
    titleCtrl.dispose();
    descCtrl.dispose();
    maxScoreCtrl.dispose();
  }

  Future<void> _openGradeSubmissionDialog({
    required HomeworkAssignmentEntity hw,
    required HomeworkSubmissionEntity sub,
    required String studentName,
  }) async {
    final s = SeasStrings.of(context);
    final scoreCtrl = TextEditingController(
      text: sub.awardedScore?.toString() ?? sub.autoGradedScore?.toString() ?? '',
    );
    final feedbackCtrl = TextEditingController(text: sub.teacherFeedback ?? '');
    var gradingStatus = sub.gradingStatus == 'pending_review' ? 'approved' : sub.gradingStatus;
    String? err;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text('${s.t("تقييم تسليم الطالب", "Grade Submission")}: $studentName'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${s.t("الدرجة القصوى", "Max Score")}: ${hw.maxScore}'
                  '${sub.autoGradedScore != null ? " • ${s.t("الدرجة الآلية المقترحة", "Auto-graded")}: ${sub.autoGradedScore}" : ""}',
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: scoreCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: s.t('الدرجة المستحقة *', 'Awarded Score *')),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  value: gradingStatus,
                  decoration: InputDecoration(labelText: s.t('حالة التقييم والاعتماد', 'Grading Status')),
                  items: [
                    DropdownMenuItem<String>(value: 'graded', child: Text(s.t('تم التقييم (بانتظار الاعتماد)', 'Graded (Draft)'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem<String>(value: 'approved', child: Text(s.t('معتمد للعرض للطالب وولي الأمر', 'Approved for Release'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem<String>(value: 'needs_revision', child: Text(s.t('يحتاج مراجعة / إعادة حل', 'Needs Revision'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) {
                    if (v != null) setDlg(() => gradingStatus = v);
                  },
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: feedbackCtrl,
                  maxLines: 2,
                  decoration: InputDecoration(labelText: s.t('ملاحظات المعلم للطالب', 'Teacher Feedback')),
                ),
                if (err != null) ...[
                  const SizedBox(height: 8),
                  Text(err!, style: const TextStyle(color: SeasTheme.dangerRed, fontSize: 12)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                final parsed = double.tryParse(scoreCtrl.text.trim());
                if (parsed == null) {
                  setDlg(() => err = s.t('أدخل درجة رقمية صالحة.', 'Enter a valid numeric score.'));
                  return;
                }
                try {
                  await ref.read(pilotOperationsRepositoryProvider).gradeHomeworkSubmission(
                        submissionId: sub.id,
                        awardedScore: parsed,
                        gradingStatus: gradingStatus,
                        teacherFeedback: feedbackCtrl.text.trim(),
                        actorUserId: widget.currentUserId,
                      );
                  if (ctx.mounted) Navigator.of(ctx).pop();
                } catch (e) {
                  setDlg(() => err = e.toString());
                }
              },
              child: Text(s.save),
            ),
          ],
        ),
      ),
    );
    scoreCtrl.dispose();
    feedbackCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final studentRepo = ref.watch(studentRepositoryProvider);
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);

    return StreamBuilder<List<AcademicYearEntity>>(
      stream: instRepo.watchAcademicYears(widget.institutionId),
      builder: (context, yearsSnap) {
        final years = yearsSnap.data ?? const <AcademicYearEntity>[];
        return StreamBuilder<List<AcademicUnitEntity>>(
          stream: instRepo.watchAcademicUnits(widget.institutionId),
          builder: (context, unitsSnap) {
            final units = unitsSnap.data ?? const <AcademicUnitEntity>[];
            final unitMap = {for (final u in units) u.id: u.name};
            return StreamBuilder<List<SubjectEntity>>(
              stream: instRepo.watchSubjects(widget.institutionId),
              builder: (context, subjSnap) {
                final subjects = subjSnap.data ?? const <SubjectEntity>[];
                final subjMap = {for (final sb in subjects) sb.id: sb.name};
                return StreamBuilder<List<TeacherProfileEntity>>(
                  stream: s2Repo.watchTeacherProfiles(widget.institutionId),
                  builder: (context, profSnap) {
                    final profiles = profSnap.data ?? const <TeacherProfileEntity>[];
                    final myIds = <String>{widget.currentUserId};
                    for (final tp in profiles) {
                      if (tp.userId == widget.currentUserId || tp.id == widget.currentUserId) {
                        myIds.add(tp.id);
                        if (tp.userId != null) myIds.add(tp.userId!);
                      }
                    }
                    return StreamBuilder<List<TeacherAssignmentEntity>>(
                      stream: instRepo.watchTeacherAssignments(widget.institutionId),
                      builder: (context, assignSnap) {
                        final allAssigns = assignSnap.data ?? const <TeacherAssignmentEntity>[];
                        final myAssignments =
                            allAssigns.where((a) => a.isActive && myIds.contains(a.teacherId)).toList();
                        return StreamBuilder<List<StudentEntity>>(
                          stream: studentRepo.watchStudents(widget.institutionId),
                          builder: (context, stuSnap) {
                            final students = stuSnap.data ?? const <StudentEntity>[];
                            return StreamBuilder<List<HomeworkAssignmentEntity>>(
                              stream: pilotRepo.watchHomeworkAssignments(widget.institutionId),
                              builder: (context, hwSnap) {
                                final allHw = hwSnap.data ?? const <HomeworkAssignmentEntity>[];
                                final list = (!widget.isOversightOnly && myAssignments.isNotEmpty)
                                    ? allHw
                                        .where(
                                          (h) =>
                                              myIds.contains(h.teacherId) ||
                                              myAssignments.any(
                                                (a) =>
                                                    a.academicUnitId == h.academicUnitId &&
                                                    a.subjectId == h.subjectId,
                                              ),
                                        )
                                        .toList()
                                    : allHw;
                                HomeworkAssignmentEntity? selected;
                                for (final h in list) {
                                  if (h.id == _selectedHomeworkId) selected = h;
                                }
                                selected ??= list.isNotEmpty ? list.first : null;

                                return Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              widget.isOversightOnly
                                                  ? s.t('متابعة ونتائج الواجبات (${list.length})', 'Homework Results & Oversight (${list.length})')
                                                  : s.t('الواجبات والتمارين (${list.length})', 'Homework & Exercises (${list.length})'),
                                              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                                            ),
                                          ),
                                          if (widget.canManage && !widget.isOversightOnly)
                                            FilledButton.icon(
                                              onPressed: () => unawaited(_openCreateHomeworkDialog(
                                                years: years,
                                                units: units,
                                                subjects: subjects,
                                                myAssignments: myAssignments,
                                              )),
                                              icon: const Icon(Icons.add),
                                              label: Text(s.t('واجب جديد', 'New Homework')),
                                            ),
                                        ],
                                      ),
                                      if (widget.isOversightOnly) ...[
                                        const SizedBox(height: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                          decoration: BoxDecoration(
                                            color: tokens.tealAccent.withAlpha(22),
                                            borderRadius: BorderRadius.circular(10),
                                            border: Border.all(color: tokens.tealAccent.withAlpha(70)),
                                          ),
                                          child: Text(
                                            s.t(
                                              'وضع الإشراف والنتائج: إضافة وتصحيح الواجبات مخصص حصراً للمعلمين المكلّفين في فصولهم؛ يمكنك هنا متابعة نسب التسليم والنتائج المعتمدة.',
                                              'Oversight Mode: Only assigned teachers create and grade homework. Here you monitor completion rates and approved results.',
                                            ),
                                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 12),
                                      if (list.isEmpty)
                                        Expanded(
                                          child: Center(
                                            child: Text(
                                              s.t('لا توجد واجبات بعد. يدعم النظام الواجبات الإلكترونية والورقية والصورية والعملية.',
                                                  'No homework assignments yet. Supports electronic, paper, photo, and practical types.'),
                                              style: TextStyle(color: tokens.textSecondary),
                                            ),
                                          ),
                                        )
                                      else
                                        Expanded(
                                          child: LayoutBuilder(
                                            builder: (context, box) {
                                              final isWide = box.maxWidth >= 760;
                                              final hwListWidget = ListView.separated(
                                                itemCount: list.length,
                                                separatorBuilder: (_, __) => const SizedBox(height: 8),
                                                itemBuilder: (context, idx) {
                                                  final h = list[idx];
                                                  final isSel = selected?.id == h.id;
                                                  return Card(
                                                    color: isSel ? tokens.tealAccent.withAlpha(24) : null,
                                                    child: ListTile(
                                                      title: Text(h.title, style: const TextStyle(fontWeight: FontWeight.bold)),
                                                      subtitle: Text(
                                                        '${s.isArabic ? HomeworkAssignmentEntity.typeLabelAr(h.homeworkType) : HomeworkAssignmentEntity.typeLabelEn(h.homeworkType)}\n'
                                                        '${subjMap[h.subjectId] ?? ""} • ${unitMap[h.academicUnitId] ?? ""} • ${h.maxScore} ${s.t("درجة", "pts")}',
                                                        style: const TextStyle(fontSize: 11.5),
                                                      ),
                                                      trailing: isWide ? null : const Icon(Icons.chevron_right),
                                                      onTap: () => setState(() {
                                                        _selectedHomeworkId = h.id;
                                                        _mobileShowingDetails = true;
                                                      }),
                                                    ),
                                                  );
                                                },
                                              );

                                              if (isWide) {
                                                return Row(
                                                  crossAxisAlignment: CrossAxisAlignment.start,
                                                  children: [
                                                    SizedBox(width: 300, child: hwListWidget),
                                                    const SizedBox(width: 14),
                                                    Expanded(
                                                      child: _buildSubmissionsPanel(s, tokens, selected!, students),
                                                    ),
                                                  ],
                                                );
                                              }
                                              if (_mobileShowingDetails && selected != null) {
                                                return Column(
                                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                                  children: [
                                                    Align(
                                                      alignment: AlignmentDirectional.centerStart,
                                                      child: TextButton.icon(
                                                        onPressed: () => setState(() => _mobileShowingDetails = false),
                                                        icon: const Icon(Icons.arrow_back),
                                                        label: Text(s.t('العودة لقائمة الواجبات', 'Back to Homework List')),
                                                      ),
                                                    ),
                                                    Expanded(
                                                      child: _buildSubmissionsPanel(s, tokens, selected, students),
                                                    ),
                                                  ],
                                                );
                                              }
                                              return hwListWidget;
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

  Widget _buildSubmissionsPanel(
    SeasStrings s,
    SeasTokens tokens,
    HomeworkAssignmentEntity hw,
    List<StudentEntity> allStudents,
  ) {
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);
    final classStudents = allStudents.where((st) => st.academicUnitId == hw.academicUnitId).toList();

    return StreamBuilder<List<HomeworkSubmissionEntity>>(
      stream: pilotRepo.watchHomeworkSubmissions(hw.id),
      builder: (context, subSnap) {
        final subs = subSnap.data ?? const <HomeworkSubmissionEntity>[];
        final subByStudent = {for (final sb in subs) sb.studentId: sb};

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(hw.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                if (hw.description != null && hw.description!.isNotEmpty)
                  Text(hw.description!, style: TextStyle(fontSize: 12.5, color: tokens.textSecondary)),
                const Divider(height: 18),
                Expanded(
                  child: classStudents.isEmpty
                      ? Center(child: Text(s.t('لا يوجد طلاب في فصل هذا الواجب.', 'No students in this class.')))
                      : ListView.separated(
                          itemCount: classStudents.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (context, idx) {
                            final st = classStudents[idx];
                            final sub = subByStudent[st.id];
                            final comp = sub?.completionStatus ?? 'not_started';
                            final gradeSt = sub?.gradingStatus ?? 'pending_review';
                            final scoreLabel = sub?.awardedScore != null
                                ? '${sub!.awardedScore} / ${hw.maxScore}'
                                : s.t('غير مقيّم بعد', 'Ungraded');

                            return ListTile(
                              title: Text(st.fullName, style: const TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: Text(
                                '${s.t("حالة التسليم", "Completion")}: $comp • '
                                '${s.t("حالة التقييم", "Grading")}: $gradeSt • $scoreLabel',
                                style: const TextStyle(fontSize: 12),
                              ),
                              trailing: Wrap(
                                spacing: 6,
                                children: [
                                  if (sub == null && !widget.isOversightOnly)
                                    OutlinedButton(
                                      onPressed: () => unawaited(
                                        pilotRepo.submitHomework(
                                          institutionId: widget.institutionId,
                                          homeworkId: hw.id,
                                          studentId: st.id,
                                          completionStatus: hw.homeworkType == 'paper'
                                              ? 'completed_in_class'
                                              : 'submitted',
                                        ),
                                      ),
                                      child: Text(
                                        hw.homeworkType == 'paper'
                                            ? s.t('تم التسليم صفياً', 'Completed in Class')
                                            : s.t('تسجيل تسليم', 'Mark Submitted'),
                                      ),
                                    ),
                                  if (sub != null && widget.canGrade && !widget.isOversightOnly)
                                    FilledButton.tonal(
                                      onPressed: () => unawaited(
                                        _openGradeSubmissionDialog(hw: hw, sub: sub, studentName: st.fullName),
                                      ),
                                      child: Text(s.t('تقييم واعتماد', 'Grade & Approve')),
                                    ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
