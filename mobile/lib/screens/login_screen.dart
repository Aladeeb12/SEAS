import 'dart:async';

import 'package:flutter/material.dart';

import '../services/sync_service.dart';
import '../src/features/omr_grading/presentation/screens/sheet_studio_and_omr_lab_screen.dart';
import 'exams_offline_screen.dart';
import 'student_portal_screen.dart';

/// Multi-Tenant Username-Only Login Screen (No Email!) with Role-Aware Routing (Req 1, 4).
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _serverCtrl = TextEditingController(text: 'http://192.168.1.10:8000');
  final _instCtrl = TextEditingController(text: 'alamal');
  final _userCtrl = TextEditingController(text: 'teacher');
  final _passCtrl = TextEditingController(text: 'teacher123');
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(
      SyncService.instance.getServerUrl().then((url) {
        if (mounted) _serverCtrl.text = url;
      }),
    );
    unawaited(
      SyncService.instance.getTenantUsername().then((t) {
        if (mounted) _instCtrl.text = t;
      }),
    );
  }

  Future<void> _handleLogin() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await SyncService.instance.login(
        serverUrl: _serverCtrl.text,
        institutionUsername: _instCtrl.text,
        username: _userCtrl.text,
        password: _passCtrl.text,
      );
      if (!mounted) return;
      final userMap = (res['user'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
      final role = (userMap['role'] as String?) ?? 'TEACHER';
      if (role == 'STUDENT_PARENT') {
        unawaited(
          Navigator.of(context).pushReplacement<void, void>(
            MaterialPageRoute<void>(builder: (_) => const StudentPortalScreen()),
          ),
        );
      } else {
        unawaited(
          Navigator.of(context).pushReplacement<void, void>(
            MaterialPageRoute<void>(builder: (_) => const ExamsOfflineScreen()),
          ),
        );
      }
    } catch (e) {
      setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _continueOffline() {
    unawaited(
      Navigator.of(context).pushReplacement<void, void>(
        MaterialPageRoute<void>(builder: (_) => const ExamsOfflineScreen()),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF1B365D),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Card(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Icon(Icons.qr_code_scanner, size: 52, color: Color(0xFF0D9488)),
                    const SizedBox(height: 10),
                    const Text(
                      'نظام SEAS — المصحح الذكي',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold, color: Color(0xFF1B365D)),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'دخول مباشر باسم مستخدم المؤسسة (معلم / مصحح / طالب)',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12.5, color: Colors.black54),
                    ),
                    const SizedBox(height: 18),
                    if (_error != null)
                      Container(
                        padding: const EdgeInsets.all(10),
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.red.shade200),
                        ),
                        child: Text(_error!, style: TextStyle(color: Colors.red.shade800, fontSize: 13)),
                      ),
                    TextField(
                      controller: _serverCtrl,
                      decoration: const InputDecoration(
                        labelText: 'عنوان الخادم المحلي (LAN)',
                        prefixIcon: Icon(Icons.lan),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _instCtrl,
                      decoration: const InputDecoration(
                        labelText: 'اسم مستخدم المؤسسة (مثال: alamal)',
                        prefixIcon: Icon(Icons.business),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _userCtrl,
                      decoration: const InputDecoration(
                        labelText: 'اسم المستخدم (teacher / grader / رقم الطالب)',
                        prefixIcon: Icon(Icons.person),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _passCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'كلمة المرور',
                        prefixIcon: Icon(Icons.lock),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _loading ? null : _handleLogin,
                      icon: const Icon(Icons.login),
                      label: Text(_loading ? 'جاري التحقق...' : 'تسجيل الدخول'),
                      style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _continueOffline,
                      icon: const Icon(Icons.wifi_off),
                      label: const Text('متابعة المسح دون إنترنت (الحزم المحفوظة)'),
                    ),
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: () {
                        unawaited(
                          Navigator.of(context).push<void>(
                            MaterialPageRoute<void>(
                              builder: (_) => const SheetStudioAndOmrLabScreen(),
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.picture_as_pdf),
                      label: const Text('استوديو ورقة الإجابة ومختبر التصحيح (v3.0 أوفلاين)'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
