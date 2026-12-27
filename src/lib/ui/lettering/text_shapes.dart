import 'package:flutter/painting.dart';

import '../../domain/lettering/document.dart';
import '../../domain/lettering/geometry.dart';
import '../../domain/lettering/jumps.dart';
import '../../services/letter_fonts.dart';
import 'document_layout.dart';

/// 0.1 mm in a point.
const double unitsPerPoint = 254 / 72;

/// How much [shapes] cover, in mm, with the way between them if that goes by
/// [jumps]. Null if there are none.
Size? sizeOf(List<Shape> shapes, {List<Place>? places, JumpSide? jumps}) {
  Rect? all;
  for (final p in [
    for (final shape in shapes) ...shape.expand((contour) => contour),
    if (jumps != null && places != null)
      for (final (shape: _, :way) in jumpWays(shapes, places, jumps)) ...way,
  ]) {
    final here = Rect.fromLTWH(p.x, p.y, 0, 0);
    all = all?.expandToInclude(here) ?? here;
  }
  return all == null ? null : all.size / 10;
}

/// Whether [c] has nothing to sew.
bool _blank(String c) => c.trim().isEmpty || c == '\u200B';

/// The letters of [document], laid out [width] points wide as the editor
/// shows them, as shapes to sew, in reading order. Underlines are shapes of
/// their own, after the letters of their paragraph. [places] says where each
/// is, and [missing] are the letters that no font has.
Future<({List<Shape> shapes, List<Place> places, Set<String> missing})>
textShapes(Document document, double width, LetterFonts fonts) async {
  await fonts.prepare(document);
  final layout = DocumentLayout(document, width, fonts.textStyle);
  final missing = <String>{};
  final shapes = <Shape>[];
  final places = <Place>[];
  var line = -1;

  // The outlines wanted, a face at a time.
  final wanted = <String, (CharStyle, Set<String>)>{};
  String faceKey(CharStyle s) =>
      '${s.family}|${s.bold}|${s.italic}|${s.bold ? s.size : 0}';
  for (final p in layout.paragraphs) {
    for (final (from, to) in _characters(document.text, p.start, p.end)) {
      final c = document.text.substring(from, to);
      if (_blank(c)) continue;
      final style = document.styles[from];
      wanted.putIfAbsent(faceKey(style), () => (style, <String>{})).$2.add(c);
    }
  }
  final faces = <String, LetterOutlines>{};
  for (final MapEntry(:key, value: (style, characters)) in wanted.entries) {
    final face = faces[key] = await fonts.outlines(style, characters);
    missing.addAll(characters.where((c) => !face.glyphs.containsKey(c)));
  }

  for (final p in layout.paragraphs) {
    if (p.isEmpty) continue;
    final lines = p.painter.computeLineMetrics();
    double baselineOf(TextBox box) {
      final middle = (box.top + box.bottom) / 2;
      for (final line in lines) {
        if (middle <= line.baseline + line.descent) return line.baseline;
      }
      return lines.last.baseline;
    }

    // Underlines: a run of underlined characters on one line, with one
    // style, between its first letter and its last.
    final underlines = <Shape>[];
    final underlined = <Place>[];
    // The lines of the paragraph, by where their baselines are.
    final numbers = <double, int>{};
    (double left, double right, double baseline, CharStyle style)? open;
    void closeUnderline() {
      final u = open;
      open = null;
      if (u == null || u.$2 - u.$1 <= 0) return;
      final face = faces[faceKey(u.$4)];
      final scale = u.$4.size / 1000;
      final position = (face?.underlinePosition ?? -100) * scale;
      // No thinner than a millimetre: the satin needs that much.
      final thickness = ((face?.underlineThickness ?? 50) * scale).clamp(
        10 / unitsPerPoint,
        double.infinity,
      );
      final top = p.top + u.$3 - position;
      underlined.add((line: numbers[u.$3]!, underline: true));
      underlines.add([
        [
          for (final (x, y) in [
            (u.$1, top),
            (u.$2, top),
            (u.$2, top + thickness),
            (u.$1, top + thickness),
          ])
            P(x * unitsPerPoint, y * unitsPerPoint),
        ],
      ]);
    }

    for (final (from, to) in _characters(document.text, p.start, p.end)) {
      final c = document.text.substring(from, to);
      final style = document.styles[from];
      final boxes = p.painter.getBoxesForSelection(
        TextSelection(baseOffset: from - p.start, extentOffset: to - p.start),
      );
      if (boxes.isEmpty) continue;
      final box = boxes.first;
      final baseline = baselineOf(box);
      final number = numbers[baseline] ??= ++line;

      if (style.underline && !(_blank(c) && open == null)) {
        final u = open;
        if (u != null && (u.$3 != baseline || u.$4 != style)) closeUnderline();
        final current = open;
        if (current == null) {
          open = (box.left, box.right, baseline, style);
        } else if (!_blank(c)) {
          open = (current.$1, box.right, current.$3, current.$4);
        }
      } else if (!style.underline) {
        closeUnderline();
      }

      if (_blank(c)) continue;
      final outline = faces[faceKey(style)]?.glyphs[c];
      if (outline == null || outline.isEmpty) continue;
      final scale = style.size / 1000;
      final contours = flattenOutline(
        outline,
        (x, y) => P(
          (box.left + x * scale) * unitsPerPoint,
          (p.top + baseline - y * scale) * unitsPerPoint,
        ),
      );
      if (contours.isNotEmpty) {
        shapes.add(contours);
        places.add((line: number, underline: false));
      }
    }
    closeUnderline();
    shapes.addAll(underlines);
    places.addAll(underlined);
  }
  return (shapes: shapes, places: places, missing: missing);
}

/// Where each character is, a surrogate pair being one.
Iterable<(int, int)> _characters(String text, int start, int end) sync* {
  var i = start;
  while (i < end) {
    final unit = text.codeUnitAt(i);
    final width = unit >= 0xD800 && unit <= 0xDBFF && i + 1 < end ? 2 : 1;
    yield (i, i + width);
    i += width;
  }
}
