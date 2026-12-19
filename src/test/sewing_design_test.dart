import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:embroidery_communicator/domain/sewing/design_reader.dart';
import 'package:embroidery_communicator/domain/sewing/hoop.dart';
import 'package:embroidery_communicator/domain/sewing/sewing_design.dart';
import 'package:flutter_test/flutter_test.dart';

List<List<(double, double, bool)>> points(SewingDesign design) => [
  for (final thread in design.threads)
    [for (final p in thread) (p.x, p.y, p.afterMove)],
];

Uint8List pes(List<int> stitches) => Uint8List.fromList([
  ...'#PES0001'.codeUnits,
  ...[12, 0, 0, 0],
  ...List.filled(532, 0),
  ...stitches,
]);

Matcher failsWith(DesignError error) => throwsA(
  isA<DesignFormatException>().having((e) => e.error, 'error', error),
);

void main() {
  test('the palette has a colour for every name, and finds the nearest', () {
    for (var n = 1; n <= SewingDesign.paletteSize; n++) {
      expect(SewingDesign.paletteName(n), isNotNull);
      final color = SewingDesign.paletteColor(n);
      if (n <= SewingDesign.paletteThreads) {
        expect(SewingDesign.nearestPaletteColor(color), n);
      }
    }
    expect(SewingDesign.paletteName(SewingDesign.paletteSize + 1), isNull);
    expect(SewingDesign.nearestPaletteColor(const Color(0xFFE01020)), 5);
    expect(SewingDesign.nearestPaletteColor(const Color(0xFF080808)), 20);
    expect(SewingDesign.nearestPaletteColor(const Color(0xFFFFFFFF)), 29);
  });

  group('EXP', () {
    test('follows stitches, jumps, trims and thread changes', () {
      final design = readExpDesign(
        Uint8List.fromList([
          10, 0xF6, // 10, -10
          0x80, 0x04, 5, 5, // a jump puts no stitch in
          1, 2,
          0, 0, // a stitch in the same place
          0x80, 0x80, 7, 0, // nor does what follows a trim
          1, 0,
          0x80, 0x01, 0, 0, // nor what follows a change of thread
          0, 3,
          0x80, 0x81, // the machine's own end mark
          9, 9,
        ]),
        'a.exp',
      );
      expect(points(design), [
        [
          (10.0, -10.0, false),
          (16.0, -3.0, true),
          (16.0, -3.0, false),
          (24.0, -3.0, true),
        ],
        [(24.0, 0.0, true)],
      ]);
      expect(design.stitchCount, 5);
    });

    test('rejects other files', () {
      expect(
        () => readExpDesign(Uint8List.fromList([0x80, 0x33, 1, 1]), ''),
        failsWith(DesignError.notExp),
      );
      expect(
        () => readExpDesign(Uint8List(0), ''),
        failsWith(DesignError.noStitches),
      );
    });
  });

  group('PES', () {
    test('reads the PEC stitches and turns y over', () {
      final design = readPesDesign(
        pes([
          5, 0x7F, // 5, -1 down
          0x90, 100, 0x80, 20, // a long jump
          0x8F, 0x9C, 0x00, // a long stitch, -100
          0xFE, 0xB0, 2,
          1, 1,
          0xFF,
        ]),
        'a.pes',
      );
      expect(points(design), [
        [(5.0, 1.0, false), (5.0, -19.0, true)],
        [(6.0, -20.0, true)],
      ]);
    });

    test('rejects files that are something else or incomplete', () {
      expect(
        () => readPesDesign(Uint8List.fromList(List.filled(600, 1)), ''),
        failsWith(DesignError.notPes),
      );
      expect(() => readPesDesign(pes([]), ''), failsWith(DesignError.cutShort));
      expect(
        () => readPesDesign(pes([5]), ''),
        failsWith(DesignError.cutShort),
      );
      expect(
        () => readPesDesign(pes([0xFF]), ''),
        failsWith(DesignError.noStitches),
      );
    });
  });

  group('PES thread names', () {
    List<int> text(String s) {
      final bytes = utf8.encode(s);
      return [bytes.length, ...bytes];
    }

    /// A version 6 header listing [threads] as (number, name, brand), then
    /// the PEC block of [pes] with three threads.
    Uint8List v6(List<(String, String, String)> threads) {
      final header = [
        ...'#PES0060'.codeUnits, 0, 0, 0, 0, // where the PEC block is
        0, 0, 0, 0,
        for (final s in ['design', 'category', 'author', 'keys', 'notes'])
          ...text(s),
        ...List.filled(36, 0),
        ...text('picture.bmp'),
        ...List.filled(24, 0),
        0, 0, 0, 0, 0, 0, // no fills, motifs or feathers of its own
        threads.length, 0,
        for (final (number, name, brand) in threads) ...[
          ...text(number),
          10, 20, 30, 0, 0, 0, 0, 0,
          ...text(name),
          ...text(brand),
          ...text('chart'),
        ],
      ];
      final pec = header.length;
      header.setRange(8, 12, [pec, pec >> 8, 0, 0]);
      final stitches = pes([
        1, 1, 0xFE, 0xB0, 2, 2, 2, 0xFE, 0xB0, 1, 3, 3, 0xFF, //
      ]);
      return Uint8List.fromList([...header, ...stitches.skip(12)]);
    }

    test('are the names in the header, or the maker and number', () {
      final design = readPesDesign(
        v6([
          ('1037', 'Hanukkah Blue', 'Madeira'),
          ('307', '', 'EMBROIDERY'),
          ('', 'Grüne Wiese', ''),
        ]),
        'a.pes',
      );
      expect(design.threads, hasLength(3));
      expect(design.threadNames, [
        'Hanukkah Blue',
        'EMBROIDERY 307',
        'Grüne Wiese',
      ]);
      expect(design.placed(degrees: 90).threadNames, design.threadNames);
      // Their colours are there too.
      expect(
        design.placed(degrees: 90).shownColors,
        List.filled(3, const Color(0xFF0A141E)),
      );
    });

    test('are left out where they cannot be', () {
      expect(
        readPesDesign(v6([('', '', 'brand')]), 'b.pes').threadNames,
        [null, null, null],
      );
      // A list cut short by the PEC block is not believed at all.
      final short = v6([('1', 'Red', 'x')]);
      short.setRange(8, 12, [60, 0, 0, 0]);
      expect(() => readPesDesign(short, 'c.pes'), returnsNormally);
      final old = readPesDesign(pes([1, 1, 0xFF]), 'd.pes');
      expect(old.threadNames, [null]);
      expect(old.shownColors, [null]);
    });

    test('stay with their thread when an empty one is dropped', () {
      final design = SewingDesign(
        'd',
        const [
          [NeedlePoint(0, 0)],
          [],
          [NeedlePoint(9, 9)],
        ],
        threadNames: const ['a', 'b', 'c'],
      );
      expect(design.threadNames, ['a', 'c']);
    });
  });

  group('placement', () {
    // An L: long up, short to the right.
    final design = SewingDesign('L', [
      const [NeedlePoint(100, 300), NeedlePoint(100, 100), NeedlePoint(200, 100)],
    ]);

    test('puts the middle of the design in the middle of the hoop', () {
      expect(points(design.placed()).single, [
        (-50.0, 100.0, false),
        (-50.0, -100.0, false),
        (50.0, -100.0, false),
      ]);
    });

    test('keeps the distance between stitches across the middle', () {
      final row = SewingDesign('row', [
        [for (var x = 0.0; x < 4; x++) NeedlePoint(x, x)],
      ]).placed();
      expect(row.bounds.width, 3);
      expect([for (final p in row.threads.single) p.x], [-1, 0, 1, 2]);
    });

    test('turns clockwise', () {
      // The top of the L goes to the right, its foot points down.
      expect(points(design.placed(degrees: 90)).single, [
        (100.0, 50.0, false),
        (-100.0, 50.0, false),
        (-100.0, -50.0, false),
      ]);
    });

    test('sizes both ways about the middle', () {
      final bounds = design.placed(percent: 150).bounds;
      expect(bounds.width, 150);
      expect(bounds.height, 300);
      expect(bounds.center.dx, 0);
    });

    test('a turn all the way round changes nothing', () {
      expect(
        points(design.placed(degrees: 360)),
        points(design.placed()),
      );
    });

    test('fits up to the edge of the sewing field and no further', () {
      final placed = design.placed();
      expect(placed.fits(100, 200), isTrue);
      expect(placed.fits(99, 200), isFalse);
      expect(placed.fits(100, 198), isFalse);
    });
  });

  group('in one colour', () {
    final design = SewingDesign(
      'three',
      const [
        [NeedlePoint(0, 0), NeedlePoint(5, 0)],
        [NeedlePoint(50, 50), NeedlePoint(55, 50, afterMove: true)],
        [NeedlePoint(55, 50), NeedlePoint(60, 50)],
      ],
      colors: const [5, 2, null],
      threadNames: const ['Cherry', null, 'Sky'],
    );

    test('has every stitch in order, with moves between the threads', () {
      final one = design.inOneColor();
      expect(points(one).single, [
        (0.0, 0.0, false),
        (5.0, 0.0, false),
        (50.0, 50.0, true),
        (55.0, 50.0, true),
        (55.0, 50.0, true),
        (60.0, 50.0, false),
      ]);
      expect(one.stitchCount, design.stitchCount);
      expect(one.bounds, design.bounds);
      expect(one.colors, [5]);
      expect(one.threadNames, ['Cherry']);
    });

    test('is the same design if it was already', () {
      final one = design.inOneColor();
      expect(one.inOneColor(), same(one));
      final none = SewingDesign('none', const []);
      expect(none.inOneColor(), same(none));
    });
  });

  test('the hoops go round from large to small', () {
    expect(Hoop.large.next, Hoop.medium);
    expect(Hoop.medium.next, Hoop.small);
    expect(Hoop.small.next, Hoop.large);
  });
}
