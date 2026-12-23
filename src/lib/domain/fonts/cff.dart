import 'dart:typed_data';

/// The letters of an OpenType font that has PostScript outlines, which are in
/// its `CFF ` table: small programs that draw each letter with lines and cubic
/// curves.
class CffOutlines {
  CffOutlines(this._bytes) : _data = ByteData.sublistView(_bytes) {
    final names = _Index(_data, _bytes[2]);
    final tops = _Index(_data, names.end);
    final strings = _Index(_data, tops.end);
    _global = _Index(_data, strings.end);
    final (from, to) = tops[0];
    final top = _dict(from, to);
    _letters = _Index(_data, _number(top[17]));
    if (top[_fontArray] case final fonts?) {
      final list = _Index(_data, _number(fonts));
      for (var i = 0; i < list.length; i++) {
        final (from, to) = list[i];
        _local.add(_subroutines(_dict(from, to)));
      }
      _select = _number(top[_fontSelect]);
    } else {
      _local.add(_subroutines(top));
    }
  }

  static const _fontArray = 1236;
  static const _fontSelect = 1237;

  final Uint8List _bytes;
  final ByteData _data;
  late final _Index _letters;
  late final _Index _global;

  /// The subroutines of each of the fonts that a large one is made of.
  final _local = <_Index?>[];

  /// Where it says which of those each letter is in.
  int? _select;

  static int _number(List<double>? values) =>
      values == null || values.isEmpty ? 0 : values.last.toInt();

  _Index? _subroutines(Map<int, List<double>> font) {
    final private = font[18];
    if (private == null || private.length < 2) return null;
    final start = private[1].toInt();
    final at = _dict(start, start + private[0].toInt())[19];
    return at == null ? null : _Index(_data, start + _number(at));
  }

  /// What is said between [at] and [end]: the numbers before each operator.
  /// Those of two bytes, of which the first is 12, count from 1200.
  Map<int, List<double>> _dict(int at, int end) {
    final out = <int, List<double>>{};
    var values = <double>[];
    while (at < end) {
      final b = _bytes[at++];
      if (b <= 21) {
        out[b == 12 ? 1200 + _bytes[at++] : b] = values;
        values = [];
      } else if (b == 28) {
        values.add(_data.getInt16(at).toDouble());
        at += 2;
      } else if (b == 29) {
        values.add(_data.getInt32(at).toDouble());
        at += 4;
      } else if (b == 30) {
        // A decimal, half a byte a character. None of what is read here is one.
        while (_bytes[at] & 0xF != 0xF && _bytes[at] >> 4 != 0xF) {
          at++;
        }
        at++;
        values.add(0);
      } else if (b <= 246) {
        values.add(b - 139);
      } else if (b <= 250) {
        values.add((b - 247) * 256 + _bytes[at++] + 108);
      } else {
        values.add(-(b - 251) * 256 - _bytes[at++] - 108);
      }
    }
    return out;
  }

  int _fontOf(int glyph) {
    final at = _select;
    if (at == null) return 0;
    if (_bytes[at] == 0) return _bytes[at + 1 + glyph];
    final ranges = _data.getUint16(at + 1);
    for (var i = ranges - 1; i >= 0; i--) {
      if (_data.getUint16(at + 3 + 3 * i) <= glyph) {
        return _bytes[at + 5 + 3 * i];
      }
    }
    return 0;
  }

  /// The outline of [glyph] in the font's units, as `FontFile.outline` has
  /// it, with 3 c1x c1y c2x c2y x y for the curves.
  List<double> outline(int glyph) {
    if (glyph >= _letters.length) return const [];
    final font = _fontOf(glyph);
    final drawing = _Drawing(this, font < _local.length ? _local[font] : null);
    final (from, to) = _letters[glyph];
    drawing.run(from, to, 0);
    drawing.close();
    return drawing.out;
  }
}

/// A list of pieces of data, one after another.
class _Index {
  _Index(this._data, this._at) : length = _data.getUint16(_at);

  final ByteData _data;
  final int _at;
  final int length;

  int _start(int i) {
    final size = _data.getUint8(_at + 2);
    var offset = 0;
    for (var n = 0; n < size; n++) {
      offset = offset << 8 | _data.getUint8(_at + 3 + size * i + n);
    }
    return _at + 2 + size * (length + 1) + offset;
  }

  int get end => length == 0 ? _at + 2 : _start(length);

  (int from, int to) operator [](int i) => (_start(i), _start(i + 1));
}

/// Runs the program of one letter.
class _Drawing {
  _Drawing(this._font, this._local);

  final CffOutlines _font;
  final _Index? _local;
  final out = <double>[];
  final _stack = <double>[];
  double _x = 0;
  double _y = 0;
  int _hints = 0;
  bool _open = false;
  bool _done = false;

  void close() {
    if (_open) out.add(4);
    _open = false;
  }

  void _move(double dx, double dy) {
    close();
    out.addAll([0, _x += dx, _y += dy]);
    _open = true;
  }

  void _line(double dx, double dy) => out.addAll([1, _x += dx, _y += dy]);

  void _curve(double a, double b, double c, double d, double e, double f) =>
      out.addAll([
        3,
        _x += a, _y += b, //
        _x += c, _y += d,
        _x += e, _y += f,
      ]);

  void _call(_Index? list, int depth) {
    if (list == null || _stack.isEmpty) return;
    final bias = list.length < 1240
        ? 107
        : list.length < 33900
        ? 1131
        : 32768;
    final n = _stack.removeLast().toInt() + bias;
    if (n < 0 || n >= list.length) return;
    final (from, to) = list[n];
    run(from, to, depth + 1);
  }

  void run(int at, int end, int depth) {
    if (depth > 10) return;
    final bytes = _font._bytes;
    final data = _font._data;
    final s = _stack;
    while (at < end && !_done) {
      final b = bytes[at++];
      if (b >= 32 || b == 28) {
        if (b == 28) {
          s.add(data.getInt16(at).toDouble());
          at += 2;
        } else if (b <= 246) {
          s.add(b - 139);
        } else if (b <= 250) {
          s.add((b - 247) * 256 + bytes[at++] + 108);
        } else if (b <= 254) {
          s.add(-(b - 251) * 256 - bytes[at++] - 108);
        } else {
          s.add(data.getInt32(at) / 0x10000);
          at += 4;
        }
        continue;
      }
      switch (b) {
        case 1 || 3 || 18 || 23: // hints, which are not needed
          _hints += s.length ~/ 2;
        case 19 || 20:
          _hints += s.length ~/ 2;
          at += (_hints + 7) ~/ 8;
        // The first move may have the width of the letter in front.
        case 21:
          _move(s[s.length - 2], s[s.length - 1]);
        case 22:
          _move(s.last, 0);
        case 4:
          _move(0, s.last);
        case 5:
          for (var i = 0; i + 1 < s.length; i += 2) {
            _line(s[i], s[i + 1]);
          }
        case 6 || 7:
          for (final (i, v) in s.indexed) {
            i.isEven == (b == 6) ? _line(v, 0) : _line(0, v);
          }
        case 8 || 24:
          var i = 0;
          for (; i + 5 < s.length; i += 6) {
            _curve(s[i], s[i + 1], s[i + 2], s[i + 3], s[i + 4], s[i + 5]);
          }
          if (b == 24) _line(s[i], s[i + 1]);
        case 25:
          var i = 0;
          for (; i + 7 < s.length; i += 2) {
            _line(s[i], s[i + 1]);
          }
          _curve(s[i], s[i + 1], s[i + 2], s[i + 3], s[i + 4], s[i + 5]);
        case 26:
          var i = s.length % 4;
          var dx = i == 1 ? s[0] : 0.0;
          for (; i + 3 < s.length; i += 4) {
            _curve(dx, s[i], s[i + 1], s[i + 2], 0, s[i + 3]);
            dx = 0;
          }
        case 27:
          var i = s.length % 4;
          var dy = i == 1 ? s[0] : 0.0;
          for (; i + 3 < s.length; i += 4) {
            _curve(s[i], dy, s[i + 1], s[i + 2], s[i + 3], 0);
            dy = 0;
          }
        case 30 || 31:
          var across = b == 31;
          for (var i = 0; i + 3 < s.length; i += 4) {
            final last = s.length - i == 5 ? s[i + 4] : 0.0;
            across
                ? _curve(s[i], 0, s[i + 1], s[i + 2], last, s[i + 3])
                : _curve(0, s[i], s[i + 1], s[i + 2], s[i + 3], last);
            across = !across;
          }
        case 10:
          _call(_local, depth);
          continue;
        case 29:
          _call(_font._global, depth);
          continue;
        case 11:
          return;
        case 14:
          _done = true;
        case 12:
          _flex(bytes[at++]);
      }
      s.clear();
    }
  }

  /// Two curves that are nearly a line.
  void _flex(int kind) {
    final s = _stack;
    switch (kind) {
      case 34:
        _curve(s[0], 0, s[1], s[2], s[3], 0);
        _curve(s[4], 0, s[5], -s[2], s[6], 0);
      case 35:
        _curve(s[0], s[1], s[2], s[3], s[4], s[5]);
        _curve(s[6], s[7], s[8], s[9], s[10], s[11]);
      case 36:
        _curve(s[0], s[1], s[2], s[3], s[4], 0);
        _curve(s[5], 0, s[6], s[7], s[8], -(s[1] + s[3] + s[7]));
      case 37:
        final dx = s[0] + s[2] + s[4] + s[6] + s[8];
        final dy = s[1] + s[3] + s[5] + s[7] + s[9];
        final across = dx.abs() > dy.abs();
        _curve(s[0], s[1], s[2], s[3], s[4], s[5]);
        _curve(
          s[6],
          s[7],
          s[8],
          s[9], //
          across ? s[10] : -dx,
          across ? -dy : s[10],
        );
    }
  }
}
