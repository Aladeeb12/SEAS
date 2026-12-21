import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../domain/entities/pilot_entities.dart';

/// Official Meta WhatsApp Business Cloud API Integration Settings Screen (P2 Readiness).
///
/// Security & Honesty Rules:
/// - Official Meta Cloud API ONLY — ZERO WhatsApp Web / QR hacks.
/// - NEVER stores or displays Meta Access Tokens or App Secrets in Flutter!
///   Credentials live strictly in server-side `private.whatsapp_credentials`.
/// - Explicitly distinguishes `disabled`, `mock_testing` (local testing ONLY),
///   and `meta_cloud_api` so mock mode NEVER masquerades as a real connection.
class WhatsappSettingsScreen extends ConsumerStatefulWidget {
  final String institutionId;

  const WhatsappSettingsScreen({super.key, required this.institutionId});

  @override
  ConsumerState<WhatsappSettingsScreen> createState() => _WhatsappSettingsScreenState();
}

class _WhatsappSettingsScreenState extends ConsumerState<WhatsappSettingsScreen> {
  final TextEditingController _phoneIdCtrl = TextEditingController();
  final TextEditingController _wabaIdCtrl = TextEditingController();
  final TextEditingController _displayPhoneCtrl = TextEditingController();
  final TextEditingController _rateLimitCtrl = TextEditingController(text: '500');
  String _providerMode = 'disabled';
  bool _isEnabled = false;
  bool _hydrated = false;

  @override
  void dispose() {
    _phoneIdCtrl.dispose();
    _wabaIdCtrl.dispose();
    _displayPhoneCtrl.dispose();
    _rateLimitCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);

    return StreamBuilder<WhatsappConfigEntity?>(
      stream: pilotRepo.watchWhatsappConfig(widget.institutionId),
      builder: (context, snap) {
        final cfg = snap.data;
        if (!_hydrated && cfg != null) {
          _hydrated = true;
          _providerMode = cfg.providerMode;
          _isEnabled = cfg.isEnabled;
          _phoneIdCtrl.text = cfg.phoneNumberId ?? '';
          _wabaIdCtrl.text = cfg.wabaId ?? '';
          _displayPhoneCtrl.text = cfg.displayPhone ?? '';
          _rateLimitCtrl.text = '${cfg.dailyRateLimit}';
        }

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              color: _providerMode == 'mock_testing'
                  ? tokens.warning.withAlpha(28)
                  : tokens.subtleSurface,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.t('تكامل WhatsApp Business Cloud API الرسمي (Meta)',
                          'Official Meta WhatsApp Business Cloud API Integration'),
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _providerMode == 'mock_testing'
                          ? s.t(
                              'تنبيه: الوضع التجريبي (Mock Testing) مفعل — يتم تسجيل الرسائل محلياً للاختبار فقط ولا يتم إرسال أي رسائل واتساب حقيقية.',
                              'Notice: Mock Testing Mode active — logs test messages only; ZERO real WhatsApp messages are delivered.',
                            )
                          : s.t(
                              'التكامل يعتمد حصراً على Meta Cloud API الرسمي. لا تُخزّن مفاتيح Access Token في التطبيق إطلاقاً؛ بل تُدار خادمياً في private.whatsapp_credentials عبر Edge Functions.',
                              'Uses official Meta Cloud API exclusively. Access tokens are NEVER stored in Flutter; they are secured server-side in private.whatsapp_credentials.',
                            ),
                      style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(s.t('تفعيل قناة إشعارات WhatsApp للمؤسسة', 'Enable WhatsApp Notification Channel')),
                      value: _isEnabled,
                      onChanged: (v) => setState(() => _isEnabled = v),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      value: _providerMode,
                      decoration: InputDecoration(labelText: s.t('وضع المزوّد', 'Provider Mode')),
                      items: [
                        DropdownMenuItem<String>(value: 'disabled', child: Text(s.t('معطّل (Disabled)', 'Disabled'))),
                        DropdownMenuItem<String>(
                            value: 'meta_cloud_api',
                            child: Text(s.t('Meta WhatsApp Cloud API الرسمي', 'Official Meta Cloud API'))),
                        DropdownMenuItem<String>(
                            value: 'mock_testing',
                            child: Text(s.t('وضع اختبار محلي فقط (Mock — بدون إرسال حقيقي)', 'Mock Testing Only (No Real Delivery)'))),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _providerMode = v);
                      },
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _phoneIdCtrl,
                      decoration: InputDecoration(labelText: s.t('معرّف رقم الهاتف (Meta Phone Number ID)', 'Meta Phone Number ID')),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _wabaIdCtrl,
                      decoration: InputDecoration(labelText: s.t('معرّف حساب الأعمال (WABA ID)', 'WhatsApp Business Account ID (WABA)')),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _displayPhoneCtrl,
                      decoration: InputDecoration(labelText: s.t('رقم العرض الرسمي (+967...)', 'Official Display Phone (+967...)')),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _rateLimitCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(labelText: s.t('الحد اليومي للرسائل (Rate Limit)', 'Daily Message Rate Limit')),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        final savedMsg = s.t('تم حفظ إعدادات تكامل WhatsApp ✓', 'WhatsApp readiness settings saved ✓');
                        await pilotRepo.saveWhatsappConfig(
                          institutionId: widget.institutionId,
                          providerMode: _providerMode,
                          phoneNumberId: _phoneIdCtrl.text.trim().isEmpty ? null : _phoneIdCtrl.text.trim(),
                          wabaId: _wabaIdCtrl.text.trim().isEmpty ? null : _wabaIdCtrl.text.trim(),
                          displayPhone: _displayPhoneCtrl.text.trim().isEmpty ? null : _displayPhoneCtrl.text.trim(),
                          isEnabled: _isEnabled,
                          dailyRateLimit: int.tryParse(_rateLimitCtrl.text.trim()) ?? 500,
                        );
                        if (!mounted) return;
                        messenger.showSnackBar(SnackBar(content: Text(savedMsg)));
                      },
                      icon: const Icon(Icons.save_outlined),
                      label: Text(s.save),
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
