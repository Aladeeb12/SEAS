import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../auth/domain/entities/user_account_entity.dart';
import '../../domain/entities/institutional_entities.dart';

/// Phase 3 **Teachers & Explicit Subject/Class Assignments** Screen (`public.teacher_assignments`).
///
/// Establishes validated relational links: Teacher <-> Subject <-> Class/Section <-> Academic Year,
/// powering server-side RLS scoping for Teachers and Shared Question Banks.
class TeachersAndAssignmentsScreen extends ConsumerStatefulWidget {
  final String institutionId;

  const TeachersAndAssignmentsScreen({super.key, required this.institutionId});

  @override
  ConsumerState<TeachersAndAssignmentsScreen> createState() => _TeachersAndAssignmentsScreenState();
}

class _TeachersAndAssignmentsScreenState extends ConsumerState<TeachersAndAssignmentsScreen> {
  Future<void> _openAssignDialog({
    required List<UserAccountEntity> teachers,
    required List<SubjectEntity> subjects,
    required List<AcademicUnitEntity> classes,
    required List<AcademicYearEntity> years,
  }) async {
    final s = SeasStrings.of(context);
    if (teachers.isEmpty || subjects.isEmpty || classes.isEmpty || years.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t(
            'يرجى التأكد من وجود معلم واحد ومادة وفصل وعام دراسي واحد على الأقل قبل التعيين.',
            'Please ensure at least one teacher, subject, class, and academic year exist first.',
          )),
        ),
      );
      return;
    }

    var teacherId = teachers.first.id;
    var subjectId = subjects.first.id;
    var unitId = classes.first.id;
    var yearId = years.first.id;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.t('تعيين معلم لمادة وفصل', 'Assign Teacher to Subject & Class')),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: teacherId,
                  decoration: InputDecoration(labelText: s.t('المعلم', 'Teacher')),
                  items: [
                    for (final t in teachers)
                      DropdownMenuItem<String>(value: t.id, child: Text(t.fullName)),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => teacherId = v);
                  },
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: subjectId,
                  decoration: InputDecoration(labelText: s.t('المادة الدراسية', 'Subject')),
                  items: [
                    for (final subj in subjects)
                      DropdownMenuItem<String>(
                        value: subj.id,
                        child: Text('${subj.name} (${subj.code})'),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => subjectId = v);
                  },
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: unitId,
                  decoration: InputDecoration(labelText: s.t('الفصل / الشعبة', 'Class / Section')),
                  items: [
                    for (final c in classes)
                      DropdownMenuItem<String>(
                        value: c.id,
                        child: Text('${c.name} (${c.levelLabelAr})'),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => unitId = v);
                  },
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: yearId,
                  decoration: InputDecoration(labelText: s.t('العام الدراسي', 'Academic Year')),
                  items: [
                    for (final y in years)
                      DropdownMenuItem<String>(value: y.id, child: Text(y.name)),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => yearId = v);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                await ref.read(institutionalRepositoryProvider).upsertTeacherAssignment(
                      institutionId: widget.institutionId,
                      teacherId: teacherId,
                      subjectId: subjectId,
                      academicUnitId: unitId,
                      academicYearId: yearId,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: Text(s.t('حفظ التعيين', 'Save Assignment')),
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
    final userRepo = ref.watch(userManagementRepositoryProvider);
    final instRepo = ref.watch(institutionalRepositoryProvider);

    return StreamBuilder<List<UserAccountEntity>>(
      stream: userRepo.watchTeachers(widget.institutionId),
      builder: (context, teachersSnap) {
        final teachers = teachersSnap.data ?? const <UserAccountEntity>[];
        return StreamBuilder<List<SubjectEntity>>(
          stream: instRepo.watchSubjects(widget.institutionId),
          builder: (context, subjSnap) {
            final subjects = subjSnap.data ?? const <SubjectEntity>[];
            return StreamBuilder<List<AcademicUnitEntity>>(
              stream: instRepo.watchAcademicUnits(widget.institutionId),
              builder: (context, unitsSnap) {
                final units = unitsSnap.data ?? const <AcademicUnitEntity>[];
                return StreamBuilder<List<AcademicYearEntity>>(
                  stream: instRepo.watchAcademicYears(widget.institutionId),
                  builder: (context, yearsSnap) {
                    final years = yearsSnap.data ?? const <AcademicYearEntity>[];
                    return StreamBuilder<List<TeacherAssignmentEntity>>(
                      stream: instRepo.watchTeacherAssignments(widget.institutionId),
                      builder: (context, assignSnap) {
                        final assignments = assignSnap.data ?? const <TeacherAssignmentEntity>[];
                        final teacherMap = <String, UserAccountEntity>{for (final t in teachers) t.id: t};
                        final subjectMap = <String, SubjectEntity>{for (final sb in subjects) sb.id: sb};
                        final unitMap = <String, AcademicUnitEntity>{for (final u in units) u.id: u};
                        final yearMap = <String, AcademicYearEntity>{for (final y in years) y.id: y};

                        return ListView(
                          padding: const EdgeInsets.all(16),
                          children: [
                            Wrap(
                              spacing: 10,
                              runSpacing: 8,
                              alignment: WrapAlignment.spaceBetween,
                              children: [
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      s.t(
                                        'تعيينات المعلمين (${assignments.length})',
                                        'Teacher Assignments (${assignments.length})',
                                      ),
                                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                                    ),
                                    Text(
                                      s.t(
                                        'اربط كل معلم بالمادة والفصل والعام الدراسي لضبط الصلاحيات وبنك الأسئلة المشترك.',
                                        'Explicitly map teachers to subjects, classes, and academic years.',
                                      ),
                                      style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                                    ),
                                  ],
                                ),
                                FilledButton.icon(
                                  onPressed: () => unawaited(
                                    _openAssignDialog(
                                      teachers: teachers,
                                      subjects: subjects,
                                      classes: units,
                                      years: years,
                                    ),
                                  ),
                                  icon: const Icon(Icons.assignment_ind_outlined),
                                  label: Text(s.t('تعيين معلم جديد', 'Assign Teacher')),
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            if (assignments.isEmpty)
                              Card(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Center(
                                    child: Text(s.t(
                                      'لا توجد تعيينات معلمين بعد. أضف المعلمين من شاشة المستخدمين ثم عيّنهم هنا.',
                                      'No teacher assignments configured yet.',
                                    )),
                                  ),
                                ),
                              )
                            else
                              for (final a in assignments)
                                Card(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  child: ListTile(
                                    leading: CircleAvatar(
                                      backgroundColor: tokens.tealAccent.withAlpha(35),
                                      foregroundColor: tokens.primaryNavy,
                                      child: const Icon(Icons.person_pin_outlined),
                                    ),
                                    title: Text(
                                      teacherMap[a.teacherId]?.fullName ?? a.teacherId,
                                      style: const TextStyle(fontWeight: FontWeight.bold),
                                    ),
                                    subtitle: Text(
                                      '${subjectMap[a.subjectId]?.name ?? a.subjectId}'
                                      ' • ${unitMap[a.academicUnitId]?.name ?? a.academicUnitId}'
                                      ' • ${yearMap[a.academicYearId]?.name ?? a.academicYearId}',
                                    ),
                                    trailing: IconButton(
                                      tooltip: s.t('إلغاء التعيين', 'Remove Assignment'),
                                      icon: Icon(Icons.delete_outline, color: tokens.danger),
                                      onPressed: () => unawaited(
                                        instRepo.removeTeacherAssignment(a.id),
                                      ),
                                    ),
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
      },
    );
  }
}
