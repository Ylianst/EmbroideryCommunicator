import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'jef_threads.dart';
import 'sewing_design.dart';

/// Why a design file could not be read.
enum DesignError { notExp, notPes, notDst, notJef, cutShort, noStitches }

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

  SewingDesign build(
    String name, {
    List<int?> colors = const [],
    List<String?> threadNames = const [],
    List<Color?> shownColors = const [],
  }) {
    final design = SewingDesign(
      name,
      threads,
      colors: colors,
      threadNames: threadNames,
      shownColors: shownColors,
    );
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
  final listed = magic == '#PES'
      ? _pesThreads(data, pec)
      : const <_PesThread>[];
  return out.build(
    name,
    colors: [
      for (var t = 0; t < out.threads.length && t <= data[pec + 48]; t++)
        switch (data[pec + 49 + t]) {
          final color && >= 1 && <= 64 => color,
          _ => null,
        },
    ],
    threadNames: [for (final thread in listed) thread.name],
    shownColors: [for (final thread in listed) thread.color],
  );
}

/// Reads a Tajima .DST file: 512 bytes of header, then three bytes a record,
/// each a step of up to 12.1 mm made of 81, 27, 9, 3 and 1 tenths, +y upwards.
/// It has no thread colours, only where to change the thread.
SewingDesign readDstDesign(Uint8List data, String name) {
  const header = 512;
  if (data.length < header || String.fromCharCodes(data, 0, 3) != 'LA:') {
    throw const DesignFormatException(DesignError.notDst);
  }
  final out = _Builder();
  for (var i = header; i + 2 < data.length; i += 3) {
    final [a, b, c] = Uint8List.sublistView(data, i, i + 3);
    if (c & 0xF3 == 0xF3) break; // the end
    int bit(int byte, int n) => byte >> n & 1;
    final dx =
        (bit(a, 0) - bit(a, 1)) +
        (bit(b, 0) - bit(b, 1)) * 3 +
        (bit(a, 2) - bit(a, 3)) * 9 +
        (bit(b, 2) - bit(b, 3)) * 27 +
        (bit(c, 2) - bit(c, 3)) * 81;
    final dy =
        (bit(a, 7) - bit(a, 6)) +
        (bit(b, 7) - bit(b, 6)) * 3 +
        (bit(a, 5) - bit(a, 4)) * 9 +
        (bit(b, 5) - bit(b, 4)) * 27 +
        (bit(c, 5) - bit(c, 4)) * 81;
    switch (c & 0xC0) {
      case 0:
        out.stitch(dx, dy);
      case 0xC0:
        out
          ..nextThread()
          ..move(dx, dy);
      default: // a jump, or a sequin
        out.move(dx, dy);
    }
  }
  return out.build(name);
}

/// Reads a Janome .JEF file: where the stitches start, how many threads there
/// are and the number of each in Janome's palette, then signed pairs in
/// 0.1 mm, +y upwards. 0x80 introduces a control pair: 01 changes the thread,
/// 02 moves without a stitch, 10 is the end. The pair after 01 or 02 belongs
/// to it.
SewingDesign readJefDesign(Uint8List data, String name) {
  const fixed = 0x74;
  final view = ByteData.sublistView(data);
  int u32(int at) => view.getUint32(at, Endian.little);
  if (data.length < fixed) {
    throw const DesignFormatException(DesignError.notJef);
  }
  final start = u32(0);
  final count = u32(0x18);
  if (start < fixed || count > 1000 || fixed + 4 * count > start) {
    throw const DesignFormatException(DesignError.notJef);
  }
  if (start >= data.length) {
    throw const DesignFormatException(DesignError.cutShort);
  }
  final out = _Builder();
  var i = start;
  while (i + 1 < data.length) {
    final a = data[i];
    final b = data[i + 1];
    i += 2;
    if (a != 0x80) {
      out.stitch(_signed(a), _signed(b));
      continue;
    }
    if (b == 0x10 || i + 1 >= data.length) break;
    if (b == 0x01) {
      out.nextThread();
    } else if (b != 0x02) {
      throw const DesignFormatException(DesignError.notJef);
    }
    out.move(_signed(data[i]), _signed(data[i + 1]));
    i += 2;
  }
  final numbers = [
    for (var t = 0; t < count; t++)
      switch (u32(fixed + 4 * t)) {
        final n when n >= 1 && n <= jefThreads.length => n,
        _ => null,
      },
  ];
  return out.build(
    name,
    colors: [
      for (final n in numbers)
        n == null ? null : SewingDesign.nearestPaletteColor(jefColor(n)),
    ],
    threadNames: [for (final n in numbers) n == null ? null : jefThreads[n - 1].$1],
    shownColors: [for (final n in numbers) n == null ? null : jefColor(n)],
  );
}

/// For each version of .PES that lists its threads: the bytes before the
/// hoop's name (null: it has none), before the picture's file name, and after
/// it. Versions before 5 have no list.
const _pesHeaders = {
  '0050': (null, 24, 24),
  '0055': (null, 24, 24),
  '0056': (null, 24, 24),
  '0060': (null, 36, 24),
  '0070': (null, 36, 24),
  '0080': (null, 38, 26),
  '0090': (14, 30, 34),
  '0100': (14, 38, 34),
};

typedef _PesThread = ({String? name, Color color});

/// The list of threads in the header of a .PES from version 5 on, one for each
/// change of thread. Its maker and number do for a thread with no name; that
/// is null if it has none of these. The colour is the thread's own, where the
/// PEC block only has the number of one like it. Nothing if the header is not
/// as expected.
List<_PesThread> _pesThreads(Uint8List data, int pec) {
  final layout = _pesHeaders[String.fromCharCodes(data, 4, 8)];
  if (layout == null || pec > data.length) return const [];
  final (hoop, before, after) = layout;
  var at = 16;
  Uint8List take(int n) {
    if (at + n > pec) throw const FormatException('past the header');
    at += n;
    return Uint8List.sublistView(data, at - n, at);
  }

  int u16() => ByteData.sublistView(take(2)).getUint16(0, Endian.little);
  String text() {
    final raw = take(take(1)[0]);
    String decoded;
    try {
      decoded = utf8.decode(raw);
    } on FormatException {
      decoded = latin1.decode(raw);
    }
    return decoded.runes
        .where((c) => c >= 0x20 && c != 0x7F)
        .map(String.fromCharCode)
        .join()
        .trim();
  }

  try {
    for (var i = 0; i < 5; i++) {
      text(); // name, category, author, keywords, comments
    }
    if (hoop != null) {
      take(hoop);
      text();
    }
    take(before);
    text(); // the picture's file
    take(after);
    // Fills, motifs or feathers of its own come first, in a form not read here.
    if (u16() != 0 || u16() != 0 || u16() != 0) return const [];
    final count = u16();
    return [
      for (var i = 0; i < count; i++)
        () {
          final number = text();
          final look = take(8); // red, green, blue and five others
          final name = text();
          final brand = text();
          text(); // the chart
          final maker = number.isEmpty ? null : '$brand $number'.trim();
          return (
            name: name.isNotEmpty ? name : maker,
            color: Color.fromARGB(0xFF, look[0], look[1], look[2]),
          );
        }(),
    ];
  } on FormatException {
    return const [];
  }
}
