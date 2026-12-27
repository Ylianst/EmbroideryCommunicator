import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/lettering/document.dart';
import '../../domain/lettering/geometry.dart';
import '../../domain/lettering/jumps.dart';
import '../../domain/lettering/lettering_hoop.dart';
import '../../domain/lettering/lettering_project.dart';
import '../../domain/lettering/planner.dart';
import '../../l10n/app_localizations.dart';
import '../../services/letter_fonts.dart';
import '../../state/lettering.dart';
import '../../state/lettering_editor.dart';
import '../../state/remote_embroidery.dart';
import '../save_design.dart';
import 'document_layout.dart';
import 'flow_button.dart';
import 'format_strip.dart';
import 'hoop_button.dart';
import 'jump_button.dart';
import 'preview_dialog.dart';
import 'rich_editor.dart';
import 'text_shapes.dart';

List<Stitch> _plan((List<Shape>, List<Place>, JumpSide?, TextFlow) text) =>
    planStitches(text.$1, places: text.$2, jumps: text.$3, flow: text.$4);

/// Text to be typed and turned into stitches, which can be saved as a design
/// or put in the hoop of the Remote Control Embroidery tab. [onSent] is called
/// after that.
class TextTab extends ConsumerStatefulWidget {
  const TextTab({super.key, this.onSent});

  final VoidCallback? onSent;

  @override
  ConsumerState<TextTab> createState() => _TextTabState();
}

class _TextTabState extends ConsumerState<TextTab> {
  final _focus = FocusNode();
  late final LetterFonts _fonts = ref.read(letterFontsProvider);
  late final LetteringNotifier _lettering = ref.read(
    letteringProvider.notifier,
  );
  late final EditorController _editor = _lettering.editor;
  bool _rendering = false;

  /// What the letters cover, in mm, or null with none to sew.
  Size? _size;

  /// A word too wide for its line, if there is one.
  String? _splitWord;

  /// Letters that no font has.
  Set<String> _missing = const {};
  Timer? _measureSoon;

  @override
  void initState() {
    super.initState();
    _editor.addListener(_measure);
    _fonts.addListener(_fontsChanged);
    unawaited(_start());
  }

  Future<void> _start() async {
    await _fonts.prepareBundled();
    if (mounted) _measure();
  }

  @override
  void dispose() {
    _measureSoon?.cancel();
    _editor.removeListener(_measure);
    _fonts.removeListener(_fontsChanged);
    _focus.dispose();
    super.dispose();
  }

  void _fontsChanged() => setState(() {});

  /// Works out the size of the letters, once the typing pauses, and gets the
  /// fonts they need.
  void _measure() {
    _measureSoon?.cancel();
    _measureSoon = Timer(const Duration(milliseconds: 150), () async {
      final document = _editor.document;
      Size? size;
      String? splitWord;
      var missing = const <String>{};
      try {
        // Text in another font may wrap elsewhere.
        if (await _fonts.prepare(document) && mounted) setState(() {});
        if (document.text.trim().isNotEmpty) {
          final length = _editor.lineLength;
          splitWord = TextLayout.of(
            document,
            length,
            _fonts.textStyle,
            hasVertical: _fonts.hasVertical,
          ).splitWord;
          final found = await textShapes(document, length, _fonts);
          size = sizeOf(
            found.shapes,
            places: found.places,
            jumps: ref.read(letteringProvider).jumps,
            flow: document.flow,
          );
          missing = found.missing;
        }
      } catch (_) {
        // Making the stitches will say what is wrong.
      }
      if (!mounted || !identical(document, _editor.document)) return;
      if (size == _size &&
          splitWord == _splitWord &&
          setEquals(missing, _missing)) {
        return;
      }
      setState(() {
        _size = size;
        _splitWord = splitWord;
        _missing = missing;
      });
    });
  }

  void _say(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));

  Future<void> _render() async {
    final l10n = AppLocalizations.of(context);
    final document = _editor.document;
    final jumps = ref.read(letteringProvider).jumps;
    if (document.text.trim().isEmpty) return _say(l10n.textTypeFirst);
    setState(() => _rendering = true);
    final List<Stitch> stitches;
    try {
      final (:shapes, :places, missing: _) = await textShapes(
        document,
        _editor.lineLength,
        _fonts,
      );
      stitches = await compute(_plan, (shapes, places, jumps, document.flow));
    } catch (e) {
      if (mounted) _say(l10n.textRenderError('$e'));
      return;
    } finally {
      if (mounted) setState(() => _rendering = false);
    }
    if (!mounted) return;
    if (stitches.isEmpty) return _say(l10n.textNothing);
    final settings = ref.read(letteringProvider);
    final use = await showPreview(
      context,
      stitches,
      hoop: settings.hoop,
      perMinute: settings.perMinute,
      onPerMinute: _lettering.setPerMinute,
    );
    if (!mounted) return;
    final design = designOf(stitches, suggestedName(document.text));
    switch (use) {
      case StitchUse.save:
        await saveDesignAs(context, ref, design);
      case StitchUse.send:
        ref.read(remoteEmbroideryProvider.notifier).addDesign(design);
        widget.onSent?.call();
        return;
      case null:
        break;
    }
    if (mounted) _focus.requestFocus();
  }

  Future<void> _open() async {
    final l10n = AppLocalizations.of(context);
    final file = await openFile(acceptedTypeGroups: [_fileType(l10n)]);
    if (file == null) return;
    final LetteringProject project;
    try {
      project = LetteringProject.decode(await file.readAsBytes());
    } on LetteringException catch (e) {
      if (!mounted) return;
      return _say(switch (e.error) {
        LetteringError.notLettering => l10n.textNotSavedText(file.name),
        LetteringError.newer => l10n.textNewer(file.name),
        LetteringError.damaged => l10n.textDamaged(file.name),
      });
    }
    await _fonts.load();
    if (!mounted) return;
    _lettering.open(project);
    final missing = {
      for (final style in project.document.styles)
        if (!_fonts.has(style.family)) style.family,
    };
    if (missing.isNotEmpty) _say(l10n.textMissingFonts(missing.join(', ')));
    _focus.requestFocus();
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    final project = _lettering.project;
    const extension = '.${LetteringProject.extension}';
    final suggested = '${suggestedName(project.document.text)}$extension';
    var path = '';
    // A browser puts it with the downloads.
    if (!kIsWeb) {
      final location = await getSaveLocation(
        acceptedTypeGroups: [_fileType(l10n)],
        suggestedName: suggested,
      );
      if (location == null || !mounted) return;
      path = location.path;
      if (!path.toLowerCase().endsWith(extension)) path += extension;
      // Not every system has asked, and none about a name changed here.
      if ((path != location.path ||
              defaultTargetPlatform == TargetPlatform.linux) &&
          !await confirmReplacing(context, path)) {
        return;
      }
    }
    final name = kIsWeb ? suggested : path.split(RegExp(r'[/\\]')).last;
    try {
      await XFile.fromData(project.encode(), name: name).saveTo(path);
      if (mounted) _say(l10n.savedFile(name));
    } catch (e) {
      if (mounted) _say(l10n.saveFileError(name, '$e'));
    }
    if (mounted) _focus.requestFocus();
  }

  XTypeGroup _fileType(AppLocalizations l10n) => XTypeGroup(
    label: l10n.textTab,
    extensions: const [LetteringProject.extension],
  );

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(letteringProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FormatStrip(
          controller: _editor,
          families: _fonts.families,
          favorites: settings.favorites,
          recent: settings.recent,
          notifier: _lettering,
          editorFocus: _focus,
          previewFamily: _fonts.previewFamily,
        ),
        const Divider(height: 1),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _CommandPanel(
                editor: _editor,
                onFlow: _focus.requestFocus,
                rendering: _rendering,
                onRender: _render,
                onScale: (factor) {
                  _editor.scaleAll(factor);
                  _focus.requestFocus();
                },
                hoop: settings.hoop,
                onHoop: (hoop) {
                  _lettering.setHoop(hoop);
                  _measure();
                  _focus.requestFocus();
                },
                jumps: settings.jumps,
                onJumps: (side) {
                  _lettering.setJumps(side);
                  _measure();
                  _focus.requestFocus();
                },
                onOpen: _open,
                onSave: _save,
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: ColoredBox(
                        color: Colors.white,
                        // A window of another width wraps the text elsewhere.
                        child:
                            NotificationListener<SizeChangedLayoutNotification>(
                              onNotification: (_) {
                                _measure();
                                return true;
                              },
                              child: SizeChangedLayoutNotifier(
                                child: RichEditor(
                                  controller: _editor,
                                  focusNode: _focus,
                                  textStyle: _fonts.textStyle,
                                  hasVertical: _fonts.hasVertical,
                                  hoop: settings.hoop,
                                ),
                              ),
                            ),
                      ),
                    ),
                    const Divider(height: 1),
                    _SizeBar(
                      size: _size,
                      splitWord: _splitWord,
                      missing: _missing,
                      hoop: settings.hoop,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Under the editor: how big the design is, and what is wrong with it.
class _SizeBar extends StatelessWidget {
  const _SizeBar({
    required this.size,
    required this.splitWord,
    required this.missing,
    required this.hoop,
  });

  final Size? size;
  final String? splitWord;
  final Set<String> missing;
  final LetteringHoop? hoop;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final size = this.size;
    final problems = [
      if (size != null) ?hoopProblem(l10n, hoop, size.width, size.height),
      if (splitWord case final word?) l10n.textSplitWord(word),
      if (missing.isNotEmpty) l10n.textMissing(missing.join(' ')),
    ];
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: problems.isEmpty
          ? scheme.surfaceContainerLow
          : scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(
          [
            size == null
                ? l10n.textNothing
                : l10n.textDesignSize(
                    size.width.toStringAsFixed(1),
                    size.height.toStringAsFixed(1),
                  ),
            if (problems.isNotEmpty) problems.join('; '),
          ].join(': '),
          key: const Key('design size'),
          style: TextStyle(
            fontSize: 13,
            color: problems.isEmpty
                ? scheme.onSurfaceVariant
                : scheme.onErrorContainer,
          ),
        ),
      ),
    );
  }
}

class _CommandPanel extends StatelessWidget {
  const _CommandPanel({
    required this.editor,
    required this.onFlow,
    required this.rendering,
    required this.onRender,
    required this.onScale,
    required this.hoop,
    required this.onHoop,
    required this.jumps,
    required this.onJumps,
    required this.onOpen,
    required this.onSave,
  });

  final EditorController editor;
  final VoidCallback onFlow;
  final bool rendering;
  final VoidCallback onRender;
  final ValueChanged<double> onScale;
  final LetteringHoop? hoop;
  final ValueChanged<LetteringHoop?> onHoop;
  final JumpSide? jumps;
  final ValueChanged<JumpSide?> onJumps;
  final VoidCallback onOpen;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    Widget button(
      IconData icon,
      String label,
      String tip,
      VoidCallback? onPressed,
    ) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Tooltip(
        message: tip,
        child: FilledButton.tonalIcon(
          style: FilledButton.styleFrom(
            alignment: Alignment.centerLeft,
            minimumSize: const Size.fromHeight(44),
          ),
          icon: Icon(icon),
          label: Text(label),
          onPressed: onPressed,
        ),
      ),
    );
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: SizedBox(
        width: 200,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              button(
                Icons.gesture,
                rendering ? l10n.textRendering : l10n.textRender,
                l10n.textRenderHint,
                rendering ? null : onRender,
              ),
              button(
                Icons.text_increase,
                l10n.textBigger,
                l10n.textBiggerHint,
                () => onScale(1.1),
              ),
              button(
                Icons.text_decrease,
                l10n.textSmaller,
                l10n.textSmallerHint,
                () => onScale(1 / 1.1),
              ),
              HoopButton(hoop: hoop, onChanged: onHoop),
              const SizedBox(height: 8),
              FlowButton(controller: editor, onChanged: onFlow),
              const SizedBox(height: 8),
              ListenableBuilder(
                listenable: editor,
                builder: (context, _) => JumpButton(
                  jumps: jumps,
                  flow: editor.document.flow,
                  onChanged: onJumps,
                ),
              ),
              const Divider(height: 24),
              button(
                Icons.folder_open,
                l10n.textOpen,
                l10n.textOpenHint,
                onOpen,
              ),
              button(
                Icons.save_outlined,
                l10n.textSave,
                l10n.textSaveHint,
                onSave,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
