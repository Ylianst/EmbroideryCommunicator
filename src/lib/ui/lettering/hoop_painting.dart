import 'package:flutter/painting.dart';

/// The editor draws a point as one logical pixel.
const double pointsPerMm = 72 / 25.4;

/// Shades what of [area] is outside [hoop], and draws the hoop's edge.
void paintHoop(Canvas canvas, Rect area, Rect hoop) {
  final edge = RRect.fromRectAndRadius(hoop, const Radius.circular(6));
  canvas.drawDRRect(
    RRect.fromRectAndRadius(area.expandToInclude(hoop), Radius.zero),
    edge,
    Paint()..color = const Color(0xFFF0F0F3),
  );
  canvas.drawRRect(
    edge,
    Paint()
      ..color = const Color(0xFF7986CB)
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke,
  );
}
