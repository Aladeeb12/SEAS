import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

class SecureOmrCameraCapture {
  final Uint8List imageBytes;
  final String qrPayload;

  const SecureOmrCameraCapture({
    required this.imageBytes,
    required this.qrPayload,
  });
}

/// Android camera capture that returns the complete camera frame containing the
/// whole printed A4 sheet and its decoded assignment QR. The image is then sent
/// through the same offline OMR pipeline
/// used by Windows batch scanning.
class SecureOmrCameraCaptureScreen extends StatefulWidget {
  const SecureOmrCameraCaptureScreen({super.key});

  @override
  State<SecureOmrCameraCaptureScreen> createState() => _SecureOmrCameraCaptureScreenState();
}

class _SecureOmrCameraCaptureScreenState extends State<SecureOmrCameraCaptureScreen> {
  late final MobileScannerController _controller;
  bool _completed = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _controller = MobileScannerController(
      detectionSpeed: DetectionSpeed.noDuplicates,
      returnImage: true,
      formats: const [BarcodeFormat.qrCode],
    );
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_completed) return;
    final barcode = capture.barcodes.cast<Barcode?>().firstWhere(
          (item) => item?.rawValue?.trim().isNotEmpty == true,
          orElse: () => null,
        );
    final raw = barcode?.rawValue?.trim();
    if (raw == null || !raw.startsWith('SEAS4|')) return;

    final bytes = capture.image;
    if (bytes == null || bytes.isEmpty) {
      if (mounted) setState(() => _message = 'تمت قراءة الرمز، لكن الكاميرا لم تُرجع صورة الورقة. أعد المحاولة.');
      return;
    }

    _completed = true;
    await _controller.stop();
    if (!mounted) return;
    Navigator.of(context).pop(
      SecureOmrCameraCapture(imageBytes: bytes, qrPayload: raw),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('مسح ورقة الاختبار'),
        actions: [
          IconButton(
            tooltip: 'تبديل الكاميرا',
            onPressed: () => _controller.switchCamera(),
            icon: const Icon(Icons.cameraswitch),
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(controller: _controller, onDetect: _onDetect),
          IgnorePointer(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // A4 portrait guide. Keep the whole physical sheet inside the
                // captured frame; the OMR engine cannot grade a QR-only crop.
                final width = math.min(
                  constraints.maxWidth * 0.88,
                  constraints.maxHeight * 0.72 * (210 / 297),
                );
                final height = width * (297 / 210);
                return Center(
                  child: Container(
                    width: width,
                    height: height,
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.white, width: 2),
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                );
              },
            ),
          ),
          if (_message != null)
            Positioned(
              left: 16,
              right: 16,
              bottom: 28,
              child: Material(
                color: Colors.black87,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(_message!, style: const TextStyle(color: Colors.white)),
                ),
              ),
            ),
          const Positioned(
            left: 24,
            right: 24,
            bottom: 88,
            child: Text(
              'أبقِ ورقة A4 كاملة داخل الإطار، وتأكد من ظهور رمز QR أعلى الورقة بوضوح.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white, shadows: [Shadow(blurRadius: 4)]),
            ),
          ),
        ],
      ),
    );
  }
}
