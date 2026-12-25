import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../auth/domain/entities/user_account_entity.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';
import '../../data/importers/teacher_excel_importer.dart';
import '../../domain/entities/institutional_entities.dart';
import 'teacher_360_screen.dart';

/// Stage 3 Unified **Teacher Profiles & Multi-Class Assignments** Screen.
///
/// Solves the core enterprise decoupling requirements:
/// - Tab 1: Add & manage `TeacherProfiles` directly WITHOUT requiring a login account first,
///   link existing staff accounts without duplication, and open full **Teacher 360°** views.
/// - Tab 2: Manage multi-subject / multi-class / multi-section assignments (`active` / `paused` / `ended`)
///   strictly from active `TeacherProfiles` (never exposing owners/admins/accountants as teachers!).
class TeachersAndAssignmentsScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String currentUserId;

  const TeachersAndAssignmentsScreen({
    super.key,
    required this.institutionId,
    this.currentUserId = '',
  });

  @override
  ConsumerState<TeachersAndAssignmentsScreen> createState() => _TeachersAndAssignmentsScreenState();
}

class _TeachersAndAssignmentsScreenState extends ConsumerState<TeachersAndAssignmentsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  bool _importingTeachers = false;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openCreateOrEditTeacherDialog({TeacherProfileEntity? existing}) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final nameCtrl = TextEditingController(text: existing?.fullName ?? '');
    final empCtrl = TextEditingController(text: existing?.employeeCode ?? '');
    final specCtrl = TextEditingController(text: existing?.specialization ?? '');
    final phoneCtrl = TextEditingController(text: existing?.phone ?? '');
    final emailCtrl = TextEditingController(text: existing?.email ?? '');
    var status = existing?.employmentStatus ?? 'active';
    String? err;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(
            existing == null
                ? s.t('إضافة معلم جديد (لا يتطلب حساب دخول مسبقاً)', 'Add New Teacher (No Login Required)')
                : s.t('تعديل ملف المعلم', 'Edit Teacher Profile'),
          ),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(labelText: s.t('الاسم الكامل للمعلم *', 'Teacher Full Name *')),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: empCtrl,
                    decoration: InputDecoration(labelText: s.t('الرقم الوظيفي', 'Employee Number')),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: specCtrl,
                    decoration: InputDecoration(labelText: s.t('التخصص الدراسي', 'Specialization')),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: phoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: InputDecoration(labelText: s.t('رقم الهاتف', 'Phone Number')),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(labelText: s.t('البريد الإلكتروني (اختياري)', 'Email (optional)')),
                  ),
                  if (existing != null) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      value: status,
                      decoration: InputDecoration(labelText: s.t('الحالة الوظيفية', 'Employment Status')),
                      items: [
                        DropdownMenuItem<String>(value: 'active', child: Text(s.t('نشط', 'Active'))),
                        DropdownMenuItem<String>(value: 'on_leave', child: Text(s.t('في إجازة', 'On Leave'))),
                        DropdownMenuItem<String>(value: 'inactive', child: Text(s.t('غير نشط', 'Inactive'))),
                      ],
                      onChanged: (v) {
                        if (v != null) setDlg(() => status = v);
                      },
                    ),
                  ],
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
                if (nameCtrl.text.trim().length < 2) {
                  setDlg(() => err = s.t('يرجى إدخال الاسم الكامل للمعلم.', 'Enter teacher full name.'));
                  return;
                }
                try {
                  final repo = ref.read(stage2IntegrationRepositoryProvider);
                  if (existing == null) {
                    await repo.createTeacherProfile(
                      institutionId: widget.institutionId,
                      fullName: nameCtrl.text.trim(),
                      employeeCode: empCtrl.text.trim().isEmpty ? null : empCtrl.text.trim(),
                      specialization: specCtrl.text.trim().isEmpty ? null : specCtrl.text.trim(),
                      phone: phoneCtrl.text.trim().isEmpty ? null : phoneCtrl.text.trim(),
                      email: emailCtrl.text.trim().isEmpty ? null : emailCtrl.text.trim(),
                    );
                  } else {
                    await repo.updateTeacherProfile(
                      institutionId: widget.institutionId,
                      teacherProfileId: existing.id,
                      fullName: nameCtrl.text.trim(),
                      employeeCode: empCtrl.text.trim().isEmpty ? null : empCtrl.text.trim(),
                      specialization: specCtrl.text.trim().isEmpty ? null : specCtrl.text.trim(),
                      phone: phoneCtrl.text.trim().isEmpty ? null : phoneCtrl.text.trim(),
                      email: emailCtrl.text.trim().isEmpty ? null : emailCtrl.text.trim(),
                      employmentStatus: status,
                    );
                  }
                  if (ctx.mounted) Navigator.of(ctx).pop();
                  messenger.showSnackBar(
                    SnackBar(content: Text(s.t('تم حفظ ملف المعلم بنجاح ✓', 'Teacher profile saved ✓'))),
                  );
                } catch (_) {
                  setDlg(() => err = s.t('تعذر حفظ بيانات المعلم. تحقق من الحقول وصلاحياتك ثم حاول مجدداً.', 'Could not save the teacher. Check the fields and your permissions, then try again.'));
                }
              },
              child: Text(s.save),
            ),
          ],
        ),
      ),
    );

    nameCtrl.dispose();
    empCtrl.dispose();
    specCtrl.dispose();
    phoneCtrl.dispose();
    emailCtrl.dispose();
  }

  Future<void> _openLinkTeacherDialog({
    required TeacherProfileEntity teacher,
    required List<UserAccountEntity> availableAccounts,
  }) async {
    if (teacher.hasLinkedAccount || availableAccounts.isEmpty) return;
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    String? selectedUserId = availableAccounts.first.id;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(s.t('ربط ملف المعلم بحساب دخول موجود', 'Link Teacher to Existing Login')),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(s.t(
                  'اختر حساباً نشطاً بدور «معلم» من المؤسسة نفسها. لن يتم إنشاء حساب جديد.',
                  'Choose an active teacher account from this institution. No new account will be created.',
                )),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  value: selectedUserId,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: s.t('حساب المعلم', 'Teacher Login Account')),
                  items: [
                    for (final account in availableAccounts)
                      DropdownMenuItem<String>(
                        value: account.id,
                        child: Text(
                          '${account.fullName} — ${account.emailOrUsername}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) => setDialogState(() => selectedUserId = value),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(s.cancel),
            ),
            FilledButton.icon(
              onPressed: selectedUserId == null
                  ? null
                  : () async {
                      try {
                        await ref.read(stage2IntegrationRepositoryProvider).linkTeacherProfileToUser(
                              institutionId: widget.institutionId,
                              teacherProfileId: teacher.id,
                              userId: selectedUserId!,
                            );
                        if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                        messenger.showSnackBar(
                          SnackBar(content: Text(s.t(
                            'تم ربط ملف المعلم بالحساب الموجود بنجاح.',
                            'Teacher profile linked to the existing account.',
                          ))),
                        );
                      } catch (error) {
                        messenger.showSnackBar(
                          SnackBar(content: Text(
                            s.t('تعذر ربط الحساب: ', 'Could not link account: ') + error.toString(),
                          )),
                        );
                      }
                    },
              icon: const Icon(Icons.link),
              label: Text(s.t('ربط الحساب', 'Link Account')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _downloadTeacherExcelTemplate() async {
    final s = SeasStrings.of(context);
    try {
      final bytes = TeacherExcelImporter.buildTemplate();
      await FilePicker.platform.saveFile(
        dialogTitle: s.t('حفظ نموذج استيراد المعلمين', 'Save Teacher Import Template'),
        fileName: 'seas_teachers_template.xlsx',
        bytes: bytes,
        allowedExtensions: const ['xlsx'],
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذر إنشاء النموذج: $error')));
      }
    }
  }

  Future<void> _importTeachersExcel() async {
    final s = SeasStrings.of(context);
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;
    setState(() => _importingTeachers = true);
    try {
      final file = picked.files.single;
      Uint8List? bytes = file.bytes;
      if (bytes == null && file.path != null) bytes = await File(file.path!).readAsBytes();
      if (bytes == null || bytes.isEmpty) throw const FormatException('ملف Excel فارغ أو لا يمكن قراءته.');

      final parsed = await TeacherExcelImporter.parse(bytes);
      if (parsed.isEmpty) throw const FormatException('لم نعثر على ملفات معلمين في ورقة Excel.');
      final existing = await ref.read(stage2IntegrationRepositoryProvider).listTeacherProfiles(widget.institutionId);
      final existingCodes = existing.map((t) => (t.employeeCode ?? '').trim().toLowerCase()).where((v) => v.isNotEmpty).toSet();
      final existingEmails = existing.map((t) => (t.email ?? '').trim().toLowerCase()).where((v) => v.isNotEmpty).toSet();
      final existingPhones = existing.map((t) => (t.phone ?? '').replaceAll(RegExp(r'\s+'), '').trim().toLowerCase()).where((v) => v.isNotEmpty).toSet();
      final seenCodes = <String>{};
      final seenEmails = <String>{};
      final seenPhones = <String>{};
      final preview = <({TeacherProfileImportDraft draft, String? error})>[];
      final valid = <TeacherProfileImportDraft>[];
      for (final draft in parsed) {
        String? error = draft.validationError;
        final code = (draft.employeeCode ?? '').trim().toLowerCase();
        final email = (draft.email ?? '').trim().toLowerCase();
        final phone = (draft.phone ?? '').replaceAll(RegExp(r'\s+'), '').trim().toLowerCase();
        if (error == null && code.isNotEmpty && (existingCodes.contains(code) || !seenCodes.add(code))) {
          error = 'الرقم الوظيفي مكرر';
        }
        if (error == null && email.isNotEmpty && (existingEmails.contains(email) || !seenEmails.add(email))) {
          error = 'البريد الإلكتروني مكرر';
        }
        if (error == null && phone.isNotEmpty && (existingPhones.contains(phone) || !seenPhones.add(phone))) {
          error = 'رقم الهاتف مكرر';
        }
        if (error == null) valid.add(draft);
        preview.add((draft: draft, error: error));
      }

      if (!mounted) return;
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(s.t('معاينة استيراد المعلمين', 'Teacher Import Preview')),
          content: SizedBox(
            width: 620,
            height: 410,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(s.t(
                  'الصفوف: ${preview.length} • صالح: ${valid.length} • متجاوز: ${preview.length - valid.length}',
                  'Rows: ${preview.length} • Valid: ${valid.length} • Skipped: ${preview.length - valid.length}',
                )),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView.builder(
                    itemCount: preview.length,
                    itemBuilder: (context, index) {
                      final item = preview[index];
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          item.error == null ? Icons.check_circle_outline : Icons.error_outline,
                          color: item.error == null ? SeasTheme.successGreen : SeasTheme.warningAmber,
                        ),
                        title: Text(item.draft.fullName, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(item.error ?? '${item.draft.employeeCode ?? "—"} • ${item.draft.specialization ?? "عام"}'),
                        trailing: Text('#${item.draft.sourceRow}'),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),
                Text(s.t(
                  'لن تُنشأ حسابات دخول للمعلمين أثناء الاستيراد. ستُنشأ ملفاتهم فقط.',
                  'Import creates teacher profiles only; no login accounts are created.',
                )),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(s.cancel)),
            FilledButton(
              onPressed: valid.isEmpty ? null : () => Navigator.of(ctx).pop(true),
              child: Text(s.t('استيراد ${valid.length} معلم', 'Import ${valid.length} Teachers')),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;

      final saved = await ref.read(stage2IntegrationRepositoryProvider).createTeacherProfilesBatch(
        institutionId: widget.institutionId,
        drafts: valid,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.t(
            'تم حفظ ${saved.length} ملف معلم في معاملة واحدة ✓',
            'Saved ${saved.length} teacher profiles atomically ✓',
          ))),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.t('تعذر استيراد المعلمين: $error', 'Teacher import failed: $error'))),
        );
      }
    } finally {
      if (mounted) setState(() => _importingTeachers = false);
    }
  }

  Future<void> _openAssignDialog({
    required List<TeacherProfileEntity> teachers,
    required List<SubjectEntity> subjects,
    required List<AcademicUnitEntity> classes,
    required List<AcademicYearEntity> years,
  }) async {
    final s = SeasStrings.of(context);
    final activeTeachers = teachers.where((t) => t.isActive).toList();
    if (activeTeachers.isEmpty || subjects.isEmpty || classes.isEmpty || years.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t(
            'يرجى إضافة معلم نشط ومادة وفصل وعام دراسي واحد على الأقل قبل التعيين.',
            'Add at least one active teacher profile, subject, class, and academic year first.',
          )),
        ),
      );
      return;
    }

    var selectedProfile = activeTeachers.first;
    var subjectId = subjects.first.id;
    var unitId = classes.first.id;
    var yearId = years.first.id;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.t('تكليف معلم لمادة وفصل/شعبة', 'Assign Teacher to Subject & Class/Section')),
          content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: selectedProfile.id,
                  decoration: InputDecoration(labelText: s.t('المعلم (من ملفات المعلمين النشطين فقط)', 'Active Teacher Profile')),
                  items: [
                    for (final t in activeTeachers)
                      DropdownMenuItem<String>(
                        value: t.id,
                        child: Text(
                          '${t.fullName}${t.specialization != null ? " — ${t.specialization}" : ""}',
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      setDialogState(() {
                        selectedProfile = activeTeachers.firstWhere((e) => e.id == v);
                      });
                    }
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
                  decoration: InputDecoration(labelText: s.t('المستوى / الصف / الشعبة', 'Level / Class / Section')),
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
                final resolvedTeacherKey = selectedProfile.userId ?? selectedProfile.id;
                await ref.read(institutionalRepositoryProvider).upsertTeacherAssignment(
                      institutionId: widget.institutionId,
                      teacherId: resolvedTeacherKey,
                      subjectId: subjectId,
                      academicUnitId: unitId,
                      academicYearId: yearId,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: Text(s.t('حفظ التكليف', 'Save Assignment')),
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
    final userRepo = ref.watch(userManagementRepositoryProvider);

    return StreamBuilder<List<TeacherProfileEntity>>(
      stream: s2Repo.watchTeacherProfiles(widget.institutionId),
      builder: (context, profSnap) {
        final profiles = profSnap.data ?? const <TeacherProfileEntity>[];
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
                        return StreamBuilder<List<UserAccountEntity>>(
                          stream: userRepo.watchTeachers(widget.institutionId),
                          builder: (context, legacyUserSnap) {
                            final legacyTeachers = legacyUserSnap.data ?? const <UserAccountEntity>[];
                            final profileById = <String, TeacherProfileEntity>{
                              for (final p in profiles) p.id: p,
                              for (final p in profiles)
                                if (p.userId != null) p.userId!: p,
                            };
                            final linkedTeacherUserIds = profiles
                                 .map((p) => p.userId)
                                 .whereType<String>()
                                 .toSet();
                             final linkableTeacherAccounts = legacyTeachers
                                 .where((account) =>
                                     account.isActive && !linkedTeacherUserIds.contains(account.id))
                                 .toList(growable: false);
                             final legacyMap = <String, UserAccountEntity>{
                              for (final t in legacyTeachers) t.id: t,
                            };
                            final subjectMap = <String, SubjectEntity>{for (final sb in subjects) sb.id: sb};
                            final unitMap = <String, AcademicUnitEntity>{for (final u in units) u.id: u};
                            final yearMap = <String, AcademicYearEntity>{for (final y in years) y.id: y};

                            final filteredProfiles = profiles.where((p) {
                              if (_query.isEmpty) return true;
                              final q = _query.toLowerCase();
                              return p.fullName.toLowerCase().contains(q) ||
                                  (p.employeeCode ?? '').toLowerCase().contains(q) ||
                                  (p.specialization ?? '').toLowerCase().contains(q) ||
                                  (p.phone ?? '').toLowerCase().contains(q);
                            }).toList();

                            return Column(
                              children: [
                                TabBar(
                                  controller: _tabCtrl,
                                  tabs: [
                                    Tab(
                                      icon: const Icon(Icons.school_outlined),
                                      text: s.t('ملفات المعلمين (${profiles.length})', 'Teacher Profiles (${profiles.length})'),
                                    ),
                                    Tab(
                                      icon: const Icon(Icons.assignment_ind_outlined),
                                      text: s.t('التكليفات الدراسية (${assignments.length})', 'Assignments (${assignments.length})'),
                                    ),
                                  ],
                                ),
                                Expanded(
                                  child: TabBarView(
                                    controller: _tabCtrl,
                                    children: [
                                      // Tab 1: Teacher Profiles (Decoupled from Auth Accounts!)
                                      ListView(
                                        padding: const EdgeInsets.all(16),
                                        children: [
                                          Wrap(
                                            spacing: 10,
                                            runSpacing: 8,
                                            alignment: WrapAlignment.spaceBetween,
                                            crossAxisAlignment: WrapCrossAlignment.center,
                                            children: [
                                              SizedBox(
                                                width: 320,
                                                child: TextField(
                                                  controller: _searchCtrl,
                                                  decoration: InputDecoration(
                                                    prefixIcon: const Icon(Icons.search),
                                                    hintText: s.t('ابحث باسم المعلم أو التخصص أو الرقم الوظيفي...', 'Search teachers...'),
                                                    isDense: true,
                                                  ),
                                                  onChanged: (v) => setState(() => _query = v.trim()),
                                                ),
                                              ),
                                              FilledButton.icon(
                                                onPressed: () => unawaited(_openCreateOrEditTeacherDialog()),
                                                icon: const Icon(Icons.person_add_alt_1),
                                                label: Text(s.t('إضافة معلم جديد', 'Add Teacher')),
                                              ),
                                              OutlinedButton.icon(
                                                onPressed: () => unawaited(_downloadTeacherExcelTemplate()),
                                                icon: const Icon(Icons.table_view_outlined),
                                                label: Text(s.t('نموذج Excel', 'Excel Template')),
                                              ),
                                              OutlinedButton.icon(
                                                onPressed: _importingTeachers ? null : () => unawaited(_importTeachersExcel()),
                                                icon: const Icon(Icons.upload_file_outlined),
                                                label: Text(_importingTeachers ? '...' : s.t('استيراد Excel', 'Import Excel')),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 14),
                                          if (filteredProfiles.isEmpty)
                                            Card(
                                              child: Padding(
                                                padding: const EdgeInsets.all(24),
                                                child: Center(
                                                  child: Text(s.t(
                                                    'لا توجد ملفات معلمين بعد. يمكنك إضافة معلم مباشرة هنا دون الحاجة لإنشاء حساب دخول أولاً.',
                                                    'No teacher profiles yet. Add a teacher directly here without creating a login account first.',
                                                  )),
                                                ),
                                              ),
                                            )
                                          else
                                            for (final p in filteredProfiles)
                                              Card(
                                                margin: const EdgeInsets.only(bottom: 8),
                                                child: ListTile(
                                                  onTap: () => Navigator.of(context).push(
                                                    MaterialPageRoute<void>(
                                                      builder: (_) => Teacher360Screen(
                                                        institutionId: widget.institutionId,
                                                        currentUserId: widget.currentUserId,
                                                        teacher: p,
                                                        canManage: true,
                                                      ),
                                                    ),
                                                  ),
                                                  leading: CircleAvatar(
                                                    backgroundColor: p.isActive
                                                        ? tokens.tealAccent.withAlpha(35)
                                                        : tokens.danger.withAlpha(35),
                                                    foregroundColor: tokens.primaryNavy,
                                                    child: const Icon(Icons.person_outline),
                                                  ),
                                                  title: Text(p.fullName, style: const TextStyle(fontWeight: FontWeight.bold)),
                                                  subtitle: Text(
                                                    '${p.specialization ?? s.t("عام", "General")}'
                                                    ' • ${p.employeeCode ?? "—"}'
                                                    ' • ${p.hasLinkedAccount ? s.t("حساب مرتبط ✓", "Account Linked ✓") : s.t("بدون حساب دخول", "No Login")}',
                                                  ),
                                                  trailing: Wrap(
                                                    spacing: 4,
                                                    children: [
                                                       if (!p.hasLinkedAccount)
                                                         IconButton(
                                                           tooltip: s.t('ربط بحساب دخول موجود', 'Link existing login'),
                                                           icon: const Icon(Icons.link),
                                                           onPressed: linkableTeacherAccounts.isEmpty
                                                               ? null
                                                               : () => unawaited(_openLinkTeacherDialog(
                                                                     teacher: p,
                                                                     availableAccounts: linkableTeacherAccounts,
                                                                   )),
                                                         ),
                                                      IconButton(
                                                        tooltip: s.t('تعديل', 'Edit'),
                                                        icon: const Icon(Icons.edit_outlined),
                                                        onPressed: () => unawaited(_openCreateOrEditTeacherDialog(existing: p)),
                                                      ),
                                                      IconButton(
                                                        tooltip: s.t('ملف المعلم 360', 'Teacher 360'),
                                                        icon: const Icon(Icons.open_in_new),
                                                        onPressed: () => Navigator.of(context).push(
                                                          MaterialPageRoute<void>(
                                                            builder: (_) => Teacher360Screen(
                                                              institutionId: widget.institutionId,
                                                              currentUserId: widget.currentUserId,
                                                              teacher: p,
                                                              canManage: true,
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                        ],
                                      ),

                                      // Tab 2: Multi-Subject / Multi-Class Assignments
                                      ListView(
                                        padding: const EdgeInsets.all(16),
                                        children: [
                                          Align(
                                            alignment: AlignmentDirectional.centerEnd,
                                            child: FilledButton.icon(
                                              onPressed: () => unawaited(
                                                _openAssignDialog(
                                                  teachers: profiles,
                                                  subjects: subjects,
                                                  classes: units,
                                                  years: years,
                                                ),
                                              ),
                                              icon: const Icon(Icons.assignment_ind_outlined),
                                              label: Text(s.t('إضافة تكليف تدريسي', 'Add Teaching Assignment')),
                                            ),
                                          ),
                                          const SizedBox(height: 12),
                                          if (assignments.isEmpty)
                                            Card(
                                              child: Padding(
                                                padding: const EdgeInsets.all(24),
                                                child: Center(
                                                  child: Text(s.t(
                                                    'لا توجد تكليفات تدريسية بعد. أضف المعلمين ثم اربطهم بالمواد والصفوف والشعب.',
                                                    'No teaching assignments yet.',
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
                                                    backgroundColor: a.isActive
                                                        ? tokens.tealAccent.withAlpha(35)
                                                        : tokens.goldAccent.withAlpha(45),
                                                    foregroundColor: tokens.primaryNavy,
                                                    child: Icon(a.isActive ? Icons.check_circle_outline : Icons.pause_circle_outline),
                                                  ),
                                                  title: Text(
                                                    profileById[a.teacherId]?.fullName ??
                                                        legacyMap[a.teacherId]?.fullName ??
                                                        a.teacherId,
                                                    style: const TextStyle(fontWeight: FontWeight.bold),
                                                  ),
                                                  subtitle: Text(
                                                    '${subjectMap[a.subjectId]?.name ?? a.subjectId}'
                                                    ' • ${unitMap[a.academicUnitId]?.name ?? a.academicUnitId}'
                                                    ' • ${yearMap[a.academicYearId]?.name ?? a.academicYearId}'
                                                    ' • ${a.isActive ? s.t("نشط", "Active") : s.t("موقوف مؤقتاً", "Paused")}',
                                                  ),
                                                  trailing: Wrap(
                                                    spacing: 4,
                                                    children: [
                                                      IconButton(
                                                        tooltip: a.isActive
                                                            ? s.t('إيقاف مؤقت', 'Pause')
                                                            : s.t('إعادة تفعيل', 'Resume'),
                                                        icon: Icon(a.isActive ? Icons.pause : Icons.play_arrow),
                                                        onPressed: () => unawaited(
                                                          s2Repo.setTeacherAssignmentActiveState(
                                                            institutionId: widget.institutionId,
                                                            assignmentId: a.id,
                                                            isActive: !a.isActive,
                                                            actorUserId: widget.currentUserId,
                                                          ),
                                                        ),
                                                      ),
                                                      IconButton(
                                                        tooltip: s.t('إنهاء التكليف', 'End Assignment'),
                                                        icon: Icon(Icons.delete_outline, color: tokens.danger),
                                                        onPressed: () => unawaited(
                                                          instRepo.removeTeacherAssignment(a.id),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                        ],
                                      ),
                                    ],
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
      },
    );
  }
}
