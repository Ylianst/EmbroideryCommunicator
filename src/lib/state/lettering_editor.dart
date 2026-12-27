import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../domain/lettering/document.dart';

/// The document, where the selection is, and the editing done to it.
class EditorController extends ChangeNotifier {
  EditorController({required CharStyle style})
    : _document = Document.empty(),
      _emptyStyle = style;

  Document _document;
  Document get document => _document;

  TextSelection _selection = const TextSelection.collapsed(offset: 0);
  TextSelection get selection => _selection;

  /// The text an input method is still composing, such as kana not yet
  /// turned into kanji, or empty. It is in the document already.
  TextRange _composing = TextRange.empty;
  TextRange get composing => _composing;
  bool get isComposing => _composing.isValid && !_composing.isCollapsed;

  /// What is typed when there is nothing to take a style from, or when the
  /// format strip has been changed with nothing selected.
  CharStyle _emptyStyle;
  CharStyle? _pendingStyle;

  /// How long a line can be, as the editor last laid the document out: its
  /// width, or in columns its height. The stitches are made at it too.
  double lineLength = 600;

  final List<(Document, TextSelection)> _undo = [];
  final List<(Document, TextSelection)> _redo = [];

  /// What this program last copied, with its styles, to paste back with
  /// them while the clipboard still holds its text.
  static Fragment? _copied;

  int get start => _selection.start;
  int get end => _selection.end;

  /// The style the format strip shows, and the one typing takes.
  CharStyle get style {
    if (_pendingStyle != null && _selection.isCollapsed) return _pendingStyle!;
    if (!_selection.isCollapsed && _document.length > 0) {
      return _document.styles[start];
    }
    return _styleAt(start);
  }

  /// The style text typed at [at] takes: that of the character before it
  /// on its line, or else the one after.
  CharStyle _styleAt(int at) {
    final doc = _document;
    if (doc.length == 0) return _emptyStyle;
    if (at > 0 && doc.text.codeUnitAt(at - 1) != 0x0A) {
      return doc.styles[at - 1];
    }
    if (at < doc.length) return doc.styles[at];
    return doc.styles[at - 1];
  }

  ParagraphAlign get align => _document.aligns[_document.paragraphAt(start)];

  /// Used for an empty paragraph's height.
  CharStyle get emptyStyle => _pendingStyle ?? _emptyStyle;

  void select(TextSelection selection) {
    final length = _document.length;
    final s = selection.copyWith(
      baseOffset: selection.baseOffset.clamp(0, length),
      extentOffset: selection.extentOffset.clamp(0, length),
    );
    if (s == _selection && !isComposing) return;
    _selection = s;
    _composing = TextRange.empty;
    _pendingStyle = null;
    notifyListeners();
  }

  /// Any change but an input method's ends what it was composing, keeping
  /// the text composed so far.
  void _change(
    Document document,
    TextSelection selection, {
    bool keepPending = false,
    bool record = true,
    TextRange composing = TextRange.empty,
  }) {
    if (record) {
      _undo.add((_document, _selection));
      if (_undo.length > 200) _undo.removeAt(0);
      _redo.clear();
    }
    _document = document;
    _selection = selection;
    _composing = composing;
    if (!keepPending) _pendingStyle = null;
    notifyListeners();
  }

  /// Another document in place of this one. Undo brings this one back.
  void load(Document document) => _change(
    document,
    const TextSelection.collapsed(offset: 0),
    record: _document.length > 0,
  );

  /// Which way the lines go, and whether western letters in columns lie on
  /// their side.
  void setFlow(TextFlow flow, {bool? sideways}) {
    final next = sideways ?? _document.sideways;
    if (flow == _document.flow && next == _document.sideways) return;
    _change(
      _document.flowing(flow, sideways: next),
      _selection,
      keepPending: true,
    );
  }

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  void undo() {
    if (_undo.isEmpty) return;
    _redo.add((_document, _selection));
    final (document, selection) = _undo.removeLast();
    _document = document;
    _selection = selection;
    _composing = TextRange.empty;
    _pendingStyle = null;
    notifyListeners();
  }

  void redo() {
    if (_redo.isEmpty) return;
    _undo.add((_document, _selection));
    final (document, selection) = _redo.removeLast();
    _document = document;
    _selection = selection;
    _composing = TextRange.empty;
    _pendingStyle = null;
    notifyListeners();
  }

  Fragment _plain(String text, CharStyle style, ParagraphAlign align) =>
      Fragment(
        text,
        List.filled(text.length, style),
        List.filled('\n'.allMatches(text).length + 1, align),
      );

  /// [text] typed or pasted over the selection, in the current style.
  void insertText(String text) {
    if (text.isEmpty && _selection.isCollapsed) return;
    text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    _insert(_plain(text, style, align));
  }

  /// An input method's edit: [text] in place of [from] to [to], then
  /// [selection], with [composing] the part it is still composing. A whole
  /// composition, from the first key to the text chosen, is one undo.
  void inputMethodEdit(
    int from,
    int to,
    String text,
    TextSelection selection,
    TextRange composing,
  ) {
    final length = _document.length;
    from = from.clamp(0, length);
    to = to.clamp(from, length);
    text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final CharStyle style;
    if (to > from) {
      style = _document.styles[from];
    } else if (_pendingStyle != null &&
        _selection.isCollapsed &&
        start == from) {
      style = _pendingStyle!;
    } else {
      style = _styleAt(from);
    }
    final doc = _document.replace(
      from,
      to,
      _plain(text, style, _document.aligns[_document.paragraphAt(from)]),
    );
    if (!selection.isValid) {
      selection = TextSelection.collapsed(offset: from + text.length);
    }
    _change(
      doc,
      _within(selection, doc.length),
      record: !isComposing,
      composing: _rangeWithin(composing, doc.length),
    );
  }

  /// An input method moving the selection, or changing what it composes,
  /// without changing the text.
  void inputMethodSelect(TextSelection selection, TextRange composing) {
    final length = _document.length;
    final s = selection.isValid ? _within(selection, length) : _selection;
    final c = _rangeWithin(composing, length);
    if (s == _selection && c == _composing) return;
    if (s != _selection) _pendingStyle = null;
    _selection = s;
    _composing = c;
    notifyListeners();
  }

  static TextSelection _within(TextSelection s, int length) => s.copyWith(
    baseOffset: s.baseOffset.clamp(0, length),
    extentOffset: s.extentOffset.clamp(0, length),
  );

  static TextRange _rangeWithin(TextRange r, int length) {
    if (!r.isValid || r.isCollapsed || r.end > length) return TextRange.empty;
    return r;
  }

  void _insert(Fragment fragment) {
    final at = start;
    _change(
      _document.replace(at, end, fragment),
      TextSelection.collapsed(offset: at + fragment.text.length),
    );
  }

  void deleteBackward({bool word = false}) {
    if (!_selection.isCollapsed) return _deleteSelection();
    if (start == 0) return;
    final from = word ? _wordStartBefore(start) : _previousCharacter(start);
    _change(
      _document.replace(from, start, _plain('', style, align)),
      TextSelection.collapsed(offset: from),
    );
  }

  void deleteForward() {
    if (!_selection.isCollapsed) return _deleteSelection();
    if (start == _document.length) return;
    final to = _nextCharacter(start);
    _change(
      _document.replace(start, to, _plain('', style, align)),
      TextSelection.collapsed(offset: start),
    );
  }

  void _deleteSelection() {
    final at = start;
    _change(
      _document.replace(at, end, _plain('', style, align)),
      TextSelection.collapsed(offset: at),
    );
  }

  int _previousCharacter(int offset) {
    if (offset >= 2 && _isLowSurrogate(_document.text.codeUnitAt(offset - 1))) {
      return offset - 2;
    }
    return offset - 1;
  }

  int _nextCharacter(int offset) {
    if (offset + 1 < _document.length &&
        _isLowSurrogate(_document.text.codeUnitAt(offset + 1))) {
      return offset + 2;
    }
    return offset + 1;
  }

  static bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

  int _wordStartBefore(int offset) {
    final text = _document.text;
    var i = offset;
    while (i > 0 && _isSpace(text.codeUnitAt(i - 1))) {
      i--;
    }
    while (i > 0 && !_isSpace(text.codeUnitAt(i - 1))) {
      i--;
    }
    return i;
  }

  static bool _isSpace(int unit) =>
      unit == 0x20 || unit == 0x0A || unit == 0x09;

  /// Moves the caret one character, or by words, or extends the selection.
  void moveHorizontally(int by, {bool extend = false, bool word = false}) {
    final text = _document.text;
    var at = _selection.extentOffset;
    if (!extend && !_selection.isCollapsed) {
      at = by < 0 ? start : end;
    } else if (word) {
      if (by < 0) {
        at = _wordStartBefore(at);
      } else {
        while (at < text.length && _isSpace(text.codeUnitAt(at))) {
          at++;
        }
        while (at < text.length && !_isSpace(text.codeUnitAt(at))) {
          at++;
        }
      }
    } else if (by < 0 && at > 0) {
      at = _previousCharacter(at);
    } else if (by > 0 && at < text.length) {
      at = _nextCharacter(at);
    }
    moveTo(at, extend: extend);
  }

  void moveTo(int offset, {bool extend = false}) {
    select(
      extend
          ? _selection.copyWith(extentOffset: offset)
          : TextSelection.collapsed(offset: offset),
    );
  }

  void selectAll() =>
      select(TextSelection(baseOffset: 0, extentOffset: _document.length));

  /// A format strip change: to the selection, or with nothing selected, to
  /// what is typed next.
  void applyStyle(CharStyle Function(CharStyle) change) {
    if (_selection.isCollapsed) {
      _pendingStyle = change(style);
      if (_document.length == 0) _emptyStyle = _pendingStyle!;
      notifyListeners();
      return;
    }
    _change(_document.restyle(start, end, change), _selection);
  }

  void setAlign(ParagraphAlign align) {
    _change(
      _document.realign(start, end, align),
      _selection,
      keepPending: true,
    );
  }

  /// Every size in the document, and the typing style's, times [factor].
  void scaleAll(double factor) {
    double scaled(double size) =>
        ((size * factor) * 2).round().clamp(8, 2000) / 2;
    _emptyStyle = _emptyStyle.copyWith(size: scaled(_emptyStyle.size));
    if (_pendingStyle != null) {
      _pendingStyle = _pendingStyle!.copyWith(
        size: scaled(_pendingStyle!.size),
      );
    }
    if (_document.length == 0) {
      notifyListeners();
      return;
    }
    _change(
      _document.restyle(
        0,
        _document.length,
        (s) => s.copyWith(size: scaled(s.size)),
      ),
      _selection,
      keepPending: true,
    );
  }

  Future<void> copy() async {
    if (_selection.isCollapsed) return;
    final fragment = _document.slice(start, end);
    _copied = fragment;
    await Clipboard.setData(ClipboardData(text: fragment.text));
  }

  Future<void> cut() async {
    if (_selection.isCollapsed) return;
    await copy();
    _deleteSelection();
  }

  Future<void> paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null) return;
    final copied = _copied;
    if (copied != null && copied.text == text) {
      _insert(copied);
    } else {
      insertText(text);
    }
  }

  /// The selection taken from where it is and put in at [offset], or copied
  /// there, as a drag and drop does.
  void moveSelectionTo(int offset, {bool copy = false}) {
    if (_selection.isCollapsed) return;
    final from = start, to = end;
    if (!copy && offset >= from && offset <= to) return;
    final fragment = _document.slice(from, to);
    var doc = _document;
    var at = offset;
    if (!copy) {
      doc = doc.replace(from, to, _plain('', fragment.styles.first, align));
      if (at > to) at -= to - from;
    }
    doc = doc.replace(at, at, fragment);
    _change(
      doc,
      TextSelection(baseOffset: at, extentOffset: at + fragment.text.length),
    );
  }
}
