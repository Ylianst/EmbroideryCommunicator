import 'dart:typed_data';

import '../models/stitch.dart';
import 'exp_preview.dart';

/// Parser for the .EXP embroidery file format (Melco / Bravo systems).
///
/// Ported from the legacy `ExpFileParser.cs`. Movement is encoded in pairs of
/// bytes at 0.1mm resolution; special commands always start with byte 128.
class ExpFileParser {
  const ExpFileParser._();

  /// Parses .EXP file data from a byte array into an [EmbroideryPattern].
  static EmbroideryPattern parseFromBytes(Uint8List fileData, String fileName) {
    final pattern = EmbroideryPattern(
      fileName: fileName,
      sourceData: fileData,
    );

    double currentX = 0;
    double currentY = 0;
    bool inJump = false;

    for (int i = 0; i + 1 < fileData.length; i += 2) {
      final byte1 = fileData[i];
      final byte2 = fileData[i + 1];

      // Special commands always start with 128.
      if (byte1 == 128) {
        if (byte2 == 1) {
          pattern.stitches
              .add(StitchPoint(currentX, currentY, StitchType.colorChange));
          inJump = false;
        } else if (byte2 == 4) {
          inJump = true;
        } else if (byte2 == 128) {
          pattern.stitches
              .add(StitchPoint(currentX, currentY, StitchType.end));
          inJump = false;
        }
        continue;
      }

      final deltaX = decodeMovement(byte1);
      final deltaY = decodeMovement(byte2);

      // A (0,0) after a special command establishes the origin of a new segment.
      if (deltaX == 0 && deltaY == 0) {
        if (pattern.stitches.isNotEmpty) {
          final last = pattern.stitches.last;
          if (last.type == StitchType.colorChange ||
              last.type == StitchType.end) {
            pattern.stitches
                .add(StitchPoint(currentX, currentY, StitchType.normal));
          }
        }
        inJump = false;
        continue;
      }

      currentX += deltaX;
      currentY += deltaY;

      pattern.stitches.add(
        StitchPoint(currentX, currentY,
            inJump ? StitchType.jump : StitchType.normal),
      );
      inJump = false;
    }

    return pattern;
  }

  static double decodeMovement(int value) => ExpPreview.decodeMovement(value);

  /// True when [data] looks like a plausible .EXP payload (non-empty, even length).
  static bool isValidExpData(Uint8List data) =>
      data.isNotEmpty && data.length % 2 == 0;

  static const int previewWidth = ExpPreview.previewWidth;
  static const int previewHeight = ExpPreview.previewHeight;

  /// Generates the monochrome bitmap stored alongside a design.
  static Uint8List generatePreviewImage(Uint8List expFileData) =>
      ExpPreview.generatePreviewImage(expFileData);
}
