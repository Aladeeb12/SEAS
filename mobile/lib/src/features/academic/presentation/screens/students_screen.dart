import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../../reports/data/exporters/offline_xlsx_gradebook_exporter.dart';
import '../../domain/entities/institutional_entities.dart';
import '../../domain/entities/student_entity.dart';
import 'student_360_screen.dart';

/// Phase 3 Unified **Students & Guardians Management** Screen:
/// - Tab 1: Students (Add, Edit, Seating Number, Class Assignment, Archive/Restore, QR ID, Bulk CSV Import)
/// - Tab 2: Guardians & Multi-Student Links (M:N relationships with per-link result/schedule/announcement permissions)
class StudentsScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final AuthSession session;

  const StudentsScreen({
    super.key,
    required this.institutionId,
    required this.session,
  });

  @override
  ConsumerState<StudentsScreen> createState() => _StudentsScreenState();
}

class _StudentsScreenState extends ConsumerState<StudentsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  String _statusFilter = 'all'; // all | active | pending_fee | archived
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _showStudentDialog({
    required List<AcademicUnitEntity> classes,
    StudentEntity? existing,
  }) async {
    final s = SeasStrings.of(context);
    final codeCtrl = TextEditingController(text: existing?.academicNumber ?? '');
    final seatCtrl = TextEditingController(text: existing?.seatingNumber ?? '');
    final nameCtrl = TextEditingController(text: existing?.fullName ?? '');
    final sectionCtrl = TextEditingController(text: existing?.classSection ?? '');
    final phoneCtrl = TextEditingController(text: existing?.guardianPhone ?? '');
    final guardianNameCtrl = TextEditingController();
    final guardianEmailCtrl = TextEditingController();
    var guardianRelation = 'father';
    var autoLinkGuardian = existing == null;
    String? selectedUnitId = existing?.academicUnitId;
    var status = existing?.enrollmentStatus ?? 'active';
    String? linkFeedback;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null
              ? s.t('إضافة طالب جديد', 'Add New Student')
              : s.t('تعديل بيانات الطالب', 'Edit Student')),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: codeCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('الرقم الأكاديمي الفريد *', 'Unique Academic Number *'),
                    ),
                    keyboardType: TextInputType.number,
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: seatCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('رقم الجلوس / الاختبار (اختياري)', 'Examination / Seating Number'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(labelText: s.t('الاسم الكامل للطالب *', 'Student Full Name *')),
                  ),
                  const SizedBox(height: 10),
                  if (classes.isNotEmpty)
                    DropdownButtonFormField<String?>(
                      value: classes.any((u) => u.id == selectedUnitId) ? selectedUnitId : null,
                      decoration: InputDecoration(labelText: s.t('الفصل / الشعبة', 'Assigned Class / Section')),
                      items: [
                        DropdownMenuItem<String?>(value: null, child: Text(s.t('غير معيّن', 'Unassigned'))),
                        for (final c in classes)
                          DropdownMenuItem<String?>(
                            value: c.id,
                            child: Text('${c.name} (${c.levelLabelAr})'),
                          ),
                      ],
                      onChanged: (v) {
                        setDialogState(() {
                          selectedUnitId = v;
                          for (final c in classes) {
                            if (c.id == v) {
                              sectionCtrl.text = c.name;
                              break;
                            }
                          }
                        });
                      },
                    )
                  else
                    TextField(
                      controller: sectionCtrl,
                      decoration: InputDecoration(labelText: s.t('الصف / الفصل', 'Class / Section')),
                    ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: phoneCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('رقم جوال ولي الأمر (يطابق تلقائياً دون تكرار)', 'Guardian Phone (auto-matches existing)'),
                    ),
                    keyboardType: TextInputType.phone,
                  ),
                  if (existing == null) ...[
                    const SizedBox(height: 8),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        s.t('ربط تلقائي بولي الأمر (Linked Account)', 'Auto-Link Guardian Account'),
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        s.t('يبحث بالجوال/البريد لعدم تكرار ولي الأمر أو ينشئ حساباً مرتبطاً.',
                            'Matches existing guardian by phone/email without duplication.'),
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      value: autoLinkGuardian,
                      onChanged: (v) => setDialogState(() => autoLinkGuardian = v),
                    ),
                    if (autoLinkGuardian) ...[
                      TextField(
                        controller: guardianNameCtrl,
                        decoration: InputDecoration(
                          labelText: s.t('اسم ولي الأمر (مطلوب عند الإنشاء لأول مرة)', 'Guardian Full Name'),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: guardianEmailCtrl,
                        keyboardType: TextInputType.emailAddress,
                        decoration: InputDecoration(
                          labelText: s.t('بريد ولي الأمر الإلكتروني (اختياري)', 'Guardian Email (optional)'),
                        ),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        value: guardianRelation,
                        decoration: InputDecoration(labelText: s.t('صلة القرابة', 'Relationship')),
                        items: [
                          DropdownMenuItem<String>(value: 'father', child: Text(s.t('الأب', 'Father'))),
                          DropdownMenuItem<String>(value: 'mother', child: Text(s.t('الأم', 'Mother'))),
                          DropdownMenuItem<String>(value: 'parent', child: Text(s.t('ولي أمر', 'Parent'))),
                          DropdownMenuItem<String>(value: 'legal_guardian', child: Text(s.t('وصي شرعي', 'Legal Guardian'))),
                        ],
                        onChanged: (v) {
                          if (v != null) setDialogState(() => guardianRelation = v);
                        },
                      ),
                    ],
                  ],
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: status,
                    decoration: InputDecoration(labelText: s.t('حالة القيد', 'Enrollment Status')),
                    items: [
                      DropdownMenuItem<String>(value: 'active', child: Text(s.t('نشط', 'Active'))),
                      DropdownMenuItem<String>(value: 'pending_fee', child: Text(s.t('بانتظار الرسوم', 'Pending Fees'))),
                      DropdownMenuItem<String>(value: 'archived', child: Text(s.t('مؤرشف', 'Archived'))),
                      DropdownMenuItem<String>(value: 'transferred', child: Text(s.t('منقول', 'Transferred'))),
                      DropdownMenuItem<String>(value: 'graduated', child: Text(s.t('متخرج', 'Graduated'))),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => status = v);
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                if (codeCtrl.text.trim().isEmpty || nameCtrl.text.trim().isEmpty) return;
                final savedStudent = await ref.read(studentRepositoryProvider).upsertStudent(
                      id: existing?.id,
                      institutionId: widget.institutionId,
                      academicUnitId: selectedUnitId,
                      academicNumber: codeCtrl.text.trim(),
                      seatingNumber: seatCtrl.text.trim().isEmpty ? null : seatCtrl.text.trim(),
                      fullName: nameCtrl.text.trim(),
                      classSection: sectionCtrl.text.trim().isEmpty ? null : sectionCtrl.text.trim(),
                      guardianPhone: phoneCtrl.text.trim().isEmpty ? null : phoneCtrl.text.trim(),
                      enrollmentStatus: status,
                    );
                if (existing == null &&
                    autoLinkGuardian &&
                    (phoneCtrl.text.trim().isNotEmpty ||
                        guardianEmailCtrl.text.trim().isNotEmpty ||
                        guardianNameCtrl.text.trim().isNotEmpty)) {
                  final res = await ref.read(pilotOperationsRepositoryProvider).findOrCreateGuardianAndLink(
                        institutionId: widget.institutionId,
                        studentId: savedStudent.id,
                        guardianFullName: guardianNameCtrl.text.trim().isEmpty
                            ? 'ولي أمر ${nameCtrl.text.trim()}'
                            : guardianNameCtrl.text.trim(),
                        guardianPhone: phoneCtrl.text.trim(),
                        guardianEmail: guardianEmailCtrl.text.trim(),
                        relationshipType: guardianRelation,
                      );
                  linkFeedback = res.reused
                      ? s.t('تم حفظ الطالب وربطه بولي الأمر المسجل مسبقاً دون تكرار ✓',
                          'Student saved & auto-linked to existing guardian without duplicate ✓')
                      : s.t('تم حفظ الطالب وإنشاء وربط ولي الأمر الجديد ✓',
                          'Student saved & new guardian linked ✓');
                }
                if (ctx.mounted) Navigator.of(ctx).pop(true);
              },
              child: Text(s.save),
            ),
          ],
        ),
      ),
    );

    codeCtrl.dispose();
    seatCtrl.dispose();
    nameCtrl.dispose();
    sectionCtrl.dispose();
    phoneCtrl.dispose();
    guardianNameCtrl.dispose();
    guardianEmailCtrl.dispose();

    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            linkFeedback ?? s.t('تم حفظ بيانات الطالب بنجاح ✓', 'Student record saved ✓'),
          ),
        ),
      );
    }
  }

  Future<void> _showGuardianDialog({GuardianEntity? existing}) async {
    final s = SeasStrings.of(context);
    final nameCtrl = TextEditingController(text: existing?.fullName ?? '');
    final phoneCtrl = TextEditingController(text: existing?.phone ?? '');
    final emailCtrl = TextEditingController(text: existing?.email ?? '');

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null
            ? s.t('إضافة ولي أمر جديد', 'Add Guardian')
            : s.t('تعديل بيانات ولي الأمر', 'Edit Guardian')),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(labelText: s.t('اسم ولي الأمر *', 'Guardian Full Name *')),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: phoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(labelText: s.t('رقم جوال ولي الأمر *', 'Guardian Phone *')),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: emailCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: InputDecoration(labelText: s.t('البريد الإلكتروني (لحساب البوابة)', 'Email')),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
          FilledButton(
            onPressed: () async {
              if (nameCtrl.text.trim().isEmpty || phoneCtrl.text.trim().isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(s.t('اسم ولي الأمر ورقم هاتفه مطلوبان.', 'Guardian name and phone are required.'))),
                );
                return;
              }
              await ref.read(institutionalRepositoryProvider).upsertGuardian(
                    id: existing?.id,
                    institutionId: widget.institutionId,
                    fullName: nameCtrl.text.trim(),
                    phone: phoneCtrl.text.trim(),
                    email: emailCtrl.text.trim(),
                  );
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: Text(s.save),
          ),
        ],
      ),
    );

    nameCtrl.dispose();
    phoneCtrl.dispose();
    emailCtrl.dispose();
  }

  Future<void> _issueGuardianActivation({
    required GuardianEntity guardian,
    required StudentEntity student,
  }) async {
    final s = SeasStrings.of(context);
    if (!widget.session.hasCloudToken) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.t(
          'يلزم الاتصال بخادم المدرسة لإصدار رمز التفعيل. يمكنك إعادة المحاولة عند عودة الاتصال.',
          'Connect to the school server to issue an activation code. Retry when connected.',
        ))),
      );
      return;
    }
    if ((guardian.phone ?? '').trim().isEmpty || !guardian.isActive) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.t(
          'أضف رقم هاتف صحيحاً وفعّل سجل ولي الأمر أولاً.',
          'Add a valid guardian phone and activate the guardian record first.',
        ))),
      );
      return;
    }
    try {
      final response = await ref.read(omrServerWorkflowClientProvider).invoke(
        session: widget.session,
        workflowName: 'guardian-issue-activation-code',
        payload: <String, dynamic>{'guardian_id': guardian.id, 'student_id': student.id},
      );
      final code = (response['activation_code_once'] ?? '').toString();
      final expiresAt = DateTime.tryParse((response['expires_at'] ?? '').toString())?.toLocal();
      if (code.isEmpty) throw StateError('لم يُرجع الخادم رمز التفعيل.');
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(s.t('رمز تفعيل ولي الأمر', 'Guardian Activation Code')),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(s.t(
                  'سلّم هذا الرمز لولي الأمر. لن يظهر مرة أخرى بعد إغلاق النافذة.',
                  'Give this code to the guardian. It will not be shown again after closing this dialog.',
                )),
                const SizedBox(height: 16),
                SelectableText(
                  code,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold, letterSpacing: 3),
                ),
                const SizedBox(height: 10),
                Text(
                  expiresAt == null
                      ? s.t('صالح لمدة 72 ساعة.', 'Valid for 72 hours.')
                      : s.t('ينتهي في: ${expiresAt.toString()}', 'Expires: ${expiresAt.toString()}'),
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: code));
                if (ctx.mounted) Navigator.of(ctx).pop();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(s.t('تم نسخ الرمز. احفظه قبل إغلاق التنبيه.', 'Code copied. Save it before dismissing the message.'))),
                  );
                }
              },
              icon: const Icon(Icons.copy),
              label: Text(s.t('نسخ الرمز', 'Copy Code')),
            ),
            FilledButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.t('تم', 'Done'))),
          ],
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.t('تعذر إصدار رمز التفعيل. تحقق من اتصالك وصلاحياتك ثم حاول مجدداً.', 'Could not issue the activation code. Check your connection and permissions, then try again.'))),
      );
    }
  }

  Future<void> _showLinkStudentGuardianDialog({
    required List<StudentEntity> students,
    required List<GuardianEntity> guardians,
  }) async {
    final s = SeasStrings.of(context);
    if (students.isEmpty || guardians.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t(
            'يجب وجود طالب واحد وولي أمر واحد على الأقل للربط.',
            'Add at least one student and one guardian first.',
          )),
        ),
      );
      return;
    }

    var selectedStudentId = students.first.id;
    var selectedGuardianId = guardians.first.id;
    var relationship = 'father';
    var canResults = true;
    var canSchedule = true;
    var canAnnouncements = true;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.t('ربط طالب بولي أمر', 'Link Student to Guardian')),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    value: selectedGuardianId,
                    decoration: InputDecoration(labelText: s.t('ولي الأمر', 'Guardian')),
                    items: [
                      for (final g in guardians)
                        DropdownMenuItem<String>(value: g.id, child: Text(g.fullName)),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => selectedGuardianId = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: selectedStudentId,
                    decoration: InputDecoration(labelText: s.t('الطالب', 'Student')),
                    items: [
                      for (final st in students)
                        DropdownMenuItem<String>(
                          value: st.id,
                          child: Text('${st.fullName} (${st.academicNumber})'),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => selectedStudentId = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: relationship,
                    decoration: InputDecoration(labelText: s.t('صلة القرابة', 'Relationship')),
                    items: [
                      DropdownMenuItem<String>(value: 'father', child: Text(s.t('الأب', 'Father'))),
                      DropdownMenuItem<String>(value: 'mother', child: Text(s.t('الأم', 'Mother'))),
                      DropdownMenuItem<String>(value: 'parent', child: Text(s.t('ولي أمر', 'Parent'))),
                      DropdownMenuItem<String>(value: 'legal_guardian', child: Text(s.t('وصي شرعي', 'Legal Guardian'))),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => relationship = v);
                    },
                  ),
                  const Divider(height: 18),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.t('عرض النتائج المنشورة', 'View Published Results')),
                    value: canResults,
                    onChanged: (v) => setDialogState(() => canResults = v),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.t('عرض جداول الاختبارات', 'View Exam Schedules')),
                    value: canSchedule,
                    onChanged: (v) => setDialogState(() => canSchedule = v),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.t('استلام الإعلانات', 'Receive Announcements')),
                    value: canAnnouncements,
                    onChanged: (v) => setDialogState(() => canAnnouncements = v),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                await ref.read(institutionalRepositoryProvider).linkStudentToGuardian(
                      institutionId: widget.institutionId,
                      studentId: selectedStudentId,
                      guardianId: selectedGuardianId,
                      relationshipType: relationship,
                      canViewResults: canResults,
                      canViewSchedule: canSchedule,
                      canReceiveAnnouncements: canAnnouncements,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: Text(s.t('حفظ الارتباط', 'Save Link')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _saveStudentImportTemplate() async {
    final s = SeasStrings.of(context);
    try {
      final bytes = OfflineXlsxGradebookExporter.buildStudentImportXlsxTemplate();
      await FilePicker.platform.saveFile(
        dialogTitle: s.t('حفظ نموذج استيراد الطلاب', 'Save Student Import Template'),
        fileName: 'seas_students_template.xlsx',
        bytes: bytes,
        allowedExtensions: const ['xlsx'],
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.t('تعذر إنشاء النموذج: $e', 'Could not create template: $e'))),
        );
      }
    }
  }

  Future<void> _importStudentRoster() async {
    final s = SeasStrings.of(context);
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx', 'csv', 'txt'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;

    setState(() => _importing = true);
    try {
      final file = picked.files.single;
      Uint8List? bytes = file.bytes;
      if (bytes == null && file.path != null) {
        bytes = await File(file.path!).readAsBytes();
      }
      if (bytes == null || bytes.isEmpty) {
        throw const FormatException('ملف الاستيراد فارغ أو تعذر قراءته.');
      }

      final extension = (file.extension ?? '').toLowerCase();
      final parsed = extension == 'csv' || extension == 'txt'
          ? OfflineXlsxGradebookExporter.parseStudentsCsv(bytes)
          : await OfflineXlsxGradebookExporter.parseStudentsSpreadsheet(bytes);
      if (parsed.isEmpty) {
        throw const FormatException('لم نعثر على صفوف طلاب في الملف أو أن عناوين الأعمدة غير صحيحة.');
      }

      final repo = ref.read(studentRepositoryProvider);
      final existing = await repo.watchStudents(widget.institutionId, includeArchived: true).first;
      final seen = existing.map((student) => student.academicNumber.trim().toLowerCase()).toSet();
      final preview = <({ImportedStudentRow row, String? error})>[];
      final validRows = <ImportedStudentRow>[];

      for (final row in parsed) {
        String? error = row.validationError;
        final normalized = row.academicNumber.trim().toLowerCase();
        if (error == null && normalized.isEmpty) error = 'الرقم الأكاديمي مطلوب';
        if (error == null && row.fullName.trim().isEmpty) error = 'اسم الطالب مطلوب';
        if (error == null && seen.contains(normalized)) {
          error = 'الرقم الأكاديمي مكرر داخل المدرسة أو الملف';
        }
        if (error == null) {
          seen.add(normalized);
          validRows.add(row);
        }
        preview.add((row: row, error: error));
      }

      if (!mounted) return;
      final approved = await showDialog<bool>(
        context: context,
        builder: (ctx) {
          final tokens = SeasTheme.tokensOf(ctx);
          return AlertDialog(
            title: Text(s.t('معاينة استيراد الطلاب', 'Student Import Preview')),
            content: SizedBox(
              width: 620,
              height: 420,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(s.t(
                    'إجمالي الصفوف: ${preview.length} • صالح: ${validRows.length} • سيُتجاوز: ${preview.length - validRows.length}',
                    'Rows: ${preview.length} • Valid: ${validRows.length} • Skipped: ${preview.length - validRows.length}',
                  )),
                  const SizedBox(height: 10),
                  Expanded(
                    child: ListView.builder(
                      itemCount: preview.length,
                      itemBuilder: (context, index) {
                        final item = preview[index];
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            item.error == null ? Icons.check_circle_outline : Icons.error_outline,
                            color: item.error == null ? tokens.success : tokens.warning,
                          ),
                          title: Text(
                            '${item.row.fullName.isEmpty ? "—" : item.row.fullName} • ${item.row.academicNumber}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(item.error ?? s.t('جاهز للاستيراد', 'Ready to import')),
                          trailing: Text('#${item.row.sourceRow}'),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    s.t(
                      'لن يتم حفظ أي صف قبل تأكيدك. الصفوف المكررة أو غير المكتملة ستُتجاوز.',
                      'Nothing is saved until you confirm. Duplicate or incomplete rows will be skipped.',
                    ),
                    style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(s.cancel)),
              FilledButton(
                onPressed: validRows.isEmpty ? null : () => Navigator.of(ctx).pop(true),
                child: Text(s.t('استيراد ${validRows.length} طالب', 'Import ${validRows.length} Students')),
              ),
            ],
          );
        },
      );

      if (approved != true || !mounted) return;
      final units = await ref.read(institutionalRepositoryProvider)
          .watchAcademicUnits(widget.institutionId).first;
      final unitByName = <String, AcademicUnitEntity>{
        for (final unit in units) unit.name.trim().toLowerCase(): unit,
      };
      await repo.upsertStudentsBatch(
        institutionId: widget.institutionId,
        students: validRows.map((row) {
          final section = row.classSection?.trim();
          final unit = section == null ? null : unitByName[section.toLowerCase()];
          return StudentImportDraft(
            academicNumber: row.academicNumber.trim(),
            fullName: row.fullName.trim(),
            seatingNumber: row.seatingNumber?.trim(),
            academicUnitId: unit?.id,
            classSection: section,
            guardianPhone: row.guardianPhone?.trim(),
          );
        }).toList(growable: false),
      );

      if (mounted) {
        final skipped = preview.length - validRows.length;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.t(
              'تم حفظ ${validRows.length} طالب في عملية واحدة. الصفوف المتجاوزة: $skipped ✓',
              'Saved ${validRows.length} students in one transaction. Skipped rows: $skipped ✓',
            )),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.t('تعذر استيراد الملف: $e', 'Import failed: $e'))),
        );
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final studentRepo = ref.watch(studentRepositoryProvider);
    final instRepo = ref.watch(institutionalRepositoryProvider);

    return StreamBuilder<List<StudentEntity>>(
      stream: studentRepo.watchStudents(widget.institutionId, includeArchived: true),
      builder: (context, studentsSnap) {
        final students = studentsSnap.data ?? const <StudentEntity>[];
        return StreamBuilder<List<AcademicUnitEntity>>(
          stream: instRepo.watchAcademicUnits(widget.institutionId),
          builder: (context, unitsSnap) {
            final units = unitsSnap.data ?? const <AcademicUnitEntity>[];
            return StreamBuilder<List<GuardianEntity>>(
              stream: instRepo.watchGuardians(widget.institutionId),
              builder: (context, guardSnap) {
                final guardians = guardSnap.data ?? const <GuardianEntity>[];
                return StreamBuilder<List<StudentGuardianLinkEntity>>(
                  stream: instRepo.watchStudentGuardianLinks(widget.institutionId),
                  builder: (context, linksSnap) {
                    final links = linksSnap.data ?? const <StudentGuardianLinkEntity>[];
                    return Column(
                      children: [
                        Material(
                          color: tokens.cardSurface,
                          child: TabBar(
                            controller: _tabController,
                            tabs: [
                              Tab(
                                icon: const Icon(Icons.school_outlined),
                                text: s.t('الطلاب (${students.length})', 'Students (${students.length})'),
                              ),
                              Tab(
                                icon: const Icon(Icons.family_restroom_outlined),
                                text: s.t(
                                  'أولياء الأمور والارتباطات (${guardians.length})',
                                  'Guardians & Links (${guardians.length})',
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: TabBarView(
                            controller: _tabController,
                            children: [
                              _buildStudentsTab(s, tokens, students, units),
                              _buildGuardiansTab(s, tokens, students, guardians, links),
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
  }

  Widget _buildStudentsTab(
    SeasStrings s,
    SeasTokens tokens,
    List<StudentEntity> allStudents,
    List<AcademicUnitEntity> units,
  ) {
    final filtered = allStudents.where((st) {
      if (_statusFilter == 'active' && st.enrollmentStatus != 'active') return false;
      if (_statusFilter == 'pending_fee' && st.enrollmentStatus != 'pending_fee') return false;
      if (_statusFilter == 'archived' && st.enrollmentStatus != 'archived') return false;
      if (_query.isEmpty) return true;
      final q = _query.toLowerCase();
      return st.fullName.toLowerCase().contains(q) ||
          st.academicNumber.toLowerCase().contains(q) ||
          (st.seatingNumber ?? '').toLowerCase().contains(q) ||
          (st.classSection ?? '').toLowerCase().contains(q);
    }).toList();

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ChoiceChip(
                    label: Text(s.t('الكل (${allStudents.length})', 'All (${allStudents.length})')),
                    selected: _statusFilter == 'all',
                    onSelected: (_) => setState(() => _statusFilter = 'all'),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    label: Text(s.t('نشط', 'Active')),
                    selected: _statusFilter == 'active',
                    onSelected: (_) => setState(() => _statusFilter = 'active'),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    label: Text(s.t('بانتظار الرسوم', 'Pending Fees')),
                    selected: _statusFilter == 'pending_fee',
                    onSelected: (_) => setState(() => _statusFilter = 'pending_fee'),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    label: Text(s.t('مؤرشف', 'Archived')),
                    selected: _statusFilter == 'archived',
                    onSelected: (_) => setState(() => _statusFilter = 'archived'),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: () => unawaited(_showStudentDialog(classes: units)),
                    icon: const Icon(Icons.person_add_alt_1),
                    label: Text(s.t('إضافة طالب', 'Add Student')),
                  ),
                  OutlinedButton.icon(
                    onPressed: _importing ? null : () => unawaited(_importStudentRoster()),
                    icon: const Icon(Icons.upload_file_outlined),
                    label: Text(_importing ? '...' : s.t('استيراد Excel / CSV', 'Import Excel / CSV')),
                  ),
                  OutlinedButton.icon(
                    onPressed: _importing ? null : () => unawaited(_saveStudentImportTemplate()),
                    icon: const Icon(Icons.table_view_outlined),
                    label: Text(s.t('نموذج Excel', 'Excel Template')),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _searchCtrl,
            decoration: InputDecoration(
              hintText: s.t('ابحث بالاسم أو الرقم الأكاديمي أو رقم الجلوس...', 'Search by name, ID, or seat...'),
              prefixIcon: const Icon(Icons.search),
            ),
            onChanged: (v) => setState(() => _query = v.trim()),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Text(
                      s.t('لا يوجد طلاب مطابقون للبحث.', 'No matching students found.'),
                      style: TextStyle(color: tokens.textSecondary),
                    ),
                  )
                : ListView.separated(
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, idx) {
                      final st = filtered[idx];
                      return Card(
                        child: ListTile(
                          leading: CircleAvatar(
                            backgroundColor: st.isArchived
                                ? Colors.grey.withAlpha(50)
                                : tokens.tealAccent.withAlpha(35),
                            foregroundColor: st.isArchived ? Colors.grey : tokens.primaryNavy,
                            child: const Icon(Icons.school_outlined),
                          ),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(st.fullName, style: const TextStyle(fontWeight: FontWeight.bold)),
                              ),
                              if (st.qrIdentityCode != null)
                                Chip(
                                  visualDensity: VisualDensity.compact,
                                  avatar: const Icon(Icons.qr_code_2, size: 14),
                                  label: Text(st.qrIdentityCode!, style: const TextStyle(fontSize: 10.5)),
                                ),
                            ],
                          ),
                          subtitle: Text(
                            '${s.t("أكاديمي", "ID")}: ${st.academicNumber}'
                            '${st.seatingNumber != null ? " • ${s.t("جلوس", "Seat")}: ${st.seatingNumber}" : ""}'
                            '${st.classSection != null ? " • ${st.classSection}" : ""}'
                            ' • ${st.enrollmentStatus}',
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: s.t('ملف الطالب 360', 'Student 360'),
                                icon: const Icon(Icons.open_in_new),
                                onPressed: () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => Student360Screen(
                                      institutionId: widget.institutionId,
                                      student: st,
                                    ),
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: s.edit,
                                icon: const Icon(Icons.edit_outlined),
                                onPressed: () =>
                                    unawaited(_showStudentDialog(classes: units, existing: st)),
                              ),
                              IconButton(
                                tooltip: st.isArchived
                                    ? s.t('استعادة', 'Restore')
                                    : s.t('أرشفة', 'Archive'),
                                icon: Icon(
                                  st.isArchived ? Icons.unarchive_outlined : Icons.archive_outlined,
                                  color: st.isArchived ? tokens.success : tokens.warning,
                                ),
                                onPressed: () => unawaited(
                                  ref.read(studentRepositoryProvider).setStudentEnrollmentStatus(
                                        studentId: st.id,
                                        enrollmentStatus: st.isArchived ? 'active' : 'archived',
                                      ),
                                ),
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
  }

  Widget _buildGuardiansTab(
    SeasStrings s,
    SeasTokens tokens,
    List<StudentEntity> students,
    List<GuardianEntity> guardians,
    List<StudentGuardianLinkEntity> links,
  ) {
    final studentById = <String, StudentEntity>{for (final st in students) st.id: st};
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(
              s.t('أولياء الأمور وارتباطاتهم بالطلاب', 'Guardians & Multi-Student Links'),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            Wrap(
              spacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () => unawaited(_showGuardianDialog()),
                  icon: const Icon(Icons.person_add_outlined),
                  label: Text(s.t('إضافة ولي أمر', 'Add Guardian')),
                ),
                OutlinedButton.icon(
                  onPressed: () => unawaited(
                    _showLinkStudentGuardianDialog(students: students, guardians: guardians),
                  ),
                  icon: const Icon(Icons.link),
                  label: Text(s.t('ربط طالب بولي أمر', 'Link Student')),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (guardians.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(s.t(
                  'لا يوجد أولياء أمور مسجلون بعد. أضف ولي أمر ثم اربطه بطالب واحد أو عدة طلاب.',
                  'No guardians registered yet.',
                )),
              ),
            ),
          )
        else
          for (final g in guardians)
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: tokens.subtleSurface,
                          foregroundColor: tokens.primaryNavy,
                          child: const Icon(Icons.family_restroom),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(g.fullName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                              Text(
                                '${g.phone ?? "-"} • ${g.email ?? "-"}',
                                style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () => unawaited(_showGuardianDialog(existing: g)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final lk in links.where((l) => l.guardianId == g.id))
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              InputChip(
                                avatar: const Icon(Icons.school, size: 15),
                                label: Text('${studentById[lk.studentId]?.fullName ?? lk.studentId} (${lk.relationshipType})'),
                                onDeleted: () => unawaited(ref.read(institutionalRepositoryProvider).removeStudentGuardianLink(lk.id)),
                              ),
                              IconButton(
                                tooltip: s.t('إصدار رمز تفعيل ولي الأمر لهذا الطالب', 'Issue guardian activation code for this student'),
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.key_outlined, size: 18),
                                onPressed: lk.canViewResults && studentById[lk.studentId] != null && g.isActive
                                    ? () => unawaited(_issueGuardianActivation(guardian: g, student: studentById[lk.studentId]!))
                                    : null,
                              ),
                            ],
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }
}
