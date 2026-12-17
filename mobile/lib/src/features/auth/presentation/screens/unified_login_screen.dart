import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/config/app_platform.dart';
import '../../../../core/config/institution_category.dart';
import '../../../../core/l10n/app_preferences_providers.dart';
import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/widgets/seas_brand_logo.dart';
import '../../../../sync/presentation/sync_providers.dart';

/// Unified Commercial Sign-In Screen for **SEAS OMR**.
///
/// - Primary mode: Authenticated **Supabase Auth** Cloud Sign-In for ALL 6 roles
///   (`platform_admin`, `institution_admin`, `teacher`, `exam_officer`, `student`, `guardian`).
/// - Secondary mode: Bounded Offline Local Unlock (PBKDF2-HMAC-SHA256) or explicit
///   first-time offline workspace setup with user-defined strong credentials (ZERO hardcoded `admin/1234`).
class UnifiedLoginScreen extends ConsumerStatefulWidget {
  const UnifiedLoginScreen({super.key});

  @override
  ConsumerState<UnifiedLoginScreen> createState() => _UnifiedLoginScreenState();
}

class _UnifiedLoginScreenState extends ConsumerState<UnifiedLoginScreen> {
  int _authMode = 0; // 0: Cloud SaaS Sign-In (Primary), 1: Local Cached Offline Unlock

  final TextEditingController _cloudEmailCtrl = TextEditingController();
  final TextEditingController _cloudPassCtrl = TextEditingController();

  final TextEditingController _localUserCtrl = TextEditingController();
  final TextEditingController _localPinCtrl = TextEditingController();

  bool _submitting = false;
  bool _obscurePass = true;
  String? _errorMsg;

  @override
  void dispose() {
    _cloudEmailCtrl.dispose();
    _cloudPassCtrl.dispose();
    _localUserCtrl.dispose();
    _localPinCtrl.dispose();
    super.dispose();
  }

  Future<void> _submitCloudSignIn() async {
    final s = SeasStrings.of(context);
    if (_cloudEmailCtrl.text.trim().isEmpty || _cloudPassCtrl.text.isEmpty) {
      setState(() {
        _errorMsg = s.t(
          'يرجى إدخال البريد الإلكتروني وكلمة المرور.',
          'Please enter your official email and password.',
        );
      });
      return;
    }

    setState(() {
      _submitting = true;
      _errorMsg = null;
    });

    try {
      await ref.read(authSessionProvider.notifier).signInWithCloud(
            email: _cloudEmailCtrl.text.trim(),
            password: _cloudPassCtrl.text,
          );
      if (!mounted) return;
      final authState = ref.read(authSessionProvider);
      if (authState.hasError) {
        setState(() => _errorMsg = authState.error.toString().replaceFirst('Exception: ', ''));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorMsg = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _submitLocalUnlock() async {
    final s = SeasStrings.of(context);
    if (_localUserCtrl.text.trim().isEmpty || _localPinCtrl.text.isEmpty) {
      setState(() {
        _errorMsg = s.t(
          'يرجى إدخال اسم المستخدم ورمز الدخول المحلي.',
          'Please enter your cached username and local PIN.',
        );
      });
      return;
    }

    setState(() {
      _submitting = true;
      _errorMsg = null;
    });

    try {
      await ref.read(authSessionProvider.notifier).signInLocal(
            emailOrUsername: _localUserCtrl.text.trim(),
            pinOrPassword: _localPinCtrl.text,
          );
      if (!mounted) return;
      final authState = ref.read(authSessionProvider);
      if (authState.hasError) {
        setState(() => _errorMsg = authState.error.toString().replaceFirst('Exception: ', ''));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorMsg = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _openInitialOfflineProvisionDialog() async {
    final s = SeasStrings.of(context);
    final instNameCtrl = TextEditingController();
    final instCodeCtrl = TextEditingController();
    final adminNameCtrl = TextEditingController();
    final adminEmailCtrl = TextEditingController();
    final pinCtrl = TextEditingController();
    var category = InstitutionCategory.school;
    String? dialogError;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.t('تهيئة بيئة عمل محلية جديدة (مدير المؤسسة)',
              'Initialize Local Evaluation Workspace')),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: instNameCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('اسم المؤسسة التعليمية', 'Institution Name'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: instCodeCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('رمز المؤسسة الفريد (مثال: school2026)', 'Institution Code'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<InstitutionCategory>(
                    value: category,
                    decoration: InputDecoration(
                      labelText: s.t('نوع المؤسسة', 'Institution Type'),
                    ),
                    items: [
                      for (final cat in InstitutionCategory.values)
                        DropdownMenuItem<InstitutionCategory>(
                          value: cat,
                          child: Text(s.isArabic ? cat.labelAr : cat.labelEn),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => category = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: adminNameCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('اسم مدير المؤسسة', 'Administrator Full Name'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: adminEmailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: s.t('البريد الإلكتروني لمدير المؤسسة', 'Administrator Email'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: pinCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: s.t(
                        'رمز دخول محلي قوي (6 أحرف أو أرقام على الأقل)',
                        'Strong Local PIN (min 6 characters)',
                      ),
                    ),
                  ),
                  if (dialogError != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      dialogError!,
                      style: const TextStyle(color: SeasTheme.dangerRed, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: () async {
                if (instNameCtrl.text.trim().isEmpty ||
                    instCodeCtrl.text.trim().isEmpty ||
                    adminNameCtrl.text.trim().isEmpty ||
                    adminEmailCtrl.text.trim().isEmpty ||
                    pinCtrl.text.trim().length < 6) {
                  setDialogState(() {
                    dialogError = s.t(
                      'يرجى تعبئة جميع الحقول وإدخال رمز لا يقل عن 6 أحرف/أرقام.',
                      'All fields are required and PIN must be at least 6 characters.',
                    );
                  });
                  return;
                }
                await ref.read(authSessionProvider.notifier).provisionInitialLocalAdmin(
                      institutionName: instNameCtrl.text.trim(),
                      institutionCode: instCodeCtrl.text.trim(),
                      institutionType: category.wireValue,
                      adminFullName: adminNameCtrl.text.trim(),
                      adminEmail: adminEmailCtrl.text.trim(),
                      strongPin: pinCtrl.text.trim(),
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: Text(s.t('إنشاء والدخول', 'Create & Sign In')),
            ),
          ],
        ),
      ),
    );

    instNameCtrl.dispose();
    instCodeCtrl.dispose();
    adminNameCtrl.dispose();
    adminEmailCtrl.dispose();
    pinCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: tokens.textPrimary,
        elevation: 0,
        actions: [
          TextButton.icon(
            onPressed: () => unawaited(ref.read(appLocaleProvider.notifier).toggleLocale()),
            icon: const Icon(Icons.translate, size: 18),
            label: Text(s.switchLanguage),
          ),
          IconButton(
            tooltip: s.toggleTheme,
            icon: Icon(isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
            onPressed: () => unawaited(ref.read(appThemeModeProvider.notifier).toggleThemeMode()),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 500),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(26),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Center(
                      child: SeasBrandLockup(
                        variant: isDark ? SeasLogoVariant.onDark : SeasLogoVariant.onLight,
                        showTagline: true,
                        isArabic: s.isArabic,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '${s.loginSubtitle} (${AppPlatform.platformCode.toUpperCase()})',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                    ),
                    const SizedBox(height: 20),

                    SegmentedButton<int>(
                      segments: [
                        ButtonSegment<int>(
                          value: 0,
                          icon: const Icon(Icons.cloud_done_outlined),
                          label: Text(s.t('دخول سحابي موحّد', 'Cloud Sign In')),
                        ),
                        ButtonSegment<int>(
                          value: 1,
                          icon: const Icon(Icons.offline_bolt_outlined),
                          label: Text(s.t('جلسة محلية (أوفلاين)', 'Offline Unlock')),
                        ),
                      ],
                      selected: <int>{_authMode},
                      onSelectionChanged: (sel) => setState(() {
                        _authMode = sel.first;
                        _errorMsg = null;
                      }),
                    ),
                    const SizedBox(height: 18),

                    if (_authMode == 0) _buildCloudForm(s, tokens) else _buildOfflineForm(s, tokens),

                    if (_errorMsg != null) ...[
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          color: tokens.danger.withAlpha(24),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: tokens.danger),
                        ),
                        child: Text(
                          _errorMsg!,
                          style: TextStyle(
                            color: tokens.danger,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCloudForm(SeasStrings s, SeasTokens tokens) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: tokens.subtleSurface,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            s.t(
              'تسجيل دخول موثّق عبر Supabase Auth لجميع الأدوار: مدير المنصة، مدير المؤسسة، المعلم، مسؤول الاختبارات، الطالب، وولي الأمر.',
              'Authenticated Supabase Auth sign-in for all 6 roles: Platform Admin, Institution Admin, Teacher, Exam Officer, Student, and Guardian.',
            ),
            style: TextStyle(fontSize: 12, color: tokens.textSecondary),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _cloudEmailCtrl,
          keyboardType: TextInputType.emailAddress,
          decoration: InputDecoration(
            labelText: s.emailLabel,
            prefixIcon: const Icon(Icons.email_outlined),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _cloudPassCtrl,
          obscureText: _obscurePass,
          decoration: InputDecoration(
            labelText: s.passwordLabel,
            prefixIcon: const Icon(Icons.lock_outline),
            suffixIcon: IconButton(
              icon: Icon(_obscurePass ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              onPressed: () => setState(() => _obscurePass = !_obscurePass),
            ),
          ),
          onSubmitted: (_) => unawaited(_submitCloudSignIn()),
        ),
        const SizedBox(height: 18),
        FilledButton.icon(
          onPressed: _submitting ? null : () => unawaited(_submitCloudSignIn()),
          icon: const Icon(Icons.verified_user_outlined),
          label: Text(_submitting ? s.t('جاري التحقق...', 'Verifying...') : s.signInCloud),
        ),
      ],
    );
  }

  Widget _buildOfflineForm(SeasStrings s, SeasTokens tokens) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _localUserCtrl,
          decoration: InputDecoration(
            labelText: s.t('البريد الإلكتروني / اسم المستخدم المحفوظ', 'Cached Email / Username'),
            prefixIcon: const Icon(Icons.person_outline),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _localPinCtrl,
          obscureText: _obscurePass,
          decoration: InputDecoration(
            labelText: s.t('رمز الدخول المحلي (PBKDF2)', 'Local PIN'),
            prefixIcon: const Icon(Icons.pin_outlined),
          ),
          onSubmitted: (_) => unawaited(_submitLocalUnlock()),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _submitting ? null : () => unawaited(_submitLocalUnlock()),
          icon: const Icon(Icons.lock_open_outlined),
          label: Text(_submitting ? s.t('جاري التحقق...', 'Verifying...') : s.signInOfflinePin),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: _submitting ? null : () => unawaited(_openInitialOfflineProvisionDialog()),
          icon: const Icon(Icons.add_business_outlined),
          label: Text(
            s.t('تهيئة مؤسسة محلية جديدة لأول مرة', 'Provision New Local Institution'),
          ),
        ),
      ],
    );
  }
}
