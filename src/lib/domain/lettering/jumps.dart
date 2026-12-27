import 'dart:math' as math;

import 'document.dart' show TextFlow;
import 'geometry.dart';

/// Which side of the text the thread from one letter to the next goes by, to
/// be easy to cut there: [above] or [below] lines across, and to the [left] or
/// the [right] of columns.
enum JumpSide {
  above,
  below,
  left,
  right;

  /// The side it is by in text that goes as [flow] says. One chosen for text
  /// that went the other way is as near the line before, or the next, as it was.
  JumpSide by(TextFlow flow) => switch ((this, flow)) {
    (above, TextFlow.columnsFromRight) => right,
    (below, TextFlow.columnsFromRight) => left,
    (above, TextFlow.columnsFromLeft) => left,
    (below, TextFlow.columnsFromLeft) => right,
    (right, TextFlow.across) => above,
    (left, TextFlow.across) => below,
    _ => this,
  };

  /// Whether that is the side of the line before, and not of the next.
  bool isBefore(TextFlow flow) =>
      by(flow) ==
      switch (flow) {
        TextFlow.across => above,
        TextFlow.columnsFromRight => right,
        TextFlow.columnsFromLeft => left,
      };
}

/// Which line of the text a shape is in, and whether it is an underline.
typedef Place = ({int line, bool underline});

/// How far from the text the thread goes, where there is room, in 0.1 mm.
const _away = 50.0;

/// The least it is from the letters, if that puts it on another line.
const _least = 10.0;

/// How far past the end of a line it goes round to the next.
const _round = 20.0;

/// [p] as it would be if the lines went across, and back again.
P _across(P p, TextFlow flow) => switch (flow) {
  TextFlow.across => p,
  TextFlow.columnsFromRight => P(p.y, -p.x),
  TextFlow.columnsFromLeft => P(p.y, p.x),
};

P _back(P p, TextFlow flow) => switch (flow) {
  TextFlow.across => p,
  TextFlow.columnsFromRight => P(-p.y, p.x),
  TextFlow.columnsFromLeft => P(p.y, p.x),
};

/// The way to [side].
P jumpDirection(JumpSide side, TextFlow flow) =>
    _back(P(0, side.isBefore(flow) ? -1 : 1), flow);

class _Box {
  _Box(Iterable<P> points) {
    for (final p in points) {
      left = math.min(left, p.x);
      right = math.max(right, p.x);
      top = math.min(top, p.y);
      bottom = math.max(bottom, p.y);
    }
  }

  double left = double.infinity, right = -double.infinity;
  double top = double.infinity, bottom = -double.infinity;

  double get middle => (left + right) / 2;
  double get level => (top + bottom) / 2;
  Iterable<P> get corners => [P(left, top), P(right, bottom)];
}

/// [shapes] in the order to sew them with the jumps on [side] of the text, and
/// for each the points to go by on the way to it, with a stitch at each.
///
/// Whatever is sewn after a jump would cover the thread, and make it hard to
/// cut. So each point is short of the letter it leads to, and between lines the
/// thread goes round the end of one, never through letters still to come. An
/// underline on that side is sewn before the letters, as the thread leaves them
/// across it.
List<({Shape shape, List<P> way})> jumpWays(
  List<Shape> shapes,
  List<Place> places,
  JumpSide side, {
  TextFlow flow = TextFlow.across,
}) {
  final above = side.isBefore(flow);
  final lines = <int, List<_Sewn>>{};
  for (final (i, shape) in shapes.indexed) {
    final points = shape.expand((c) => c).map((p) => _across(p, flow));
    if (points.isEmpty) continue;
    (lines[places[i].line] ??= []).add((
      shape: shape,
      box: _Box(points),
      underline: places[i].underline,
    ));
  }
  final numbers = lines.keys.toList()..sort();
  final boxes = [
    for (final n in numbers) _Box(lines[n]!.expand((s) => s.box.corners)),
  ];

  /// How high the thread goes by line [i]: halfway to the line on that side if
  /// it is near.
  double levelOf(int i) {
    final next = above ? i - 1 : i + 1;
    var away = _away;
    if (next >= 0 && next < boxes.length) {
      final gap = above
          ? boxes[i].top - boxes[next].bottom
          : boxes[next].top - boxes[i].bottom;
      away = (gap / 2).clamp(_least, _away);
    }
    return above ? boxes[i].top - away : boxes[i].bottom + away;
  }

  /// Between two, but clear of the one still to be sewn.
  double between(_Box from, _Box to) => to.middle >= from.middle
      ? math.min((from.right + to.left) / 2, to.left - 2)
      : math.max((from.left + to.right) / 2, to.right + 2);

  final out = <({Shape shape, List<P> way})>[];
  _Box? last;
  for (var i = 0; i < numbers.length; i++) {
    final line = lines[numbers[i]]!;
    final level = levelOf(i);
    final letters = line.where((s) => !s.underline);
    final text = _Box(letters.expand((s) => s.box.corners));
    bool crossed(_Sewn s) => (s.box.level < text.level) == above;
    final underlines = line.where((s) => s.underline);
    for (final (k, sewn) in [
      ...underlines.where(crossed),
      ...letters,
      ...underlines.where((s) => !crossed(s)),
    ].indexed) {
      final from = last, to = sewn.box;
      final List<P> way;
      if (from == null) {
        way = const [];
      } else if (k > 0) {
        way = [P(between(from, to), level)];
      } else if (above) {
        // Past the right end of the line that is done, then back over this.
        final before = levelOf(i - 1), end = boxes[i - 1].right + _round;
        way = [P(end, before), P(end, level), P(to.left - 2, level)];
      } else {
        // Back under the line that is done, then past the left end of this.
        final before = levelOf(i - 1), end = boxes[i].left - _round;
        way = [P(from.right + 2, before), P(end, before), P(end, level)];
      }
      out.add((shape: sewn.shape, way: [for (final p in way) _back(p, flow)]));
      last = to;
    }
  }
  return out;
}

typedef _Sewn = ({Shape shape, _Box box, bool underline});
