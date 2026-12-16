import 'dart:async';

import 'package:flutter/material.dart';

import '../models/exam_bundle.dart';
import '../services/local_db.dart';
import '../services/sync_service.dart';
import 'camera_scanner_screen.dart';

/// Offline-First Exams List: download exam bundles locally & sync pending graded sheets (FR-09, FR-15).
class ExamsOfflineScreen extends StatefulWidget {
  const ExamsOfflineScreen({super.key});

  @override
  State<ExamsOfflineScreen> createState() => _ExamsOfflineScreenState();
}

class _ExamsOfflineScreenState extends State<ExamsOfflineScreen> {
  List<OfflineExamBundle> _cachedBundles = [];
  List<Map<String, dynamic>> _remoteExams = [];
  int _pendingSyncCount = 0;
  bool _syncing = false;
  String _role = 'TEACHER';
  Map<String, bool> _perms = {};
  String? _statusMsg;

  @override
  void initState() {
    super.initState();
    unawaited(_loadRole());
    unawaited(_refreshAll());
  }

  Future<void> _loadRole() async {
    final role = await SyncService.instance.getUserRole();
    final perms = await SyncService.instance.getPermissions();
    if (mounted) {
      setState(() {
        _role = role;
        _perms = perms;
      });
    }
  }

  Future<void> _refreshAll() async {
    final cached = await LocalDb.instance.listCachedBundles();
    final pending = await LocalDb.instance.countPendingSync();
    if (mounted) {
      setState(() {
        _cachedBundles = cached;
        _pendingSyncCount = pending;
      });
    }
    try {
      final remote = await SyncService.instance.fetchRemoteExams();
      if (mounted) setState(() => _remoteExams = remote);
    } catch (_) {
      // Offline mode: safely keep cached bundles only
    }
  }

  Future<void> _downloadBundle(String examId) async {
    setState(() => _statusMsg = 'جاري تنزيل حزمة الاختبار للعمل دون إنترنت...');
    try {
      await SyncService.instance.downloadExamBundleForOffline(examId);
      await _refreshAll();
      setState(() => _statusMsg = 'تم حفظ الاختبار ومفاتيح الإجابة محلياً بنجاح.');
    } catch (e) {
      setState(() => _statusMsg = 'تعذر التنزيل: $e');
    }
  }

  Future<void> _syncNow() async {
    setState(() => _syncing = true);
    try {
      final count = await SyncService.instance.pushPendingSheets();
      await _refreshAll();
      setState(() => _statusMsg = count > 0 ? 'تمت مزامنة $count ورقة إجابة مع الخادم بنجاح.' : 'جميع السجلات متزامنة بالفعل.');
    } catch (e) {
      setState(() => _statusMsg = 'تعذرت المزامنة حالياً (سيتم الحفظ محلياً وإعادة المحاولة): $e');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cachedIds = _cachedBundles.map((b) => b.examId).toSet();

    return Scaffold(
      appBar: AppBar(
        title: Text(_role == 'GRADER' ? 'المصحح — تصوير ورفع الأوراق' : 'الاختبارات — التصحيح الآلي'),
        actions: [
          IconButton(
            onPressed: _syncing ? null : _syncNow,
            icon: Badge(
              isLabelVisible: _pendingSyncCount > 0,
              label: Text('$_pendingSyncCount'),
              child: const Icon(Icons.sync),
            ),
            tooltip: 'مزامنة النتائج المعلقة',
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refreshAll,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_role == 'GRADER')
              Container(
                padding: const EdgeInsets.all(10),
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.amber.shade300),
                ),
                child: const Text(
                  'دور المصحح: مقتصر على تصوير ورفع أوراق الإجابة للنظام فقط.',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                ),
              ),
            if (_role == 'TEACHER' && _perms['scan_sheets'] == false)
              Container(
                padding: const EdgeInsets.all(10),
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text(
                  'صلاحية التصحيح والمسح محجوبة حالياً من قبل مدير المؤسسة.',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                ),
              ),
            if (_statusMsg != null)
              Container(
                padding: const EdgeInsets.all(12),
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: const Color(0xFFE0F2FE),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(_statusMsg!, style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
            Text(
              'الاختبارات الجاهزة للمسح دون إنترنت (${_cachedBundles.length})',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFF1B365D)),
            ),
            const SizedBox(height: 8),
            if (_cachedBundles.isEmpty)
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('قم بتنزيل حزمة اختبار واحد على الأقل من القائمة أدناه للبدء في المسح بالكاميرا.'),
                ),
              ),
            for (final bundle in _cachedBundles)
              Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFF0D9488),
                    foregroundColor: Colors.white,
                    child: Icon(Icons.offline_pin),
                  ),
                  title: Text(bundle.title, style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text('${bundle.subjectName} • ${bundle.questionCount} سؤال • ${bundle.sheetsByQr.length} ورقة'),
                  trailing: FilledButton.icon(
                    onPressed: () async {
                      await Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(builder: (_) => CameraScannerScreen(bundle: bundle)),
                      );
                      await _refreshAll();
                    },
                    icon: const Icon(Icons.camera_alt, size: 18),
                    label: const Text('مسح'),
                  ),
                ),
              ),
            const SizedBox(height: 20),
            Text(
              'الاختبارات المتوفرة على الخادم المحلي (${_remoteExams.length})',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFF1B365D)),
            ),
            const SizedBox(height: 8),
            for (final ex in _remoteExams)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  title: Text(ex['title'] as String? ?? '', style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text('${ex['subject_name'] ?? ''} • ${ex['academic_unit_name'] ?? ''}'),
                  trailing: OutlinedButton.icon(
                    onPressed: () => _downloadBundle(ex['id'] as String),
                    icon: Icon(cachedIds.contains(ex['id']) ? Icons.refresh : Icons.download),
                    label: Text(cachedIds.contains(ex['id']) ? 'تحديث' : 'تنزيل'),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
