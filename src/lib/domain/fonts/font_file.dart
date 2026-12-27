import 'dart:math' as math;
import 'dart:typed_data';

import 'cff.dart';

/// Reads [length] bytes of a font file from [offset] on, or as many as there
/// are.
typedef FontReader = Uint8List Function(int offset, int length);

/// What a font file says of one of the fonts in it.
class FontFace {
  const FontFace({
    required this.index,
    required this.family,
    required this.weight,
    required this.width,
    required this.italic,
    this.symbols = false,
    this.weights,
  });

  /// Which font of a collection it is. 0 in a file with just one.
  final int index;
  final String family;

  /// From 100 to 900. 400 is regular, and 700 bold.
  final int weight;

  /// From 1 to 9. Below 5 is condensed, and above it expanded.
  final int width;
  final bool italic;

  /// Whether it has pictures where others have letters.
  final bool symbols;

  /// The lightest and the boldest of a font that can be any weight between.
  final (double, double)? weights;

  /// The weight nearest [wanted] that this one can be.
  double nearestWeight(double wanted) => switch (weights) {
    (final least, final most) => wanted.clamp(least, most),
    null => weight.toDouble(),
  };
}

/// The fonts in a file. Those whose letters are neither TrueType outlines nor
/// PostScript ones are left out, as is anything that can't be read.
List<FontFace> fontFaces(FontReader read) {
  final faces = <FontFace>[];
  try {
    for (final (index, at) in _fontsAt(read).indexed) {
      final tables = _tables(read, at);
      final name = tables['name'];
      final head = tables['head'];
      final cmap = tables['cmap'];
      if (name == null ||
          head == null ||
          cmap == null ||
          !tables.containsKey('glyf') && !tables.containsKey('CFF ')) {
        continue;
      }
      final family = _family(ByteData.sublistView(read(name.$1, name.$2)));
      if (family == null || family.isEmpty || family.startsWith('.')) continue;
      final style = ByteData.sublistView(read(head.$1 + 44, 2)).getUint16(0);
      var weight = style & 1 != 0 ? 700 : 400;
      var width = 5;
      var italic = style & 2 != 0;
      if (tables['OS/2'] case (final at, final length) when length >= 64) {
        final os2 = ByteData.sublistView(read(at, 64));
        final said = os2.getUint16(4);
        // Some old ones say 1 to 9.
        final own = said < 10 ? said * 100 : said;
        if (own >= 100 && own <= 1000 && !(weight == 700 && own < 600)) {
          weight = own;
        }
        width = os2.getUint16(6).clamp(1, 9);
        italic = italic || os2.getUint16(62) & 0x201 != 0;
      }
      // Some that lean don't say so in the other two places.
      if (tables['post'] case (final at, _)) {
        final angle = ByteData.sublistView(read(at + 4, 4)).getInt32(0);
        italic = italic || angle != 0;
      }
      faces.add(
        FontFace(
          index: index,
          family: family,
          weight: weight,
          width: width,
          italic: italic,
          symbols: _hasSymbols(ByteData.sublistView(read(cmap.$1, cmap.$2))),
          weights: switch (tables['fvar']) {
            (final at, final length) => _weights(
              ByteData.sublistView(read(at, length)),
            ),
            null => null,
          },
        ),
      );
    }
  } on RangeError {
    // Cut short, or not a font.
  }
  return faces;
}

bool _hasSymbols(ByteData cmap) {
  for (var i = 0; i < cmap.getUint16(2); i++) {
    if (cmap.getUint32(4 + 8 * i) == 0x00030000) return true;
  }
  return false;
}

(double, double)? _weights(ByteData fvar) {
  final first = fvar.getUint16(4);
  for (var i = 0; i < fvar.getUint16(8); i++) {
    final axis = first + fvar.getUint16(10) * i;
    if (fvar.getUint32(axis) != 0x77676874) continue; // wght
    return (
      fvar.getInt32(axis + 4) / 0x10000,
      fvar.getInt32(axis + 12) / 0x10000,
    );
  }
  return null;
}

/// Font [index] of the collection in [data] as a file of its own, or [data] as
/// it is if it isn't one.
Uint8List singleFont(Uint8List data, int index) {
  Uint8List read(int offset, int length) =>
      Uint8List.sublistView(data, offset, offset + length);
  if (ByteData.sublistView(data).getUint32(0) != _collection) return data;
  final at = _fontsAt(read)[index];
  final count = ByteData.sublistView(data).getUint16(at + 4);
  final head = Uint8List.fromList(read(at, 12 + 16 * count));
  final list = ByteData.sublistView(head);
  final out = BytesBuilder(copy: false);
  var next = head.length;
  final pieces = <Uint8List>[];
  for (var i = 0; i < count; i++) {
    final record = 12 + 16 * i;
    final length = list.getUint32(record + 12);
    final piece = Uint8List((length + 3) & ~3)
      ..setAll(0, read(list.getUint32(record + 8), length));
    list.setUint32(record + 8, next);
    next += piece.length;
    pieces.add(piece);
  }
  out.add(head);
  pieces.forEach(out.add);
  return out.takeBytes();
}

const _collection = 0x74746366; // ttcf

/// Where each font of the file starts.
List<int> _fontsAt(FontReader read) {
  final data = read(0, 12);
  final start = ByteData.sublistView(data);
  if (start.getUint32(0) != _collection) return const [0];
  final count = start.getUint32(8);
  if (count > 1000) return const [];
  final offsets = ByteData.sublistView(read(12, 4 * count));
  return [for (var i = 0; i < count; i++) offsets.getUint32(4 * i)];
}

Map<String, (int offset, int length)> _tables(FontReader read, int at) {
  final kind = ByteData.sublistView(read(at, 12));
  // TrueType, the same as Apple once wrote it, and PostScript (OTTO).
  const kinds = [0x00010000, 0x74727565, 0x4F54544F];
  if (!kinds.contains(kind.getUint32(0))) return const {};
  final count = kind.getUint16(4);
  final data = read(at + 12, 16 * count);
  final view = ByteData.sublistView(data);
  return {
    for (var i = 0; i < count; i++)
      String.fromCharCodes(data, 16 * i, 16 * i + 4): (
        view.getUint32(16 * i + 8),
        view.getUint32(16 * i + 12),
      ),
  };
}

/// The name of the family, in English if it is there: that of all its weights
/// and widths, or if there is none, that of its regular, bold and italic.
String? _family(ByteData name) {
  final count = name.getUint16(2);
  final strings = name.getUint16(4);
  String? found;
  var foundRank = 0;
  for (var i = 0; i < count; i++) {
    final at = 6 + 12 * i;
    final kind = name.getUint16(at + 6);
    if (kind != 1 && kind != 16) continue;
    final platform = name.getUint16(at);
    final language = switch ((platform, name.getUint16(at + 4))) {
      (3, 0x409) => 4,
      (0, _) => 3,
      (1, 0) => 2,
      (3, _) => 1,
      _ => 0,
    };
    final rank = language == 0 ? 0 : language + (kind == 16 ? 10 : 0);
    if (rank <= foundRank) continue;
    final length = name.getUint16(at + 8);
    final from = strings + name.getUint16(at + 10);
    found = String.fromCharCodes([
      if (platform == 1)
        for (var n = 0; n < length; n++) name.getUint8(from + n)
      else
        for (var n = 0; n + 1 < length; n += 2) name.getUint16(from + n),
    ]);
    foundRank = rank;
  }
  return found;
}

/// A point of an outline, on it or, for a curve, drawing it that way.
class _Point {
  _Point(this.x, this.y, {this.on = true});

  double x;
  double y;
  final bool on;

  /// Whether it is the first of a line or a curve.
  bool starts = false;
}

/// The contours of a letter, and how far right of its place it is drawn.
class _Shape {
  final contours = <List<_Point>>[];
  double shift = 0;

  Iterable<_Point> get points => contours.expand((c) => c);
}

/// A glyph as a part of another. [x] and [y] move it, or if [byPoints], they
/// are the numbers of two points to bring together. The whole one is placed as
/// this part would be if [itsPlace].
typedef _Part = ({
  int glyph,
  double x,
  double y,
  bool byPoints,
  bool itsPlace,
  List<double> matrix,
});

/// An axis of a variable font.
typedef _Axis = ({String tag, double min, double normal, double max});

/// One font: the shape of each letter, at any weight the font has.
class FontFile {
  factory FontFile(Uint8List data, {int index = 0}) {
    Uint8List read(int offset, int length) =>
        Uint8List.sublistView(data, offset, offset + length);
    return FontFile._(data, _tables(read, _fontsAt(read)[index]));
  }

  FontFile._(this._bytes, this._at) : _data = ByteData.sublistView(_bytes) {
    final head = _table('head');
    unitsPerEm = _data.getUint16(head + 18);
    _longLoca = _data.getInt16(head + 50) != 0;
    _glyphCount = _data.getUint16(_table('maxp') + 4);
    _metricCount = _data.getUint16(_table('hhea') + 34);
    if (_at['fvar'] case (final at, _)) {
      final first = at + _data.getUint16(at + 4);
      final size = _data.getUint16(at + 10);
      for (var i = 0; i < _data.getUint16(at + 8); i++) {
        final axis = first + size * i;
        double fixed(int offset) => _data.getInt32(axis + offset) / 0x10000;
        _axes.add((
          tag: String.fromCharCodes(_bytes, axis, axis + 4),
          min: fixed(4),
          normal: fixed(8),
          max: fixed(12),
        ));
      }
    }
    _cmap = _findCmap();
    if (_at['CFF '] case (final at, final length)) {
      _cff = CffOutlines(Uint8List.sublistView(_bytes, at, at + length));
    }
  }

  final Uint8List _bytes;
  final ByteData _data;
  final Map<String, (int, int)> _at;
  final _axes = <_Axis>[];
  late final int unitsPerEm;
  late final bool _longLoca;
  late final int _glyphCount;
  late final int _metricCount;
  late final int? _cmap;
  CffOutlines? _cff;

  int _table(String tag) =>
      _at[tag]?.$1 ?? (throw FormatException('no $tag table'));

  /// In thousandths of the size. Below the baseline is negative.
  double get underlinePosition => _post(8, -100);
  double get underlineThickness => _post(10, 50);

  double _post(int offset, double otherwise) {
    final post = _at['post'];
    return post == null
        ? otherwise
        : _data.getInt16(post.$1 + offset) * 1000 / unitsPerEm;
  }

  // MARK: characters

  int? _findCmap() {
    final cmap = _table('cmap');
    int? best;
    var bestRank = 0;
    for (var i = 0; i < _data.getUint16(cmap + 2); i++) {
      final at = cmap + 4 + 8 * i;
      final table = cmap + _data.getUint32(at + 4);
      final format = _data.getUint16(table);
      if (format != 4 && format != 12) continue;
      final rank = switch ((_data.getUint16(at), _data.getUint16(at + 2))) {
        (3, 10) => 5,
        (0, _) => format == 12 ? 4 : 2,
        (3, 1) => 3,
        (3, 0) => 1, // symbols
        _ => 0,
      };
      if (rank > bestRank) {
        best = table;
        bestRank = rank;
      }
    }
    return best;
  }

  /// The number of the glyph for [rune], or null if the font has none.
  int? glyphFor(int rune) {
    final glyph = _lookUp(rune);
    if (glyph != 0) return glyph;
    // Where fonts of symbols have them.
    final symbol = rune < 0x100 ? _lookUp(0xF000 + rune) : 0;
    return symbol == 0 ? null : symbol;
  }

  int _lookUp(int rune) {
    final at = _cmap;
    if (at == null) return 0;
    if (_data.getUint16(at) == 12) {
      var low = 0;
      var high = _data.getUint32(at + 12) - 1;
      while (low <= high) {
        final middle = (low + high) ~/ 2;
        final group = at + 16 + 12 * middle;
        final first = _data.getUint32(group);
        if (rune < first) {
          high = middle - 1;
        } else if (rune > _data.getUint32(group + 4)) {
          low = middle + 1;
        } else {
          return _data.getUint32(group + 8) + rune - first;
        }
      }
      return 0;
    }
    if (rune > 0xFFFF) return 0;
    final doubled = _data.getUint16(at + 6);
    final ends = at + 14;
    final starts = ends + doubled + 2;
    for (var i = 0; i < doubled; i += 2) {
      if (rune > _data.getUint16(ends + i)) continue;
      final first = _data.getUint16(starts + i);
      if (rune < first) return 0;
      final delta = _data.getUint16(starts + doubled + i);
      final range = starts + 2 * doubled + i;
      final offset = _data.getUint16(range);
      if (offset == 0) return (rune + delta) & 0xFFFF;
      final glyph = _data.getUint16(range + offset + 2 * (rune - first));
      return glyph == 0 ? 0 : (glyph + delta) & 0xFFFF;
    }
    return 0;
  }

  /// The glyph that takes the place of [glyph] in a column of text, or null if
  /// the font has no other for that.
  int? verticalOf(int glyph) => _verticals[glyph];

  late final Map<int, int> _verticals = _findVerticals();

  /// What the font's own table of other shapes says to use for "vert".
  Map<int, int> _findVerticals() {
    final out = <int, int>{};
    final gsub = _at['GSUB']?.$1;
    if (gsub == null) return out;
    int short(int at) => _data.getUint16(at);
    void single(int at) {
      final glyphs = _covered(at + short(at + 2));
      if (short(at) == 1) {
        final delta = short(at + 4);
        for (final glyph in glyphs) {
          out.putIfAbsent(glyph, () => (glyph + delta) & 0xFFFF);
        }
      } else {
        for (final (i, glyph) in glyphs.indexed) {
          if (i >= short(at + 4)) break;
          out.putIfAbsent(glyph, () => short(at + 6 + 2 * i));
        }
      }
    }

    try {
      final features = gsub + short(gsub + 6);
      final lookups = gsub + short(gsub + 8);
      final wanted = <int>{};
      for (var i = 0; i < short(features); i++) {
        final record = features + 2 + 6 * i;
        if (_data.getUint32(record) != 0x76657274) continue; // vert
        final feature = features + short(record + 4);
        for (var n = 0; n < short(feature + 2); n++) {
          wanted.add(short(feature + 4 + 2 * n));
        }
      }
      for (final n in wanted.toList()..sort()) {
        final lookup = lookups + short(lookups + 2 + 2 * n);
        for (var i = 0; i < short(lookup + 4); i++) {
          var kind = short(lookup);
          var at = lookup + short(lookup + 6 + 2 * i);
          if (kind == 7) {
            // It is further off than fits there.
            kind = short(at + 2);
            at += _data.getUint32(at + 4);
          }
          if (kind == 1) single(at);
        }
      }
    } on RangeError {
      // Cut short. What was found will do.
    }
    return out;
  }

  /// The glyphs in the list at [at], in order.
  List<int> _covered(int at) {
    final count = _data.getUint16(at + 2);
    if (_data.getUint16(at) == 1) {
      return [for (var i = 0; i < count; i++) _data.getUint16(at + 4 + 2 * i)];
    }
    return [
      for (var i = 0; i < count; i++)
        for (
          var glyph = _data.getUint16(at + 4 + 6 * i);
          glyph <= _data.getUint16(at + 6 + 6 * i);
          glyph++
        )
          glyph,
    ];
  }

  // MARK: outlines

  /// The outline of [glyph] at 1000 units to the em, y upwards, as a flat list
  /// of numbers: 0 x y moves, 1 x y draws a line, 2 cx cy x y a quadratic
  /// curve, 3 c1x c1y c2x c2y x y a cubic one, and 4 closes the contour.
  /// [weight] is for a font that has more than one. [bolder] thickens every
  /// stroke by that many thousandths of the size, and [slant] leans it over,
  /// for a font with no bold or italic of its own.
  Float64List outline(
    int glyph, {
    double weight = 400,
    double bolder = 0,
    double slant = 0,
  }) {
    var out = <double>[];
    var shift = 0.0;
    if (_cff case final cff?) {
      out = cff.outline(glyph);
    } else {
      final shape = _shape(glyph, _place(weight), 0);
      shift = shape.shift;
      for (final contour in shape.contours) {
        if (contour.length > 1) _draw(contour, out);
      }
    }
    final contours = _contoursOf(out);
    final scale = 1000 / unitsPerEm;
    for (final p in contours.expand((c) => c)) {
      p
        ..x = (p.x - shift) * scale
        ..y *= scale;
    }
    if (bolder != 0) {
      // Outer contours go one way round and holes the other. Which is which
      // differs from font to font, but the outer ones cover more.
      final area = contours.fold(0.0, (sum, c) => sum + _area(c));
      for (final contour in contours) {
        _thicken(contour, area < 0 ? bolder / 2 : -bolder / 2);
      }
    }
    final result = Float64List.fromList(out);
    var at = 0;
    for (final p in contours.expand((c) => c)) {
      if (p.starts) {
        while (result[at] == 4) {
          at++;
        }
        at++;
      }
      result[at++] = p.x + slant * p.y;
      result[at++] = p.y;
    }
    return result;
  }

  /// The points in an outline, those that draw its curves too.
  static List<List<_Point>> _contoursOf(List<double> outline) {
    final contours = <List<_Point>>[];
    for (var i = 0; i < outline.length;) {
      final kind = outline[i++].toInt();
      if (kind == 0) contours.add([]);
      final points = kind == 4 ? 0 : math.max(1, kind);
      for (var n = 0; n < points; n++, i += 2) {
        contours.last.add(_Point(outline[i], outline[i + 1])..starts = n == 0);
      }
    }
    return contours;
  }

  static double _area(List<_Point> contour) {
    var area = 0.0;
    for (final (i, p) in contour.indexed) {
      final next = contour[(i + 1) % contour.length];
      area += p.x * next.y - p.y * next.x;
    }
    return area / 2;
  }

  /// Between two points that are both off the outline is one that is on it.
  static void _draw(List<_Point> contour, List<double> out) {
    _Point between(_Point a, _Point b) =>
        _Point((a.x + b.x) / 2, (a.y + b.y) / 2);
    var first = contour.indexWhere((p) => p.on);
    final _Point start;
    if (first >= 0) {
      start = contour[first];
    } else {
      first = 0;
      start = between(contour.last, contour.first);
      contour = [start, ...contour];
    }
    out.addAll([0, start.x, start.y]);
    _Point? off;
    for (var i = 1; i <= contour.length; i++) {
      final p = i == contour.length
          ? start
          : contour[(first + i) % contour.length];
      if (off == null) {
        if (p.on) {
          out.addAll([1, p.x, p.y]);
        } else {
          off = p;
        }
      } else {
        final to = p.on ? p : between(off, p);
        out.addAll([2, off.x, off.y, to.x, to.y]);
        off = p.on ? null : p;
      }
    }
    out.add(4);
  }

  /// Moves every edge of [contour] to its left by [by].
  static void _thicken(List<_Point> contour, double by) {
    final n = contour.length;
    bool same((double, double) a, (double, double) b) =>
        (a.$1 - b.$1).abs() + (a.$2 - b.$2).abs() < 1e-6;
    final old = [for (final p in contour) (p.x, p.y)];

    /// Which way it goes between point [i] and the next one, forward or back,
    /// that is somewhere else.
    (double, double)? direction(int i, int step) {
      for (var k = 1; k < n; k++) {
        final other = old[(i + n + step * k) % n];
        if (same(old[i], other)) continue;
        final dx = (other.$1 - old[i].$1) * step;
        final dy = (other.$2 - old[i].$2) * step;
        final length = math.sqrt(dx * dx + dy * dy);
        return (dx / length, dy / length);
      }
      return null;
    }

    for (final (i, p) in contour.indexed) {
      final before = direction(i, -1);
      final after = direction(i, 1);
      if (before == null || after == null) return;
      // A sharp corner is not to grow into a spike.
      final along = math.max(
        0.25,
        1 + before.$1 * after.$1 + before.$2 * after.$2,
      );
      p
        ..x -= (before.$2 + after.$2) / along * by
        ..y += (before.$1 + after.$1) / along * by;
    }
  }

  (int start, int end) _glyphAt(int glyph) {
    final loca = _table('loca');
    final glyf = _table('glyf');
    int offset(int i) => _longLoca
        ? _data.getUint32(loca + 4 * i)
        : 2 * _data.getUint16(loca + 2 * i);
    return (glyf + offset(glyph), glyf + offset(glyph + 1));
  }

  _Shape _shape(int glyph, List<double> place, int depth) {
    final shape = _Shape();
    if (glyph >= _glyphCount || depth > 8) return shape;
    final (start, end) = _glyphAt(glyph);
    if (end <= start) return shape;
    final contours = _data.getInt16(start);
    final hmtx = _table('hmtx');
    final bearing = _data.getInt16(
      glyph < _metricCount
          ? hmtx + 4 * glyph + 2
          : hmtx + 4 * _metricCount + 2 * (glyph - _metricCount),
    );
    // Where the letter's place is, going by its left edge.
    final origin = _data.getInt16(start + 2) - bearing.toDouble();
    if (contours >= 0) {
      _simple(shape, start, contours);
      final points = shape.points.toList();
      final ends = <int>[];
      for (final c in shape.contours) {
        ends.add((ends.lastOrNull ?? 0) + c.length);
      }
      final moves = _moves(glyph, place, points, ends);
      for (final (i, p) in points.indexed) {
        p
          ..x += moves.$1[i]
          ..y += moves.$2[i];
      }
      shape.shift = origin + moves.$1[points.length];
      return shape;
    }

    final parts = _parts(start + 10);
    double? borrowed;
    final moves = _moves(glyph, place, [
      for (final part in parts) _Point(part.x, part.y),
    ], null);
    for (final (i, part) in parts.indexed) {
      final piece = _shape(part.glyph, place, depth + 1);
      final [a, b, c, d] = part.matrix;
      for (final p in piece.points) {
        final (x, y) = (p.x, p.y);
        p
          ..x = x * a + y * c
          ..y = x * b + y * d;
      }
      var (dx, dy) = (part.x + moves.$1[i], part.y + moves.$2[i]);
      if (part.byPoints) {
        final to = shape.points.elementAtOrNull(part.x.toInt());
        final from = piece.points.elementAtOrNull(part.y.toInt());
        if (to == null || from == null) continue;
        (dx, dy) = (to.x - from.x, to.y - from.y);
      }
      for (final p in piece.points) {
        p
          ..x += dx
          ..y += dy;
      }
      // One turned over goes round the other way, and is turned back.
      shape.contours.addAll(
        a * d - b * c < 0
            ? [for (final c in piece.contours) c.reversed.toList()]
            : piece.contours,
      );
      if (part.itsPlace) borrowed = piece.shift;
    }
    shape.shift = borrowed ?? origin + moves.$1[parts.length];
    return shape;
  }

  void _simple(_Shape shape, int start, int contours) {
    if (contours == 0) return;
    var at = start + 10;
    final ends = [
      for (var i = 0; i < contours; i++) _data.getUint16(at + 2 * i) + 1,
    ];
    at += 2 * contours;
    at += 2 + _data.getUint16(at); // the instructions
    final count = ends.last;
    final flags = Uint8List(count);
    for (var i = 0; i < count; i++) {
      final flag = flags[i] = _bytes[at++];
      if (flag & 8 != 0) {
        for (var again = _bytes[at++]; again > 0; again--) {
          flags[++i] = flag;
        }
      }
    }
    List<double> values(int short, int same) {
      final out = <double>[];
      var v = 0;
      for (final flag in flags) {
        if (flag & short != 0) {
          v += flag & same != 0 ? _bytes[at] : -_bytes[at];
          at++;
        } else if (flag & same == 0) {
          v += _data.getInt16(at);
          at += 2;
        }
        out.add(v.toDouble());
      }
      return out;
    }

    final xs = values(2, 16);
    final ys = values(4, 32);
    var from = 0;
    for (final to in ends) {
      shape.contours.add([
        for (var i = from; i < to; i++)
          _Point(xs[i], ys[i], on: flags[i] & 1 != 0),
      ]);
      from = to;
    }
  }

  /// The other glyphs one is made of, such as an e and an accent.
  List<_Part> _parts(int at) {
    final parts = <_Part>[];
    double fraction() {
      at += 2;
      return _data.getInt16(at - 2) / 0x4000;
    }

    int flags;
    do {
      flags = _data.getUint16(at);
      final glyph = _data.getUint16(at + 2);
      at += 4;
      final byPoints = flags & 2 == 0;
      final int x;
      final int y;
      if (flags & 1 != 0) {
        x = byPoints ? _data.getUint16(at) : _data.getInt16(at);
        y = byPoints ? _data.getUint16(at + 2) : _data.getInt16(at + 2);
        at += 4;
      } else {
        x = byPoints ? _data.getUint8(at) : _data.getInt8(at);
        y = byPoints ? _data.getUint8(at + 1) : _data.getInt8(at + 1);
        at += 2;
      }
      var matrix = <double>[1, 0, 0, 1];
      if (flags & 8 != 0) {
        final scale = fraction();
        matrix = [scale, 0, 0, scale];
      } else if (flags & 0x40 != 0) {
        matrix = [fraction(), 0, 0, fraction()];
      } else if (flags & 0x80 != 0) {
        matrix = [fraction(), fraction(), fraction(), fraction()];
      }
      parts.add((
        glyph: glyph,
        x: x.toDouble(),
        y: y.toDouble(),
        byPoints: byPoints,
        matrix: matrix,
        itsPlace: flags & 0x200 != 0,
      ));
    } while (flags & 0x20 != 0);
    return parts;
  }

  // MARK: variable fonts

  /// How far along each axis [weight] is, from -1 to 1. The other axes stay
  /// where they normally are.
  List<double> _place(double weight) {
    var avar = _at['avar']?.$1;
    if (avar != null) avar += 8;
    return [
      for (final axis in _axes)
        () {
          final v = axis.tag == 'wght'
              ? weight.clamp(axis.min, axis.max)
              : axis.normal;
          var place = 0.0;
          if (v < axis.normal) {
            place = (v - axis.normal) / (axis.normal - axis.min);
          } else if (v > axis.normal) {
            place = (v - axis.normal) / (axis.max - axis.normal);
          }
          if (avar == null) return place;
          final at = avar!;
          final count = _data.getUint16(at);
          avar = at + 2 + 4 * count;
          double value(int i) => _data.getInt16(at + 2 + 2 * i) / 0x4000;
          for (var i = 1; i < count; i++) {
            if (place > value(2 * i)) continue;
            final (fromA, toA) = (value(2 * i - 2), value(2 * i - 1));
            final (fromB, toB) = (value(2 * i), value(2 * i + 1));
            return fromA == fromB
                ? toB
                : toA + (place - fromA) * (toB - toA) / (fromB - fromA);
          }
          return place;
        }(),
    ];
  }

  /// How far each of [points] moves at [place], and four more after them that
  /// stand for the letter's edges. [ends] is where each contour ends, for the
  /// points between those the font says to move; null if they don't follow.
  (Float64List, Float64List) _moves(
    int glyph,
    List<double> place,
    List<_Point> points,
    List<int>? ends,
  ) {
    final count = points.length + 4;
    final xs = Float64List(count);
    final ys = Float64List(count);
    final gvar = _at['gvar']?.$1;
    if (gvar == null || place.every((v) => v == 0)) return (xs, ys);
    final axes = place.length;
    final long = _data.getUint16(gvar + 14) & 1 != 0;
    int offset(int i) => long
        ? _data.getUint32(gvar + 20 + 4 * i)
        : 2 * _data.getUint16(gvar + 20 + 2 * i);
    if (glyph >= _data.getUint16(gvar + 12) ||
        offset(glyph) == offset(glyph + 1)) {
      return (xs, ys);
    }
    final shared = gvar + _data.getUint32(gvar + 8);
    final start = gvar + _data.getUint32(gvar + 16) + offset(glyph);
    final tuples = _data.getUint16(start);
    var header = start + 4;
    var at = start + _data.getUint16(start + 2);

    /// Null for all of them.
    List<int>? numbers() {
      var n = _bytes[at++];
      if (n == 0) return null;
      if (n & 0x80 != 0) n = (n & 0x7F) << 8 | _bytes[at++];
      final out = <int>[];
      var point = 0;
      while (out.length < n) {
        final run = _bytes[at++];
        for (var i = 0; i <= run & 0x7F && out.length < n; i++) {
          if (run & 0x80 != 0) {
            point += _data.getUint16(at);
            at += 2;
          } else {
            point += _bytes[at++];
          }
          out.add(point);
        }
      }
      return out;
    }

    Float64List deltas(int n) {
      final out = Float64List(n);
      var i = 0;
      while (i < n) {
        final run = _bytes[at++];
        for (var k = run & 0x3F; k >= 0 && i < n; k--, i++) {
          if (run & 0x80 != 0) continue;
          if (run & 0x40 != 0) {
            out[i] = _data.getInt16(at).toDouble();
            at += 2;
          } else {
            out[i] = _data.getInt8(at++).toDouble();
          }
        }
      }
      return out;
    }

    final all = tuples & 0x8000 != 0 ? numbers() : null;
    for (var t = 0; t < tuples & 0xFFF; t++) {
      final size = _data.getUint16(header);
      final index = _data.getUint16(header + 2);
      header += 4;
      double fraction(int from, int i) => _data.getInt16(from + 2 * i) / 0x4000;
      var peak = shared + 2 * axes * (index & 0xFFF);
      if (index & 0x8000 != 0) {
        peak = header;
        header += 2 * axes;
      }
      int? between;
      if (index & 0x4000 != 0) {
        between = header;
        header += 4 * axes;
      }
      var much = 1.0;
      for (var i = 0; i < axes; i++) {
        final top = fraction(peak, i);
        final v = place[i];
        if (top == 0 || v == top) continue;
        final low = between == null ? math.min(0.0, top) : fraction(between, i);
        final high = between == null
            ? math.max(0.0, top)
            : fraction(between + 2 * axes, i);
        if (v <= low || v >= high) {
          much = 0;
          break;
        }
        much *= v < top ? (v - low) / (top - low) : (high - v) / (high - top);
      }
      final next = at + size;
      if (much != 0) {
        final some = index & 0x2000 != 0 ? numbers() : all;
        final n = some?.length ?? count;
        final dx = deltas(n);
        final dy = deltas(n);
        if (some == null) {
          for (var i = 0; i < count; i++) {
            xs[i] += dx[i] * much;
            ys[i] += dy[i] * much;
          }
        } else {
          final fullX = Float64List(count);
          final fullY = Float64List(count);
          final said = List.filled(count, false);
          for (var i = 0; i < n; i++) {
            if (some[i] >= count) continue;
            fullX[some[i]] = dx[i];
            fullY[some[i]] = dy[i];
            said[some[i]] = true;
          }
          if (ends != null) {
            _fillIn(fullX, said, [for (final p in points) p.x], ends);
            _fillIn(fullY, said, [for (final p in points) p.y], ends);
          }
          for (var i = 0; i < count; i++) {
            xs[i] += fullX[i] * much;
            ys[i] += fullY[i] * much;
          }
        }
      }
      at = next;
    }
    return (xs, ys);
  }

  /// Gives each point the font didn't mention a move that keeps it between
  /// those on either side of it that it did.
  static void _fillIn(
    Float64List moves,
    List<bool> said,
    List<double> at,
    List<int> ends,
  ) {
    var from = 0;
    for (final to in ends) {
      final known = [
        for (var i = from; i < to; i++)
          if (said[i]) i,
      ];
      for (var k = 0; k < known.length; k++) {
        final a = known[k];
        final b = known[(k + 1) % known.length];
        for (
          var i = a + 1 == to ? from : a + 1;
          i != b && !said[i];
          i = i + 1 == to ? from : i + 1
        ) {
          final (low, high) = at[a] <= at[b] ? (a, b) : (b, a);
          if (at[low] == at[high]) {
            moves[i] = moves[a] == moves[b] ? moves[a] : 0;
          } else if (at[i] <= at[low]) {
            moves[i] = moves[low];
          } else if (at[i] >= at[high]) {
            moves[i] = moves[high];
          } else {
            moves[i] =
                moves[low] +
                (at[i] - at[low]) *
                    (moves[high] - moves[low]) /
                    (at[high] - at[low]);
          }
        }
      }
      from = to;
    }
  }
}
