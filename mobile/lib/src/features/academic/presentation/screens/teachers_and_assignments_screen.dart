import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/user_friendly_errors.dart';
import '../../../../core/widgets/seas_modern_ui.dart';
import '../../../../database/repository_providers.dart';
import '../../../auth/domain/entities/user_account_entity.dart';
import '../../../reports/data/exporters/offline_xlsx_gradebook_exporter.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';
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
  String _assignTeacherFilter = 'ALL';
  String _assignSubjectFilter = 'ALL';
  bool _importing = false;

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

  Future<void> _openCreateOrEditTeacherDialog({
    TeacherProfileEntity? existing,
    required List<SubjectEntity> subjects,
    required List<AcademicUnitEntity> allUnits,
    required List<AcademicUnitEntity> assignableUnits,
    required List<AcademicYearEntity> years,
  }) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final nameCtrl = TextEditingController(text: existing?.fullName ?? '');
    final empCtrl = TextEditingController(text: existing?.employeeCode ?? '');
    final customSpecCtrl = TextEditingController();
    final phoneCtrl = TextEditingController(text: existing?.phone ?? '');
    final emailCtrl = TextEditingController(text: existing?.email ?? '');
    final pinCtrl = TextEditingController();
    var status = existing?.employmentStatus ?? 'active';
    var autoCreateAccount = existing == null;
    ProvisionedTeacherResult? provisioned;
    String? err;

    // Deduplicated school subject names + Homeroom ("مربي فصل") & Multi-Subject support!
    final uniqueSubjectNames = <String>{for (final sb in subjects) sb.name.trim()}
        .where((n) => n.isNotEmpty)
        .toList();
    final selectedSpecNames = <String>{};
    var isHomeroomTeacher = false;
    if (existing?.specialization != null && existing!.specialization!.trim().isNotEmpty) {
      final raw = existing.specialization!.trim();
      if (raw.contains('مربي')) {
        isHomeroomTeacher = true;
      }
      for (final part in raw.split(RegExp(r'[،,/|]+'))) {
        final clean = part.trim();
        if (uniqueSubjectNames.contains(clean)) {
          selectedSpecNames.add(clean);
        } else if (clean.isNotEmpty && !clean.contains('مربي')) {
          customSpecCtrl.text = clean;
        }
      }
    } else if (uniqueSubjectNames.isNotEmpty) {
      selectedSpecNames.add(uniqueSubjectNames.first);
    }

    final selectedQuickUnitIds = <String>{};
    final activeYear = years.isEmpty
        ? null
        : years.firstWhere((y) => y.isCurrent, orElse: () => years.first);

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(
            existing == null
                ? s.t('إضافة معلم / مربي فصل وتفعيل حسابه تلقائياً', 'Add Teacher / Homeroom Teacher')
                : s.t('تعديل ملف المعلم وتخصصاته', 'Edit Teacher Profile'),
          ),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(labelText: s.t('الاسم الكامل للمعلم / المعلمة *', 'Teacher Full Name *')),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: empCtrl,
                    decoration: InputDecoration(labelText: s.t('الرقم الوظيفي (اختياري)', 'Employee Number')),
                  ),
                  const SizedBox(height: 10),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    secondary: const Icon(Icons.auto_awesome_outlined, color: SeasTheme.tealSecondary),
                    title: Text(
                      s.t('مربي / مربية فصل (يدرّس جميع مواد الصف — مثل الصفوف 1 و2 و3)',
                          'Homeroom Teacher (Teaches ALL subjects of assigned grade)'),
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      s.t('يكلف تلقائياً بجميع مواد الصفوف المختارة دفعة واحدة دون اختيار كل مادة منفردة.',
                          'Automatically assigns all subjects of selected grade(s) at once.'),
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    value: isHomeroomTeacher,
                    onChanged: (v) => setDlg(() => isHomeroomTeacher = v),
                  ),
                  if (!isHomeroomTeacher && uniqueSubjectNames.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      s.t('المواد والتخصصات (يمكنك اختيار مادة واحدة أو عدة مواد معاً):',
                          'Subjects / Specializations (select one or multiple):'),
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final subName in uniqueSubjectNames)
                          FilterChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(subName, style: const TextStyle(fontSize: 12)),
                            selected: selectedSpecNames.contains(subName),
                            onSelected: (checked) => setDlg(() {
                              if (checked) {
                                selectedSpecNames.add(subName);
                              } else {
                                selectedSpecNames.remove(subName);
                              }
                            }),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextField(
                    controller: customSpecCtrl,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: s.t('تخصص إضافي يدوي (اختياري)', 'Additional Custom Specialization (optional)'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: phoneCtrl,
                          keyboardType: TextInputType.phone,
                          decoration: InputDecoration(labelText: s.t('رقم الهاتف', 'Phone')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: emailCtrl,
                          keyboardType: TextInputType.emailAddress,
                          decoration: InputDecoration(labelText: s.t('البريد الإلكتروني', 'Email')),
                        ),
                      ),
                    ],
                  ),
                  if (existing == null &&
                      (isHomeroomTeacher || selectedSpecNames.isNotEmpty) &&
                      assignableUnits.isNotEmpty &&
                      activeYear != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      isHomeroomTeacher
                          ? s.t('اختر الصفوف/الشعب لتكليفه كمربي بجميع موادها فوراً (مثل الأول، الثاني، الثالث):',
                              'Select Grades/Sections to assign ALL their subjects as Homeroom Teacher:')
                          : s.t('تكليف فوري بالصفوف والشعب للمواد المحددة (اختياري):',
                              'Quick Assign Classes/Sections for selected subjects (optional):'),
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (final u in assignableUnits.take(24))
                          FilterChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(u.name, style: const TextStyle(fontSize: 11.5)),
                            selected: selectedQuickUnitIds.contains(u.id),
                            onSelected: (checked) => setDlg(() {
                              if (checked) {
                                selectedQuickUnitIds.add(u.id);
                              } else {
                                selectedQuickUnitIds.remove(u.id);
                              }
                            }),
                          ),
                      ],
                    ),
                  ],
                  if (existing == null) ...[
                    const SizedBox(height: 8),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        s.t('إنشاء وتفعيل حساب دخول للمعلم تلقائياً (دون إعادة إدخال)', 'Auto-create & activate teacher login account'),
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        s.t('يُمنح دور «معلّم» تلقائياً ويرتبط بملفه وجدوله مباشرة.', 'Grants Teacher role and links timetable automatically.'),
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      value: autoCreateAccount,
                      onChanged: (v) => setDlg(() => autoCreateAccount = v),
                    ),
                    if (autoCreateAccount) ...[
                      const SizedBox(height: 6),
                      TextField(
                        controller: pinCtrl,
                        decoration: InputDecoration(
                          labelText: s.t('رمز دخول أولي (اختياري — يُولّد تلقائياً إن تُرك فارغاً)', 'Initial PIN (optional — auto-generated if blank)'),
                        ),
                      ),
                    ],
                  ],
                  if (existing != null) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: status,
                      decoration: InputDecoration(labelText: s.t('الحالة الوظيفية', 'Employment Status')),
                      items: [
                        DropdownMenuItem<String>(value: 'active', child: Text(s.t('نشط', 'Active'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        DropdownMenuItem<String>(value: 'on_leave', child: Text(s.t('في إجازة', 'On Leave'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        DropdownMenuItem<String>(value: 'inactive', child: Text(s.t('غير نشط', 'Inactive'), maxLines: 1, overflow: TextOverflow.ellipsis)),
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
                final specParts = <String>[
                  if (isHomeroomTeacher) 'مربي فصل (جميع مواد الصف)',
                  ...selectedSpecNames,
                  if (customSpecCtrl.text.trim().isNotEmpty) customSpecCtrl.text.trim(),
                ];
                final resolvedSpec = specParts.join('، ');
                try {
                  final repo = ref.read(stage2IntegrationRepositoryProvider);
                  if (existing == null) {
                    provisioned = await repo.createTeacherProfileWithAutoAccount(
                      institutionId: widget.institutionId,
                      fullName: nameCtrl.text.trim(),
                      employeeCode: empCtrl.text.trim().isEmpty ? null : empCtrl.text.trim(),
                      specialization: resolvedSpec.isEmpty ? null : resolvedSpec,
                      phone: phoneCtrl.text.trim().isEmpty ? null : phoneCtrl.text.trim(),
                      email: emailCtrl.text.trim().isEmpty ? null : emailCtrl.text.trim(),
                      autoCreateAccount: autoCreateAccount,
                      initialPin: pinCtrl.text.trim().isEmpty ? null : pinCtrl.text.trim(),
                      actorUserId: widget.currentUserId,
                    );
                    if (selectedQuickUnitIds.isNotEmpty && activeYear != null && provisioned != null) {
                      final teacherKey = provisioned!.profile.userId ?? provisioned!.profile.id;
                      final instRepo = ref.read(institutionalRepositoryProvider);
                      for (final unitId in selectedQuickUnitIds) {
                        final unitSubjects = AcademicUnitSorter.subjectsForUnit(
                          unitId: unitId,
                          allUnits: allUnits,
                          allSubjects: subjects,
                          deduplicateByName: true,
                        );
                        final targetSubjects = isHomeroomTeacher
                            ? (unitSubjects.isNotEmpty ? unitSubjects : subjects)
                            : unitSubjects
                                .where(
                                  (sb) => selectedSpecNames.any(
                                    (sp) =>
                                        AcademicUnitSorter.normalizeArabic(sp) ==
                                        AcademicUnitSorter.normalizeArabic(sb.name),
                                  ),
                                )
                                .toList();
                        final resolvedSubs = targetSubjects.isNotEmpty
                            ? targetSubjects
                            : subjects
                                .where(
                                  (sb) => selectedSpecNames.any(
                                    (sp) =>
                                        AcademicUnitSorter.normalizeArabic(sp) ==
                                        AcademicUnitSorter.normalizeArabic(sb.name),
                                  ),
                                )
                                .toList();
                        for (final sub in resolvedSubs) {
                          await instRepo.upsertTeacherAssignment(
                            institutionId: widget.institutionId,
                            teacherId: teacherKey,
                            subjectId: sub.id,
                            academicUnitId: unitId,
                            academicYearId: activeYear.id,
                          );
                        }
                      }
                    }
                  } else {
                    await repo.updateTeacherProfile(
                      institutionId: widget.institutionId,
                      teacherProfileId: existing.id,
                      fullName: nameCtrl.text.trim(),
                      employeeCode: empCtrl.text.trim().isEmpty ? null : empCtrl.text.trim(),
                      specialization: resolvedSpec.isEmpty ? null : resolvedSpec,
                      phone: phoneCtrl.text.trim().isEmpty ? null : phoneCtrl.text.trim(),
                      email: emailCtrl.text.trim().isEmpty ? null : emailCtrl.text.trim(),
                      employmentStatus: status,
                    );
                  }
                  if (ctx.mounted) Navigator.of(ctx).pop();
                } catch (e) {
                  setDlg(() => err = UserFriendlyErrors.formatFor(e, s));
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
    customSpecCtrl.dispose();
    phoneCtrl.dispose();
    emailCtrl.dispose();
    pinCtrl.dispose();

    if (!mounted) return;
    if (provisioned != null && provisioned!.accountCreated) {
      await _showProvisionedCredentialsDialog(<ProvisionedTeacherResult>[provisioned!]);
    } else if (provisioned != null || existing != null) {
      messenger.showSnackBar(
        SnackBar(content: Text(s.t('تم حفظ ملف المعلم بنجاح ✓', 'Teacher profile saved ✓'))),
      );
    }
  }

  Future<void> _downloadTeacherExcelTemplate() async {
    final s = SeasStrings.of(context);
    try {
      final bytes = OfflineXlsxGradebookExporter.exportTeachersTemplateXlsx();
      final savePath = await FilePicker.platform.saveFile(
        dialogTitle: s.t('حفظ قالب Excel للمعلمين (.xlsx)', 'Save Teachers Excel Template (.xlsx)'),
        fileName: 'SEAS_OMR_Teachers_Template.xlsx',
        bytes: bytes,
      );
      if (savePath != null && !Platform.isAndroid && !Platform.isIOS) {
        final normalized = savePath.toLowerCase().endsWith('.xlsx') ? savePath : '$savePath.xlsx';
        await File(normalized).writeAsBytes(bytes);
      }
      if (mounted && savePath != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.t('تم حفظ قالب Excel للمعلمين بنجاح ✓', 'Teachers Excel template saved ✓'))),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
        );
      }
    }
  }

  Future<void> _importTeachersFromExcelOrCsv() async {
    final s = SeasStrings.of(context);
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx', 'csv', 'txt'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;

    setState(() => _importing = true);
    try {
      final pf = picked.files.single;
      Uint8List? bytes = pf.bytes;
      if (bytes == null && pf.path != null) {
        bytes = await File(pf.path!).readAsBytes();
      }
      if (bytes == null) return;

      final parsed = OfflineXlsxGradebookExporter.parseTeachersFile(bytes);
      if (parsed.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(s.t(
                'لم يتم العثور على صفوف معلمين صالحة في الملف (الأعمدة: الاسم، الرقم الوظيفي، التخصص، الهاتف، البريد).',
                'No valid teacher rows found in file.',
              )),
            ),
          );
        }
        return;
      }

      final res = await ref.read(stage2IntegrationRepositoryProvider).importTeachersBulk(
            institutionId: widget.institutionId,
            rows: <Map<String, String?>>[
              for (final r in parsed)
                <String, String?>{
                  'full_name': r.fullName,
                  'employee_code': r.employeeCode,
                  'specialization': r.specialization,
                  'phone': r.phone,
                  'email': r.email,
                },
            ],
            autoCreateAccounts: true,
            actorUserId: widget.currentUserId,
          );

      if (!mounted) return;
      final createdAccounts = res.provisioned.where((p) => p.accountCreated).toList();
      if (createdAccounts.isNotEmpty) {
        await _showProvisionedCredentialsDialog(
          createdAccounts,
          summaryLine: s.t(
            'تم استيراد ${res.createdProfilesCount} معلماً وتفعيل ${res.createdAccountsCount} حساب دخول تلقائياً (تخطي ${res.skippedCount} مكرر/فارغ).',
            'Imported ${res.createdProfilesCount} teachers, activated ${res.createdAccountsCount} accounts (${res.skippedCount} skipped).',
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.t(
              'تم استيراد ${res.createdProfilesCount} معلماً وتخطي ${res.skippedCount} مكرر ✓',
              'Imported ${res.createdProfilesCount} teachers (${res.skippedCount} skipped) ✓',
            )),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
        );
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _showProvisionedCredentialsDialog(
    List<ProvisionedTeacherResult> items, {
    String? summaryLine,
  }) async {
    final s = SeasStrings.of(context);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('تم إنشاء وتفعيل حسابات المعلمين تلقائياً ✓', 'Teacher Accounts Auto-Activated ✓')),
        content: SizedBox(
          width: 520,
          height: items.length > 3 ? 340 : null,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (summaryLine != null) ...[
                  Text(summaryLine, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                  const SizedBox(height: 10),
                ],
                Text(
                  s.t(
                    'بيانات الدخول المبدئية الجاهزة للتسليم للمعلمين (تم تفعيل دور «معلّم» تلقائياً دون الحاجة لزيارة شاشة المستخدمين):',
                    'Initial credentials ready to share (Teacher role auto-activated):',
                  ),
                  style: const TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 10),
                for (final item in items)
                  Card(
                    margin: const EdgeInsets.only(bottom: 6),
                    child: ListTile(
                      dense: true,
                      leading: const Icon(Icons.verified_user_outlined, color: SeasTheme.tealSecondary),
                      title: Text(item.profile.fullName, style: const TextStyle(fontWeight: FontWeight.bold)),
                      subtitle: SelectableText(
                        '${s.t("الدخول", "Login")}: ${item.loginIdentifier ?? "-"}  •  '
                        '${s.t("الرمز الأولي", "PIN")}: ${item.initialPin ?? "-"}',
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.t('تم', 'Done'))),
        ],
      ),
    );
  }

  Future<void> _openAssignDialog({
    required List<TeacherProfileEntity> teachers,
    required List<SubjectEntity> subjects,
    required List<AcademicUnitEntity> allUnits,
    required List<AcademicUnitEntity> classes,
    required List<AcademicYearEntity> years,
  }) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final activeTeachers = teachers.where((t) => t.isActive).toList();
    if (activeTeachers.isEmpty || subjects.isEmpty || classes.isEmpty || years.isEmpty) {
      messenger.showSnackBar(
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
    final selectedUnitIds = <String>{classes.first.id};
    var homeroomAllGradeSubjects = selectedProfile.specialization?.contains('مربي') ?? false;
    final selectedSubjectIds = <String>{};
    var yearId = years.firstWhere((y) => y.isCurrent, orElse: () => years.first).id;

    List<SubjectEntity> relevantSubjectsForSelectedUnits() {
      final result = <SubjectEntity>[];
      final seenIds = <String>{};
      final seenNames = <String>{};
      for (final uId in selectedUnitIds) {
        final unitSubs = AcademicUnitSorter.subjectsForUnit(
          unitId: uId,
          allUnits: allUnits,
          allSubjects: subjects,
          deduplicateByName: true,
        );
        for (final sb in unitSubs) {
          if (seenIds.add(sb.id) && seenNames.add(AcademicUnitSorter.normalizeArabic(sb.name))) {
            result.add(sb);
          }
        }
      }
      return result.isNotEmpty ? result : subjects;
    }

    void prefillTeacherSubjects() {
      final avail = relevantSubjectsForSelectedUnits();
      if (homeroomAllGradeSubjects) {
        selectedSubjectIds
          ..clear()
          ..addAll(avail.map((sb) => sb.id));
        return;
      }
      selectedSubjectIds.clear();
      final spec = selectedProfile.specialization ?? '';
      for (final sb in avail) {
        if (spec.isNotEmpty &&
            AcademicUnitSorter.normalizeArabic(spec)
                .contains(AcademicUnitSorter.normalizeArabic(sb.name))) {
          selectedSubjectIds.add(sb.id);
        }
      }
      if (selectedSubjectIds.isEmpty && avail.isNotEmpty) {
        selectedSubjectIds.add(avail.first.id);
      }
    }

    prefillTeacherSubjects();

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final availSubjects = relevantSubjectsForSelectedUnits();
          return AlertDialog(
            title: Text(
              s.t('تكليف معلم / مربي فصل بمادة أو عدة مواد وصفوف',
                  'Assign Teacher / Homeroom to Subjects & Classes'),
            ),
            content: SizedBox(
              width: 540,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SeasSearchableSelect<String>(
                      labelText: s.t('المعلم / المعلمة * (ابحث بالاسم أو التخصص)', 'Active Teacher *'),
                      value: selectedProfile.id,
                      prefixIcon: Icons.person_search_outlined,
                      options: [
                        for (final t in activeTeachers)
                          SeasSelectOption<String>(
                            value: t.id,
                            label: t.fullName,
                            subtitle: t.specialization ?? s.t('عام', 'General'),
                            searchKeywords: '${t.employeeCode ?? ""} ${t.specialization ?? ""} ${t.phone ?? ""}',
                          ),
                      ],
                      onChanged: (v) {
                        setDialogState(() {
                          selectedProfile = activeTeachers.firstWhere((e) => e.id == v);
                          homeroomAllGradeSubjects =
                              selectedProfile.specialization?.contains('مربي') ?? false;
                          prefillTeacherSubjects();
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: yearId,
                      decoration: InputDecoration(labelText: s.t('العام الدراسي', 'Academic Year')),
                      items: [
                        for (final y in years)
                          DropdownMenuItem<String>(
                            value: y.id,
                            child: Text(y.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) setDialogState(() => yearId = v);
                      },
                    ),
                    const SizedBox(height: 12),
                    Text(
                      s.t('الصفوف / الشعب المستهدفة (مرتبة منطقياً — يمكنك اختيار صف أو أكثر):',
                          'Target Grades / Sections (select one or multiple):'),
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      constraints: const BoxConstraints(maxHeight: 150),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: SeasTheme.tokensOf(ctx).cardBorder),
                      ),
                      child: SingleChildScrollView(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final c in classes)
                              FilterChip(
                                visualDensity: VisualDensity.compact,
                                label: Text(c.name, style: const TextStyle(fontSize: 11.5)),
                                selected: selectedUnitIds.contains(c.id),
                                onSelected: (checked) => setDialogState(() {
                                  if (checked) {
                                    selectedUnitIds.add(c.id);
                                  } else if (selectedUnitIds.length > 1) {
                                    selectedUnitIds.remove(c.id);
                                  }
                                  if (homeroomAllGradeSubjects) {
                                    prefillTeacherSubjects();
                                  }
                                }),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      secondary: const Icon(Icons.auto_awesome_rounded, color: SeasTheme.tealSecondary),
                      title: Text(
                        s.t('مربي فصل — تكليف بجميع مواد الصف تلقائياً (${availSubjects.length} مادة)',
                            'Homeroom Teacher — Assign ALL grade subjects (${availSubjects.length})'),
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.8),
                      ),
                      subtitle: Text(
                        s.t('مثالي للصفوف الأولية (الأول، الثاني، الثالث) التي يدرّسها معلم واحد.',
                            'Ideal for Primary Grades 1–3 taught by a single homeroom teacher.'),
                        style: const TextStyle(fontSize: 11.2),
                      ),
                      value: homeroomAllGradeSubjects,
                      onChanged: (v) => setDialogState(() {
                        homeroomAllGradeSubjects = v;
                        prefillTeacherSubjects();
                      }),
                    ),
                    if (!homeroomAllGradeSubjects) ...[
                      const SizedBox(height: 6),
                      Text(
                        s.t('المواد المكلّف بتدريسها (يمكنك اختيار مادة أو عدة مواد):',
                            'Assigned Subjects (select one or multiple):'),
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final subj in availSubjects)
                            FilterChip(
                              visualDensity: VisualDensity.compact,
                              label: Text(subj.name, style: const TextStyle(fontSize: 12)),
                              selected: selectedSubjectIds.contains(subj.id),
                              onSelected: (checked) => setDialogState(() {
                                if (checked) {
                                  selectedSubjectIds.add(subj.id);
                                } else if (selectedSubjectIds.length > 1) {
                                  selectedSubjectIds.remove(subj.id);
                                }
                              }),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
              FilledButton(
                onPressed: selectedUnitIds.isEmpty ||
                        (!homeroomAllGradeSubjects && selectedSubjectIds.isEmpty)
                    ? null
                    : () async {
                        final resolvedTeacherKey = selectedProfile.userId ?? selectedProfile.id;
                        final instRepo = ref.read(institutionalRepositoryProvider);
                        var count = 0;
                        for (final uId in selectedUnitIds) {
                          final unitSpecific = AcademicUnitSorter.subjectsForUnit(
                            unitId: uId,
                            allUnits: allUnits,
                            allSubjects: subjects,
                            deduplicateByName: true,
                          );
                          List<SubjectEntity> subsToAssign;
                          if (homeroomAllGradeSubjects) {
                            subsToAssign = unitSpecific.isNotEmpty ? unitSpecific : availSubjects;
                          } else {
                            final chosenNames = availSubjects
                                .where((sb) => selectedSubjectIds.contains(sb.id))
                                .map((sb) => AcademicUnitSorter.normalizeArabic(sb.name))
                                .toSet();
                            final matchedForUnit = unitSpecific
                                .where((sb) => chosenNames.contains(AcademicUnitSorter.normalizeArabic(sb.name)))
                                .toList();
                            subsToAssign = matchedForUnit.isNotEmpty
                                ? matchedForUnit
                                : subjects.where((sb) => selectedSubjectIds.contains(sb.id)).toList();
                          }
                          for (final sb in subsToAssign) {
                            await instRepo.upsertTeacherAssignment(
                              institutionId: widget.institutionId,
                              teacherId: resolvedTeacherKey,
                              subjectId: sb.id,
                              academicUnitId: uId,
                              academicYearId: yearId,
                            );
                            count++;
                          }
                        }
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        messenger.showSnackBar(
                          SnackBar(
                            content: Text(s.t(
                              'تم حفظ $count تكليفاً دراسياً للمعلم «${selectedProfile.fullName}» بنجاح ✓',
                              'Saved $count teaching assignment(s) for "${selectedProfile.fullName}" ✓',
                            )),
                          ),
                        );
                      },
                child: Text(s.t('حفظ التكليفات', 'Save Assignments')),
              ),
            ],
          );
        },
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
                            final legacyMap = <String, UserAccountEntity>{
                              for (final t in legacyTeachers) t.id: t,
                            };
                            final subjectMap = <String, SubjectEntity>{for (final sb in subjects) sb.id: sb};
                            final unitMap = <String, AcademicUnitEntity>{for (final u in units) u.id: u};
                            final yearMap = <String, AcademicYearEntity>{for (final y in years) y.id: y};

                            final assignableUnits =
                                units.where((u) => u.unitLevel != 'stage').toList();

                            final filteredProfiles = profiles.where((p) {
                              if (_query.isEmpty) return true;
                              final q = _query.toLowerCase();
                              return p.fullName.toLowerCase().contains(q) ||
                                  (p.employeeCode ?? '').toLowerCase().contains(q) ||
                                  (p.specialization ?? '').toLowerCase().contains(q) ||
                                  (p.phone ?? '').toLowerCase().contains(q);
                            }).toList();

                            final filteredAssignments = assignments.where((a) {
                              if (_assignTeacherFilter != 'ALL') {
                                final matchedProfile = profileById[a.teacherId];
                                if (a.teacherId != _assignTeacherFilter &&
                                    matchedProfile?.id != _assignTeacherFilter &&
                                    matchedProfile?.userId != _assignTeacherFilter) {
                                  return false;
                                }
                              }
                              if (_assignSubjectFilter != 'ALL' && a.subjectId != _assignSubjectFilter) {
                                return false;
                              }
                              return true;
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
                                              Wrap(
                                                spacing: 8,
                                                runSpacing: 8,
                                                children: [
                                                  OutlinedButton.icon(
                                                    onPressed: () => unawaited(_downloadTeacherExcelTemplate()),
                                                    icon: const Icon(Icons.download_outlined, size: 18),
                                                    label: Text(s.t('قالب Excel', 'Excel Template')),
                                                  ),
                                                  FilledButton.tonalIcon(
                                                    onPressed: _importing ? null : () => unawaited(_importTeachersFromExcelOrCsv()),
                                                    icon: const Icon(Icons.upload_file_outlined, size: 18),
                                                    label: Text(s.t('استيراد Excel/CSV', 'Import Excel/CSV')),
                                                  ),
                                                  FilledButton.icon(
                                                    onPressed: () => unawaited(
                                                      _openCreateOrEditTeacherDialog(
                                                        subjects: subjects,
                                                        allUnits: units,
                                                        assignableUnits: assignableUnits,
                                                        years: years,
                                                      ),
                                                    ),
                                                    icon: const Icon(Icons.person_add_alt_1),
                                                    label: Text(s.t('إضافة معلم جديد', 'Add Teacher')),
                                                  ),
                                                ],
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
                                                      IconButton(
                                                        tooltip: s.t('تعديل', 'Edit'),
                                                        icon: const Icon(Icons.edit_outlined),
                                                        onPressed: () => unawaited(
                                                          _openCreateOrEditTeacherDialog(
                                                            existing: p,
                                                            subjects: subjects,
                                                            allUnits: units,
                                                            assignableUnits: assignableUnits,
                                                            years: years,
                                                          ),
                                                        ),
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

                                      // Tab 2: Multi-Subject / Multi-Class Assignments (Filterable!)
                                      ListView(
                                        padding: const EdgeInsets.all(16),
                                        children: [
                                          Wrap(
                                            spacing: 10,
                                            runSpacing: 8,
                                            alignment: WrapAlignment.spaceBetween,
                                            crossAxisAlignment: WrapCrossAlignment.center,
                                            children: [
                                              Wrap(
                                                spacing: 8,
                                                runSpacing: 8,
                                                children: [
                                                  SizedBox(
                                                    width: 240,
                                                    child: SeasSearchableSelect<String>(
                                                      isDense: true,
                                                      labelText: s.t('تصفية حسب المعلم', 'Filter Teacher'),
                                                      value: _assignTeacherFilter == 'ALL' ||
                                                              profiles.any((p) => p.id == _assignTeacherFilter)
                                                          ? _assignTeacherFilter
                                                          : 'ALL',
                                                      options: [
                                                        SeasSelectOption<String>(
                                                          value: 'ALL',
                                                          label: s.t('كل المعلمين', 'All Teachers'),
                                                        ),
                                                        for (final p in profiles)
                                                          SeasSelectOption<String>(
                                                            value: p.id,
                                                            label: p.fullName,
                                                            subtitle: p.specialization,
                                                          ),
                                                      ],
                                                      onChanged: (v) => setState(() => _assignTeacherFilter = v),
                                                    ),
                                                  ),
                                                  SizedBox(
                                                    width: 220,
                                                    child: SeasSearchableSelect<String>(
                                                      isDense: true,
                                                      labelText: s.t('تصفية حسب المادة', 'Filter Subject'),
                                                      value: _assignSubjectFilter == 'ALL' ||
                                                              subjects.any((sb) => sb.id == _assignSubjectFilter)
                                                          ? _assignSubjectFilter
                                                          : 'ALL',
                                                      options: [
                                                        SeasSelectOption<String>(
                                                          value: 'ALL',
                                                          label: s.t('كل المواد', 'All Subjects'),
                                                        ),
                                                        for (final sb in subjects)
                                                          SeasSelectOption<String>(
                                                            value: sb.id,
                                                            label: sb.name,
                                                            subtitle: sb.code,
                                                          ),
                                                      ],
                                                      onChanged: (v) => setState(() => _assignSubjectFilter = v),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              FilledButton.icon(
                                                onPressed: () => unawaited(
                                                  _openAssignDialog(
                                                    teachers: profiles,
                                                    subjects: subjects,
                                                    allUnits: units,
                                                    classes: assignableUnits,
                                                    years: years,
                                                  ),
                                                ),
                                                icon: const Icon(Icons.assignment_ind_outlined),
                                                label: Text(s.t('إضافة تكليف تدريسي', 'Add Teaching Assignment')),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 12),
                                          if (filteredAssignments.isEmpty)
                                            Card(
                                              child: Padding(
                                                padding: const EdgeInsets.all(24),
                                                child: Center(
                                                  child: Text(s.t(
                                                    'لا توجد تكليفات تدريسية مطابقة حالياً.',
                                                    'No matching teaching assignments found.',
                                                  )),
                                                ),
                                              ),
                                            )
                                          else
                                            for (final a in filteredAssignments)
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
