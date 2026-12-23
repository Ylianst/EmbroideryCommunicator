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
    if (current.length > 1 && current.first.distanceTo(current.last) < 0.01) {
      current.removeLast();
    }
    if (current.length > 2) contours.add(current);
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
