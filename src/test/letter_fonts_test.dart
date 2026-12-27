import 'dart:io';
import 'dart:ui' as ui;

import 'package:embroidery_communicator/domain/fonts/cff.dart';
import 'package:embroidery_communicator/domain/fonts/font_file.dart';
import 'package:embroidery_communicator/domain/lettering/document.dart';
import 'package:embroidery_communicator/domain/lettering/geometry.dart';
import 'package:embroidery_communicator/services/letter_fonts.dart';
import 'package:embroidery_communicator/ui/lettering/document_layout.dart';
import 'package:embroidery_communicator/ui/lettering/text_shapes.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Document documentOf(
  String text,
  CharStyle style, {
  TextFlow flow = TextFlow.across,
  bool sideways = false,
}) => Document(
  flow: flow,
  sideways: sideways,
  text: text,
  styles: List.filled(text.length, style),
  aligns: List.filled('\n'.allMatches(text).length + 1, ParagraphAlign.left),
);

const _size = Size(420, 130);

/// Letters this large are drawn without the softer edges small ones get.
const _enlarged = 4.0;

Future<ByteData> _pixels(void Function(Canvas) draw) async {
  final recorder = ui.PictureRecorder();
  draw(
    Canvas(recorder)
      ..drawColor(Colors.white, BlendMode.src)
      ..scale(_enlarged),
  );
  final image = await recorder.endRecording().toImage(
    (_size.width * _enlarged).toInt(),
    (_size.height * _enlarged).toInt(),
  );
  return (await image.toByteData())!;
}

/// How much of the ink is in one picture and not in the other.
double _difference(ByteData a, ByteData b) {
  var ink = 0;
  var apart = 0;
  for (var i = 0; i < a.lengthInBytes; i += 4) {
    ink += 255 - a.getUint8(i);
    apart += (a.getUint8(i) - b.getUint8(i)).abs();
  }
  return ink == 0 ? 1 : apart / ink;
}

/// How far what is sewn is from what the editor shows.
Future<double> compare(LetterFonts fonts, Document document) async {
  await fonts.prepare(document);
  final length = document.flow.isDown ? _size.height : _size.width;
  final layout = TextLayout.of(
    document,
    length,
    fonts.textStyle,
    hasVertical: fonts.hasVertical,
  );
  final shown = await _pixels(layout.paint);
  final (:shapes, places: _, :missing) = await textShapes(
    document,
    length,
    fonts,
  );
  expect(missing, isEmpty);
  final sewn = await _pixels((canvas) {
    canvas.scale(1 / unitsPerPoint);
    for (final shape in shapes) {
      final path = Path();
      for (final contour in shape) {
        path.addPolygon([for (final p in contour) Offset(p.x, p.y)], true);
      }
      canvas.drawPath(path, Paint()..color = Colors.black);
    }
  });
  return _difference(shown, sewn);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('what is sewn is what the editor shows', (tester) async {
    await tester.runAsync(() async {
      final fonts = LetterFonts(find: () async => const []);
      await fonts.load();
      expect(fonts.families, hasLength(11));
      for (final family in fonts.families) {
        for (final (bold, italic) in [
          (false, false),
          (true, false),
          (false, true),
          (true, true),
        ]) {
          final style = CharStyle(
            family: family,
            size: 72,
            bold: bold,
            italic: italic,
          );
          final apart = await compare(fonts, documentOf('Ha&eg8é', style));
          // Flutter puts lines on whole pixels, so there is always some.
          expect(apart, lessThan(0.2), reason: '$style');
        }
      }
    });
  });

  testWidgets('so it is in columns', (tester) async {
    await tester.runAsync(() async {
      final fonts = LetterFonts(find: () async => const []);
      for (final (text, family) in [
        ('「刺ー繍、だ。\nちょっと…', fallbackFamily),
        ('Ha(e\ngé8', 'PT Serif'),
        ('Ａ－Ｂ：ゃ', 'Chewy'),
      ]) {
        for (final sideways in [false, true]) {
          final document = documentOf(
            text,
            CharStyle(family: family, size: 30, underline: sideways),
            flow: sideways
                ? TextFlow.columnsFromRight
                : TextFlow.columnsFromLeft,
            sideways: sideways,
          );
          expect(
            await compare(fonts, document),
            lessThan(0.2),
            reason: '$text, $sideways',
          );
        }
      }
    });
  });

  testWidgets('a font for Japanese has other shapes for columns', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final fonts = LetterFonts(find: () async => const []);
      const chewy = CharStyle(family: 'Chewy', size: 72);
      expect(fonts.hasVertical(chewy, 'ー'), isFalse, reason: 'not there yet');
      await fonts.prepare(documentOf('ー', chewy));
      for (final c in 'ー「」、。っャ：'.split('')) {
        expect(fonts.hasVertical(chewy, c), isTrue, reason: c);
      }
      for (final c in '刺繍A'.split('')) {
        expect(fonts.hasVertical(chewy, c), isFalse, reason: c);
      }
      Future<Rect> box({required bool vertical}) async {
        final outline = (await fonts.outlines(chewy, {
          'ー',
        }, vertical: vertical)).glyphs['ー']!;
        final contours = flattenOutline(outline, P.new);
        return contours
            .expand((c) => c)
            .map((p) => Offset(p.x, p.y) & Size.zero)
            .reduce((a, b) => a.expandToInclude(b));
      }

      final across = await box(vertical: false);
      final down = await box(vertical: true);
      expect(across.width, greaterThan(5 * across.height));
      expect(down.height, greaterThan(5 * down.width));
    });
  });

  testWidgets('letters come from the font, or from the one for the rest', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final fonts = LetterFonts(find: () async => const []);
      const chewy = CharStyle(family: 'Chewy', size: 72);
      const noto = CharStyle(family: fallbackFamily, size: 72);
      final letters = {'A', '刺', ' ', '\u{1F9F5}'};
      final got = (await fonts.outlines(chewy, letters)).glyphs;
      final rest = (await fonts.outlines(noto, letters)).glyphs;
      expect(got['刺'], rest['刺']);
      expect(got['A'], isNot(rest['A']));
      expect(got[' '], isEmpty);
      expect(got.containsKey('\u{1F9F5}'), isFalse);

      // The large one is not fetched until it is needed.
      final fresh = LetterFonts(find: () async => const []);
      await fresh.prepare(documentOf('Abc', chewy));
      expect(fresh.previewFamily('Chewy'), isNot('Chewy'));
      expect(fresh.previewFamily(fallbackFamily), fallbackFamily);
      expect(await fresh.prepare(documentOf('刺', chewy)), isTrue);
      expect(await fresh.prepare(documentOf('刺', chewy)), isFalse);
      expect(fresh.previewFamily(fallbackFamily), isNot(fallbackFamily));
    });
  });

  testWidgets('a thicker letter grows all round, and its holes shrink', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final data = await rootBundle.load(
        'assets/fonts/Iceland/Iceland-Regular.ttf',
      );
      final font = FontFile(Uint8List.sublistView(data));
      final glyph = font.glyphFor('o'.codeUnitAt(0))!;
      List<Rect> boxes(double bolder) {
        final outline = font.outline(glyph, bolder: bolder);
        final out = <Rect>[];
        for (var i = 0; i < outline.length;) {
          final kind = outline[i++].toInt();
          for (var n = kind == 0 ? 1 : kind % 4; n > 0; n--, i += 2) {
            final here = Offset(outline[i], outline[i + 1]) & Size.zero;
            kind == 0
                ? out.add(here)
                : out.last = out.last.expandToInclude(here);
          }
        }
        return out..sort((a, b) => b.width.compareTo(a.width));
      }

      final [outer, hole] = boxes(0);
      final [thickOuter, thickHole] = boxes(40);
      expect(thickOuter.width, closeTo(outer.width + 40, 1));
      expect(thickOuter.height, closeTo(outer.height + 40, 1));
      expect(thickHole.width, closeTo(hole.width - 40, 1));
    });
  });

  test('the fonts in a file say what they are', () {
    List<FontFace> facesOf(String file) {
      final data = File('assets/fonts/$file.ttf').readAsBytesSync();
      return fontFaces(
        (offset, length) =>
            Uint8List.sublistView(data, offset, offset + length),
      );
    }

    final serif = facesOf('PT_Serif/PTSerif-BoldItalic').single;
    expect((serif.family, serif.weight, serif.italic), ('PT Serif', 700, true));
    final noto = facesOf('Noto_Sans_JP/NotoSansJP-Variable').single;
    expect((noto.family, noto.weights), (fallbackFamily, (100, 900)));
    expect(noto.nearestWeight(700), 700);
    expect(
      fontFaces((_, length) => throw RangeError('empty')),
      isEmpty,
      reason: 'not a font',
    );
  });

  test('PostScript outlines are read', () {
    List<int> index(List<List<int>> items) => [
      0, items.length, //
      if (items.isNotEmpty) ...[
        1,
        for (var i = 0, at = 1; i <= items.length; i++) ...[
          at,
          if (i < items.length)
            ...() {
              at += items[i].length;
              return const <int>[];
            }(),
        ],
        for (final item in items) ...item,
      ],
    ];
    int n(int v) => v + 139;
    // Down and back, which a subroutine draws.
    final subroutine = [n(-50), n(-100), 6 + 1, 11];
    final letters = index([
      [14],
      // A width, then: from 10,20 right 100, the subroutine, and a curve.
      [
        n(7), n(10), n(20), 21, n(100), 6, n(0 - 107), 29, //
        n(1), n(2), n(3), n(4), n(5), n(6), 8, 14,
      ],
    ]);
    final names = index([
      [0x41],
    ]);
    final strings = index(const []);
    final global = index([subroutine]);
    const topLength = 4;
    final before = 4 + names.length + (2 + 1 + 2 + topLength) + strings.length;
    final at = before + global.length;
    final data = Uint8List.fromList([
      1, 0, 4, 1, //
      ...names,
      ...index([
        [28, at >> 8, at & 0xFF, 17],
      ]),
      ...strings,
      ...global,
      ...letters,
    ]);
    final cff = CffOutlines(data);
    expect(cff.outline(0), isEmpty);
    expect(cff.outline(1), [
      0, 10, 20, //
      1, 110, 20,
      1, 110, -30,
      1, 10, -30,
      3, 11, -28, 14, -24, 19, -18,
      4,
    ]);
  });
}
