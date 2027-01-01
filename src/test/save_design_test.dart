import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:embroidery_communicator/app.dart';
import 'package:embroidery_communicator/domain/sewing/design_format.dart';
import 'package:embroidery_communicator/domain/sewing/design_reader.dart';
import 'package:embroidery_communicator/domain/sewing/sewing_design.dart';
import 'package:embroidery_communicator/l10n/app_localizations.dart';
import 'package:embroidery_communicator/state/remote_embroidery.dart';
import 'package:embroidery_communicator/ui/save_design.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

List<List<(int, int)>> places(SewingDesign design) => [
  for (final thread in design.threads)
    [for (final p in thread) (p.x.round(), p.y.round())],
];

/// Every length of step there is room for in the large hoop, both ways.
SewingDesign everyStep() {
  final random = math.Random(1);
  return SewingDesign(
    'every step',
    [
      for (var t = 0; t < 4; t++)
        [
          for (var i = 0; i < 400; i++)
            NeedlePoint(
              random.nextInt(i.isEven ? 1550 : 100).toDouble(),
              random.nextInt(i % 3 == 0 ? 2600 : 200).toDouble(),
              afterMove: i % 7 == 0,
            ),
          const NeedlePoint(0, 0),
          const NeedlePoint(0, 0),
          for (final d in [63, 64, -64, -65, 127, 128, -127, -128, 129, 2047])
            NeedlePoint(d.toDouble(), 100),
        ],
    ],
    colors: const [20, null, 5, 64],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('a design saved and read again', () {
    for (final format in DesignFormat.values) {
      test('is the same as ${format.label}', () {
        final design = everyStep();
        final again = format.read(format.write(design), 'x');
        expect(places(again.placed()), places(design.placed()));
      });

      test('keeps the moves apart from the stitches as ${format.label}', () {
        final design = SewingDesign('m', const [
          [
            NeedlePoint(0, 0),
            NeedlePoint(50, 0),
            NeedlePoint(100, 0, afterMove: true),
            NeedlePoint(150, 0),
          ],
          [NeedlePoint(150, 50), NeedlePoint(100, 50)],
        ]);
        final again = format.read(format.write(design), 'm');
        expect(
          [for (final t in again.threads) for (final p in t.skip(1)) p.afterMove],
          [false, true, false, false],
        );
      });
    }

    test('has its colours in a PES', () {
      final design = everyStep();
      final again = DesignFormat.pes.read(DesignFormat.pes.write(design), 'x');
      // The second has none of its own, and gets the one it is drawn in.
      expect(again.colors, [20, 5, 5, 64]);
      expect(design.placed(degrees: 90).colors, design.colors);
    });

    test('has the colours most like them of Janome’s in a JEF', () {
      final again = DesignFormat.jef.read(
        DesignFormat.jef.write(everyStep()),
        'x',
      );
      // Shown as Janome's thread is, with the Brother number nearest to that.
      expect(again.threadNames.take(2), ['Black', 'Burnt Orange']);
      expect(again.colors, [20, 28, 28, 40]);
      expect(again.shownColors[1], const Color(0xFFE3311F));
    });

    test('has the colours as they look in a VP3 and an XXX', () {
      final design = SewingDesign(
        'c',
        const [
          [NeedlePoint(0, 0), NeedlePoint(9, 9)],
          [NeedlePoint(0, 9), NeedlePoint(9, 0)],
          [NeedlePoint(5, 9), NeedlePoint(5, 0)],
        ],
        colors: const [20, null, 5],
        threadNames: const ['Grün', null, null],
        shownColors: const [Color(0xFF123456), null, null],
      );
      const shown = [Color(0xFF123456), Color(0xFFED171F), Color(0xFFED171F)];
      final vp3 = DesignFormat.vp3.read(DesignFormat.vp3.write(design), 'x');
      expect(vp3.shownColors, shown);
      expect(vp3.threadNames, ['Grün', null, null]);
      final xxx = DesignFormat.xxx.read(DesignFormat.xxx.write(design), 'x');
      expect(xxx.shownColors, shown);
      expect(xxx.threadNames, [null, null, null]);
      expect(xxx.colors.skip(1), [5, 5]);
    });

    test('has no colours in a DST', () {
      final again = DesignFormat.dst.read(
        DesignFormat.dst.write(everyStep()),
        'x',
      );
      expect(again.colors, [null, null, null, null]);
    });

    test('keeps a colour with its thread when an empty one is dropped', () {
      final design = SewingDesign(
        'd',
        const [
          [NeedlePoint(0, 0)],
          [],
          [NeedlePoint(9, 9)],
        ],
        colors: const [1, 2, 3],
      );
      expect(design.colors, [1, 3]);
    });
  });

  test('a PES has the parts other programs look for', () {
    final data = DesignFormat.pes.write(
      SewingDesign('Müller’s long name.pes', const [
        [NeedlePoint(0, 0), NeedlePoint(200, 100)],
        [NeedlePoint(0, 100), NeedlePoint(0, 50)],
      ]),
    );
    final view = ByteData.sublistView(data);
    final pec = view.getUint32(8, Endian.little);
    expect(String.fromCharCodes(data, 0, 8), '#PES0001');
    expect(String.fromCharCodes(data, pec, pec + 20), 'LA:M_ller_s long na\r');
    expect(data[pec + 48], 1);
    // The length of the stitches leads to the pictures: one, and one a thread.
    final length =
        data[pec + 514] | data[pec + 515] << 8 | data[pec + 516] << 16;
    expect(data[pec + 512 + length - 1], 0xFF);
    expect(data.length, pec + 512 + length + 3 * 228);
    expect(view.getUint16(pec + 520, Endian.little), 200);
    expect(view.getUint16(pec + 522, Endian.little), 100);
  });

  /// 20 mm by 10 in two threads, with its middle in the middle.
  final small = SewingDesign('Müller’s long name.pes', const [
    [NeedlePoint(0, 0), NeedlePoint(200, 100)],
    [NeedlePoint(0, 100), NeedlePoint(0, 50)],
  ]);

  test('a DST has the header other programs look for', () {
    final data = DesignFormat.dst.write(small);
    final header = String.fromCharCodes(data, 0, 512);
    final fields = header.split('\x1A').first.split('\r');
    expect(fields.take(9), [
      'LA:M_ller_s long na',
      'ST:     ${'${(data.length - 512) ~/ 3}'.padLeft(2)}',
      'CO:  1',
      '+X:  100',
      '-X:  100',
      '+Y:   50',
      '-Y:   50',
      'AX:-  100',
      'AY:+    0',
    ]);
    expect(data.sublist(data.length - 3), [0, 0, 0xF3]);
    // Every record has the two bits that are always set.
    for (var i = 512; i < data.length; i += 3) {
      expect(data[i + 2] & 3, 3);
    }
  });

  test('a JEF has the header other programs look for', () {
    final data = DesignFormat.jef.write(small);
    final view = ByteData.sublistView(data);
    int at(int offset) => view.getInt32(offset, Endian.little);
    expect(at(0), 0x74 + 2 * 8);
    expect(at(0x18), 2);
    expect(at(0x1C), (data.length - at(0)) ~/ 2);
    expect(at(0x20), 1, reason: 'the 50 x 50 mm hoop');
    expect([for (var i = 0; i < 4; i++) at(0x24 + 4 * i)], [100, 50, 100, 50]);
    expect(data.sublist(data.length - 2), [0x80, 0x10]);
  });

  test('what is not a DST or a JEF, or is cut short, is said to be', () {
    Matcher fails(DesignError error) => throwsA(
      isA<DesignFormatException>().having((e) => e.error, 'error', error),
    );
    final pes = DesignFormat.pes.write(small);
    final dst = DesignFormat.dst.write(small);
    final jef = DesignFormat.jef.write(small);
    for (final data in [Uint8List(0), pes, jef]) {
      expect(() => DesignFormat.dst.read(data, 'x'), fails(DesignError.notDst));
    }
    for (final data in [Uint8List(0), pes, dst]) {
      expect(() => DesignFormat.jef.read(data, 'x'), fails(DesignError.notJef));
    }
    expect(
      () => DesignFormat.jef.read(jef.sublist(0, 0x74 + 2 * 8), 'x'),
      fails(DesignError.cutShort),
    );
    expect(
      () => DesignFormat.dst.read(dst.sublist(0, 512), 'x'),
      fails(DesignError.noStitches),
    );
  });

  Matcher failsWith(DesignError error) => throwsA(
    isA<DesignFormatException>().having((e) => e.error, 'error', error),
  );

  test('a VP3 has its blocks, and its size in thousandths', () {
    final data = DesignFormat.vp3.write(small);
    final view = ByteData.sublistView(data);
    expect(String.fromCharCodes(data, 0, 6), '%vsm%\x00');
    // Each block says how far it is to its end, which is the file's too.
    final file = 8 + view.getUint16(6);
    expect(data.sublist(file, file + 3), [0, 2, 0]);
    expect(file + 7 + view.getUint32(file + 3), data.length);
    expect(
      [for (var i = 0; i < 4; i++) view.getInt32(file + 9 + 4 * i)],
      [10000, 5000, -10000, -5000],
      reason: 'right, top, left, bottom',
    );
    final design = file + 9 + 16 + 9;
    expect(data.sublist(design, design + 3), [0, 3, 0]);
    expect(design + 7 + view.getUint32(design + 3), data.length);
  });

  test('a VP3 by another program is read', () {
    List<int> u16(int v) => [v >> 8 & 0xFF, v & 0xFF];
    List<int> u32(int v) => [...u16(v >> 16), ...u16(v)];
    List<int> text(String s) => [...u16(s.length), ...s.codeUnits];
    List<int> block(int kind, List<int> inside) => [
      0,
      kind,
      0,
      ...u32(inside.length),
      ...inside,
    ];
    List<int> thread((int, int) from, List<int> look, List<int> stitches) =>
        block(5, [
          ...u32(from.$1),
          ...u32(from.$2),
          ...look,
          ...u32(0),
          ...u32(0),
          ...block(1, [0x0A, 0xF6, 0, ...stitches]),
          0,
        ]);
    final data = Uint8List.fromList([
      ...'%vsm%\x00'.codeUnits,
      ...text('me'),
      ...block(2, [
        ...text('notes'),
        ...List.filled(25, 0),
        ...block(3, [
          ...u32(1000), // the middle, 1 mm right and 2 mm up
          ...u32(2000),
          ...List.filled(27, 0),
          ...text(''),
          ...List.filled(24, 0),
          ...text('me'),
          ...u16(2),
          // Two colours in one thread, with no name; a long step, a trim.
          ...thread(
            (500, -500),
            [
              2, 0, 0xFF, 0, 0, 0, 0, 0, 0, 0xFF, 0, 0, 0, 0, 5, 40, //
              ...text('1037'), ...text(''), ...text('Sulky'),
            ],
            [
              1, 2, 0x80, 1, ...u16(300), ...u16(-200), 0x80, 2, //
              0xFF, 0xFE, 0x80, 3, 3, 0, 0x80, 3,
            ],
          ),
          // It starts where it says, not where the one before it stopped.
          ...thread(
            (0, 0),
            [
              1, 0, 1, 2, 3, 0, 0, 0, 5, 40, //
              ...text(''), ...text('Sky'), ...text('Sulky'),
            ],
            [0, 0, 5, 5],
          ),
        ]),
      ]),
    ]);
    final design = DesignFormat.vp3.read(data, 'x');
    expect(
      [
        for (final t in design.threads)
          [for (final p in t) (p.x, p.y, p.afterMove)],
      ],
      [
        [(16, 13, true), (316, 213, true), (315, 215, false), (318, 215, true)],
        [(10, 20, true), (15, 15, false)],
      ],
    );
    expect(design.threadNames, ['Sulky 1037', 'Sky']);
    expect(design.shownColors, const [Color(0xFFFF0000), Color(0xFF010203)]);
  });

  test('an XXX has the header other programs look for', () {
    final data = DesignFormat.xxx.write(small);
    final view = ByteData.sublistView(data);
    int u32(int at) => view.getUint32(at, Endian.little);
    final end = u32(0xFC);
    expect(u32(0x27), 2, reason: 'threads');
    expect(
      [for (var at = 0x2D; at < 0x35; at += 2) view.getInt16(at, Endian.little)],
      [200, 100, -100, 0],
      reason: 'its size, and where it ends',
    );
    expect(data.sublist(end, end + 6), [0x7F, 0x7F, 3, 0x14, 0, 0]);
    expect(data.length, end + 6 + 22 * 4 + 2);
  });

  /// An XXX with these stitches and one thread.
  Uint8List xxx(List<int> stitches) => Uint8List.fromList([
    ...List.filled(0x27, 0),
    1,
    ...List.filled(0xFC - 0x28, 0),
    0,
    1,
    0,
    0,
    ...stitches,
    0x7F, 0x7F, 3, 0x14, 0, 0, 0, 1, 2, 3,
  ]);

  test('an XXX tells a long stitch from a long move', () {
    final design = DesignFormat.xxx.read(
      xxx([
        0, 0, 0x7D, 125, 0, 0xFE, 0xFF, 0x7E, 0x2C, 1, 0, 0, 1, 1, //
        0x7F, 1, 9, 0, 1, 1, 0x7F, 3, 0, 0, 1, 1,
      ]),
      'x',
    );
    expect(
      [for (final p in design.threads.single) (p.x, p.y, p.afterMove)],
      [
        (0, 0, false),
        (125, -2, false),
        (426, -1, true),
        (436, 0, true),
        (437, 1, true),
      ],
    );
    expect(design.shownColors, const [Color(0xFF010203)]);
  });

  test('an XXX that is part of a design is read without the corners', () {
    List<int> long(int x, int y) => [
      0x7D, x & 0xFF, x >> 8 & 0xFF, y & 0xFF, y >> 8 & 0xFF, //
    ];
    const body = [10, 10, 10, 0];
    final half = DesignFormat.xxx.read(
      xxx([...body, ...long(-520, 390), ...long(1001, -800)]),
      'x',
    );
    expect(places(half), [
      [(10, 10), (20, 10)],
    ]);
    // Two long stitches anywhere else are part of it.
    for (final other in [
      [...body, ...long(-520, 390), ...long(900, -800)],
      [...body, ...long(-520, 390), ...long(1001, -800), 1, 1],
      [...long(600, 0), ...long(-620, 400), ...long(520, -800)],
    ]) {
      final design = DesignFormat.xxx.read(xxx(other), 'x');
      expect(design.bounds.width, greaterThan(300));
    }
  });

  test('what is not a VP3 or an XXX, or is cut short, is said to be', () {
    final vp3 = DesignFormat.vp3.write(small);
    final xxx = DesignFormat.xxx.write(small);
    final others = [
      Uint8List(0),
      for (final f in [DesignFormat.pes, DesignFormat.dst, DesignFormat.jef])
        f.write(small),
    ];
    for (final data in [...others, xxx]) {
      expect(
        () => DesignFormat.vp3.read(data, 'x'),
        failsWith(DesignError.notVp3),
      );
    }
    for (final data in [...others, vp3, Uint8List(600)]) {
      expect(
        () => DesignFormat.xxx.read(data, 'x'),
        failsWith(DesignError.notXxx),
      );
    }
    for (var n = 6; n < vp3.length; n++) {
      expect(
        () => DesignFormat.vp3.read(vp3.sublist(0, n), 'x'),
        failsWith(DesignError.cutShort),
      );
    }
    final end = ByteData.sublistView(xxx).getUint32(0xFC, Endian.little);
    for (var n = 0x100; n < end + 4; n++) {
      expect(
        () => DesignFormat.xxx.read(xxx.sublist(0, n), 'x'),
        failsWith(DesignError.cutShort),
      );
    }
    // Without its colours it can still be sewn.
    final plain = DesignFormat.xxx.read(xxx.sublist(0, end + 4), 'x');
    expect(plain.shownColors, [null, null]);
  });

  test('names get the extension of the format', () {
    expect(DesignFormat.exp.nameFor('a.pes'), 'a.exp');
    expect(DesignFormat.exp.nameFor('a'), 'a.exp');
    expect(DesignFormat.exp.nameFor('a.EXP'), 'a.EXP');
    expect(DesignFormat.pes.nameFor('my.design'), 'my.design.pes');
  });

  group('Save as', () {
    final exp = Uint8List.fromList([0, 0, 100, 0, 0, 100]);
    late ProviderContainer container;
    late Directory folder;
    setUp(() => folder = Directory.systemTemp.createTempSync('save-design-'));
    tearDown(() => folder.deleteSync(recursive: true));

    Future<void> open(WidgetTester tester, DesignSaveTarget? target) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            designSaveTargetProvider.overrideWithValue((_, name) async {
              expect(name, 'a+b');
              return target;
            }),
          ],
          child: const EmbroideryCommunicatorApp(),
        ),
      );
      await tester.pump();
      container = ProviderScope.containerOf(
        tester.element(find.byType(EmbroideryCommunicatorApp)),
      );
      await tester.tap(find.widgetWithText(Tab, 'Remote Control Embroidery'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    OutlinedButton button(WidgetTester tester) => tester.widget(
      find.ancestor(
        of: find.text('Save as'),
        matching: find.bySubtype<OutlinedButton>(),
      ),
    );

    for (final format in DesignFormat.values) {
      testWidgets('writes what is in the hoop as ${format.label}', (
        tester,
      ) async {
        final path = '${folder.path}/out.${format.name}';
        await open(tester, (
          path: path,
          name: 'out.${format.name}',
          format: format,
        ));
        expect(button(tester).onPressed, isNull);
        container.read(remoteEmbroideryProvider.notifier)
          ..addFile(exp, 'a.exp')
          ..addFile(exp, 'b.EXP')
          ..rotate(90)
          ..toggleCoarse()
          ..move(right: 1);
        await tester.pump();
        await tester.runAsync(() async {
          await tester.tap(find.text('Save as'));
          for (var i = 0; i < 100 && !File(path).existsSync(); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        expect(find.text('Saved out.${format.name}'), findsOneWidget);
        final saved = format.read(File(path).readAsBytesSync(), 'out');
        final state = container.read(remoteEmbroideryProvider);
        expect(saved.threads, hasLength(2));
        expect(places(saved.placed()), places(state.together.placed()));
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('saves nothing when cancelled', (tester) async {
      await open(tester, null);
      container.read(remoteEmbroideryProvider.notifier)
        ..addFile(exp, 'a.exp')
        ..addFile(exp, 'b.exp');
      await tester.pump();
      await tester.tap(find.text('Save as'));
      await tester.pump();
      expect(find.byType(SnackBar), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    Future<BuildContext> page(WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(),
        ),
      );
      return tester.element(find.byType(Scaffold));
    }

    testWidgets('the dialog without a system one asks for both', (
      tester,
    ) async {
      final context = await page(tester);
      final answer = showDialog<DesignSaveTarget>(
        context: context,
        builder: (_) => const SaveDesignDialog(name: 'flower'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('PES'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('EXP').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(await answer, (
        path: '',
        name: 'flower.exp',
        format: DesignFormat.exp,
      ));
    });

    testWidgets('asks before it replaces a file', (tester) async {
      final context = await page(tester);
      final file = File('${folder.path}/there.pes')..writeAsStringSync('x');
      await tester.runAsync(() async {
        expect(await confirmReplacing(context, '${file.path}.not'), isTrue);
      });
      for (final (answer, expected) in [('Cancel', false), ('Replace', true)]) {
        bool? replace;
        Future<void> settle() => tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.runAsync(() async {
          unawaited(
            confirmReplacing(context, file.path).then((v) => replace = v),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pumpAndSettle();
        expect(
          find.text('there.pes already exists. Replace it?'),
          findsOneWidget,
        );
        await tester.tap(find.text(answer));
        await tester.pumpAndSettle();
        await settle();
        expect(replace, expected);
      }
    });
  });
}
