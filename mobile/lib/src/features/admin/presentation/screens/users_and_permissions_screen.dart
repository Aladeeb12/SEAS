import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../auth/domain/entities/rbac_permissions.dart';
import '../../../auth/domain/entities/user_account_entity.dart';

/// Admin-Only RBAC User Management & Granular Permissions Control Screen.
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
    required List<StudentEntity> learners,
  }) async {
    final nameCtrl = TextEditingController(text: existing?.fullName ?? '');
    final loginCtrl = TextEditingController(text: existing?.emailOrUsername ?? '');
    final pinCtrl = TextEditingController();
    var role = existing?.role ?? AppRole.teacher;
    var perms = existing?.permissions ?? UserPermissions.defaultsForRole(role);
    String? linkedStudentId = existing?.linkedStudentId;
    var isActive = existing?.isActive ?? true;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? 'إضافة مستخدم وتحديد صلاحياته' : 'تعديل المستخدم والصلاحيات'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: 'الاسم الكامل'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: loginCtrl,
                    decoration: const InputDecoration(
                      labelText: 'اسم المستخدم أو البريد الإلكتروني',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: pinCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: existing == null
                          ? 'رمز الدخول / كلمة المرور المحلية'
                          : 'رمز دخول جديد (اتركه فارغاً للإبقاء على الحالي)',
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<AppRole>(
                    value: role,
                    decoration: const InputDecoration(labelText: 'الدور الوظيفي'),
                    items: [
                      for (final r in AppRole.values)
                        DropdownMenuItem<AppRole>(value: r, child: Text(r.labelAr)),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      setDialogState(() {
                        role = v;
                        perms = UserPermissions.defaultsForRole(v);
                      });
                    },
                  ),
                  if (role.isReadOnlyPortal) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      value: learners.any((l) => l.id == linkedStudentId) ? linkedStudentId : null,
                      decoration: const InputDecoration(
                        labelText: 'ربط الحساب بالمتعلّم (لمشاهدة درجاته فقط)',
                      ),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('بدون ربط محدد')),
                        for (final l in learners)
                          DropdownMenuItem<String?>(
                            value: l.id,
                            child: Text('${l.fullName} (${l.academicNumber})'),
                          ),
                      ],
                      onChanged: (v) => setDialogState(() => linkedStudentId = v),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE0F2FE),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'صلاحية ثابتة وآمنة: حساب المتعلّم / ولي الأمر يقتصر على مشاهدة نتائج الاختبارات فقط (Read-Only) ولا يمكن منحه صلاحيات تعديل أو تصحيح.',
                        style: TextStyle(fontSize: 12, color: SeasTheme.navyPrimary),
                      ),
                    ),
                  ] else ...[
                    const Divider(height: 22),
                    const Text(
                      'تخصيص الصلاحيات الدقيقة لهذا المستخدم:',
                      style: TextStyle(fontWeight: FontWeight.bold, color: SeasTheme.navyPrimary),
                    ),
                    const SizedBox(height: 6),
                    SwitchListTile(
                      dense: true,
                      title: const Text('إدارة سجل المتعلّمين واستيراد CSV'),
                      value: perms.manageLearners,
                      onChanged: (v) => setDialogState(() => perms = perms.copyWith(manageLearners: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: const Text('بنك الأسئلة (رفع الأسئلة يدوياً وآلياً)'),
                      value: perms.manageQuestionBank,
                      onChanged: (v) =>
                          setDialogState(() => perms = perms.copyWith(manageQuestionBank: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: const Text('إنشاء الاختبارات وطباعة أوراق A4'),
                      value: perms.manageExams,
                      onChanged: (v) => setDialogState(() => perms = perms.copyWith(manageExams: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: const Text('التصحيح البصري OMR (كاميرا / سكانر)'),
                      value: perms.gradeSheets,
                      onChanged: (v) => setDialogState(() => perms = perms.copyWith(gradeSheets: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: const Text('اعتماد وتعديل الدرجات والحالات الشاذة يدوياً'),
                      value: perms.manualOverride,
                      onChanged: (v) => setDialogState(() => perms = perms.copyWith(manualOverride: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: const Text('عرض التقارير والتحليل الإحصائي'),
                      value: perms.viewReports,
                      onChanged: (v) => setDialogState(() => perms = perms.copyWith(viewReports: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: const Text('تصدير كشوف الدرجات (Excel / PDF)'),
                      value: perms.exportReports,
                      onChanged: (v) => setDialogState(() => perms = perms.copyWith(exportReports: v)),
                    ),
                    SwitchListTile(
                      dense: true,
                      title: const Text('إدارة هوية المؤسسة والمستخدمين (صلاحية إدارية عليا)'),
                      value: perms.manageInstitution,
                      onChanged: (v) =>
                          setDialogState(() => perms = perms.copyWith(manageInstitution: v)),
                    ),
                  ],
                  const Divider(),
                  SwitchListTile(
                    dense: true,
                    title: const Text('الحساب نشط ويسمح بتسجيل الدخول'),
                    value: isActive,
                    onChanged: (v) => setDialogState(() => isActive = v),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () async {
                if (nameCtrl.text.trim().isEmpty || loginCtrl.text.trim().isEmpty) return;
                await ref.read(userManagementRepositoryProvider).upsertUser(
                      id: existing?.id,
                      institutionId: widget.institutionId,
                      fullName: nameCtrl.text.trim(),
                      emailOrUsername: loginCtrl.text.trim(),
                      role: role,
                      permissions: perms,
                      linkedStudentId: linkedStudentId,
                      newLocalPin: pinCtrl.text.trim().isEmpty ? null : pinCtrl.text.trim(),
                      isActive: isActive,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop(true);
              },
              child: const Text('حفظ المستخدم والصلاحيات'),
            ),
          ],
        ),
      ),
    );

    nameCtrl.dispose();
    loginCtrl.dispose();
    pinCtrl.dispose();

    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حفظ بيانات المستخدم وصلاحياته بنجاح ✓')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final userRepo = ref.watch(userManagementRepositoryProvider);
    final studentRepo = ref.watch(studentRepositoryProvider);

    return StreamBuilder<List<StudentEntity>>(
      stream: studentRepo.watchStudents(widget.institutionId),
      builder: (context, learnersSnap) {
        final learners = learnersSnap.data ?? const <StudentEntity>[];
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
                            'إدارة المستخدمين والصلاحيات (${users.length})',
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: SeasTheme.navyPrimary,
                            ),
                          ),
                          const Text(
                            'تحكّم كامل لمدير النظام في إنشاء حسابات الكادر التعليمي وتخصيص صلاحيات كل مستخدم بدقة.',
                            style: TextStyle(fontSize: 12, color: Colors.black54),
                          ),
                        ],
                      ),
                      FilledButton.icon(
                        onPressed: () => unawaited(_openUserDialog(learners: learners)),
                        icon: const Icon(Icons.person_add_alt_1),
                        label: const Text('إضافة مستخدم جديد'),
                        style: FilledButton.styleFrom(backgroundColor: SeasTheme.navyPrimary),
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
                        final permLabels = _activePermissionBadges(u);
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
                                          ? (u.role == AppRole.admin
                                              ? SeasTheme.navyPrimary
                                              : SeasTheme.tealSecondary)
                                          : Colors.grey,
                                      foregroundColor: Colors.white,
                                      child: Icon(
                                        u.role == AppRole.admin
                                            ? Icons.admin_panel_settings
                                            : (u.role.isReadOnlyPortal
                                                ? Icons.visibility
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
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 15,
                                            ),
                                          ),
                                          Text(
                                            '${u.emailOrUsername} • ${u.role.labelAr}'
                                            '${u.isActive ? '' : ' • (موقوف)'}',
                                            style: const TextStyle(fontSize: 12, color: Colors.black54),
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'تعديل الصلاحيات',
                                      icon: const Icon(Icons.tune),
                                      onPressed: () => unawaited(
                                        _openUserDialog(existing: u, learners: learners),
                                      ),
                                    ),
                                    if (u.id != widget.currentUserId)
                                      Switch(
                                        value: u.isActive,
                                        onChanged: (v) => unawaited(
                                          userRepo.setUserActive(userId: u.id, isActive: v),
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

  List<String> _activePermissionBadges(UserAccountEntity u) {
    if (u.role.isReadOnlyPortal) {
      return const ['عرض الدرجات والنتائج فقط (Read-Only)'];
    }
    final p = u.permissions;
    final list = <String>[
      if (p.manageLearners) 'إدارة المتعلّمين',
      if (p.manageQuestionBank) 'بنك الأسئلة',
      if (p.manageExams) 'الاختبارات والطباعة',
      if (p.gradeSheets) 'التصحيح OMR',
      if (p.manualOverride) 'تعديل الدرجات',
      if (p.viewReports) 'التقارير',
      if (p.exportReports) 'تصدير Excel/PDF',
      if (p.manageInstitution) 'إدارة المؤسسة والصلاحيات',
    ];
    return list.isEmpty ? const ['بدون صلاحيات مفعّلة'] : list;
  }
}
