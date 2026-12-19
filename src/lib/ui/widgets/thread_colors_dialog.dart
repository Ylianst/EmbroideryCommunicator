import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/sewing/sewing_design.dart';
import '../../l10n/app_localizations.dart';
import '../../state/remote_embroidery.dart';
import 'color_picker_dialog.dart';
import 'hoop_painter.dart';

/// Three dots of light, red, green and blue, that overlap in the middle.
class ColorDotsIcon extends StatelessWidget {
  const ColorDotsIcon({super.key, this.size = 20, this.enabled = true});

  final double size;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: enabled ? 1 : 0.38,
    child: CustomPaint(size: Size.square(size), painter: const _DotsPainter()),
  );
}

class _DotsPainter extends CustomPainter {
  const _DotsPainter();

  /// Together they are white.
  static const _colors = [
    Color(0xFFF03030),
    Color(0xFF3060F0),
    Color(0xFF20B040),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    final radius = size.width * 0.29;
    // The dots reach the edges: the two at the bottom on either side.
    final out = (size.width / 2 - radius) / math.cos(math.pi / 6);
    final middle = Offset(size.width / 2, size.height / 2 + out / 4);
    canvas.saveLayer(box, Paint());
    for (final (i, color) in _colors.indexed) {
      final angle = -math.pi / 2 + i * 2 * math.pi / 3;
      canvas.drawCircle(
        middle + Offset.fromDirection(angle, out),
        radius,
        Paint()
          ..color = color
          ..blendMode = BlendMode.plus,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_DotsPainter old) => false;
}

/// Lets the colours of the threads of [design] be changed. Null if they are
/// to stay as they are.
Future<List<ThreadColor>?> showThreadColorsDialog(
  BuildContext context,
  SewingDesign design,
) => showDialog<List<ThreadColor>>(
  context: context,
  builder: (context) => _ThreadColorsDialog(design: design),
);

class _ThreadColorsDialog extends StatefulWidget {
  const _ThreadColorsDialog({required this.design});

  final SewingDesign design;

  @override
  State<_ThreadColorsDialog> createState() => _ThreadColorsDialogState();
}

class _ThreadColorsDialogState extends State<_ThreadColorsDialog> {
  late final List<ThreadColor> _threads = [
    for (var i = 0; i < widget.design.threads.length; i++)
      (
        number: widget.design.colors[i],
        name: widget.design.threadNames[i],
        shown: widget.design.shownColors[i],
      ),
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final label = Theme.of(context).textTheme.labelMedium;
    return AlertDialog(
      title: Text(l10n.remoteEditColors(widget.design.name)),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const SizedBox(width: _ThreadRow.beforeNumber),
                SizedBox(
                  width: _ThreadRow.numberWidth,
                  child: Text(l10n.remoteColorNumber, style: label),
                ),
                const SizedBox(width: 8),
                Expanded(child: Text(l10n.remoteColorName, style: label)),
              ],
            ),
            const SizedBox(height: 4),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _threads.length,
                itemBuilder: (context, i) => _ThreadRow(
                  index: i,
                  stitches: widget.design.threads[i].length,
                  thread: _threads[i],
                  color: _threads[i].shown ?? HoopPainter.colorOf(widget.design, i),
                  onChanged: (thread) => setState(() => _threads[i] = thread),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _threads),
          child: Text(MaterialLocalizations.of(context).okButtonLabel),
        ),
      ],
    );
  }
}

class _ThreadRow extends StatefulWidget {
  const _ThreadRow({
    required this.index,
    required this.stitches,
    required this.thread,
    required this.color,
    required this.onChanged,
  });

  final int index;
  final int stitches;
  final ThreadColor thread;

  /// What it is drawn in.
  final Color color;
  final ValueChanged<ThreadColor> onChanged;

  static const double _indexWidth = 32;
  static const double _blockWidth = 44;
  static const double beforeNumber = _indexWidth + _blockWidth + 12;
  static const double numberWidth = 64;

  @override
  State<_ThreadRow> createState() => _ThreadRowState();
}

class _ThreadRowState extends State<_ThreadRow> {
  final _number = TextEditingController();
  final _name = TextEditingController();
  final _numberFocus = FocusNode();
  final _nameFocus = FocusNode();

  /// What it was when the number began to be changed.
  late ThreadColor _before = widget.thread;

  @override
  void initState() {
    super.initState();
    _show();
    // What was left there may be no number, or no name.
    _numberFocus.addListener(() {
      if (_numberFocus.hasFocus) _before = widget.thread;
      _show();
    });
    _nameFocus.addListener(_show);
  }

  @override
  void didUpdateWidget(_ThreadRow old) {
    super.didUpdateWidget(old);
    _show();
  }

  @override
  void dispose() {
    _number.dispose();
    _name.dispose();
    _numberFocus.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  static String? _paletteName(int? number) =>
      number == null ? null : SewingDesign.paletteName(number);

  /// Leaves a field alone while it is being typed in.
  void _show() {
    final (:number, :name, shown: _) = widget.thread;
    void put(TextEditingController field, FocusNode focus, String text) {
      if (!focus.hasFocus && field.text != text) field.text = text;
    }

    put(_number, _numberFocus, '${number ?? ''}');
    put(_name, _nameFocus, name ?? _paletteName(number) ?? '');
  }

  void _numberTyped(String text) {
    final number = int.tryParse(text);
    if (number == null || number < 1 || number > SewingDesign.paletteSize) {
      widget.onChanged(_before);
      return;
    }
    widget.onChanged((
      number: number,
      name: widget.thread.name,
      shown: SewingDesign.paletteColor(number),
    ));
  }

  /// Only a name that is not the palette's own is kept, so that the palette's
  /// changes with the number.
  void _nameTyped(String text) {
    final name = text.trim();
    final (:number, name: _, :shown) = widget.thread;
    widget.onChanged((
      number: number,
      name: name.isEmpty || name == _paletteName(number) ? null : name,
      shown: shown,
    ));
  }

  Future<void> _pick() async {
    final color = await showColorPickerDialog(context, widget.color);
    if (color == null || !mounted) return;
    // A file has room for a number only, so it gets the one most like it.
    widget.onChanged((
      number: SewingDesign.nearestPaletteColor(color),
      name: widget.thread.name,
      shown: color,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    const decoration = InputDecoration(
      isDense: true,
      contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      border: OutlineInputBorder(),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: _ThreadRow._indexWidth,
            child: Text('${widget.index + 1}'),
          ),
          Tooltip(
            message: l10n.remotePickColor,
            child: Material(
              key: ValueKey('color block ${widget.index}'),
              color: widget.color,
              shape: RoundedRectangleBorder(
                side: BorderSide(color: Theme.of(context).colorScheme.outline),
                borderRadius: BorderRadius.circular(4),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: _pick,
                child: const SizedBox(
                  width: _ThreadRow._blockWidth,
                  height: 36,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: _ThreadRow.numberWidth,
            child: Semantics(
              label: l10n.remoteColorNumber,
              child: TextField(
                controller: _number,
                focusNode: _numberFocus,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(2),
                ],
                decoration: decoration,
                onChanged: _numberTyped,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Semantics(
              label: l10n.remoteColorName,
              child: TextField(
                controller: _name,
                focusNode: _nameFocus,
                decoration: decoration,
                onChanged: _nameTyped,
              ),
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 104,
            child: Text(
              l10n.stitchCount(widget.stitches),
              textAlign: TextAlign.end,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}
