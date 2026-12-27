import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../domain/lettering/document.dart';
import '../../domain/lettering/vertical.dart';
import 'document_layout.dart';

/// Whether the font that draws a character in a style has another shape of it
/// for columns.
typedef HasVertical = bool Function(CharStyle style, String character);

/// A character in a column, with whatever accents go on it.
class ColumnLetter {
  ColumnLetter._(
    this.start,
    this.end,
    this.text,
    this.style,
    this.painter, {
    required this.turned,
    required this.vertical,
  }) : advance = turned || painter.width == 0
           ? painter.width
           : text.trim().isEmpty && text != '\u3000'
           ? style.size / 2
           : style.size;

  final int start;
  final int end;
  final String text;
  final CharStyle style;
  final TextPainter painter;

  /// Whether it lies on its side, its top to the right.
  final bool turned;

  /// Whether it has the shape its font keeps for columns.
  final bool vertical;

  /// How much of the column it takes.
  double advance;
  double top = 0;

  /// Where the middle of its column is, from the left.
  double middle = 0;

  bool get isBlank => text.trim().isEmpty;
  double get bottom => top + advance;

  /// Letters stand in a square of their size, the baseline this far down it.
  /// That is how those for Japanese are made, and others fit it too.
  static const _baseline = 0.88;

  /// Points and commas are at the top right of their square in a column. If the
  /// font has no shapes for that, they are moved there.
  late final double _raise = !vertical && !turned && '、。，．'.contains(text)
      ? 0.6 * style.size
      : 0;

  /// Where a point of the letter is, [x] to the right along its baseline and
  /// [y] up from it.
  Offset place(double x, double y) => turned
      ? Offset(middle - (_baseline - 0.5) * style.size + y, top + x)
      : Offset(
          middle - painter.width / 2 + x + _raise,
          top + _baseline * style.size - y - _raise,
        );

  void paint(Canvas canvas) {
    if (isBlank) return;
    final ascent = painter.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    canvas.save();
    final origin = place(0, 0);
    canvas.translate(origin.dx, origin.dy);
    if (turned) canvas.rotate(math.pi / 2);
    painter.paint(canvas, Offset(0, -ascent));
    canvas.restore();
  }
}

/// A line of text that goes down.
class TextColumn {
  TextColumn._(this.start, this.end, this.letters, {required this.isLast});

  /// Its first code unit in the document, and the one after its last.
  final int start;
  final int end;
  final List<ColumnLetter> letters;

  /// Whether its paragraph ends with it.
  final bool isLast;
  double left = 0;
  double width = 0;

  /// Where its first letter goes, or would.
  double top = 0;

  double get right => left + width;
  double get middle => left + width / 2;
  double get bottom => letters.isEmpty ? top : letters.last.bottom;
}

/// The document in columns, each [height] high at most, which go on to the left
/// or the right. An alignment to the left is here one to the top.
class ColumnLayout extends TextLayout {
  ColumnLayout(
    super.document,
    this.height,
    TextStyle Function(CharStyle) textStyle, {
    required HasVertical hasVertical,
    CharStyle? emptyStyle,
  }) {
    TextPainter painterOf(String text, CharStyle style, bool vertical) {
      final look = textStyle(style);
      return TextPainter(
        text: TextSpan(
          text: text,
          style: look.copyWith(
            decoration: TextDecoration.none,
            fontFeatures: [
              ...?look.fontFeatures,
              if (vertical) const FontFeature.enable('vert'),
            ],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
    }

    for (final (p, (start, end)) in document.paragraphs.indexed) {
      if (start == end) {
        final style = start > 0
            ? document.styles[start - 1]
            : start < document.length
            ? document.styles[start]
            : emptyStyle!;
        columns.add(
          TextColumn._(start, end, const [], isLast: true)
            ..width = painterOf('\u200B', style, false).height
            ..top = switch (document.aligns[p]) {
              ParagraphAlign.left || ParagraphAlign.fill => 0,
              ParagraphAlign.center => height / 2,
              ParagraphAlign.right => height,
            },
        );
        continue;
      }
      final letters = <ColumnLetter>[];
      var at = start;
      for (final text in document.text.substring(start, end).characters) {
        final style = document.styles[at];
        final rune = text.runes.first;
        final onSide = document.sideways && !standsUpright(rune);
        final vertical = !onSide && hasVertical(style, text);
        final turned = onSide || !vertical && turnsInColumns(rune);
        letters.add(
          ColumnLetter._(
            at,
            at += text.length,
            text,
            style,
            painterOf(text, style, vertical),
            turned: turned,
            vertical: vertical,
          ),
        );
      }
      _kern(letters, (text, style) => painterOf(text, style, false));
      _break(letters, document.aligns[p], end);
    }

    width = columns.fold(0.0, (sum, c) => sum + c.width);
    final leftward = document.flow == TextFlow.columnsFromRight;
    var x = leftward ? width : 0.0;
    for (final c in columns) {
      if (leftward) x -= c.width;
      c.left = x;
      if (!leftward) x += c.width;
      for (final letter in c.letters) {
        letter.middle = c.middle;
      }
    }
  }

  /// Letters on their side are as close as they are across the page.
  static void _kern(
    List<ColumnLetter> letters,
    TextPainter Function(String, CharStyle) painterOf,
  ) {
    var from = 0;
    while (from < letters.length) {
      var to = from + 1;
      while (to < letters.length &&
          letters[from].turned &&
          letters[to].turned &&
          letters[to].style == letters[from].style) {
        to++;
      }
      if (to - from > 1) {
        final run = letters.sublist(from, to);
        final first = run.first.start;
        final painter = painterOf(
          run.map((l) => l.text).join(),
          run.first.style,
        );
        for (final letter in run) {
          final boxes = painter.getBoxesForSelection(
            TextSelection(
              baseOffset: letter.start - first,
              extentOffset: letter.end - first,
            ),
          );
          if (boxes.isNotEmpty) {
            letter.advance = boxes.last.right - boxes.first.left;
          }
        }
        painter.dispose();
      }
      from = to;
    }
  }

  /// Puts the [letters] of a paragraph into columns.
  void _break(List<ColumnLetter> letters, ParagraphAlign align, int end) {
    var from = 0;
    while (from < letters.length) {
      var used = 0.0;
      var to = from;
      int? place;
      while (to < letters.length) {
        final letter = letters[to];
        // Spaces may hang over the end.
        if (letter.text != ' ' &&
            to > from &&
            used + letter.advance > height + 0.01) {
          break;
        }
        used += letter.advance;
        to++;
        if (to < letters.length &&
            letters[to].text != ' ' &&
            (letter.isBlank ||
                !letters[to].isBlank &&
                    mayBreakBetween(letter.text, letters[to].text))) {
          place = to;
        }
      }
      if (to < letters.length) to = place ?? to;
      final last = to == letters.length;
      final line = letters.sublist(from, to);
      final column = TextColumn._(
        line.first.start,
        last ? end : letters[to].start,
        line,
        isLast: last,
      )..width = line.map((l) => l.painter.height).reduce(math.max);

      var shown = line.length;
      while (shown > 0 && line[shown - 1].isBlank) {
        shown--;
      }
      final room =
          height - line.take(shown).fold(0.0, (sum, l) => sum + l.advance);
      if (align == ParagraphAlign.fill && !last && room > 0 && shown > 1) {
        // Between the words, or if there is just one, or none, the letters.
        final gaps = [
          for (final l in line.take(shown))
            if (l.isBlank) l,
        ];
        final wider = gaps.isEmpty ? line.sublist(0, shown - 1) : gaps;
        for (final l in wider) {
          l.advance += room / wider.length;
        }
      }
      column.top = switch (align) {
        ParagraphAlign.left || ParagraphAlign.fill => 0.0,
        ParagraphAlign.center => math.max(0, room / 2),
        ParagraphAlign.right => math.max(0, room),
      };
      var y = column.top;
      for (final l in line) {
        l.top = y;
        y += l.advance;
      }
      columns.add(column);
      from = to;
    }
  }

  /// In reading order.
  final List<TextColumn> columns = [];
  @override
  late final double width;
  @override
  final double height;

  @override
  bool get isDown => true;

  TextColumn _columnOf(int offset) => columns.firstWhere(
    (c) => offset < c.end || offset == c.end && c.isLast,
    orElse: () => columns.last,
  );

  @override
  (int, int) lineAt(int offset) {
    final c = _columnOf(offset);
    return (c.start, c.end);
  }

  @override
  int offsetAt(Offset point) {
    double away(TextColumn c) =>
        math.max(0, math.max(c.left - point.dx, point.dx - c.right));
    final c = columns.reduce((a, b) => away(b) < away(a) ? b : a);
    for (final l in c.letters) {
      if (point.dy < l.top + l.advance / 2) return l.start;
    }
    // Past the end of a column that goes on in another is before the space
    // there.
    if (!c.isLast && c.letters.last.isBlank) return c.letters.last.start;
    return c.end;
  }

  /// The caret lies across the column.
  @override
  Rect caretRect(int offset) {
    final c = _columnOf(offset);
    var y = c.bottom;
    var size = c.letters.isEmpty ? c.width * 0.8 : c.letters.last.style.size;
    for (final l in c.letters) {
      if (l.end > offset) {
        y = l.top;
        size = l.style.size;
        break;
      }
    }
    return Rect.fromLTWH(c.middle - size / 2, y, size, 1.5);
  }

  @override
  List<Rect> selectionRects(int start, int end) => [
    for (final c in columns)
      if (c.end >= start && c.start <= end) ...[
        if (c.letters.where((l) => l.end > start && l.start < end).toList()
            case [final first, ...] && [..., final last])
          Rect.fromLTRB(c.left, first.top, c.right, last.bottom),
        // The paragraph's end is chosen too: show it as a little space.
        if (c.isLast &&
            end > c.end &&
            start <= c.end &&
            c.end < document.length)
          Rect.fromLTWH(c.left, c.bottom, c.width, 8),
      ],
  ];

  @override
  int lineMove(int offset, double along, {required bool forward}) {
    final n = columns.indexOf(_columnOf(offset)) + (forward ? 1 : -1);
    if (n < 0) return 0;
    if (n >= columns.length) return document.length;
    final c = columns[n];
    final to = offsetAt(Offset(c.middle, along));
    // Past its last letter is where the next column begins.
    return to >= c.end && !c.isLast ? c.letters.last.start : to;
  }

  /// The lines beside underlined text: to the right of a column, as is done in
  /// Japanese, or under the letters if they all lie on their side.
  List<({int column, Rect rect})> get underlines {
    final out = <({int column, Rect rect})>[];
    for (final (n, c) in columns.indexed) {
      final beside = c.letters.any((l) => !l.turned && !l.isBlank);
      ColumnLetter? first, last;
      void close() {
        final a = first, b = last;
        first = last = null;
        if (a == null || b == null) return;
        final size = a.style.size;
        // No thinner than a millimetre: the satin needs that much.
        final thick = math.max(size * 0.05, 72 / 25.4);
        final left = beside
            ? c.middle + size * 0.56
            : c.middle - size * 0.48 - thick;
        out.add((
          column: n,
          rect: Rect.fromLTRB(left, a.top, left + thick, b.bottom),
        ));
      }

      for (final l in c.letters) {
        if (!l.style.underline || first != null && first!.style != l.style) {
          close();
        }
        if (!l.style.underline || l.isBlank) continue;
        first ??= l;
        last = l;
      }
      close();
    }
    return out;
  }

  @override
  void paint(Canvas canvas) {
    for (final c in columns) {
      for (final l in c.letters) {
        l.paint(canvas);
      }
    }
    final ink = Paint()..color = const Color(0xFF000000);
    for (final (column: _, :rect) in underlines) {
      canvas.drawRect(rect, ink);
    }
  }
}
