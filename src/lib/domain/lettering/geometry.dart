import 'dart:math' as math;

/// A point or a direction. Stitch planning is in 0.1 mm, y downwards.
class P {
  const P(this.x, this.y);

  final double x;
  final double y;

  P operator +(P o) => P(x + o.x, y + o.y);
  P operator -(P o) => P(x - o.x, y - o.y);
  P operator *(double k) => P(x * k, y * k);
  P operator -() => P(-x, -y);

  double get length => math.sqrt(x * x + y * y);
  double dot(P o) => x * o.x + y * o.y;
  double distanceTo(P o) => (this - o).length;

  P get unit {
    final l = length;
    return l == 0 ? const P(1, 0) : P(x / l, y / l);
  }

  /// A quarter turn.
  P get normal => P(-y, x);

  P lerp(P o, double t) => P(x + (o.x - x) * t, y + (o.y - y) * t);

  @override
  String toString() => '(${x.toStringAsFixed(1)}, ${y.toStringAsFixed(1)})';
}

/// A closed outline, its curves cut into short lines.
typedef Contour = List<P>;

/// One thing to sew: a letter, or an underline, as its outlines.
typedef Shape = List<Contour>;

/// The outline the macOS side sends (see MainFlutterWindow.swift), moved by
/// [transform] and cut into lines of about [step].
List<Contour> flattenOutline(
  List<double> ops,
  P Function(double x, double y) transform, {
  double step = 4,
}) {
  final contours = <Contour>[];
  var current = <P>[];
  void finish() {
    // Some fonts give a point twice, above all where an outline closes.
    final c = <P>[];
    for (final p in current) {
      if (c.isEmpty || c.last.distanceTo(p) >= 0.01) c.add(p);
    }
    while (c.length > 1 && c.first.distanceTo(c.last) < 0.01) {
      c.removeLast();
    }
    if (c.length > 2) contours.add(c);
    current = <P>[];
  }

  void curve(List<P> points) {
    var reach = 0.0;
    for (var i = 1; i < points.length; i++) {
      reach += points[i].distanceTo(points[i - 1]);
    }
    final n = (reach / step).ceil().clamp(2, 64);
    for (var i = 1; i <= n; i++) {
      final t = i / n;
      var q = points;
      while (q.length > 1) {
        q = [for (var j = 1; j < q.length; j++) q[j - 1].lerp(q[j], t)];
      }
      current.add(q.first);
    }
  }

  var i = 0;
  P at(int k) => transform(ops[k], ops[k + 1]);
  while (i < ops.length) {
    switch (ops[i].toInt()) {
      case 0:
        finish();
        current.add(at(i + 1));
        i += 3;
      case 1:
        current.add(at(i + 1));
        i += 3;
      case 2:
        if (current.isNotEmpty) curve([current.last, at(i + 1), at(i + 3)]);
        i += 5;
      case 3:
        if (current.isNotEmpty) {
          curve([current.last, at(i + 1), at(i + 3), at(i + 5)]);
        }
        i += 7;
      default:
        finish();
        i += 1;
    }
  }
  finish();
  return contours;
}

/// [contours] as the one outline round all they cover together, by the
/// non-zero rule. Many fonts, those with a choice of weights above all, draw a
/// letter as strokes that lie over each other, and the edges of one inside
/// another are no edges of the letter.
List<Contour> united(List<Contour> contours) {
  // As close as this is the same place.
  const near = 0.005;
  final edges = <(P, P)>[
    for (final c in contours)
      for (var i = 0; i < c.length; i++)
        if (c[i].distanceTo(c[(i + 1) % c.length]) > 1e-9)
          (c[i], c[(i + 1) % c.length]),
  ];

  // Where each has to be cut: wherever another meets it.
  final cuts = [for (final _ in edges) <double>[]];
  void touch(int i, P p) {
    final (a, b) = edges[i];
    final d = b - a;
    final t = (p - a).dot(d) / d.dot(d);
    if (t > 0 && t < 1 && a.lerp(b, t).distanceTo(p) < near) cuts[i].add(t);
  }

  for (var i = 0; i < edges.length; i++) {
    final (a, b) = edges[i];
    final d = b - a;
    for (var j = i + 1; j < edges.length; j++) {
      final (c, e) = edges[j];
      if (math.max(a.x, b.x) + near < math.min(c.x, e.x) ||
          math.max(c.x, e.x) + near < math.min(a.x, b.x) ||
          math.max(a.y, b.y) + near < math.min(c.y, e.y) ||
          math.max(c.y, e.y) + near < math.min(a.y, b.y)) {
        continue;
      }
      touch(i, c);
      touch(i, e);
      touch(j, a);
      touch(j, b);
      final f = e - c;
      final cross = d.x * f.y - d.y * f.x;
      if (cross.abs() < 1e-9 * d.length * f.length) continue;
      final w = c - a;
      final t = (w.x * f.y - w.y * f.x) / cross;
      final u = (w.x * d.y - w.y * d.x) / cross;
      if (t > 0 && t < 1 && u > 0 && u < 1) {
        cuts[i].add(t);
        cuts[j].add(u);
      }
    }
  }

  final places = <P>[];
  final grid = <(int, int), List<int>>{};
  int placeOf(P p) {
    final x = (p.x / near).floor(), y = (p.y / near).floor();
    for (var i = x - 1; i <= x + 1; i++) {
      for (var j = y - 1; j <= y + 1; j++) {
        for (final k in grid[(i, j)] ?? const <int>[]) {
          if (places[k].distanceTo(p) < near) return k;
        }
      }
    }
    places.add(p);
    (grid[(x, y)] ??= []).add(places.length - 1);
    return places.length - 1;
  }

  bool covered(P p) {
    var winding = 0;
    for (final (a, b) in edges) {
      if ((a.y <= p.y) == (b.y <= p.y)) continue;
      if (a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y) > p.x) {
        winding += b.y > a.y ? 1 : -1;
      }
    }
    return winding != 0;
  }

  // The pieces with the letter on one side only, that side to their left.
  final kept = <(int, int)>{};
  var all = true;
  for (var i = 0; i < edges.length; i++) {
    final (a, b) = edges[i];
    final stops = [0.0, ...cuts[i]..sort(), 1.0];
    final beside = (b - a).unit.normal * (2 * near);
    for (var k = 1; k < stops.length; k++) {
      final from = placeOf(a.lerp(b, stops[k - 1]));
      final to = placeOf(a.lerp(b, stops[k]));
      if (from == to) continue;
      final middle = places[from].lerp(places[to], 0.5);
      final left = covered(middle + beside), right = covered(middle - beside);
      if (left == right) {
        all = false;
      } else {
        kept.add(left ? (from, to) : (to, from));
      }
    }
  }
  if (all) return contours; // Nothing lies over anything.

  final next = <int, List<int>>{};
  for (final (from, to) in kept) {
    (next[from] ??= []).add(to);
  }
  final out = <Contour>[];
  for (final start in next.keys.toList()) {
    while (next[start]!.isNotEmpty) {
      final loop = <int>[start];
      var at = next[start]!.removeLast();
      while (at != start) {
        final ways = next[at];
        // It does not close. It never should come to that; the letter as the
        // font has it will do.
        if (ways == null || ways.isEmpty) return contours;
        // Where two meet, round the nearer corner.
        final ahead = (places[at] - places[loop.last]).unit;
        double turn(int to) {
          final d = places[to] - places[at];
          return math.atan2(ahead.x * d.y - ahead.y * d.x, ahead.dot(d));
        }

        final way = ways.reduce((a, b) => turn(a) >= turn(b) ? a : b);
        ways.remove(way);
        loop.add(at);
        at = way;
      }
      final c = _plain([for (final k in loop) places[k]]);
      // A sliver between two strokes that all but touch is no hole.
      if (c.length > 2 && _area(c).abs() > 1) out.add(c);
    }
  }
  return out.isEmpty ? contours : out;
}

/// [c] without the points that lie on the line between those beside them.
Contour _plain(Contour c) {
  final out = <P>[];
  for (var i = 0; i < c.length; i++) {
    final before = out.isEmpty ? c.last : out.last;
    final after = c[(i + 1) % c.length];
    final d = (after - before).unit;
    final to = c[i] - before;
    if ((d.x * to.y - d.y * to.x).abs() > 0.005 || d.dot(to) < 0) out.add(c[i]);
  }
  return out;
}

double _area(Contour c) {
  var twice = 0.0;
  for (var i = 0; i < c.length; i++) {
    final a = c[i], b = c[(i + 1) % c.length];
    twice += a.x * b.y - a.y * b.x;
  }
  return twice / 2;
}

/// How far along the ray from [from] towards [direction] (a unit vector)
/// it first meets an edge of [contours], or null if it meets none.
double? rayHit(List<Contour> contours, P from, P direction) {
  double? best;
  for (final c in contours) {
    for (var i = 0; i < c.length; i++) {
      final a = c[i];
      final b = c[(i + 1) % c.length];
      final e = b - a;
      final denominator = direction.x * e.y - direction.y * e.x;
      if (denominator.abs() < 1e-12) continue;
      final w = a - from;
      final t = (w.x * e.y - w.y * e.x) / denominator;
      final u = (w.x * direction.y - w.y * direction.x) / denominator;
      if (t > 1e-6 && u >= 0 && u <= 1 && (best == null || t < best)) best = t;
    }
  }
  return best;
}

/// A polyline's length.
double polylineLength(List<P> points) {
  var total = 0.0;
  for (var i = 1; i < points.length; i++) {
    total += points[i].distanceTo(points[i - 1]);
  }
  return total;
}

/// Points along a polyline by distance from its start.
class Walker {
  Walker(this.points) {
    lengths.add(0);
    for (var i = 1; i < points.length; i++) {
      lengths.add(lengths.last + points[i].distanceTo(points[i - 1]));
    }
  }

  final List<P> points;
  final List<double> lengths = [];

  double get length => lengths.last;

  P at(double d) {
    if (points.length == 1 || d <= 0) return points.first;
    if (d >= length) return points.last;
    var lo = 0, hi = lengths.length - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (lengths[mid] <= d) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final span = lengths[hi] - lengths[lo];
    return points[lo].lerp(points[hi], span > 0 ? (d - lengths[lo]) / span : 0);
  }

  /// The points from [from] to [to] along it.
  List<P> part(double from, double to) => [
    at(from),
    for (var i = 0; i < points.length; i++)
      if (lengths[i] > from && lengths[i] < to) points[i],
    at(to),
  ];

  /// The way the line goes at [d], seen over [reach] either side.
  P tangent(double d, double reach) {
    final a = at(math.max(0, d - reach));
    final b = at(math.min(length, d + reach));
    final t = b - a;
    if (t.length > 1e-9) return t.unit;
    if (points.length > 1) return (points.last - points.first).unit;
    return const P(1, 0);
  }
}
