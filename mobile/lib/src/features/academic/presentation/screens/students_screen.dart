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
import '../../../reports/data/exporters/offline_xlsx_gradebook_exporter.dart';
import '../../domain/entities/institutional_entities.dart';
import '../../domain/entities/student_entity.dart';
import 'student_360_screen.dart';

/// Phase 3 Unified **Students & Guardians Management** Screen:
/// - Tab 1: Students (Add, Edit, Seating Number, Class Assignment, Archive/Restore, QR ID, Bulk CSV Import)
/// - Tab 2: Guardians & Multi-Student Links (M:N relationships with per-link result/schedule/announcement permissions)
class StudentsScreen extends ConsumerStatefulWidget {
  final String institutionId;

  const StudentsScreen({
    super.key,
    required this.institutionId,
  });

  @override
  ConsumerState<StudentsScreen> createState() => _StudentsScreenState();
}

class _StudentsScreenState extends ConsumerState<StudentsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  String _statusFilter = 'all'; // all | active | archived
  String _unitFilterId = 'ALL'; // ALL or AcademicUnit.id (stage, grade, or section)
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
    final existingStudents = existing == null
        ? await ref.read(studentRepositoryProvider).watchStudents(widget.institutionId, includeArchived: true).first
        : const <StudentEntity>[];
    final academicYears = existing == null
        ? await ref.read(institutionalRepositoryProvider).watchAcademicYears(widget.institutionId).first
        : const <AcademicYearEntity>[];
    if (!mounted) return;

    // Auto-suggest next clean sequential academic number (fully editable by user)
    String suggestedCode = existing?.academicNumber ?? '';
    if (existing == null) {
      final yearPrefix = (DateTime.now().year % 100).toString().padLeft(2, '0');
      var maxSeq = 0;
      for (final st in existingStudents) {
        final digits = st.academicNumber.replaceAll(RegExp(r'[^0-9]'), '');
        if (digits.startsWith(yearPrefix) && digits.length >= 6) {
          final parsed = int.tryParse(digits.substring(2));
          if (parsed != null && parsed > maxSeq) maxSeq = parsed;
        }
      }
      final nextSeq = (maxSeq > 0 ? maxSeq : existingStudents.length) + 1;
      suggestedCode = '$yearPrefix${nextSeq.toString().padLeft(4, '0')}';
    }

    final codeCtrl = TextEditingController(text: suggestedCode);
    final seatCtrl = TextEditingController(text: existing?.seatingNumber ?? '');
    final nameCtrl = TextEditingController(text: existing?.fullName ?? '');
    final sectionCtrl = TextEditingController(text: existing?.classSection ?? '');
    final phoneCtrl = TextEditingController(text: existing?.guardianPhone ?? '');
    final guardianNameCtrl = TextEditingController();
    final guardianEmailCtrl = TextEditingController();
    final initialFeeCtrl = TextEditingController();
    var guardianRelation = 'father';
    var autoLinkGuardian = false;
    var addInitialFee = false;
    var initialFeeExempt = false;
    var feeCurrency = 'YER';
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
                    controller: nameCtrl,
                    decoration: InputDecoration(labelText: s.t('الاسم الكامل للطالب *', 'Student Full Name *')),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: codeCtrl,
                          decoration: InputDecoration(
                            labelText: s.t('الرقم الأكاديمي (تلقائي قابل للتعديل) *', 'Academic Number (Auto) *'),
                          ),
                          keyboardType: TextInputType.number,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: seatCtrl,
                          decoration: InputDecoration(
                            labelText: s.t('رقم الجلوس (اختياري)', 'Seat No. (optional)'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (classes.isNotEmpty)
                    SeasSearchableSelect<String?>(
                      labelText: s.t('الفصل / الشعبة (بحث بالكتابة)', 'Class / Section (Type to search)'),
                      value: classes.any((u) => u.id == selectedUnitId) ? selectedUnitId : null,
                      options: [
                        SeasSelectOption<String?>(
                          value: null,
                          label: s.t('غير معيّن', 'Unassigned'),
                          icon: Icons.help_outline_rounded,
                        ),
                        for (final c in classes)
                          SeasSelectOption<String?>(
                            value: c.id,
                            label: c.name,
                            subtitle: c.levelLabelAr,
                            searchKeywords: c.code,
                            icon: c.unitLevel == 'section'
                                ? Icons.meeting_room_outlined
                                : Icons.layers_outlined,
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
                      labelText: s.t('جوال ولي الأمر (اختياري — يطابق تلقائياً)', 'Guardian Phone (optional)'),
                    ),
                    keyboardType: TextInputType.phone,
                  ),
                  if (existing == null) ...[
                    const SizedBox(height: 8),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        s.t('إضافة تفاصيل ولي الأمر الآن (اختياري)', 'Add Guardian Details Now (optional)'),
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        s.t('يربط تلقائياً برقم الجوال دون تكرار حتى إن لم تُفتح التفاصيل.',
                            'Phone number auto-links to existing guardian even if collapsed.'),
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      value: autoLinkGuardian,
                      onChanged: (v) => setDialogState(() => autoLinkGuardian = v),
                    ),
                    if (autoLinkGuardian) ...[
                      TextField(
                        controller: guardianNameCtrl,
                        decoration: InputDecoration(
                          labelText: s.t('اسم ولي الأمر', 'Guardian Full Name'),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: guardianEmailCtrl,
                              keyboardType: TextInputType.emailAddress,
                              decoration: InputDecoration(
                                labelText: s.t('البريد (اختياري)', 'Email (optional)'),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              isExpanded: true,
                              value: guardianRelation,
                              decoration: InputDecoration(labelText: s.t('صلة القرابة', 'Relation')),
                              items: [
                                DropdownMenuItem<String>(value: 'father', child: Text(s.t('الأب', 'Father'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                                DropdownMenuItem<String>(value: 'mother', child: Text(s.t('الأم', 'Mother'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                                DropdownMenuItem<String>(value: 'parent', child: Text(s.t('ولي أمر', 'Parent'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                                DropdownMenuItem<String>(value: 'legal_guardian', child: Text(s.t('وصي شرعي', 'Guardian'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                              ],
                              onChanged: (v) {
                                if (v != null) setDialogState(() => guardianRelation = v);
                              },
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (academicYears.isNotEmpty) ...[
                      const Divider(height: 16),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          s.t('تسجيل رسوم دراسية مبدئية للطالب (اختياري)', 'Add Initial Tuition Fee (optional)'),
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          s.t('يفتح حساب الرسوم للطالب مباشرة دون الحاجة للدخول لشاشة الرسوم.',
                              'Optionally sets up the student tuition balance immediately.'),
                          style: const TextStyle(fontSize: 11.5),
                        ),
                        value: addInitialFee,
                        onChanged: (v) => setDialogState(() => addInitialFee = v),
                      ),
                      if (addInitialFee) ...[
                        Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: TextField(
                                controller: initialFeeCtrl,
                                enabled: !initialFeeExempt,
                                keyboardType: TextInputType.number,
                                decoration: InputDecoration(
                                  labelText: s.t('مبلغ الرسوم المبدئي', 'Initial Fee Amount'),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: DropdownButtonFormField<String>(
                                isExpanded: true,
                                value: feeCurrency,
                                decoration: InputDecoration(labelText: s.t('العملة', 'Currency')),
                                items: const [
                                  DropdownMenuItem<String>(value: 'YER', child: Text('YER', maxLines: 1, overflow: TextOverflow.ellipsis)),
                                  DropdownMenuItem<String>(value: 'SAR', child: Text('SAR', maxLines: 1, overflow: TextOverflow.ellipsis)),
                                  DropdownMenuItem<String>(value: 'USD', child: Text('USD', maxLines: 1, overflow: TextOverflow.ellipsis)),
                                ],
                                onChanged: (v) {
                                  if (v != null) setDialogState(() => feeCurrency = v);
                                },
                              ),
                            ),
                          ],
                        ),
                        CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          value: initialFeeExempt,
                          title: Text(s.t('إعفاء كامل من الرسوم', 'Full Fee Exemption')),
                          onChanged: (v) => setDialogState(() => initialFeeExempt = v ?? false),
                        ),
                      ],
                    ],
                  ] else ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: status,
                      decoration: InputDecoration(labelText: s.t('حالة القيد', 'Enrollment Status')),
                      items: [
                        DropdownMenuItem<String>(value: 'active', child: Text(s.t('نشط', 'Active'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        DropdownMenuItem<String>(value: 'archived', child: Text(s.t('مؤرشف', 'Archived'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        DropdownMenuItem<String>(value: 'transferred', child: Text(s.t('منقول', 'Transferred'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        DropdownMenuItem<String>(value: 'graduated', child: Text(s.t('متخرج', 'Graduated'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      ],
                      onChanged: (v) {
                        if (v != null) setDialogState(() => status = v);
                      },
                    ),
                  ],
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
                      enrollmentStatus: existing == null ? 'active' : status,
                    );
                final shouldLinkGuardian = existing == null &&
                    (phoneCtrl.text.trim().isNotEmpty ||
                        guardianEmailCtrl.text.trim().isNotEmpty ||
                        guardianNameCtrl.text.trim().isNotEmpty);
                if (shouldLinkGuardian) {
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
                if (existing == null && addInitialFee && academicYears.isNotEmpty) {
                  final feeAmt = initialFeeExempt ? 0.0 : (double.tryParse(initialFeeCtrl.text.trim()) ?? 0.0);
                  if (initialFeeExempt || feeAmt > 0) {
                    final activeYear =
                        academicYears.firstWhere((y) => y.isCurrent, orElse: () => academicYears.first);
                    await ref.read(pilotOperationsRepositoryProvider).upsertStudentFeeAccount(
                          institutionId: widget.institutionId,
                          studentId: savedStudent.id,
                          academicYearId: activeYear.id,
                          currencyCode: feeCurrency,
                          addChargeAmount: feeAmt,
                          isExempted: initialFeeExempt ? true : null,
                          exemptionReason: initialFeeExempt ? 'إعفاء عند التسجيل' : null,
                          actorUserId: 'admin',
                        );
                    linkFeedback = s.t(
                      'تم حفظ الطالب وتسجيل حساب الرسوم الدراسية بنجاح ✓',
                      'Student saved with tuition fee account ✓',
                    );
                  }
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
    initialFeeCtrl.dispose();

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
                decoration: InputDecoration(labelText: s.t('رقم الجوال', 'Phone')),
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
              if (nameCtrl.text.trim().isEmpty) return;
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
                  SeasSearchableSelect<String>(
                    labelText: s.t('ولي الأمر * (ابحث بالاسم أو الجوال أو البريد)', 'Guardian * (Search by name/phone)'),
                    searchHintText: s.t('اكتب اسم ولي الأمر أو رقم جواله...', 'Type guardian name or phone...'),
                    value: selectedGuardianId,
                    prefixIcon: Icons.family_restroom_outlined,
                    options: [
                      for (final g in guardians)
                        SeasSelectOption<String>(
                          value: g.id,
                          label: g.fullName,
                          subtitle: [
                            if (g.phone != null && g.phone!.isNotEmpty) g.phone!,
                            if (g.email != null && g.email!.isNotEmpty) g.email!,
                          ].join(' • '),
                          searchKeywords: '${g.phone ?? ""} ${g.email ?? ""}',
                          icon: Icons.person_outline_rounded,
                        ),
                    ],
                    onChanged: (v) => setDialogState(() => selectedGuardianId = v),
                  ),
                  const SizedBox(height: 10),
                  SeasSearchableSelect<String>(
                    labelText: s.t('الطالب * (ابحث بالاسم أو الرقم الأكاديمي أو الصف)', 'Student * (Search by name/ID/class)'),
                    searchHintText: s.t('اكتب اسم الطالب أو رقمه الأكاديمي أو فصله...', 'Type student name, ID, or class...'),
                    value: selectedStudentId,
                    prefixIcon: Icons.school_outlined,
                    options: [
                      for (final st in students)
                        SeasSelectOption<String>(
                          value: st.id,
                          label: '${st.fullName} (${st.academicNumber})',
                          subtitle: st.classSection,
                          searchKeywords: '${st.academicNumber} ${st.classSection ?? ""} ${st.guardianPhone ?? ""}',
                          icon: Icons.badge_outlined,
                        ),
                    ],
                    onChanged: (v) => setDialogState(() => selectedStudentId = v),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    value: relationship,
                    decoration: InputDecoration(labelText: s.t('صلة القرابة', 'Relationship')),
                    items: [
                      DropdownMenuItem<String>(value: 'father', child: Text(s.t('الأب', 'Father'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem<String>(value: 'mother', child: Text(s.t('الأم', 'Mother'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem<String>(value: 'parent', child: Text(s.t('ولي أمر', 'Parent'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem<String>(value: 'legal_guardian', child: Text(s.t('وصي شرعي', 'Legal Guardian'), maxLines: 1, overflow: TextOverflow.ellipsis)),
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

  Future<void> _downloadStudentExcelTemplate() async {
    final s = SeasStrings.of(context);
    try {
      final bytes = OfflineXlsxGradebookExporter.exportStudentsTemplateXlsx();
      final savePath = await FilePicker.platform.saveFile(
        dialogTitle: s.t('حفظ قالب Excel للطلاب (.xlsx)', 'Save Students Excel Template (.xlsx)'),
        fileName: 'SEAS_OMR_Students_Template.xlsx',
        bytes: bytes,
      );
      if (savePath != null && !Platform.isAndroid && !Platform.isIOS) {
        final normalized = savePath.toLowerCase().endsWith('.xlsx') ? savePath : '$savePath.xlsx';
        await File(normalized).writeAsBytes(bytes);
      }
      if (mounted && savePath != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.t('تم حفظ قالب Excel للطلاب بنجاح ✓', 'Students Excel template saved ✓'))),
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

  Future<void> _importCsvRoster({required List<AcademicUnitEntity> units}) async {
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

      final rows = OfflineXlsxGradebookExporter.parseStudentsFile(bytes);
      if (rows.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(s.t(
                'لم يتم العثور على صفوف طلاب صالحة. استخدم قالب Excel الجاهز (الأعمدة: الرقم الأكاديمي، اسم الطالب، الصف/الشعبة، جوال ولي الأمر).',
                'No valid student rows found. Use the Excel template (ID, Name, Class, Phone).',
              )),
            ),
          );
        }
        return;
      }

      final unitByNormalizedName = <String, AcademicUnitEntity>{
        for (final u in units.where((u) => u.unitLevel != 'stage')) u.name.trim().toLowerCase(): u,
      };
      final repo = ref.read(studentRepositoryProvider);
      var imported = 0;
      for (final r in rows) {
        if (r.academicNumber.isEmpty || r.fullName.isEmpty) continue;
        final matchedUnit = r.classSection != null
            ? unitByNormalizedName[r.classSection!.trim().toLowerCase()]
            : null;
        await repo.upsertStudent(
          institutionId: widget.institutionId,
          academicNumber: r.academicNumber,
          fullName: r.fullName,
          academicUnitId: matchedUnit?.id,
          classSection: matchedUnit?.name ?? r.classSection,
          guardianPhone: r.guardianPhone,
        );
        imported++;
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.t('تم استيراد $imported طالباً بنجاح بدون أي أخطاء ترميز ✓', 'Imported $imported students cleanly ✓'))),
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
    // Expand selected Stage or Grade to include all child Grade/Section IDs!
    Set<String>? matchedUnitIds;
    if (_unitFilterId != 'ALL' && units.any((u) => u.id == _unitFilterId)) {
      matchedUnitIds = <String>{_unitFilterId};
      var added = true;
      while (added) {
        added = false;
        for (final u in units) {
          if (u.parentId != null && matchedUnitIds.contains(u.parentId) && !matchedUnitIds.contains(u.id)) {
            matchedUnitIds.add(u.id);
            added = true;
          }
        }
      }
    }

    final filtered = allStudents.where((st) {
      if (_statusFilter == 'active' && st.enrollmentStatus != 'active') return false;
      if (_statusFilter == 'archived' && st.enrollmentStatus != 'archived') return false;
      if (matchedUnitIds != null) {
        final byIdMatch = st.academicUnitId != null && matchedUnitIds.contains(st.academicUnitId);
        final byNameMatch = st.classSection != null &&
            units.any((u) => matchedUnitIds!.contains(u.id) && u.name == st.classSection);
        if (!byIdMatch && !byNameMatch) return false;
      }
      if (_query.isEmpty) return true;
      final q = _query.toLowerCase();
      return st.fullName.toLowerCase().contains(q) ||
          st.academicNumber.toLowerCase().contains(q) ||
          (st.seatingNumber ?? '').toLowerCase().contains(q) ||
          (st.classSection ?? '').toLowerCase().contains(q);
    }).toList();

    final filterableUnits = <AcademicUnitEntity>[];
    final stages = units.where((u) => u.unitLevel == 'stage').toList();
    final grades = units.where((u) => u.unitLevel == 'class' || u.unitLevel == 'level').toList();
    final sections = units.where((u) => u.unitLevel == 'section').toList();
    for (final st in stages) {
      filterableUnits.add(st);
      for (final g in grades.where((g) => g.parentId == st.id)) {
        filterableUnits.add(g);
        filterableUnits.addAll(sections.where((sc) => sc.parentId == g.id));
      }
    }
    for (final u in units) {
      if (!filterableUnits.any((x) => x.id == u.id)) {
        filterableUnits.add(u);
      }
    }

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
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: Text(s.t('الكل (${allStudents.length})', 'All (${allStudents.length})')),
                    selected: _statusFilter == 'all',
                    onSelected: (_) => setState(() => _statusFilter = 'all'),
                  ),
                  ChoiceChip(
                    label: Text(s.t('نشط', 'Active')),
                    selected: _statusFilter == 'active',
                    onSelected: (_) => setState(() => _statusFilter = 'active'),
                  ),
                  ChoiceChip(
                    label: Text(s.t('مؤرشف', 'Archived')),
                    selected: _statusFilter == 'archived',
                    onSelected: (_) => setState(() => _statusFilter = 'archived'),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => unawaited(_downloadStudentExcelTemplate()),
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: Text(s.t('قالب Excel', 'Excel Template')),
                  ),
                  OutlinedButton.icon(
                    onPressed: _importing ? null : () => unawaited(_importCsvRoster(units: units)),
                    icon: const Icon(Icons.upload_file_outlined, size: 18),
                    label: Text(_importing ? '...' : s.t('استيراد Excel / CSV', 'Import Excel / CSV')),
                  ),
                  FilledButton.icon(
                    onPressed: () => unawaited(_showStudentDialog(classes: units.where((u) => u.unitLevel != 'stage').toList())),
                    icon: const Icon(Icons.person_add_alt_1),
                    label: Text(s.t('إضافة طالب', 'Add Student')),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              SizedBox(
                width: 300,
                child: TextField(
                  controller: _searchCtrl,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: s.t('ابحث بالاسم أو الرقم الأكاديمي أو رقم الجلوس...', 'Search by name, ID, or seat...'),
                    prefixIcon: const Icon(Icons.search),
                  ),
                  onChanged: (v) => setState(() => _query = v.trim()),
                ),
              ),
              if (filterableUnits.isNotEmpty)
                SizedBox(
                  width: 260,
                  child: DropdownButtonFormField<String>(
                    value: (_unitFilterId == 'ALL' || filterableUnits.any((u) => u.id == _unitFilterId))
                        ? _unitFilterId
                        : 'ALL',
                    isDense: true,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: s.t('تصفية حسب المرحلة / الصف / الشعبة', 'Filter by Stage / Grade / Section'),
                    ),
                    items: [
                      DropdownMenuItem<String>(value: 'ALL', child: Text(s.t('جميع المراحل والصفوف', 'All Stages & Grades'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      for (final u in filterableUnits)
                        DropdownMenuItem<String>(
                          value: u.id,
                          child: Text(
                            u.unitLevel == 'stage'
                                ? '🏛 ${u.name}'
                                : (u.unitLevel == 'section' ? '    • ${u.name}' : '  └─ ${u.name}'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _unitFilterId = v);
                    },
                  ),
                ),
            ],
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
                          InputChip(
                            avatar: const Icon(Icons.school, size: 15),
                            label: Text(
                              '${studentById[lk.studentId]?.fullName ?? lk.studentId} (${lk.relationshipType})',
                            ),
                            onDeleted: () => unawaited(
                              ref.read(institutionalRepositoryProvider).removeStudentGuardianLink(lk.id),
                            ),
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
