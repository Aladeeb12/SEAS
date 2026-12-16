import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;

import '../../../../core/config/institution_terminology.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';

/// Admin-Only Institution Identity, Branding (Logo), Entity Type & Portal Configuration Screen.
class InstitutionSettingsScreen extends ConsumerStatefulWidget {
  final String institutionId;

  const InstitutionSettingsScreen({super.key, required this.institutionId});

  @override
  ConsumerState<InstitutionSettingsScreen> createState() => _InstitutionSettingsScreenState();
}

class _InstitutionSettingsScreenState extends ConsumerState<InstitutionSettingsScreen> {
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _codeCtrl = TextEditingController();
  final TextEditingController _yearCtrl = TextEditingController();
  final TextEditingController _phoneCtrl = TextEditingController();
  final TextEditingController _emailCtrl = TextEditingController();
  final TextEditingController _addressCtrl = TextEditingController();

  InstitutionCategory _category = InstitutionCategory.school;
  bool _portalEnabled = true;
  String? _logoBase64;
  bool _clearLogo = false;
  bool _initialized = false;
  bool _saving = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _codeCtrl.dispose();
    _yearCtrl.dispose();
    _phoneCtrl.dispose();
    _emailCtrl.dispose();
    _addressCtrl.dispose();
    super.dispose();
  }

  void _hydrateFromEntity(InstitutionEntity entity) {
    if (_initialized) return;
    _initialized = true;
    _nameCtrl.text = entity.name;
    _codeCtrl.text = entity.code;
    _yearCtrl.text = entity.academicYear ?? '';
    _phoneCtrl.text = entity.contactPhone ?? '';
    _emailCtrl.text = entity.contactEmail ?? '';
    _addressCtrl.text = entity.address ?? '';
    _category = InstitutionCategory.fromWire(entity.institutionType);
    _portalEnabled = entity.portalEnabled;
    _logoBase64 = entity.logoBase64;
  }

  Future<void> _pickLogoImage() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.image,
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;

    try {
      final pf = picked.files.single;
      Uint8List? raw = pf.bytes;
      if (raw == null && pf.path != null) {
        raw = await File(pf.path!).readAsBytes();
      }
      if (raw == null) return;

      final decoded = img.decodeImage(raw);
      if (decoded == null) {
        throw Exception('صيغة الصورة غير مدعومة.');
      }

      // Resize logo cleanly to max 256px for crisp PDF/UI rendering and lightweight Drift/Supabase sync
      final resized = (decoded.width > 256 || decoded.height > 256)
          ? img.copyResize(
              decoded,
              width: decoded.width >= decoded.height ? 256 : null,
              height: decoded.height > decoded.width ? 256 : null,
              interpolation: img.Interpolation.linear,
            )
          : decoded;

      final pngBytes = Uint8List.fromList(img.encodePng(resized));
      setState(() {
        _logoBase64 = base64Encode(pngBytes);
        _clearLogo = false;
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر معالجة الشعار: $e')),
        );
      }
    }
  }

  Future<void> _saveSettings() async {
    if (_nameCtrl.text.trim().isEmpty || _codeCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('يرجى إدخال اسم المؤسسة ورمز المؤسسة.')),
      );
      return;
    }

    setState(() => _saving = true);
    try {
      final saved = await ref.read(studentRepositoryProvider).upsertInstitution(
            id: widget.institutionId,
            code: _codeCtrl.text.trim(),
            name: _nameCtrl.text.trim(),
            institutionType: _category.wireValue,
            academicYear: _yearCtrl.text.trim().isEmpty ? null : _yearCtrl.text.trim(),
            logoBase64: _clearLogo ? null : _logoBase64,
            clearLogo: _clearLogo,
            contactPhone: _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
            contactEmail: _emailCtrl.text.trim().isEmpty ? null : _emailCtrl.text.trim(),
            address: _addressCtrl.text.trim().isEmpty ? null : _addressCtrl.text.trim(),
            portalEnabled: _portalEnabled,
          );

      await ref.read(authSessionProvider.notifier).updateSessionInstitutionMetadata(
            institutionCode: saved.code,
            institutionName: saved.name,
            institutionType: saved.institutionType,
          );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'تم حفظ هوية المؤسسة والشعار بنجاح (سيظهر الشعار تلقائياً على أوراق OMR وتقارير PDF) ✓',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر حفظ الإعدادات: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Uint8List? _decodeLogoPreview() {
    if (_logoBase64 == null || _clearLogo) return null;
    try {
      return base64Decode(_logoBase64!);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final studentRepo = ref.watch(studentRepositoryProvider);

    return StreamBuilder<InstitutionEntity?>(
      stream: studentRepo.watchInstitution(widget.institutionId),
      builder: (context, snapshot) {
        if (snapshot.hasData && snapshot.data != null) {
          _hydrateFromEntity(snapshot.data!);
        }
        final previewBytes = _decodeLogoPreview();
        final terms = InstitutionTerminology(_category);

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'إعدادات وهوية المؤسسة (صلاحية مدير النظام)',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: SeasTheme.navyPrimary,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'خصص اسم الجهة وشعارها الرسمي ونوعها التعليمي أو التدريبي لتكييف مصطلحات النظام وأوراق الاختبار المطبوعة تلقائياً.',
              style: TextStyle(fontSize: 12.5, color: Colors.black54),
            ),
            const SizedBox(height: 14),

            // Logo Branding Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Container(
                      width: 82,
                      height: 82,
                      decoration: BoxDecoration(
                        color: SeasTheme.surfaceLight,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFFCBD5E1)),
                      ),
                      child: previewBytes != null
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Image.memory(previewBytes, fit: BoxFit.contain),
                            )
                          : const Icon(Icons.image_outlined, size: 36, color: Colors.black38),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'الشعار الرسمي للمؤسسة',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'يُطبع تلقائياً على ترويسة أوراق الإجابة القياسية A4 PDF وكشوف الدرجات الرسمية وبوابة المتعلّم.',
                            style: TextStyle(fontSize: 12, color: Colors.black54),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed: () => unawaited(_pickLogoImage()),
                                icon: const Icon(Icons.upload, size: 18),
                                label: const Text('رفع / تغيير الشعار'),
                              ),
                              if (previewBytes != null)
                                OutlinedButton.icon(
                                  onPressed: () => setState(() {
                                    _logoBase64 = null;
                                    _clearLogo = true;
                                  }),
                                  icon: const Icon(Icons.delete_outline, size: 18, color: SeasTheme.dangerRed),
                                  label: const Text('إزالة الشعار'),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            // General Identity Form
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'البيانات الأساسية ونوع الجهة',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: SeasTheme.navyPrimary),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _nameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'اسم المؤسسة / الجهة التعليمية أو التدريبية',
                        prefixIcon: Icon(Icons.business),
                      ),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<InstitutionCategory>(
                      value: _category,
                      decoration: const InputDecoration(
                        labelText: 'نوع الجهة (يكيّف المصطلحات تلقائياً)',
                        prefixIcon: Icon(Icons.category_outlined),
                      ),
                      items: [
                        for (final cat in InstitutionCategory.values)
                          DropdownMenuItem<InstitutionCategory>(
                            value: cat,
                            child: Text(cat.labelAr),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _category = v);
                      },
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF0FDFA),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'معاينة المصطلحات النشطة: ${terms.learnerPluralAr} • ${terms.instructorLabelAr} • ${terms.unitLabelAr} • ${terms.subjectLabelAr} • ${terms.idNumberLabelAr}',
                        style: const TextStyle(fontSize: 12, color: SeasTheme.navyPrimary, fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        SizedBox(
                          width: 240,
                          child: TextField(
                            controller: _codeCtrl,
                            decoration: const InputDecoration(
                              labelText: 'رمز المؤسسة (لبوابة المتعلّم)',
                              prefixIcon: Icon(Icons.qr_code),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 240,
                          child: TextField(
                            controller: _yearCtrl,
                            decoration: const InputDecoration(
                              labelText: 'العام الدراسي / الفترة التدريبية',
                              prefixIcon: Icon(Icons.calendar_today_outlined),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 240,
                          child: TextField(
                            controller: _phoneCtrl,
                            keyboardType: TextInputType.phone,
                            decoration: const InputDecoration(
                              labelText: 'رقم التواصل الرسمي',
                              prefixIcon: Icon(Icons.phone_outlined),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 240,
                          child: TextField(
                            controller: _emailCtrl,
                            keyboardType: TextInputType.emailAddress,
                            decoration: const InputDecoration(
                              labelText: 'البريد الإلكتروني الرسمي',
                              prefixIcon: Icon(Icons.email_outlined),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _addressCtrl,
                      decoration: const InputDecoration(
                        labelText: 'العنوان / المدينة (اختياري)',
                        prefixIcon: Icon(Icons.location_on_outlined),
                      ),
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('تفعيل بوابة المتعلّم وولي الأمر (عرض النتائج فقط)'),
                      subtitle: const Text(
                        'عند التفعيل يتمكن المتعلّم أو ولي الأمر من الاستعلام عن درجات الاختبارات المنشورة باستخدام رمز المؤسسة والرقم التعريفي.',
                      ),
                      value: _portalEnabled,
                      onChanged: (v) => setState(() => _portalEnabled = v),
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: _saving ? null : () => unawaited(_saveSettings()),
                      icon: const Icon(Icons.save_outlined),
                      label: Text(_saving ? 'جاري الحفظ...' : 'حفظ إعدادات المؤسسة والهوية'),
                      style: FilledButton.styleFrom(
                        backgroundColor: SeasTheme.navyPrimary,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
