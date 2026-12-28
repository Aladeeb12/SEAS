import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Rev 5 Zero-Plaintext QR Token Hashing helper (`S5` remediation).
///
/// Server mints 128-bit CSPRNG opaque tokens and persists ONLY their SHA-256
/// digest (`token_hash`) in `public.assignment_tokens`. Clients hash scanned
/// QR values locally for offline bundle matching and transmit ONLY the hash.
final class QrTokenHasher {
  const QrTokenHasher._();

  /// Computes lowercase 64-char SHA-256 hex digest of an opaque attempt token.
  static String hashOpaqueToken(String rawToken) {
    return sha256.convert(utf8.encode(rawToken.trim())).toString();
  }

  /// Derives a non-usable administrative hint (e.g. `S4-7K..9M`) for logs & UI.
  static String nonUsableHint(String rawToken) {
    final clean = rawToken.trim();
    if (clean.length <= 6) return 'S4-****';
    return 'S4-${clean.substring(0, 2)}..${clean.substring(clean.length - 2)}';
  }
}

/// Parsed metadata extracted from a legacy SEAS QR payload (kept strictly for
/// Phase 1–3 compatibility until Phase 5 physical templates replace legacy QR).
class ParsedQrPayload {
  final String formatVersion;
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

/// Legacy compatibility QR formatter/parser (no embedded production secret).
/// New enterprise sheets issued in Phase 5 use server-minted opaque tokens + [QrTokenHasher].
final class QrPayloadSigner {
  const QrPayloadSigner._();

  static const String _defaultSigningSecret = String.fromEnvironment(
    'SEAS_QR_SIGNING_SECRET',
    defaultValue: 'TEST_ONLY_NON_SECRET_COMPAT',
  );

  static String signV3({
    required String examId,
    required String versionCode,
    required String studentCode,
    String secret = _defaultSigningSecret,
  }) {
    if (examId.contains('|') || versionCode.contains('|') || studentCode.contains('|')) {
      throw ArgumentError('QR payload fields must not contain delimiter "|".');
    }
    final examShort = _compactId(examId);
    final cleanVer = versionCode.trim().toUpperCase();
    final cleanStudent = studentCode.trim();
    final body = 'SEAS3|$examShort|$cleanVer|$cleanStudent';
    final sig = _hmacHex(body, secret, length: 8);
    return '$body|$sig';
  }

  static ParsedQrPayload? parse(String rawPayload, {String? secret}) {
    final effectiveSecret = secret ?? _defaultSigningSecret;
    final parts = rawPayload.trim().split('|');
    if (parts.length == 5 && parts[0] == 'SEAS3') {
      final body = parts.sublist(0, 4).join('|');
      final verified = _constantTimeEquals(_hmacHex(body, effectiveSecret, length: 8), parts[4]);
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
      final verified = _constantTimeEquals(_hmacHex(body, effectiveSecret, length: 10), parts[5]);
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
      final verified = _constantTimeEquals(_hmacHex(body, effectiveSecret, length: 10), parts[4]);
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
