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

  /// What each thread looks like, or null where neither the file nor the user
  /// said more than its number in [colors].
  final List<Color?> shownColors;

  /// Threads with nothing to sew are dropped, and their [colors],
  /// [threadNames] and [shownColors] with them.
  SewingDesign(
    this.name,
    List<List<NeedlePoint>> threads, {
    List<int?> colors = const [],
    List<String?> threadNames = const [],
    List<Color?> shownColors = const [],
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
       ],
       shownColors = [
         for (final (i, thread) in threads.indexed)
           if (thread.isNotEmpty)
             i < shownColors.length ? shownColors[i] : null,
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

  /// How many colours there are in Brother's palette, numbered from 1.
  static const paletteSize = 64;

  /// The last three stand for steps in sewing an appliqué, not for thread.
  static const paletteThreads = 61;

  /// What colour [number] in Brother's palette looks like, for a number from 1
  /// to [paletteSize].
  static Color paletteColor(int number) =>
      Color(0xFF000000 | _paletteRgb[number - 1]);

  static const _paletteRgb = [
    0x0E1F7C, 0x0A55A3, 0x008777, 0x4B6BAF, 0xED171F, 0xD15C00,
    0x913697, 0xE49ACB, 0x915FAC, 0x9ED67D, 0xE8A900, 0xFEBA35,
    0xFFFF00, 0x70BC1F, 0xBA9800, 0xA8A8A8, 0x7D6F00, 0xFFFFB3,
    0x4F5556, 0x000000, 0x0B3D91, 0x770176, 0x293133, 0x2A1301,
    0xF64A8A, 0xB27624, 0xFCBBC5, 0xFE370F, 0xF0F0F0, 0x6A1C8A,
    0xA8DDC4, 0x2584BB, 0xFEB343, 0xFFF36B, 0xD0A660, 0xD15400,
    0x66BA49, 0x134A46, 0x878787, 0xD8CCC6, 0x435607, 0xFDD9DE,
    0xF993BC, 0x003822, 0xB2AFD4, 0x686AB0, 0xEFE3B9, 0xF73866,
    0xB54B64, 0x132B1A, 0xC70156, 0xFE9E32, 0xA8DEEB, 0x00673E,
    0x4E2990, 0x2F7E20, 0xFFCCCC, 0xFFD911, 0x095BA6, 0xF0F970,
    0xE3F35B, 0xFF9900, 0xFFF08D, 0xFFC8C8,
  ];

  /// The number of the thread in Brother's palette that looks most like
  /// [color].
  static int nearestPaletteColor(Color color) => nearestColor(color, [
    for (var n = 1; n <= paletteThreads; n++) paletteColor(n),
  ]);

  /// The number of the one of [palette] that looks most like [color], the
  /// first being 1.
  static int nearestColor(Color color, List<Color> palette) {
    double distance(int number) {
      final other = palette[number - 1];
      // The eye tells greens apart best. How well it does reds and blues
      // depends on how much red there is.
      final red = (color.r + other.r) / 2;
      num square(double v) => v * v;
      return (2 + red) * square(color.r - other.r) +
          4 * square(color.g - other.g) +
          (3 - red) * square(color.b - other.b);
    }

    var nearest = 1;
    for (var n = 2; n <= palette.length; n++) {
      if (distance(n) < distance(nearest)) nearest = n;
    }
    return nearest;
  }

  /// The same stitches in other colours, one of each for every thread.
  SewingDesign recolored({
    required List<int?> colors,
    required List<String?> threadNames,
    required List<Color?> shownColors,
  }) => SewingDesign(
    name,
    threads,
    colors: colors,
    threadNames: threadNames,
    shownColors: shownColors,
  );

  /// The colour to save thread [i] with.
  int colorOf(int i) => colors[i] ?? _drawnColors[i % _drawnColors.length];

  late final int stitchCount = threads.fold(0, (n, t) => n + t.length);

  late final List<int> _starts = [
    for (var i = 0, n = 0; i < threads.length; n += threads[i++].length) n,
  ];

  /// How many stitches there are before the first of thread [thread].
  int stitchesBefore(int thread) => _starts[thread];

  /// The thread stitch [n] is sewn with. Both count from 0, the stitches
  /// through all the threads. After the last stitch it is the last thread.
  int threadAt(int n) {
    var i = threads.length - 1;
    while (i > 0 && _starts[i] > n) {
      i--;
    }
    return i;
  }

  /// Where stitch [n] goes, counted as in [threadAt].
  NeedlePoint stitchAt(int n) {
    final thread = threadAt(n);
    return threads[thread][n - _starts[thread]];
  }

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
    ], colors: colors, threadNames: threadNames, shownColors: shownColors);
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
          shownColors: [shownColors.first],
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
