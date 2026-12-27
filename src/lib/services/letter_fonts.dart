import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

import '../domain/fonts/font_file.dart';
import '../domain/lettering/document.dart';
import 'system_fonts.dart';

/// The outlines of some letters in one style, at 1000 units to the em, y
/// upwards, as [FontFile.outline] has them, and where its underline goes.
class LetterOutlines {
  const LetterOutlines(
    this.glyphs,
    this.underlinePosition,
    this.underlineThickness,
  );

  /// By character. Missing where neither the font nor the one for letters it
  /// lacks has it; empty for one with nothing to draw.
  final Map<String, Float64List> glyphs;

  /// Below the baseline is negative.
  final double underlinePosition;
  final double underlineThickness;
}

/// One font, and how to get the file it is in.
class _Source {
  _Source(this.name, this.face, this._read);

  /// Tells it from every other.
  final String name;
  final FontFace face;
  final Future<Uint8List> Function() _read;

  late final Future<FontFile> file = _load();

  /// What Flutter knows it by, once it can draw with it.
  String? family;

  /// What is in [file], once it is there.
  FontFile? font;

  Future<FontFile> _load() async {
    final data = singleFont(await _read(), face.index);
    final font = FontFile(data);
    final alias = 'letters:$name';
    final loader = FontLoader(alias)
      ..addFont(Future.value(ByteData.sublistView(data)));
    await loader.load();
    family = alias;
    return this.font = font;
  }
}

/// How to have one style of a family: its font, and what that has to be made.
class _Look {
  _Look(this.source, {required this.bold, required this.italic})
    : weight = source.face.nearestWeight(bold ? 700 : 400);

  final _Source source;
  final bool bold;
  final bool italic;
  final double weight;

  /// Whether it is to be made bolder than it is, or slanted.
  bool get thicken => bold && weight < 600;
  bool get slant => italic && !source.face.italic;
}

/// The fonts that text can be in: those that come with the program, and those
/// installed on this computer. The editor draws with the very files that the
/// stitches are made from, whatever else goes by the same name.
class LetterFonts extends ChangeNotifier {
  LetterFonts({Future<List<SystemFace>> Function()? find, AssetBundle? bundle})
    : _find = find ?? findSystemFonts,
      _bundle = bundle ?? rootBundle;

  final Future<List<SystemFace>> Function() _find;
  final AssetBundle _bundle;
  final _byFamily = <String, List<_Source>>{};
  final _cache = <(CharStyle, String, bool), Float64List?>{};
  List<String> _families = const [];
  bool _disposed = false;

  /// In alphabetical order. Empty until [load] is done.
  List<String> get families => _families;

  static const _folder = 'assets/fonts/';

  /// The fonts that come with the program, and what is known of them without
  /// opening them, as the largest is 9 MB.
  static const _bundled = <(String file, FontFace face)>[
    ('Chewy/Chewy-Regular', _Bundled('Chewy')),
    ('DynaPuff/DynaPuff-Variable', _Bundled('DynaPuff', weights: (400, 700))),
    ('Goldman/Goldman-Regular', _Bundled('Goldman')),
    ('Goldman/Goldman-Bold', _Bundled('Goldman', weight: 700)),
    ('Iceland/Iceland-Regular', _Bundled('Iceland')),
    ('Lilita_One/LilitaOne-Regular', _Bundled('Lilita One')),
    (
      'Noto_Sans_JP/NotoSansJP-Variable',
      _Bundled(fallbackFamily, weights: (100, 900)),
    ),
    ('Old_Standard_TT/OldStandardTT-Regular', _Bundled('Old Standard TT')),
    (
      'Old_Standard_TT/OldStandardTT-Bold',
      _Bundled('Old Standard TT', weight: 700),
    ),
    (
      'Old_Standard_TT/OldStandardTT-Italic',
      _Bundled('Old Standard TT', italic: true),
    ),
    ('Orbitron/Orbitron-Variable', _Bundled('Orbitron', weights: (400, 900))),
    ('PT_Serif/PTSerif-Regular', _Bundled('PT Serif')),
    ('PT_Serif/PTSerif-Bold', _Bundled('PT Serif', weight: 700)),
    ('PT_Serif/PTSerif-Italic', _Bundled('PT Serif', italic: true)),
    (
      'PT_Serif/PTSerif-BoldItalic',
      _Bundled('PT Serif', weight: 700, italic: true),
    ),
    (
      'Space_Grotesk/SpaceGrotesk-Variable',
      _Bundled('Space Grotesk', weights: (300, 700)),
    ),
    ('Special_Elite/SpecialElite-Regular', _Bundled('Special Elite')),
  ];

  /// The licences of those fonts, for the page the About box leads to.
  static Stream<LicenseEntry> licenses() async* {
    for (final (folder, name) in {
      for (final (file, face) in _bundled) (file.split('/').first, face.family),
    }) {
      const apache = {'Chewy', 'Special_Elite'};
      final file = apache.contains(folder) ? 'LICENSE.txt' : 'OFL.txt';
      yield LicenseEntryWithLineBreaks([
        name,
      ], await rootBundle.loadString('$_folder$folder/$file'));
    }
  }

  late final Future<void> _loaded = _loadAll();

  /// Finds out what fonts there are.
  Future<void> load() => _loaded;

  Future<void> _loadAll() async {
    for (final (file, face) in _bundled) {
      (_byFamily[face.family] ??= []).add(
        _Source(file, face, () async {
          final data = await _bundle.load('$_folder$file.ttf');
          return Uint8List.sublistView(data);
        }),
      );
    }
    final own = {..._byFamily.keys};
    _list();
    final List<SystemFace> found;
    try {
      found = await _find();
    } catch (_) {
      return; // Those that come with the program will do.
    }
    for (final (:path, :face) in found) {
      // The Mac's own, which other programs don't offer either.
      if (own.contains(face.family) || face.family == 'System Font') continue;
      (_byFamily[face.family] ??= []).add(
        _Source('$path#${face.index}', face, () => readSystemFont(path)),
      );
    }
    _list();
  }

  void _list() {
    if (_disposed) return;
    _families = _byFamily.keys.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// What Flutter is to draw a regular [family] with, for a menu of them.
  String previewFamily(String family) =>
      _look(family, bold: false, italic: false)?.source.family ?? family;

  /// Gets the fonts that come with the program, but the largest.
  Future<void> prepareBundled() async {
    await load();
    for (final (file, face) in _bundled) {
      if (face.family == fallbackFamily) continue;
      final source = _byFamily[face.family]!.firstWhere((s) => s.name == file);
      if (source.family == null) await source.file;
    }
    if (!_disposed) notifyListeners();
  }

  bool has(String family) => _byFamily.containsKey(family);

  /// The font of [family] nearest to the style wanted: italic or not before
  /// all else but being letters, then as wide as usual, then as bold.
  _Look? _look(String family, {required bool bold, required bool italic}) {
    final sources = _byFamily[family] ?? _byFamily[fallbackFamily];
    if (sources == null) return null;
    double distance(_Source s) =>
        (s.face.symbols ? 1e7 : 0) +
        (s.face.italic == italic ? 0 : 1e6) +
        (s.face.width - 5).abs() * 1e4 +
        (s.face.nearestWeight(bold ? 700 : 400) - (bold ? 700 : 400)).abs();
    var best = sources.first;
    for (final s in sources.skip(1)) {
      if (distance(s) < distance(best)) best = s;
    }
    return _Look(best, bold: bold, italic: italic);
  }

  /// Those that draw [style]: its own, and the one for letters that lacks.
  List<_Look> _looks(CharStyle style) => [
    for (final family in {style.family, fallbackFamily})
      ?_look(family, bold: style.bold, italic: style.italic),
  ];

  /// How the editor draws [style]. Ligatures, and letters that change with
  /// those beside them, are off, because the stitches are made a letter at a
  /// time. Until its font is there the system's of that
  /// name is used.
  TextStyle textStyle(CharStyle style) {
    final [own, ...others] = switch (_looks(style)) {
      [] => const <_Look?>[null],
      final looks => looks,
    };
    final double weight = own?.weight ?? (style.bold ? 700 : 400);
    return TextStyle(
      fontFamily: own?.source.family ?? style.family,
      fontFamilyFallback: [
        for (final other in others) other?.source.family ?? fallbackFamily,
      ],
      fontSize: style.size,
      fontWeight: style.bold ? FontWeight.bold : FontWeight.normal,
      // This is for the font for letters it lacks, too.
      fontVariations: [FontVariation.weight(weight)],
      // Asking for it would slant some that are italic but don't say so in
      // every way they could.
      fontStyle: (own?.slant ?? style.italic)
          ? FontStyle.italic
          : FontStyle.normal,
      decoration: style.underline
          ? TextDecoration.underline
          : TextDecoration.none,
      color: const Color(0xFF000000),
      fontFeatures: const [
        FontFeature.disable('liga'),
        FontFeature.disable('clig'),
        FontFeature.disable('calt'),
      ],
    );
  }

  /// Gets the fonts that [document] is drawn with. True if one of them was not
  /// there before, so that it has to be laid out again.
  Future<bool> prepare(Document document) async {
    await load();
    var changed = false;
    final letters = <CharStyle, Set<int>>{};
    for (final (from, to) in document.runs(0, document.length)) {
      final style = document.styles[from].copyWith(size: 1, underline: false);
      (letters[style] ??= {}).addAll(document.text.substring(from, to).runes);
    }
    for (final MapEntry(key: style, value: runes) in letters.entries) {
      for (final look in _looks(style)) {
        changed = changed || look.source.family == null;
        final font = await look.source.file;
        runes.removeWhere(
          (r) => r <= 0x20 || r == 0x3000 || font.glyphFor(r) != null,
        );
        if (runes.isEmpty) break; // The next is not needed.
      }
    }
    return changed;
  }

  /// Whether the font that draws [character] in [style] has another shape of
  /// it for columns. Not before that font is there.
  bool hasVertical(CharStyle style, String character) {
    for (final look in _looks(style)) {
      final font = look.source.font;
      if (font == null) return false;
      final glyph = font.glyphFor(character.runes.first);
      if (glyph != null) return font.verticalOf(glyph) != null;
    }
    return false;
  }

  /// The outlines of [characters] in [style], or if [vertical], of the shapes
  /// that their font has of them for columns.
  Future<LetterOutlines> outlines(
    CharStyle style,
    Set<String> characters, {
    bool vertical = false,
  }) async {
    await load();
    final looks = _looks(style);
    final glyphs = <String, Float64List>{};
    // How much bolder one is made depends on its size.
    final kind = style.copyWith(
      size: style.bold ? style.size : 1,
      underline: false,
    );
    for (final c in characters) {
      final key = (kind, c, vertical);
      if (!_cache.containsKey(key)) {
        _cache[key] = await _outline(looks, c, style.size, vertical);
      }
      if (_cache[key] case final outline?) glyphs[c] = outline;
    }
    final own = looks.isEmpty ? null : await looks.first.source.file;
    return LetterOutlines(
      glyphs,
      own?.underlinePosition ?? -100,
      own?.underlineThickness ?? 50,
    );
  }

  static Future<Float64List?> _outline(
    List<_Look> looks,
    String character,
    double size,
    bool vertical,
  ) async {
    for (final look in looks) {
      final font = await look.source.file;
      final glyph = font.glyphFor(character.runes.first);
      if (glyph == null) continue;
      // As Skia does it for the editor: by 1/24 of the size at 9 points, and
      // by 1/32 from 36 points on.
      final t = ((size - 9) / 27).clamp(0, 1);
      return font.outline(
        vertical ? font.verticalOf(glyph) ?? glyph : glyph,
        weight: look.weight,
        bolder: look.thicken ? 1000 * (1 / 24 + (1 / 32 - 1 / 24) * t) : 0,
        slant: look.slant ? 0.25 : 0,
      );
    }
    return null;
  }
}

class _Bundled extends FontFace {
  const _Bundled(
    String family, {
    super.weight = 400,
    super.italic = false,
    super.weights,
  }) : super(index: 0, family: family, width: 5);
}
