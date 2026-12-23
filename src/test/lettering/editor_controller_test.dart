import 'package:embroidery_communicator/domain/lettering/document.dart';
import 'package:embroidery_communicator/state/lettering_editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const plain = CharStyle(family: 'Arial', size: 72);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? clipboard;
  setUp(() {
    clipboard = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String?;
          } else if (call.method == 'Clipboard.getData') {
            return {'text': clipboard};
          }
          return null;
        });
  });

  test('typing, deleting, undo and redo', () {
    final c = EditorController(style: plain)
      ..insertText('Hello')
      ..moveHorizontally(-1)
      ..deleteBackward();
    expect(c.document.text, 'Helo');
    expect(c.selection.baseOffset, 3);
    c.undo();
    expect(c.document.text, 'Hello');
    c.redo();
    expect(c.document.text, 'Helo');
  });

  test(
    'a format change with nothing selected applies to what is typed next',
    () {
      final c = EditorController(style: plain)..insertText('a');
      c.applyStyle((s) => s.copyWith(bold: true));
      expect(c.style.bold, isTrue);
      c.insertText('b');
      expect(c.document.styles.map((s) => s.bold), [false, true]);
      c.insertText('c');
      expect(
        c.document.styles.last.bold,
        isTrue,
        reason: 'typing goes on in the style before it',
      );
    },
  );

  test('a format change applies to the selection', () {
    final c = EditorController(style: plain)..insertText('abc');
    c.select(const TextSelection(baseOffset: 1, extentOffset: 3));
    c.applyStyle((s) => s.copyWith(underline: true, family: 'Times'));
    expect(c.document.styles.map((s) => s.underline), [false, true, true]);
    expect(c.document.styles[2].family, 'Times');
  });

  test('alignment is per paragraph', () {
    final c = EditorController(style: plain)..insertText('one\ntwo');
    c.setAlign(ParagraphAlign.right);
    expect(c.document.aligns, [ParagraphAlign.left, ParagraphAlign.right]);
    c.selectAll();
    c.setAlign(ParagraphAlign.fill);
    expect(c.document.aligns, [ParagraphAlign.fill, ParagraphAlign.fill]);
  });

  test('every size scaled, and what is typed next', () {
    final c = EditorController(style: plain)..insertText('ab');
    c.select(const TextSelection(baseOffset: 0, extentOffset: 1));
    c.applyStyle((s) => s.copyWith(size: 20));
    c.scaleAll(1.1);
    expect(c.document.styles.map((s) => s.size), [22, 79]);
    c.moveTo(2);
    c.insertText('c');
    expect(c.document.styles.last.size, 79);
  });

  test('dragging the selection moves it, or with Option copies it', () {
    final c = EditorController(style: plain)..insertText('one two three');
    c.select(const TextSelection(baseOffset: 4, extentOffset: 8)); // "two "
    c.moveSelectionTo(13);
    expect(c.document.text, 'one threetwo ');
    expect(c.selection, const TextSelection(baseOffset: 9, extentOffset: 13));
    c.moveSelectionTo(0, copy: true);
    expect(c.document.text, 'two one threetwo ');
  });

  test('a drop inside the selection does nothing', () {
    final c = EditorController(style: plain)..insertText('abcdef');
    c.select(const TextSelection(baseOffset: 1, extentOffset: 4));
    c.moveSelectionTo(2);
    expect(c.document.text, 'abcdef');
  });

  test(
    'copy and paste keep the styles while the clipboard holds the text',
    () async {
      final c = EditorController(style: plain)..insertText('ab');
      c.selectAll();
      c.applyStyle((s) => s.copyWith(italic: true));
      await c.copy();
      expect(clipboard, 'ab');
      c.moveTo(2);
      c.applyStyle((s) => s.copyWith(italic: false));
      await c.paste();
      expect(c.document.text, 'abab');
      expect(c.document.styles.map((s) => s.italic), [true, true, true, true]);

      clipboard = 'xy';
      c.moveTo(0);
      await c.paste();
      expect(c.document.text, 'xyabab');
    },
  );
}
