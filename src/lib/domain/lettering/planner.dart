import 'dart:math' as math;

import 'document.dart' show TextFlow;
import 'geometry.dart';
import 'jumps.dart';
import 'skeleton.dart';

/// One place the needle goes down, in 0.1 mm, y downwards. [jump]: the hoop
/// gets there without a stitch on the way.
class Stitch {
  const Stitch(this.x, this.y, {this.jump = false});

  final double x;
  final double y;
  final bool jump;

  P get p => P(x, y);
}

/// How the letters are sewn, in 0.1 mm.
class StitchSettings {
  const StitchSettings({
    this.satinSpacing = 4,
    this.underlaySpacing = 20,
    this.runLength = 20,
    this.edgeInset = 3,
    this.pullCompensation = 1,
    this.narrowest = 5,
    this.longest = 70,
    this.shortest = 3,
    this.lock = 7,
  });

  /// From one stitch of the top satin to the next on the same side.
  final double satinSpacing;

  /// The same, for the zig-zag under it.
  final double underlaySpacing;

  /// The longest stitch of a running line.
  final double runLength;

  /// How far inside the letter's edge the first line round it is.
  final double edgeInset;

  /// How far past the edge the satin reaches each side, as the thread
  /// pulls it in.
  final double pullCompensation;

  /// No satin is narrower than this.
  final double narrowest;

  /// Stitches longer than this are cut into pieces.
  final double longest;

  /// Stitches shorter than this are left out.
  final double shortest;

  /// The little stitches that tie the thread in and off around a jump.
  final double lock;
}

/// The stitches for [shapes], in order: for each piece of each letter, a
/// running line round its edges, a patch wherever the satin will not reach,
/// then for each stroke a sparse zig-zag out along it and a dense satin back,
/// the stitches across the stroke.
///
/// With [jumps], each letter begins and ends on that side, and the thread goes
/// from one to the next by a point beyond it, for which [places] says where in
/// the text each shape is, and [flow] which way its lines go.
List<Stitch> planStitches(
  List<Shape> shapes, {
  JumpSide? jumps,
  List<Place>? places,
  TextFlow flow = TextFlow.across,
  StitchSettings settings = const StitchSettings(),
}) {
  final plan = _Plan(settings);
  if (jumps == null) {
    for (final shape in shapes) {
      plan.shape(shape);
    }
  } else {
    final out = jumpDirection(jumps, flow);
    final ways = jumpWays(
      shapes,
      places ?? List.filled(shapes.length, (line: 0, underline: false)),
      jumps,
      flow: flow,
    );
    for (final (:shape, :way) in ways) {
      if (plan.here != null) way.forEach(plan.jumpTo);
      plan.shape(shape, side: out);
    }
  }
  return plan.finish();
}

class _Plan {
  _Plan(this.s);

  final StitchSettings s;
  final List<Stitch> out = [];
  P? here;

  List<Stitch> finish() => _lock(_tidy(out, s), s);

  void stitch(P p) => out.add(Stitch(p.x, p.y));

  void jumpTo(P p) {
    out.add(Stitch(p.x, p.y, jump: true));
    here = p;
  }

  /// To [p] with running stitches: straight there if that stays inside
  /// [raster], else along the middles of the strokes of [route]. A jump if
  /// neither will do.
  void travel(P p, Raster raster, [_Route? route]) {
    final from = here;
    if (from == null) {
      jumpTo(p);
    } else if (from.distanceTo(p) < s.shortest) {
      // Near enough.
    } else if (raster.lineInside(from, p)) {
      run([from, p]);
    } else if (route?.way(from, p) case final way?) {
      run(way);
    } else {
      jumpTo(p);
    }
    here = p;
  }

  /// Running stitches along [points], every [runLength] or less, with one
  /// at each sharp corner.
  void run(List<P> points, {bool closed = false}) {
    final pts = closed ? [...points, points.first] : points;
    if (pts.length < 2) return;
    bool corner(int i) {
      if (i <= 0 || i >= pts.length - 1) return true;
      final a = pts[i] - pts[i - 1], b = pts[i + 1] - pts[i];
      if (a.length == 0 || b.length == 0) return false;
      return a.dot(b) / (a.length * b.length) < math.cos(25 * math.pi / 180);
    }

    var pending = <P>[pts.first];
    for (var i = 1; i < pts.length; i++) {
      pending.add(pts[i]);
      if (corner(i)) {
        final walker = Walker(pending);
        final pieces = (walker.length / s.runLength).ceil().clamp(1, 1 << 20);
        for (var k = 1; k <= pieces; k++) {
          stitch(walker.at(walker.length * k / pieces));
        }
        pending = [pts[i]];
      }
    }
    here = pts.last;
  }

  /// With [side], which is a direction, it begins and ends there.
  void shape(Shape drawn, {P? side}) {
    final contours = united(drawn);
    if (contours.isEmpty) return;
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    for (final c in contours) {
      for (final p in c) {
        minX = math.min(minX, p.x);
        maxX = math.max(maxX, p.x);
        minY = math.min(minY, p.y);
        maxY = math.max(maxY, p.y);
      }
    }
    final size = math.max(maxX - minX, maxY - minY);
    if (size < 1) return;
    final px = math.max(0.5, size / 350);
    final raster = Raster.of(contours, px);
    final (label, count) = raster.pieces();
    final distance = raster.distances();
    final graphs = {
      for (final (g, piece) in strokeGraphs(raster, label, distance))
        if (g.edges.isNotEmpty) piece: g,
    };

    // The pieces, nearest first.
    final remaining = <int>[for (var piece = 1; piece <= count; piece++) piece];
    final pieceContours = <int, List<Contour>>{};
    for (final c in contours) {
      final piece = _pieceOf(c, raster, label);
      if (piece != null) pieceContours.putIfAbsent(piece, () => []).add(c);
    }
    remaining.removeWhere((piece) => !pieceContours.containsKey(piece));

    /// How far a piece reaches towards [side].
    double reach(int piece) => pieceContours[piece]!
        .expand((c) => c)
        .map((p) => p.dot(side!))
        .reduce(math.max);
    var first = true;
    while (remaining.isNotEmpty) {
      final at =
          here ??
          (side == null
              ? P(minX, maxY)
              : P(side.x > 0 ? maxX : minX, side.y > 0 ? maxY : minY));
      if (first && side != null) {
        // The one furthest that way, as others might cover the thread to it.
        remaining.sort((a, b) => reach(b).compareTo(reach(a)));
      } else {
        remaining.sort(
          (a, b) => _nearest(
            pieceContours[a]!,
            at,
          ).compareTo(_nearest(pieceContours[b]!, at)),
        );
      }
      final piece = remaining.removeAt(0);
      final graph =
          graphs[piece] ??
          _line(pieceContours[piece]!, raster, label, piece, distance);
      if (graph == null) continue;
      _piece(
        pieceContours[piece]!,
        graph,
        raster,
        label,
        piece,
        distance,
        contours,
        side: first || remaining.isEmpty ? side : null,
      );
      first = false;
    }
  }

  static double _nearest(List<Contour> contours, P at) {
    var best = double.infinity;
    for (final c in contours) {
      for (final p in c) {
        best = math.min(best, p.distanceTo(at));
      }
    }
    return best;
  }

  /// The piece a contour bounds: the one its edge has the most pixels of
  /// beside it.
  static int? _pieceOf(Contour c, Raster raster, List<int> label) {
    final votes = <int, int>{};
    for (var i = 0; i < c.length; i += math.max(1, c.length ~/ 40)) {
      final k = raster.indexOf(c[i]);
      if (k == null) continue;
      for (final n in [k, ...raster.neighbours(k)]) {
        if (label[n] != 0) {
          votes[label[n]] = (votes[label[n]] ?? 0) + 1;
        }
      }
    }
    if (votes.isEmpty) return null;
    return votes.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
  }

  /// For a piece thinning left nothing of, as a small dot can be: one stroke
  /// along its longest way.
  static StrokeGraph? _line(
    List<Contour> contours,
    Raster raster,
    List<int> label,
    int piece,
    List<double> distance,
  ) {
    final pixels = [
      for (var k = 0; k < label.length; k++)
        if (label[k] == piece) k,
    ];
    if (pixels.isEmpty) return null;
    final (c, axis) = _axis(pixels, raster);
    final ahead = math.max(1.0, (rayHit(contours, c, axis) ?? 2) - 2);
    final behind = math.max(1.0, (rayHit(contours, c, -axis) ?? 2) - 2);
    var radius = 0.0;
    for (final k in pixels) {
      radius = math.max(radius, distance[k] * raster.px);
    }
    final a = Node(c - axis * behind, radius),
        b = Node(c + axis * ahead, radius);
    final e = Edge(a, b, [a.position, c, b.position]);
    a.edges.add(e);
    b.edges.add(e);
    return StrokeGraph([a, b], [e]);
  }

  void _piece(
    List<Contour> contours,
    StrokeGraph graph,
    Raster raster,
    List<int> label,
    int piece,
    List<double> distance,
    List<Contour> allContours, {
    P? side,
  }) {
    final at = here ?? contours.first.first;
    double radiusAt(P p) {
      final k = raster.indexOf(p);
      return k == null ? 0 : distance[k] * raster.px;
    }

    final route = _Route(graph, raster);

    // Each stroke smoothed, and run on to the edge where it stops short.
    final strokes = <Edge, List<P>>{};
    final satins = <Edge, List<List<P>>>{};
    for (final e in graph.edges) {
      strokes[e] = _smoothed(e, raster, radiusAt, allContours);
      satins[e] = _atCorners(strokes[e]!, radiusAt, allContours);
    }

    // Start where a stroke ends, near where the needle is, or as far to the
    // side wanted as the strokes go.
    final (start, startPoint) = side == null
        ? _nearestEnd(graph, strokes, at)
        : _outermost(graph, strokes, satins, side, at, radiusAt);
    // The edge there.
    final door = side == null
        ? startPoint
        : startPoint +
              side *
                  math.max(
                    0,
                    (rayHit(allContours, startPoint, side) ?? 1.5) - 1.5,
                  );

    // 1. A running line round each edge, a little inside it.
    final edges = [for (final c in contours) _inset(c, raster, allContours)];
    var begun = false;
    while (edges.isNotEmpty) {
      final from = side != null && !begun ? door : here ?? startPoint;
      begun = true;
      var best = 0, vertex = 0;
      var nearest = double.infinity;
      for (var i = 0; i < edges.length; i++) {
        for (var j = 0; j < edges[i].length; j++) {
          final d = edges[i][j].distanceTo(from);
          if (d < nearest) (best, vertex, nearest) = (i, j, d);
        }
      }
      final c = edges.removeAt(best);
      final ordered = [...c.sublist(vertex), ...c.sublist(0, vertex)];
      travel(ordered.first, raster, route);
      run(ordered, closed: true);
    }

    // 2. Whatever the satin will miss.
    final patches = _patches(
      satins.values.expand((lines) => lines),
      raster,
      label,
      piece,
      radiusAt,
      allContours,
    );
    while (patches.isNotEmpty) {
      final from = here ?? startPoint;
      patches.sort(
        (a, b) => a.first.distanceTo(from).compareTo(b.first.distanceTo(from)),
      );
      final patch = patches.removeAt(0);
      travel(patch.first, raster, route);
      patch.skip(1).forEach(stitch);
      here = patch.last;
    }

    // 3 and 4. Out along each stroke with the zig-zag, and back with the
    // satin, depth first, so that each satin covers the zig-zag under it and
    // the way the needle went to get there.
    travel(startPoint, raster, route);
    final done = <Edge>{};
    final seen = <Node>{start};
    void visit(Node u) {
      for (final e in List.of(u.edges)) {
        if (!done.add(e)) continue;
        final w = e.other(u);
        final line = identical(e.a, u)
            ? strokes[e]!
            : strokes[e]!.reversed.toList();
        _underlay(line, radiusAt, allContours);
        if (seen.add(w)) visit(w);
        // Back to u, a piece at a time.
        final pieces = identical(e.a, u)
            ? satins[e]!
            : [
                for (final piece in satins[e]!.reversed)
                  piece.reversed.toList(),
              ];
        for (final piece in pieces.reversed) {
          _satin(piece.reversed.toList(), radiusAt, allContours);
        }
      }
    }

    visit(start);
    // Off at the edge, and not from the far side of the stroke.
    if (side != null && here!.distanceTo(door) >= s.shortest) {
      stitch(door);
      here = door;
    }
  }

  /// The end of a stroke nearest [at], or else the nearest place where they
  /// meet, and where the satin gets to there.
  (Node, P) _nearestEnd(StrokeGraph graph, Map<Edge, List<P>> strokes, P at) {
    final start =
        (graph.nodes.where((n) => n.degree == 1).toList()..sort(
              (a, b) => a.position
                  .distanceTo(at)
                  .compareTo(b.position.distanceTo(at)),
            ))
            .firstOrNull ??
        (graph.nodes.toList()..sort(
              (a, b) => a.position
                  .distanceTo(at)
                  .compareTo(b.position.distanceTo(at)),
            ))
            .first;
    return (start, _endPoint(start, strokes));
  }

  /// The place the satin gets to furthest towards [side], the nearest to [at]
  /// if there are several. Where that is halfway along a stroke, the stroke is
  /// cut in two there, so that the sewing can begin and end at it.
  (Node, P) _outermost(
    StrokeGraph graph,
    Map<Edge, List<P>> strokes,
    Map<Edge, List<List<P>>> satins,
    P side,
    P at,
    double Function(P) radiusAt,
  ) {
    final found = <(Edge, int piece, double along, P)>[];
    var furthest = -double.infinity;
    for (final e in graph.edges) {
      for (final (k, line) in satins[e]!.indexed) {
        final walker = Walker(line);
        final steps = math.max(1, (walker.length / 2).ceil());
        for (var i = 0; i <= steps; i++) {
          final along = walker.length * i / steps;
          final p = walker.at(along);
          found.add((e, k, along, p));
          furthest = math.max(furthest, p.dot(side));
        }
      }
    }
    if (found.isEmpty) return _nearestEnd(graph, strokes, at);
    final (e, k, along, place) = found
        .where((f) => f.$4.dot(side) > furthest - 3)
        .reduce((a, b) => a.$4.distanceTo(at) <= b.$4.distanceTo(at) ? a : b);

    // At a corner or an end, if it is near one.
    final pieces = satins[e]!;
    final walker = Walker(pieces[k]);
    final near = 1.5 * math.max(radiusAt(place), 5);
    final List<List<P>> before, after;
    final fromEnd = walker.length - along;
    if (along < near && along <= fromEnd) {
      if (k == 0) return (e.a, pieces.first.first);
      (before, after) = (pieces.sublist(0, k), pieces.sublist(k));
    } else if (fromEnd < near) {
      if (k == pieces.length - 1) return (e.b, pieces.last.last);
      (before, after) = (pieces.sublist(0, k + 1), pieces.sublist(k + 1));
    } else {
      // The two overlap a little, so as not to leave a gap.
      before = [...pieces.sublist(0, k), walker.part(0, along + 2)];
      after = [walker.part(along - 2, walker.length), ...pieces.sublist(k + 1)];
    }

    final stroke = Walker(strokes[e]!);
    var cut = 0.0;
    var nearest = double.infinity;
    for (var d = 0.0; d <= stroke.length; d += 1) {
      final far = stroke.at(d).distanceTo(place);
      if (far < nearest) (cut, nearest) = (d, far);
    }
    final node = Node(place, radiusAt(place));
    graph.nodes.add(node);
    graph.edges.remove(e);
    e.a.edges.remove(e);
    e.b.edges.remove(e);
    void join(Node a, Node b, List<P> line, List<List<P>> satin) {
      final half = Edge(a, b, line);
      graph.edges.add(half);
      a.edges.add(half);
      b.edges.add(half);
      strokes[half] = line;
      satins[half] = satin;
    }

    join(e.a, node, stroke.part(0, cut), before);
    join(node, e.b, stroke.part(cut, stroke.length), after);
    strokes.remove(e);
    satins.remove(e);
    return (node, place);
  }

  /// The places in [piece] that none of [satins] reaches, as the outside of a
  /// sharp bend can be: for each a satin of its own, to go under the rest.
  List<List<P>> _patches(
    Iterable<List<P>> satins,
    Raster raster,
    List<int> label,
    int piece,
    double Function(P) radiusAt,
    List<Contour> contours,
  ) {
    const thread = 2.0; // Half as wide as it is.
    const smallest = 25.0; // A quarter of a square millimetre.
    final px = raster.px, w = raster.w;
    final bare = [for (final l in label) l == piece];
    for (final line in satins) {
      final ribs = _ribs(
        line,
        s.satinSpacing / 2,
        radiusAt,
        contours,
        extra: s.pullCompensation,
      );
      for (var k = 1; k < ribs.length; k++) {
        final a = k.isOdd ? ribs[k - 1].$1 : ribs[k - 1].$2;
        final d = (k.isOdd ? ribs[k].$2 : ribs[k].$1) - a;
        int cell(double v, double origin, int count) =>
            ((v - origin) / px).floor().clamp(0, count - 1);
        final x0 = cell(a.x + math.min(0, d.x) - thread, raster.origin.x, w);
        final x1 = cell(a.x + math.max(0, d.x) + thread, raster.origin.x, w);
        final y0 = cell(
          a.y + math.min(0, d.y) - thread,
          raster.origin.y,
          raster.h,
        );
        final y1 = cell(
          a.y + math.max(0, d.y) + thread,
          raster.origin.y,
          raster.h,
        );
        final square = math.max(d.dot(d), 1e-9);
        for (var y = y0; y <= y1; y++) {
          for (var i = y * w + x0; i <= y * w + x1; i++) {
            if (!bare[i]) continue;
            final to = raster.centre(i) - a;
            final t = (to.dot(d) / square).clamp(0.0, 1.0);
            if ((to - d * t).length <= thread) bare[i] = false;
          }
        }
      }
    }

    final out = <List<P>>[];
    for (var k = 0; k < bare.length; k++) {
      if (!bare[k]) continue;
      bare[k] = false;
      final place = [k];
      for (var q = 0; q < place.length; q++) {
        for (final n in raster.neighbours(place[q])) {
          if (!bare[n]) continue;
          bare[n] = false;
          place.add(n);
        }
      }
      if (place.length * px * px < smallest) continue;
      final (middle, along) = _axis(place, raster);
      final across = along.normal;
      // Its two sides at each step along it.
      final step = s.satinSpacing / 2;
      final sides = <int, (double, double)>{};
      for (final i in place) {
        final d = raster.centre(i) - middle;
        final at = (d.dot(along) / step).round(), side = d.dot(across);
        final (low, high) = sides[at] ?? (side, side);
        sides[at] = (math.min(low, side), math.max(high, side));
      }
      final patch = <P>[];
      for (final at in sides.keys.toList()..sort()) {
        final (low, high) = sides[at]!;
        final c = middle + along * (at * step) + across * ((low + high) / 2);
        // A little under the satin beside it, but not out of the letter.
        double reach(P way) => math.min(
          (high - low) / 2 + thread,
          (rayHit(contours, c, way) ?? 0) + s.pullCompensation,
        );
        patch.add(
          patch.length.isEven
              ? c + across * reach(across)
              : c - across * reach(-across),
        );
      }
      if (patch.length < 2) continue;
      // In and out by the place furthest from the edge: from there, there is
      // a way on inside the letter.
      var door = raster.centre(place.first);
      for (final i in place) {
        final c = raster.centre(i);
        if (radiusAt(c) > radiusAt(door)) door = c;
      }
      out.add([door, ...patch, door]);
    }
    return out;
  }

  /// The middle of [pixels], and which way they are longest.
  static (P, P) _axis(List<int> pixels, Raster raster) {
    var c = const P(0, 0);
    for (final k in pixels) {
      c = c + raster.centre(k);
    }
    c = c * (1 / pixels.length);
    var xx = 0.0, xy = 0.0, yy = 0.0;
    for (final k in pixels) {
      final d = raster.centre(k) - c;
      xx += d.x * d.x;
      xy += d.x * d.y;
      yy += d.y * d.y;
    }
    final angle = 0.5 * math.atan2(2 * xy, xx - yy);
    return (c, P(math.cos(angle), math.sin(angle)));
  }

  /// [line] cut where it turns sharply, as at the corners of a B. Satin
  /// round such a turn would put every stitch on its inside in the same
  /// hole; instead each side runs straight on past the corner to the far
  /// edge, and the two overlap there.
  List<List<P>> _atCorners(
    List<P> line,
    double Function(P) radiusAt,
    List<Contour> contours,
  ) {
    final walker = Walker(line);
    final length = walker.length;
    if (length < 10) return [line];
    final turns = <(double d, double turn, double radius)>[];
    for (var d = 0.0; d <= length; d += 1) {
      final r = math.max(radiusAt(walker.at(d)), 3.0);
      if (d < r || d > length - r) {
        turns.add((d, 0, r));
        continue;
      }
      final back = (walker.at(d) - walker.at(d - r)).unit;
      final ahead = (walker.at(d + r) - walker.at(d)).unit;
      turns.add((d, math.acos(back.dot(ahead).clamp(-1.0, 1.0)), r));
    }
    // The sharpest point of each stretch that turns more than 55 degrees.
    const sharp = 55 * math.pi / 180;
    final corners = <(double, double)>[];
    (double, double, double)? best;
    for (final t in [...turns, (length + 1, 0.0, 0.0)]) {
      if (t.$2 > sharp) {
        if (best == null || t.$2 > best.$2) best = t;
      } else if (best != null) {
        corners.add((best.$1, best.$3));
        best = null;
      }
    }
    if (corners.isEmpty) return [line];

    // Back off the corner by its radius, then straight on, as far as the
    // edge allows.
    List<P> straightOn(List<P> piece, double radius) {
      final w = Walker(piece);
      final keep = math.max(w.length * 0.5, w.length - radius);
      final tip = w.at(keep);
      final direction = w.tangent(math.max(0, keep - radius / 2), radius / 2);
      final room = (rayHit(contours, tip, direction) ?? 3 * radius) - 1.5;
      final reach = math.max(0.0, math.min(3 * radius, room));
      return [
        for (var i = 0; i < piece.length && w.lengths[i] < keep; i++) piece[i],
        tip,
        tip + direction * reach,
      ];
    }

    final out = <List<P>>[];
    var from = 0.0;
    for (var k = 0; k <= corners.length; k++) {
      final to = k < corners.length ? corners[k].$1 : length;
      var piece = walker.part(from, to);
      if (k < corners.length) piece = straightOn(piece, corners[k].$2);
      if (k > 0) {
        piece = straightOn(
          piece.reversed.toList(),
          corners[k - 1].$2,
        ).reversed.toList();
      }
      out.add(piece);
      from = to;
    }
    return out;
  }

  /// Where a stroke from [n] ends, run on to the edge.
  P _endPoint(Node n, Map<Edge, List<P>> strokes) {
    if (n.edges.isEmpty) return n.position;
    final e = n.edges.first;
    return identical(e.a, n) ? strokes[e]!.first : strokes[e]!.last;
  }

  List<P> _smoothed(
    Edge e,
    Raster raster,
    double Function(P) radiusAt,
    List<Contour> contours,
  ) {
    final pts = e.points;
    var radius = 0.0;
    for (final p in pts) {
      radius += radiusAt(p);
    }
    radius = pts.isEmpty ? 0 : radius / pts.length;
    final window = (radius / raster.px * 0.6).round().clamp(1, 8);
    final smooth = <P>[];
    for (var i = 0; i < pts.length; i++) {
      if (i == 0 || i == pts.length - 1) {
        smooth.add(pts[i]);
        continue;
      }
      var sum = const P(0, 0);
      var n = 0;
      for (var k = i - window; k <= i + window; k++) {
        if (k < 0 || k >= pts.length) continue;
        sum = sum + pts[k];
        n++;
      }
      smooth.add(sum * (1 / n));
    }
    var line = smooth;
    // Into a junction, straight on as the stroke was going before it: the
    // middle line bends towards where the strokes meet, and the satin would
    // fan out round the bend. Where a spur was cut off, on to the far edge,
    // so that what sticks out there, as the top of a g's stem does, is
    // covered.
    List<P> straightIn(List<P> line, Node end) {
      final walker = Walker(line);
      final cut = math.min(end.radius, walker.length * 0.4);
      if (cut < 2) return line;
      final keep = walker.length - cut;
      final kept = [
        for (var i = 0; i < line.length && walker.lengths[i] < keep; i++)
          line[i],
        walker.at(keep),
      ];
      final direction = walker.tangent(math.max(0, keep - cut / 2), cut / 2);
      final room = (rayHit(contours, kept.last, direction) ?? cut) - 1.5;
      final reach = end.lostSpur
          ? math.min(cut + 2.5 * end.radius, room)
          : math.min(cut, room);
      return [...kept, kept.last + direction * math.max(0, reach)];
    }

    if (e.a.degree >= 2 && !identical(e.a, e.b)) {
      line = straightIn(line.reversed.toList(), e.a).reversed.toList();
    }
    if (e.b.degree >= 2 && !identical(e.a, e.b)) {
      line = straightIn(line, e.b);
    }
    // Run on past an end that is not a junction, to the edge.
    P extend(List<P> line, Node end, bool atStart) {
      final walker = Walker(atStart ? line.reversed.toList() : line);
      final reach = math.min(
        walker.length * 0.5,
        math.max(2 * end.radius, 10.0),
      );
      final tip = walker.points.last;
      final direction = (tip - walker.at(walker.length - reach)).unit;
      final hit = rayHit(contours, tip, direction);
      if (hit == null || hit < 2) return tip;
      return tip + direction * (hit - 1.5);
    }

    if (e.a.degree == 1 && !identical(e.a, e.b)) {
      line = [extend(line, e.a, true), ...line];
    }
    if (e.b.degree == 1 && !identical(e.a, e.b)) {
      line = [...line, extend(line, e.b, false)];
    }
    return line;
  }

  /// Across the stroke at each step along it: the two places the satin
  /// reaches, from the middle line out to the edge either side.
  List<(P, P)> _ribs(
    List<P> line,
    double spacing,
    double Function(P) radiusAt,
    List<Contour> contours, {
    double inset = 0,
    double extra = 0,
  }) {
    final walker = Walker(line);
    if (walker.length < 0.5) return const [];
    final n = math.max(1, (walker.length / spacing).ceil());
    final radii = [
      for (var k = 0; k <= n; k++) radiusAt(walker.at(walker.length * k / n)),
    ];
    // Towards an end the edge comes nearer in front, and yet the stroke is no
    // narrower there: it is as wide as where that begins.
    final steep = 0.3 * walker.length / n;
    var first = 0, last = n;
    while (first < last && radii[first + 1] > radii[first] + steep) {
      first++;
    }
    while (last > first && radii[last - 1] > radii[last] + steep) {
      last--;
    }
    final out = <(P, P)>[];
    for (var k = 0; k <= n; k++) {
      final d = walker.length * k / n;
      final c = walker.at(d);
      final radius = math.max(radii[k.clamp(first, last)], 2.0);
      final t = walker.tangent(d, math.max(radius, 4));
      final across = t.normal;
      // A stroke crossing this one would carry the satin on along it; it
      // reaches no further than the stroke's own width.
      final limit = math.max(1.5 * radius, radius + 3);
      var left = math.min(rayHit(contours, c, across) ?? limit, limit);
      var right = math.min(rayHit(contours, c, -across) ?? limit, limit);
      if (inset > 0) {
        left = math.max(0, left - math.min(inset, left * 0.3));
        right = math.max(0, right - math.min(inset, right * 0.3));
      }
      left += extra;
      right += extra;
      final narrowBy = s.narrowest - (left + right);
      if (narrowBy > 0 && inset == 0) {
        left += narrowBy / 2;
        right += narrowBy / 2;
      }
      out.add((c + across * left, c - across * right));
    }
    return out;
  }

  /// A sparse zig-zag along [line], or for a thin stroke a running line.
  void _underlay(
    List<P> line,
    double Function(P) radiusAt,
    List<Contour> contours,
  ) {
    final ribs = _ribs(
      line,
      s.underlaySpacing / 2,
      radiusAt,
      contours,
      inset: 4,
    );
    final wide = ribs.where((r) => r.$1.distanceTo(r.$2) >= 12).length;
    if (ribs.isEmpty || wide < ribs.length / 2) {
      run(line);
      return;
    }
    for (var k = 0; k < ribs.length; k++) {
      stitch(k.isEven ? ribs[k].$1 : ribs[k].$2);
    }
    here = line.last;
  }

  /// The dense satin along [line], its stitches straight across it.
  void _satin(
    List<P> line,
    double Function(P) radiusAt,
    List<Contour> contours,
  ) {
    final ribs = _ribs(
      line,
      s.satinSpacing / 2,
      radiusAt,
      contours,
      extra: s.pullCompensation,
    );
    for (var k = 0; k < ribs.length; k++) {
      stitch(k.isEven ? ribs[k].$1 : ribs[k].$2);
    }
    here = out.isEmpty ? line.last : out.last.p;
  }

  /// [c] moved a little inwards, less where the letter is thin.
  Contour _inset(Contour c, Raster raster, List<Contour> contours) {
    final out = <P>[];
    for (var i = 0; i < c.length; i++) {
      final prev = c[(i - 1 + c.length) % c.length],
          p = c[i],
          next = c[(i + 1) % c.length];
      var normal = ((p - prev).unit.normal + (next - p).unit.normal).unit;
      if (!raster.isInside(p + normal * raster.px * 1.5)) normal = -normal;
      final across = rayHit(contours, p + normal * 0.01, normal) ?? 0;
      out.add(p + normal * math.min(s.edgeInset, across * 0.25));
    }
    return out;
  }
}

/// Each run between jumps tied in after its first stitch and off before
/// its last, with a little stitch out and back.
List<Stitch> _lock(List<Stitch> stitches, StitchSettings s) {
  final out = <Stitch>[];
  var a = 0;
  while (a < stitches.length) {
    var b = a + 1;
    while (b < stitches.length && !stitches[b].jump) {
      b++;
    }
    // The run is a to b - 1.
    final run = stitches.sublist(a, b);
    out.add(run.first);
    if (run.length > 1) {
      Stitch? toward(Stitch from, Iterable<Stitch> others) {
        for (final o in others) {
          final d = o.p - from.p;
          if (d.length > 1) {
            final reach = math.min(s.lock, d.length);
            if (reach < s.shortest) return null;
            final q = from.p + d.unit * reach;
            return Stitch(q.x, q.y);
          }
        }
        return null;
      }

      final tieIn = toward(run.first, run.skip(1));
      if (tieIn != null) out.addAll([tieIn, Stitch(run.first.x, run.first.y)]);
      out.addAll(run.skip(1));
      final tieOff = toward(run.last, run.reversed.skip(1));
      if (tieOff != null) out.addAll([tieOff, Stitch(run.last.x, run.last.y)]);
    }
    a = b;
  }
  return out;
}

/// No stitch longer than [StitchSettings.longest], and none too short to
/// sew.
List<Stitch> _tidy(List<Stitch> stitches, StitchSettings s) {
  final out = <Stitch>[];
  for (final st in stitches) {
    if (out.isEmpty) {
      out.add(st);
      continue;
    }
    final last = out.last;
    final gap = st.p.distanceTo(last.p);
    if (gap < s.shortest) {
      // A jump that goes nowhere is no jump; the stitch after it is kept.
      continue;
    }
    if (st.jump) {
      out.add(st);
      continue;
    }
    final pieces = (gap / s.longest).ceil();
    for (var i = 1; i <= pieces; i++) {
      final p = last.p.lerp(st.p, i / pieces);
      out.add(Stitch(p.x, p.y));
    }
  }
  return out;
}

/// The middles of the strokes of a piece, as a network of points about a
/// millimetre apart, for the needle to travel along unseen under the satin.
class _Route {
  _Route(StrokeGraph graph, this.raster) {
    final ids = <Node, int>{};
    int nodeId(Node n) => ids.putIfAbsent(n, () => _add(n.position));
    for (final e in graph.edges) {
      var previous = nodeId(e.a);
      var since = 0.0;
      for (var i = 1; i < e.points.length - 1; i++) {
        since += e.points[i].distanceTo(e.points[i - 1]);
        if (since < 10) continue;
        since = 0;
        final id = _add(e.points[i]);
        _link(previous, id);
        previous = id;
      }
      _link(previous, nodeId(e.b));
    }
  }

  final Raster raster;
  final List<P> points = [];
  final List<List<int>> next = [];

  int _add(P p) {
    points.add(p);
    next.add([]);
    return points.length - 1;
  }

  void _link(int a, int b) {
    if (a == b) return;
    next[a].add(b);
    next[b].add(a);
  }

  /// The nearest point that can be reached from [p] in a straight line.
  int? _nearestReachable(P p) {
    final order = List.generate(points.length, (i) => i)
      ..sort(
        (a, b) => points[a].distanceTo(p).compareTo(points[b].distanceTo(p)),
      );
    for (final i in order.take(40)) {
      if (raster.lineInside(p, points[i])) return i;
    }
    return null;
  }

  /// From [from] to [to] by the shortest way along the strokes.
  List<P>? way(P from, P to) {
    final a = _nearestReachable(from), b = _nearestReachable(to);
    if (a == null || b == null) return null;
    final distance = List.filled(points.length, double.infinity);
    final previous = List<int>.filled(points.length, -1);
    final done = List.filled(points.length, false);
    distance[a] = 0;
    while (true) {
      var u = -1;
      for (var i = 0; i < points.length; i++) {
        if (!done[i] &&
            distance[i].isFinite &&
            (u == -1 || distance[i] < distance[u])) {
          u = i;
        }
      }
      if (u == -1) return null;
      if (u == b) break;
      done[u] = true;
      for (final v in next[u]) {
        final d = distance[u] + points[u].distanceTo(points[v]);
        if (d < distance[v]) {
          distance[v] = d;
          previous[v] = u;
        }
      }
    }
    final path = <P>[to];
    for (var i = b; i != -1; i = previous[i]) {
      path.add(points[i]);
    }
    path.add(from);
    return path.reversed.toList();
  }
}
