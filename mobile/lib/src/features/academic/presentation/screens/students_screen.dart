import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/config/institution_terminology.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../reports/data/exporters/offline_xlsx_gradebook_exporter.dart';
import '../../domain/entities/student_entity.dart';

/// Offline-First Learners Management Screen (Add, Edit, Search, Soft-Delete, Bulk CSV Import).
class StudentsScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final InstitutionTerminology terminology;

  const StudentsScreen({
    super.key,
    required this.institutionId,
    this.terminology = const InstitutionTerminology(InstitutionCategory.school),
  });

  @override
  ConsumerState<StudentsScreen> createState() => _StudentsScreenState();
}

class _StudentsScreenState extends ConsumerState<StudentsScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  bool _importing = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _showStudentDialog({StudentEntity? existing}) async {
    final codeCtrl = TextEditingController(text: existing?.academicNumber ?? '');
    final nameCtrl = TextEditingController(text: existing?.fullName ?? '');
    final sectionCtrl = TextEditingController(text: existing?.classSection ?? '');
    final phoneCtrl = TextEditingController(text: existing?.guardianPhone ?? '');

    final terms = widget.terminology;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          existing == null
              ? 'إضافة ${terms.learnerSingularAr} جديد (أوفلاين)'
              : 'تعديل بيانات ${terms.learnerSingularAr}',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: codeCtrl,
                decoration: InputDecoration(labelText: '${terms.idNumberLabelAr} (مثال: 240918)'),
                keyboardType: TextInputType.number,
              ),
              const SizedBox(height: 10),
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(labelText: 'الاسم الكامل (${terms.learnerSingularAr})'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: sectionCtrl,
                decoration: InputDecoration(labelText: '${terms.unitLabelAr} (اختياري)'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: phoneCtrl,
                decoration: InputDecoration(labelText: terms.guardianContactLabelAr),
                keyboardType: TextInputType.phone,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () async {
              if (codeCtrl.text.trim().isEmpty || nameCtrl.text.trim().isEmpty) return;
              await ref.read(studentRepositoryProvider).upsertStudent(
                    id: existing?.id,
                    institutionId: widget.institutionId,
                    academicNumber: codeCtrl.text.trim(),
                    fullName: nameCtrl.text.trim(),
                    classSection: sectionCtrl.text.trim().isEmpty ? null : sectionCtrl.text.trim(),
                    guardianPhone: phoneCtrl.text.trim().isEmpty ? null : phoneCtrl.text.trim(),
                  );
              if (ctx.mounted) Navigator.of(ctx).pop(true);
            },
            child: const Text('حفظ محلياً'),
          ),
        ],
      ),
    );

    codeCtrl.dispose();
    nameCtrl.dispose();
    sectionCtrl.dispose();
    phoneCtrl.dispose();

    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حفظ بيانات الطالب في قاعدة البيانات المحلية وجدولتها للمزامنة ✓')),
      );
    }
  }

  Future<void> _importCsvRoster() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['csv', 'txt'],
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
      if (bytes == null) return;

      final rows = OfflineXlsxGradebookExporter.parseStudentsCsv(bytes);
      final repo = ref.read(studentRepositoryProvider);
      for (final row in rows) {
        await repo.upsertStudent(
          institutionId: widget.institutionId,
          academicNumber: row.academicNumber,
          fullName: row.fullName,
          classSection: row.classSection,
          guardianPhone: row.guardianPhone,
        );
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تم استيراد ${rows.length} طالب بنجاح وحفظهم في Drift ✓')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر استيراد الملف: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _exportCsvTemplate() async {
    try {
      final bytes = OfflineXlsxGradebookExporter.buildStudentImportCsvTemplate();
      final savePath = await FilePicker.platform.saveFile(
        dialogTitle: 'حفظ قالب استيراد الطلاب CSV',
        fileName: 'seas_students_template.csv',
        bytes: bytes,
      );
      if (savePath != null && !Platform.isAndroid && !Platform.isIOS) {
        await File(savePath).writeAsBytes(bytes);
      }
      if (mounted && savePath != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تم حفظ قالب استيراد الطلاب في: $savePath')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر حفظ القالب: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(studentRepositoryProvider);

    return StreamBuilder<List<StudentEntity>>(
      stream: repo.watchStudents(widget.institutionId),
      builder: (context, snapshot) {
        final allStudents = snapshot.data ?? const <StudentEntity>[];
        final filtered = _query.isEmpty
            ? allStudents
            : allStudents.where((s) {
                final q = _query.toLowerCase();
                return s.fullName.toLowerCase().contains(q) ||
                    s.academicNumber.toLowerCase().contains(q) ||
                    (s.classSection?.toLowerCase().contains(q) ?? false);
              }).toList();

        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'سجل ${widget.terminology.learnerPluralAr} (${allStudents.length})',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: SeasTheme.navyPrimary,
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _exportCsvTemplate,
                        icon: const Icon(Icons.download, size: 18),
                        label: const Text('قالب CSV'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _importing ? null : _importCsvRoster,
                        icon: const Icon(Icons.upload_file, size: 18),
                        label: Text(_importing ? 'جاري الاستيراد...' : 'استيراد CSV'),
                      ),
                      FilledButton.icon(
                        onPressed: () => unawaited(_showStudentDialog()),
                        icon: const Icon(Icons.person_add, size: 18),
                        label: Text('إضافة ${widget.terminology.learnerSingularAr}'),
                        style: FilledButton.styleFrom(backgroundColor: SeasTheme.navyPrimary),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _searchCtrl,
                decoration: InputDecoration(
                  hintText:
                      'ابحث بالاسم أو ${widget.terminology.idNumberLabelAr} أو ${widget.terminology.unitLabelAr}...',
                  prefixIcon: const Icon(Icons.search),
                ),
                onChanged: (v) => setState(() => _query = v.trim()),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: filtered.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.groups_outlined, size: 56, color: SeasTheme.tealSecondary),
                            const SizedBox(height: 10),
                            const Text(
                              'لا يوجد طلاب مسجلون بعد',
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'أضف طلابك يدوياً أو استوردهم من ملف CSV للعمل 100% أوفلاين.',
                              style: TextStyle(color: Colors.black54),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              onPressed: () => unawaited(_showStudentDialog()),
                              icon: const Icon(Icons.person_add),
                              label: const Text('إضافة أول طالب'),
                            ),
                          ],
                        ),
                      )
                    : ListView.separated(
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (context, idx) {
                          final student = filtered[idx];
                          return Card(
                            child: ListTile(
                              leading: CircleAvatar(
                                backgroundColor: SeasTheme.navyPrimary,
                                foregroundColor: Colors.white,
                                child: Text(
                                  student.fullName.isNotEmpty ? student.fullName[0] : 'ط',
                                  style: const TextStyle(fontWeight: FontWeight.bold),
                                ),
                              ),
                              title: Text(
                                student.fullName,
                                style: const TextStyle(fontWeight: FontWeight.bold),
                              ),
                              subtitle: Text(
                                '${widget.terminology.idNumberLabelAr}: ${student.academicNumber}'
                                '${student.classSection != null ? ' • ${student.classSection}' : ''}',
                              ),
                              trailing: Wrap(
                                spacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Icon(
                                    student.syncStatus == 'synced'
                                        ? Icons.cloud_done
                                        : Icons.cloud_upload_outlined,
                                    size: 18,
                                    color: student.syncStatus == 'synced'
                                        ? SeasTheme.successGreen
                                        : SeasTheme.warningAmber,
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.edit_outlined),
                                    tooltip: 'تعديل',
                                    onPressed: () => unawaited(_showStudentDialog(existing: student)),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.delete_outline, color: SeasTheme.dangerRed),
                                    tooltip: 'حذف',
                                    onPressed: () => unawaited(repo.softDeleteStudent(student.id)),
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
  }
}
