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
                      labelText: s.t('معرّف الدخول * (اسم مستخدم أو بريد أو هاتف)', 'Login Identifier * (Username, Email or Phone)'),
                      helperText: s.t(
                        'لا يلزم بريد إلكتروني لكل مستخدم. استخدم اسم مستخدم محلياً، أو رقم الهاتف/البريد للحسابات المفعّل لها تسجيل الدخول السحابي.',
                        'An email is not required for every user. Use a local username, or phone/email for accounts enabled for cloud sign-in.',
                      ),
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
                          'صلاحية محمية خادمياً (RLS): يقتصر حساب الطالب وولي الأمر على مشاهدة البيانات والنتائج المنشورة المصرح بها فقط.',
                          'Server-enforced RLS: Student & Guardian accounts are strictly read-only.',
                        ),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ] else ...[
                    const Divider(height: 22),
                    Text(
                      s.t('تخصيص الصلاحيات الدقيقة:', 'Granular Permissions:'),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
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
                      title: Text(s.t('مسح أوراق OMR (omr.scan)', 'OMR Scanning (omr.scan)')),
                      value: perms.omrScan,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(omrScan: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('المراجعة اليدوية للـ OMR (omr.review)', 'OMR Manual Review (omr.review)')),
                      value: perms.omrReview,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(omrReview: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('تصحيح الأسئلة المقالية (essay.grade)', 'Essay Grading (essay.grade)')),
                      value: perms.essayGrade,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(essayGrade: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('اعتماد النتائج الرسمية (results.approve)', 'Approve Results (results.approve)')),
                      value: perms.resultsApprove,
                      onChanged: role.isAdmin
                          ? null
                          : (v) => setDialogState(() => perms = perms.copyWith(resultsApprove: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: Text(s.t('نشر النتائج للطلاب وأولياء الأمور (results.publish)', 'Publish Results (results.publish)')),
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
            final users = usersSnap.data ?? const <UserAccountEntity>[];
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
                            s.t('المستخدمون والصلاحيات (${users.length})', 'Users & RBAC (${users.length})'),
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                          Text(
                            s.t(
                              'فصل كامل بين صلاحيات التصحيح والمراجعة والاعتماد والنشر.',
                              'Strict separation of scan, review, essay grading, approval, and publish permissions.',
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
                  const SizedBox(height: 14),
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
      if (p.omrScan) 'omr.scan',
      if (p.omrReview) 'omr.review',
      if (p.essayGrade) 'essay.grade',
      if (p.resultsApprove) 'results.approve',
      if (p.resultsPublish) 'results.publish',
      if (p.viewReports) s.t('التقارير', 'Reports'),
      if (p.exportReports) s.t('تصدير', 'Export'),
      if (p.manageInstitution) s.t('إدارة المؤسسة', 'Admin'),
    ];
    return list.isEmpty ? [s.t('بدون صلاحيات مفعلة', 'No active permissions')] : list;
  }
}
