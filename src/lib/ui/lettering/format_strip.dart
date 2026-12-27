import 'package:flutter/material.dart';

import '../../domain/lettering/document.dart';
import '../../l10n/app_localizations.dart';
import '../../state/lettering.dart';
import '../../state/lettering_editor.dart';

/// The strip across the top: font, size, bold, italic, underline and
/// alignment, for the selection or what is typed next.
class FormatStrip extends StatefulWidget {
  const FormatStrip({
    super.key,
    required this.controller,
    required this.families,
    required this.favorites,
    required this.recent,
    required this.notifier,
    required this.editorFocus,
    required this.previewFamily,
  });

  final EditorController controller;
  final List<String> families;
  final List<String> favorites;
  final List<String> recent;
  final LetteringNotifier notifier;
  final FocusNode editorFocus;

  /// What Flutter knows a font by, to show its name in it.
  final String Function(String family) previewFamily;

  @override
  State<FormatStrip> createState() => _FormatStripState();
}

class _FormatStripState extends State<FormatStrip> {
  static const sizes = <double>[
    12,
    18,
    24,
    36,
    48,
    60,
    72,
    96,
    120,
    144,
    200,
    300,
  ];

  final _family = TextEditingController();
  final _familyFocus = FocusNode();
  final _familyMenu = MenuController();
  final _size = TextEditingController();
  final _sizeFocus = FocusNode();

  EditorController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.addListener(_sync);
    _familyFocus.addListener(_sync);
    _familyFocus.addListener(_selectName);
    _sizeFocus.addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    _c.removeListener(_sync);
    _family.dispose();
    _familyFocus.dispose();
    _size.dispose();
    _sizeFocus.dispose();
    super.dispose();
  }

  /// Shows the style at the selection, unless the field is being typed in.
  void _sync() {
    final style = _c.style;
    if (!_familyFocus.hasFocus && _family.text != style.family) {
      _family.text = style.family;
    }
    final size = _formatSize(style.size);
    if (!_sizeFocus.hasFocus && _size.text != size) _size.text = size;
    if (mounted) setState(() {});
  }

  /// The mouse was pressed outside the name of the font. Losing the focus puts
  /// back the name of the font in use, which would change the menu under a
  /// press in it. So that waits until the menu has closed.
  Object? _pressedOutside([EditableTextTapOutsideIntent? _]) {
    if (!mounted) return null;
    if (_familyMenu.isOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _pressedOutside());
    } else if (_familyFocus.hasFocus) {
      _familyFocus.unfocus();
    }
    return null;
  }

  /// When the name is clicked, for what is typed to take its place.
  void _selectName() {
    if (!_familyFocus.hasFocus) return;
    // The click puts the caret in it first.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_familyFocus.hasFocus) return;
      _family.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _family.text.length,
      );
    });
  }

  static String _formatSize(double size) =>
      size == size.roundToDouble() ? size.toInt().toString() : size.toString();

  void _apply(CharStyle Function(CharStyle) change) {
    _c.applyStyle(change);
    widget.editorFocus.requestFocus();
  }

  void _applySize(String text) {
    final size = double.tryParse(text.trim());
    if (size != null && size >= 4 && size <= 1000) {
      _apply((s) => s.copyWith(size: size));
    } else {
      _sync();
    }
  }

  /// The favorite fonts, then the recent ones, then every font, with
  /// headings if there are any of the first two. Those not installed now
  /// are left out.
  List<DropdownMenuEntry<String>> _fontMenu() {
    final installed = widget.families.toSet();
    final l10n = AppLocalizations.of(context);
    final favorites = widget.favorites.where(installed.contains).toList();
    final recent = widget.recent
        .where((f) => installed.contains(f) && !favorites.contains(f))
        .toList();
    if (favorites.isEmpty && recent.isEmpty) return _entries(widget.families);
    return [
      if (favorites.isNotEmpty) ...[
        _heading(l10n.textFontFavorites),
        ..._entries(favorites),
      ],
      if (recent.isNotEmpty) ...[
        _heading(l10n.textFontRecent),
        ..._entries(recent),
      ],
      _heading(l10n.textFontAll),
      ..._entries(widget.families),
    ];
  }

  List<DropdownMenuEntry<String>> _entries(List<String> families) => [
    for (final f in families)
      DropdownMenuEntry(
        value: f,
        label: f,
        labelWidget: Text(
          f,
          style: TextStyle(fontFamily: widget.previewFamily(f)),
          overflow: TextOverflow.ellipsis,
        ),
      ),
  ];

  static DropdownMenuEntry<String> _heading(String text) =>
      DropdownMenuEntry(value: '', label: text, enabled: false);

  /// As a name is typed: every font it is part of, once each.
  List<DropdownMenuEntry<String>> _matching(
    List<DropdownMenuEntry<String>> _,
    String typed,
  ) {
    final part = typed.trim().toLowerCase();
    if (part.isEmpty) return _fontMenu();
    return _entries([
      for (final f in widget.families)
        if (f.toLowerCase().contains(part)) f,
    ]);
  }

  /// The font to show as chosen: the one named, or else the first that
  /// starts with what is typed, or has it anywhere. None in a menu with
  /// headings, as the menu scrolls to it, and that one should open at the
  /// top, where the favorites are.
  static int? _nearest(List<DropdownMenuEntry<String>> entries, String typed) {
    final part = typed.trim().toLowerCase();
    if (part.isEmpty || entries.isEmpty || !entries.first.enabled) return null;
    for (final test in <bool Function(String)>[
      (f) => f == part,
      (f) => f.startsWith(part),
      (f) => f.contains(part),
    ]) {
      final i = entries.indexWhere(
        (e) => e.enabled && test(e.label.toLowerCase()),
      );
      if (i >= 0) return i;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final style = _c.style;
    final l10n = AppLocalizations.of(context);
    final favorite = widget.favorites.contains(style.family);
    final down = _c.document.flow.isDown;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Actions(
              actions: {
                EditableTextTapOutsideIntent:
                    CallbackAction<EditableTextTapOutsideIntent>(
                      onInvoke: _pressedOutside,
                    ),
              },
              child: DropdownMenu<String>(
                key: const Key('font'),
                controller: _family,
                focusNode: _familyFocus,
                menuController: _familyMenu,
                width: 260,
                menuHeight: 420,
                enableFilter: true,
                requestFocusOnTap: true,
                label: Text(l10n.textFont),
                inputDecorationTheme: const InputDecorationTheme(
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                dropdownMenuEntries: _fontMenu(),
                filterCallback: _matching,
                searchCallback: _nearest,
                onSelected: (family) {
                  if (family == null) return;
                  widget.notifier.fontChosen(family);
                  _apply((s) => s.copyWith(family: family));
                },
              ),
            ),
            IconButton(
              key: const Key('favorite'),
              tooltip: favorite
                  ? l10n.textFavoriteRemove(style.family)
                  : l10n.textFavoriteAdd(style.family),
              isSelected: favorite,
              icon: const Icon(Icons.star_border),
              selectedIcon: const Icon(Icons.star),
              onPressed: () {
                widget.notifier.toggleFavorite(style.family);
                widget.editorFocus.requestFocus();
              },
            ),
            SizedBox(
              width: 124,
              child: TextField(
                key: const Key('size'),
                controller: _size,
                focusNode: _sizeFocus,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: l10n.textSize,
                  suffixText: 'pt',
                  border: const OutlineInputBorder(),
                  suffixIcon: PopupMenuButton<double>(
                    tooltip: l10n.textSize,
                    icon: const Icon(Icons.arrow_drop_down),
                    itemBuilder: (_) => [
                      for (final s in sizes)
                        PopupMenuItem(
                          value: s,
                          child: Text('${_formatSize(s)} pt'),
                        ),
                    ],
                    onSelected: (s) =>
                        _apply((style) => style.copyWith(size: s)),
                  ),
                ),
                onSubmitted: _applySize,
                onTapOutside: (_) {
                  if (_sizeFocus.hasFocus) {
                    _applySize(_size.text);
                    _sizeFocus.unfocus();
                  }
                },
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: const Key('bold'),
                  tooltip: l10n.textBold,
                  isSelected: style.bold,
                  icon: const Icon(Icons.format_bold),
                  onPressed: () => _apply((s) => s.copyWith(bold: !style.bold)),
                ),
                IconButton(
                  key: const Key('italic'),
                  tooltip: l10n.textItalic,
                  isSelected: style.italic,
                  icon: const Icon(Icons.format_italic),
                  onPressed: () =>
                      _apply((s) => s.copyWith(italic: !style.italic)),
                ),
                IconButton(
                  key: const Key('underline'),
                  tooltip: l10n.textUnderline,
                  isSelected: style.underline,
                  icon: const Icon(Icons.format_underline),
                  onPressed: () =>
                      _apply((s) => s.copyWith(underline: !style.underline)),
                ),
              ],
            ),
            SegmentedButton<ParagraphAlign>(
              key: const Key('align'),
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: ParagraphAlign.left,
                  icon: Icon(
                    down ? Icons.align_vertical_top : Icons.format_align_left,
                  ),
                  tooltip: down ? l10n.textAlignTop : l10n.textAlignLeft,
                ),
                ButtonSegment(
                  value: ParagraphAlign.center,
                  icon: Icon(
                    down
                        ? Icons.align_vertical_center
                        : Icons.format_align_center,
                  ),
                  tooltip: down ? l10n.textAlignMiddle : l10n.textAlignCenter,
                ),
                ButtonSegment(
                  value: ParagraphAlign.right,
                  icon: Icon(
                    down
                        ? Icons.align_vertical_bottom
                        : Icons.format_align_right,
                  ),
                  tooltip: down ? l10n.textAlignBottom : l10n.textAlignRight,
                ),
                ButtonSegment(
                  value: ParagraphAlign.fill,
                  icon: RotatedBox(
                    quarterTurns: down ? 1 : 0,
                    child: const Icon(Icons.format_align_justify),
                  ),
                  tooltip: l10n.textAlignFill,
                ),
              ],
              selected: {_c.align},
              onSelectionChanged: (s) {
                _c.setAlign(s.first);
                widget.editorFocus.requestFocus();
              },
            ),
          ],
        ),
      ),
    );
  }
}
