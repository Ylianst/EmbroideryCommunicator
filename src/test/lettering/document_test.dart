import 'package:embroidery_communicator/domain/lettering/document.dart';
import 'package:flutter_test/flutter_test.dart';

const plain = CharStyle(family: 'Arial', size: 72);
const bold = CharStyle(family: 'Arial', size: 72, bold: true);

Fragment text(
  String s, [
  CharStyle style = plain,
  ParagraphAlign align = ParagraphAlign.left,
]) => Fragment(
  s,
  List.filled(s.length, style),
  List.filled('\n'.allMatches(s).length + 1, align),
);

void main() {
  test('typing makes paragraphs that take the alignment of the one split', () {
    var doc = Document.empty().replace(0, 0, text('one'));
    doc = doc.realign(0, 0, ParagraphAlign.center);
    doc = doc.replace(3, 3, text('\ntwo'));
    expect(doc.text, 'one\ntwo');
    expect(doc.aligns, [ParagraphAlign.center, ParagraphAlign.left]);
    expect(doc.paragraphs, [(0, 3), (4, 7)]);
  });

  test('deleting a paragraph break keeps the first paragraph\'s alignment', () {
    var doc = Document.empty().replace(0, 0, text('one\ntwo\nthree'));
    doc = doc.realign(4, 4, ParagraphAlign.right);
    doc = doc.replace(3, 4, text(''));
    expect(doc.text, 'onetwo\nthree');
    expect(doc.aligns, [ParagraphAlign.left, ParagraphAlign.left]);
  });

  test('restyle changes only the range', () {
    final doc = Document.empty()
        .replace(0, 0, text('abcd'))
        .restyle(1, 3, (s) => s.copyWith(bold: true));
    expect(doc.styles, [plain, bold, bold, plain]);
  });

  test('a slice keeps styles and alignments, and pastes back the same', () {
    var doc = Document.empty().replace(0, 0, text('ab\ncd'));
    doc = doc
        .restyle(0, 2, (s) => s.copyWith(bold: true))
        .realign(3, 3, ParagraphAlign.fill);
    final piece = doc.slice(1, 4);
    expect(piece.text, 'b\nc');
    expect(piece.styles, [bold, plain, plain]);
    expect(piece.aligns, [ParagraphAlign.left, ParagraphAlign.fill]);
    final again = Document.empty().replace(0, 0, piece);
    expect(again.text, 'b\nc');
    expect(again.aligns, [ParagraphAlign.left, ParagraphAlign.fill]);
  });
}
