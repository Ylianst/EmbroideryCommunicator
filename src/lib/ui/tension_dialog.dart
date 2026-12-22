import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/upper_tension.dart';
import '../l10n/app_localizations.dart';
import 'machine_settings_dialog.dart';

Future<void> showTensionDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const TensionDialog());

/// The upper thread tension of the sewing machine's setup menu, set as on the
/// machine's own screen: three pictures of a stitch, a bar from +2 to -2 in
/// quarters, arrows to move it and Reset to put it back in the middle.
///
/// It is read from the machine when the dialog opens, or once a machine is
/// connected. Apply needs one.
class TensionDialog extends ConsumerStatefulWidget {
  const TensionDialog({super.key});

  @override
  ConsumerState<TensionDialog> createState() => _TensionDialogState();
}

class _TensionDialogState extends ConsumerState<TensionDialog>
    with MachineSettingsDialogState {
  int _value = UpperTension.middle;

  @override
  Future<bool> readFromMachine() async {
    final value = await session.readUpperTension();
    if (value == null) return false;
    if (mounted && !isEdited) setState(() => _value = value);
    return true;
  }

  @override
  Future<bool> writeToMachine() => session.writeUpperTension(_value);

  @override
  String appliedMessage(AppLocalizations l10n) =>
      l10n.tensionApplied(UpperTension.shown(_value, l10n.localeName));

  void _set(int value) => setState(() {
    _value = value.clamp(0, UpperTension.max);
    edited();
  });

  @override
  Widget build(BuildContext context) {
    watchSession();
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    return AlertDialog(
      title: Text(l10n.tensionTitle),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 180,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: CustomPaint(
                      painter: _StitchPicturesPainter(
                        theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(width: 24),
                  SizedBox(
                    width: 64,
                    child: Semantics(
                      label: l10n.tensionTitle,
                      value: UpperTension.shown(_value, l10n.localeName),
                      child: CustomPaint(
                        painter: _ScalePainter(
                          value: _value,
                          line: theme.colorScheme.onSurface,
                          fill: theme.colorScheme.primary,
                          text: theme.textTheme.bodySmall!,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 24),
                  Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton.outlined(
                        iconSize: 36,
                        tooltip: l10n.tensionMore,
                        icon: const Icon(Icons.arrow_upward),
                        onPressed: _value < UpperTension.max && !working
                            ? () => _set(_value + 1)
                            : null,
                      ),
                      Text(
                        UpperTension.shown(_value, l10n.localeName),
                        style: theme.textTheme.titleLarge,
                      ),
                      IconButton.outlined(
                        iconSize: 36,
                        tooltip: l10n.tensionLess,
                        icon: const Icon(Icons.arrow_downward),
                        onPressed: _value > 0 && !working
                            ? () => _set(_value - 1)
                            : null,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Text(l10n.tensionAbout, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 8),
            statusLine(context),
          ],
        ),
      ),
      actions: actions(
        context,
        before: [
          TextButton(
            onPressed: working ? null : () => _set(UpperTension.middle),
            child: Text(l10n.settingsReset),
          ),
        ],
      ),
    );
  }
}

/// The machine's three pictures of a stitch in cross-section, from the top:
/// the upper thread's loops pulled through to the underside, the two threads
/// meeting in the middle, and the lower thread's loops pulled up to the top.
class _StitchPicturesPainter extends CustomPainter {
  _StitchPicturesPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final third = size.height / 3;
    for (var i = 0; i < 3; i++) {
      _picture(
        canvas,
        pen,
        Rect.fromLTWH(0, third * i + third * 0.2, size.width, third * 0.6),
        i,
      );
    }
  }

  void _picture(Canvas canvas, Paint pen, Rect r, int kind) {
    const stitches = 5;
    final cell = r.width / stitches;
    final loop = cell * 0.22;
    final past = r.height * 0.12;
    // Where each thread's loops reach.
    final upperTo = switch (kind) {
      0 => r.bottom + past,
      1 => r.center.dy + past,
      _ => r.top,
    };
    final lowerTo = switch (kind) {
      0 => r.bottom,
      1 => r.center.dy - past,
      _ => r.top - past,
    };
    final upper = Path()..moveTo(r.left, r.top);
    final lower = Path()..moveTo(r.left, r.bottom);
    for (var i = 0; i < stitches; i++) {
      final x = r.left + cell * (i + 0.5) - loop / 2;
      upper
        ..lineTo(x, r.top)
        ..lineTo(x, upperTo)
        ..lineTo(x + loop, upperTo)
        ..lineTo(x + loop, r.top);
      final inner = x + loop * 0.3;
      lower
        ..lineTo(inner, r.bottom)
        ..lineTo(inner, lowerTo)
        ..lineTo(inner + loop * 0.4, lowerTo)
        ..lineTo(inner + loop * 0.4, r.bottom);
    }
    upper.lineTo(r.right, r.top);
    lower.lineTo(r.right, r.bottom);
    canvas
      ..drawPath(upper, pen)
      ..drawPath(lower, pen);
  }

  @override
  bool shouldRepaint(_StitchPicturesPainter old) => old.color != color;
}

/// The machine's balance bar: +2 at the top and -2 at the bottom, filled from
/// the middle to the value.
class _ScalePainter extends CustomPainter {
  _ScalePainter({
    required this.value,
    required this.line,
    required this.fill,
    required this.text,
  });

  final int value;
  final Color line;
  final Color fill;
  final TextStyle text;

  @override
  void paint(Canvas canvas, Size size) {
    const barWidth = 22.0;
    const margin = 18.0;
    final top = margin;
    final bottom = size.height - margin;
    final middle = (top + bottom) / 2;
    double at(int v) => middle - (v - UpperTension.middle) / 8 * (middle - top);

    final bar = Rect.fromLTRB(0, top, barWidth, bottom);
    canvas.drawRect(
      Rect.fromLTRB(0, at(value), barWidth, middle),
      Paint()..color = fill,
    );
    final pen = Paint()
      ..color = line
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas
      ..drawRect(bar, pen)
      ..drawLine(Offset(0, middle), Offset(barWidth, middle), pen);

    void label(String s, Offset at, {bool centred = false}) {
      final painter = TextPainter(
        text: TextSpan(
          text: s,
          style: text.copyWith(color: line),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(
        canvas,
        at - Offset(centred ? painter.width / 2 : 0, painter.height / 2),
      );
    }

    for (final (v, s) in [(16, '2'), (12, '1'), (8, '0'), (4, '1'), (0, '2')]) {
      final y = at(v);
      canvas.drawLine(Offset(barWidth, y), Offset(barWidth + 6, y), pen);
      label(s, Offset(barWidth + 10, y));
    }
    label('+', Offset(barWidth / 2, top - margin / 2), centred: true);
    label('−', Offset(barWidth / 2, bottom + margin / 2), centred: true);
  }

  @override
  bool shouldRepaint(_ScalePainter old) =>
      old.value != value || old.line != line || old.fill != fill;
}
