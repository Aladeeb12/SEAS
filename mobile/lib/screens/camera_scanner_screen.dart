import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../models/exam_bundle.dart';
import '../services/local_db.dart';
import '../services/omr_processor.dart';
import '../services/sync_service.dart';
import 'result_review_screen.dart';

/// Live Camera Screen with 4-Corner Alignment Overlay, Live QR Lock & Flash Toggle (FR-10, Fig 3.10).
/// Uses mobile_scanner (with returnImage: true) to simultaneously read the SEAS QR code
/// and capture the frame for instant 100% Offline OMR grading!
class CameraScannerScreen extends StatefulWidget {
  final OfflineExamBundle bundle;
  const CameraScannerScreen({super.key, required this.bundle});

  @override
  State<CameraScannerScreen> createState() => _CameraScannerScreenState();
}

class _CameraScannerScreenState extends State<CameraScannerScreen> {
  final MobileScannerController _scannerController = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
    facing: CameraFacing.back,
    returnImage: true,
    formats: const [BarcodeFormat.qrCode],
  );

  final _processor = OmrProcessor();
  bool _flashOn = false;
  bool _processing = false;
  bool _useLanOpenCv = false;
  String? _lockedQr;
  String? _lockedStudentName;
  Uint8List? _lastFrameBytes;
  String? _statusText;

  Future<void> _toggleFlash() async {
    await _scannerController.toggleTorch();
    if (mounted) setState(() => _flashOn = !_flashOn);
  }

  void _onBarcodeDetect(BarcodeCapture capture) {
    if (_processing) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue?.trim();
      if (raw != null && (raw.startsWith('SEAS2|') || raw.startsWith('SEAS1|'))) {
        final info = widget.bundle.sheetsByQr[raw];
        if (mounted) {
          setState(() {
            _lockedQr = raw;
            _lockedStudentName = info?.studentName ?? 'ورقة معرّفة بـ QR';
            if (capture.image != null) {
              _lastFrameBytes = capture.image;
            }
          });
        }
        break;
      }
    }
  }

  Future<void> _gradeCapturedSheet() async {
    if (_processing) return;
    if (_lastFrameBytes == null || _lockedQr == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('وجّه الكاميرا أولاً نحو رمز QR والورقة حتى يظهر اسم الطالب بالأخضر.')),
      );
      return;
    }

    setState(() {
      _processing = true;
      _statusText = _useLanOpenCv
          ? 'جاري التصحيح عبر محرك OpenCV على الخادم المحلي...'
          : 'جاري التصحيح محلياً دون إنترنت (Edge OMR)...';
    });

    try {
      final LocalGradedSheet graded;
      if (_useLanOpenCv) {
        graded = await _processor.gradeViaLanOpenCv(_lastFrameBytes!);
      } else {
        graded = await _processor.gradeOffline(
          imageBytes: _lastFrameBytes!,
          bundle: widget.bundle,
          qrPayload: _lockedQr!,
        );
        await LocalDb.instance.saveGradedSheetLocally(graded);
        unawaited(SyncService.instance.pushPendingSheets().catchError((Object _) => 0));
      }

      if (!mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(builder: (_) => ResultReviewScreen(sheet: graded)),
      );
      if (mounted) {
        setState(() {
          _lockedQr = null;
          _lockedStudentName = null;
          _lastFrameBytes = null;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst('Exception: ', '')),
            backgroundColor: Colors.red.shade700,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _processing = false;
          _statusText = null;
        });
      }
    }
  }

  @override
  void dispose() {
    unawaited(_scannerController.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isLocked = _lockedQr != null && _lastFrameBytes != null;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(widget.bundle.title),
        actions: [
          IconButton(
            onPressed: () => setState(() => _useLanOpenCv = !_useLanOpenCv),
            icon: Icon(_useLanOpenCv ? Icons.wifi : Icons.offline_bolt),
            tooltip: _useLanOpenCv ? 'وضع خادم OpenCV المحلي' : 'وضع العمل دون إنترنت 100%',
          ),
          IconButton(
            onPressed: _toggleFlash,
            icon: Icon(_flashOn ? Icons.flash_on : Icons.flash_off),
            tooltip: 'تشغيل/إطفاء الفلاش',
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _scannerController,
            onDetect: _onBarcodeDetect,
          ),

          // Live 4-Corner Alignment Frame (Green when QR locked!)
          IgnorePointer(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 120),
              child: Container(
                decoration: BoxDecoration(
                  border: Border.all(
                    color: _processing
                        ? Colors.amber
                        : (isLocked ? const Color(0xFF10B981) : Colors.white70),
                    width: isLocked ? 4 : 2.5,
                  ),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: Container(
                    margin: const EdgeInsets.only(top: 12, left: 10, right: 10),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: isLocked ? const Color(0xDD047857) : Colors.black87,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      _statusText ??
                          (isLocked
                              ? 'تم قفل الورقة ✓ : $_lockedStudentName'
                              : 'طابق المربعات السوداء الأربع ورمز QR داخل الإطار'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ),
            ),
          ),

          // Bottom Capture & Grade Button
          Positioned(
            bottom: 22,
            left: 20,
            right: 20,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _useLanOpenCv ? 'الوضع النشط: خادم OpenCV (LAN)' : 'الوضع النشط: معالجة محلية 100% دون إنترنت',
                  style: const TextStyle(color: Colors.white70, fontSize: 11.5),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: (_processing || !isLocked) ? null : _gradeCapturedSheet,
                    icon: _processing
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.check_circle, size: 24),
                    label: Text(
                      _processing
                          ? 'جاري التصحيح...'
                          : (isLocked ? 'تصحيح الورقة الآن (< 1 ثانية)' : 'بانتظار قراءة رمز QR...'),
                      style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF0D9488),
                      padding: const EdgeInsets.symmetric(vertical: 15),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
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
