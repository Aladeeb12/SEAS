import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/config/app_platform.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../domain/entities/user_account_entity.dart';

/// Unified Multi-Role Login Screen connecting Institution Admins, Instructors/Graders,
/// and Read-Only Learners/Guardians across Schools, Institutes, Universities & Training Centers.
class UnifiedLoginScreen extends ConsumerStatefulWidget {
  const UnifiedLoginScreen({super.key});

  @override
  ConsumerState<UnifiedLoginScreen> createState() => _UnifiedLoginScreenState();
}

class _UnifiedLoginScreenState extends ConsumerState<UnifiedLoginScreen> {
  int _portalMode = 0; // 0: Staff (Admin / Instructor / Grader), 1: Learner / Guardian Read-Only
  bool _cloudStaffMode = false;

  // Staff controllers
  final TextEditingController _staffUserCtrl = TextEditingController(text: 'admin');
  final TextEditingController _staffPinCtrl = TextEditingController(text: '1234');
  final TextEditingController _cloudEmailCtrl = TextEditingController();
  final TextEditingController _cloudPassCtrl = TextEditingController();

  // Learner / Guardian read-only controllers
  final TextEditingController _instCodeCtrl = TextEditingController(text: 'seas2026');
  final TextEditingController _learnerIdCtrl = TextEditingController();
  final TextEditingController _phoneCtrl = TextEditingController();

  bool _submitting = false;
  String? _errorMsg;
  InstitutionEntity? _primaryInstitution;
  List<UserAccountEntity> _localAccounts = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_loadLocalBootstrap());
  }

  Future<void> _loadLocalBootstrap() async {
    try {
      final studentRepo = ref.read(studentRepositoryProvider);
      final userRepo = ref.read(userManagementRepositoryProvider);
      final inst = await ref.read(supabaseAuthServiceProvider).ensureLocalWorkspaceBootstrapped(
            studentRepo: studentRepo,
            userRepo: userRepo,
          );
      final accounts = await userRepo.listActiveAccounts(inst.id);
      if (!mounted) return;
      setState(() {
        _primaryInstitution = inst;
        _localAccounts = accounts;
        _instCodeCtrl.text = inst.code;
      });
    } catch (_) {
      // Keep default form values if local DB is still warming up
    }
  }

  @override
  void dispose() {
    _staffUserCtrl.dispose();
    _staffPinCtrl.dispose();
    _cloudEmailCtrl.dispose();
    _cloudPassCtrl.dispose();
    _instCodeCtrl.dispose();
    _learnerIdCtrl.dispose();
    _phoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _submitStaffLogin() async {
    setState(() {
      _submitting = true;
      _errorMsg = null;
    });

    try {
      if (_cloudStaffMode) {
        if (_cloudEmailCtrl.text.trim().isEmpty || _cloudPassCtrl.text.isEmpty) {
          throw Exception('يرجى إدخال البريد الإلكتروني وكلمة المرور للحساب السحابي.');
        }
        await ref.read(authSessionProvider.notifier).signInWithCloud(
              email: _cloudEmailCtrl.text.trim(),
              password: _cloudPassCtrl.text,
            );
      } else {
        if (_staffUserCtrl.text.trim().isEmpty) {
          throw Exception('يرجى إدخال اسم المستخدم أو البريد الإلكتروني.');
        }
        await ref.read(authSessionProvider.notifier).signInLocal(
              emailOrUsername: _staffUserCtrl.text.trim(),
              pinOrPassword: _staffPinCtrl.text,
            );
      }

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

  Future<void> _submitLearnerPortalLogin() async {
    setState(() {
      _submitting = true;
      _errorMsg = null;
    });

    try {
      await ref.read(authSessionProvider.notifier).signInLearnerPortal(
            institutionCode: _instCodeCtrl.text.trim(),
            academicNumber: _learnerIdCtrl.text.trim(),
            guardianPhone: _phoneCtrl.text.trim(),
          );
    } catch (e) {
      if (mounted) {
        setState(() => _errorMsg = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final logoBytes = _primaryInstitution?.logoBytes;

    return Scaffold(
      backgroundColor: SeasTheme.surfaceLight,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Card(
              elevation: 2,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Institution / System Brand Header
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (logoBytes != null)
                          ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Image.memory(logoBytes, width: 58, height: 58, fit: BoxFit.contain),
                          )
                        else
                          Container(
                            width: 58,
                            height: 58,
                            decoration: BoxDecoration(
                              color: SeasTheme.navyPrimary,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: const Icon(Icons.fact_check_rounded, color: Colors.white, size: 32),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _primaryInstitution?.name ?? 'نظام SEAS OMR الذكي',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: SeasTheme.navyPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'منصة أتمتة وتصحيح الاختبارات للمدارس والمعاهد والجامعات ومراكز التدريب (${AppPlatform.platformCode.toUpperCase()})',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12.5, color: Colors.black54),
                    ),
                    const SizedBox(height: 18),

                    // Portal Selector (Staff vs Learner/Guardian Read-Only)
                    SegmentedButton<int>(
                      segments: const [
                        ButtonSegment<int>(
                          value: 0,
                          icon: Icon(Icons.admin_panel_settings_outlined),
                          label: Text('الإدارة والكادر التعليمي'),
                        ),
                        ButtonSegment<int>(
                          value: 1,
                          icon: Icon(Icons.visibility_outlined),
                          label: Text('المتعلّم / ولي الأمر'),
                        ),
                      ],
                      selected: <int>{_portalMode},
                      onSelectionChanged: (s) => setState(() {
                        _portalMode = s.first;
                        _errorMsg = null;
                      }),
                    ),
                    const SizedBox(height: 18),

                    if (_portalMode == 0) _buildStaffForm() else _buildLearnerPortalForm(),

                    if (_errorMsg != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFEE2E2),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: SeasTheme.dangerRed),
                        ),
                        child: Text(
                          _errorMsg!,
                          style: const TextStyle(
                            color: SeasTheme.dangerRed,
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

  Widget _buildStaffForm() {
    final staffAccounts = _localAccounts.where((a) => a.role.isStaff).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            ChoiceChip(
              label: const Text('دخول محلي أوفلاين'),
              selected: !_cloudStaffMode,
              onSelected: (_) => setState(() {
                _cloudStaffMode = false;
                _errorMsg = null;
              }),
            ),
            const SizedBox(width: 8),
            ChoiceChip(
              label: const Text('دخول سحابي (Supabase)'),
              selected: _cloudStaffMode,
              onSelected: (_) => setState(() {
                _cloudStaffMode = true;
                _errorMsg = null;
              }),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (!_cloudStaffMode) ...[
          if (staffAccounts.isNotEmpty) ...[
            const Text(
              'الحسابات المسجّلة في المؤسسة (اختر حساباً للدخول السريع):',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.black54),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final acc in staffAccounts)
                  ActionChip(
                    avatar: Icon(
                      acc.role.wireValue == 'admin' ? Icons.shield_outlined : Icons.person_outline,
                      size: 16,
                    ),
                    label: Text('${acc.fullName} (${acc.role.labelAr.split(' ').first})'),
                    onPressed: () {
                      setState(() {
                        _staffUserCtrl.text = acc.emailOrUsername;
                        if (acc.emailOrUsername == 'admin') {
                          _staffPinCtrl.text = '1234';
                        } else {
                          _staffPinCtrl.clear();
                        }
                      });
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _staffUserCtrl,
            decoration: const InputDecoration(
              labelText: 'اسم المستخدم أو البريد الإلكتروني',
              prefixIcon: Icon(Icons.person_outline),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _staffPinCtrl,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'رمز الدخول / كلمة المرور المحلية',
              helperText: 'الحساب الافتراضي لأول تشغيل: admin / الرمز 1234 (يمكنك تغييره من الإدارة)',
              prefixIcon: Icon(Icons.lock_outline),
            ),
            onSubmitted: (_) => unawaited(_submitStaffLogin()),
          ),
        ] else ...[
          TextField(
            controller: _cloudEmailCtrl,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              labelText: 'البريد الإلكتروني (حساب Supabase)',
              prefixIcon: Icon(Icons.email_outlined),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _cloudPassCtrl,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'كلمة المرور السحابية',
              prefixIcon: Icon(Icons.vpn_key_outlined),
            ),
            onSubmitted: (_) => unawaited(_submitStaffLogin()),
          ),
        ],
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _submitting ? null : () => unawaited(_submitStaffLogin()),
          icon: Icon(_cloudStaffMode ? Icons.cloud_done_outlined : Icons.login),
          label: Text(
            _submitting
                ? 'جاري التحقق من الصلاحيات...'
                : (_cloudStaffMode ? 'تسجيل الدخول السحابي' : 'تسجيل الدخول إلى النظام'),
          ),
          style: FilledButton.styleFrom(
            backgroundColor: SeasTheme.navyPrimary,
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
        ),
      ],
    );
  }

  Widget _buildLearnerPortalForm() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: const Color(0xFFE0F2FE),
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Text(
            'بوابة عرض النتائج فقط (Read-Only): تتيح للمتعلّم أو ولي الأمر الاطلاع على درجات الاختبارات المنشورة دون أي صلاحية للتعديل أو الوصول لبيانات الآخرين.',
            style: TextStyle(fontSize: 12, color: SeasTheme.navyPrimary, fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _instCodeCtrl,
          decoration: const InputDecoration(
            labelText: 'رمز المؤسسة التعليمية / التدريبية',
            prefixIcon: Icon(Icons.business_outlined),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _learnerIdCtrl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'الرقم التعريفي / الأكاديمي',
            prefixIcon: Icon(Icons.badge_outlined),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _phoneCtrl,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(
            labelText: 'رقم الجوال المسجل أو آخر 4 أرقام للتحقق (إن وُجد)',
            prefixIcon: Icon(Icons.phone_outlined),
          ),
          onSubmitted: (_) => unawaited(_submitLearnerPortalLogin()),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _submitting ? null : () => unawaited(_submitLearnerPortalLogin()),
          icon: const Icon(Icons.school_outlined),
          label: Text(_submitting ? 'جاري جلب النتائج...' : 'عرض نتائج الاختبارات'),
          style: FilledButton.styleFrom(
            backgroundColor: SeasTheme.tealSecondary,
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
        ),
      ],
    );
  }
}
