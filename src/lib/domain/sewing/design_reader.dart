import 'dart:typed_data';

import 'sewing_design.dart';

/// Why a design file could not be read.
enum DesignError { notExp, notPes, cutShort, noStitches }

class DesignFormatException implements Exception {
  final DesignError error;
  const DesignFormatException(this.error);

  @override
  String toString() => 'DesignFormatException(${error.name})';
}

int _signed(int byte) => byte > 127 ? byte - 256 : byte;

/// Collects needle positions, remembering moves made without a stitch.
class _Builder {
  final threads = <List<NeedlePoint>>[[]];
  double x = 0;
  double y = 0;
  bool _moved = false;

  void move(int dx, int dy) {
    x += dx;
    y += dy;
    _moved = true;
  }

  void stitch(int dx, int dy) {
    x += dx;
    y += dy;
    threads.last.add(NeedlePoint(x, y, afterMove: _moved));
    _moved = false;
  }

  void nextThread() {
    threads.add([]);
    _moved = true;
  }

  SewingDesign build(String name, [List<int?> colors = const []]) {
    final design = SewingDesign(name, threads, colors: colors);
    if (design.stitchCount == 0) {
      throw const DesignFormatException(DesignError.noStitches);
    }
    return design;
  }
}

/// Reads a Melco/Bernina .EXP file for sewing.
///
/// Signed pairs in 0.1 mm, +y upwards. 0x80 introduces a control pair: 01
/// changes the thread, 02 and 04 move without a stitch, 80 trims. The pair
/// after any of them belongs to it and puts no stitch in -- which is where this
/// differs from `ExpFileParser`, made for looking at a file.
SewingDesign readExpDesign(Uint8List data, String name) {
  final out = _Builder();
  var i = 0;
  while (i + 1 < data.length) {
    final a = data[i];
    final b = data[i + 1];
    i += 2;
    if (a != 0x80) {
      out.stitch(_signed(a), _signed(b));
      continue;
    }
    if (b == 0x81 || i + 1 >= data.length) break; // the machine's end mark
    if (b == 0x01) {
      out.nextThread();
    } else if (b != 0x02 && b != 0x04 && b != 0x80) {
      throw const DesignFormatException(DesignError.notExp);
    }
    if (data[i] == 0x80) continue; // straight on to another control pair
    out.move(_signed(data[i]), _signed(data[i + 1]));
    i += 2;
  }
  return out.build(name);
}

/// Reads a Brother .PES file through the PEC block every version of it
/// carries: the stitches as the machine would sew them, in 0.1 mm with +y
/// downwards, so y is turned over.
SewingDesign readPesDesign(Uint8List data, String name) {
  final magic = data.length < 12 ? '' : String.fromCharCodes(data, 0, 4);
  final int pec;
  if (magic == '#PEC') {
    pec = 8;
  } else if (magic == '#PES') {
    pec = ByteData.sublistView(data).getUint32(8, Endian.little);
  } else {
    throw const DesignFormatException(DesignError.notPes);
  }

  var i = pec + 532;
  int next() {
    if (i >= data.length) {
      throw const DesignFormatException(DesignError.cutShort);
    }
    return data[i++];
  }

  // One coordinate: a byte, or two when it is long or is a jump or a trim.
  (int, bool) step(int v) {
    if (v & 0x80 == 0) return (v >= 0x40 ? v - 0x80 : v, false);
    final value = (v & 0x0F) << 8 | next();
    return (value >= 0x800 ? value - 0x1000 : value, v & 0x30 != 0);
  }

  final out = _Builder();
  if (i >= data.length) {
    throw const DesignFormatException(DesignError.cutShort);
  }
  while (i < data.length) {
    final v = next();
    if (v == 0xFF) break;
    if (v == 0xFE && i < data.length && data[i] == 0xB0) {
      out.nextThread();
      i += 2;
      continue;
    }
    final (dx, jumpX) = step(v);
    final (dy, jumpY) = step(next());
    if (jumpX || jumpY) {
      out.move(dx, -dy);
    } else {
      out.stitch(dx, -dy);
    }
  }
  return out.build(name, [
    for (var t = 0; t < out.threads.length && t <= data[pec + 48]; t++)
      switch (data[pec + 49 + t]) {
        final color && >= 1 && <= 64 => color,
        _ => null,
      },
  ]);
}
