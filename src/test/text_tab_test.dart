import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:embroidery_communicator/app.dart';
import 'package:embroidery_communicator/domain/lettering/document.dart';
import 'package:embroidery_communicator/domain/lettering/jumps.dart';
import 'package:embroidery_communicator/domain/lettering/lettering_hoop.dart';
import 'package:embroidery_communicator/domain/lettering/lettering_project.dart';
import 'package:embroidery_communicator/domain/lettering/planner.dart';
import 'package:embroidery_communicator/domain/sewing/design_format.dart';
import 'package:embroidery_communicator/l10n/app_localizations.dart';
import 'package:embroidery_communicator/state/lettering.dart';
import 'package:embroidery_communicator/state/preferences.dart';
import 'package:embroidery_communicator/state/remote_embroidery.dart';
import 'package:embroidery_communicator/ui/lettering/preview_dialog.dart';
import 'package:embroidery_communicator/ui/lettering/rich_editor.dart';
import 'package:embroidery_communicator/ui/lettering/text_tab.dart';
import 'package:embroidery_communicator/ui/save_design.dart';
import 'package:embroidery_communicator/ui/widgets/remote_embroidery_tab.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'lettering/block_fonts.dart';
import 'lettering/input_method.dart';

/// Says it is sewing.
class _Sewing extends RemoteEmbroideryNotifier {
  @override
  RemoteEmbroideryState build() => const RemoteEmbroideryState(sewing: true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;
  late BlockFonts fonts;
  late SharedPreferences prefs;
  DesignSaveTarget? target;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    fonts = BlockFonts();
    target = null;
  });

  Future<void> open(
    WidgetTester tester, {
    Size size = const Size(1200, 900),
    bool sewing = false,
    Locale locale = const Locale('en'),
  }) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          letterFontsProvider.overrideWithValue(fonts),
          designSaveTargetProvider.overrideWithValue((_, _) async => target),
          if (sewing) remoteEmbroideryProvider.overrideWith(_Sewing.new),
        ],
        child: const EmbroideryCommunicatorApp(),
      ),
    );
    await tester.pumpAndSettle();
    container = ProviderScope.containerOf(
      tester.element(find.byType(EmbroideryCommunicatorApp)),
    );
    final tab = find.widgetWithText(
      Tab,
      lookupAppLocalizations(locale).textTab,
    );
    await tester.ensureVisible(tab);
    await tester.tap(tab);
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.tapAt(tester.getCenter(find.byType(RichEditor)));
    await tester.pump();
    await typeText(tester, text);
    // Past the pause before the size is worked out and the text kept.
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
  }

  Future<void> render(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.tap(find.text('Render'));
      for (var i = 0; i < 200; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
        if (find.byType(StitchPreview).evaluate().isNotEmpty) break;
      }
    });
    await tester.pumpAndSettle();
    expect(find.byType(StitchPreview), findsOneWidget);
  }

  /// The rendering began in real time, so what follows it is there too.
  Future<void> send(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.tap(find.text('Send to embroidery hoop'));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
  }

  /// Leaves nothing waiting.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  }

  String sizeBar(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('design size'))).data!;

  List<List<(double, double, bool)>> stitchesOf(HoopPattern pattern) => [
    for (final thread in pattern.placed.threads)
      [for (final (i, p) in thread.indexed) (p.x, p.y, i > 0 && p.afterMove)],
  ];

  testWidgets('Send puts in the hoop what a saved PES would', (tester) async {
    await open(tester);
    await type(tester, 'Hi');
    await render(tester);
    await send(tester);

    // The embroidery tab is shown, with the design in the hoop, chosen.
    expect(find.byType(RemoteEmbroideryTab), findsOneWidget);
    expect(find.byType(StitchPreview), findsNothing);
    final notifier = container.read(remoteEmbroideryProvider.notifier);
    var state = container.read(remoteEmbroideryProvider);
    final sent = state.patterns.single;
    expect(state.selectedId, sent.id);
    expect(sent.name, 'Hi');
    expect(find.text('Hi'), findsWidgets);
    expect(state.message, isNull);
    // Two blocks 57.6 pt wide, 72 apart, and as good as that in mm.
    expect(sent.placed.bounds.width, closeTo(457, 8));
    expect(sent.placed.bounds.height, closeTo(178, 8));

    notifier.addFile(DesignFormat.pes.write(sent.design), 'Hi.pes');
    state = container.read(remoteEmbroideryProvider);
    expect(state.patterns, hasLength(2));
    expect(stitchesOf(state.patterns.last), stitchesOf(sent));
    expect(state.patterns.last.design.colors, sent.design.colors);
    await tester.pump();

    // The text is still there, to send another.
    await tester.tap(find.widgetWithText(Tab, 'Text'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<RichEditor>(find.byType(RichEditor))
          .controller
          .document
          .text,
      'Hi',
    );
    await render(tester);
    await send(tester);
    expect(container.read(remoteEmbroideryProvider).patterns, hasLength(3));
    await close(tester);
  });

  testWidgets('nothing can be sent while the machine is sewing', (
    tester,
  ) async {
    await open(tester, sewing: true);
    await type(tester, 'Hi');
    await render(tester);
    final send = find.ancestor(
      of: find.text('Send to embroidery hoop'),
      matching: find.bySubtype<FilledButton>(),
    );
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    expect(
      find.byTooltip('The machine is sewing. Wait until it has finished.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await close(tester);
  });

  testWidgets('Save as writes a design', (tester) async {
    final folder = Directory.systemTemp.createTempSync('text-tab-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final path = '${folder.path}/Hi.dst';
    target = (path: path, name: 'Hi.dst', format: DesignFormat.dst);
    await open(tester);
    await type(tester, 'Hi');
    await render(tester);
    await tester.runAsync(() async {
      await tester.tap(find.text('Save as'));
      for (var i = 0; i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
        if (find.text('Saved Hi.dst').evaluate().isNotEmpty) break;
      }
    });
    await tester.pump();
    expect(find.text('Saved Hi.dst'), findsOneWidget);
    final saved = DesignFormat.dst.read(File(path).readAsBytesSync(), 'x');
    expect(saved.bounds.width, closeTo(457, 8));
    expect(container.read(remoteEmbroideryProvider).patterns, isEmpty);
    await close(tester);
  });

  testWidgets('the size is shown, and what is wrong with it', (tester) async {
    fonts.lacks.add('☃');
    await open(tester);
    expect(sizeBar(tester), 'Nothing to sew yet');
    expect(
      container.read(letteringProvider).hoop,
      const LetteringHoop(155, 260),
    );
    await type(tester, 'abc');
    expect(sizeBar(tester), 'About 71.1 × 17.8 mm');

    await tester.tap(find.byKey(const Key('hoop')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Small: 60 × 40 mm'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(
      sizeBar(tester),
      'About 45.7 × 43.2 mm: 3.2 mm too tall for the hoop; '
      '“abc” is split, as it is too long for a line',
    );
    await type(tester, '☃');
    expect(sizeBar(tester), endsWith('no font here has ☃, so it is not sewn'));

    await tester.tap(find.text('Render'));
    await tester.pump(const Duration(seconds: 1));
    await close(tester);
  });

  /// The names in the open font menu, headings and all. The menu is also
  /// built once out of sight, to be measured, so only those that can be hit.
  List<String> menu(WidgetTester tester) => [
    for (final e in find.byType(MenuItemButton).hitTestable().evaluate())
      tester
          .widget<Text>(
            find
                .descendant(
                  of: find.byWidget(e.widget),
                  matching: find.byType(Text),
                )
                .first,
          )
          .data!,
  ];

  final font = find.byKey(const Key('font'));
  final fontField = find.descendant(
    of: font,
    matching: find.byType(EditableText),
  );
  String fontOf() =>
      container.read(letteringProvider.notifier).editor.style.family;

  testWidgets('the jumps can go above the text, which makes it taller', (
    tester,
  ) async {
    await open(tester);
    await type(tester, 'ab');
    double height() => double.parse(
      RegExp(r'× ([\d.]+) mm')
          .firstMatch(
            tester.widget<Text>(find.byKey(const Key('design size'))).data!,
          )!
          .group(1)!,
    );
    final before = height();
    await tester.tap(find.byKey(const Key('jumps')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('jumps above')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(find.text('Jumps: above'), findsOneWidget);
    expect(height(), closeTo(before + 5, 0.11));

    await render(tester);
    final preview = tester.widget<StitchPreview>(find.byType(StitchPreview));
    // To the first letter, to the stitch above, and to the second.
    final jumps = preview.stitches.where((s) => s.jump).toList();
    expect(jumps, hasLength(3));
    expect(
      jumps[1].y,
      closeTo(preview.stitches.map((s) => s.y).reduce(math.min), 0.01),
    );
    await close(tester);
  });

  testWidgets('the text can go down, and the jumps are then beside it', (
    tester,
  ) async {
    await open(tester);
    await type(tester, 'ab');
    (double, double) size() {
      final text = tester.widget<Text>(find.byKey(const Key('design size')));
      final [width, height] = RegExp(r'[\d.]+')
          .allMatches(text.data!.replaceAll('About', ''))
          .take(2)
          .map((m) => double.parse(m.group(0)!))
          .toList();
      return (width, height);
    }

    Future<void> choose(String button, String item) async {
      await tester.tap(find.byKey(Key(button)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key(item)));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
    }

    final (width, height) = size();
    expect(width, greaterThan(height));
    await choose('flow', 'flow upright');
    expect(find.text('Lines: down'), findsOneWidget);
    final editor = container.read(letteringProvider.notifier).editor;
    expect(
      editor.document.flow,
      TextFlow.columnsFromLeft,
      reason: 'there is nothing in Japanese',
    );
    final (downWidth, downHeight) = size();
    expect(downHeight, greaterThan(downWidth));

    await choose('flow', 'flow sideways');
    // What was across is down, to within what the size is rounded to.
    expect(size().$1, closeTo(height, 0.11));
    expect(size().$2, closeTo(width, 0.11));

    await choose('flow', 'flow columnsFromRight');
    await tester.tap(find.byKey(const Key('jumps')));
    await tester.pumpAndSettle();
    bool offered(String side) =>
        tester.widget<MenuItemButton>(find.byKey(Key('jumps $side'))).enabled;
    expect(['straight', 'above', 'below', 'left', 'right'].map(offered), [
      true,
      false,
      false,
      true,
      true,
    ]);
    await tester.tap(find.byKey(const Key('jumps')));
    await tester.pumpAndSettle();
    await choose('jumps', 'jumps right');
    expect(find.text('Jumps: right'), findsOneWidget);
    // It stays there when the columns go the other way.
    await choose('flow', 'flow columnsFromLeft');
    expect(find.text('Jumps: right'), findsOneWidget);
    expect(size().$1, closeTo(height + 5, 0.11));
    expect(size().$2, closeTo(width, 0.11));
    await render(tester);
    final preview = tester.widget<StitchPreview>(find.byType(StitchPreview));
    final jumps = preview.stitches.where((s) => s.jump).toList();
    expect(jumps, hasLength(3));
    expect(
      jumps[1].x,
      closeTo(preview.stitches.map((s) => s.x).reduce(math.max), 0.01),
    );
    await close(tester);
  });

  testWidgets('favorite and recent fonts come first in the menu', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(font);
    await tester.pumpAndSettle();
    expect(menu(tester), ['Arial', 'Space Grotesk']);
    await tester.tap(find.text('Arial').hitTestable());
    await tester.pumpAndSettle();
    expect(fontOf(), 'Arial');
    container.read(letteringProvider.notifier).toggleFavorite('Space Grotesk');
    await tester.pump();
    await tester.tap(font);
    await tester.pumpAndSettle();
    expect(menu(tester), [
      'Favorites', 'Space Grotesk', 'Recent', 'Arial', //
      'All fonts', 'Arial', 'Space Grotesk',
    ]);
    await close(tester);
  });

  testWidgets(
    'a font found by typing part of its name can be clicked',
    (tester) async {
      await open(tester);
      await tester.tap(font, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await tester.enterText(fontField, 'ari');
      await tester.pumpAndSettle();
      expect(menu(tester), ['Arial']);
      // Held down for a while, as by a hand.
      final press = await tester.startGesture(
        tester.getCenter(find.text('Arial').hitTestable()),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 200));
      await press.up();
      await tester.pumpAndSettle();
      expect(fontOf(), 'Arial');
      expect(menu(tester), isEmpty);

      // A click elsewhere puts back the name of the font in use.
      await tester.tap(font, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await tester.enterText(fontField, 'spa');
      await tester.pumpAndSettle();
      await tester.tapAt(
        tester.getBottomRight(find.byType(TextTab)) - const Offset(5, 5),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(menu(tester), isEmpty);
      expect(tester.widget<EditableText>(fontField).controller.text, 'Arial');
      expect(fontOf(), 'Arial');

      // It is all selected, for what is typed to take its place. Also with no
      // font of that name.
      await tester.tap(font, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      final field = tester.widget<EditableText>(fontField).controller;
      expect(field.selection.textInside(field.text), 'Arial');
      await tester.enterText(fontField, 'Arialg');
      await tester.pumpAndSettle();
      expect(menu(tester), isEmpty);
      await tester.tapAt(
        tester.getCenter(find.text('Increase size')),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(field.text, 'Arial');
      expect(menu(tester), isEmpty);
      await close(tester);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.windows,
    }),
  );

  testWidgets('with nothing typed, there is nothing to render', (tester) async {
    await open(tester);
    await tester.tap(find.text('Render'));
    await tester.pump();
    expect(find.text('Type some text first'), findsOneWidget);
    expect(find.byType(StitchPreview), findsNothing);
    await close(tester);
  });

  testWidgets('the text, hoop and fonts chosen are there next time', (
    tester,
  ) async {
    await open(tester);
    await type(tester, 'Kept');
    container.read(letteringProvider.notifier)
      ..setHoop(const LetteringHoop(100, 130))
      ..setJumps(JumpSide.below)
      ..setPerMinute(800)
      ..toggleFavorite('Arial')
      ..fontChosen('Space Grotesk');
    await tester.pump();
    await close(tester);

    await open(tester);
    final again = container.read(letteringProvider);
    expect(
      container.read(letteringProvider.notifier).editor.document.text,
      'Kept',
    );
    expect(again.hoop, const LetteringHoop(100, 130));
    expect(again.jumps, JumpSide.below);
    expect(again.perMinute, 800);
    expect(again.favorites, ['Arial']);
    expect(again.recent, ['Space Grotesk']);
    await close(tester);
  });

  test('what was typed just before the end is kept', () {
    container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    container.read(letteringProvider.notifier).editor.insertText('Last');
    container.dispose();
    final kept = LetteringProject.decode(
      utf8.encode(prefs.getString('lettering_text')!),
    );
    expect(kept.document.text, 'Last');
  });

  test('saved text that cannot be read is left out', () async {
    SharedPreferences.setMockInitialValues({'lettering_text': 'nonsense'});
    prefs = await SharedPreferences.getInstance();
    container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    final notifier = container.read(letteringProvider.notifier);
    expect(notifier.editor.document.length, 0);
  });

  test('opening other text can be undone, and is kept', () {
    container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    final notifier = container.read(letteringProvider.notifier);
    notifier.editor.insertText('Mine');
    const style = CharStyle(family: 'Arial', size: 40);
    notifier.open(
      LetteringProject(
        document: Document(
          text: 'Other',
          styles: List.filled(5, style),
          aligns: const [ParagraphAlign.center],
        ),
        format: DesignFormat.jef,
      ),
    );
    expect(notifier.editor.document.text, 'Other');
    expect(container.read(letteringProvider).hoop, isNull);
    final kept = LetteringProject.decode(
      utf8.encode(prefs.getString('lettering_text')!),
    );
    expect((kept.document.text, kept.format), ('Other', DesignFormat.jef));
    notifier.editor.undo();
    expect(notifier.editor.document.text, 'Mine');
  });

  test('stitches become a design with y upwards, all in black', () {
    final design = designOf(const [
      Stitch(0, 0, jump: true),
      Stitch(10, 20),
      Stitch(30, 20, jump: true),
    ], 'x');
    expect(
      [for (final p in design.threads.single) (p.x, p.y, p.afterMove)],
      [(0, 0, true), (10, -20, false), (30, -20, true)],
    );
    expect(design.colors, [20]);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('it fits the smallest window in ${locale.languageCode}', (
      tester,
    ) async {
      // With the bars above the tab in the smallest window. Every letter in
      // tests is a square, so this is harder than it is with real ones.
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(520, 600);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            letterFontsProvider.overrideWithValue(fonts),
          ],
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(
              body: Padding(
                padding: EdgeInsets.only(top: 150),
                child: TextTab(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(RichEditor), findsOneWidget);
      final preview = showPreview(
        tester.element(find.byType(RichEditor)),
        const [Stitch(0, 0), Stitch(300, 0), Stitch(300, 200)],
        hoop: const LetteringHoop(25, 25),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final l10n = lookupAppLocalizations(locale);
      await tester.tap(find.text(l10n.textSend));
      await tester.pumpAndSettle();
      expect(await preview, StitchUse.send);
      await close(tester);
    });
  }
}
