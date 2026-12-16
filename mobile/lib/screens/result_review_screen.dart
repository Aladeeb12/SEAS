import 'package:flutter/material.dart';

import '../models/exam_bundle.dart';
import '../services/local_db.dart';
import '../services/sync_service.dart';

/// Instant Result & Orange Anomaly Alert Review Screen (FR-13, FR-14, Fig 3.10).
class ResultReviewScreen extends StatefulWidget {
  final LocalGradedSheet sheet;
  const ResultReviewScreen({super.key, required this.sheet});

  @override
  State<ResultReviewScreen> createState() => _ResultReviewScreenState();
}

class _ResultReviewScreenState extends State<ResultReviewScreen> {
  static const _optAr = {'1': '1', '2': '2', '3': '3', '4': '4', 'T': 'ص', 'F': 'خ', 'BLANK': 'فارغ', 'MULTI': 'مزدوج'};

  Future<void> _overrideQuestion(GradedQuestionItem item, String newOpt) async {
    setState(() {
      item.detectedOption = newOpt;
      item.flagStatus = 'MANUAL_OVERRIDE';
      widget.sheet.recalculate();
    });
    await LocalDb.instance.saveGradedSheetLocally(widget.sheet);
    final synced = await SyncService.instance.pushPendingSheets().catchError((Object _) => 0);
    if (mounted && synced > 0) {
      setState(() => widget.sheet.syncStatus = 'SYNCED');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.sheet;
    final pct = s.totalMarks > 0 ? ((s.totalScore / s.totalMarks) * 100).toStringAsFixed(1) : '0.0';
    final flagged = s.answers.where((a) => a.flagStatus == 'DOUBLE_MARK' || a.flagStatus == 'BLANK').toList();

    return Scaffold(
      appBar: AppBar(title: const Text('نتيجة التصحيح الفوري')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Student Grade Card
          Card(
            color: const Color(0xFF1B365D),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Chip(
                        label: Text('نموذج (${s.versionCode})'),
                        backgroundColor: const Color(0xFF0D9488),
                        labelStyle: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                      ),
                      Chip(
                        avatar: Icon(
                          s.syncStatus == 'SYNCED' ? Icons.cloud_done : Icons.offline_bolt,
                          size: 16,
                          color: Colors.white,
                        ),
                        label: Text(s.syncStatus == 'SYNCED' ? 'تمت المزامنة' : 'محفوظ محلياً (Offline)'),
                        backgroundColor: s.syncStatus == 'SYNCED' ? Colors.green.shade700 : Colors.amber.shade800,
                        labelStyle: const TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    s.studentName,
                    style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  Text(
                    'الرقم: ${s.studentCode} • زمن التصحيح: ${(s.processingMs / 1000).toStringAsFixed(2)} ثانية',
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const Divider(color: Colors.white24, height: 24),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _statCol('الدرجة', '${s.totalScore} / ${s.totalMarks}'),
                      _statCol('النسبة', '$pct%'),
                      _statCol('صحيحة', '${s.correctCnt}'),
                      _statCol('خاطئة', '${s.wrongCnt}'),
                    ],
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 16),

          // Orange Alerts for Double Mark / Blank (FR-14)
          if (flagged.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.orange.shade50,
                border: Border.all(color: Colors.orange.shade600, width: 2),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.warning_amber_rounded, color: Colors.orange.shade800),
                      const SizedBox(width: 8),
                      Text(
                        'تنبيه مراجعة فورية (${flagged.length} حالة)',
                        style: TextStyle(fontWeight: FontWeight.bold, color: Colors.orange.shade900, fontSize: 15),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  for (final item in flagged)
                    Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'سؤال ${item.questionNumber}: ${item.flagStatus == "DOUBLE_MARK" ? "تظليل مزدوج" : "متروك فارغاً"}',
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              children: [
                                for (final opt in (item.questionType == 'TRUE_FALSE' ? ['T', 'F'] : ['1', '2', '3', '4']))
                                  ChoiceChip(
                                    label: Text(_optAr[opt] ?? opt),
                                    selected: item.detectedOption == opt,
                                    onSelected: (_) => _overrideQuestion(item, opt),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],

          // Full Answer Breakdown
          const Text('تفاصيل الإجابات', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          for (final a in s.answers)
            Card(
              margin: const EdgeInsets.only(bottom: 6),
              child: ListTile(
                dense: true,
                leading: CircleAvatar(
                  radius: 16,
                  backgroundColor: a.isCorrect
                      ? Colors.green.shade600
                      : (a.flagStatus == 'DOUBLE_MARK' || a.flagStatus == 'BLANK'
                          ? Colors.orange.shade600
                          : Colors.red.shade600),
                  foregroundColor: Colors.white,
                  child: Text('${a.questionNumber}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                ),
                title: Text('إجابة الطالب: ${_optAr[a.detectedOption] ?? a.detectedOption}'),
                subtitle: Text('المفتاح: ${_optAr[a.correctOption] ?? a.correctOption}'),
                trailing: Text(
                  '+${a.earnedMarks}',
                  style: TextStyle(fontWeight: FontWeight.bold, color: a.isCorrect ? Colors.green.shade800 : Colors.grey),
                ),
              ),
            ),

          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('مسح الورقة التالية'),
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
          ),
        ],
      ),
    );
  }

  Widget _statCol(String label, String val) => Column(
        children: [
          Text(val, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
          Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ],
      );
}
