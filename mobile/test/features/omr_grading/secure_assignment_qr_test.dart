import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/src/core/utils/qr_payload_signer.dart';
import 'package:seas_mobile/src/core/utils/secure_assignment_qr.dart';

void main() {
  group('SecureAssignmentQrPayload (SEAS4)', () {
    const assignmentId = '10000000-0000-4000-8000-000000000001';
    const versionId = '20000000-0000-4000-8000-000000000002';
    const token = 'aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899';

    test('round trips opaque assignment token without placing a student identity in the QR', () {
      final encoded = SecureAssignmentQrPayload.compose(
        assignmentId: assignmentId,
        examVersionId: versionId,
        rawToken: token,
      );
      final parsed = SecureAssignmentQrPayload.parse(encoded);
      expect(parsed.assignmentId, assignmentId);
      expect(parsed.examVersionId, versionId);
      expect(parsed.rawToken, token);
      expect(encoded, startsWith('SEAS4|$assignmentId|$versionId|'));
      expect(encoded.contains('student'), isFalse);
    });

    test('computes only the SHA-256 token digest for durable local cache', () {
      final parsed = SecureAssignmentQrPayload.parse(
        SecureAssignmentQrPayload.compose(
          assignmentId: assignmentId,
          examVersionId: versionId,
          rawToken: token,
        ),
      );
      expect(parsed.tokenHash, QrTokenHasher.hashOpaqueToken(token));
      expect(parsed.toSafeMetadata().containsValue(token), isFalse);
      expect(parsed.toSafeMetadata()['token_hash'], parsed.tokenHash);
    });

    test('rejects legacy QR, malformed UUIDs and non-opaque tokens', () {
      expect(() => SecureAssignmentQrPayload.parse('SEAS3|exam|A|100001|deadbeef'), throwsFormatException);
      expect(
        () => SecureAssignmentQrPayload.compose(
          assignmentId: 'not-a-uuid',
          examVersionId: versionId,
          rawToken: token,
        ),
        throwsArgumentError,
      );
      expect(
        () => SecureAssignmentQrPayload.parse('SEAS4|$assignmentId|$versionId|short'),
        throwsFormatException,
      );
    });
  });
}
