import 'package:embroidery_communicator/domain/lettering/document.dart';
import 'package:embroidery_communicator/state/lettering_editor.dart';
import 'package:embroidery_communicator/ui/lettering/rich_editor.dart';
import 'package:embroidery_communicator/ui/lettering/text_shapes.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'block_fonts.dart';
import 'input_method.dart';

// In tests every letter is a square as wide as the size, so at 72 points
// letter n of the first line is from 72n to 72(n + 1).
const style = CharStyle(family: 'Arial', size: 72);
const pad = RichEditorState.padding;

void main() {
  late EditorController controller;
  late FocusNode focus;

  Future<Offset> start(WidgetTester tester, String text) async {
    tester.view.physicalSize = const Size(1200, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    controller = EditorController(style: style)..insertText(text);
    focus = FocusNode();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RichEditor(
            controller: controller,
            focusNode: focus,
            textStyle: BlockFonts().textStyle,
            hasVertical: BlockFonts().hasVertical,
          ),
        ),
      ),
    );
    return tester.getTopLeft(find.byType(RichEditor)) + const Offset(pad, pad);
  }

  Offset letter(Offset origin, int n) => origin + Offset(72.0 * n + 36, 36);

  testWidgets('a click puts the caret, a double click selects a word', (
    tester,
  ) async {
    final o = await start(tester, 'one two');
    await tester.tapAt(letter(o, 1) + const Offset(20, 0));
    await tester.pump(const Duration(seconds: 1));
    expect(controller.selection, const TextSelection.collapsed(offset: 2));
    await tester.tapAt(letter(o, 5));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(letter(o, 5));
    await tester.pump();
    expect(
      controller.selection,
      const TextSelection(baseOffset: 4, extentOffset: 7),
    );
  });

  testWidgets('dragging the selection moves it', (tester) async {
    final o = await start(tester, 'one two');
    controller.select(const TextSelection(baseOffset: 4, extentOffset: 7));
    await tester.pump();
    final gesture = await tester.startGesture(
      letter(o, 5),
      kind: PointerDeviceKind.mouse,
    );
    for (var x = 5; x >= 0; x--) {
      await gesture.moveTo(letter(o, x) - const Offset(30, 0));
      await tester.pump();
    }
    await gesture.up();
    await tester.pump();
    expect(controller.document.text, 'twoone ');
    expect(
      controller.selection,
      const TextSelection(baseOffset: 0, extentOffset: 3),
    );
  });

  testWidgets('dragging elsewhere selects, and typing replaces it', (
    tester,
  ) async {
    final o = await start(tester, 'abcdef');
    final gesture = await tester.startGesture(
      letter(o, 1) - const Offset(30, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(seconds: 1));
    await gesture.moveTo(letter(o, 3) + const Offset(30, 0));
    await gesture.up();
    await tester.pump();
    expect(
      controller.selection,
      const TextSelection(baseOffset: 1, extentOffset: 4),
    );
    await typeText(tester, 'X');
    expect(controller.document.text, 'aXef');
  });

  testWidgets('an underline is a shape of its own, under the letters', (
    tester,
  ) async {
    final doc = Document.empty()
        .replace(
          0,
          0,
          Fragment('ab c', List.filled(4, style), [ParagraphAlign.left]),
        )
        .restyle(0, 4, (s) => s.copyWith(underline: true));
    final shapes = (await tester.runAsync(
      () => textShapes(doc, 1000, BlockFonts()),
    ))!.shapes;
    expect(shapes, hasLength(4), reason: 'three letters and an underline');
    final underline = shapes.last.single;
    final xs = underline.map((p) => p.x);
    // From the first letter to the end of the last, the space included.
    expect(xs.reduce((a, b) => a < b ? a : b), closeTo(0, 0.01));
    expect(
      xs.reduce((a, b) => a > b ? a : b),
      closeTo(4 * 72 * unitsPerPoint, 0.01),
    );
  });

  testWidgets('every shape says which line it is in', (tester) async {
    final doc = Document.empty()
        .replace(
          0,
          0,
          Fragment(
            'ab cd\ne',
            List.filled(7, style),
            List.filled(2, ParagraphAlign.left),
          ),
        )
        .restyle(0, 5, (s) => s.copyWith(underline: true));
    // As wide as three letters.
    final places = (await tester.runAsync(
      () => textShapes(doc, 3.5 * 72, BlockFonts()),
    ))!.places;
    expect(
      [for (final p in places) (p.line, p.underline)],
      [
        (0, false),
        (0, false),
        (1, false),
        (1, false),
        (0, true),
        (1, true),
        (2, false),
      ],
    );
  });

  testWidgets(
    'the editor opens the input method and keeps it told of the text',
    (tester) async {
      await start(tester, 'one');
      focus.requestFocus();
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isTrue);
      expect(tester.testTextInput.setClientArgs!['enableDeltaModel'], isTrue);
      await typeText(tester, ' two');
      expect(controller.document.text, 'one two');
      controller.selectAll();
      await tester.pump();
      final told = tester.testTextInput.editingState!;
      expect(told['text'], 'one two');
      expect((told['selectionBase'], told['selectionExtent']), (0, 7));
      focus.unfocus();
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isFalse);
    },
  );

  testWidgets('Japanese is composed, chosen and undone as one', (tester) async {
    await start(tester, 'ab');
    focus.requestFocus();
    await tester.pump();
    controller.applyStyle((s) => s.copyWith(bold: true));

    // Typing "kanji": the input method shows kana as they are typed...
    inputMethodSends(tester, 'k', composing: true);
    inputMethodSends(tester, 'か', composing: true);
    inputMethodSends(tester, 'かんじ', composing: true);
    await tester.pump();
    expect(controller.document.text, 'abかんじ');
    expect(controller.composing, const TextRange(start: 2, end: 5));

    // ...and while it composes, the keys are all its own.
    for (final key in [
      LogicalKeyboardKey.backspace,
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.arrowLeft,
    ]) {
      expect(await tester.sendKeyEvent(key), isFalse);
    }
    expect(controller.document.text, 'abかんじ');

    // Space turns them into kanji, and return chooses those.
    inputMethodSends(tester, '漢字');
    await tester.pump();
    expect(controller.document.text, 'ab漢字');
    expect(controller.isComposing, isFalse);
    expect(controller.selection, const TextSelection.collapsed(offset: 4));
    expect(
      controller.document.styles.sublist(2).every((s) => s.bold),
      isTrue,
      reason: 'bold, as chosen before',
    );
    expect(controller.document.styles.first.bold, isFalse);

    controller.undo();
    expect(controller.document.text, 'ab');
  });

  testWidgets('a click ends the composing, keeping the text', (tester) async {
    final o = await start(tester, 'ab');
    focus.requestFocus();
    await tester.pump();
    inputMethodSends(tester, 'に', composing: true);
    await tester.pump();
    expect(controller.isComposing, isTrue);
    await tester.tapAt(letter(o, 0) - const Offset(30, 0));
    await tester.pump(const Duration(seconds: 1));
    expect(controller.document.text, 'abに');
    expect(controller.isComposing, isFalse);
    // And the input method is told it has nothing left to compose.
    final told = tester.testTextInput.editingState!;
    expect(
      (told['text'], told['composingBase'], told['selectionBase']),
      ('abに', -1, 0),
    );
  });
}
