import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Cryptographic PBKDF2-HMAC-SHA256 Key Derivation Function (`S3` remediation).
///
/// Replaces legacy unsalted SHA-256 hashing for optional local offline PIN unlock.
/// Primary user authentication is always enforced server-side by Supabase Auth.
final class PasswordKdf {
  const PasswordKdf._();

  static const String _scheme = 'pbkdf2_sha256';
  static const int defaultIterations = 12000;
  static const int _saltBytes = 16;
  static const int _derivedKeyLength = 32;

  /// Derives a salted PBKDF2-HMAC-SHA256 encoded hash string (`pbkdf2_sha256$iter$salt$dk`).
  static String hashSecret(
    String secret, {
    int iterations = defaultIterations,
    Uint8List? saltOverride,
  }) {
    final salt = saltOverride ?? _randomSalt(_saltBytes);
    final dk = _pbkdf2HmacSha256(
      password: utf8.encode(secret.trim()),
      salt: salt,
      iterations: iterations,
      keyLength: _derivedKeyLength,
    );
    return '$_scheme\$$iterations\$${base64UrlEncode(salt)}\$${base64UrlEncode(dk)}';
  }

  /// Verifies [candidateSecret] against a stored PBKDF2 hash in constant time.
  static bool verifySecret(String candidateSecret, String storedHash) {
    final parts = storedHash.split(r'$');
    if (parts.length != 4 || parts[0] != _scheme) {
      return false;
    }
    final iterations = int.tryParse(parts[1]);
    if (iterations == null || iterations < 1000) {
      return false;
    }
    try {
      final salt = base64Url.decode(parts[2]);
      final expected = base64Url.decode(parts[3]);
      final actual = _pbkdf2HmacSha256(
        password: utf8.encode(candidateSecret.trim()),
        salt: salt,
        iterations: iterations,
        keyLength: expected.length,
      );
      return _constantTimeEquals(actual, expected);
    } catch (_) {
      return false;
    }
  }

  /// Generates a SHA-256 hex digest for QR opaque token hashing (`Rev 5` Zero-Plaintext contract).
  static String sha256Hex(String input) {
    return sha256.convert(utf8.encode(input)).toString();
  }

  static Uint8List _randomSalt(int length) {
    final rng = Random.secure();
    return Uint8List.fromList(List<int>.generate(length, (_) => rng.nextInt(256)));
  }

  static Uint8List _pbkdf2HmacSha256({
    required List<int> password,
    required List<int> salt,
    required int iterations,
    required int keyLength,
  }) {
    final hmac = Hmac(sha256, password);
    const hashLen = 32;
    final blockCount = (keyLength / hashLen).ceil();
    final output = BytesBuilder(copy: false);

    for (var blockIndex = 1; blockIndex <= blockCount; blockIndex++) {
      final saltWithIndex = Uint8List(salt.length + 4)
        ..setRange(0, salt.length, salt)
        ..[salt.length] = (blockIndex >> 24) & 0xff
        ..[salt.length + 1] = (blockIndex >> 16) & 0xff
        ..[salt.length + 2] = (blockIndex >> 8) & 0xff
        ..[salt.length + 3] = blockIndex & 0xff;

      var u = Uint8List.fromList(hmac.convert(saltWithIndex).bytes);
      final t = Uint8List.fromList(u);

      for (var iter = 1; iter < iterations; iter++) {
        u = Uint8List.fromList(hmac.convert(u).bytes);
        for (var j = 0; j < hashLen; j++) {
          t[j] ^= u[j];
        }
      }
      output.add(t);
    }

    final all = output.takeBytes();
    return Uint8List.sublistView(all, 0, keyLength);
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
