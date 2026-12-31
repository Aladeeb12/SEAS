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
import '../../../../core/utils/user_friendly_errors.dart';
import '../../../../database/repository_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../domain/entities/tenant_backup_models.dart';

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
  String? _logoBase64;
  bool _clearLogo = false;
  bool _initialized = false;
  bool _saving = false;
  bool _backupBusy = false;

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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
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

  Future<String?> _promptBackupPassphrase({required bool requireConfirmation}) async {
    final s = SeasStrings.of(context);
    final passCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? errorText;
    var obscure = true;

    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.lock_outline_rounded, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  requireConfirmation
                      ? s.t('تشفير النسخة الاحتياطية', 'Encrypt Institution Backup')
                      : s.t('كلمة مرور النسخة الاحتياطية', 'Backup Decryption Passphrase'),
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  requireConfirmation
                      ? s.t(
                          'اختر كلمة مرور قوية (8 أحرف على الأقل). يُشفّر الملف بالكامل ولا يمكن استعادته بدونها.',
                          'Choose a strong passphrase (at least 8 characters). The backup cannot be restored without it.',
                        )
                      : s.t(
                          'أدخل كلمة المرور التي استُخدمت عند إنشاء هذا الملف للتحقق من سلامته وفك تشفيره.',
                          'Enter the passphrase used when creating this archive to verify and decrypt it.',
                        ),
                  style: const TextStyle(fontSize: 12.5),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: passCtrl,
                  obscureText: obscure,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: s.t('كلمة المرور', 'Passphrase'),
                    prefixIcon: const Icon(Icons.vpn_key_outlined),
                    suffixIcon: IconButton(
                      icon: Icon(obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                      onPressed: () => setDlg(() => obscure = !obscure),
                    ),
                  ),
                ),
                if (requireConfirmation) ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: confirmCtrl,
                    obscureText: obscure,
                    decoration: InputDecoration(
                      labelText: s.t('تأكيد كلمة المرور', 'Confirm Passphrase'),
                      prefixIcon: const Icon(Icons.verified_user_outlined),
                    ),
                  ),
                ],
                if (errorText != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    errorText!,
                    style: TextStyle(
                      color: Theme.of(ctx).colorScheme.error,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: () {
                final p = passCtrl.text.trim();
                if (requireConfirmation && p.length < 8) {
                  setDlg(
                    () => errorText = s.t(
                      'كلمة المرور يجب أن لا تقل عن 8 أحرف أو أرقام.',
                      'Passphrase must be at least 8 characters.',
                    ),
                  );
                  return;
                }
                if (p.isEmpty) {
                  setDlg(() => errorText = s.t('يرجى إدخال كلمة المرور.', 'Passphrase is required.'));
                  return;
                }
                if (requireConfirmation && p != confirmCtrl.text.trim()) {
                  setDlg(
                    () => errorText = s.t(
                      'كلمتا المرور غير متطابقتين.',
                      'Passphrases do not match.',
                    ),
                  );
                  return;
                }
                Navigator.of(ctx).pop(p);
              },
              child: Text(s.t('متابعة', 'Continue')),
            ),
          ],
        ),
      ),
    );

    passCtrl.dispose();
    confirmCtrl.dispose();
    return result;
  }

  Future<void> _exportEncryptedBackup() async {
    if (_backupBusy) return;
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final session = ref.read(authSessionProvider).valueOrNull;

    final passphrase = await _promptBackupPassphrase(requireConfirmation: true);
    if (passphrase == null || !mounted) return;

    setState(() => _backupBusy = true);
    try {
      final result = await ref.read(tenantBackupServiceProvider).exportEncryptedBackup(
            institutionId: widget.institutionId,
            passphrase: passphrase,
            actorUserId: session?.userId,
            actorRole: session?.role ?? 'institution_owner',
          );

      final outPath = await FilePicker.platform.saveFile(
        dialogTitle: s.t('حفظ النسخة الاحتياطية المشفّرة', 'Save Encrypted Backup'),
        fileName: result.suggestedFileName,
        type: FileType.custom,
        allowedExtensions: const <String>['seasbackup'],
        bytes: result.encryptedBytes,
      );
      if (outPath == null || outPath.trim().isEmpty) return;

      if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
        final finalPath = outPath.toLowerCase().endsWith('.seasbackup') ? outPath : '$outPath.seasbackup';
        await File(finalPath).writeAsBytes(result.encryptedBytes, flush: true);
      }

      if (!mounted) return;
      final kb = (result.encryptedBytes.length / 1024).toStringAsFixed(1);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            s.t(
              'تم تصدير النسخة الاحتياطية المشفّرة بنجاح (${result.preview.totalRows} سجل • $kb KB) ✓',
              'Encrypted backup exported (${result.preview.totalRows} records • $kb KB) ✓',
            ),
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              e is TenantBackupException
                  ? (s.isArabic ? e.messageAr : e.messageEn)
                  : UserFriendlyErrors.formatFor(e, s),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  Future<void> _restoreEncryptedBackup() async {
    if (_backupBusy) return;
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final session = ref.read(authSessionProvider).valueOrNull;

    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: s.t('اختر ملف النسخة الاحتياطية (.seasbackup)', 'Select Encrypted Backup (.seasbackup)'),
      type: FileType.any,
      allowMultiple: false,
      withData: true,
    );
    if (picked == null || picked.files.isEmpty || !mounted) return;

    Uint8List? bytes = picked.files.single.bytes;
    if (bytes == null && picked.files.single.path != null) {
      bytes = await File(picked.files.single.path!).readAsBytes();
    }
    if (bytes == null || bytes.isEmpty || !mounted) return;

    final passphrase = await _promptBackupPassphrase(requireConfirmation: false);
    if (passphrase == null || !mounted) return;

    setState(() => _backupBusy = true);
    try {
      final svc = ref.read(tenantBackupServiceProvider);
      final preview = await svc.inspectEncryptedBackup(
        archiveBytes: bytes,
        passphrase: passphrase,
      );
      if (!mounted) return;

      final exportedLocal = preview.exportedAtUtc.toLocal().toString().substring(0, 16);
      final isDifferentSchool = preview.institutionId != widget.institutionId;
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: Text(
            isDifferentSchool
                ? s.t('استيراد حزمة بيانات كاملة إلى مدرستك الحالية', 'Import Full Data Package into Current School')
                : s.t('تأكيد استعادة النسخة الاحتياطية', 'Confirm Backup Restore'),
          ),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.t(
                    'تم التحقق من سلامة الملف وتوقيعه بنجاح. تفاصيل النسخة:',
                    'Archive integrity verified. Backup summary:',
                  ),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                Text('${s.t("مصدر النسخة", "Source")}: ${preview.institutionName} (${preview.institutionCode})'),
                Text('${s.t("تاريخ التصدير", "Exported At")}: $exportedLocal'),
                Text(
                  '${s.t("إجمالي السجلات", "Total Records")}: ${preview.totalRows} '
                  '(${s.t("طلاب", "Students")}: ${preview.countFor("students")} • '
                  '${s.t("معلمون", "Teachers")}: ${preview.countFor("teacher_profiles")} • '
                  '${s.t("اختبارات", "Exams")}: ${preview.countFor("exams")})',
                ),
                const SizedBox(height: 12),
                Text(
                  isDifferentSchool
                      ? s.t(
                          'ملاحظة: سيتم استيراد جميع الصفوف والطلاب والمعلمين والجدول والدرجات والاختبارات داخل مدرستك الحالية مع الإبقاء على اسم مدرستك وحساب مديرك الحالي كما هو.',
                          'Note: All classes, students, teachers, schedules, grades, and exams will be imported into your current school while keeping your school name and admin login intact.',
                        )
                      : s.t(
                          'تنبيه: سيتم استبدال البيانات المحلية للمؤسسة الحالية بهذه النسخة، مع حفظ لقطة أمان تلقائية للحالة الحالية قبل الاستعادة.',
                          'Note: Current local records for this institution will be replaced. An automatic safety snapshot will be created first.',
                        ),
                  style: TextStyle(
                    fontSize: 12,
                    color: isDifferentSchool ? SeasTheme.tealSecondary : Theme.of(ctx).colorScheme.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(s.cancel),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.of(ctx).pop(true),
              icon: const Icon(Icons.restore_rounded, size: 18),
              label: Text(
                isDifferentSchool
                    ? s.t('استيراد البيانات الآن', 'Import Data Now')
                    : s.t('استعادة الآن', 'Restore Now'),
              ),
            ),
          ],
        ),
      );

      if (confirmed != true || !mounted) return;

      final restored = await svc.restoreEncryptedBackup(
        archiveBytes: bytes,
        passphrase: passphrase,
        expectedInstitutionId: widget.institutionId,
        actorUserId: session?.userId,
        actorRole: session?.role ?? 'institution_owner',
        allowDifferentInstitution: isDifferentSchool,
        remapToExpectedInstitution: isDifferentSchool,
      );

      _initialized = false; // Re-hydrate InstitutionSettingsScreen fields from restored row
      if (mounted) {
        setState(() {});
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              s.t(
                'تمت استعادة النسخة الاحتياطية بنجاح (${restored.restoredRowsCount} سجل عبر ${restored.restoredTablesCount} جدول) ✓',
                'Backup restored (${restored.restoredRowsCount} records across ${restored.restoredTablesCount} tables) ✓',
              ),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              e is TenantBackupException
                  ? (s.isArabic ? e.messageAr : e.messageEn)
                  : UserFriendlyErrors.formatFor(e, s),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final studentRepo = ref.watch(studentRepositoryProvider);
    final activeSession = ref.watch(authSessionProvider).valueOrNull;
    final canManageBackups = activeSession != null &&
        (activeSession.hasRole('institution_owner') || activeSession.hasRole('institution_admin'));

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
                  label: Text('${s.t("حالة الاشتراك", "Plan")}: ${_subscriptionLabel(s, subStatus)}'),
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
                      isExpanded: true,
                      value: _category,
                      decoration: InputDecoration(
                        labelText: s.t('تصنيف المؤسسة', 'Institution Category'),
                        prefixIcon: const Icon(Icons.category_outlined),
                      ),
                      items: [
                        for (final cat in InstitutionCategory.values)
                          DropdownMenuItem<InstitutionCategory>(
                            value: cat,
                            child: Text(s.isArabic ? cat.labelAr : cat.labelEn, maxLines: 1, overflow: TextOverflow.ellipsis),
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
                            isExpanded: true,
                            value: _defaultLocale,
                            decoration: InputDecoration(
                              labelText: s.t('اللغة الافتراضية', 'Default Language'),
                              prefixIcon: const Icon(Icons.translate),
                            ),
                            items: const [
                              DropdownMenuItem<String>(value: 'ar', child: Text('العربية (RTL)', maxLines: 1, overflow: TextOverflow.ellipsis)),
                              DropdownMenuItem<String>(value: 'en', child: Text('English (LTR)', maxLines: 1, overflow: TextOverflow.ellipsis)),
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
            if (canManageBackups) ...[
              const SizedBox(height: 14),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.shield_outlined, color: tokens.tealAccent),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              s.t(
                                'النسخ الاحتياطي المشفّر والاستعادة',
                                'Encrypted Backup & Restore',
                              ),
                              style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800),
                            ),
                          ),
                          if (_backupBusy)
                            const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        s.t(
                          'تصدير واستعادة بيانات المؤسسة الحالية فقط في ملف مشفّر (.seasbackup) محمي بكلمة مرور وتوقيع سلامة SHA-256، مع أخذ لقطة أمان تلقائية قبل أي استعادة.',
                          'Export and restore only this institution\'s records as a password-encrypted, tamper-evident .seasbackup archive with automatic pre-restore safety snapshots.',
                        ),
                        style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: _backupBusy ? null : () => unawaited(_exportEncryptedBackup()),
                            icon: const Icon(Icons.download_for_offline_outlined),
                            label: Text(
                              s.t('تصدير نسخة احتياطية مشفّرة', 'Export Encrypted Backup'),
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: _backupBusy ? null : () => unawaited(_restoreEncryptedBackup()),
                            icon: const Icon(Icons.restore_page_outlined),
                            label: Text(
                              s.t('استيراد واستعادة نسخة احتياطية', 'Import & Restore Backup'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  String _subscriptionLabel(SeasStrings s, String status) => switch (status.toLowerCase()) {
        'active' => s.t('نشط', 'Active'),
        'trial' => s.t('تجريبي', 'Trial'),
        'grace_period' => s.t('فترة سماح', 'Grace Period'),
        'expired' => s.t('منتهي', 'Expired'),
        'suspended' => s.t('معلّق', 'Suspended'),
        _ => status,
      };
}
