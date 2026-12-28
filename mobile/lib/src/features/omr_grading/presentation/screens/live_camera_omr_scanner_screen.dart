import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/config/app_platform.dart';
import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/user_friendly_errors.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../exams/domain/entities/exam_entity.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../domain/entities/omr_grading_models.dart';
import '../providers/omr_providers.dart';

/// Production Android/iOS Live Offline Camera OMR Scanner powered by `mobile_scanner`.
///
/// Workflow:
/// 1. Displays live camera stream with 4-corner A4 alignment guide & top-left QR target box.
/// 2. Automatically locks onto SEAS QR-H sheets (`returnImage: true`), extracts BOTH the exact
///    `qrPayload` and JPEG camera frame simultaneously, and runs `PureDartIsolateOmrEngine`
///    100% offline in a background Isolate (< 500ms).
/// 3. Saves the graded submission + persistent audit overlay JPEG into Drift + `sync_outbox`.
/// 4. Also provides a 1-tap photo/gallery fallback button for Student ID Bubble Grid sheets.
class LiveCameraOmrScannerScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String userId;
  final ExamEntity exam;
  final Map<String, List<SheetQuestionSpec>> versionKeys;

  const LiveCameraOmrScannerScreen({
    super.key,
    required this.institutionId,
    required this.userId,
    required this.exam,
    required this.versionKeys,
  });

  @override
  ConsumerState<LiveCameraOmrScannerScreen> createState() => _LiveCameraOmrScannerScreenState();
}

class _LiveCameraOmrScannerScreenState extends ConsumerState<LiveCameraOmrScannerScreen> {
  static const Uuid _uuid = Uuid();

  MobileScannerController? _controller;
  bool _processing = false;
  bool _pausedForResult = false;
  int _gradedCount = 0;
  String? _statusMessage;
  String? _lastError;
  OmrSheetGradingResult? _lastResult;
  StudentEntity? _lastStudent;

  @override
  void initState() {
    super.initState();
    if (AppPlatform.supportsLiveCameraScanner) {
      _controller = MobileScannerController(
        detectionSpeed: DetectionSpeed.normal,
        returnImage: true,
        formats: const <BarcodeFormat>[BarcodeFormat.qrCode],
      );
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _onBarcodeDetect(BarcodeCapture capture) async {
    if (_processing || _pausedForResult || !mounted) return;
    final imageBytes = capture.image;
    if (imageBytes == null || imageBytes.isEmpty) return;

    String? seasQr;
    for (final b in capture.barcodes) {
      final raw = b.rawValue?.trim() ?? '';
      if (raw.isNotEmpty && (raw.startsWith('SEAS') || raw.contains('|'))) {
        seasQr = raw;
        break;
      }
    }
    if (seasQr == null) return;

    await _gradeCapturedFrame(
      imageBytes: imageBytes,
      qrPayload: seasQr,
      identityMode: SheetIdentityMode.qrCode,
    );
  }

  Future<void> _pickGalleryPhotoFallback() async {
    if (_processing) return;
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const <String>['jpg', 'jpeg', 'png'],
      allowMultiple: false,
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;
    final pf = picked.files.first;
    Uint8List? bytes = pf.bytes;
    if (bytes == null && pf.path != null) {
      bytes = await File(pf.path!).readAsBytes();
    }
    if (bytes == null || bytes.isEmpty) return;

    await _gradeCapturedFrame(
      imageBytes: bytes,
      qrPayload: null,
      identityMode: widget.exam.defaultIdentityMode,
    );
  }

  Future<void> _gradeCapturedFrame({
    required Uint8List imageBytes,
    required String? qrPayload,
    required SheetIdentityMode identityMode,
  }) async {
    if (!mounted) return;
    final s = SeasStrings.of(context);
    setState(() {
      _processing = true;
      _lastError = null;
      _statusMessage = s.t('جاري تحليل وتصحيح الورقة أوفلاين...', 'Grading answer sheet offline...');
    });

    try {
      final primaryKey = widget.versionKeys['A'] ?? widget.exam.answerKeyForVersion('A');
      final spec = OmrSheetLayoutSpec.forQuestionCount(
        primaryKey.length,
        identityMode: identityMode,
      );

      final engine = ref.read(omrEngineProvider);
      final result = await engine.gradeSheet(
        OmrGradingInput(
          imageBytes: imageBytes,
          layoutSpec: spec,
          answerKey: primaryKey,
          answerKeysByVersion: widget.versionKeys,
          qrPayload: qrPayload,
        ),
      );

      final studentCode =
          (result.resolvedStudentCode != null && !result.resolvedStudentCode!.contains('?'))
              ? result.resolvedStudentCode!.trim()
              : null;

      StudentEntity? matchedStudent;
      if (studentCode != null && studentCode.isNotEmpty) {
        matchedStudent = await ref.read(studentRepositoryProvider).findByAcademicNumber(
              institutionId: widget.institutionId,
              academicNumber: studentCode,
            );
      }

      final targetStudentId =
          matchedStudent?.id ?? 'UNMATCHED:${DateTime.now().millisecondsSinceEpoch}_${_uuid.v4().substring(0, 6)}';

      String? localAuditPath;
      if (result.annotatedAuditImageJpeg != null) {
        final auditDir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}seas_omr_audit');
        if (!await auditDir.exists()) {
          await auditDir.create(recursive: true);
        }
        final auditFile = File('${auditDir.path}${Platform.pathSeparator}audit_${_uuid.v4()}.jpg');
        await auditFile.writeAsBytes(result.annotatedAuditImageJpeg!);
        localAuditPath = auditFile.path;
      }

      await ref.read(submissionRepositoryProvider).saveGradingResult(
            institutionId: widget.institutionId,
            examId: widget.exam.id,
            studentId: targetStudentId,
            gradedBy: widget.userId,
            gradingResult: result,
            localSheetImagePath: localAuditPath,
            devicePlatform: AppPlatform.platformCode,
          );

      if (!mounted) return;
      setState(() {
        _gradedCount += 1;
        _lastResult = result;
        _lastStudent = matchedStudent;
        _pausedForResult = true;
        _statusMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _lastError = e is OmrGradingException
            ? e.messageAr
            : UserFriendlyErrors.formatFor(e, s);
        _statusMessage = null;
      });
    } finally {
      if (mounted) {
        setState(() => _processing = false);
      }
    }
  }

  void _resumeNextSheet() {
    setState(() {
      _pausedForResult = false;
      _lastResult = null;
      _lastStudent = null;
      _lastError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);

    if (!AppPlatform.supportsLiveCameraScanner || _controller == null) {
      return Scaffold(
        appBar: AppBar(
          title: Text(s.t('التصحيح بالكاميرا', 'Camera OMR Grading')),
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.desktop_windows_rounded, size: 54, color: tokens.tealAccent),
                const SizedBox(height: 12),
                Text(
                  s.t(
                    'التصحيح بالكاميرا الحية مخصّص لأجهزة الجوال (Android / iOS). على الكمبيوتر استخدم استيراد صور / PDF الدفعي.',
                    'Live camera grading is designed for mobile devices. On Desktop, use batch image/PDF import.',
                  ),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () => Navigator.of(context).pop(_gradedCount),
                  icon: const Icon(Icons.arrow_back),
                  label: Text(s.t('العودة لمركز التصحيح', 'Back to Grading Hub')),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: const Color(0xFF071625),
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              s.t('التصحيح الفوري بالكاميرا', 'Live Offline OMR Camera'),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
            ),
            Text(
              '${widget.exam.title} • ${s.t("تم تصحيح", "Graded")}: $_gradedCount',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11.5, color: Colors.white70),
            ),
          ],
        ),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(_gradedCount),
        ),
        actions: [
          IconButton(
            tooltip: s.t('الفلاش', 'Flashlight'),
            icon: ValueListenableBuilder<MobileScannerState>(
              valueListenable: _controller!,
              builder: (_, state, __) {
                final on = state.torchState == TorchState.on;
                return Icon(on ? Icons.flash_on_rounded : Icons.flash_off_rounded,
                    color: on ? SeasTheme.goldAccent : Colors.white);
              },
            ),
            onPressed: () => unawaited(_controller!.toggleTorch()),
          ),
          IconButton(
            tooltip: s.t('تبديل الكاميرا', 'Switch Camera'),
            icon: const Icon(Icons.cameraswitch_outlined),
            onPressed: () => unawaited(_controller!.switchCamera()),
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller!,
            onDetect: (capture) => unawaited(_onBarcodeDetect(capture)),
          ),

          // 4-Corner A4 Alignment Guide Overlay
          IgnorePointer(
            child: CustomPaint(
              painter: _OmrAlignmentOverlayPainter(
                accentColor: _processing
                    ? SeasTheme.goldAccent
                    : (_pausedForResult ? SeasTheme.successGreen : SeasTheme.tealSecondary),
              ),
            ),
          ),

          // Top Guidance Banner
          Positioned(
            top: 14,
            left: 16,
            right: 16,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.black.withAlpha(178),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white24),
              ),
              child: Row(
                children: [
                  if (_processing)
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: SeasTheme.goldAccent),
                    )
                  else
                    const Icon(Icons.crop_free_rounded, color: SeasTheme.tealSecondary, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _statusMessage ??
                          _lastError ??
                          s.t(
                            'وجّه الكاميرا عمودياً لتظهر علامات الزوايا الأربع السوداء ورمز QR داخل الإطار.',
                            'Hold phone vertically so all 4 corner markers and QR fit inside the frame.',
                          ),
                      style: TextStyle(
                        color: _lastError != null ? const Color(0xFFFCA5A5) : Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Bottom Action Bar OR Instant Graded Sheet Overlay Card
          if (_pausedForResult && _lastResult != null)
            Positioned(
              left: 14,
              right: 14,
              bottom: 16,
              child: Card(
                color: tokens.cardSurface,
                elevation: 8,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            backgroundColor: _lastResult!.requiresReview
                                ? SeasTheme.warningAmber
                                : SeasTheme.successGreen,
                            foregroundColor: Colors.white,
                            child: Icon(_lastResult!.requiresReview ? Icons.warning_amber : Icons.check),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _lastStudent?.fullName ??
                                      s.t('ورقة غير مربوطة بطالب (مُعلّقة للمراجعة)', 'Unmatched Sheet (Review)'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                                ),
                                Text(
                                  '${s.t("نموذج", "Form")} ${_lastResult!.resolvedVersionCode ?? "A"} • '
                                  '${_lastResult!.processingMs.round()}ms • '
                                  '${s.t("صحيح", "OK")}: ${_lastResult!.correctCount} | '
                                  '${s.t("خطأ", "Wrong")}: ${_lastResult!.wrongCount}',
                                  style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                                ),
                              ],
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: tokens.tealAccent.withAlpha(32),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              '${_lastResult!.totalScore.toStringAsFixed(1)} / ${_lastResult!.maxScore.toStringAsFixed(1)}',
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                fontSize: 15,
                                color: tokens.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_lastResult!.annotatedAuditImageJpeg != null) ...[
                        const SizedBox(height: 10),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: SizedBox(
                            height: 150,
                            child: Image.memory(_lastResult!.annotatedAuditImageJpeg!, fit: BoxFit.contain),
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () => Navigator.of(context).pop(_gradedCount),
                              child: Text(s.t('إنهاء والمراجعة', 'Finish & Review')),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _resumeNextSheet,
                              icon: const Icon(Icons.qr_code_scanner_rounded),
                              label: Text(s.t('مسح الورقة التالية', 'Scan Next Sheet')),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            Positioned(
              left: 16,
              right: 16,
              bottom: 20,
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.black.withAlpha(190),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      onPressed: _processing ? null : () => unawaited(_pickGalleryPhotoFallback()),
                      icon: const Icon(Icons.photo_library_outlined),
                      label: Text(
                        s.t('استيراد صورة ورقة (أو شبكة رقم)', 'Import Sheet Photo / ID-Grid'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _OmrAlignmentOverlayPainter extends CustomPainter {
  final Color accentColor;
  const _OmrAlignmentOverlayPainter({required this.accentColor});

  @override
  void paint(Canvas canvas, Size size) {
    final frameW = size.width * 0.84;
    final frameH = (frameW * 1.414).clamp(240.0, size.height * 0.72);
    final left = (size.width - frameW) / 2;
    final top = (size.height - frameH) / 2;
    final rect = Rect.fromLTWH(left, top, frameW, frameH);

    // Subtle darkened surround
    final dimPaint = Paint()..color = Colors.black.withAlpha(95);
    final outerPath = Path()..addRect(Rect.fromLTWH(0, 0, size.width, size.height));
    final holePath = Path()..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(14)));
    canvas.drawPath(Path.combine(PathOperation.difference, outerPath, holePath), dimPaint);

    // Crisp 4-corner brackets matching SEAS A4 fiducial markers
    final bracketPaint = Paint()
      ..color = accentColor
      ..strokeWidth = 4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    const len = 28.0;
    // Top-Left
    canvas.drawLine(Offset(rect.left, rect.top + len), Offset(rect.left, rect.top), bracketPaint);
    canvas.drawLine(Offset(rect.left, rect.top), Offset(rect.left + len, rect.top), bracketPaint);
    // Top-Right
    canvas.drawLine(Offset(rect.right - len, rect.top), Offset(rect.right, rect.top), bracketPaint);
    canvas.drawLine(Offset(rect.right, rect.top), Offset(rect.right, rect.top + len), bracketPaint);
    // Bottom-Left
    canvas.drawLine(Offset(rect.left, rect.bottom - len), Offset(rect.left, rect.bottom), bracketPaint);
    canvas.drawLine(Offset(rect.left, rect.bottom), Offset(rect.left + len, rect.bottom), bracketPaint);
    // Bottom-Right
    canvas.drawLine(Offset(rect.right - len, rect.bottom), Offset(rect.right, rect.bottom), bracketPaint);
    canvas.drawLine(Offset(rect.right, rect.bottom), Offset(rect.right, rect.bottom - len), bracketPaint);

    // Subtle dashed-style inner border
    final guidePaint = Paint()
      ..color = Colors.white30
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(14)), guidePaint);
  }

  @override
  bool shouldRepaint(covariant _OmrAlignmentOverlayPainter oldDelegate) =>
      oldDelegate.accentColor != accentColor;
}
