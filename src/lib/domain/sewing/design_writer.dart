import 'dart:math' as math;
import 'dart:typed_data';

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
  final label = String.fromCharCodes([
    for (final c in design.name.codeUnits) c >= 0x20 && c < 0x7F ? c : 0x5F,
  ]).padRight(16).substring(0, 16);
  final header = _Bytes()
    ..text('LA:$label\r')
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
