import 'dart:math' as math;

import 'package:embroidery_communicator/domain/sewing/density.dart';
import 'package:embroidery_communicator/domain/sewing/sewing_design.dart';
import 'package:flutter_test/flutter_test.dart';

List<NeedlePoint> thread(List<(double, double)> points) => [
  for (final (i, (x, y)) in points.indexed) NeedlePoint(x, y, afterMove: i == 0),
];

SewingDesign design(List<(double, double)> points) =>
    SewingDesign('d', [thread(points)]);

List<(double, double)> resized(List<(double, double)> points, double scale) => [
  for (final p in resizeKeepingDensity(design(points), scale).threads.single)
    (p.x, p.y),
];

double length((double, double) a, (double, double) b) =>
    math.sqrt(math.pow(b.$1 - a.$1, 2) + math.pow(b.$2 - a.$2, 2));

/// 4 mm wide, with 0.4 mm from one stitch to the next on the same edge.
final satin = [
  for (var i = 0; i <= 50; i++) (i.isEven ? 0.0 : 40.0, 2.0 * i),
];

/// Rows 12 mm long and 0.4 mm apart, in stitches of 3 mm that are 1 mm further
/// on in each row of three.
final fill = [
  for (var row = 0; row < 30; row++) ...[
    for (final x in [
      0.0,
      for (var x = 10.0 + 10 * (row % 3); x < 115; x += 30) x,
      120.0,
    ])
      (row.isEven ? x : 120 - x, 4.0 * row),
  ],
];

void main() {
  test('a design at 100% is left alone', () {
    final d = design(satin);
    expect(resizeKeepingDensity(d, 1), same(d));
  });

  for (final scale in [0.5, 0.75, 1.3, 2.0, 4.0]) {
    test('satin is as close at ${(scale * 100).round()}%', () {
      final out = resized(satin, scale);
      expect(out.first, (0.0, 0.0));
      expect(out.last.$1, closeTo(0, 0.01));
      expect(out.last.$2, closeTo(100 * scale, 0.01));
      for (final (i, p) in out.indexed) {
        // All the way across each time, and never split.
        expect(p.$1, closeTo(i.isEven ? 0 : 40 * scale, 0.01));
        if (i >= 2) expect(p.$2 - out[i - 2].$2, closeTo(4, 0.35));
      }
    });

    test('a fill is as close at ${(scale * 100).round()}%', () {
      final out = resized(fill, scale);
      // The rows, by the stitches inside them.
      final rows = <double>[];
      for (final (x, y) in out) {
        if (x < 1 || x > 120 * scale - 1) continue;
        if (rows.isEmpty || (y - rows.last).abs() > 0.1) rows.add(y);
      }
      expect(rows.length, closeTo(30 * scale, 2));
      expect(rows.first, closeTo(0, 0.01));
      expect(rows.last, closeTo(116 * scale, 0.01));
      for (var i = 1; i < rows.length; i++) {
        expect(rows[i] - rows[i - 1], closeTo(4, 0.35));
      }
      // Nothing sticks out at the ends of them.
      for (var i = 2; i < out.length; i++) {
        expect(out[i].$2, greaterThanOrEqualTo(out[i - 2].$2 - 0.1));
      }
      for (var i = 1; i < out.length; i++) {
        expect(length(out[i - 1], out[i]), lessThanOrEqualTo(36));
      }
      expect(out.map((p) => p.$1).reduce(math.min), closeTo(0, 0.01));
      expect(
        out.map((p) => p.$1).reduce(math.max),
        closeTo(120 * scale, 0.01),
      );
    });
  }

  test('a satin column that gets closer to one end still does', () {
    var y = 0.0;
    final out = resized([
      for (var i = 0; i <= 60; i++) (i.isEven ? 0.0 : 40.0, y += 1 + i / 30),
    ], 2);
    double step(int i) => out[i + 2].$2 - out[i].$2;
    expect(step(2), closeTo(2, 0.5));
    expect(step(out.length - 5), closeTo(6, 0.5));
  });

  test('the needle leaves satin on the side it did', () {
    for (final rows in [10, 11]) {
      final points = satin.sublist(0, rows + 1);
      for (final scale in [0.3, 0.7, 1.1, 1.5, 2.5]) {
        expect(resized(points, scale).length.isEven, points.length.isEven);
      }
    }
  });

  test('a line keeps its corners and the length of its stitches', () {
    final square = [
      for (var x = 0.0; x <= 100; x += 20) (x, 0.0),
      for (var y = 20.0; y <= 100; y += 20) (100.0, y),
    ];
    final large = resized(square, 2);
    expect(large, hasLength(21));
    expect(large, contains((200.0, 0.0)));
    expect(large.last, (200.0, 200.0));
    for (var i = 1; i < large.length; i++) {
      expect(length(large[i - 1], large[i]), closeTo(20, 0.01));
    }
    final small = resized(square, 0.4);
    expect(small, [(0, 0), (20, 0), (40, 0), (40, 20), (40, 40)]);
  });

  test('a circle stays round', () {
    final circle = [
      for (var i = 0; i <= 16; i++)
        (100 * math.cos(i * math.pi / 8), 100 * math.sin(i * math.pi / 8)),
    ];
    final out = resized(circle, 3);
    expect(out, hasLength(49));
    for (final p in out) {
      expect(length((0, 0), p), closeTo(300, 3));
    }
    // With too few stitches it would be a triangle.
    expect(resized(circle, 0.1).length, greaterThan(4));
  });

  test('a line sewn to and fro is not taken for satin', () {
    final bean = [
      (0.0, 0.0),
      for (var x = 0.0; x < 300; x += 30) ...[
        (x + 30, 0.0),
        (x, 0.0),
        (x + 30, 0.0),
      ],
    ];
    for (final (_, y) in resized(bean, 2)) {
      expect(y, 0);
    }
    // The stitches that fasten the thread are no satin either.
    final knot = [(0.0, 0.0), (6.0, 0.0), (0.0, 0.0), (6.0, 0.0), (30.0, 0.0)];
    expect(resized(knot, 0.5).first, (0.0, 0.0));
    expect(resized(knot, 0.5).last, (15.0, 0.0));
  });

  test('moves, threads and their colours stay', () {
    final d = SewingDesign(
      'two',
      [
        [...thread(satin), ...thread(fill)],
        thread([(5, 5)]),
      ],
      colors: const [3, 4],
      threadNames: const ['a', null],
    );
    final out = resizeKeepingDensity(d, 1.5);
    expect(out.name, 'two');
    expect(out.colors, d.colors);
    expect(out.threadNames, d.threadNames);
    expect(out.threads, hasLength(2));
    expect(out.threads.first.where((p) => p.afterMove), hasLength(2));
    expect(out.threads[1].single.x, 7.5);
  });
}
