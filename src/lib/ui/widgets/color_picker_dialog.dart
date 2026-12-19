import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/sewing/sewing_design.dart';
import '../../l10n/app_localizations.dart';

/// Asks for the colour of a thread, starting from [color]. Null if it is to
/// stay as it is.
Future<Color?> showColorPickerDialog(BuildContext context, Color color) =>
    showDialog<Color>(
      context: context,
      builder: (context) => _ColorPickerDialog(color: color),
    );

/// The same for the fabric, which has no number in the palette of threads.
Future<Color?> showFabricPickerDialog(BuildContext context, Color color) =>
    showDialog<Color>(
      context: context,
      builder: (context) => _ColorPickerDialog(color: color, fabric: true),
    );

class _ColorPickerDialog extends StatefulWidget {
  const _ColorPickerDialog({required this.color, this.fabric = false});

  final Color color;
  final bool fabric;

  @override
  State<_ColorPickerDialog> createState() => _ColorPickerDialogState();
}

class _ColorPickerDialogState extends State<_ColorPickerDialog> {
  /// Kept as hue, saturation and value, or the hue would be lost at black,
  /// white and grey.
  late HSVColor _hsv = HSVColor.fromColor(widget.color);
  late Color _color = widget.color;
  late final _hex = TextEditingController(text: _hexOf(widget.color));

  static const double _width = 320;

  /// White first, then common ones from light to dark.
  static const _fabrics = [
    Color(0xFFFFFFFF),
    Color(0xFFFFF8E1),
    Color(0xFFE6D5B8),
    Color(0xFFF8BBD0),
    Color(0xFFBBDEFB),
    Color(0xFFD0D0D0),
    Color(0xFF909090),
    Color(0xFFB71C1C),
    Color(0xFF1B5E20),
    Color(0xFF3F5F8A),
    Color(0xFF1A2340),
    Color(0xFF000000),
  ];

  static String _hexOf(Color color) => (color.toARGB32() & 0xFFFFFF)
      .toRadixString(16)
      .padLeft(6, '0')
      .toUpperCase();

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _setHsv(HSVColor hsv) => setState(() {
    _hsv = hsv;
    _color = hsv.toColor();
    _hex.text = _hexOf(_color);
  });

  void _setColor(Color color) => setState(() {
    _hsv = HSVColor.fromColor(color);
    _color = color;
  });

  void _hexTyped(String text) {
    if (text.length == 6) {
      _setColor(Color(0xFF000000 | int.parse(text, radix: 16)));
    }
  }

  Widget _swatch(Color color, String name, {required bool chosen}) => Tooltip(
    message: name,
    child: Material(
      color: color,
      shape: RoundedRectangleBorder(
        side: BorderSide(
          color: Theme.of(context).colorScheme.outline,
          width: chosen ? 2.5 : 0.5,
        ),
        borderRadius: BorderRadius.circular(3),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          _setColor(color);
          _hex.text = _hexOf(color);
        },
        child: const SizedBox.square(dimension: 22),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final outline = Theme.of(context).colorScheme.outline;
    final number = SewingDesign.nearestPaletteColor(_color);
    Widget preview(Color color) =>
        ColoredBox(color: color, child: const SizedBox(width: 40, height: 36));
    return AlertDialog(
      title: Text(
        widget.fabric ? l10n.remotePickFabric : l10n.remotePickColor,
      ),
      scrollable: true,
      content: SizedBox(
        width: _width,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Field(
              key: const ValueKey('shade'),
              height: 180,
              painter: _ShadePainter(_hsv),
              onPicked: (x, y) =>
                  _setHsv(_hsv.withSaturation(x).withValue(1 - y)),
            ),
            const SizedBox(height: 12),
            _Field(
              key: const ValueKey('hue'),
              height: 24,
              painter: _HuePainter(_hsv.hue),
              onPicked: (x, _) => _setHsv(_hsv.withHue(x * 360)),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                // The colour it was and the one it will be.
                DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(border: Border.all(color: outline)),
                  child: Row(
                    children: [preview(widget.color), preview(_color)],
                  ),
                ),
                const SizedBox(width: 12),
                SizedBox(
                  width: 110,
                  child: TextField(
                    controller: _hex,
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp('[0-9a-fA-F]')),
                      LengthLimitingTextInputFormatter(6),
                    ],
                    decoration: const InputDecoration(
                      isDense: true,
                      prefixText: '#',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: _hexTyped,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (!widget.fabric) ...[
              Text(
                l10n.remoteBrotherPalette(
                  '$number ${SewingDesign.paletteName(number)}',
                ),
                style: Theme.of(context).textTheme.labelMedium,
              ),
              const SizedBox(height: 6),
            ],
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                if (widget.fabric)
                  for (final color in _fabrics)
                    _swatch(color, '#${_hexOf(color)}', chosen: color == _color)
                else
                  for (var n = 1; n <= SewingDesign.paletteThreads; n++)
                    _swatch(
                      SewingDesign.paletteColor(n),
                      '$n ${SewingDesign.paletteName(n)}',
                      chosen: n == number,
                    ),
              ],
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
          onPressed: () => Navigator.pop(context, _color),
          child: Text(MaterialLocalizations.of(context).okButtonLabel),
        ),
      ],
    );
  }
}

/// Something to point into. Where goes from 0,0 at the top left to 1,1.
class _Field extends StatelessWidget {
  const _Field({
    super.key,
    required this.height,
    required this.painter,
    required this.onPicked,
  });

  final double height;
  final CustomPainter painter;
  final void Function(double x, double y) onPicked;

  @override
  Widget build(BuildContext context) {
    const width = _ColorPickerDialogState._width;
    void pick(Offset at) => onPicked(
      (at.dx / width).clamp(0, 1),
      (at.dy / height).clamp(0, 1),
    );
    return GestureDetector(
      onPanDown: (d) => pick(d.localPosition),
      onPanUpdate: (d) => pick(d.localPosition),
      child: CustomPaint(size: Size(width, height), painter: painter),
    );
  }
}

/// Every shade of one hue: white at the top left, black along the bottom.
class _ShadePainter extends CustomPainter {
  const _ShadePainter(this.hsv);

  final HSVColor hsv;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    void fill(Color from, Color to, Alignment end) => canvas.drawRect(
      box,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: end,
          colors: [from, to],
        ).createShader(box),
    );
    fill(
      Colors.white,
      HSVColor.fromAHSV(1, hsv.hue, 1, 1).toColor(),
      Alignment.topRight,
    );
    fill(const Color(0x00000000), Colors.black, Alignment.bottomLeft);
    final at = Offset(
      hsv.saturation * size.width,
      (1 - hsv.value) * size.height,
    );
    for (final (color, radius) in [(Colors.black, 7.0), (Colors.white, 6.0)]) {
      canvas.drawCircle(
        at,
        radius,
        Paint()
          ..color = color
          ..strokeWidth = 1.5
          ..style = PaintingStyle.stroke,
      );
    }
  }

  @override
  bool shouldRepaint(_ShadePainter old) => old.hsv != hsv;
}

class _HuePainter extends CustomPainter {
  const _HuePainter(this.hue);

  final double hue;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    canvas.drawRect(
      box,
      Paint()
        ..shader = LinearGradient(
          colors: [
            for (var h = 0.0; h <= 360; h += 60)
              HSVColor.fromAHSV(1, h, 1, 1).toColor(),
          ],
        ).createShader(box),
    );
    final at = Rect.fromCenter(
      center: Offset(hue / 360 * size.width, size.height / 2),
      width: 6,
      height: size.height,
    );
    canvas
      ..drawRect(at, Paint()..color = Colors.white)
      ..drawRect(
        at,
        Paint()
          ..color = Colors.black
          ..style = PaintingStyle.stroke,
      );
  }

  @override
  bool shouldRepaint(_HuePainter old) => old.hue != hue;
}
