import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// How a paragraph sits between the margins. [fill] spreads the words of
/// every line but the last to reach both.
enum ParagraphAlign {
  left(TextAlign.left),
  center(TextAlign.center),
  right(TextAlign.right),
  fill(TextAlign.justify);

  const ParagraphAlign(this.textAlign);
  final TextAlign textAlign;
}

/// Which way the lines go. In columns an alignment to the left is one to the top,
/// and to the right, to the bottom.
enum TextFlow {
  across,

  /// Down, each line to the left of the one before, as in Japanese.
  columnsFromRight,

  /// Down, each line to the right of the one before.
  columnsFromLeft;

  bool get isDown => this != across;
}

/// The font for letters the chosen font doesn't have, which is above all for
/// Japanese. It comes with the program.
const fallbackFamily = 'Noto Sans JP';

/// The look of one character.
@immutable
class CharStyle {
  const CharStyle({
    required this.family,
    required this.size,
    this.bold = false,
    this.italic = false,
    this.underline = false,
  });

  final String family;

  /// In points: 72 points are an inch, 25.4 mm, from the top of the font's
  /// tallest letters to the bottom of its lowest.
  final double size;
  final bool bold;
  final bool italic;
  final bool underline;

  CharStyle copyWith({
    String? family,
    double? size,
    bool? bold,
    bool? italic,
    bool? underline,
  }) => CharStyle(
    family: family ?? this.family,
    size: size ?? this.size,
    bold: bold ?? this.bold,
    italic: italic ?? this.italic,
    underline: underline ?? this.underline,
  );

  @override
  bool operator ==(Object other) =>
      other is CharStyle &&
      other.family == family &&
      other.size == size &&
      other.bold == bold &&
      other.italic == italic &&
      other.underline == underline;

  @override
  int get hashCode => Object.hash(family, size, bold, italic, underline);

  @override
  String toString() =>
      'CharStyle($family, $size${bold ? ', bold' : ''}'
      '${italic ? ', italic' : ''}${underline ? ', underline' : ''})';
}

/// A piece of a document: text with a style for each of its UTF-16 code
/// units, and an alignment for each paragraph it has a part of.
@immutable
class Fragment {
  Fragment(this.text, this.styles, this.aligns)
    : assert(text.length == styles.length),
      assert(aligns.length == '\n'.allMatches(text).length + 1);

  final String text;
  final List<CharStyle> styles;
  final List<ParagraphAlign> aligns;
}

/// The text being edited. Paragraphs are separated by '\n'; each has its
/// own alignment, and each character its own style.
class Document {
  Document({
    required this.text,
    required List<CharStyle> styles,
    required List<ParagraphAlign> aligns,
    this.flow = TextFlow.across,
    this.sideways = false,
  }) : styles = List.unmodifiable(styles),
       aligns = List.unmodifiable(aligns) {
    assert(text.length == styles.length);
    assert(aligns.length == '\n'.allMatches(text).length + 1);
  }

  Document.empty({this.flow = TextFlow.across, this.sideways = false})
    : text = '',
      styles = const [],
      aligns = const [ParagraphAlign.left];

  final String text;
  final List<CharStyle> styles;
  final List<ParagraphAlign> aligns;
  final TextFlow flow;

  /// Whether western letters lie on their side in columns, instead of standing
  /// one under the other.
  final bool sideways;

  int get length => text.length;

  /// Each paragraph's first code unit, and the one after its last (where
  /// its '\n' is, if it has one).
  List<(int start, int end)> get paragraphs {
    final out = <(int, int)>[];
    var start = 0;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x0A) {
        out.add((start, i));
        start = i + 1;
      }
    }
    out.add((start, text.length));
    return out;
  }

  /// The stretches of one style between [start] and [end].
  Iterable<(int from, int to)> runs(int start, int end) sync* {
    var from = start;
    for (var i = start + 1; i <= end; i++) {
      if (i == end || styles[i] != styles[from]) {
        yield (from, i);
        from = i;
      }
    }
  }

  /// The paragraph [offset] is in.
  int paragraphAt(int offset) {
    var n = 0;
    for (var i = 0; i < offset && i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x0A) n++;
    }
    return n;
  }

  Fragment slice(int start, int end) {
    final first = paragraphAt(start);
    final last = paragraphAt(end);
    return Fragment(
      text.substring(start, end),
      styles.sublist(start, end),
      aligns.sublist(first, last + 1),
    );
  }

  /// [start] to [end] replaced by [insert]. The paragraph the change starts
  /// in keeps its alignment; the paragraphs [insert] makes take theirs from
  /// it, if it has them, or else from that one.
  Document replace(int start, int end, Fragment insert) {
    assert(0 <= start && start <= end && end <= length);
    final first = paragraphAt(start);
    final removed = '\n'.allMatches(text.substring(start, end)).length;
    final added = insert.aligns.length - 1;
    return Document(
      text: text.replaceRange(start, end, insert.text),
      styles: [
        ...styles.sublist(0, start),
        ...insert.styles,
        ...styles.sublist(end),
      ],
      aligns: [
        ...aligns.sublist(0, first + 1),
        for (var i = 1; i <= added; i++) insert.aligns[i],
        ...aligns.sublist(first + removed + 1),
      ],
      flow: flow,
      sideways: sideways,
    );
  }

  Document restyle(int start, int end, CharStyle Function(CharStyle) change) {
    if (start == end) return this;
    return Document(
      text: text,
      styles: [
        ...styles.sublist(0, start),
        for (var i = start; i < end; i++) change(styles[i]),
        ...styles.sublist(end),
      ],
      aligns: aligns,
      flow: flow,
      sideways: sideways,
    );
  }

  Document flowing(TextFlow flow, {required bool sideways}) => Document(
    text: text,
    styles: styles,
    aligns: aligns,
    flow: flow,
    sideways: sideways,
  );

  /// Every paragraph from the one [start] is in to the one [end] is in.
  Document realign(int start, int end, ParagraphAlign align) {
    final first = paragraphAt(start);
    final last = paragraphAt(end);
    return Document(
      text: text,
      styles: styles,
      aligns: [
        for (var i = 0; i < aligns.length; i++)
          i >= first && i <= last ? align : aligns[i],
      ],
      flow: flow,
      sideways: sideways,
    );
  }
}
