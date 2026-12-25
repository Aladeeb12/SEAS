import 'dart:async';
import 'dart:io' show SocketException;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' show ClientException;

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
    super.dispose();
  }

  Future<void> _submitCloudSignIn() async {
    final s = SeasStrings.of(context);
    final identifier = _cloudEmailCtrl.text.trim();
    final password = _cloudPassCtrl.text;
    if (identifier.isEmpty || password.isEmpty) {
      setState(() {
        _errorMsg = s.t('أدخل اسم المستخدم أو البريد أو الهاتف، ثم كلمة المرور.', 'Enter your username, email or phone, then your password.');
        _infoMsg = null;
      });
      return;
    }

    final digitsOnly = identifier.replaceAll(RegExp(r'[^0-9]'), '');
    final isEmail = identifier.contains('@');
    final looksLikePhone = !isEmail && digitsOnly.length >= 9 && digitsOnly.length <= 15;
    final isCloudIdentifier = isEmail || looksLikePhone;

    setState(() {
      _submitting = true;
      _errorMsg = null;
      _infoMsg = null;
    });

    try {
      // Usernames are local credentials; email/phone are cloud credentials.
      // When offline, the same simple form unlocks a previously activated local account.
      if (_offlineMode || !isCloudIdentifier) {
        await ref.read(authSessionProvider.notifier).signInLocal(
              emailOrUsername: identifier,
              pinOrPassword: password,
              rememberMe: _rememberMe,
            );
        return;
      }

      await ref.read(authSessionProvider.notifier).signInWithCloud(
            email: identifier,
            password: password,
            rememberMe: _rememberMe,
          );
    } catch (e) {
      if (!mounted) return;
      final transportUnavailable = e is TimeoutException ||
          e is ClientException ||
          e is SocketException;
      if (transportUnavailable && isCloudIdentifier) {
        // A cloud outage should not force users to learn a second login screen.
        setState(() {
          _offlineMode = true;
          _connectionChecked = true;
          _infoMsg = s.t(
            'تعذر الاتصال بالخادم. سنحاول فتح الحساب المحفوظ على هذا الجهاز بنفس البيانات.',
            'The server is unavailable. Trying the account saved on this device with the same credentials.',
          );
        });
        try {
          await ref.read(authSessionProvider.notifier).signInLocal(
                emailOrUsername: identifier,
                pinOrPassword: password,
                rememberMe: _rememberMe,
              );
          return;
        } catch (_) {
          if (mounted) {
            setState(() => _errorMsg = s.t(
              'تعذر الدخول. تحقق من البيانات أو اتصل بالإنترنت إذا كان هذا حساباً سحابياً فقط.',
              'Unable to sign in. Check your details or connect to the internet if this is a cloud-only account.',
            ));
          }
        }
      } else if (mounted) {
        // Do not expose raw backend/SQL/HTTP exception details in the login UI.
        final raw = e.toString().toLowerCase();
        final message = raw.contains('invalid') ||
                raw.contains('credential') ||
                raw.contains('password') ||
                raw.contains('بيانات الدخول')
            ? s.t('بيانات الدخول غير صحيحة. تحقق من اسم المستخدم وكلمة المرور.', 'The sign-in details are incorrect. Check your username and password.')
            : raw.contains('موقوف') || raw.contains('disabled') || raw.contains('inactive')
                ? s.t('هذا الحساب غير نشط. يرجى مراجعة إدارة المؤسسة.', 'This account is inactive. Please contact your institution administrator.')
                : s.t('تعذر تسجيل الدخول حالياً. حاول مرة أخرى أو تواصل مع مسؤول المؤسسة.', 'Sign-in is temporarily unavailable. Try again or contact your institution administrator.');
        setState(() => _errorMsg = message);
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  String _safeAuthError(Object error, SeasStrings strings) {
    final raw = error.toString().toLowerCase();
    if (raw.contains('invalid') || raw.contains('credential') || raw.contains('password') || raw.contains('بيانات الدخول')) {
      return strings.t('بيانات الدخول أو رمز التفعيل غير صحيح. تحقق من البيانات وحاول مجدداً.', 'The sign-in or activation details are incorrect. Check them and try again.');
    }
    if (raw.contains('موقوف') || raw.contains('disabled') || raw.contains('inactive')) {
      return strings.t('هذا الحساب غير نشط. يرجى مراجعة إدارة المؤسسة.', 'This account is inactive. Please contact your institution administrator.');
    }
    if (raw.contains('network') || raw.contains('socket') || raw.contains('timeout') || raw.contains('connection')) {
      return strings.t('تعذر الاتصال بالخادم. تحقق من الإنترنت وحاول مجدداً.', 'Could not connect to the server. Check your internet connection and try again.');
    }
    return strings.t('تعذر إكمال العملية. تحقق من البيانات أو تواصل مع مسؤول المؤسسة.', 'Unable to complete this action. Check the details or contact your institution administrator.');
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
                          err = _safeAuthError(e, s);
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
          IconButton(
            tooltip: s.toggleTheme,
            icon: Icon(isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
            onPressed: () => unawaited(ref.read(appThemeModeProvider.notifier).toggleThemeMode()),
          ),
          TextButton.icon(
            onPressed: () => unawaited(ref.read(appLocaleProvider.notifier).toggleLocale()),
            icon: const Icon(Icons.translate, size: 18),
            label: Text(s.switchLanguage),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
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
                        s.t('سجّل دخولك للمتابعة', 'Sign in to continue'),
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 15, color: tokens.textSecondary),
                      ),
                      const SizedBox(height: 24),
                      if (_checkingConnection)
                        const LinearProgressIndicator(minHeight: 2),
                      if (_offlineMode) ...[
                        const SizedBox(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.wifi_off_rounded, size: 16, color: tokens.warning),
                            const SizedBox(width: 6),
                            Text(
                              s.t('وضع العمل دون اتصال', 'Offline mode'),
                              style: TextStyle(fontSize: 12, color: tokens.warning, fontWeight: FontWeight.w600),
                            ),
                            TextButton(
                              onPressed: _checkingConnection ? null : () => unawaited(_detectConnection()),
                              child: Text(s.t('إعادة المحاولة', 'Retry'), style: const TextStyle(fontSize: 12)),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 14),
                      TextField(
                        controller: _cloudEmailCtrl,
                        enabled: !_submitting,
                        textInputAction: TextInputAction.next,
                        keyboardType: TextInputType.text,
                        autofillHints: const [AutofillHints.username, AutofillHints.email],
                        decoration: InputDecoration(
                          labelText: s.t('اسم المستخدم أو البريد أو رقم الهاتف', 'Username, email or phone'),
                          prefixIcon: const Icon(Icons.person_outline_rounded),
                        ),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _cloudPassCtrl,
                        enabled: !_submitting,
                        obscureText: _obscurePass,
                        textInputAction: TextInputAction.done,
                        autofillHints: const [AutofillHints.password],
                        decoration: InputDecoration(
                          labelText: s.passwordLabel,
                          prefixIcon: const Icon(Icons.lock_outline_rounded),
                          suffixIcon: IconButton(
                            tooltip: _obscurePass ? s.t('إظهار كلمة المرور', 'Show password') : s.t('إخفاء كلمة المرور', 'Hide password'),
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
                              title: Text(s.t('تذكّرني', 'Remember me'), style: const TextStyle(fontSize: 12.5)),
                              value: _rememberMe,
                              onChanged: _submitting ? null : (v) => setState(() => _rememberMe = v ?? true),
                            ),
                          ),
                          TextButton(
                            onPressed: _submitting ? null : () => unawaited(_openForgotPasswordDialog()),
                            child: Text(s.t('نسيت كلمة المرور؟', 'Forgot password?'), style: const TextStyle(fontSize: 12)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 54,
                        child: FilledButton.icon(
                          onPressed: _submitting ? null : () => unawaited(_submitCloudSignIn()),
                          icon: _submitting
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.login_rounded),
                          label: Text(_submitting ? s.t('جارٍ تسجيل الدخول...', 'Signing in...') : s.t('تسجيل الدخول', 'Sign in')),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextButton.icon(
                        onPressed: _submitting ? null : () => unawaited(_openPortalActivationDialog()),
                        icon: const Icon(Icons.key_outlined, size: 18),
                        label: Text(s.t('تفعيل حساب الطالب أو ولي الأمر', 'Activate student or guardian account')),
                      ),
                      if (_infoMsg != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: tokens.success.withAlpha(20),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(_infoMsg!, textAlign: TextAlign.center, style: TextStyle(color: tokens.success, fontSize: 12)),
                        ),
                      ],
                      if (_errorMsg != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: tokens.danger.withAlpha(18),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: tokens.danger.withAlpha(100)),
                          ),
                          child: Text(_errorMsg!, textAlign: TextAlign.center, style: TextStyle(color: tokens.danger, fontSize: 12.5, fontWeight: FontWeight.w600)),
                        ),
                      ],
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: _submitting ? null : () => unawaited(_openInitialOfflineProvisionDialog()),
                        child: Text(s.t('إعداد مؤسسة جديدة على هذا الجهاز', 'Set up a new institution on this device'), style: TextStyle(fontSize: 11, color: tokens.textSecondary)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
