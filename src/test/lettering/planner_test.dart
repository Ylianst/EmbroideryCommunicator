import 'dart:math' as math;

import 'package:embroidery_communicator/domain/lettering/geometry.dart';
import 'package:embroidery_communicator/domain/lettering/planner.dart';
import 'package:flutter_test/flutter_test.dart';

Contour rect(double x0, double y0, double x1, double y1) => [
  P(x0, y0),
  P(x1, y0),
  P(x1, y1),
  P(x0, y1),
];

Contour circle(P c, double r, {bool reverse = false}) {
  final points = [
    for (var i = 0; i < 72; i++)
      c + P(math.cos(i * math.pi / 36), math.sin(i * math.pi / 36)) * r,
  ];
  return reverse ? points.reversed.toList() : points;
}

bool inside(List<Contour> contours, P p) {
  var winding = 0;
  for (final c in contours) {
    for (var i = 0; i < c.length; i++) {
      final a = c[i], b = c[(i + 1) % c.length];
      if ((a.y <= p.y) != (b.y <= p.y)) {
        final x = a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y);
        if (x > p.x) winding += b.y > a.y ? 1 : -1;
      }
    }
  }
  return winding != 0;
}

/// How far [p] is from the nearest edge.
double fromEdge(List<Contour> contours, P p) {
  var best = double.infinity;
  for (final c in contours) {
    for (var i = 0; i < c.length; i++) {
      final a = c[i], b = c[(i + 1) % c.length];
      final d = b - a;
      final t = ((p - a).dot(d) / d.dot(d)).clamp(0.0, 1.0);
      best = math.min(best, (a + d * t).distanceTo(p));
    }
  }
  return best;
}

void main() {
  test(
    'a bar is satin across it, under a zig-zag and a line round its edge, in one go',
    () {
      final bar = [rect(0, 0, 400, 40)]; // 40 by 4 mm
      final stitches = planStitches([bar]);
      expect(
        stitches.where((s) => s.jump),
        hasLength(1),
        reason: 'only the jump to the start',
      );

      // Nothing more than the pull compensation outside.
      for (final s in stitches) {
        if (!inside(bar, s.p)) expect(fromEdge(bar, s.p), lessThan(1.01));
      }

      // The satin: most of the stitches go straight across, from one long
      // edge to the other, about 0.2 mm on along the bar each time.
      var across = 0;
      for (var i = 1; i < stitches.length; i++) {
        final d = stitches[i].p - stitches[i - 1].p;
        if (d.y.abs() > 38 && d.x.abs() < 4) across++;
      }
      expect(
        across,
        greaterThan(400 / 2 * 0.9),
        reason: 'satin every 0.2 mm along 40 mm',
      );

      // The line round the edge comes first, near the edge all the way.
      final first = stitches.take(20).skip(3);
      for (final s in first) {
        expect(fromEdge(bar, s.p), lessThan(4));
      }
    },
  );

  test('a ring is sewn without a jump', () {
    final ring = [
      circle(const P(0, 0), 100),
      circle(const P(0, 0), 70, reverse: true),
    ];
    final stitches = planStitches([ring]);
    expect(stitches.where((s) => s.jump), hasLength(1));
    for (final s in stitches) {
      if (!inside(ring, s.p)) expect(fromEdge(ring, s.p), lessThan(1.01));
    }
    // Round the whole ring: stitches in every direction from the middle.
    final angles = {
      for (final s in stitches)
        ((math.atan2(s.y, s.x) + math.pi) / (2 * math.pi) * 12).floor(),
    };
    expect(angles.length, greaterThanOrEqualTo(12));
  });

  test('a T is sewn without a jump, its junction covered', () {
    final t = [
      [
        const P(0, 0),
        const P(300, 0),
        const P(300, 40),
        const P(170, 40),
        const P(170, 300),
        const P(130, 300),
        const P(130, 40),
        const P(0, 40),
      ],
    ];
    final stitches = planStitches([t]);
    expect(stitches.where((s) => s.jump), hasLength(1));
    // Stitches reach the ends of the bar and the foot of the stem.
    expect(stitches.map((s) => s.x).reduce(math.min), lessThan(5));
    expect(stitches.map((s) => s.x).reduce(math.max), greaterThan(295));
    expect(stitches.map((s) => s.y).reduce(math.max), greaterThan(295));
  });

  test(
    'separate letters are joined by jumps, and no stitch is too long or too short',
    () {
      final shapes = [
        [rect(0, 0, 40, 300)],
        [rect(100, 0, 140, 300)],
        [circle(const P(250, 280), 20)],
      ];
      final stitches = planStitches(shapes);
      expect(stitches.where((s) => s.jump), hasLength(3));
      for (var i = 1; i < stitches.length; i++) {
        if (stitches[i].jump) continue;
        final d = stitches[i].p.distanceTo(stitches[i - 1].p);
        expect(d, inInclusiveRange(2.99, 70.01));
      }
    },
  );

  test('a shape too small to thin still gets sewn', () {
    final dot = [circle(const P(0, 0), 6)];
    final stitches = planStitches([dot]);
    expect(stitches.length, greaterThan(5));
  });
}
