import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/src/core/utils/qr_payload_signer.dart';
import 'package:seas_mobile/src/features/sheet_generator/domain/entities/omr_sheet_spec.dart';

void main() {
  group('OmrSheetLayoutSpec (SEAS_A4_OMR_V3.0 Geometry Contract)', () {
    test('defines exact 4 corner fiducial centers on A4 (210x297mm)', () {
      final spec = OmrSheetLayoutSpec.forQuestionCount(20);
      final centers = spec.fiducialCentersMm;
      expect(centers.length, 4);
      expect(centers[0].x, 16.0);
      expect(centers[0].y, 16.0);
      expect(centers[1].x, 194.0);
      expect(centers[1].y, 16.0);
      expect(centers[2].x, 16.0);
      expect(centers[2].y, 281.0);
      expect(centers[3].x, 194.0);
      expect(centers[3].y, 281.0);
    });

    test('maintains zero bubble overlap and safe margins for 12, 20, 30, and 50 questions', () {
      for (final qCount in const [12, 20, 30, 50]) {
        final spec = OmrSheetLayoutSpec.forQuestionCount(qCount);
        final minAllowedCenterDist = spec.bubbleRadiusMm * 2.0 + 0.8;

        for (var i = 0; i < qCount; i++) {
          final p0 = spec.answerBubbleCenterMm(i, 0);
          final p1 = spec.answerBubbleCenterMm(i, 1);

          // Horizontal separation between adjacent options
          expect((p0.x - p1.x).abs(), greaterThanOrEqualTo(minAllowedCenterDist));

          // Vertical bounds strictly between grid top header and bottom fiducials (277mm)
          expect(p0.y - spec.bubbleRadiusMm, greaterThan(OmrSheetLayoutSpec.gridTopFromTopMm + 7.5));
          expect(p0.y + spec.bubbleRadiusMm, lessThanOrEqualTo(OmrSheetLayoutSpec.gridBottomFromTopMm));

          // Vertical separation from next row in same column
          if (i + 1 < qCount && (i ~/ spec.rowsPerCol) == ((i + 1) ~/ spec.rowsPerCol)) {
            final nextRow = spec.answerBubbleCenterMm(i + 1, 0);
            expect(nextRow.y - p0.y, greaterThanOrEqualTo(minAllowedCenterDist));
          }
        }
      }
    });

    test('Student ID Bubble Grid (6x10) and Version Selector fit cleanly without overlap', () {
      final spec = OmrSheetLayoutSpec.forQuestionCount(
        30,
        identityMode: SheetIdentityMode.studentIdBubbleGrid,
      );
      final grid = spec.studentIdGrid;
      final minDist = grid.bubbleRadiusMm * 2.0 + 0.6;

      // Clear of top-left fiducial (12..20mm)
      expect(grid.boxMm.x, greaterThanOrEqualTo(24.0));
      expect(grid.boxMm.y, greaterThanOrEqualTo(24.0));
      expect(grid.boxMm.bottom, lessThan(75.0));

      // Verify all 60 digit bubbles stay inside boxMm with clean spacing
      for (var col = 0; col < grid.digitColumns; col++) {
        for (var d = 0; d <= 9; d++) {
          final c = grid.digitBubbleCenter(col, d);
          expect(c.x - grid.bubbleRadiusMm, greaterThan(grid.boxMm.x));
          expect(c.x + grid.bubbleRadiusMm, lessThan(grid.boxMm.right));
          expect(c.y + grid.bubbleRadiusMm, lessThan(grid.boxMm.bottom));
          if (d < 9) {
            final next = grid.digitBubbleCenter(col, d + 1);
            expect(next.y - c.y, greaterThanOrEqualTo(minDist));
          }
          if (col + 1 < grid.digitColumns) {
            final right = grid.digitBubbleCenter(col + 1, d);
            expect(right.x - c.x, greaterThanOrEqualTo(minDist));
          }
        }
      }

      // Verify version bubbles A..D do not overlap
      for (var i = 0; i < grid.versionCodes.length - 1; i++) {
        final a = grid.versionBubbleCenter(i);
        final b = grid.versionBubbleCenter(i + 1);
        final dist = math.sqrt(math.pow(a.x - b.x, 2) + math.pow(a.y - b.y, 2));
        expect(dist, greaterThan(grid.versionBubbleRadiusMm * 2.0 + 4.0));
      }
    });

    test('rejects unsupported question counts outside 1..50', () {
      expect(() => OmrSheetLayoutSpec.forQuestionCount(0), throwsRangeError);
      expect(() => OmrSheetLayoutSpec.forQuestionCount(51), throwsRangeError);
    });
  });

  group('QrPayloadSigner (Offline HMAC-SHA256)', () {
    test('signs and verifies SEAS3 payloads and detects tampering', () {
      const secret = 'UNIT_TEST_SECRET';
      final signed = QrPayloadSigner.signV3(
        examId: '123e4567-e89b-12d3-a456-426614174000',
        versionCode: 'B',
        studentCode: '240918',
        secret: secret,
      );

      final parsedValid = QrPayloadSigner.parse(signed, secret: secret);
      expect(parsedValid, isNotNull);
      expect(parsedValid!.formatVersion, 'SEAS3');
      expect(parsedValid.versionCode, 'B');
      expect(parsedValid.studentCode, '240918');
      expect(parsedValid.signatureVerified, isTrue);

      final tampered = signed.replaceFirst('|B|', '|A|');
      final parsedTampered = QrPayloadSigner.parse(tampered, secret: secret);
      expect(parsedTampered, isNotNull);
      expect(parsedTampered!.signatureVerified, isFalse);
    });
  });
}
