import 'dart:math' as math;

import 'sewing_design.dart';

/// Resizes a design without changing how close its stitches are.
///
/// Scaling every needle position moves the stitches of a larger design apart
/// and those of a smaller one together. Here each part of the design is taken
/// for what it is and sewn again at its new size:
///
///  * **Satin and fill** are rows that go to and fro between two edges, a row
///    of satin being one stitch. Both edges are scaled, and rows are put in or
///    left out so that they are as far apart as they were. In a row of several
///    stitches these keep their length, and the way they are staggered from
///    one row to the next.
///  * **Anything else** is a line. Its corners stay where they are and the
///    stitches between them keep their length.
///
/// Nothing is measured over a whole part: what is at one place along it in the
/// original decides what is there in the copy. So a part that gets closer
/// towards one end still does.
///
/// [scale] is 1 for the size the design has. The positions returned are not
/// rounded.
SewingDesign resizeKeepingDensity(SewingDesign design, double scale) {
  if (scale == 1) return design;
  return SewingDesign(
    design.name,
    [for (final thread in design.threads) _resizeThread(thread, scale)],
    colors: design.colors,
    threadNames: design.threadNames,
    shownColors: design.shownColors,
  );
}

/// Distances are in 0.1 mm.
class _P {
  final double x;
  final double y;
  const _P(this.x, this.y);

  _P operator +(_P o) => _P(x + o.x, y + o.y);
  _P operator -(_P o) => _P(x - o.x, y - o.y);
  _P operator *(double f) => _P(x * f, y * f);
  double dot(_P o) => x * o.x + y * o.y;
  double get length => math.sqrt(x * x + y * y);

  /// A quarter turn to the left.
  _P get normal => _P(-y, x);

  _P get unit {
    final l = length;
    return l == 0 ? const _P(0, 0) : _P(x / l, y / l);
  }
}

_P _between(_P a, _P b, double t) => a + (b - a) * t;

List<NeedlePoint> _resizeThread(List<NeedlePoint> thread, double scale) {
  final out = <NeedlePoint>[];
  var start = 0;
  for (var i = 1; i <= thread.length; i++) {
    if (i < thread.length && !thread[i].afterMove) continue;
    // Sewn without a move from start up to here.
    final run = <_P>[];
    for (final p in thread.getRange(start, i)) {
      if (run.isEmpty || p.x != run.last.x || p.y != run.last.y) {
        run.add(_P(p.x, p.y));
      }
    }
    final resized = _Run(run, scale).resize();
    for (final (n, p) in resized.indexed) {
      out.add(
        NeedlePoint(p.x, p.y, afterMove: n == 0 && thread[start].afterMove),
      );
    }
    start = i;
  }
  return out;
}

/// Stitches with no move among them, and no two positions in a row the same.
class _Run {
  _Run(this.points, this.scale);

  final List<_P> points;
  final double scale;

  /// The stitches turn back where they change direction by more than this.
  /// There is next to nothing in real designs between 50 and 120 degrees.
  static final _back = math.cos(110 * math.pi / 180);

  /// A line has a corner where it turns by more than this, or by more than
  /// [_bend] and at least twice as much as on either side. Otherwise it is a
  /// curve.
  static const _corner = 55 * math.pi / 180;
  static const _bend = 20 * math.pi / 180;

  /// Fewer rows than this are not satin or a fill but, say, the stitches that
  /// fasten the thread.
  static const _fewestRows = 4;

  late final _out = <_P>[points.first * scale];

  List<_P> resize() {
    if (points.length < 2) return _out;
    final nodes = _turns();
    final rows = [
      for (var i = 0; i + 1 < nodes.length; i++)
        _Row(points.sublist(nodes[i], nodes[i + 1] + 1)),
    ];
    var lineFrom = 0; // the first row not sewn yet
    var i = 0;
    while (i < rows.length) {
      final end = _bandEnd(rows, i);
      if (end - i < _fewestRows) {
        i++;
        continue;
      }
      _line(nodes[lineFrom], nodes[i]);
      _Band(rows.sublist(i, end), scale).sew(_out);
      i = lineFrom = end;
    }
    _line(nodes[lineFrom], nodes.last);
    return _out;
  }

  /// Where the stitches turn back, and both ends.
  List<int> _turns() {
    final last = points.length - 1;
    final step = [
      for (var i = 0; i < last; i++) (points[i + 1] - points[i]).unit,
    ];
    final turn = [
      for (var i = 0; i <= last; i++)
        i > 0 && i < last && step[i - 1].dot(step[i]) < _back,
    ];
    // Round a short stitch along the edge, which is a turn in two halves.
    for (var i = 1; i + 1 < last; i++) {
      if (turn[i] || turn[i + 1] || step[i - 1].dot(step[i + 1]) > -0.5) {
        continue;
      }
      double size(int n) => (points[n + 1] - points[n]).length;
      if (size(i) > 0.6 * math.max(size(i - 1), size(i + 1))) continue;
      final first = step[i - 1].dot(step[i]) < step[i].dot(step[i + 1]);
      turn[first ? i : i + 1] = true;
    }
    return [
      for (var i = 0; i <= last; i++)
        if (i == 0 || i == last || turn[i]) i,
    ];
  }

  /// The end of the longest stretch of [rows] from [from] that go to and fro
  /// side by side.
  int _bandEnd(List<_Row> rows, int from) {
    if (!rows[from].straight) return from;
    var end = from + 1;
    double? before; // how far the row before went on from its last but one
    var heading = 0; // to which side the rows follow each other
    var still = 0; // rows since it last went on
    while (end < rows.length && rows[end - 1].goesBackAs(rows[end])) {
      // The side does not change over with the direction of the row.
      final facing = (end - from).isOdd ? 1.0 : -1.0;
      final along = (rows[end - 1].chord.unit - rows[end].chord.unit).unit;
      final step =
          (rows[end].to - rows[end - 1].from).dot(along.normal) * facing;
      // A zigzag may be wide open, as the one below satin is.
      final open = rows[end].single && rows[end - 1].single ? 0.9 : 0.5;
      final most = math.min(40, open * rows[end].longer(rows[end - 1]));
      if (step.abs() > most) break;
      // Two together, since on the inside of a bend one edge may go back.
      final both = step + (before ?? step);
      if (both.abs() >= 2) {
        final side = both.sign.toInt();
        // It has turned round, and goes over what has been sewn.
        if (heading != 0 && side != heading) break;
        heading = side;
      }
      // Sewn to and fro on the spot it is a line, however often.
      still = both.abs() < 1 ? still + 1 : 0;
      if (still == _fewestRows) return end - still;
      before = step;
      end++;
    }
    if (heading == 0) return from;
    return end - from >= _manyRows || _regular(rows, from, end) ? end : from;
  }

  /// Up to here a few lines that happen to lie side by side could be taken for
  /// satin or a fill.
  static const _manyRows = 8;

  /// Whether the rows from [from] to [end] are about as long as each other,
  /// each is clear of the last but one, and they get somewhere. A line sewn
  /// three times over round a bend does not.
  bool _regular(List<_Row> rows, int from, int end) {
    final across = (rows[from].chord.unit - rows[from + 1].chord.unit).unit
        .normal;
    var travelled = 0.0;
    var longest = 0.0;
    for (var i = from + 1; i < end; i++) {
      final a = rows[i - 1], b = rows[i];
      if (a.single != b.single || a.shorter(b) < 0.4 * a.longer(b)) {
        return false;
      }
      final edge = b.to - a.from;
      if (edge.length > 0.5 * a.longer(b)) return false;
      final step = edge.dot(across);
      if (step.abs() < 1 || step * travelled < 0) return false;
      travelled += step;
      longest = math.max(longest, a.longer(b));
    }
    return travelled.abs() > 0.3 * longest;
  }

  /// Sews the line from point [from] to point [to].
  void _line(int from, int to) {
    double turn(int i) {
      if (i <= from || i >= to) return 0;
      final a = points[i] - points[i - 1];
      final b = points[i + 1] - points[i];
      return math.atan2(a.normal.dot(b), a.dot(b)).abs();
    }

    var start = from;
    for (var i = from + 1; i <= to; i++) {
      final here = turn(i);
      final beside = math.max(turn(i - 1), turn(i + 1));
      final corner = here > _corner || (here > _bend && here >= 2 * beside);
      if (i < to && !corner) continue;
      _curve(points.sublist(start, i + 1));
      start = i;
    }
  }

  /// How far a line may be from its curve before it gets more stitches.
  static const _cut = 1.2;

  /// Sews a line without corners in stitches as long as they were.
  void _curve(List<_P> line) {
    final stitches = line.length - 1;
    var count = math.max(1, (stitches * scale).round());
    // A small loop needs what it has.
    while (count < stitches && !_followed(line, count)) {
      count++;
    }
    for (var i = 1; i < count; i++) {
      _out.add(_onCurve(line, i * stitches / count) * scale);
    }
    _out.add(line.last * scale);
  }

  bool _followed(List<_P> line, int count) {
    final stitches = line.length - 1;
    var at = 0;
    var a = line.first;
    for (var i = 1; i <= count; i++) {
      final end = i * stitches / count;
      final b = _onCurve(line, end);
      final across = (b - a).unit.normal;
      for (; at < end; at++) {
        if ((line[at] - a).dot(across).abs() * scale > _cut) return false;
      }
      a = b;
    }
    return true;
  }

  /// The position [at] stitches along [line], on a smooth curve through it.
  static _P _onCurve(List<_P> line, double at) {
    final i = math.min(at.floor(), line.length - 2);
    final t = at - i;
    final a = line[i];
    final b = line[i + 1];
    // Neither way may the curve leave a point faster than the shorter stitch
    // there, or it would swing out.
    _P slope(int n) {
      if (n == 0 || n == line.length - 1) {
        // As if it went on bending the way it does.
        final other = n == i ? i + 1 : i;
        if (other == 0 || other == line.length - 1) return b - a;
        return (b - a) * 1.5 - slope(other) * 0.5;
      }
      final before = line[n] - line[n - 1];
      final after = line[n + 1] - line[n];
      return (before.unit + after.unit).unit *
          math.min(before.length, after.length);
    }

    final t2 = t * t;
    final t3 = t2 * t;
    return a * (2 * t3 - 3 * t2 + 1) +
        slope(i) * (t3 - 2 * t2 + t) +
        b * (3 * t2 - 2 * t3) +
        slope(i + 1) * (t3 - t2);
  }
}

/// The stitches from one turn to the next.
class _Row {
  _Row(this.points);

  final List<_P> points;

  _P get from => points.first;
  _P get to => points.last;
  late final _P chord = to - from;
  late final double length = chord.length;
  bool get single => points.length == 2;

  /// [chord] without the first and last stitch, if there is something left.
  _P get inner => points.length < 4
      ? chord
      : points[points.length - 2] - points[1];

  /// Whether it goes straight across, as a row of satin or of a fill does. The
  /// first and the last stitch may lead over from the row before or to the
  /// next.
  late final bool straight = () {
    if (length == 0) return false;
    if (single) return true;
    final across = chord.unit.normal;
    for (var i = 1; i < points.length; i++) {
      final stitch = points[i] - points[i - 1];
      final atEnd = i == 1 || i == points.length - 1;
      if (stitch.unit.dot(chord.unit) < (atEnd ? -0.2 : 0.9)) return false;
      if ((points[i] - from).dot(across).abs() > math.max(10, 0.08 * length)) {
        return false;
      }
    }
    return true;
  }();

  /// Whether [next], which starts where this ends, goes back beside it.
  bool goesBackAs(_Row next) {
    if (!next.straight || chord.unit.dot(next.chord.unit) > -0.6) return false;
    // The rows of a fill change length where its shape does.
    if (!single && !next.single) return true;
    return shorter(next) >= 0.4 * longer(next);
  }

  double shorter(_Row o) => math.min(length, o.length);
  double longer(_Row o) => math.max(length, o.length);
}

/// Rows that go to and fro side by side: satin or a fill.
class _Band {
  _Band(this.rows, this.scale)
    : turns = [rows.first.from, for (final row in rows) row.to];

  final List<_Row> rows;
  final double scale;

  /// Where the rows meet, on one edge and the other by turns.
  final List<_P> turns;

  /// Along the rows, from the edge the first starts at.
  late final _P _along = () {
    // As much from those that go forth as from those that go back, which may
    // lean the other way.
    var forth = const _P(0, 0);
    var back = const _P(0, 0);
    for (final (i, row) in rows.indexed) {
      if (i.isEven) {
        forth = forth + row.inner;
      } else {
        back = back - row.inner;
      }
    }
    return (forth.unit + back.unit).unit;
  }();

  /// Whether all the rows lie the same way, so that where their stitches are
  /// can be told by one ruler for them all.
  late final bool _parallel = rows.indexed.every(
    (r) => r.$2.chord.unit.dot(_along).abs() > 0.97,
  );

  /// The longest stitch that goes all the way across. None shorter is split.
  late final double _longestSingle = rows
      .where((r) => r.single)
      .fold(0.0, (most, r) => math.max(most, r.length));

  /// How long the stitches in the rows are, apart from the first and last of
  /// each, which are what was left over. Null if there is only ever one.
  late final double? _stitch = () {
    // The odd stitch that leads into satin does not make it a fill.
    final split = rows.where((r) => !r.single);
    if (split.length * 4 < rows.length &&
        split.every((r) => r.length <= _longestSingle)) {
      return null;
    }
    final whole = <double>[];
    var longest = 0.0;
    for (final row in split) {
      for (var i = 1; i < row.points.length; i++) {
        final length = (row.points[i] - row.points[i - 1]).length;
        longest = math.max(longest, length);
        if (i > 1 && i < row.points.length - 1) whole.add(length);
      }
    }
    if (longest == 0) return null;
    if (whole.length < 4) return longest;
    whole.sort();
    return whole[whole.length ~/ 2];
  }();

  /// No stitch at the end of a row is shorter than this, unless the row is.
  static const _least = 5.0;

  void sew(List<_P> out) {
    final before = rows.length;
    final lines = _lines;
    // Satin fills the room from the first turn to the last, a fill that from
    // the first row to the last.
    final gaps = lines == null ? before : before - 1;
    final more = before - gaps;
    // It has to finish on the edge it did, so an odd number stays odd.
    final odd = before % 2;
    final count = math.max(
      2 - odd,
      2 * ((gaps * scale + more - odd) / 2).round() + odd,
    );
    // How far apart the new rows are, counted in old ones, and the first.
    final step = count == more ? 0.0 : gaps / (count - more);
    final first = lines == null
        ? step / 2 - 0.5
        : count == more
        ? gaps / 2
        : 0.0;

    _P turn(int i) {
      if (i == 0) return turns.first * scale;
      if (i == count) return turns.last * scale;
      final at = first + (i - 0.5) * step;
      final edge = _edge(i, at + 0.5) * scale;
      if (lines == null) return edge;
      // It is where it was between two rows, however far these are scaled.
      final old = _nearest(at + 0.5, i.isOdd).clamp(1, before - 1);
      final across = _along.normal;
      final off = turns[old].dot(across) - (lines[old - 1] + lines[old]) / 2;
      return edge + across * (_line(at) * scale + off - edge.dot(across));
    }

    var from = turn(0);
    for (var i = 0; i < count; i++) {
      final to = turn(i + 1);
      _inside(out, i, first + i * step, from, to);
      out.add(to);
      from = to;
    }
  }

  /// Where a row that lies [at] among the old ones is, as [_lines] has it.
  double _line(double at) {
    final lines = _lines!;
    final i = at.floor().clamp(0, rows.length - 2);
    return lines[i] + (lines[i + 1] - lines[i]) * (at - i);
  }

  /// Where the edge that turn [i] of the new rows is on lies [at] rows along,
  /// counted in the old ones.
  _P _edge(int i, double at) {
    final side = i % 2;
    final last = turns.length - 1 - (turns.length - 1 - side) % 2;
    if (last == side) return turns[side];
    var a = side + 2 * ((at - side) / 2).floor();
    a = a.clamp(side, last - 2);
    var t = (at - a) / 2;
    // Past the first or last turn on this edge. It goes on as it was going,
    // unless that is a step in the shape.
    if ((t < 0 || t > 1) && (turns[a + 2] - turns[a]).length > 6) {
      t = t.clamp(0, 1);
    }
    return _between(turns[a], turns[a + 2], t);
  }

  /// The old row like new row [i], which goes the same way: one after the
  /// other, and back from the last, so that those side by side still are.
  _Row _like(int i) {
    final round = 2 * (rows.length - 1);
    final n = i % round;
    return rows[n < rows.length ? n : round - n];
  }

  /// Puts the stitches into new row [i], from [a] to [b], which lies at [at]
  /// among the old ones.
  void _inside(List<_P> out, int i, double at, _P a, _P b) {
    final stitch = _stitch;
    final length = (b - a).length;
    if (stitch == null || length <= _longestSingle || length < 2 * _least) {
      return;
    }
    final forth = i.isEven;
    final pattern = _like(i);
    if (pattern.single && length < 1.3 * stitch) return;

    // How far along the row a position is, from the edge where the first one
    // starts. Along one ruler for them all if that can be.
    final ahead = _parallel ? _along : (b - a).unit * (forth ? 1 : -1);
    final zero = _parallel ? const _P(0, 0) : (forth ? a : b);
    final oldAhead = _parallel ? _along : pattern.chord.unit * (forth ? 1 : -1);
    final oldZero = _parallel
        ? const _P(0, 0)
        : (forth ? pattern.from : pattern.to);
    final offset = pattern.single
        ? stitch / 2
        : _offset([
            for (final p in pattern.points.skip(1).take(
              pattern.points.length - 2,
            ))
              (p - oldZero).dot(oldAhead),
          ], stitch);

    final start = (a - zero).dot(ahead);
    final end = (b - zero).dot(ahead);
    final low = math.min(start, end) + _least;
    final high = math.max(start, end) - _least;
    final marks = <double>[];
    for (
      var mark = offset + stitch * ((low - offset) / stitch).ceil();
      mark <= high;
      mark += stitch
    ) {
      marks.add(mark);
    }
    for (final mark in start < end ? marks : marks.reversed) {
      final t = (mark - start) / (end - start);
      out.add(_on(at, i.isOdd, a, b, t));
    }
  }

  /// The old row nearest to [at] that goes back, if [odd], or forth.
  int _nearest(double at, bool odd) {
    final side = odd ? 1 : 0;
    final last = rows.length - 1 - (rows.length - 1 - side) % 2;
    return (side + 2 * ((at - side) / 2).round()).clamp(side, last);
  }

  /// Where the stitches [at] are in step, from nought up to [stitch].
  static double _offset(List<double> at, double stitch) {
    var c = 0.0, s = 0.0;
    for (final x in at) {
      final angle = 2 * math.pi * x / stitch;
      c += math.cos(angle);
      s += math.sin(angle);
    }
    return math.atan2(s, c) / (2 * math.pi) * stitch;
  }

  /// For each row, how far to the side of the zero of [_along] it lies, where
  /// the rows are parallel lines and the first or last stitch of each makes
  /// the step over to the next. Null where they lean from turn to turn, or
  /// are not parallel.
  late final List<double>? _lines = () {
    if (!_parallel) return null;
    final across = _along.normal;
    final lines = <double>[];
    var offLine = 0.0, offChord = 0.0;
    for (final row in rows) {
      if (row.single) {
        lines.add(_between(row.from, row.to, 0.5).dot(across));
        continue;
      }
      final inner = row.points.sublist(1, row.points.length - 1);
      final line = inner.fold(0.0, (s, p) => s + p.dot(across)) / inner.length;
      final chordAcross = row.chord.unit.normal;
      for (final p in inner) {
        offLine += (p.dot(across) - line).abs();
        offChord += (p - row.from).dot(chordAcross).abs();
      }
      lines.add(line);
    }
    return offLine < offChord ? lines : null;
  }();

  /// The position [t] of the way along a new row from [a] to [b], which lies
  /// [at] among the old ones.
  _P _on(double at, bool odd, _P a, _P b, double t) {
    final straight = _between(a, b, t);
    if (_lines != null) {
      // Between two rows, so that the new ones are as even as the old.
      final across = _along.normal;
      return straight + across * (_line(at) * scale - straight.dot(across));
    }
    // If the rows are bowed the bow is scaled.
    final old = rows[_nearest(at, odd)];
    return old.single
        ? straight
        : straight + (b - a).unit.normal * (_bow(old, t) * scale);
  }

  /// How far [row] is from its chord, [t] of the way along.
  static double _bow(_Row row, double t) {
    final ahead = row.chord.unit;
    final x = t * row.length;
    for (var i = 1; i < row.points.length; i++) {
      final b = row.points[i] - row.from;
      if (b.dot(ahead) < x && i < row.points.length - 1) continue;
      final a = row.points[i - 1] - row.from;
      final span = b.dot(ahead) - a.dot(ahead);
      final part = span <= 0 ? 1.0 : ((x - a.dot(ahead)) / span).clamp(0.0, 1.0);
      return _between(a, b, part).dot(ahead.normal);
    }
    return 0;
  }
}
