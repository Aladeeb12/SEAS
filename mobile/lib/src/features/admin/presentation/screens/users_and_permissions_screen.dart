import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../auth/domain/entities/rbac_permissions.dart';
import '../../../auth/domain/entities/user_account_entity.dart';

/// Institution Administrator 6-Role RBAC User Management & Granular Permissions Screen.
///
/// Enforces explicit separation between OMR Scanning (`omr.scan`), Manual Review (`omr.review`),
/// Essay Grading (`essay.grade`), Result Approval (`results.approve`), and Publishing (`results.publish`).
class UsersAndPermissionsScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String currentUserId;

  const UsersAndPermissionsScreen({
    super.key,
    required this.institutionId,
    required this.currentUserId,
  });

  @override
  ConsumerState<UsersAndPermissionsScreen> createState() => _UsersAndPermissionsScreenState();
}

class _UsersAndPermissionsScreenState extends ConsumerState<UsersAndPermissionsScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openUserDialog({
    UserAccountEntity? existing,
    required List<StudentEntity> students,
  }) async {
    final s = SeasStrings.of(context);
    final nameCtrl = TextEditingController(text: existing?.fullName ?? '');
    final loginCtrl = TextEditingController(text: existing?.emailOrUsername ?? '');
    final phoneCtrl = TextEditingController(text: existing?.phone ?? '');
    final pinCtrl = TextEditingController();
    var role = existing?.role ?? AppRole.teacher;
    if (role == AppRole.platformAdmin) role = AppRole.institutionAdmin;
    var perms = existing?.permissions ?? UserPermissions.defaultsForRole(role);
    String? linkedStudentId = existing?.linkedStudentId;
    var isActive = existing?.isActive ?? true;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null
              ? s.t('إضافة مستخدم وتحديد صلاحياته', 'Add User & Permissions')
              : s.t('تعديل المستخدم والصلاحيات', 'Edit User & Permissions')),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(labelText: s.t('الاسم الكامل *', 'Full Name *')),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: loginCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('البريد الإلكتروني الرسمي *', 'Official Email *'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: phoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: InputDecoration(labelText: s.t('رقم الجوال (اختياري)', 'Phone')),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: pinCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: existing == null
                          ? s.t('رمز الدخول المحلي الاحتياطي (6+ أحرف)', 'Local Offline PIN (6+ chars)')
                          : s.t('رمز دخول جديد (اتركه فارغاً للإبقاء على الحالي)', 'New Local PIN (optional)'),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<AppRole>(
                    value: role,
                    decoration: InputDecoration(labelText: s.t('الدور الوظيفي', 'Role')),
                    items: [
                      for (final r in AppRole.institutionManageableRoles)
                        DropdownMenuItem<AppRole>(
                          value: r,
                          child: Text(s.isArabic ? r.labelAr : r.labelEn),
                        ),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      setDialogState(() {
                        role = v;
                        perms = UserPermissions.defaultsForRole(v);
                      });
                    },
                  ),
                  if (role.isStudentOrGuardian) ...[
                    if (role == AppRole.student) ...[
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String?>(
                        value: students.any((st) => st.id == linkedStudentId) ? linkedStudentId : null,
                        decoration: InputDecoration(
                          labelText: s.t('ربط الحساب بسجل الطالب', 'Link to Student Record'),
                        ),
                        items: [
                          DropdownMenuItem<String?>(
                            value: null,
                            child: Text(s.t('بدون ربط محدد', 'Unlinked')),
                          ),
                          for (final st in students)
                            DropdownMenuItem<String?>(
                              value: st.id,
                              child: Text('${st.fullName} (${st.academicNumber})'),
                            ),
                        ],
                        onChanged: (v) => setDialogState(() => linkedStudentId = v),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: SeasTheme.tealSecondary.withAlpha(25),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        s.t(
                          'حماية تلقائية: يقتصر حساب الطالب وولي الأمر على متابعة الحضور والواجبات والنتائج المعتمدة والمنشورة فقط دون أي صلاحية للتعديل.',
                          'Protected Access: Student & Guardian accounts are strictly view-only for attendance, homework, and published results.',
                        ),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ] else ...[
                    const SizedBox(height: 8),
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text(
                        s.t('تخصيص الصلاحيات المتقدمة (اختياري)', 'Customize Advanced Permissions (optional)'),
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                      ),
                      subtitle: Text(
                        s.t('مُعدّة تلقائياً وفق الدور المختار — افتحها فقط للتعديل اليدوي.',
                            'Pre-configured for the selected role — expand only to override.'),
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      children: [
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('إدارة الهيكل التعليمي والمواد', 'Manage Academic Structure')),
                      value: perms.manageAcademicStructure,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(manageAcademicStructure: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('إدارة الطلاب وأولياء الأمور', 'Manage Students & Guardians')),
                      value: perms.manageStudents,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(manageStudents: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('إدارة المعلمين والتعيينات', 'Manage Teachers & Assignments')),
                      value: perms.manageTeachers,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(manageTeachers: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('بنك الأسئلة (الخاص والمشترك)', 'Question Bank')),
                      value: perms.manageQuestionBank,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(manageQuestionBank: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('إدارة الاختبارات وتوليد النماذج', 'Examinations & Versions')),
                      value: perms.manageExams,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(manageExams: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('إدارة الجدول الدراسي', 'Manage Timetable')),
                      value: perms.manageTimetable,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(manageTimetable: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('تسجيل الحضور والغياب', 'Record Attendance')),
                      value: perms.recordAttendance,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(recordAttendance: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('اعتماد كشوف الحضور', 'Approve Attendance')),
                      value: perms.approveAttendance,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(approveAttendance: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('إدارة الواجبات والتمارين', 'Manage Homework')),
                      value: perms.manageHomework,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(manageHomework: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('تقييم وتصحيح الواجبات', 'Grade Homework')),
                      value: perms.gradeHomework,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(gradeHomework: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('إدارة الرسوم الدراسية', 'Manage Tuition Fees')),
                      value: perms.manageFees,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(manageFees: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('تسجيل دفعات الرسوم', 'Record Fee Payments')),
                      value: perms.recordFeePayments,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(recordFeePayments: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('اعتماد دفعات الرسوم', 'Approve Fee Payments')),
                      value: perms.approveFeePayments,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(approveFeePayments: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('إدارة الإشعارات والملاحظات', 'Manage Alerts & Notes')),
                      value: perms.manageNotes || perms.manageNotifications,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(
                                () => perms = perms.copyWith(manageNotes: v, manageNotifications: v),
                              ),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('إدارة إشعارات واتساب', 'Manage WhatsApp Alerts')),
                      value: perms.manageWhatsapp,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(manageWhatsapp: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('مسح وتصحيح أوراق الإجابة الآلي', 'Automated Sheet Scanning')),
                      value: perms.omrScan,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(omrScan: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('المراجعة اليدوية للأوراق', 'Manual Answer Review')),
                      value: perms.omrReview,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(omrReview: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('تصحيح الأسئلة المقالية', 'Essay Grading')),
                      value: perms.essayGrade,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(essayGrade: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('اعتماد النتائج الرسمية', 'Approve Official Results')),
                      value: perms.resultsApprove,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(resultsApprove: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('نشر النتائج للطلاب وأولياء الأمور', 'Publish Results to Portal')),
                      value: perms.resultsPublish,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(resultsPublish: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('عرض التقارير والتحليل', 'View Reports')),
                      value: perms.viewReports,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(viewReports: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('تصدير تقارير Excel / PDF', 'Export Reports')),
                      value: perms.exportReports,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(exportReports: v)),
                    ),
                      ],
                    ),
                  ],
                  const Divider(),
                  SwitchListTile(
                    dense: true,
                    title: Text(s.t('الحساب نشط ويسمح بتسجيل الدخول', 'Account Active')),
                    value: isActive,
                    onChanged: (v) => setDialogState(() => isActive = v),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                if (nameCtrl.text.trim().isEmpty || loginCtrl.text.trim().isEmpty) return;
                await ref.read(userManagementRepositoryProvider).upsertUser(
                      id: existing?.id,
                      institutionId: widget.institutionId,
                      fullName: nameCtrl.text.trim(),
                      emailOrUsername: loginCtrl.text.trim(),
                      phone: phoneCtrl.text.trim().isEmpty ? null : phoneCtrl.text.trim(),
                      role: role,
                      permissions: perms,
                      linkedStudentId: linkedStudentId,
                      newLocalPin: pinCtrl.text.trim().isEmpty ? null : pinCtrl.text.trim(),
                      isActive: isActive,
                      actorUserId: widget.currentUserId,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop(true);
              },
              child: Text(s.save),
            ),
          ],
        ),
      ),
    );

    nameCtrl.dispose();
    loginCtrl.dispose();
    phoneCtrl.dispose();
    pinCtrl.dispose();

    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.t('تم حفظ بيانات المستخدم وصلاحياته ✓', 'User & permissions saved ✓'))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final userRepo = ref.watch(userManagementRepositoryProvider);
    final studentRepo = ref.watch(studentRepositoryProvider);

    return StreamBuilder<List<StudentEntity>>(
      stream: studentRepo.watchStudents(widget.institutionId),
      builder: (context, studentsSnap) {
        final students = studentsSnap.data ?? const <StudentEntity>[];
        return StreamBuilder<List<UserAccountEntity>>(
          stream: userRepo.watchUsers(widget.institutionId),
          builder: (context, usersSnap) {
            final allUsers = usersSnap.data ?? const <UserAccountEntity>[];
            final q = _query.trim().toLowerCase();
            final users = q.isEmpty
                ? allUsers
                : allUsers
                    .where(
                      (u) =>
                          u.fullName.toLowerCase().contains(q) ||
                          u.emailOrUsername.toLowerCase().contains(q) ||
                          u.role.labelAr.toLowerCase().contains(q) ||
                          u.role.labelEn.toLowerCase().contains(q),
                    )
                    .toList();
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
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.t('المستخدمون والصلاحيات (${users.length})', 'Users & Permissions (${users.length})'),
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                          Text(
                            s.t(
                              'إدارة حسابات الكادر الإداري والمعلمين والمحاسبين مع تخصيص الصلاحيات لكل موظف.',
                              'Manage staff, teachers, and accountants with tailored role permissions.',
                            ),
                            style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                          ),
                        ],
                      ),
                      FilledButton.icon(
                        onPressed: () => unawaited(_openUserDialog(students: students)),
                        icon: const Icon(Icons.person_add_alt_1),
                        label: Text(s.t('إضافة مستخدم', 'Add User')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _searchCtrl,
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(Icons.search),
                      hintText: s.t('ابحث باسم المستخدم أو البريد أو الدور...', 'Search by name, email, or role...'),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() => _query = '');
                              },
                            ),
                    ),
                    onChanged: (v) => setState(() => _query = v),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: ListView.separated(
                      itemCount: users.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (context, idx) {
                        final u = users[idx];
                        final permLabels = _activePermissionBadges(s, u);
                        return Card(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    CircleAvatar(
                                      backgroundColor: u.isActive
                                          ? (u.role.isAdmin
                                              ? tokens.primaryNavy
                                              : tokens.tealAccent)
                                          : Colors.grey,
                                      foregroundColor: Colors.white,
                                      child: Icon(
                                        u.role.isAdmin
                                            ? Icons.admin_panel_settings
                                            : (u.role.isStudentOrGuardian
                                                ? Icons.school
                                                : Icons.person),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            u.fullName,
                                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                          ),
                                          Text(
                                            '${u.emailOrUsername} • ${s.isArabic ? u.role.labelAr : u.role.labelEn}'
                                            '${u.isActive ? "" : " • (${s.t("موقوف", "Suspended")})"}',
                                            style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: s.t('تعديل الصلاحيات', 'Edit Permissions'),
                                      icon: const Icon(Icons.tune),
                                      onPressed: () =>
                                          unawaited(_openUserDialog(existing: u, students: students)),
                                    ),
                                    if (u.id != widget.currentUserId)
                                      Switch(
                                        value: u.isActive,
                                        onChanged: (v) => unawaited(
                                          userRepo.setUserActive(
                                            userId: u.id,
                                            isActive: v,
                                            actorUserId: widget.currentUserId,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final badge in permLabels)
                                      Chip(
                                        visualDensity: VisualDensity.compact,
                                        label: Text(badge, style: const TextStyle(fontSize: 11)),
                                      ),
                                  ],
                                ),
                              ],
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
  }

  List<String> _activePermissionBadges(SeasStrings s, UserAccountEntity u) {
    if (u.role.isStudentOrGuardian) {
      return [s.t('بوابة الطالب وولي الأمر (عرض فقط)', 'Student & Guardian Portal (Read-Only)')];
    }
    final p = u.permissions;
    final list = <String>[
      if (p.manageAcademicStructure) s.t('الهيكل التعليمي', 'Structure'),
      if (p.manageStudents) s.t('الطلاب وأولياء الأمور', 'Students'),
      if (p.manageTeachers) s.t('المعلمون', 'Teachers'),
      if (p.manageQuestionBank) s.t('بنك الأسئلة', 'Question Bank'),
      if (p.manageExams) s.t('الاختبارات', 'Exams'),
      if (p.manageTimetable) s.t('الجدول الدراسي', 'Timetable'),
      if (p.recordAttendance) s.t('الحضور والغياب', 'Attendance'),
      if (p.manageHomework) s.t('الواجبات', 'Homework'),
      if (p.manageFees || p.recordFeePayments) s.t('الرسوم الدراسية', 'Tuition Fees'),
      if (p.omrScan) s.t('مسح الأوراق', 'Sheet Scan'),
      if (p.omrReview) s.t('مراجعة الإجابات', 'Answer Review'),
      if (p.essayGrade) s.t('تصحيح مقالي', 'Essay Grade'),
      if (p.resultsApprove) s.t('اعتماد النتائج', 'Approve Results'),
      if (p.resultsPublish) s.t('نشر النتائج', 'Publish Results'),
      if (p.viewReports) s.t('التقارير', 'Reports'),
      if (p.exportReports) s.t('تصدير', 'Export'),
      if (p.manageInstitution) s.t('إدارة المؤسسة', 'Admin'),
    ];
    return list.isEmpty ? [s.t('بدون صلاحيات مفعلة', 'No active permissions')] : list;
  }
}
