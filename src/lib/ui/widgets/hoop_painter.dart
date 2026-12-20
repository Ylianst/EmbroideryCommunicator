import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../domain/sewing/hoop.dart';
import '../../domain/sewing/sewing_design.dart';
import 'stitch_painter.dart';

/// Draws placed [SewingDesign]s over the outline of a [Hoop], all to the same
/// scale with the hoop filling the space.
class HoopPainter extends CustomPainter {
  HoopPainter({
    required this.hoop,
    required this.designs,
    required this.fits,
    this.selected,
    this.oneColor = false,
    this.fabric = Colors.white,
  });

  final Hoop hoop;

  /// In the order they are sewn, so a later one lies over an earlier one.
  final List<SewingDesign> designs;

  /// The one of [designs] to draw a box round.
  final SewingDesign? selected;
  final bool fits;

  /// All of [designs] are sewn with one thread, which is not cut between them.
  final bool oneColor;

  /// What is in the hoop.
  final Color fabric;

  /// The frame round the sewing field, in 0.1 mm: wide enough for its rounded
  /// corners to clear the corners of the field.
  static const double _frame = 80;
  static const double _corner = 250;

  /// The colour thread [i] of [design] is drawn in: its own if it has one, or
  /// else one that tells it from those before and after.
  static Color colorOf(SewingDesign design, int i) =>
      design.shownColors[i] ??
      switch (design.colors[i]) {
        final number? => SewingDesign.paletteColor(number),
        null =>
          StitchPainter.threadColors[i % StitchPainter.threadColors.length],
      };

  static const _outline = Color(0xFF616161);
  static const _tooBig = Color(0xFFC62828);
  static const _selection = Color(0xFF1565C0);
  static const _selectionOnDark = Color(0xFF90CAF9);

  late final bool _dark =
      ThemeData.estimateBrightnessForColor(fabric) == Brightness.dark;

  /// A little darker than the fabric, or lighter if that is dark.
  late final Color _guide = Color.alphaBlend(
    _dark ? const Color(0x59FFFFFF) : const Color(0x42000000),
    fabric,
  );

  /// Pixels per 0.1 mm for a view of [size].
  double scaleFor(Size size) => scaleOf(hoop, size);

  static double scaleOf(Hoop hoop, Size size) => math.max(
    0,
    math.min(
      (size.width - 24) / (hoop.width + 2 * _frame),
      (size.height - 24) / (hoop.height + 2 * _frame),
    ),
  );

  @override
  void paint(Canvas canvas, Size size) {
    final scale = scaleFor(size);
    if (scale <= 0) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(size.width / 2, size.height / 2);

    final field = Rect.fromCenter(
      center: Offset.zero,
      width: hoop.width * scale,
      height: hoop.height * scale,
    );
    final ring = RRect.fromRectAndRadius(
      field.inflate(_frame * scale),
      Radius.circular(_corner * scale),
    );
    canvas.drawRRect(ring, Paint()..color = fabric);

    final guide = Paint()
      ..color = _guide
      ..strokeWidth = 1;
    canvas.drawLine(field.centerLeft, field.centerRight, guide);
    canvas.drawLine(field.topCenter, field.bottomCenter, guide);
    final edge = Paint()
      ..color = fits ? _guide : _tooBig
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;
    canvas.drawRect(field, edge);

    NeedlePoint? last;
    for (final design in designs) {
      _drawDesign(canvas, scale, design, after: oneColor ? last : null);
      last = design.threads.lastOrNull?.last ?? last;
    }

    canvas.drawRRect(
      ring,
      Paint()
        ..color = fits ? _outline : _tooBig
        ..strokeWidth = 3
        ..style = PaintingStyle.stroke,
    );
    if (selected case final selected?) _drawBox(canvas, scale, selected);
    canvas.restore();
  }

  void _drawBox(Canvas canvas, double scale, SewingDesign design) {
    final bounds = design.bounds;
    final color = _dark ? _selectionOnDark : _selection;
    final box = Rect.fromLTRB(
      bounds.left * scale,
      -bounds.bottom * scale, // the bottom of a Rect is the largest y
      bounds.right * scale,
      -bounds.top * scale,
    ).inflate(4);
    canvas.drawRect(
      box,
      Paint()
        ..color = color
        ..strokeWidth = 1.5
        ..style = PaintingStyle.stroke,
    );
    final corner = Paint()..color = color;
    for (final at in [
      box.topLeft,
      box.topRight,
      box.bottomLeft,
      box.bottomRight,
    ]) {
      canvas.drawRect(Rect.fromCircle(center: at, radius: 3), corner);
    }
  }

  /// [after] is where the thread comes from, if it is already on the cloth.
  void _drawDesign(
    Canvas canvas,
    double scale,
    SewingDesign design, {
    NeedlePoint? after,
  }) {
    final moves = Path();
    for (final (i, thread) in design.threads.indexed) {
      final sewn = Path();
      var last = after;
      for (final (n, p) in thread.indexed) {
        final x = p.x * scale;
        final y = -p.y * scale; // away from the person sewing is up
        if (last == null) {
          sewn.moveTo(x, y);
        } else if (p.afterMove || n == 0) {
          moves
            ..moveTo(last.x * scale, -last.y * scale)
            ..lineTo(x, y);
          sewn.moveTo(x, y);
        } else {
          sewn.lineTo(x, y);
        }
        last = p;
      }
      if (oneColor) after = last;
      canvas.drawPath(
        sewn,
        Paint()
          ..color = oneColor ? colorOf(designs.first, 0) : colorOf(design, i)
          ..strokeWidth = 1.2
          ..style = PaintingStyle.stroke,
      );
    }
    canvas.drawPath(
      moves,
      Paint()
        ..color = const Color(0x80FF6464)
        ..strokeWidth = 0.8
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(HoopPainter old) =>
      old.hoop != hoop ||
      !listEquals(old.designs, designs) ||
      old.selected != selected ||
      old.oneColor != oneColor ||
      old.fabric != fabric ||
      old.fits != fits;
}

/// Marks one point in what a [HoopPainter] draws: lines across the whole hoop,
/// which meet round it and leave it free.
class CrosshairPainter extends CustomPainter {
  const CrosshairPainter({required this.hoop, required this.at});

  final Hoop hoop;
  final NeedlePoint at;

  static const _color = Color(0xFFD50000);

  @override
  void paint(Canvas canvas, Size size) {
    final scale = HoopPainter.scaleOf(hoop, size);
    if (scale <= 0) return;
    final middle = size.center(Offset.zero);
    final point = middle + Offset(at.x * scale, -at.y * scale);
    final ends = Rect.fromCenter(
      center: middle,
      width: (hoop.width + 2 * HoopPainter._frame) * scale,
      height: (hoop.height + 2 * HoopPainter._frame) * scale,
    );
    const radius = 8.0;
    const gap = 3.0;
    // A light edge shows it on dark fabric and among red stitches.
    for (final (color, width) in const [
      (Color(0xCCFFFFFF), 4.0),
      (_color, 1.5),
    ]) {
      final pen = Paint()
        ..color = color
        ..strokeWidth = width
        ..style = PaintingStyle.stroke;
      canvas
        ..drawLine(Offset(ends.left, point.dy), point.translate(-gap, 0), pen)
        ..drawLine(point.translate(gap, 0), Offset(ends.right, point.dy), pen)
        ..drawLine(Offset(point.dx, ends.top), point.translate(0, -gap), pen)
        ..drawLine(point.translate(0, gap), Offset(point.dx, ends.bottom), pen)
        ..drawCircle(point, radius, pen);
    }
  }

  @override
  bool shouldRepaint(CrosshairPainter old) => old.hoop != hoop || old.at != at;
}
