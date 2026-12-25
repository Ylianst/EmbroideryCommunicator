import 'dart:math' as math;

import '../../domain/sewing/sewing_design.dart';
import 'xystitch_block.dart';

/// What `stitches` is packed with, for x or for y. The machine keeps the same,
/// so the two have to do the same sums.
///
/// Sewing goes to and fro, so a step is nearly always much like the one two
/// before it. Only the difference is sent, in about as many bits as differences
/// have lately been taking.
class _Axis {
  const _Axis([this._last = 0, this._before = 0, this._mean = 64]);

  static const _mostOnes = 12;
  static const _mostMean = 255;

  /// The last step, and the one before that.
  final int _last;
  final int _before;

  /// Eight times what a difference has lately been, more or less.
  final int _mean;

  /// [step] as so many bits, and what the next one is packed with.
  ({int bits, int length, _Axis next}) put(int step) {
    final difference = step - _before;
    // Folded, so that it is never negative: 0, -1, 1, -2 become 0, 1, 2, 3.
    final v = difference >= 0 ? 2 * difference : -2 * difference - 1;
    final next = _Axis(
      step,
      _last,
      _mean + math.min<int>(v, _mostMean) - _mean ~/ 8,
    );
    final k = (_mean >> 4).bitLength;
    final ones = v >> k;
    return ones < _mostOnes
        // That many ones, a nought, and the low bits as they are.
        ? (
            bits: ((1 << ones) - 1) << (k + 1) | v & (1 << k) - 1,
            length: ones + 1 + k,
            next: next,
          )
        : (
            bits: ((1 << _mostOnes) - 1) << 16 | v,
            length: _mostOnes + 16,
            next: next,
          );
  }
}

/// The commands that sew [stitches] on a machine that takes them packed: V5.08
/// and later. That is about a byte for each, where `movexy` and `stitch` are
/// six.
///
/// The needle is at [from], in 0.1 mm, and the last block sent was not one of
/// these.
Iterable<({List<List<int>> commands, int stitches})> packedBlocks(
  List<NeedlePoint> stitches, {
  required (int, int) from,
}) sync* {
  const room = 8 * (Xystitch.maxBlock - 6);
  const mostStitches = 255;
  var axisX = const _Axis();
  var axisY = const _Axis();
  var (atX, atY) = from;
  var data = <int>[];
  var used = 0; // bits
  var count = 0;

  void add(int bits, int length) {
    for (var i = length - 1; i >= 0; i--) {
      if (used & 7 == 0) data.add(0);
      data.last |= (bits >> i & 1) << (7 - (used & 7));
      used++;
    }
  }

  for (final p in stitches) {
    final toX = p.x.round();
    final toY = p.y.round();
    final x = axisX.put(toX - atX);
    final y = axisY.put(toY - atY);
    if (count == mostStitches || used + x.length + y.length > room) {
      yield (
        commands: [
          [Xystitch.stitches, count, ...data],
        ],
        stitches: count,
      );
      data = [];
      used = count = 0;
    }
    add(x.bits, x.length);
    add(y.bits, y.length);
    count++;
    axisX = x.next;
    axisY = y.next;
    atX = toX;
    atY = toY;
  }
  if (count > 0) {
    yield (
      commands: [
        [Xystitch.stitches, count, ...data],
      ],
      stitches: count,
    );
  }
}
