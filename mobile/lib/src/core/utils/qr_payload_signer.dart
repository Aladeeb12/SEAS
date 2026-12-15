import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Parsed metadata extracted from a signed SEAS QR code payload.
class ParsedQrPayload {
  final String formatVersion; // SEAS3 | SEAS2 | SEAS1
  final String? institutionCode;
  final String examShortId;
  final String versionCode;
  final String studentCode;
  final String signature;
  final bool signatureVerified;

  const ParsedQrPayload({
    required this.formatVersion,
    required this.institutionCode,
    required this.examShortId,
    required this.versionCode,
    required this.studentCode,
    required this.signature,
    required this.signatureVerified,
  });
}

/// Offline HMAC-SHA256 QR payload generator & verifier.
/// Compatible with SEAS v3.0 (`SEAS3|...`) and legacy v2/v1 sheets (`SEAS2|...`, `SEAS1|...`).
final class QrPayloadSigner {
  const QrPayloadSigner._();

  static const String defaultSalt = String.fromEnvironment(
    'OMR_HMAC_PUBLIC_SALT',
    defaultValue: 'SEAS_SHEET_V3',
  );

  static String signV3({
    required String examId,
    required String versionCode,
    required String studentCode,
    String secret = defaultSalt,
  }) {
    final examShort = _compactId(examId);
    final cleanVer = versionCode.trim().toUpperCase();
    final cleanStudent = studentCode.trim();
    final body = 'SEAS3|$examShort|$cleanVer|$cleanStudent';
    final sig = _hmacHex(body, secret, length: 8);
    return '$body|$sig';
  }

  static ParsedQrPayload? parse(String rawPayload, {String? secret}) {
    final parts = rawPayload.trim().split('|');
    if (parts.length == 5 && parts[0] == 'SEAS3') {
      final body = parts.sublist(0, 4).join('|');
      final verified = secret == null ? true : _constantTimeEquals(_hmacHex(body, secret, length: 8), parts[4]);
      return ParsedQrPayload(
        formatVersion: 'SEAS3',
        institutionCode: null,
        examShortId: parts[1],
        versionCode: parts[2],
        studentCode: parts[3],
        signature: parts[4],
        signatureVerified: verified,
      );
    }

    if (parts.length == 6 && parts[0] == 'SEAS2') {
      final body = parts.sublist(0, 5).join('|');
      final verified = secret == null ? true : _constantTimeEquals(_hmacHex(body, secret, length: 10), parts[5]);
      return ParsedQrPayload(
        formatVersion: 'SEAS2',
        institutionCode: parts[1],
        examShortId: parts[2],
        versionCode: parts[3],
        studentCode: parts[4],
        signature: parts[5],
        signatureVerified: verified,
      );
    }

    if (parts.length == 5 && parts[0] == 'SEAS1') {
      final body = parts.sublist(0, 4).join('|');
      final verified = secret == null ? true : _constantTimeEquals(_hmacHex(body, secret, length: 10), parts[4]);
      return ParsedQrPayload(
        formatVersion: 'SEAS1',
        institutionCode: null,
        examShortId: parts[1],
        versionCode: parts[2],
        studentCode: parts[3],
        signature: parts[4],
        signatureVerified: verified,
      );
    }

    return null;
  }

  static String _compactId(String id) {
    final stripped = id.replaceAll('-', '').trim();
    return stripped.length <= 10 ? stripped : stripped.substring(0, 10);
  }

  static String _hmacHex(String body, String secret, {required int length}) {
    final hmac = Hmac(sha256, utf8.encode(secret));
    final digest = hmac.convert(utf8.encode(body)).toString().toUpperCase();
    return digest.substring(0, length);
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}
