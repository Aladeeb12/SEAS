import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../domain/entities/pilot_entities.dart';

/// Homework & Exercises Management Screen (All 4 Types + Split Completion & Grading Status).
/// Enforces Pilot invariants:
/// - Electronic, Paper, Paper + Photo Upload, and Practical/Oral homework types.
/// - Completion status strictly separated from grading status.
/// - NEVER assigns 0 automatically before explicit grading!
class HomeworkScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String currentUserId;
  final bool canManage;
  final bool canGrade;

  const HomeworkScreen({
    super.key,
    required this.institutionId,
    required this.currentUserId,
    required this.canManage,
    required this.canGrade,
  });

  @override
  ConsumerState<HomeworkScreen> createState() => _HomeworkScreenState();
}

class _HomeworkScreenState extends ConsumerState<HomeworkScreen> {
  String? _selectedHomeworkId;

  Future<void> _openCreateHomeworkDialog({
    required List<AcademicYearEntity> years,
    required List<AcademicUnitEntity> units,
    required List<SubjectEntity> subjects,
  }) async {
    final s = SeasStrings.of(context);
    if (years.isEmpty || units.isEmpty || subjects.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.t('أضف سنة دراسية وفصلاً ومادة أولاً.', 'Add academic year, class, and subject first.'))),
      );
      return;
    }

    final titleCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final maxScoreCtrl = TextEditingController(text: '10');
    var unitId = units.first.id;
    var subjectId = subjects.first.id;
    var hwType = 'electronic';
    var requireApproval = true;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('إنشاء واجب أو تمرين جديد', 'Create Homework Assignment')),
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
                    value: hwType,
                    decoration: InputDecoration(labelText: s.t('نوع الواجب *', 'Homework Type *')),
                    items: [
                      for (final t in const ['electronic', 'paper', 'paper_photo', 'practical_oral'])
                        DropdownMenuItem<String>(
                          value: t,
                          child: Text(s.isArabic
                              ? HomeworkAssignmentEntity.typeLabelAr(t)
                              : HomeworkAssignmentEntity.typeLabelEn(t)),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) setDlg(() => hwType = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: unitId,
                    decoration: InputDecoration(labelText: s.t('الفصل المستهدف *', 'Target Class *')),
                    items: [for (final u in units) DropdownMenuItem<String>(value: u.id, child: Text(u.name))],
                    onChanged: (v) {
                      if (v != null) setDlg(() => unitId = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: subjectId,
                    decoration: InputDecoration(labelText: s.t('المادة *', 'Subject *')),
                    items: [for (final sb in subjects) DropdownMenuItem<String>(value: sb.id, child: Text(sb.name))],
                    onChanged: (v) {
                      if (v != null) setDlg(() => subjectId = v);
                    },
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
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                if (titleCtrl.text.trim().isEmpty) return;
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
                    );
                if (mounted) setState(() => _selectedHomeworkId = created.id);
                if (ctx.mounted) Navigator.of(ctx).pop();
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
                  value: gradingStatus,
                  decoration: InputDecoration(labelText: s.t('حالة التقييم والاعتماد', 'Grading Status')),
                  items: [
                    DropdownMenuItem<String>(value: 'graded', child: Text(s.t('تم التقييم (بانتظار الاعتماد)', 'Graded (Draft)'))),
                    DropdownMenuItem<String>(value: 'approved', child: Text(s.t('معتمد للعرض للطالب وولي الأمر', 'Approved for Release'))),
                    DropdownMenuItem<String>(value: 'needs_revision', child: Text(s.t('يحتاج مراجعة / إعادة حل', 'Needs Revision'))),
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
                return StreamBuilder<List<StudentEntity>>(
                  stream: studentRepo.watchStudents(widget.institutionId),
                  builder: (context, stuSnap) {
                    final students = stuSnap.data ?? const <StudentEntity>[];
                    return StreamBuilder<List<HomeworkAssignmentEntity>>(
                      stream: pilotRepo.watchHomeworkAssignments(widget.institutionId),
                      builder: (context, hwSnap) {
                        final list = hwSnap.data ?? const <HomeworkAssignmentEntity>[];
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
                                      s.t('الواجبات والتمارين (${list.length})', 'Homework & Exercises (${list.length})'),
                                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                                    ),
                                  ),
                                  if (widget.canManage)
                                    FilledButton.icon(
                                      onPressed: () => unawaited(_openCreateHomeworkDialog(
                                        years: years,
                                        units: units,
                                        subjects: subjects,
                                      )),
                                      icon: const Icon(Icons.add),
                                      label: Text(s.t('واجب جديد', 'New Homework')),
                                    ),
                                ],
                              ),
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
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      SizedBox(
                                        width: 300,
                                        child: ListView.separated(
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
                                                onTap: () => setState(() => _selectedHomeworkId = h.id),
                                              ),
                                            );
                                          },
                                        ),
                                      ),
                                      const SizedBox(width: 14),
                                      Expanded(
                                        child: _buildSubmissionsPanel(s, tokens, selected!, students),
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
                                  if (sub == null)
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
                                  if (sub != null && widget.canGrade)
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
