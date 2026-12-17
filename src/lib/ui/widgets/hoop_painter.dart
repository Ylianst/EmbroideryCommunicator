import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../domain/sewing/hoop.dart';
import '../../domain/sewing/sewing_design.dart';
import 'stitch_painter.dart';

/// Draws a placed [SewingDesign] over the outline of a [Hoop], both to the
/// same scale with the hoop filling the space.
class HoopPainter extends CustomPainter {
  HoopPainter({required this.hoop, required this.design, required this.fits});

  final Hoop hoop;
  final SewingDesign? design;
  final bool fits;

  /// The frame round the sewing field, in 0.1 mm: wide enough for its rounded
  /// corners to clear the corners of the field.
  static const double _frame = 80;
  static const double _corner = 250;

  static const _outline = Color(0xFF616161);
  static const _tooBig = Color(0xFFC62828);

  /// Pixels per 0.1 mm for a view of [size].
  double scaleFor(Size size) => math.max(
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
    canvas.drawRRect(ring, Paint()..color = Colors.white);

    final guide = Paint()
      ..color = const Color(0xFFBDBDBD)
      ..strokeWidth = 1;
    canvas.drawLine(field.centerLeft, field.centerRight, guide);
    canvas.drawLine(field.topCenter, field.bottomCenter, guide);
    final edge = Paint()
      ..color = fits ? const Color(0xFFBDBDBD) : _tooBig
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;
    canvas.drawRect(field, edge);

    _drawDesign(canvas, scale);

    canvas.drawRRect(
      ring,
      Paint()
        ..color = fits ? _outline : _tooBig
        ..strokeWidth = 3
        ..style = PaintingStyle.stroke,
    );
    canvas.restore();
  }

  void _drawDesign(Canvas canvas, double scale) {
    final threads = design?.threads ?? const [];
    final moves = Path();
    for (final (i, thread) in threads.indexed) {
      final sewn = Path();
      NeedlePoint? last;
      for (final p in thread) {
        final x = p.x * scale;
        final y = -p.y * scale; // away from the person sewing is up
        if (last == null) {
          sewn.moveTo(x, y);
        } else if (p.afterMove) {
          moves
            ..moveTo(last.x * scale, -last.y * scale)
            ..lineTo(x, y);
          sewn.moveTo(x, y);
        } else {
          sewn.lineTo(x, y);
        }
        last = p;
      }
      canvas.drawPath(
        sewn,
        Paint()
          ..color = StitchPainter
              .threadColors[i % StitchPainter.threadColors.length]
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
      old.hoop != hoop || old.design != design || old.fits != fits;
}
