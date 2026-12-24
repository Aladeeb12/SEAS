import 'dart:async';
import 'dart:io' show SocketException;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' show ClientException;

import '../../../../core/config/app_platform.dart';
import '../../../../core/config/institution_category.dart';
import '../../../../core/l10n/app_preferences_providers.dart';
import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/widgets/seas_brand_logo.dart';
import '../../../../sync/presentation/sync_providers.dart';

/// Unified Commercial Sign-In Screen for **SEAS OMR** (Stage A + Rapid Pilot).
///
/// Features:
/// - Cloud SaaS Sign-In for all 15 roles (Platform + Institution + Accountant + Student/Guardian)
/// - Persistent error banner on auth failure (`RC-2` fixed — screen never unmounts on error)
/// - Remember Me secure token storage toggle (`RC-5`)
/// - Forgot Password recovery dialog (`POST /auth/v1/recover`)
/// - Student & Guardian First-Login Activation flow (Institution Code + Academic/Seating No + Activation Code)
/// - Bounded Offline Local Unlock (PBKDF2-HMAC-SHA256)
class UnifiedLoginScreen extends ConsumerStatefulWidget {
  const UnifiedLoginScreen({super.key});

  @override
  ConsumerState<UnifiedLoginScreen> createState() => _UnifiedLoginScreenState();
}

class _UnifiedLoginScreenState extends ConsumerState<UnifiedLoginScreen> {
  bool _offlineMode = false;
  bool _connectionChecked = false;
  bool _checkingConnection = false;

  final TextEditingController _cloudEmailCtrl = TextEditingController();
  final TextEditingController _cloudPassCtrl = TextEditingController();

  final TextEditingController _localUserCtrl = TextEditingController();
  final TextEditingController _localPinCtrl = TextEditingController();

  bool _submitting = false;
  bool _obscurePass = true;
  bool _rememberMe = true;
  String? _errorMsg;
  String? _infoMsg;

  @override
  void initState() {
    super.initState();
    unawaited(_detectConnection());
  }

  Future<void> _detectConnection() async {
    if (mounted) setState(() => _checkingConnection = true);
    try {
      final results = await Connectivity().checkConnectivity();
      if (!mounted) return;
      setState(() {
        _offlineMode = results.contains(ConnectivityResult.none);
        _connectionChecked = true;
      });
    } catch (_) {
      if (mounted) setState(() => _connectionChecked = true);
    } finally {
      if (mounted) setState(() => _checkingConnection = false);
    }
  }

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
    final identifier = _cloudEmailCtrl.text.trim();
    if (identifier.isEmpty || _cloudPassCtrl.text.isEmpty) {
      setState(() {
        _errorMsg = s.t(
          'أدخل اسم المستخدم أو البريد أو الهاتف، ثم كلمة المرور.',
          'Enter your username, email or phone, then your password.',
        );
        _infoMsg = null;
      });
      return;
    }

    final digitsOnly = identifier.replaceAll(RegExp(r'[^0-9]'), '');
    final isEmail = identifier.contains('@');
    final looksLikePhone = !isEmail && digitsOnly.length >= 9 && digitsOnly.length <= 15;

    setState(() {
      _submitting = true;
      _errorMsg = null;
      _infoMsg = null;
    });

    try {
      if (!isEmail && !looksLikePhone) {
        // Local usernames remain usable even while the device is online.
        await ref.read(authSessionProvider.notifier).signInLocal(
              emailOrUsername: identifier,
              pinOrPassword: _cloudPassCtrl.text,
              rememberMe: _rememberMe,
            );
      } else {
        await ref.read(authSessionProvider.notifier).signInWithCloud(
              email: identifier,
              password: _cloudPassCtrl.text,
              rememberMe: _rememberMe,
            );
      }
    } catch (e) {
      if (mounted) {
        final transportUnavailable = e is TimeoutException ||
            e is ClientException ||
            e is SocketException;
        setState(() {
          if (transportUnavailable) {
            _offlineMode = true;
            _connectionChecked = true;
            _errorMsg = s.t(
              'تعذر الوصول إلى خادم المؤسسة. يمكنك المتابعة بحساب سبق تفعيله على هذا الجهاز باستخدام اسم المستخدم ورمز الدخول المحلي.',
              'The institution server is unreachable. You can continue with an account already activated on this device using its local username and PIN.',
            );
          } else {
            _errorMsg = e.toString().replaceFirst('Exception: ', '');
          }
        });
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
        _infoMsg = null;
      });
      return;
    }

    setState(() {
      _submitting = true;
      _errorMsg = null;
      _infoMsg = null;
    });

    try {
      await ref.read(authSessionProvider.notifier).signInLocal(
            emailOrUsername: _localUserCtrl.text.trim(),
            pinOrPassword: _localPinCtrl.text,
            rememberMe: _rememberMe,
          );
    } catch (e) {
      if (mounted) {
        setState(() => _errorMsg = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _openForgotPasswordDialog() async {
    final s = SeasStrings.of(context);
    final emailCtrl = TextEditingController(text: _cloudEmailCtrl.text.trim());
    String? err;
    var busy = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('استعادة كلمة المرور', 'Reset Password')),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  s.t(
                    'أدخل بريدك الإلكتروني المسجّل وسيتم إرسال رابط إعادة تعيين كلمة المرور عبر سحابة SEAS OMR.',
                    'Enter your registered email to receive a password reset link.',
                  ),
                  style: const TextStyle(fontSize: 12.5),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: InputDecoration(labelText: s.emailLabel),
                ),
                if (err != null) ...[
                  const SizedBox(height: 8),
                  Text(err!, style: const TextStyle(color: SeasTheme.dangerRed, fontSize: 12)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setDlg(() {
                        busy = true;
                        err = null;
                      });
                      try {
                        await ref
                            .read(authSessionProvider.notifier)
                            .sendPasswordResetEmail(email: emailCtrl.text.trim());
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        if (mounted) {
                          setState(() {
                            _infoMsg = s.t(
                              'تم إرسال رابط استعادة كلمة المرور إلى بريدك الإلكتروني ✓',
                              'Password reset email sent ✓',
                            );
                          });
                        }
                      } catch (e) {
                        setDlg(() {
                          busy = false;
                          err = e.toString().replaceFirst('Exception: ', '');
                        });
                      }
                    },
              child: Text(busy ? '...' : s.t('إرسال الرابط', 'Send Reset Link')),
            ),
          ],
        ),
      ),
    );
    emailCtrl.dispose();
  }

  Future<void> _openPortalActivationDialog() async {
    final s = SeasStrings.of(context);
    final instCodeCtrl = TextEditingController();
    final acadNumCtrl = TextEditingController();
    final guardianPhoneCtrl = TextEditingController();
    final actCodeCtrl = TextEditingController();
    final newPassCtrl = TextEditingController();
    String? err;
    var busy = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('تفعيل حساب الطالب أو ولي الأمر لأول مرة', 'Activate Student / Guardian Account')),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    s.t(
                      'أدخل رمز المؤسسة ورقم الطالب. إذا كنت ولي أمر فأدخل رقم الهاتف المسجل لدى المدرسة ورمز التفعيل المؤقت، ثم عيّن كلمة مرورك الشخصية.',
                      'Enter the institution code and student number. Guardians must also enter their phone registered with the school and the one-time activation code, then choose a personal password.',
                    ),
                    style: const TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: instCodeCtrl,
                    decoration: InputDecoration(labelText: s.t('رمز المؤسسة *', 'Institution Code *')),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: acadNumCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('الرقم الأكاديمي أو رقم الجلوس *', 'Academic / Seating Number *'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: guardianPhoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: InputDecoration(
                      labelText: s.t('هاتف ولي الأمر المسجل لدى المدرسة (لولي الأمر)', 'Guardian Phone Registered With School'),
                      prefixIcon: const Icon(Icons.phone_outlined),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: actCodeCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('رمز التفعيل المؤقت من المدرسة *', 'One-Time Activation Code *'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: newPassCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: s.t('كلمة المرور الشخصية الجديدة (8 أحرف+) *', 'New Personal Password (8+ chars) *'),
                    ),
                  ),
                  if (err != null) ...[
                    const SizedBox(height: 8),
                    Text(err!, style: const TextStyle(color: SeasTheme.dangerRed, fontSize: 12)),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setDlg(() {
                        busy = true;
                        err = null;
                      });
                      try {
                        await ref.read(authSessionProvider.notifier).activatePortalAccount(
                              institutionCode: instCodeCtrl.text.trim(),
                              academicOrSeatingNumber: acadNumCtrl.text.trim(),
                              activationCode: actCodeCtrl.text.trim(),
                              guardianPhone: guardianPhoneCtrl.text.trim(),
                              newPassword: newPassCtrl.text,
                            );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        if (mounted) {
                          setState(() {
                            _infoMsg = s.t(
                              'تم تفعيل الحساب وتعيين كلمة المرور بنجاح — يمكنك تسجيل الدخول الآن ✓',
                              'Account activated successfully — you may now sign in ✓',
                            );
                          });
                        }
                      } catch (e) {
                        setDlg(() {
                          busy = false;
                          err = e.toString().replaceFirst('Exception: ', '');
                        });
                      }
                    },
              child: Text(busy ? '...' : s.t('تفعيل الحساب', 'Activate Account')),
            ),
          ],
        ),
      ),
    );
    instCodeCtrl.dispose();
    acadNumCtrl.dispose();
    guardianPhoneCtrl.dispose();
    actCodeCtrl.dispose();
    newPassCtrl.dispose();
  }

  Future<void> _openInitialOfflineProvisionDialog() async {
    final s = SeasStrings.of(context);
    final instNameCtrl = TextEditingController();
    final instCodeCtrl = TextEditingController();
    final adminNameCtrl = TextEditingController();
    final adminIdentifierCtrl = TextEditingController();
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
                    controller: adminIdentifierCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('اسم المستخدم لمدير المؤسسة', 'Administrator Username'),
                      hintText: 'admin',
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
                    adminIdentifierCtrl.text.trim().isEmpty ||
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
                      adminIdentifier: adminIdentifierCtrl.text.trim(),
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
    adminIdentifierCtrl.dispose();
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
            constraints: const BoxConstraints(maxWidth: 520),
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
                    const SizedBox(height: 18),
                    if (_connectionChecked) ...[
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: tokens.subtleSurface,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _offlineMode ? Icons.wifi_off_rounded : Icons.wifi_rounded,
                              color: _offlineMode ? tokens.warning : tokens.success,
                              size: 19,
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Text(
                                _offlineMode
                                    ? s.t('لا يوجد اتصال بالخادم — تسجيل الدخول المحلي متاح للحسابات المحفوظة.', 'Server unavailable — local sign-in is available for saved accounts.')
                                    : s.t('أدخل بيانات حساب المؤسسة للمتابعة.', 'Enter your institution account to continue.'),
                                style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (_offlineMode) _buildOfflineForm(s, tokens) else _buildCloudForm(s, tokens),
                    ] else ...[
                      const SizedBox(height: 28),
                      const Center(child: CircularProgressIndicator()),
                      const SizedBox(height: 12),
                      Center(child: Text(s.t('جارٍ التحقق من الاتصال...', 'Checking connection...'))),
                    ],
                    if (_infoMsg != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          color: tokens.success.withAlpha(24),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: tokens.success),
                        ),
                        child: Text(
                          _infoMsg!,
                          style: TextStyle(color: tokens.success, fontSize: 12.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                    if (_errorMsg != null) ...[
                      const SizedBox(height: 12),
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
              'أدخل البريد أو الهاتف للحساب السحابي، أو اسم المستخدم للحساب المحلي. لا يلزم البريد الإلكتروني للحساب المحلي.',
              'Use email or phone for cloud accounts, or a username for a local account. Local accounts do not require email.',
            ),
            style: TextStyle(fontSize: 12, color: tokens.textSecondary),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _cloudEmailCtrl,
          keyboardType: TextInputType.text,
          decoration: InputDecoration(
            labelText: s.t('اسم المستخدم أو البريد الإلكتروني أو رقم الهاتف', 'Username, Email Address or Phone Number'),
            prefixIcon: const Icon(Icons.person_outline),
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
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(s.t('تذكّر جلستي على هذا الجهاز', 'Remember Me'), style: const TextStyle(fontSize: 12.5)),
                value: _rememberMe,
                onChanged: (v) => setState(() => _rememberMe = v ?? true),
              ),
            ),
            TextButton(
              onPressed: _submitting ? null : () => unawaited(_openForgotPasswordDialog()),
              child: Text(s.t('نسيت كلمة المرور؟', 'Forgot Password?'), style: const TextStyle(fontSize: 12.5)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        FilledButton.icon(
          onPressed: _submitting ? null : () => unawaited(_submitCloudSignIn()),
          icon: const Icon(Icons.verified_user_outlined),
          label: Text(_submitting ? s.t('جاري التحقق...', 'Verifying...') : s.signInCloud),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: _submitting ? null : () => unawaited(_openPortalActivationDialog()),
          icon: const Icon(Icons.key_outlined),
          label: Text(
            s.t('تفعيل حساب الطالب / ولي الأمر برمز التفعيل', 'Activate Student / Guardian Account'),
          ),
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
            labelText: s.t('اسم المستخدم المحفوظ على هذا الجهاز', 'Username saved on this device'),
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
        OutlinedButton.icon(
          onPressed: _checkingConnection ? null : () => unawaited(_detectConnection()),
          icon: const Icon(Icons.refresh),
          label: Text(s.t('إعادة فحص الاتصال', 'Check Connection Again')),
        ),
        const SizedBox(height: 8),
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
