import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../../core/config/app_platform.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/qr_payload_signer.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../data/engine/synthetic_sheet_renderer.dart';
import '../../domain/entities/omr_grading_models.dart';
import '../providers/omr_providers.dart';

/// Adaptive Cross-Platform (Mobile + Windows/Linux Desktop) Studio for:
/// 1. Generating & printing standardized A4 OMR Bubble Sheets completely offline (QR & Student ID Grid).
/// 2. Testing & running the Isolated OMR Vision Engine on scanned images or synthetic stress tests.
class SheetStudioAndOmrLabScreen extends ConsumerStatefulWidget {
  const SheetStudioAndOmrLabScreen({super.key});

  @override
  ConsumerState<SheetStudioAndOmrLabScreen> createState() => _SheetStudioAndOmrLabScreenState();
}

class _SheetStudioAndOmrLabScreenState extends ConsumerState<SheetStudioAndOmrLabScreen> {
  final _institutionCtrl = TextEditingController(text: 'ثانوية الأمل النموذجية');
  final _examTitleCtrl = TextEditingController(text: 'الاختبار النصفي لمادة الفيزياء');
  final _subjectCtrl = TextEditingController(text: 'الفيزياء');
  final _unitCtrl = TextEditingController(text: 'الثالث الثانوي - شعبة أ');
  final _studentNameCtrl = TextEditingController(text: 'أحمد محمد العتيبي');
  final _studentCodeCtrl = TextEditingController(text: '240918');

  int _questionCount = 20;
  int _trueFalseCount = 5;
  String _versionCode = 'A';
  SheetIdentityMode _identityMode = SheetIdentityMode.studentIdBubbleGrid;
  bool _busyPdf = false;
  bool _busyOmr = false;
  bool _applyShadowInDemo = true;
  bool _applySkewInDemo = true;
  String? _statusBanner;
  OmrSheetGradingResult? _lastResult;

  @override
  void dispose() {
    _institutionCtrl.dispose();
    _examTitleCtrl.dispose();
    _subjectCtrl.dispose();
    _unitCtrl.dispose();
    _studentNameCtrl.dispose();
    _studentCodeCtrl.dispose();
    super.dispose();
  }

  List<SheetQuestionSpec> _buildSampleAnswerKey() {
    final items = <SheetQuestionSpec>[];
    for (var i = 1; i <= _questionCount; i++) {
      final isTf = i <= _trueFalseCount;
      final correct = isTf ? (i.isOdd ? 'T' : 'F') : '${((i - 1) % 4) + 1}';
      items.add(
        SheetQuestionSpec(
          questionNumber: i,
          type: isTf ? OmrQuestionType.trueFalse : OmrQuestionType.mcq,
          correctOption: correct,
          marks: 1.0,
        ),
      );
    }
    return items;
  }

  BubbleSheetPageData _buildPageData(List<SheetQuestionSpec> questions) {
    final studentCode = _studentCodeCtrl.text.trim().isEmpty ? '240918' : _studentCodeCtrl.text.trim();
    final qr = _identityMode == SheetIdentityMode.qrCode
        ? QrPayloadSigner.signV3(
            examId: 'demo-exam-v3',
            versionCode: _versionCode,
            studentCode: studentCode,
          )
        : null;

    return BubbleSheetPageData(
      institutionName: _institutionCtrl.text.trim(),
      examTitle: _examTitleCtrl.text.trim(),
      subjectName: _subjectCtrl.text.trim(),
      academicUnitName: _unitCtrl.text.trim(),
      examDateIso: DateTime.now().toIso8601String().substring(0, 10),
      versionCode: _versionCode,
      identityMode: _identityMode,
      qrPayload: qr,
      studentName: _identityMode == SheetIdentityMode.qrCode ? _studentNameCtrl.text.trim() : null,
      studentCode: _identityMode == SheetIdentityMode.qrCode ? studentCode : null,
      questions: questions,
    );
  }

  Future<void> _generateAndPreviewPdf() async {
    setState(() {
      _busyPdf = true;
      _statusBanner = 'جاري توليد ورقة الإجابة القياسية A4 داخل Isolate بدون إنترنت...';
    });

    try {
      final sw = Stopwatch()..start();
      final questions = _buildSampleAnswerKey();
      final page = _buildPageData(questions);
      final generator = ref.read(sheetPdfGeneratorProvider);
      final pdfBytes = await generator.generateBubbleSheetsPdf(
        pages: [page],
        documentTitle: 'SEAS_OMR_${_questionCount}Q_${_identityMode.name}',
      );
      sw.stop();

      if (!mounted) return;
      setState(() {
        _statusBanner =
            'تم توليد ملف PDF بنجاح (${(pdfBytes.lengthInBytes / 1024).toStringAsFixed(1)} KB) خلال ${sw.elapsedMilliseconds} مللي ثانية.';
      });

      await Printing.layoutPdf(
        name: 'SEAS_OMR_${_questionCount}Q.pdf',
        onLayout: (_) async => pdfBytes,
      );
    } catch (e) {
      if (mounted) {
        setState(() => _statusBanner = 'خطأ أثناء توليد PDF: $e');
      }
    } finally {
      if (mounted) setState(() => _busyPdf = false);
    }
  }

  Future<void> _runSyntheticStressTest() async {
    setState(() {
      _busyOmr = true;
      _statusBanner = 'جاري محاكاة ورقة مصوّرة وتصحيحها داخل Isolate خلفي...';
    });

    try {
      final questions = _buildSampleAnswerKey();
      final spec = OmrSheetLayoutSpec.forQuestionCount(
        questions.length,
        identityMode: _identityMode,
      );

      // Build realistic student marks: mostly correct, 1 wrong, 1 BLANK, 1 DOUBLE_MARK
      final marked = <int, List<String>>{};
      for (final q in questions) {
        if (q.questionNumber == questions.length) {
          marked[q.questionNumber] = const []; // Intentional BLANK
        } else if (q.questionNumber == questions.length - 1) {
          marked[q.questionNumber] = q.type == OmrQuestionType.trueFalse ? const ['T', 'F'] : const ['1', '3'];
        } else if (q.questionNumber == questions.length - 2) {
          final wrongOpt = q.type == OmrQuestionType.trueFalse
              ? (q.correctOption == 'T' ? 'F' : 'T')
              : (q.correctOption == '1' ? '2' : '1');
          marked[q.questionNumber] = [wrongOpt];
        } else {
          marked[q.questionNumber] = [q.correctOption];
        }
      }

      final studentCode = _studentCodeCtrl.text.trim().padLeft(6, '0').substring(0, 6);
      final syntheticPng = await SyntheticSheetRenderer.renderPngAsync(
        SyntheticSheetOptions(
          layoutSpec: spec,
          questions: questions,
          markedAnswers: marked,
          shadedStudentId: _identityMode == SheetIdentityMode.studentIdBubbleGrid ? studentCode : null,
          shadedVersionCode: _identityMode == SheetIdentityMode.studentIdBubbleGrid ? _versionCode : null,
          applyHandShadow: _applyShadowInDemo,
          applyPerspectiveSkew: _applySkewInDemo,
        ),
      );

      final qr = _identityMode == SheetIdentityMode.qrCode
          ? QrPayloadSigner.signV3(
              examId: 'demo-exam-v3',
              versionCode: _versionCode,
              studentCode: studentCode,
            )
          : null;

      final engine = ref.read(omrEngineProvider);
      final graded = await engine.gradeSheet(
        OmrGradingInput(
          imageBytes: syntheticPng,
          layoutSpec: spec,
          answerKey: questions,
          qrPayload: qr,
        ),
      );

      if (!mounted) return;
      setState(() {
        _lastResult = graded;
        _statusBanner =
            'اكتمل التصحيح داخل Isolate خلال ${graded.processingMs.toStringAsFixed(1)} مللي ثانية '
            '— الزوايا الأربع: ${graded.fiducialsDetected ? "تم الرصد ✓" : "غير مرصودة"}';
      });
    } catch (e) {
      if (mounted) {
        setState(() => _statusBanner = 'فشل التصحيح: $e');
      }
    } finally {
      if (mounted) setState(() => _busyOmr = false);
    }
  }

  Future<void> _pickAndGradeImageFile() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.image,
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;

    final file = picked.files.single;
    Uint8List? bytes = file.bytes;
    if (bytes == null && file.path != null) {
      bytes = await File(file.path!).readAsBytes();
    }
    if (bytes == null) return;

    setState(() {
      _busyOmr = true;
      _statusBanner = 'جاري تصحيح الصورة المختارة (${file.name}) داخل Isolate...';
    });

    try {
      final questions = _buildSampleAnswerKey();
      final spec = OmrSheetLayoutSpec.forQuestionCount(
        questions.length,
        identityMode: _identityMode,
      );
      final engine = ref.read(omrEngineProvider);
      final graded = await engine.gradeSheet(
        OmrGradingInput(
          imageBytes: bytes,
          layoutSpec: spec,
          answerKey: questions,
        ),
      );

      if (!mounted) return;
      setState(() {
        _lastResult = graded;
        _statusBanner =
            'تم تصحيح (${file.name}) خلال ${graded.processingMs.toStringAsFixed(1)} مللي ثانية بنجاح.';
      });
    } catch (e) {
      if (mounted) {
        setState(() => _statusBanner = 'تعذر تصحيح الصورة: $e');
      }
    } finally {
      if (mounted) setState(() => _busyOmr = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 960;

    return Scaffold(
      appBar: AppBar(
        title: const Text('استوديو ورقة الإجابة ومختبر التصحيح (OMR v3.0 Offline)'),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Center(
              child: Chip(
                avatar: Icon(
                  AppPlatform.isDesktop ? Icons.desktop_windows : Icons.smartphone,
                  size: 16,
                  color: Colors.white,
                ),
                label: Text(
                  AppPlatform.platformCode.toUpperCase(),
                  style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                ),
                backgroundColor: SeasTheme.tealSecondary,
                side: BorderSide.none,
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              if (_statusBanner != null)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE0F2FE),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: SeasTheme.tealSecondary),
                  ),
                  child: Text(
                    _statusBanner!,
                    style: const TextStyle(
                      color: SeasTheme.navyPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                ),
              Expanded(
                child: isWide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 5, child: _buildConfigurationPanel()),
                          const SizedBox(width: 16),
                          Expanded(flex: 7, child: _buildResultAndPreviewPanel()),
                        ],
                      )
                    : ListView(
                        children: [
                          _buildConfigurationPanel(),
                          const SizedBox(height: 16),
                          _buildResultAndPreviewPanel(),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildConfigurationPanel() {
    return Card(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '1. إعداد قالب ورقة الإجابة القياسية (A4 OMR)',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: SeasTheme.navyPrimary),
            ),
            const SizedBox(height: 12),
            SegmentedButton<SheetIdentityMode>(
              segments: const [
                ButtonSegment(
                  value: SheetIdentityMode.studentIdBubbleGrid,
                  label: Text('شبكة الرقم الأكاديمي'),
                  icon: Icon(Icons.grid_on),
                ),
                ButtonSegment(
                  value: SheetIdentityMode.qrCode,
                  label: Text('رمز QR مخصص'),
                  icon: Icon(Icons.qr_code_2),
                ),
              ],
              selected: {_identityMode},
              onSelectionChanged: (sel) => setState(() => _identityMode = sel.first),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final count in const [20, 30, 50])
                  ChoiceChip(
                    label: Text('$count سؤالاً'),
                    selected: _questionCount == count,
                    onSelected: (_) => setState(() {
                      _questionCount = count;
                      if (_trueFalseCount > count) _trueFalseCount = 5;
                    }),
                  ),
                const SizedBox(width: 8),
                for (final v in const ['A', 'B', 'C', 'D'])
                  ChoiceChip(
                    label: Text('نموذج $v'),
                    selected: _versionCode == v,
                    onSelected: (_) => setState(() => _versionCode = v),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _institutionCtrl,
              decoration: const InputDecoration(labelText: 'اسم المدرسة / المعهد'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _examTitleCtrl,
              decoration: const InputDecoration(labelText: 'عنوان الاختبار'),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _subjectCtrl,
                    decoration: const InputDecoration(labelText: 'المادة'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _studentCodeCtrl,
                    decoration: const InputDecoration(labelText: 'رقم أكاديمي (6 أرقام)'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _busyPdf ? null : _generateAndPreviewPdf,
              icon: _busyPdf
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.picture_as_pdf),
              label: const Text('توليد ومعاينة/طباعة ورقة A4 PDF (أوفلاين)'),
              style: FilledButton.styleFrom(
                backgroundColor: SeasTheme.navyPrimary,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
            const Divider(height: 28),
            const Text(
              '2. اختبار محرك التصحيح البصري (Isolate OMR)',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: SeasTheme.navyPrimary),
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('محاكاة ميلان كاميرا (Perspective Skew)'),
              value: _applySkewInDemo,
              onChanged: (v) => setState(() => _applySkewInDemo = v ?? true),
            ),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('محاكاة ظل يد قوي (Adaptive Threshold Test)'),
              value: _applyShadowInDemo,
              onChanged: (v) => setState(() => _applyShadowInDemo = v ?? true),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _busyOmr ? null : _runSyntheticStressTest,
              icon: _busyOmr
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.auto_fix_high),
              label: const Text('تشغيل اختبار المحرك الفوري أوفلاين'),
              style: FilledButton.styleFrom(
                backgroundColor: SeasTheme.tealSecondary,
                padding: const EdgeInsets.symmetric(vertical: 13),
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _busyOmr ? null : _pickAndGradeImageFile,
              icon: const Icon(Icons.upload_file),
              label: const Text('اختيار صورة ورقة من الجهاز/السكانر وتصحيحها'),
              style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 13)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResultAndPreviewPanel() {
    final res = _lastResult;
    if (res == null) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(28),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.document_scanner_outlined, size: 64, color: SeasTheme.tealSecondary),
                SizedBox(height: 12),
                Text(
                  'جاهز لتوليد الأوراق والتصحيح البصري 100% بدون إنترنت',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: SeasTheme.navyPrimary),
                ),
                SizedBox(height: 6),
                Text(
                  'اضغط "توليد ورقة A4 PDF" للطباعة أو "تشغيل اختبار المحرك الفوري" لرؤية التصحيح والمعاينة البصرية داخل Isolate.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.black54),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Card(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                _metricBadge('الدرجة', '${res.totalScore} / ${res.maxScore}', SeasTheme.navyPrimary),
                _metricBadge('الرقم الأكاديمي', res.resolvedStudentCode ?? '-', SeasTheme.tealSecondary),
                _metricBadge('النموذج', res.resolvedVersionCode ?? '-', SeasTheme.navyPrimary),
                _metricBadge('الزمن', '${res.processingMs.toStringAsFixed(0)} ms', SeasTheme.successGreen),
                if (res.requiresReview)
                  _metricBadge(
                    'مراجعة',
                    'فارغ: ${res.blankCount} | مزدوج: ${res.doubleMarkCount}',
                    SeasTheme.warningAmber,
                  ),
              ],
            ),
            const SizedBox(height: 14),
            if (res.annotatedAuditImageJpeg != null) ...[
              const Text(
                'صورة المعاينة الموثّقة بصرياً (أخضر: صحيح | أحمر: خطأ | برتقالي: فارغ/مزدوج | سماوي: الزوايا الأربع)',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: SeasTheme.navyPrimary),
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  constraints: const BoxConstraints(maxHeight: 460),
                  color: const Color(0xFF0F172A),
                  child: InteractiveViewer(
                    minScale: 0.8,
                    maxScale: 4.0,
                    child: Image.memory(res.annotatedAuditImageJpeg!, fit: BoxFit.contain),
                  ),
                ),
              ),
              const SizedBox(height: 14),
            ],
            const Text(
              'ملخص قراءة الأسئلة ونسب التظليل (Fill Ratios)',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: SeasTheme.navyPrimary),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final q in res.questionGrades)
                  Chip(
                    avatar: CircleAvatar(
                      backgroundColor: q.isCorrect
                          ? SeasTheme.successGreen
                          : (q.flag == OmrAnswerFlag.blank || q.flag == OmrAnswerFlag.doubleMark
                              ? SeasTheme.warningAmber
                              : SeasTheme.dangerRed),
                      foregroundColor: Colors.white,
                      child: Text('${q.questionNumber}', style: const TextStyle(fontSize: 10)),
                    ),
                    label: Text(
                      '${q.detectedOption} (✓${q.correctOption})',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _metricBadge(String title, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: color.withAlpha(26),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withAlpha(102)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title, style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w600)),
          Text(value, style: TextStyle(fontSize: 14, color: color, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }
}
