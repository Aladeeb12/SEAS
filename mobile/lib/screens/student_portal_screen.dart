import 'dart:async';

import 'package:flutter/material.dart';

import '../services/sync_service.dart';

/// Read-Only Student / Parent Results Screen (Req 4).
class StudentPortalScreen extends StatefulWidget {
  const StudentPortalScreen({super.key});

  @override
  State<StudentPortalScreen> createState() => _StudentPortalScreenState();
}

class _StudentPortalScreenState extends State<StudentPortalScreen> {
  Map<String, dynamic>? _data;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await SyncService.instance.fetchStudentPortalResults();
      if (mounted) setState(() => _data = res);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final student = _data?['student'] as Map<String, dynamic>?;
    final results =
        (_data?['results'] as List<dynamic>? ?? const <dynamic>[]).cast<Map<String, dynamic>>();

    return Scaffold(
      appBar: AppBar(title: const Text('نتائج الطالب (عرض فقط)')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Padding(padding: const EdgeInsets.all(20), child: Text(_error!)))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      if (student != null)
                        Card(
                          color: const Color(0xFF1B365D),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                          child: Padding(
                            padding: const EdgeInsets.all(18),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  student['full_name'] as String? ?? '',
                                  style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'الرقم: ${student['student_code']} • ${student['academic_unit_name'] ?? ''}',
                                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                                ),
                              ],
                            ),
                          ),
                        ),
                      const SizedBox(height: 14),
                      if (results.isEmpty)
                        const Card(
                          child: Padding(
                            padding: EdgeInsets.all(20),
                            child: Text('لا توجد نتائج منشورة حتى الآن.', textAlign: TextAlign.center),
                          ),
                        ),
                      for (final r in results)
                        Card(
                          margin: const EdgeInsets.only(bottom: 10),
                          child: ListTile(
                            title: Text(r['exam_title'] as String? ?? '', style: const TextStyle(fontWeight: FontWeight.bold)),
                            subtitle: Text(
                              '${r['subject_name']} • ف1: ${r['section1_earned']}/${r['section1_total']} | ف2: ${r['section2_earned']}/${r['section2_total']}',
                            ),
                            trailing: r['is_graded'] == true
                                ? Chip(
                                    label: Text('${r['total_score']}/${r['total_marks']} (${r['percentage']}%)'),
                                    backgroundColor: const Color(0xFF0D9488),
                                    labelStyle: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                                  )
                                : const Chip(label: Text('قيد التصحيح')),
                          ),
                        ),
                    ],
                  ),
                ),
    );
  }
}
