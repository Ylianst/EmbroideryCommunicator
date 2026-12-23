import 'package:flutter/painting.dart';

import '../../domain/lettering/document.dart';

/// Stands in for an empty paragraph, which would otherwise have no height.
const String _emptyStandIn = '\u200B';

/// One paragraph, laid out.
class ParagraphLayout {
  ParagraphLayout(this.start, this.end, this.painter, this.top, this.isEmpty);

  /// Its first code unit in the document, and the one after its last.
  final int start;
  final int end;
  final TextPainter painter;
  final double top;
  final bool isEmpty;

  double get height => painter.height;
  double get bottom => top + height;

  /// [offset], in the document, as a position in this paragraph.
  int local(int offset) => isEmpty ? 0 : (offset - start).clamp(0, end - start);
}

/// The document as it is drawn, [width] wide. The editor draws this, and the
/// stitches are made from where it puts each letter, so they are the same.
class DocumentLayout {
  DocumentLayout(
    this.document,
    this.width,
    TextStyle Function(CharStyle) textStyle, {
    CharStyle? emptyStyle,
  }) {
    var top = 0.0;
    final ranges = document.paragraphs;
    for (var p = 0; p < ranges.length; p++) {
      final (start, end) = ranges[p];
      final isEmpty = start == end;
      final InlineSpan span;
      if (isEmpty) {
        // As high as what would be typed there.
        final style = start > 0
            ? document.styles[start - 1]
            : start < document.length
            ? document.styles[start]
            : emptyStyle!;
        span = TextSpan(text: _emptyStandIn, style: textStyle(style));
      } else {
        span = TextSpan(
          children: [
            for (final (from, to) in document.runs(start, end))
              TextSpan(
                text: document.text.substring(from, to),
                style: textStyle(document.styles[from]),
              ),
          ],
        );
      }
      final painter = TextPainter(
        text: span,
        textAlign: document.aligns[p].textAlign,
        textDirection: TextDirection.ltr,
      )..layout(minWidth: width, maxWidth: width);
      paragraphs.add(ParagraphLayout(start, end, painter, top, isEmpty));
      top += painter.height;
    }
    height = top;
  }

  final Document document;
  final double width;
  final List<ParagraphLayout> paragraphs = [];
  late final double height;

  /// A letter or digit of a script that is written with spaces, so that a
  /// line ends in the middle of a word only if the word is too long for it.
  static final _inWord = RegExp(
    r'^(?![\p{sc=Han}\p{sc=Hira}\p{sc=Kana}\p{sc=Thai}\p{sc=Lao}\p{sc=Khmr}\p{sc=Mymr}ー々])[\p{L}\p{M}\p{N}]$',
    unicode: true,
  );

  /// The first word too wide for a line, and so split between two, if any.
  String? get splitWord {
    for (final p in paragraphs) {
      var at = p.start;
      while (at < p.end) {
        final next = lineAt(at).$2;
        if (next <= at || next >= p.end) break;
        final text = document.text;
        if (_inWord.hasMatch(text[next - 1]) && _inWord.hasMatch(text[next])) {
          final (from, to) = wordAt(next);
          return text.substring(from, to);
        }
        at = next;
      }
    }
    return null;
  }

  ParagraphLayout paragraphOf(int offset) {
    for (final p in paragraphs) {
      if (offset <= p.end) return p;
    }
    return paragraphs.last;
  }

  /// The place in the text nearest [point].
  int offsetAt(Offset point) {
    var p = paragraphs.last;
    for (final candidate in paragraphs) {
      if (point.dy < candidate.bottom) {
        p = candidate;
        break;
      }
    }
    if (p.isEmpty) return p.start;
    final local = p.painter.getPositionForOffset(point - Offset(0, p.top));
    return p.start + local.offset;
  }

  /// Where the caret is drawn at [offset].
  Rect caretRect(int offset) {
    final p = paragraphOf(offset);
    final position = TextPosition(offset: p.local(offset));
    final at = p.painter.getOffsetForCaret(position, Rect.zero);
    if (!p.isEmpty && position.offset == p.end - p.start) {
      // There Flutter goes by the style of the paragraph, which has none, only
      // its letters do. So go by the last of those.
      final last = p.painter
          .getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: position.offset),
          )
          .last;
      return Rect.fromLTWH(
        at.dx,
        p.top + last.top,
        1.5,
        last.bottom - last.top,
      );
    }
    final height = p.painter.getFullHeightForCaret(position, Rect.zero);
    return Rect.fromLTWH(at.dx, p.top + at.dy, 1.5, height);
  }

  /// What to shade for the text from [start] to [end].
  List<Rect> selectionRects(int start, int end) {
    final out = <Rect>[];
    for (final p in paragraphs) {
      if (p.end < start || p.start > end) continue;
      final from = p.local(start);
      final to = p.local(end);
      if (!p.isEmpty && from < to) {
        for (final box in p.painter.getBoxesForSelection(
          TextSelection(baseOffset: from, extentOffset: to),
        )) {
          out.add(box.toRect().shift(Offset(0, p.top)));
        }
      }
      // The paragraph's end is chosen too: show it as a little space.
      if (end > p.end && start <= p.end && p.end < document.length) {
        final caret = caretRect(p.end);
        out.add(Rect.fromLTWH(caret.left, caret.top, 8, caret.height));
      }
    }
    return out;
  }

  /// The start and end of the word at [offset].
  (int, int) wordAt(int offset) {
    final p = paragraphOf(offset);
    if (p.isEmpty) return (p.start, p.start);
    final range = p.painter.getWordBoundary(
      TextPosition(offset: p.local(offset)),
    );
    return (p.start + range.start, p.start + range.end);
  }

  /// One line up or down from [offset], at about [x].
  int verticalMove(int offset, double x, {required bool down}) {
    final caret = caretRect(offset);
    final y = down ? caret.bottom + 1 : caret.top - 1;
    if (y < 0) return 0;
    if (y >= height) return document.length;
    return offsetAt(Offset(x, y));
  }

  /// The first and last offsets of the line [offset] is on.
  (int, int) lineAt(int offset) {
    final p = paragraphOf(offset);
    if (p.isEmpty) return (p.start, p.start);
    final range = p.painter.getLineBoundary(
      TextPosition(offset: p.local(offset)),
    );
    return (p.start + range.start, p.start + range.end);
  }
}
