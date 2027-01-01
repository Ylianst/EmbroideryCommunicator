import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'jef_threads.dart';
import 'sewing_design.dart';

/// [dx],[dy] in as few steps as possible with none over [limit] either way.
Iterable<(int, int)> _steps(int dx, int dy, int limit) sync* {
  final n = (math.max(dx.abs(), dy.abs()) / limit).ceil();
  for (var i = 1; i <= n; i++) {
    yield (
      dx * i ~/ n - dx * (i - 1) ~/ n,
      dy * i ~/ n - dy * (i - 1) ~/ n,
    );
  }
}

/// [name] as a label inside a file: 16 characters, all ASCII. One with no
/// letter that can be shown, such as a Japanese one, is only "design".
String _label(String name) {
  final ascii = String.fromCharCodes([
    for (final c in name.codeUnits) c >= 0x20 && c < 0x7F ? c : 0x5F,
  ]);
  final label = ascii.contains(RegExp('[A-Za-z0-9]')) ? ascii : 'design';
  return label.padRight(16).substring(0, 16);
}

/// Writes a Melco/Bernina .EXP file, as `readExpDesign` reads it, with the
/// middle of the design at 0,0.
///
/// One step is at most 12.7 mm, so a longer stitch is a move most of the way
/// and a stitch for the rest, which sews the same. EXP has no thread colours.
Uint8List writeExpDesign(SewingDesign design) {
  const limit = 127; // -128 is the byte that introduces a control pair
  final out = BytesBuilder();
  void pair(int a, int b) => out
    ..addByte(a & 0xFF)
    ..addByte(b & 0xFF);
  void move(int dx, int dy) {
    pair(0x80, 0x04);
    pair(dx, dy);
  }

  var x = 0;
  var y = 0;
  for (final (i, thread) in design.placed().threads.indexed) {
    if (i > 0) {
      pair(0x80, 0x01);
      pair(0, 0);
    }
    for (final (n, p) in thread.indexed) {
      final steps = _steps(p.x.round() - x, p.y.round() - y, limit).toList();
      x = p.x.round();
      y = p.y.round();
      final last = n == 0 || p.afterMove || steps.isEmpty
          ? (0, 0)
          : steps.removeLast();
      for (final (dx, dy) in steps) {
        move(dx, dy);
      }
      pair(last.$1, last.$2);
    }
  }
  return out.takeBytes();
}

/// One DST record: a step of at most 12.1 mm each way, made of 81, 27, 9, 3
/// and 1 tenths, each added, taken away or left out. [kind] is the bits that
/// tell a stitch from a jump and a change of thread.
List<int> _dstRecord(int dx, int dy, int kind) {
  // The byte, and the bits that add and take away, for x and for y.
  const parts = [
    (81, 2, (2, 3), (5, 4)),
    (27, 1, (2, 3), (5, 4)),
    (9, 0, (2, 3), (5, 4)),
    (3, 1, (0, 1), (7, 6)),
    (1, 0, (0, 1), (7, 6)),
  ];
  final out = [0, 0, kind];
  var x = dx;
  var y = dy;
  for (final (size, byte, (addX, takeX), (addY, takeY)) in parts) {
    final rest = (size - 1) ~/ 2; // what the smaller ones can still make up
    if (x > rest) {
      out[byte] |= 1 << addX;
      x -= size;
    } else if (x < -rest) {
      out[byte] |= 1 << takeX;
      x += size;
    }
    if (y > rest) {
      out[byte] |= 1 << addY;
      y -= size;
    } else if (y < -rest) {
      out[byte] |= 1 << takeY;
      y += size;
    }
  }
  assert(x == 0 && y == 0, 'a step too long for DST');
  return out;
}

/// Writes a Tajima .DST file, as `readDstDesign` reads it, with the middle of
/// the design at 0,0. DST has no thread colours, only where they change.
Uint8List writeDstDesign(SewingDesign design) {
  const limit = 121;
  const stitched = 0x03;
  const jumped = 0x83;
  const changed = 0xC3;
  final placed = design.placed();
  final body = _Bytes();
  var records = 0;
  void record(int dx, int dy, int kind) {
    body.add(_dstRecord(dx, dy, kind));
    records++;
  }

  var x = 0;
  var y = 0;
  for (final (i, thread) in placed.threads.indexed) {
    if (i > 0) record(0, 0, changed);
    for (final (n, p) in thread.indexed) {
      final steps = _steps(p.x.round() - x, p.y.round() - y, limit).toList();
      x = p.x.round();
      y = p.y.round();
      final last = n == 0 || p.afterMove || steps.isEmpty
          ? (0, 0)
          : steps.removeLast();
      for (final (dx, dy) in steps) {
        record(dx, dy, jumped);
      }
      record(last.$1, last.$2, stitched);
    }
  }
  body.add([0, 0, 0xF3]);
  records++;

  // How far it goes each way from where it starts, which is the middle.
  final box = placed.bounds;
  String field(num v, int width) => '${v.round().abs()}'.padLeft(width);
  String signed(int v) => '${v < 0 ? '-' : '+'}${field(v, 5)}';
  final header = StringBuffer()
    ..write('LA:${_label(design.name)}\r')
    ..write('ST:${field(records, 7)}\r')
    ..write('CO:${field(placed.threads.length - 1, 3)}\r')
    ..write('+X:${field(box.right, 5)}\r-X:${field(box.left, 5)}\r')
    ..write('+Y:${field(box.bottom, 5)}\r-Y:${field(box.top, 5)}\r')
    ..write('AX:${signed(x)}\rAY:${signed(y)}\r') // where it ends
    ..write('MX:${signed(0)}\rMY:${signed(0)}\r')
    ..write('PD:******\r\x1A');
  return (_Bytes()
        ..text(header.toString().padRight(512))
        ..add(body.takeBytes()))
      .takeBytes();
}

/// The number .JEF gives the smallest hoop a design fits, in 0.1 mm. These are
/// as found in files from other programs.
int _jefHoop(int width, int height) {
  const hoops = [
    (500, 500, 1),
    (1100, 1100, 0),
    (1260, 1100, 3),
    (1400, 1400, 15),
    (1400, 2000, 2),
    (2000, 2000, 4),
    (2400, 1500, 6),
  ];
  for (final (w, h, number) in hoops) {
    if (width <= w && height <= h) return number;
  }
  return 4;
}

/// Writes a Janome .JEF file, as `readJefDesign` reads it, with the middle of
/// the design at 0,0 and each thread in the colour of Janome's most like it.
Uint8List writeJefDesign(SewingDesign design) {
  const limit = 127; // -128 is the byte that introduces a control pair
  const stitchType = 0x0D;
  final placed = design.placed();
  final palette = [for (var n = 1; n <= jefThreads.length; n++) jefColor(n)];

  final body = _Bytes();
  var x = 0;
  var y = 0;
  for (final (i, thread) in placed.threads.indexed) {
    if (i > 0) body.add([0x80, 0x01, 0, 0]);
    for (final (n, p) in thread.indexed) {
      final steps = _steps(p.x.round() - x, p.y.round() - y, limit).toList();
      x = p.x.round();
      y = p.y.round();
      final last = n == 0 || p.afterMove || steps.isEmpty
          ? (0, 0)
          : steps.removeLast();
      for (final (dx, dy) in steps) {
        body
          ..add([0x80, 0x02])
          ..u8(dx)
          ..u8(dy);
      }
      body
        ..u8(last.$1)
        ..u8(last.$2);
    }
  }
  body.add([0x80, 0x10]);
  final stitches = body.takeBytes();

  final box = placed.bounds;
  final halfWidth = math.max(-box.left, box.right).round();
  final halfHeight = math.max(-box.top, box.bottom).round();
  final now = DateTime.now();
  String two(int v) => '$v'.padLeft(2, '0');
  final out = _Bytes()
    ..u32(0x74 + 8 * placed.threads.length) // where the stitches start
    ..u32(0x14)
    ..text('${'${now.year}'.padLeft(4, '0')}${two(now.month)}${two(now.day)}')
    ..text('${two(now.hour)}${two(now.minute)}${two(now.second)}')
    ..u16(0)
    ..u32(placed.threads.length)
    ..u32(stitches.length ~/ 2)
    ..u32(_jefHoop(2 * halfWidth, 2 * halfHeight));
  for (final v in [halfWidth, halfHeight, halfWidth, halfHeight]) {
    out.u32(v);
  }
  // The room left in each of these hoops, or -1 where it doesn't fit.
  for (final (w, h) in const [
    (1100, 1100),
    (500, 500),
    (1400, 2000),
    (1400, 2000),
  ]) {
    final besideX = w ~/ 2 - halfWidth;
    final besideY = h ~/ 2 - halfHeight;
    final fits = besideX >= 0 && besideY >= 0;
    for (final v in [besideX, besideY, besideX, besideY]) {
      out.u32(fits ? v : -1);
    }
  }
  for (var i = 0; i < placed.threads.length; i++) {
    out.u32(
      SewingDesign.nearestColor(
        placed.shownColors[i] ?? SewingDesign.paletteColor(placed.colorOf(i)),
        palette,
      ),
    );
  }
  for (var i = 0; i < placed.threads.length; i++) {
    out.u32(stitchType);
  }
  out.add(stitches);
  return out.takeBytes();
}

/// What thread [i] of [design] looks like, in the colour it has or the one it
/// is drawn in, as red, green and blue.
int _rgb(SewingDesign design, int i) =>
    (design.shownColors[i] ?? SewingDesign.paletteColor(design.colorOf(i)))
        .toARGB32() &
    0xFFFFFF;

/// Writes a Husqvarna Viking and Pfaff .VP3 file, as `readVp3Design` reads it,
/// with the middle of the design at 0,0. Every move, and every stitch over
/// 12.7 mm, is one long step.
Uint8List writeVp3Design(SewingDesign design) {
  const limit = 127; // -128 is the byte that introduces a control pair
  const writer = 'Produced by     Software Ltd';
  final placed = design.placed();
  final box = placed.bounds;
  final left = box.left.round();
  final right = box.right.round();
  final bottom = box.top.round(); // of a Rect: the smallest y
  final top = box.bottom.round();

  void place(_Bytes out, int v) => out.u32be(v * 100);
  void wide(_Bytes out, String s) {
    out.u16be(2 * s.length);
    s.codeUnits.forEach(out.u16be);
  }

  void narrow(_Bytes out, String s) {
    final bytes = utf8.encode(s);
    out
      ..u16be(bytes.length)
      ..add(bytes);
  }

  void block(_Bytes out, int kind, _Bytes content) {
    final bytes = content.takeBytes();
    out
      ..add([0, kind, 0])
      ..u32be(bytes.length)
      ..add(bytes);
  }

  final threads = _Bytes();
  var x = 0;
  var y = 0;
  for (final (i, thread) in placed.threads.indexed) {
    final startX = x;
    final startY = y;
    final stitches = _Bytes()..add([0x0A, 0xF6, 0x00]);
    for (final (n, p) in thread.indexed) {
      final dx = p.x.round() - x;
      final dy = y - p.y.round();
      x += dx;
      y -= dy;
      if (n == 0 || p.afterMove || dx.abs() > limit || dy.abs() > limit) {
        stitches
          ..add([0x80, 0x01])
          ..u16be(dx)
          ..u16be(dy)
          ..add([0x80, 0x02]);
      } else {
        stitches
          ..u8(dx)
          ..u8(dy);
      }
    }
    final content = _Bytes();
    place(content, startX);
    place(content, startY);
    final rgb = _rgb(placed, i);
    content
      ..add([1, 0]) // colours, and how they run into each other
      ..add([rgb >> 16, rgb >> 8 & 0xFF, rgb & 0xFF, 0, 0, 0])
      ..add([5, 40]); // rayon, 40 weight
    narrow(content, '');
    narrow(content, placed.threadNames[i] ?? '');
    narrow(content, '');
    place(content, x - startX);
    place(content, y - startY);
    block(content, 1, stitches);
    content.u8(0);
    block(threads, 5, content);
  }

  final inner = _Bytes()
    ..u32be(0) // the middle
    ..u32be(0)
    ..add([0, 0, 0]);
  for (final v in [left, right, bottom, top, right - left, top - bottom]) {
    place(inner, v);
  }
  wide(inner, '');
  inner.add([0x64, 0x64]);
  for (final v in [0x1000, 0, 0, 0x1000]) {
    inner.u32be(v);
  }
  inner
    ..text('xxPP')
    ..add([1, 0]);
  wide(inner, writer);
  inner
    ..u16be(placed.threads.length)
    ..add(threads.takeBytes());

  final outer = _Bytes();
  wide(outer, '');
  for (final v in [right, top, left, bottom]) {
    place(outer, v);
  }
  outer
    ..u32be(placed.stitchCount)
    ..u8(0)
    ..u8(placed.threads.length)
    ..add([0x0C, 0, 1]);
  block(outer, 3, inner);

  final out = _Bytes()..text('%vsm%\x00');
  wide(out, writer);
  block(out, 2, outer);
  return out.takeBytes();
}

/// Writes a Singer .XXX file, as `readXxxDesign` reads it, with the middle of
/// the design at 0,0. It has the colours of the threads and not their names.
Uint8List writeXxxDesign(SewingDesign design) {
  const limit = 120; // the bytes from 0x7D on introduce something else
  const colorSlots = 22;
  final placed = design.placed();
  final body = _Bytes();
  var records = 0;
  void record(int dx, int dy, {bool move = false}) {
    final short = dx.abs() <= limit && dy.abs() <= limit;
    if (!short) {
      body
        ..u8(move ? 0x7E : 0x7D)
        ..u16(dx)
        ..u16(dy);
    } else {
      if (move) body.add([0x7F, 0x01]);
      body
        ..u8(dx)
        ..u8(dy);
    }
    records++;
  }

  var x = 0;
  var y = 0;
  for (final (i, thread) in placed.threads.indexed) {
    if (i > 0) {
      body.add([0x7F, 0x08, 0, 0]);
      records++;
    }
    for (final (n, p) in thread.indexed) {
      final dx = p.x.round() - x;
      final dy = p.y.round() - y;
      x += dx;
      y += dy;
      if (n == 0 || p.afterMove) {
        if (dx != 0 || dy != 0) record(dx, dy, move: true);
        record(0, 0);
      } else {
        record(dx, dy);
      }
    }
  }
  final stitches = body.takeBytes();

  final box = placed.bounds;
  final out = _Bytes()
    ..add(Uint8List(0x17))
    ..u32(records)
    ..add(Uint8List(0x0C))
    ..u32(placed.threads.length)
    ..u16(0)
    ..u16(box.width.round())
    ..u16(box.height.round())
    ..u16(x) // where it ends
    ..u16(y)
    ..add(Uint8List(0xFC - 0x35))
    ..u32(0x100 + stitches.length)
    ..add(stitches)
    ..add([0x7F, 0x7F, 0x03, 0x14, 0, 0]);
  for (var i = 0; i < math.max(colorSlots, placed.threads.length); i++) {
    out.u32be(i < placed.threads.length ? _rgb(placed, i) : 0xFFFFFF);
  }
  out.add([0, 1]);
  return out.takeBytes();
}

/// The most threads a .PES file has room for.
const int _maxPesThreads = 256;

/// Writes a Brother .PES file, version 1, with the middle of the design at 0,0.
///
/// The stitches are in it twice, as they are in any .PES: in the sewing
/// segments that Brother's software edits, and in the PEC block that machines
/// and most other programs read. Both have y downwards.
Uint8List writePesDesign(SewingDesign design) {
  if (design.threads.length > _maxPesThreads) {
    throw ArgumentError('PES has room for $_maxPesThreads threads');
  }
  final placed = design.placed();
  final box = placed.bounds;
  final left = box.left.round();
  final right = box.right.round();
  final top = -box.bottom.round(); // of a Rect: the largest y
  final bottom = -box.top.round();
  final threads = [
    for (final thread in placed.threads)
      [for (final p in thread) (p.x.round(), -p.y.round(), p.afterMove)],
  ];
  final colors = [
    for (var i = 0; i < threads.length; i++) placed.colorOf(i),
  ];

  final segments = _pesSegments(threads, colors, left, top, right, bottom);
  final pec = _pecBlock(placed, threads, colors, left, top, right, bottom);
  return (_Bytes()
        ..text('#PES0001')
        ..u32(12 + segments.length)
        ..add(segments)
        ..add(pec))
      .takeBytes();
}

typedef _PesPoint = (int x, int y, bool afterMove);

class _Bytes {
  final _out = BytesBuilder();

  void add(List<int> bytes) => _out.add(bytes);
  void text(String s) => _out.add(s.codeUnits);
  void u8(int v) => _out.addByte(v & 0xFF);
  void u16(int v) => _out.add([v & 0xFF, v >> 8 & 0xFF]);
  void u16be(int v) => _out.add([v >> 8 & 0xFF, v & 0xFF]);
  void u32(int v) {
    u16(v);
    u16(v >> 16);
  }

  void u32be(int v) {
    u16be(v >> 16);
    u16be(v);
  }

  void f32(double v) =>
      _out.add((ByteData(4)..setFloat32(0, v, Endian.little)).buffer.asUint8List());

  /// A block's name, with its length in front.
  void title(String s) {
    u16(s.length);
    text(s);
  }

  Uint8List takeBytes() => _out.takeBytes();
}

Uint8List _pesSegments(
  List<List<_PesPoint>> threads,
  List<int> colors,
  int left,
  int top,
  int right,
  int bottom,
) {
  const stitched = 0;
  const jumped = 1;
  final segments = <(int kind, int color, List<(int, int)> points)>[];
  final changes = <(int segment, int color)>[];
  var last = (0, 0);
  for (final (i, thread) in threads.indexed) {
    changes.add((segments.length, colors[i]));
    for (final (n, (x, y, afterMove)) in thread.indexed) {
      if (n == 0 || afterMove) {
        segments
          ..add((jumped, colors[i], [last, (x, y)]))
          ..add((stitched, colors[i], []));
      }
      segments.last.$3.add((x, y));
      last = (x, y);
    }
  }

  const origin = 1000;
  final out = _Bytes()
    ..u16(0) // for a 100 x 100 mm hoop, which is as good as version 1 can say
    ..u16(1)
    ..u16(1) // blocks
    ..u16(0xFFFF)
    ..u16(0)
    ..title('CEmbOne');
  for (var twice = 0; twice < 2; twice++) {
    for (final v in [left, top, right, bottom]) {
      out.u16(v + origin);
    }
  }
  for (final v in [1, 0, 0, 1, origin, origin]) {
    out.f32(v.toDouble());
  }
  out.u16(1);
  for (final v in [left, bottom, right - left, bottom - top, 0, 0, 0, 0]) {
    out.u16(v);
  }
  out
    ..u16(segments.length)
    ..u16(0xFFFF)
    ..u16(0)
    ..title('CSewSeg');
  for (final (i, (kind, color, points)) in segments.indexed) {
    if (i > 0) out.u16(0x8003);
    out
      ..u16(kind)
      ..u16(color)
      ..u16(points.length);
    for (final (x, y) in points) {
      out
        ..u16(x)
        ..u16(y);
    }
  }
  out.u16(changes.length);
  for (final (segment, color) in changes) {
    out
      ..u16(segment)
      ..u16(color);
  }
  out.u32(0);
  return out.takeBytes();
}

Uint8List _pecBlock(
  SewingDesign design,
  List<List<_PesPoint>> threads,
  List<int> colors,
  int left,
  int top,
  int right,
  int bottom,
) {
  final header = _Bytes()
    ..text('LA:${_label(design.name)}\r')
    ..text(' ' * 12)
    ..add([0xFF, 0x00, 0x06, 0x26])
    ..text(' ' * 12)
    ..u8(threads.length - 1)
    ..add(colors)
    ..text(' ' * (512 - 49 - colors.length));

  // The place of the first stitch is at the end of this, as a jump from the
  // top left corner.
  final (startX, startY, _) = threads.first.first;
  final stitches = _Bytes()
    ..add([0x31, 0xFF, 0xF0])
    ..u16(right - left)
    ..u16(bottom - top)
    ..u16(0x1E0)
    ..u16(0x1B0)
    ..u16be(0x9000 | (startX - left) & 0xFFF)
    ..u16be(0x9000 | (startY - top) & 0xFFF);

  void step(int v, {bool jump = false}) {
    if (!jump && v >= -64 && v <= 63) {
      stitches.u8(v & 0x7F);
    } else {
      stitches.u16be(0x8000 | (jump ? 0x1000 : 0) | v & 0xFFF);
    }
  }

  var x = startX;
  var y = startY;
  for (final (i, thread) in threads.indexed) {
    if (i > 0) stitches.add([0xFE, 0xB0, i.isOdd ? 2 : 1]);
    for (final (n, (px, py, afterMove)) in thread.indexed) {
      final steps = _steps(px - x, py - y, 2047).toList();
      x = px;
      y = py;
      final last = n == 0 || afterMove || steps.isEmpty
          ? (0, 0)
          : steps.removeLast();
      for (final (dx, dy) in steps) {
        step(dx, jump: true);
        step(dy, jump: true);
      }
      step(last.$1);
      step(last.$2);
    }
  }
  stitches.u8(0xFF);

  final body = stitches.takeBytes();
  final length = body.length + 5;
  final out = _Bytes()
    ..add(header.takeBytes())
    ..add([0, 0, length & 0xFF, length >> 8 & 0xFF, length >> 16 & 0xFF])
    ..add(body);

  // A picture of the whole design, then one of each thread.
  final middle = ((left + right) / 2, (top + bottom) / 2);
  final scale = math.min(
    40 / math.max(1, right - left),
    30 / math.max(1, bottom - top),
  );
  out.add(_thumbnail(threads, middle, scale));
  for (final thread in threads) {
    out.add(_thumbnail([thread], middle, scale));
  }
  return out.takeBytes();
}

/// 48 by 38 dots in a frame, the lowest bit of each byte leftmost.
Uint8List _thumbnail(
  List<List<_PesPoint>> threads,
  (double, double) middle,
  double scale,
) {
  const width = 48;
  const height = 38;
  final out = Uint8List(width ~/ 8 * height);
  void dot(int x, int y) => out[y * (width ~/ 8) + x ~/ 8] |= 1 << x % 8;

  for (var x = 3; x < width - 3; x++) {
    dot(x, 1);
    dot(x, height - 2);
  }
  for (var y = 3; y < height - 3; y++) {
    dot(1, y);
    dot(width - 2, y);
  }
  for (final x in [2, width - 3]) {
    dot(x, 2);
    dot(x, height - 3);
  }

  for (final thread in threads) {
    (double, double)? last;
    for (final (px, py, afterMove) in thread) {
      final x = (px - middle.$1) * scale + (width - 1) / 2;
      final y = (py - middle.$2) * scale + (height - 1) / 2;
      final (fromX, fromY) = afterMove || last == null ? (x, y) : last;
      final n = math.max(1, math.max((x - fromX).abs(), (y - fromY).abs()).ceil());
      for (var i = 0; i <= n; i++) {
        dot(
          (fromX + (x - fromX) * i / n).round(),
          (fromY + (y - fromY) * i / n).round(),
        );
      }
      last = (x, y);
    }
  }
  return out;
}
