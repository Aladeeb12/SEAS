import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;

import '../../../../core/config/institution_category.dart';
import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';

/// Institution Administrator Configuration, Branding Logo & Portal Settings Screen.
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
  String _defaultLocale = 'ar';
  bool _portalEnabled = true;
  bool _feesEnabled = false;
  String _feeAdmissionPolicy = 'allow';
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
    _defaultLocale = entity.defaultLocale;
    _portalEnabled = entity.portalEnabled;
    _feesEnabled = entity.feesEnabled;
    _feeAdmissionPolicy = entity.feeAdmissionPolicy;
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
    final s = SeasStrings.of(context);
    if (_nameCtrl.text.trim().isEmpty || _codeCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.t('يرجى إدخال اسم المؤسسة ورمز المؤسسة.', 'Institution name and code are required.')),
        ),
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
            defaultLocale: _defaultLocale,
            contactPhone: _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
            contactEmail: _emailCtrl.text.trim().isEmpty ? null : _emailCtrl.text.trim(),
            address: _addressCtrl.text.trim().isEmpty ? null : _addressCtrl.text.trim(),
            portalEnabled: _portalEnabled,
            feesEnabled: _feesEnabled,
            feeAdmissionPolicy: _feeAdmissionPolicy,
          );

      await ref.read(authSessionProvider.notifier).updateSessionInstitutionMetadata(
            institutionCode: saved.code,
            institutionName: saved.name,
            institutionType: saved.institutionType,
          );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.t(
              'تم حفظ هوية المؤسسة والشعار بنجاح ✓',
              'Institution profile & branding saved ✓',
            )),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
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
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final studentRepo = ref.watch(studentRepositoryProvider);

    return StreamBuilder<InstitutionEntity?>(
      stream: studentRepo.watchInstitution(widget.institutionId),
      builder: (context, snapshot) {
        if (snapshot.hasData && snapshot.data != null) {
          _hydrateFromEntity(snapshot.data!);
        }
        final previewBytes = _decodeLogoPreview();
        final subStatus = snapshot.data?.subscriptionStatus ?? 'active';

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.t('إعدادات وهوية المؤسسة', 'Institution Profile & Branding'),
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        s.t(
                          'إدارة شعار المؤسسة وبياناتها الرسمية وبوابة الطالب وولي الأمر.',
                          'Configure official branding, contact info, and Student & Guardian portal settings.',
                        ),
                        style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                      ),
                    ],
                  ),
                ),
                Chip(
                  avatar: Icon(Icons.verified_outlined, size: 16, color: tokens.tealAccent),
                  label: Text('${s.t("الاشتراك", "Plan")}: ${subStatus.toUpperCase()}'),
                ),
              ],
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
                        color: tokens.subtleSurface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: tokens.cardBorder),
                      ),
                      child: previewBytes != null
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Image.memory(previewBytes, fit: BoxFit.contain),
                            )
                          : const Icon(Icons.image_outlined, size: 36),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.t('الشعار الرسمي للمؤسسة', 'Official Institution Logo'),
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            s.t(
                              'يُعتمد تلقائياً في ترويسات أوراق الأسئلة وأوراق الإجابة وتقارير PDF وبوابة الطالب وولي الأمر.',
                              'Automatically displayed on exam papers, OMR sheets, PDF reports, and Student & Guardian portal.',
                            ),
                            style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed: () => unawaited(_pickLogoImage()),
                                icon: const Icon(Icons.upload, size: 18),
                                label: Text(s.t('رفع / تغيير الشعار', 'Upload / Change Logo')),
                              ),
                              if (previewBytes != null)
                                OutlinedButton.icon(
                                  onPressed: () => setState(() {
                                    _logoBase64 = null;
                                    _clearLogo = true;
                                  }),
                                  icon: Icon(Icons.delete_outline, size: 18, color: tokens.danger),
                                  label: Text(s.t('إزالة الشعار', 'Remove Logo')),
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
                    TextField(
                      controller: _nameCtrl,
                      decoration: InputDecoration(
                        labelText: s.t('اسم المؤسسة التعليمية', 'Institution Name'),
                        prefixIcon: const Icon(Icons.business),
                      ),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<InstitutionCategory>(
                      value: _category,
                      decoration: InputDecoration(
                        labelText: s.t('تصنيف المؤسسة', 'Institution Category'),
                        prefixIcon: const Icon(Icons.category_outlined),
                      ),
                      items: [
                        for (final cat in InstitutionCategory.values)
                          DropdownMenuItem<InstitutionCategory>(
                            value: cat,
                            child: Text(s.isArabic ? cat.labelAr : cat.labelEn),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _category = v);
                      },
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
                            decoration: InputDecoration(
                              labelText: s.t('رمز المؤسسة الفريد', 'Unique Institution Code'),
                              prefixIcon: const Icon(Icons.qr_code),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 240,
                          child: DropdownButtonFormField<String>(
                            value: _defaultLocale,
                            decoration: InputDecoration(
                              labelText: s.t('اللغة الافتراضية', 'Default Language'),
                              prefixIcon: const Icon(Icons.translate),
                            ),
                            items: const [
                              DropdownMenuItem<String>(value: 'ar', child: Text('العربية (RTL)')),
                              DropdownMenuItem<String>(value: 'en', child: Text('English (LTR)')),
                            ],
                            onChanged: (v) {
                              if (v != null) setState(() => _defaultLocale = v);
                            },
                          ),
                        ),
                        SizedBox(
                          width: 240,
                          child: TextField(
                            controller: _yearCtrl,
                            decoration: InputDecoration(
                              labelText: s.t('العام الدراسي الحالي', 'Current Academic Year'),
                              prefixIcon: const Icon(Icons.calendar_today_outlined),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 240,
                          child: TextField(
                            controller: _phoneCtrl,
                            keyboardType: TextInputType.phone,
                            decoration: InputDecoration(
                              labelText: s.t('رقم التواصل الرسمي', 'Official Phone'),
                              prefixIcon: const Icon(Icons.phone_outlined),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 240,
                          child: TextField(
                            controller: _emailCtrl,
                            keyboardType: TextInputType.emailAddress,
                            decoration: InputDecoration(
                              labelText: s.t('البريد الإلكتروني الرسمي', 'Official Email'),
                              prefixIcon: const Icon(Icons.email_outlined),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _addressCtrl,
                      decoration: InputDecoration(
                        labelText: s.t('العنوان / المدينة', 'Address / City'),
                        prefixIcon: const Icon(Icons.location_on_outlined),
                      ),
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(s.t('تفعيل بوابة الطالب وولي الأمر', 'Enable Student & Guardian Portal')),
                      subtitle: Text(s.t(
                        'تتيح للطالب وولي الأمر بعد تسجيل الدخول الموثّق عرض النتائج المنشورة والمعتمدة وجدول الاختبارات والإعلانات فقط.',
                        'Allows authenticated Students and Guardians to view published approved results, schedules, and announcements.',
                      )),
                      value: _portalEnabled,
                      onChanged: (v) => setState(() => _portalEnabled = v),
                    ),
                    const Divider(height: 24),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(s.t('تفعيل الرسوم الدراسية', 'Enable Institution Fees')),
                      subtitle: Text(s.t(
                        'عند التعطيل لا تُفرض قواعد الرسوم على قبول الطالب أو حضوره. يحتفظ النظام بكل السجلات والمدفوعات السابقة.',
                        'When disabled, fee admission and attendance restrictions are inactive. Existing fee history is retained.',
                      )),
                      value: _feesEnabled,
                      onChanged: (v) => setState(() {
                        _feesEnabled = v;
                        if (!v) _feeAdmissionPolicy = 'allow';
                      }),
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      value: _feeAdmissionPolicy,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: s.t('سياسة الرسوم والقبول', 'Fee & Admission Policy'),
                        prefixIcon: const Icon(Icons.account_balance_wallet_outlined),
                      ),
                      items: [
                        DropdownMenuItem(
                          value: 'allow',
                          child: Text(s.t('تسجيل وحضور دون منع', 'No admission or attendance blocking')),
                        ),
                        DropdownMenuItem(
                          value: 'require_fee_setup',
                          child: Text(s.t('لا يُفعّل الطالب قبل إعداد رسومه', 'Require a fee account before activation')),
                        ),
                        DropdownMenuItem(
                          value: 'block_unpaid_entry',
                          child: Text(s.t('منع تسجيل الحضور عند وجود متبقي', 'Block attendance while a balance is due')),
                        ),
                      ],
                      onChanged: !_feesEnabled
                          ? null
                          : (value) => setState(() => _feeAdmissionPolicy = value ?? 'allow'),
                    ),
                    if (_feesEnabled && _feeAdmissionPolicy == 'require_fee_setup')
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          s.t(
                            'يُسجّل الطالب بحالة «بانتظار الرسوم» حتى يُنشأ له حساب ورسوم أو يُسجّل إعفاء، ثم يستطيع المدير تفعيل قيده.',
                            'New students remain pending fees until a charge or exemption exists; an authorized manager can then activate enrollment.',
                          ),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    if (_feesEnabled && _feeAdmissionPolicy == 'block_unpaid_entry')
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          s.t(
                            'يبقى الطالب مسجلاً، لكن لا يمكن اعتماد حضوره اليومي أو الحصصي حتى تسوية المتبقي أو تسجيل إعفاء.',
                            'Students remain enrolled, but daily and lesson attendance is rejected until dues are settled or an exemption is recorded.',
                          ),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: _saving ? null : () => unawaited(_saveSettings()),
                      icon: const Icon(Icons.save_outlined),
                      label: Text(_saving
                          ? s.t('جاري الحفظ...', 'Saving...')
                          : s.t('حفظ إعدادات المؤسسة', 'Save Institution Settings')),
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
