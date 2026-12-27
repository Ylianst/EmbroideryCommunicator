import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/lettering/document.dart';
import '../domain/lettering/jumps.dart';
import '../domain/lettering/lettering_hoop.dart';
import '../domain/lettering/lettering_project.dart';
import '../domain/lettering/planner.dart';
import '../domain/lettering/sew_time.dart';
import '../domain/sewing/design_format.dart';
import '../domain/sewing/hoop.dart';
import '../domain/sewing/sewing_design.dart';
import '../services/letter_fonts.dart';
import 'lettering_editor.dart';
import 'preferences.dart';

/// The fonts the Text tab has.
final letterFontsProvider = Provider<LetterFonts>((ref) {
  final fonts = LetterFonts();
  ref.onDispose(fonts.dispose);
  return fonts;
});

/// What the Text tab has besides the text.
@immutable
class LetteringState {
  /// The hoop to show, or null for none.
  final LetteringHoop? hoop;

  /// Which side of the text the jumps go by, or null for straight on.
  final JumpSide? jumps;

  /// The speed of the machine, in stitches a minute, to say how long the
  /// sewing takes.
  final int perMinute;

  /// Fonts that were starred, in alphabetical order.
  final List<String> favorites;

  /// The fonts chosen last, the latest first.
  final List<String> recent;

  const LetteringState({
    this.hoop,
    this.jumps,
    this.perMinute = SewTime.usualSpeed,
    this.favorites = const [],
    this.recent = const [],
  });

  LetteringState _with({
    LetteringHoop? Function()? hoop,
    JumpSide? Function()? jumps,
    int? perMinute,
    List<String>? favorites,
    List<String>? recent,
  }) => LetteringState(
    hoop: hoop == null ? this.hoop : hoop(),
    jumps: jumps == null ? this.jumps : jumps(),
    perMinute: perMinute ?? this.perMinute,
    favorites: favorites ?? this.favorites,
    recent: recent ?? this.recent,
  );
}

final letteringProvider = NotifierProvider<LetteringNotifier, LetteringState>(
  LetteringNotifier.new,
);

/// Keeps the text and the choices made for it, here while another tab is looked
/// at, and in the preferences until the program is started again.
class LetteringNotifier extends Notifier<LetteringState> {
  /// How many fonts are kept as the last chosen.
  static const mostRecent = 5;

  static const _textKey = 'lettering_text';
  static const _speedKey = 'lettering_speed';
  static const _favoritesKey = 'lettering_favorite_fonts';
  static const _recentKey = 'lettering_recent_fonts';

  static const _startingStyle = CharStyle(family: 'Space Grotesk', size: 72);

  late EditorController editor;
  DesignFormat _format = DesignFormat.pes;

  // As in [state], which can't be read when this is disposed of.
  LetteringHoop? _hoop;
  JumpSide? _jumps;
  SharedPreferences? _prefs;
  Document? _kept;
  Timer? _keepSoon;

  @override
  LetteringState build() {
    final prefs = _prefs = ref.read(sharedPreferencesProvider);
    _hoop = LetteringHoop.of(Hoop.large);
    editor = EditorController(style: _startingStyle);
    if (prefs?.getString(_textKey) case final text?) {
      try {
        final project = LetteringProject.decode(utf8.encode(text));
        editor.load(project.document);
        _hoop = project.hoop;
        _jumps = project.jumps;
        _format = project.format;
      } on LetteringException {
        // Begin with none.
      }
    }
    _kept = editor.document;
    editor.addListener(_textChanged);
    ref.onDispose(() {
      if (_keepSoon?.isActive ?? false) _keep();
      editor.dispose();
    });
    return LetteringState(
      hoop: _hoop,
      jumps: _jumps,
      perMinute: prefs?.getInt(_speedKey) ?? SewTime.usualSpeed,
      favorites: prefs?.getStringList(_favoritesKey) ?? const [],
      recent: prefs?.getStringList(_recentKey) ?? const [],
    );
  }

  LetteringProject get project => LetteringProject(
    document: editor.document,
    hoop: _hoop,
    jumps: _jumps,
    format: _format,
  );

  void _textChanged() {
    if (identical(editor.document, _kept)) return;
    _keepSoon?.cancel();
    _keepSoon = Timer(const Duration(milliseconds: 500), _keep);
  }

  void _keep() {
    _keepSoon?.cancel();
    _kept = editor.document;
    final text = utf8.decode(project.encode());
    unawaited(_prefs?.setString(_textKey, text));
  }

  void open(LetteringProject project) {
    _format = project.format;
    _hoop = project.hoop;
    _jumps = project.jumps;
    state = state._with(hoop: () => _hoop, jumps: () => _jumps);
    editor.load(project.document);
    _keep();
  }

  void setHoop(LetteringHoop? hoop) {
    _hoop = hoop;
    state = state._with(hoop: () => hoop);
    _keep();
  }

  void setJumps(JumpSide? jumps) {
    _jumps = jumps;
    state = state._with(jumps: () => jumps);
    _keep();
  }

  void setPerMinute(int perMinute) {
    state = state._with(perMinute: perMinute);
    unawaited(_prefs?.setInt(_speedKey, perMinute));
  }

  /// Stars [family], or takes its star away.
  void toggleFavorite(String family) {
    final favorites = state.favorites.contains(family)
        ? [...state.favorites.where((f) => f != family)]
        : ([...state.favorites, family]
            ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase())));
    state = state._with(favorites: favorites);
    unawaited(_prefs?.setStringList(_favoritesKey, favorites));
  }

  /// [family] was chosen from the menu.
  void fontChosen(String family) {
    final recent = [
      family,
      ...state.recent.where((f) => f != family),
    ].take(mostRecent).toList();
    state = state._with(recent: recent);
    unawaited(_prefs?.setStringList(_recentKey, recent));
  }
}

/// [stitches] as a design like those read from files, all in black.
SewingDesign designOf(List<Stitch> stitches, String name) {
  const black = 20;
  return SewingDesign(
    name,
    [
      [for (final s in stitches) NeedlePoint(s.x, -s.y, afterMove: s.jump)],
    ],
    colors: const [black],
  );
}
