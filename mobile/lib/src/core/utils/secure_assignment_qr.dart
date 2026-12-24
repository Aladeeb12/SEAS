import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:zxing2/qrcode.dart';

import 'qr_payload_signer.dart';

/// Parsed SEAS4 QR. The plaintext token is ephemeral and must never be persisted.
class SecureAssignmentQrPayload {
  final String assignmentId;
  final String examVersionId;
  final String rawToken;

  const SecureAssignmentQrPayload({
    required this.assignmentId,
    required this.examVersionId,
    required this.rawToken,
  });

  static final RegExp _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    caseSensitive: false,
  );
  static final RegExp _token = RegExp(r'^[0-9a-f]{64}$', caseSensitive: false);

  factory SecureAssignmentQrPayload.parse(String value) {
    final parts = value.trim().split('|');
    if (parts.length != 4 || parts[0] != 'SEAS4') {
      throw const FormatException('رمز الورقة ليس من الإصدار الآمن SEAS4.');
    }
    final assignmentId = parts[1].trim();
    final versionId = parts[2].trim();
    final token = parts[3].trim().toLowerCase();
    if (!_uuid.hasMatch(assignmentId) ||
        !_uuid.hasMatch(versionId) ||
        !_token.hasMatch(token)) {
      throw const FormatException('بيانات رمز الورقة غير مكتملة أو غير صالحة.');
    }
    return SecureAssignmentQrPayload(
      assignmentId: assignmentId,
      examVersionId: versionId,
      rawToken: token,
    );
  }

  static String compose({
    required String assignmentId,
    required String examVersionId,
    required String rawToken,
  }) {
    if (!_uuid.hasMatch(assignmentId) ||
        !_uuid.hasMatch(examVersionId) ||
        !_token.hasMatch(rawToken)) {
      throw ArgumentError('Invalid secure OMR QR payload fields.');
    }
    return 'SEAS4|$assignmentId|$examVersionId|${rawToken.toLowerCase()}';
  }

  String get tokenHash => QrTokenHasher.hashOpaqueToken(rawToken);

  /// Non-sensitive diagnostic form. Never logs or serializes [rawToken].
  Map<String, String> toSafeMetadata() => <String, String>{
        'assignment_id': assignmentId,
        'exam_version_id': examVersionId,
        'token_hash': tokenHash,
      };
}

/// QR image decoder shared by Windows file scanning and camera image capture.
class SecureOmrQrImageDecoder {
  const SecureOmrQrImageDecoder();

  String decode(Uint8List bytes) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) {
      throw const FormatException('تعذر قراءة صورة الورقة.');
    }
    final rgba = decoded
        .convert(numChannels: 4)
        .getBytes(order: img.ChannelOrder.bgra);
    final pixels = rgba.buffer.asInt32List(
      rgba.offsetInBytes,
      rgba.lengthInBytes ~/ 4,
    );
    final source = RGBLuminanceSource(decoded.width, decoded.height, pixels);
    final bitmap = BinaryBitmap(HybridBinarizer(source));
    try {
      return QRCodeReader().decode(bitmap).text;
    } catch (_) {
      throw const FormatException('لم يتم العثور على رمز QR واضح في الصورة.');
    }
  }
}
