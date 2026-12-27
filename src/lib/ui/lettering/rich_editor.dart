import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/lettering/document.dart';
import '../../domain/lettering/lettering_hoop.dart';
import 'column_layout.dart';
import 'document_layout.dart';
import '../../state/lettering_editor.dart';
import 'hoop_painting.dart';

/// The text editor: typing, selecting with the mouse and keys, copying,
/// pasting, and dragging the selection to move it (with Option held, to copy
/// it).
///
/// Typed text comes through the system's input method, so dead keys and
/// Japanese, Chinese and Korean input work. Shortcuts, the arrows, delete
/// and return are handled here, except while the input method is composing,
/// when every key goes to it.
///
/// With a [hoop], the text is as wide as it and in the middle of it, as the
/// machine will put it, and all of the hoop is in view, made smaller if need
/// be. Without one, the text is as wide as the editor. Text in columns is as
/// high as they are instead.
class RichEditor extends StatefulWidget {
  const RichEditor({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.textStyle,
    required this.hasVertical,
    this.hoop,
  });

  final EditorController controller;
  final FocusNode focusNode;

  /// How each style is drawn.
  final TextStyle Function(CharStyle) textStyle;

  /// Whether a letter has another shape in columns.
  final HasVertical hasVertical;
  final LetteringHoop? hoop;

  @override
  State<RichEditor> createState() => RichEditorState();
}

class RichEditorState extends State<RichEditor>
    with TextInputClient, DeltaTextInputClient {
  static const double padding = 24;

  final _scroll = ScrollController();
  final _paper = GlobalKey();

  /// The input method, while the editor has the keyboard.
  TextInputConnection? _input;

  /// The text, selection and composing the input method was last told of,
  /// or itself said.
  TextEditingValue _told = TextEditingValue.empty;
  TextLayout? _layout;

  /// Where the layout's top left is drawn, and how much smaller it is.
  Offset _origin = const Offset(padding, padding);
  double _scale = 1;

  Rect _toView(Rect r) => Rect.fromLTRB(
    _origin.dx + r.left * _scale,
    _origin.dy + r.top * _scale,
    _origin.dx + r.right * _scale,
    _origin.dy + r.bottom * _scale,
  );

  Offset _toLayout(Offset view) => (view - _origin) / _scale;

  Timer? _blink;
  bool _caretOn = true;

  // The mouse.
  int _clicks = 0;
  Duration _lastClick = Duration.zero;
  Offset _lastClickAt = Offset.zero;
  int _anchor = 0;
  (int, int)? _anchorRange;
  bool _dragging = false;
  bool _pressedInSelection = false;
  Offset _pressedAt = Offset.zero;
  int? _dropAt;

  /// From line to line the arrows keep to the place along it that they started
  /// at.
  double? _along;

  EditorController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.addListener(_changed);
    widget.focusNode.addListener(_focusChanged);
    _scroll.addListener(_tellGeometry);
    if (widget.focusNode.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _focusChanged());
    }
  }

  @override
  void didUpdateWidget(RichEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    _c.removeListener(_changed);
    widget.focusNode.removeListener(_focusChanged);
    _closeInput();
    _blink?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    setState(() {});
    _restartBlink();
    _tellValue();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _showCaret();
      _tellGeometry();
    });
  }

  void _focusChanged() {
    if (!mounted) return;
    widget.focusNode.hasFocus ? _openInput() : _closeInput();
    _restartBlink();
    setState(() {});
  }

  // MARK: the input method

  TextEditingValue get _value => TextEditingValue(
    text: _c.document.text,
    selection: _c.selection,
    composing: _c.composing,
  );

  bool get _inputOpen => _input?.attached ?? false;

  void _openInput() {
    if (_inputOpen) return;
    _input = TextInput.attach(
      this,
      TextInputConfiguration(
        viewId: View.of(context).viewId,
        inputType: TextInputType.multiline,
        inputAction: TextInputAction.newline,
        enableDeltaModel: true,
        autocorrect: false,
        enableSuggestions: false,
      ),
    );
    _told = _value;
    _input!
      ..setEditingState(_told)
      ..show();
    WidgetsBinding.instance.addPostFrameCallback((_) => _tellGeometry());
  }

  void _closeInput() {
    if (_inputOpen) _input!.close();
    _input = null;
  }

  /// Tells the input method of a change it did not make itself.
  void _tellValue() {
    if (!_inputOpen) return;
    final value = _value;
    if (value == _told) return;
    _told = value;
    _input!.setEditingState(value);
  }

  /// Tells the input method where the text is on the screen, so that the
  /// window of kanji to choose from opens beside it.
  void _tellGeometry() {
    final layout = _layout;
    final paper = _paper.currentContext?.findRenderObject();
    if (!_inputOpen ||
        layout == null ||
        paper is! RenderBox ||
        !paper.attached) {
      return;
    }
    _input!.setEditableSizeAndTransform(paper.size, paper.getTransformTo(null));
    final caret = _toView(layout.caretRect(_c.selection.extentOffset));
    _input!.setCaretRect(caret);
    var composing = caret;
    if (_c.isComposing) {
      final rects = layout.selectionRects(_c.composing.start, _c.composing.end);
      if (rects.isNotEmpty) {
        composing = _toView(rects.reduce((a, b) => a.expandToInclude(b)));
      }
    }
    _input!.setComposingRect(composing);
  }

  @override
  TextEditingValue get currentTextEditingValue => _value;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValueWithDeltas(List<TextEditingDelta> deltas) {
    for (final delta in deltas) {
      if (delta.oldText != _c.document.text) {
        // Out of step: tell it what the text really is.
        _told = TextEditingValue.empty;
        _tellValue();
        return;
      }
      _told = delta.apply(_told.copyWith(text: delta.oldText));
      switch (delta) {
        case TextEditingDeltaInsertion(
          :final insertionOffset,
          :final textInserted,
        ):
          _c.inputMethodEdit(
            insertionOffset,
            insertionOffset,
            textInserted,
            delta.selection,
            delta.composing,
          );
        case TextEditingDeltaDeletion(:final deletedRange):
          _c.inputMethodEdit(
            deletedRange.start,
            deletedRange.end,
            '',
            delta.selection,
            delta.composing,
          );
        case TextEditingDeltaReplacement(
          :final replacedRange,
          :final replacementText,
        ):
          _c.inputMethodEdit(
            replacedRange.start,
            replacedRange.end,
            replacementText,
            delta.selection,
            delta.composing,
          );
        case TextEditingDeltaNonTextUpdate():
          _c.inputMethodSelect(delta.selection, delta.composing);
      }
    }
  }

  /// The whole text at once, as some input methods send it: the part that
  /// differs is what changed.
  @override
  void updateEditingValue(TextEditingValue value) {
    final old = _c.document.text;
    final text = value.text;
    _told = value;
    if (text == old) {
      _c.inputMethodSelect(value.selection, value.composing);
      return;
    }
    var from = 0;
    while (from < old.length &&
        from < text.length &&
        old.codeUnitAt(from) == text.codeUnitAt(from)) {
      from++;
    }
    var tail = 0;
    while (tail < old.length - from &&
        tail < text.length - from &&
        old.codeUnitAt(old.length - 1 - tail) ==
            text.codeUnitAt(text.length - 1 - tail)) {
      tail++;
    }
    _c.inputMethodEdit(
      from,
      old.length - tail,
      text.substring(from, text.length - tail),
      value.selection,
      value.composing,
    );
  }

  @override
  void performAction(TextInputAction action) {}

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void connectionClosed() {
    _input = null;
  }

  void _restartBlink() {
    _blink?.cancel();
    _caretOn = true;
    if (!widget.focusNode.hasFocus) return;
    _blink = Timer.periodic(const Duration(milliseconds: 530), (_) {
      if (mounted) setState(() => _caretOn = !_caretOn);
    });
  }

  /// Scrolls the caret into view.
  void _showCaret() {
    final layout = _layout;
    if (layout == null || !_scroll.hasClients) return;
    final caret = _toView(layout.caretRect(_c.selection.extentOffset));
    final view = _scroll.position;
    final (from, to) = layout.isDown
        ? (caret.left, caret.right)
        : (caret.top, caret.bottom);
    if (from < view.pixels) {
      _scroll.jumpTo(from.clamp(0, view.maxScrollExtent));
    } else if (to > view.pixels + view.viewportDimension) {
      _scroll.jumpTo(
        (to - view.viewportDimension + padding).clamp(0, view.maxScrollExtent),
      );
    }
  }

  int _offsetAt(Offset local) => _layout!.offsetAt(_toLayout(local));

  // MARK: keys

  /// What [key] does in columns is what this does in lines across: along the
  /// line, or to another.
  LogicalKeyboardKey _asAcross(LogicalKeyboardKey key) {
    final flow = _c.document.flow;
    if (!flow.isDown) return key;
    final leftward = flow == TextFlow.columnsFromRight;
    return switch (key) {
      LogicalKeyboardKey.arrowUp => LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowDown => LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowLeft =>
        leftward ? LogicalKeyboardKey.arrowDown : LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowRight =>
        leftward ? LogicalKeyboardKey.arrowUp : LogicalKeyboardKey.arrowDown,
      _ => key,
    };
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    // Every key is the input method's while it composes, and no shortcut
    // may take it on the way.
    if (_c.isComposing) return KeyEventResult.skipRemainingHandlers;
    final keys = HardwareKeyboard.instance;
    final mac = switch (defaultTargetPlatform) {
      TargetPlatform.macOS || TargetPlatform.iOS => true,
      _ => false,
    };
    // Control and Alt together are AltGr, which types characters.
    final command = mac
        ? keys.isMetaPressed || keys.isControlPressed
        : keys.isControlPressed && !keys.isAltPressed;
    final shift = keys.isShiftPressed;
    // What makes the arrows and delete go by words.
    final byWord = mac ? keys.isAltPressed : keys.isControlPressed;
    final key = _asAcross(event.logicalKey);
    final layout = _layout;
    if (key != LogicalKeyboardKey.arrowUp &&
        key != LogicalKeyboardKey.arrowDown) {
      _along = null;
    }

    if (command) {
      final letter =
          event.character?.toLowerCase() ?? key.keyLabel.toLowerCase();
      switch (letter) {
        case 'a':
          _c.selectAll();
        case 'c':
          _c.copy();
        case 'x':
          _c.cut();
        case 'v':
          _c.paste();
        case 'z':
          shift ? _c.redo() : _c.undo();
        case 'y':
          _c.redo();
        case 'b':
          _c.applyStyle((s) => s.copyWith(bold: !_c.style.bold));
        case 'i':
          _c.applyStyle((s) => s.copyWith(italic: !_c.style.italic));
        case 'u':
          _c.applyStyle((s) => s.copyWith(underline: !_c.style.underline));
        default:
          if (!mac) return _onOtherKey(event, shift: shift, byWord: byWord);
          if (key == LogicalKeyboardKey.arrowLeft ||
              key == LogicalKeyboardKey.arrowRight) {
            final (lineStart, lineEnd) = layout!.lineAt(
              _c.selection.extentOffset,
            );
            var to = key == LogicalKeyboardKey.arrowLeft ? lineStart : lineEnd;
            // A line that wraps ends with its space; stop before it.
            if (to > lineStart &&
                to < _c.document.length &&
                _c.document.text[to - 1] == ' ') {
              to--;
            }
            _c.moveTo(to, extend: shift);
          } else if (key == LogicalKeyboardKey.arrowUp) {
            _c.moveTo(0, extend: shift);
          } else if (key == LogicalKeyboardKey.arrowDown) {
            _c.moveTo(_c.document.length, extend: shift);
          } else if (key == LogicalKeyboardKey.backspace) {
            final (lineStart, _) = layout!.lineAt(_c.selection.extentOffset);
            if (_c.selection.isCollapsed && lineStart < _c.start) {
              _c.select(
                TextSelection(baseOffset: _c.start, extentOffset: lineStart),
              );
            }
            _c.deleteBackward();
          } else {
            return KeyEventResult.ignored;
          }
      }
      return KeyEventResult.handled;
    }
    return _onOtherKey(event, shift: shift, byWord: byWord);
  }

  KeyEventResult _onOtherKey(
    KeyEvent event, {
    required bool shift,
    required bool byWord,
  }) {
    final key = _asAcross(event.logicalKey);
    final layout = _layout;
    if (key == LogicalKeyboardKey.backspace) {
      _c.deleteBackward(word: byWord);
    } else if (key == LogicalKeyboardKey.delete) {
      _c.deleteForward();
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _c.moveHorizontally(-1, extend: shift, word: byWord);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _c.moveHorizontally(1, extend: shift, word: byWord);
    } else if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      final at = _c.selection.extentOffset;
      final along = _along ??= layout!.alongAt(at);
      _c.moveTo(
        layout!.lineMove(
          at,
          along,
          forward: key == LogicalKeyboardKey.arrowDown,
        ),
        extend: shift,
      );
    } else if (key == LogicalKeyboardKey.home ||
        key == LogicalKeyboardKey.end) {
      final home = key == LogicalKeyboardKey.home;
      // A Mac's go to the ends of the text, and others' to those of the line.
      if (byWord || defaultTargetPlatform == TargetPlatform.macOS) {
        _c.moveTo(home ? 0 : _c.document.length, extend: shift);
      } else {
        final (lineStart, lineEnd) = layout!.lineAt(_c.selection.extentOffset);
        _c.moveTo(home ? lineStart : lineEnd, extend: shift);
      }
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _c.insertText('\n');
    } else if (key == LogicalKeyboardKey.tab ||
        key == LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    } else {
      final character = event.character;
      if (character == null || character.isEmpty) return KeyEventResult.ignored;
      final unit = character.codeUnitAt(0);
      if (unit < 0x20 || unit == 0x7F || (unit >= 0xF700 && unit <= 0xF8FF)) {
        return KeyEventResult.ignored;
      }
      // The input method turns the key into text, which it then sends.
      if (_inputOpen) return KeyEventResult.skipRemainingHandlers;
      _c.insertText(character);
    }
    return KeyEventResult.handled;
  }

  // MARK: the mouse

  void _down(PointerDownEvent e) {
    if (e.buttons != kPrimaryButton) return;
    widget.focusNode.requestFocus();
    final at = _offsetAt(e.localPosition);
    final quick =
        e.timeStamp - _lastClick < const Duration(milliseconds: 400) &&
        (e.localPosition - _lastClickAt).distance < 6;
    _clicks = quick ? _clicks % 3 + 1 : 1;
    _lastClick = e.timeStamp;
    _lastClickAt = e.localPosition;
    _dragging = false;
    _dropAt = null;
    _pressedAt = e.localPosition;
    _along = null;

    final s = _c.selection;
    _pressedInSelection =
        _clicks == 1 &&
        !s.isCollapsed &&
        !HardwareKeyboard.instance.isShiftPressed &&
        _layout!
            .selectionRects(s.start, s.end)
            .any((r) => r.inflate(1).contains(_toLayout(e.localPosition)));
    if (_pressedInSelection) return;

    _anchorRange = null;
    if (_clicks == 2) {
      _anchorRange = _layout!.wordAt(at);
    } else if (_clicks == 3) {
      _anchorRange = _layout!.paragraphAt(at);
    }
    if (_anchorRange case (final a, final b)) {
      _anchor = a;
      _c.select(TextSelection(baseOffset: a, extentOffset: b));
    } else if (HardwareKeyboard.instance.isShiftPressed) {
      _anchor = s.baseOffset;
      _c.select(TextSelection(baseOffset: _anchor, extentOffset: at));
    } else {
      _anchor = at;
      _c.select(TextSelection.collapsed(offset: at));
    }
  }

  void _move(PointerMoveEvent e) {
    if (e.buttons != kPrimaryButton) return;
    final at = _offsetAt(e.localPosition);
    if (_pressedInSelection) {
      if (!_dragging && (e.localPosition - _pressedAt).distance < 4) return;
      setState(() {
        _dragging = true;
        _dropAt = at;
      });
      return;
    }
    if (_anchorRange case (final a, final b)) {
      // Extend by whole words, or paragraphs, as it started.
      if (at < a) {
        _c.select(TextSelection(baseOffset: b, extentOffset: at));
      } else {
        _c.select(TextSelection(baseOffset: a, extentOffset: at < b ? b : at));
      }
    } else {
      _c.select(TextSelection(baseOffset: _anchor, extentOffset: at));
    }
  }

  void _up(PointerUpEvent e) {
    if (_pressedInSelection) {
      if (_dragging && _dropAt != null) {
        _c.moveSelectionTo(
          _dropAt!,
          copy: HardwareKeyboard.instance.isAltPressed,
        );
      } else {
        _c.select(TextSelection.collapsed(offset: _offsetAt(e.localPosition)));
      }
    }
    setState(() {
      _pressedInSelection = false;
      _dragging = false;
      _dropAt = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Focus(
      focusNode: widget.focusNode,
      onKeyEvent: _onKey,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final hoop = widget.hoop;
          final field = hoop == null
              ? null
              : Size(hoop.width, hoop.height) * pointsPerMm;
          final room = Size(
            (constraints.maxWidth - 2 * padding).clamp(50.0, double.infinity),
            (constraints.maxHeight - 2 * padding).clamp(50.0, double.infinity),
          );
          final down = _c.document.flow.isDown;
          final paper = field ?? room;
          final length = down ? paper.height : paper.width;
          _c.lineLength = length;
          final layout = TextLayout.of(
            _c.document,
            length,
            widget.textStyle,
            hasVertical: widget.hasVertical,
            emptyStyle: _c.emptyStyle,
          );
          _layout = layout;
          _scale = field == null
              ? 1
              : math.min(
                  1,
                  math.min(
                    room.width / field.width,
                    room.height / field.height,
                  ),
                );
          // It scrolls the way that there may be more lines.
          var width = constraints.maxWidth;
          var height = constraints.maxHeight;
          if (down) {
            width = math.max(
              width,
              math.max(layout.width, field?.width ?? 0) * _scale + 2 * padding,
            );
          } else {
            height = math.max(
              height,
              math.max(layout.height, field?.height ?? 0) * _scale +
                  2 * padding,
            );
          }
          Rect? outline;
          if (field == null) {
            _origin = Offset(
              _c.document.flow == TextFlow.columnsFromRight
                  ? width - padding - layout.width
                  : padding,
              padding,
            );
          } else {
            final middle = Offset(width / 2, height / 2);
            outline = Rect.fromCenter(
              center: middle,
              width: field.width * _scale,
              height: field.height * _scale,
            );
            _origin = middle - Offset(layout.width, layout.height) * _scale / 2;
          }
          return Scrollbar(
            controller: _scroll,
            child: SingleChildScrollView(
              controller: _scroll,
              scrollDirection: down ? Axis.horizontal : Axis.vertical,
              child: MouseRegion(
                cursor: _dragging
                    ? SystemMouseCursors.grabbing
                    : SystemMouseCursors.text,
                child: Listener(
                  onPointerDown: _down,
                  onPointerMove: _move,
                  onPointerUp: _up,
                  child: CustomPaint(
                    key: _paper,
                    size: Size(width, height),
                    painter: _EditorPainter(
                      layout: layout,
                      origin: _origin,
                      scale: _scale,
                      hoop: outline,
                      selection: _c.selection,
                      composing: _c.composing,
                      showCaret: widget.focusNode.hasFocus && _caretOn,
                      dropAt: _dropAt,
                      selectionColor: widget.focusNode.hasFocus
                          ? scheme.primary.withValues(alpha: 0.25)
                          : scheme.onSurface.withValues(alpha: 0.12),
                      caretColor: scheme.primary,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _EditorPainter extends CustomPainter {
  _EditorPainter({
    required this.layout,
    required this.origin,
    required this.scale,
    required this.hoop,
    required this.selection,
    required this.composing,
    required this.showCaret,
    required this.dropAt,
    required this.selectionColor,
    required this.caretColor,
  });

  final TextLayout layout;
  final Offset origin;
  final double scale;

  /// The part of the hoop that can be sewn on.
  final Rect? hoop;
  final TextSelection selection;
  final TextRange composing;
  final bool showCaret;
  final int? dropAt;
  final Color selectionColor;
  final Color caretColor;

  @override
  void paint(Canvas canvas, Size size) {
    final hoop = this.hoop;
    if (hoop != null) paintHoop(canvas, Offset.zero & size, hoop);
    canvas.save();
    canvas.translate(origin.dx, origin.dy);
    canvas.scale(scale);
    if (!selection.isCollapsed) {
      final paint = Paint()..color = selectionColor;
      for (final r in layout.selectionRects(selection.start, selection.end)) {
        canvas.drawRect(r, paint);
      }
    }
    layout.paint(canvas);
    final caretPaint = Paint()..color = caretColor;
    // What the input method is still composing is underlined, or in a column has
    // a line to its right.
    if (composing.isValid && !composing.isCollapsed) {
      for (final r in layout.selectionRects(composing.start, composing.end)) {
        canvas.drawRect(
          layout.isDown
              ? Rect.fromLTWH(r.right - 2, r.top, 2, r.height)
              : Rect.fromLTWH(r.left, r.bottom - 2, r.width, 2),
          caretPaint,
        );
      }
    }
    if (dropAt != null) {
      canvas.drawRect(layout.caretRect(dropAt!).inflate(0.5), caretPaint);
    } else if (showCaret && selection.isCollapsed) {
      canvas.drawRect(layout.caretRect(selection.extentOffset), caretPaint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_EditorPainter old) => true;
}
