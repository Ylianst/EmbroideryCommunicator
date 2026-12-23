import 'package:flutter/foundation.dart';

import '../sewing/hoop.dart';

/// The part of any machine's hoop that can be sewn on, in mm. A hoop turned on its side
/// is one with its width and height the other way round.
@immutable
class LetteringHoop {
  const LetteringHoop(this.width, this.height);

  /// One of those that come with the artista.
  LetteringHoop.of(Hoop hoop) : this(hoop.width / 10, hoop.height / 10);

  final double width;
  final double height;

  /// The smallest and largest a hoop can be said to be, either way.
  static const double least = 10, most = 1000;

  static bool _isSide(double side) => side >= least && side <= most;

  /// Whether both sides are sizes a hoop could have.
  bool get isSensible => _isSide(width) && _isSide(height);

  LetteringHoop get turned => LetteringHoop(height, width);

  /// The same hoop as [other], whichever way each is turned.
  bool isSameHoop(LetteringHoop? other) => other == this || other == turned;

  String get label => '${formatMm(width)} × ${formatMm(height)} mm';

  /// How far a design [width] by [height] mm goes over this hoop each way, in
  /// mm, and whether it would fit with the hoop turned. Null if it fits. To
  /// 0.1 mm, as in the files.
  ({double wide, double tall, bool turnedFits})? problemWith(
    double width,
    double height,
  ) {
    final wide = _over(width, this.width), tall = _over(height, this.height);
    if (wide <= 0 && tall <= 0) return null;
    return (
      wide: wide > 0 ? wide / 10 : 0,
      tall: tall > 0 ? tall / 10 : 0,
      turnedFits:
          _over(width, this.height) <= 0 && _over(height, this.width) <= 0,
    );
  }

  static int _over(double design, double hoop) =>
      (design * 10).round() - (hoop * 10).round();

  @override
  bool operator ==(Object other) =>
      other is LetteringHoop && other.width == width && other.height == height;

  @override
  int get hashCode => Object.hash(width, height);

  @override
  String toString() => 'LetteringHoop($label)';
}

/// [mm] to 0.1 mm, without a last .0.
String formatMm(double mm) {
  final s = mm.toStringAsFixed(1);
  return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
}

/// The sizes hoops for other machines are sold under.
const List<(String name, LetteringHoop hoop)> otherHoops = [
  ('4 × 4 in', LetteringHoop(100, 100)),
  ('5 × 7 in', LetteringHoop(130, 180)),
  ('6 × 10 in', LetteringHoop(160, 260)),
  ('8 × 8 in', LetteringHoop(200, 200)),
  ('8 × 12 in', LetteringHoop(200, 300)),
];
