import 'package:embroidery_communicator/ui/lettering/rich_editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Types [text] as a computer does: the editor leaves each key to the input
/// method, which sends the text back. A new line is the return key, which
/// the editor handles itself.
Future<void> typeText(WidgetTester tester, String text) async {
  for (final c in text.split('')) {
    if (c == '\n') {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      continue;
    }
    final handled = await tester.sendKeyEvent(
      LogicalKeyboardKey.keyA,
      character: c,
    );
    expect(handled, isFalse, reason: 'the key is left to the input method');
    inputMethodSends(tester, c);
  }
  await tester.pump();
}

/// What an input method sends: [text] in place of what it is composing, or
/// else of the selection, and still composing it if [composing].
void inputMethodSends(
  WidgetTester tester,
  String text, {
  bool composing = false,
}) {
  final editor = tester.state<RichEditorState>(find.byType(RichEditor));
  final value = editor.currentTextEditingValue;
  final range = value.composing.isValid && !value.composing.isCollapsed
      ? value.composing
      : TextRange(start: value.selection.start, end: value.selection.end);
  final end = range.start + text.length;
  editor.updateEditingValueWithDeltas([
    TextEditingDeltaReplacement(
      oldText: value.text,
      replacementText: text,
      replacedRange: range,
      selection: TextSelection.collapsed(offset: end),
      composing: composing
          ? TextRange(start: range.start, end: end)
          : TextRange.empty,
    ),
  ]);
}
