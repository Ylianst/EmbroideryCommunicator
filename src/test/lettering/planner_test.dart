import 'dart:math' as math;

import 'package:embroidery_communicator/domain/lettering/document.dart';
import 'package:embroidery_communicator/domain/lettering/geometry.dart';
import 'package:embroidery_communicator/domain/lettering/jumps.dart';
import 'package:embroidery_communicator/domain/lettering/planner.dart';
import 'package:embroidery_communicator/domain/lettering/skeleton.dart';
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

  /// How much of [shape] shows between threads 0.4 mm thick, in 0.01 mm2.
  int bare(Shape shape) {
    final stitches = planStitches([shape]);
    final raster = Raster.of(shape, 1);
    final open = {
      for (var k = 0; k < raster.inside.length; k++)
        if (raster.inside[k] == 1) k,
    };
    for (var i = 1; i < stitches.length; i++) {
      if (stitches[i].jump) continue;
      final a = stitches[i - 1].p, d = stitches[i].p - a;
      open.removeWhere((k) {
        final c = raster.centre(k);
        final t = ((c - a).dot(d) / d.dot(d)).clamp(0.0, 1.0);
        return (a + d * t).distanceTo(c) <= 2;
      });
    }
    return open.length;
  }

  test('strokes drawn over each other become one outline', () {
    // A cross of two bars, with a third along the edge of one and a dot
    // wholly inside another.
    final cross = [
      rect(0, 80, 200, 120),
      rect(80, 0, 120, 200),
      rect(120, 120, 160, 160),
      rect(90, 20, 110, 40),
    ];
    final one = united(cross);
    expect(one, hasLength(1));
    expect(one.single, hasLength(14));
    for (var x = 1.5; x < 200; x += 7) {
      for (var y = 1.5; y < 200; y += 7) {
        expect(inside(one, P(x, y)), inside(cross, P(x, y)));
      }
    }

    // What lies over nothing is left as it is, holes and all.
    final ring = [
      circle(const P(0, 0), 100),
      circle(const P(0, 0), 70, reverse: true),
    ];
    expect(united(ring), same(ring));

    // Four bars round a hole leave the hole.
    final frame = [
      rect(0, 0, 200, 30),
      rect(0, 170, 200, 200),
      rect(0, 0, 30, 200),
      rect(170, 0, 200, 200),
    ];
    expect(united(frame), hasLength(2));
    expect(inside(united(frame), const P(100, 100)), isFalse);
  });

  test('strokes that cross are filled where they do, and to their ends', () {
    // The top right of a Japanese letter, as its font draws it.
    final strokes = [
      rect(80, 0, 105, 200),
      rect(0, 25, 200, 47),
      rect(0, 75, 225, 97),
      rect(178, 25, 200, 145),
      rect(0, 125, 200, 147),
    ];
    expect(planStitches([strokes]).where((s) => s.jump), hasLength(1));
    expect(bare(strokes), lessThan(60));
  });

  test('a short stub on a bar is filled', () {
    // As wide as this it leaves only the traces of its two corners.
    Shape stub(double high) => [
      [
        P(0, high),
        P(75, high),
        const P(75, 0),
        const P(120, 0),
        P(120, high),
        P(200, high),
        P(200, high + 30),
        P(0, high + 30),
      ],
    ];
    for (final high in [20.0, 25.0, 30.0, 45.0]) {
      expect(bare(stub(high)), lessThan(20), reason: '$high high');
      expect(planStitches([stub(high)]).where((s) => s.jump), hasLength(1));
    }
  });

  test('the outside of a sharp bend is filled', () {
    final bend = [
      [
        const P(0, 0),
        const P(150, 0),
        const P(175, 14),
        const P(120, 190),
        const P(70, 175),
        const P(112, 48),
        const P(0, 48),
      ],
    ];
    expect(bare(bend), lessThan(25));
    expect(planStitches([bend]).where((s) => s.jump), hasLength(1));
  });

  test('the dot of an i is filled, whatever its size', () {
    for (var r = 10.0; r <= 16; r += 0.5) {
      final i = [circle(P(16, r), r), rect(4, 50, 28, 170)];
      expect(bare(i), lessThan(60), reason: '$r across');
    }
  });

  test(
    'in columns the jumps go beside the text as they do above and below',
    () {
      // Two lines, and the same turned a quarter to the right.
      final across = [
        for (final y in [0.0, 400.0])
          for (final x in [0.0, 100.0, 200.0]) [rect(x, y, x + 60, y + 90)],
      ];
      P turn(P p) => P(-p.y, p.x);
      final down = [
        for (final shape in across) [shape.single.map(turn).toList()],
      ];
      final places = [
        for (var i = 0; i < 6; i++) (line: i ~/ 3, underline: false),
      ];
      for (final side in JumpSide.values) {
        final expected = jumpWays(across, places, side);
        final ways = jumpWays(
          down,
          places,
          side,
          flow: TextFlow.columnsFromRight,
        );
        for (final (i, (shape: _, :way)) in ways.indexed) {
          expect(way.length, expected[i].way.length);
          for (final (k, p) in way.indexed) {
            expect(p.distanceTo(turn(expected[i].way[k])), lessThan(1e-9));
          }
        }
        // To the right is where the column before is.
        final right = side.isBefore(TextFlow.columnsFromRight);
        final stitches = planStitches(
          [down.first],
          places: [places.first],
          jumps: side,
          flow: TextFlow.columnsFromRight,
        );
        for (final s in [stitches.first, stitches.last]) {
          expect(s.x, closeTo(right ? 0 : -90, 8));
        }
      }
    },
  );

  group('jumps by the side of the text', () {
    // A bar, a ring and a bar, on one line.
    final letters = [
      [rect(0, 0, 30, 200)],
      [
        circle(const P(110, 130), 70),
        circle(const P(110, 130), 45, reverse: true),
      ],
      [rect(200, 0, 230, 200)],
    ];
    Place at(int line, {bool underline = false}) =>
        (line: line, underline: underline);

    for (final side in [JumpSide.above, JumpSide.below]) {
      test('go by a stitch ${side.name} it, from letters that begin and end on '
          'that side', () {
        final stitches = planStitches(
          letters,
          places: [at(0), at(0), at(0)],
          jumps: side,
        );
        // Each stretch without a jump.
        final runs = <List<Stitch>>[];
        for (final s in stitches) {
          if (s.jump) runs.add([]);
          runs.last.add(s);
        }
        expect(runs.map((r) => r.length == 1), [
          false,
          true,
          false,
          true,
          false,
        ]);
        final above = side == JumpSide.above;
        for (final (i, x) in [(1, 35.0), (3, 190.0)]) {
          expect(runs[i].single.x, closeTo(x, 0.1), reason: 'between them');
          expect(runs[i].single.y, closeTo(above ? -50 : 250, 0.1));
        }
        for (final (i, top) in [(0, 0.0), (2, 60.0), (4, 0.0)]) {
          for (final s in [runs[i].first, runs[i].last]) {
            expect(s.y, closeTo(above ? top : 200, 8), reason: 'letter $i');
          }
        }
        // The ring is as full as when it is begun elsewhere.
        expect(runs[2].length, closeTo(planStitches([letters[1]]).length, 30));
      });
    }

    test('are on the side chosen of columns, whichever way those go', () {
      final column = [
        for (final y in [0.0, 100.0]) [rect(0, y, 60, y + 60)],
      ];
      for (final flow in [
        TextFlow.columnsFromRight,
        TextFlow.columnsFromLeft,
      ]) {
        for (final (side, x) in [(JumpSide.left, -50), (JumpSide.right, 110)]) {
          final way = jumpWays(column, [at(0), at(0)], side, flow: flow)[1].way;
          expect(way.single.x, x, reason: '$side, $flow');
        }
      }
      // One chosen for the other direction is by the same line as it was.
      expect(JumpSide.above.by(TextFlow.columnsFromRight), JumpSide.right);
      expect(JumpSide.above.by(TextFlow.columnsFromLeft), JumpSide.left);
      for (final side in JumpSide.values) {
        final across = side.by(TextFlow.across);
        expect(
          side.isBefore(TextFlow.across),
          across
              .by(TextFlow.columnsFromRight)
              .isBefore(TextFlow.columnsFromRight),
        );
      }
    });

    test('are never where a later letter covers them', () {
      // The second under the arm of the first, and the other way round.
      for (final pair in [
        [rect(0, 0, 100, 30), rect(80, 60, 120, 200)],
        [rect(0, 60, 40, 200), rect(20, 0, 120, 30)],
      ]) {
        for (final side in JumpSide.values) {
          final ways = jumpWays(
            [
              for (final r in pair) [r],
            ],
            [at(0), at(0)],
            side,
          );
          expect(ways.last.way.single.x, lessThan(pair.last.first.x));
        }
      }
    });

    test('go round the end of a line, between it and the next', () {
      final lines = [
        [rect(0, 0, 30, 100)],
        [rect(50, 0, 80, 100)],
        [rect(0, 160, 30, 260)],
        [rect(0, 270, 80, 280)],
      ];
      final places = [at(0), at(0), at(1), at(1, underline: true)];

      final above = jumpWays(lines, places, JumpSide.above);
      expect([for (final w in above) w.shape], lines);
      expect(above[2].way.map((p) => (p.x, p.y)), [
        (100.0, -50.0),
        (100.0, 130.0),
        (-2.0, 130.0),
      ]);

      // Below, the thread crosses the underline, so that comes first.
      final below = jumpWays(lines, places, JumpSide.below);
      expect(
        [for (final w in below) w.shape],
        [lines[0], lines[1], lines[3], lines[2]],
      );
      expect(below[2].way.map((p) => (p.x, p.y)), [
        (82.0, 130.0),
        (-20.0, 130.0),
        (-20.0, 330.0),
      ]);
    });
  });

  test('a point given twice in a font is one', () {
    final contour = flattenOutline([
      0,
      10,
      0,
      1,
      10,
      0,
      1,
      90,
      0,
      1,
      90,
      50,
      1,
      90,
      50,
      1,
      10,
      50,
      1,
      10,
      0, //
      1, 10, 0, 4,
    ], P.new).single;
    expect(contour, hasLength(4));
  });
}
