import 'dart:math' as math;
import 'dart:ui';

/// One needle position, in 0.1 mm: x to the right, y away from the person
/// sewing.
class NeedlePoint {
  final double x;
  final double y;

  /// The hoop travels here from the point before without stitching on the way
  /// (a jump or a trim in the file). The machine does not cut the thread, so
  /// it is left lying across the cloth.
  final bool afterMove;

  const NeedlePoint(this.x, this.y, {this.afterMove = false});
}

/// A design reduced to what the needle does: the threads in order, each a list
/// of the positions it goes down at.
class SewingDesign {
  final String name;
  final List<List<NeedlePoint>> threads;

  /// The colour of each thread, as its number in Brother's palette, or null
  /// where the file did not say.
  final List<int?> colors;

  /// What the file calls each thread, or null where it did not say.
  final List<String?> threadNames;

  /// Threads with nothing to sew are dropped, and their [colors] and
  /// [threadNames] with them.
  SewingDesign(
    this.name,
    List<List<NeedlePoint>> threads, {
    List<int?> colors = const [],
    List<String?> threadNames = const [],
  }) : threads = [
         for (final thread in threads)
           if (thread.isNotEmpty) List.unmodifiable(thread),
       ],
       colors = [
         for (final (i, thread) in threads.indexed)
           if (thread.isNotEmpty) i < colors.length ? colors[i] : null,
       ],
       threadNames = [
         for (final (i, thread) in threads.indexed)
           if (thread.isNotEmpty)
             i < threadNames.length ? threadNames[i] : null,
       ];

  /// Those in Brother's palette closest to `StitchPainter.threadColors`, which
  /// are what a design is drawn in.
  static const _drawnColors = [2, 5, 54, 22, 33, 3, 51, 24, 1, 56];

  /// The name of colour [number] in Brother's palette, as the colours of a
  /// .PES are numbered. They are Brother's own names, not translated.
  static String? paletteName(int number) =>
      number >= 1 && number <= _paletteNames.length
      ? _paletteNames[number - 1]
      : null;

  static const _paletteNames = [
  'Prussian Blue',
  'Blue',
  'Teal Green',
  'Cornflower Blue',
  'Red',
  'Reddish Brown',
  'Magenta',
  'Light Lilac',
  'Lilac',
  'Mint Green',
  'Deep Gold',
  'Orange',
  'Yellow',
  'Lime Green',
  'Brass',
  'Silver',
  'Russet Brown',
  'Cream Brown',
  'Pewter',
  'Black',
  'Ultramarine',
  'Royal Purple',
  'Dark Gray',
  'Dark Brown',
  'Deep Rose',
  'Light Brown',
  'Salmon Pink',
  'Vermilion',
  'White',
  'Violet',
  'Seacrest',
  'Sky Blue',
  'Pumpkin',
  'Cream Yellow',
  'Khaki',
  'Clay Brown',
  'Leaf Green',
  'Peacock Blue',
  'Gray',
  'Warm Gray',
  'Dark Olive',
  'Flesh Pink',
  'Pink',
  'Deep Green',
  'Lavender',
  'Wisteria Violet',
  'Beige',
  'Carmine',
  'Amber Red',
  'Olive Green',
  'Dark Fuchsia',
  'Tangerine',
  'Light Blue',
  'Emerald Green',
  'Purple',
  'Moss Green',
  'Flesh Pink',
  'Harvest Gold',
  'Electric Blue',
  'Lemon Yellow',
  'Fresh Green',
  'Applique Material',
  'Applique Position',
  'Applique',
  ];

  /// The colour to save thread [i] with.
  int colorOf(int i) => colors[i] ?? _drawnColors[i % _drawnColors.length];

  late final int stitchCount = threads.fold(0, (n, t) => n + t.length);

  /// The box round every needle position, in 0.1 mm. [Rect.top] is the
  /// smallest y, which is the side nearest the person sewing.
  late final Rect bounds = _bounds();

  Rect _bounds() {
    if (stitchCount == 0) return Rect.zero;
    var left = double.infinity, bottom = double.infinity;
    var right = double.negativeInfinity, top = double.negativeInfinity;
    for (final thread in threads) {
      for (final p in thread) {
        left = math.min(left, p.x);
        right = math.max(right, p.x);
        bottom = math.min(bottom, p.y);
        top = math.max(top, p.y);
      }
    }
    return Rect.fromLTRB(left, bottom, right, top);
  }

  /// This design turned [degrees] clockwise and sized to [percent], with its
  /// middle [x] and [y] from the middle of the hoop and every position on the
  /// machine's grid of whole tenths of a millimetre. What this returns is both
  /// what is shown and what is sent.
  SewingDesign placed({
    int degrees = 0,
    num percent = 100,
    int x = 0,
    int y = 0,
  }) {
    final angle = degrees * math.pi / 180;
    final c = math.cos(angle) * percent / 100;
    final s = math.sin(angle) * percent / 100;
    final turned = SewingDesign(name, [
      for (final thread in threads)
        [
          for (final p in thread)
            NeedlePoint(
              p.x * c + p.y * s,
              p.y * c - p.x * s,
              afterMove: p.afterMove,
            ),
        ],
    ]);
    final middle = turned.bounds.center;
    return SewingDesign(name, [
      for (final thread in turned.threads)
        [
          for (final p in thread)
            NeedlePoint(
              _whole(p.x - middle.dx) + x,
              _whole(p.y - middle.dy) + y,
              afterMove: p.afterMove,
            ),
        ],
    ], colors: colors, threadNames: threadNames);
  }

  /// This design sewn all in its first thread. Where the thread was changed
  /// the hoop now travels with it uncut, as at any other move.
  SewingDesign inOneColor() => threads.length < 2
      ? this
      : SewingDesign(
          name,
          [
            [
              ...threads.first,
              for (final thread in threads.skip(1)) ...[
                NeedlePoint(thread.first.x, thread.first.y, afterMove: true),
                ...thread.skip(1),
              ],
            ],
          ],
          colors: [colors.first],
          threadNames: [threadNames.first],
        );

  /// Halves always go the same way. Away from nought would part the stitches
  /// on either side of the middle.
  static double _whole(double v) => (v + 0.5).floorToDouble();

  /// Whether every stitch is inside a sewing field [width] by [height], in
  /// 0.1 mm, whose middle is 0,0. The machine's own test.
  bool fits(int width, int height) =>
      -bounds.left <= width ~/ 2 &&
      bounds.right <= width ~/ 2 &&
      -bounds.top <= height ~/ 2 &&
      bounds.bottom <= height ~/ 2;
}
