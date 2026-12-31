import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/config/institution_category.dart';
import '../../../../core/l10n/app_preferences_providers.dart';
import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/user_friendly_errors.dart';
import '../../../../core/widgets/seas_brand_logo.dart';
import '../../../../sync/presentation/sync_providers.dart';

import '../../domain/entities/auth_session.dart';

/// Modern, Global-Standard Unified Sign-In Screen for **SEAS OMR**.
///
/// Design Philosophy:
/// - ONE clean form for every user (Administration, Teachers, Accountant, Students & Guardians).
/// - Zero confusing "Cloud vs Offline" mode switchers or verbose technical notes.
/// - Automatically authenticates online and seamlessly falls back to verified local accounts
///   when offline or working on a local school workspace.
/// - Adaptive Split-Screen layout on Desktop (`>= 860px`) & crisp minimalist card on Mobile.
class UnifiedLoginScreen extends ConsumerStatefulWidget {
  const UnifiedLoginScreen({super.key});

  @override
  ConsumerState<UnifiedLoginScreen> createState() => _UnifiedLoginScreenState();
}

class _UnifiedLoginScreenState extends ConsumerState<UnifiedLoginScreen> {
  final TextEditingController _identifierCtrl = TextEditingController();
  final TextEditingController _passwordCtrl = TextEditingController();
  final TextEditingController _schoolCodeCtrl = TextEditingController();

  bool _submitting = false;
  bool _obscurePass = true;
  bool _rememberMe = true;
  bool _showSchoolCodeField = false;
  String? _errorMsg;
  String? _infoMsg;

  @override
  void dispose() {
    _identifierCtrl.dispose();
    _passwordCtrl.dispose();
    _schoolCodeCtrl.dispose();
    super.dispose();
  }

  Future<void> _submitUnifiedSignIn() async {
    final s = SeasStrings.of(context);
    if (_identifierCtrl.text.trim().isEmpty || _passwordCtrl.text.isEmpty) {
      setState(() {
        _errorMsg = s.t(
          'يرجى إدخال البريد الإلكتروني أو اسم المستخدم وكلمة المرور.',
          'Please enter your email or username and password.',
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

    final explicitSchoolCode = _schoolCodeCtrl.text.trim();
    try {
      final session = await ref.read(authSessionProvider.notifier).signInUnified(
            identifier: _identifierCtrl.text.trim(),
            password: _passwordCtrl.text,
            preferredInstitutionCode: explicitSchoolCode.isEmpty ? null : explicitSchoolCode,
            rememberMe: _rememberMe,
          );
      if (mounted && explicitSchoolCode.isEmpty && session.memberships.length > 1) {
        await _promptMultiSchoolSelection(session);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorMsg = UserFriendlyErrors.formatFor(e, s));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _promptMultiSchoolSelection(AuthSession session) async {
    final s = SeasStrings.of(context);
    final chosenId = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('اختر المدرسة للدخول إليها', 'Choose School Workspace')),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                s.t(
                  'حسابك مرتبط بأكثر من مدرسة — اختر المدرسة التي ترغب بالعمل عليها في هذه الجلسة:',
                  'Your account belongs to multiple schools — pick which school to enter:',
                ),
                style: const TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 10),
              for (final m in session.memberships)
                Card(
                  margin: const EdgeInsets.only(bottom: 6),
                  child: ListTile(
                    leading: Icon(
                      m.institutionId == session.institutionId
                          ? Icons.check_circle_rounded
                          : Icons.school_outlined,
                      color: SeasTheme.tealSecondary,
                    ),
                    title: Text(m.institutionName, style: const TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Text('${s.t("رمز المدرسة", "Code")}: ${m.institutionCode}'),
                    onTap: () => Navigator.of(ctx).pop(m.institutionId),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (chosenId != null && chosenId != session.institutionId) {
      await ref.read(authSessionProvider.notifier).switchActiveInstitution(chosenId);
    }
  }

  Future<void> _openForgotPasswordDialog() async {
    final s = SeasStrings.of(context);
    final emailCtrl = TextEditingController(text: _identifierCtrl.text.trim());
    String? err;
    var busy = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('استعادة كلمة المرور', 'Reset Password')),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  s.t(
                    'أدخل بريدك الإلكتروني المسجّل لإرسال رابط إعادة تعيين كلمة المرور.',
                    'Enter your registered email to receive a password reset link.',
                  ),
                  style: const TextStyle(fontSize: 13),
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
                          err = UserFriendlyErrors.formatFor(e, s);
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
    final actCodeCtrl = TextEditingController();
    final newPassCtrl = TextEditingController();
    String? err;
    var busy = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('تفعيل حساب طالب أو ولي أمر', 'Activate Student / Guardian Account')),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: instCodeCtrl,
                    decoration: InputDecoration(labelText: s.t('رمز المدرسة *', 'School Code *')),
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
                    controller: actCodeCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('رمز التفعيل من المدرسة *', 'School Activation Code *'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: newPassCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: s.t('كلمة المرور الجديدة (8 أحرف+) *', 'New Password (8+ chars) *'),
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
                              newPassword: newPassCtrl.text,
                            );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        if (mounted) {
                          setState(() {
                            _infoMsg = s.t(
                              'تم تفعيل الحساب بنجاح — يمكنك تسجيل الدخول الآن ✓',
                              'Account activated — you may now sign in ✓',
                            );
                          });
                        }
                      } catch (e) {
                        setDlg(() {
                          busy = false;
                          err = UserFriendlyErrors.formatFor(e, s);
                        });
                      }
                    },
              child: Text(busy ? '...' : s.t('تفعيل الحساب', 'Activate')),
            ),
          ],
        ),
      ),
    );
    instCodeCtrl.dispose();
    acadNumCtrl.dispose();
    actCodeCtrl.dispose();
    newPassCtrl.dispose();
  }

  Future<void> _openCreateSchoolWorkspaceDialog() async {
    final s = SeasStrings.of(context);
    final instNameCtrl = TextEditingController();
    final adminEmailCtrl = TextEditingController();
    final pinCtrl = TextEditingController();
    var category = InstitutionCategory.school;
    var busy = false;
    String? dialogError;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.t('إنشاء حساب مدرسة جديد', 'Create New School Workspace')),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: instNameCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('اسم المدرسة / المؤسسة *', 'School / Institution Name *'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<InstitutionCategory>(
                    isExpanded: true,
                    value: category,
                    decoration: InputDecoration(labelText: s.t('النوع', 'Type')),
                    items: [
                      for (final cat in InstitutionCategory.values)
                        DropdownMenuItem<InstitutionCategory>(
                          value: cat,
                          child: Text(s.isArabic ? cat.labelAr : cat.labelEn, maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => category = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: adminEmailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: s.t('البريد الإلكتروني أو اسم المستخدم للمدير *', 'Admin Email or Username *'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: pinCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: s.t('كلمة المرور (6 أحرف أو أرقام على الأقل) *', 'Password (min 6 chars) *'),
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
              onPressed: busy ? null : () => Navigator.of(ctx).pop(),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      if (instNameCtrl.text.trim().isEmpty ||
                          adminEmailCtrl.text.trim().isEmpty ||
                          pinCtrl.text.trim().length < 6) {
                        setDialogState(() {
                          dialogError = s.t(
                            'يرجى تعبئة الحقول المطلوبة وإدخال كلمة مرور من 6 أحرف على الأقل.',
                            'Fill all required fields with a password of at least 6 characters.',
                          );
                        });
                        return;
                      }
                      setDialogState(() {
                        busy = true;
                        dialogError = null;
                      });
                      try {
                        final emailVal = adminEmailCtrl.text.trim();
                        final defaultAdminName = emailVal.contains('@')
                            ? emailVal.split('@').first
                            : emailVal;
                        await ref.read(authSessionProvider.notifier).provisionInitialLocalAdmin(
                              institutionName: instNameCtrl.text.trim(),
                              institutionCode: 'school${DateTime.now().year}',
                              institutionType: category.wireValue,
                              adminFullName: defaultAdminName,
                              adminEmail: emailVal,
                              strongPin: pinCtrl.text.trim(),
                            );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      } catch (e) {
                        setDialogState(() {
                          busy = false;
                          dialogError = UserFriendlyErrors.formatFor(e, s);
                        });
                      }
                    },
              child: Text(busy ? '...' : s.t('إنشاء والدخول', 'Create & Sign In')),
            ),
          ],
        ),
      ),
    );

    instNameCtrl.dispose();
    adminEmailCtrl.dispose();
    pinCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 860;
          final formColumn = _buildLoginFormSection(s, tokens, isDark, showBrandLockup: !isWide);

          if (!isWide) {
            return Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: isDark
                      ? const [Color(0xFF06101B), Color(0xFF0C2137)]
                      : const [Color(0xFFEEF4FB), Color(0xFFF8FAFD)],
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                ),
              ),
              child: SafeArea(
                child: Column(
                  children: [
                    _buildTopUtilityBar(s, tokens, isDark),
                    Expanded(
                      child: Center(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 460),
                            child: Container(
                              padding: const EdgeInsets.all(20),
                              decoration: BoxDecoration(
                                color: tokens.cardSurface,
                                borderRadius: BorderRadius.circular(24),
                                border: Border.all(color: tokens.cardBorder),
                                boxShadow: isDark
                                    ? null
                                    : [
                                        BoxShadow(
                                          color: tokens.primaryNavy.withAlpha(18),
                                          blurRadius: 26,
                                          offset: const Offset(0, 12),
                                        ),
                                      ],
                              ),
                              child: Material(
                                type: MaterialType.transparency,
                                child: formColumn,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          return Row(
            children: [
              // Next-Gen Branded Showcase Panel (Desktop Split-Screen with Radial Light Orbs)
              Expanded(
                flex: 5,
                child: Container(
                  decoration: BoxDecoration(gradient: tokens.heroGradient),
                  child: Stack(
                    children: [
                      Positioned(
                        top: -80,
                        right: -60,
                        child: Container(
                          width: 260,
                          height: 260,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: tokens.tealAccent.withAlpha(36),
                          ),
                        ),
                      ),
                      Positioned(
                        bottom: -100,
                        left: -70,
                        child: Container(
                          width: 280,
                          height: 280,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: tokens.goldAccent.withAlpha(24),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(48),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            SeasBrandLockup(
                              variant: SeasLogoVariant.onDark,
                              showTagline: true,
                              isArabic: s.isArabic,
                            ),
                            const SizedBox(height: 36),
                            _heroBullet(
                              Icons.auto_awesome_outlined,
                              s.t('تصحيح آلي فوري للنماذج المتعددة (A–D)', 'Instant Multi-Form Grading (A–D)'),
                            ),
                            const SizedBox(height: 16),
                            _heroBullet(
                              Icons.school_outlined,
                              s.t('إدارة مدرسية مترابطة: الطلاب، المعلمون، الجدول والرسوم',
                                  'Unified School Operations: Students, Teachers, Timetable & Fees'),
                            ),
                            const SizedBox(height: 16),
                            _heroBullet(
                              Icons.family_restroom_outlined,
                              s.t('تطبيق جوال مستقل للإدارة التنفيذية والمعلم وولي الأمر',
                                  'Dedicated Mobile Companion for Principals, Teachers & Parents'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // Minimalist Elevated Auth Column
              Expanded(
                flex: 6,
                child: Container(
                  color: tokens.pageBackground,
                  child: Column(
                    children: [
                      _buildTopUtilityBar(s, tokens, isDark),
                      Expanded(
                        child: Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 20),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 440),
                              child: Container(
                                padding: const EdgeInsets.all(28),
                                decoration: BoxDecoration(
                                  color: tokens.cardSurface,
                                  borderRadius: BorderRadius.circular(24),
                                  border: Border.all(color: tokens.cardBorder),
                                  boxShadow: isDark
                                      ? null
                                      : [
                                          BoxShadow(
                                            color: tokens.primaryNavy.withAlpha(16),
                                            blurRadius: 28,
                                            offset: const Offset(0, 14),
                                          ),
                                        ],
                                ),
                                child: Material(
                                  type: MaterialType.transparency,
                                  child: formColumn,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _heroBullet(IconData icon, String text) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: SeasTheme.tealSecondary.withAlpha(42),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: Colors.white, size: 20),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w500,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTopUtilityBar(SeasStrings s, SeasTokens tokens, bool isDark) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton.icon(
            onPressed: () => unawaited(ref.read(appLocaleProvider.notifier).toggleLocale()),
            icon: const Icon(Icons.translate, size: 17),
            label: Text(s.switchLanguage, style: const TextStyle(fontSize: 12.5)),
          ),
          IconButton(
            tooltip: s.toggleTheme,
            icon: Icon(isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined, size: 20),
            onPressed: () => unawaited(ref.read(appThemeModeProvider.notifier).toggleThemeMode()),
          ),
        ],
      ),
    );
  }

  Widget _buildLoginFormSection(
    SeasStrings s,
    SeasTokens tokens,
    bool isDark, {
    required bool showBrandLockup,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showBrandLockup) ...[
          Center(
            child: SeasBrandLockup(
              variant: isDark ? SeasLogoVariant.onDark : SeasLogoVariant.onLight,
              showTagline: true,
              isArabic: s.isArabic,
            ),
          ),
          const SizedBox(height: 28),
        ],
        Text(
          s.t('تسجيل الدخول', 'Sign In'),
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w800,
            color: tokens.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          s.t('أدخل بيانات حسابك للمتابعة إلى SEAS OMR', 'Enter your credentials to continue to SEAS OMR'),
          style: TextStyle(fontSize: 13.5, color: tokens.textSecondary),
        ),
        const SizedBox(height: 24),
        TextField(
          controller: _identifierCtrl,
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: s.t('البريد الإلكتروني أو اسم المستخدم', 'Email or Username'),
            prefixIcon: const Icon(Icons.person_outline),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _passwordCtrl,
          obscureText: _obscurePass,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
            labelText: s.passwordLabel,
            prefixIcon: const Icon(Icons.lock_outline),
            suffixIcon: IconButton(
              icon: Icon(_obscurePass ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              onPressed: () => setState(() => _obscurePass = !_obscurePass),
            ),
          ),
          onSubmitted: (_) => unawaited(_submitUnifiedSignIn()),
        ),
        const SizedBox(height: 8),
        if (_showSchoolCodeField) ...[
          const SizedBox(height: 6),
          TextField(
            controller: _schoolCodeCtrl,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: s.t('رمز المدرسة (مثال: najah — اختياري)', 'School Code (optional)'),
              prefixIcon: const Icon(Icons.domain_outlined),
              suffixIcon: IconButton(
                tooltip: s.t('إخفاء', 'Hide'),
                icon: const Icon(Icons.close, size: 18),
                onPressed: () => setState(() {
                  _schoolCodeCtrl.clear();
                  _showSchoolCodeField = false;
                }),
              ),
            ),
            onSubmitted: (_) => unawaited(_submitUnifiedSignIn()),
          ),
          const SizedBox(height: 4),
        ] else
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
              onPressed: () => setState(() => _showSchoolCodeField = true),
              icon: const Icon(Icons.domain_outlined, size: 16),
              label: Text(
                s.t('تعمل في أكثر من مدرسة؟ حدّد رمز المدرسة', 'Multi-school account? Specify school code'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
        Row(
          children: [
            Expanded(
              child: CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(s.t('تذكّرني', 'Remember me'), style: const TextStyle(fontSize: 13)),
                value: _rememberMe,
                onChanged: (v) => setState(() => _rememberMe = v ?? true),
              ),
            ),
            TextButton(
              onPressed: _submitting ? null : () => unawaited(_openForgotPasswordDialog()),
              child: Text(s.t('نسيت كلمة المرور؟', 'Forgot password?'), style: const TextStyle(fontSize: 12.5)),
            ),
          ],
        ),
        const SizedBox(height: 14),
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 50),
          child: FilledButton(
            onPressed: _submitting ? null : () => unawaited(_submitUnifiedSignIn()),
            child: _submitting
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : Text(
                    s.signInCloud,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                  ),
          ),
        ),
        if (_infoMsg != null) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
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
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: tokens.danger.withAlpha(24),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.danger),
            ),
            child: Text(
              _errorMsg!,
              style: TextStyle(color: tokens.danger, fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
        const SizedBox(height: 22),
        const Divider(),
        const SizedBox(height: 8),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 8,
          runSpacing: 4,
          children: [
            TextButton.icon(
              onPressed: _submitting ? null : () => unawaited(_openPortalActivationDialog()),
              icon: const Icon(Icons.key_outlined, size: 17),
              label: Text(
                s.t('تفعيل حساب طالب / ولي أمر', 'Activate Student / Guardian'),
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
            TextButton.icon(
              onPressed: _submitting ? null : () => unawaited(_openCreateSchoolWorkspaceDialog()),
              icon: const Icon(Icons.add_business_outlined, size: 17),
              label: Text(
                s.t('إنشاء حساب مدرسة جديد', 'New School Setup'),
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
