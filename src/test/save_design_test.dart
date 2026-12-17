import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:embroidery_communicator/app.dart';
import 'package:embroidery_communicator/domain/sewing/design_format.dart';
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
