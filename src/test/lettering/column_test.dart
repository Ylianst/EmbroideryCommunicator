import 'package:embroidery_communicator/domain/lettering/document.dart';
import 'package:embroidery_communicator/state/lettering_editor.dart';
import 'package:embroidery_communicator/ui/lettering/column_layout.dart';
import 'package:embroidery_communicator/ui/lettering/rich_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'block_fonts.dart';

// In tests every letter is a square as wide as the size.
const style = CharStyle(family: 'Arial', size: 10);

ColumnLayout layoutOf(
  String text, {
  double height = 50,
  TextFlow flow = TextFlow.columnsFromRight,
  bool sideways = false,
  ParagraphAlign align = ParagraphAlign.left,
  CharStyle style = style,
}) => ColumnLayout(
  Document(
    text: text,
    styles: List.filled(text.length, style),
    aligns: List.filled('\n'.allMatches(text).length + 1, align),
    flow: flow,
    sideways: sideways,
  ),
  height,
  BlockFonts().textStyle,
  hasVertical: (_, _) => false,
);

/// The text of each column.
List<String> columnsOf(ColumnLayout layout) => [
  for (final c in layout.columns)
    layout.document.text.substring(c.start, c.end),
];

void main() {
  test('columns go to the left, or to the right', () {
    final left = layoutOf('ab\ncd');
    expect(left.width, 20);
    expect(left.columns.map((c) => c.left), [10, 0]);
    expect(left.columns.first.letters.map((l) => l.top), [0, 10]);
    final right = layoutOf('ab\ncd', flow: TextFlow.columnsFromLeft);
    expect(right.columns.map((c) => c.left), [0, 10]);
  });

  test(
    'Japanese goes on in the next column anywhere, but not with a comma',
    () {
      expect(columnsOf(layoutOf('刺繍をする人たち')), ['刺繍をする', '人たち']);
      expect(columnsOf(layoutOf('刺繍をする、人')), ['刺繍をす', 'る、人']);
      expect(columnsOf(layoutOf('刺繍をす「る」')), ['刺繍をす', '「る」']);
      expect(layoutOf('刺繍をする人たち').splitWord, isNull);
    },
  );

  test('western words stay whole if they can', () {
    expect(columnsOf(layoutOf('ab cde f')), ['ab ', 'cde f']);
    // The space hangs over the end.
    expect(columnsOf(layoutOf('abcde fg')), ['abcde ', 'fg']);
    expect(columnsOf(layoutOf('abcdefg')), ['abcde', 'fg']);
    expect(layoutOf('abcdefg').splitWord, 'abcdefg');
    expect(layoutOf('ab cde f').splitWord, isNull);
  });

  test('letters stand upright, or lie on their side among Japanese ones', () {
    List<bool> turned(ColumnLayout l) => [
      for (final c in l.columns)
        for (final letter in c.letters) letter.turned,
    ];
    expect(turned(layoutOf('あA(ー')), [false, false, true, true]);
    expect(turned(layoutOf('あA(ー', sideways: true)), [false, true, true, true]);
    // On its side, what was up is to the right, and what was right is down.
    final letter = layoutOf('A', sideways: true).columns.first.letters.first;
    final origin = letter.place(0, 0);
    expect(letter.place(0, 5) - origin, const Offset(5, 0));
    expect(letter.place(5, 0) - origin, const Offset(0, 5));
  });

  test('columns are aligned to the top, middle and bottom, or filled', () {
    List<double> tops(ParagraphAlign align, String text) => [
      for (final l in layoutOf(text, align: align).columns.first.letters) l.top,
    ];
    expect(tops(ParagraphAlign.left, 'ab'), [0, 10]);
    expect(tops(ParagraphAlign.center, 'ab'), [15, 25]);
    expect(tops(ParagraphAlign.right, 'ab'), [30, 40]);
    expect(tops(ParagraphAlign.fill, 'ab'), [0, 10], reason: 'the last one');
    // Between words, or in Japanese between the letters.
    final words = tops(ParagraphAlign.fill, 'a b cde');
    expect((words[0], words[2]), (0, 40));
    expect(tops(ParagraphAlign.fill, 'ああああ、、'), [0, 20, 40]);
  });

  test('the place clicked is the place the caret is', () {
    for (final flow in [TextFlow.columnsFromRight, TextFlow.columnsFromLeft]) {
      final layout = layoutOf('刺繍をする人\n\nab', flow: flow);
      for (var i = 0; i <= layout.document.length; i++) {
        final caret = layout.caretRect(i);
        expect(caret.width, greaterThan(caret.height));
        expect(layout.offsetAt(caret.center), i, reason: '$flow, $i');
      }
      expect(layout.offsetAt(const Offset(-99, 99)), inInclusiveRange(0, 10));
    }
  });

  test('what is chosen is shaded a column at a time', () {
    final rects = layoutOf('abcdefg').selectionRects(3, 6);
    expect(rects, [
      const Rect.fromLTRB(10, 30, 20, 50),
      const Rect.fromLTRB(0, 0, 10, 10),
    ]);
  });

  test('an underline is to the right, or under letters on their side', () {
    final underlined = style.copyWith(underline: true);
    final upright = layoutOf('ab c', style: underlined);
    final beside = upright.underlines.single;
    expect((beside.rect.top, beside.rect.bottom), (0, 35));
    expect(beside.rect.left, greaterThan(10), reason: 'past the letters');
    final sideways = layoutOf('ab', style: underlined, sideways: true);
    expect(sideways.underlines.single.rect.right, lessThan(1));
  });

  group('the arrows', () {
    late EditorController controller;

    Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }

    Future<void> start(WidgetTester tester, TextFlow flow) async {
      tester.view.physicalSize = const Size(600, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      controller = EditorController(style: style.copyWith(size: 40))
        ..insertText('abc\ndefg')
        ..setFlow(flow);
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RichEditor(
              controller: controller,
              focusNode: focus,
              textStyle: BlockFonts().textStyle,
              hasVertical: (_, _) => false,
            ),
          ),
        ),
      );
      focus.requestFocus();
      controller.select(const TextSelection.collapsed(offset: 1));
      await tester.pump();
    }

    for (final (flow, next, before) in [
      (
        TextFlow.columnsFromRight,
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.arrowRight,
      ),
      (
        TextFlow.columnsFromLeft,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.arrowLeft,
      ),
    ]) {
      testWidgets('go as they point, with ${flow.name}', (tester) async {
        await start(tester, flow);
        int at() => controller.selection.extentOffset;
        await press(tester, LogicalKeyboardKey.arrowDown);
        expect(at(), 2);
        await press(tester, next);
        expect(at(), 6, reason: 'as far down the next column');
        await press(tester, LogicalKeyboardKey.arrowUp);
        expect(at(), 5);
        await press(tester, before);
        expect(at(), 1);
        await press(tester, before);
        expect(at(), 0);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('text that runs out at the side is scrolled to', (
      tester,
    ) async {
      await start(tester, TextFlow.columnsFromRight);
      ScrollPosition position() =>
          tester.state<ScrollableState>(find.byType(Scrollable)).position;
      expect(position().maxScrollExtent, 0);
      controller.insertText('x\n' * 30);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(position().axis, Axis.horizontal);
      expect(position().maxScrollExtent, greaterThan(500));
      controller.select(const TextSelection.collapsed(offset: 0));
      await tester.pump();
      await tester.pump();
      expect(position().pixels, greaterThan(500), reason: 'at the right');
      controller.setFlow(TextFlow.across);
      await tester.pump();
      await tester.pump();
      expect(position().axis, Axis.vertical);
      expect(position().pixels, lessThan(30));
      controller.undo();
      expect(controller.document.flow, TextFlow.columnsFromRight);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
