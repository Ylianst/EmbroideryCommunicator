import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'geometry.dart';

/// A shape drawn on a grid of square pixels, [px] across, inside by the
/// non-zero rule, as fonts are drawn.
class Raster {
  Raster._(this.w, this.h, this.px, this.origin) : inside = Uint8List(w * h);

  factory Raster.of(List<Contour> contours, double px) {
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    for (final c in contours) {
      for (final p in c) {
        minX = math.min(minX, p.x);
        minY = math.min(minY, p.y);
        maxX = math.max(maxX, p.x);
        maxY = math.max(maxY, p.y);
      }
    }
    final origin = P(minX - 2 * px, minY - 2 * px);
    final w = ((maxX - minX) / px).ceil() + 4;
    final h = ((maxY - minY) / px).ceil() + 4;
    final r = Raster._(w, h, px, origin);
    for (var j = 0; j < h; j++) {
      final y = origin.y + (j + 0.5) * px;
      final crossings = <(double, int)>[];
      for (final c in contours) {
        for (var i = 0; i < c.length; i++) {
          final a = c[i], b = c[(i + 1) % c.length];
          if ((a.y <= y) != (b.y <= y)) {
            crossings.add((
              a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y),
              b.y > a.y ? 1 : -1,
            ));
          }
        }
      }
      crossings.sort((p, q) => p.$1.compareTo(q.$1));
      var winding = 0;
      var start = 0.0;
      for (final (x, dir) in crossings) {
        final was = winding;
        winding += dir;
        if (was == 0 && winding != 0) start = x;
        if (was != 0 && winding == 0) {
          final i0 = ((start - origin.x) / px - 0.5).ceil().clamp(0, w);
          final i1 = ((x - origin.x) / px - 0.5).floor().clamp(-1, w - 1);
          for (var i = i0; i <= i1; i++) {
            r.inside[j * w + i] = 1;
          }
        }
      }
    }
    return r;
  }

  final int w;
  final int h;
  final double px;

  /// The corner of pixel 0,0.
  final P origin;
  final Uint8List inside;

  P centre(int index) =>
      P(origin.x + (index % w + 0.5) * px, origin.y + (index ~/ w + 0.5) * px);

  int? indexOf(P p) {
    final i = ((p.x - origin.x) / px).floor();
    final j = ((p.y - origin.y) / px).floor();
    if (i < 0 || j < 0 || i >= w || j >= h) return null;
    return j * w + i;
  }

  bool isInside(P p) {
    final i = indexOf(p);
    return i != null && inside[i] == 1;
  }

  /// Whether the straight line from [a] to [b] stays inside.
  bool lineInside(P a, P b) {
    final n = (a.distanceTo(b) / (px * 0.5)).ceil().clamp(1, 100000);
    for (var k = 0; k <= n; k++) {
      if (!isInside(a.lerp(b, k / n))) return false;
    }
    return true;
  }

  /// The 8 neighbours of [index] that are on the grid.
  Iterable<int> neighbours(int index) sync* {
    final i = index % w, j = index ~/ w;
    for (var dj = -1; dj <= 1; dj++) {
      for (var di = -1; di <= 1; di++) {
        if (di == 0 && dj == 0) continue;
        final x = i + di, y = j + dj;
        if (x >= 0 && y >= 0 && x < w && y < h) yield y * w + x;
      }
    }
  }

  /// For each pixel inside, how far its centre is from the nearest outside
  /// one, in pixels (Felzenszwalb and Huttenlocher's exact transform).
  Float64List distances() {
    const inf = 1e20;
    final f = Float64List(w * h);
    for (var k = 0; k < f.length; k++) {
      f[k] = inside[k] == 1 ? inf : 0;
    }
    void pass(int count, int Function(int) index) {
      final v = Int32List(count);
      final z = Float64List(count + 1);
      final d = Float64List(count);
      final g = Float64List(count);
      for (var q = 0; q < count; q++) {
        g[q] = f[index(q)];
      }
      var k = 0;
      v[0] = 0;
      z[0] = -inf;
      z[1] = inf;
      for (var q = 1; q < count; q++) {
        var s = ((g[q] + q * q) - (g[v[k]] + v[k] * v[k])) / (2 * q - 2 * v[k]);
        while (s <= z[k]) {
          k--;
          s = ((g[q] + q * q) - (g[v[k]] + v[k] * v[k])) / (2 * q - 2 * v[k]);
        }
        k++;
        v[k] = q;
        z[k] = s;
        z[k + 1] = inf;
      }
      k = 0;
      for (var q = 0; q < count; q++) {
        while (z[k + 1] < q) {
          k++;
        }
        d[q] = (q - v[k]) * (q - v[k]) + g[v[k]];
      }
      for (var q = 0; q < count; q++) {
        f[index(q)] = d[q];
      }
    }

    for (var i = 0; i < w; i++) {
      pass(h, (q) => q * w + i);
    }
    for (var j = 0; j < h; j++) {
      pass(w, (q) => j * w + q);
    }
    for (var k = 0; k < f.length; k++) {
      f[k] = math.sqrt(f[k]);
    }
    return f;
  }

  /// Which piece each pixel inside belongs to, 8-connected: 0 for outside,
  /// then 1, 2 and so on. Returns the labels and how many pieces.
  (Int32List, int) pieces() {
    final label = Int32List(w * h);
    var count = 0;
    for (var start = 0; start < label.length; start++) {
      if (inside[start] == 0 || label[start] != 0) continue;
      count++;
      label[start] = count;
      final queue = Queue<int>()..add(start);
      while (queue.isNotEmpty) {
        final k = queue.removeFirst();
        for (final n in neighbours(k)) {
          if (inside[n] == 1 && label[n] == 0) {
            label[n] = count;
            queue.add(n);
          }
        }
      }
    }
    return (label, count);
  }

  /// The pixels inside thinned to lines one pixel wide (Zhang and Suen).
  Uint8List thinned() {
    final s = Uint8List.fromList(inside);
    var changed = true;
    final remove = <int>[];
    while (changed) {
      changed = false;
      for (var step = 0; step < 2; step++) {
        remove.clear();
        for (var j = 1; j < h - 1; j++) {
          for (var i = 1; i < w - 1; i++) {
            final k = j * w + i;
            if (s[k] == 0) continue;
            final p2 = s[k - w],
                p3 = s[k - w + 1],
                p4 = s[k + 1],
                p5 = s[k + w + 1];
            final p6 = s[k + w],
                p7 = s[k + w - 1],
                p8 = s[k - 1],
                p9 = s[k - w - 1];
            final b = p2 + p3 + p4 + p5 + p6 + p7 + p8 + p9;
            if (b < 2 || b > 6) continue;
            var a = 0;
            if (p2 == 0 && p3 == 1) a++;
            if (p3 == 0 && p4 == 1) a++;
            if (p4 == 0 && p5 == 1) a++;
            if (p5 == 0 && p6 == 1) a++;
            if (p6 == 0 && p7 == 1) a++;
            if (p7 == 0 && p8 == 1) a++;
            if (p8 == 0 && p9 == 1) a++;
            if (p9 == 0 && p2 == 1) a++;
            if (a != 1) continue;
            if (step == 0) {
              if (p2 * p4 * p6 != 0 || p4 * p6 * p8 != 0) continue;
            } else {
              if (p2 * p4 * p8 != 0 || p2 * p6 * p8 != 0) continue;
            }
            remove.add(k);
          }
        }
        for (final k in remove) {
          s[k] = 0;
        }
        if (remove.isNotEmpty) changed = true;
      }
    }
    return s;
  }
}

/// A place where strokes meet, or where one ends.
class Node {
  Node(this.position, this.radius);

  P position;

  /// Half the width of the stroke there, in 0.1 mm.
  double radius;

  /// A spur was cut off here: something sticks out, such as the square end
  /// of a stroke another joins just below. Kept as a node, so the strokes
  /// at it can run straight on into it.
  bool lostSpur = false;
  final List<Edge> edges = [];

  int get degree => edges.fold(0, (n, e) => n + (e.a == e.b ? 2 : 1));
}

/// The middle of a stroke, from one node to another.
class Edge {
  Edge(this.a, this.b, this.points);

  Node a;
  Node b;
  List<P> points;

  double get length => polylineLength(points);

  Node other(Node n) => identical(n, a) ? b : a;

  /// The points, starting from [n].
  List<P> from(Node n) => identical(n, a) ? points : points.reversed.toList();
}

/// The strokes of one piece of a shape: its middle lines, as a graph.
class StrokeGraph {
  StrokeGraph(this.nodes, this.edges);

  final List<Node> nodes;
  final List<Edge> edges;
}

/// The middle lines of each 8-connected piece of [raster], by thinning.
/// Short spurs into corners are cut off, and nodes with just two strokes
/// at them are joined through.
List<(StrokeGraph, int piece)> strokeGraphs(
  Raster raster,
  Int32List label,
  Float64List distance,
) {
  final skeleton = raster.thinned();
  final w = raster.w;
  int degreeOf(int k) =>
      raster.neighbours(k).where((n) => skeleton[n] == 1).length;

  // Pixels that are not on a plain line, gathered into nodes.
  final nodeOf = Int32List(skeleton.length)..fillRange(0, skeleton.length, -1);
  final nodes = <Node>[];
  final nodePixels = <List<int>>[];
  final nodePiece = <int>[];
  for (var k = 0; k < skeleton.length; k++) {
    if (skeleton[k] == 0 || nodeOf[k] != -1 || degreeOf(k) == 2) continue;
    final pixels = <int>[k];
    nodeOf[k] = nodes.length;
    for (var q = 0; q < pixels.length; q++) {
      for (final n in raster.neighbours(pixels[q])) {
        if (skeleton[n] == 1 && nodeOf[n] == -1 && degreeOf(n) != 2) {
          nodeOf[n] = nodes.length;
          pixels.add(n);
        }
      }
    }
    var sum = const P(0, 0);
    var radius = 0.0;
    for (final p in pixels) {
      sum = sum + raster.centre(p);
      radius = math.max(radius, distance[p]);
    }
    nodes.add(Node(sum * (1 / pixels.length), radius * raster.px));
    nodePixels.add(pixels);
    nodePiece.add(label[k]);
  }

  final edges = <Edge>[];
  final visited = Uint8List(skeleton.length);
  final joined = <int>{};

  void connect(Node a, Node b, List<P> points) {
    final e = Edge(a, b, points);
    edges.add(e);
    a.edges.add(e);
    b.edges.add(e);
  }

  void trace(int from, int start) {
    final path = <int>[start];
    visited[start] = 1;
    var current = start;
    while (true) {
      int? end;
      for (final n in raster.neighbours(current)) {
        if (skeleton[n] == 1 &&
            nodeOf[n] != -1 &&
            (nodeOf[n] != from || path.length > 1)) {
          end = nodeOf[n];
          break;
        }
      }
      if (end != null) {
        connect(nodes[from], nodes[end], [
          nodes[from].position,
          for (final p in path) raster.centre(p),
          nodes[end].position,
        ]);
        return;
      }
      int? next;
      for (final n in raster.neighbours(current)) {
        if (skeleton[n] == 1 && visited[n] == 0 && nodeOf[n] == -1) {
          final straight = (n - current).abs() == 1 || (n - current).abs() == w;
          if (next == null || straight) next = n;
          if (straight) break;
        }
      }
      if (next == null) {
        // A line that just stops: it ends in a node of its own.
        nodeOf[current] = nodes.length;
        nodes.add(Node(raster.centre(current), distance[current] * raster.px));
        nodePixels.add([current]);
        nodePiece.add(label[current]);
        path.removeLast();
        connect(nodes[from], nodes.last, [
          nodes[from].position,
          for (final p in path) raster.centre(p),
          nodes.last.position,
        ]);
        return;
      }
      visited[next] = 1;
      path.add(next);
      current = next;
    }
  }

  void traceFrom(int n) {
    for (var q = 0; q < nodePixels[n].length; q++) {
      for (final m in raster.neighbours(nodePixels[n][q])) {
        if (skeleton[m] == 0) continue;
        final other = nodeOf[m];
        if (other == n) continue;
        if (other != -1) {
          final key =
              (n < other ? n : other) * 1000000 + (n < other ? other : n);
          if (joined.add(key)) {
            connect(nodes[n], nodes[other], [
              nodes[n].position,
              nodes[other].position,
            ]);
          }
        } else if (visited[m] == 0) {
          trace(n, m);
        }
      }
    }
  }

  for (var n = 0; n < nodes.length; n++) {
    traceFrom(n);
  }
  // What is left are rings with no node on them: give each one.
  for (var k = 0; k < skeleton.length; k++) {
    if (skeleton[k] == 0 || visited[k] == 1 || nodeOf[k] != -1) continue;
    nodeOf[k] = nodes.length;
    nodes.add(Node(raster.centre(k), distance[k] * raster.px));
    nodePixels.add([k]);
    nodePiece.add(label[k]);
    visited[k] = 1;
    traceFrom(nodes.length - 1);
  }

  final out = <(StrokeGraph, int)>[];
  final pieces = <int, List<Node>>{};
  for (var n = 0; n < nodes.length; n++) {
    pieces.putIfAbsent(nodePiece[n], () => []).add(nodes[n]);
  }
  for (final MapEntry(key: piece, value: pieceNodes) in pieces.entries) {
    final graph = StrokeGraph(
      pieceNodes,
      edges.where((e) => pieceNodes.contains(e.a)).toList(),
    );
    _tidy(graph, raster.px);
    out.add((graph, piece));
  }
  return out;
}

void _remove(StrokeGraph g, Edge e) {
  g.edges.remove(e);
  e.a.edges.remove(e);
  e.b.edges.remove(e);
}

/// Cuts the spurs thinning leaves in corners, and joins strokes through
/// nodes that only two meet at.
void _tidy(StrokeGraph g, double px) {
  var changed = true;
  while (changed) {
    changed = false;
    for (final e in List.of(g.edges)) {
      if (g.edges.length <= 1) break;
      if (identical(e.a, e.b)) continue;
      final Node leaf, junction;
      if (e.a.degree == 1 && e.b.degree >= 3) {
        (leaf, junction) = (e.a, e.b);
      } else if (e.b.degree == 1 && e.a.degree >= 3) {
        (leaf, junction) = (e.b, e.a);
      } else {
        continue;
      }
      // The middle of a stroke stops half its width short of the end, that of
      // a corner almost in it: this is how far out it really goes.
      final reach = e.length + leaf.radius;
      if (reach < 1.6 * junction.radius + 2 * px) {
        _remove(g, e);
        g.nodes.remove(leaf);
        junction.lostSpur = true;
        changed = true;
      }
    }
    for (final n in List.of(g.nodes)) {
      if (n.edges.length != 2 || n.degree != 2 || n.lostSpur) continue;
      final e1 = n.edges[0], e2 = n.edges[1];
      if (identical(e1, e2)) continue;
      final a = e1.other(n), b = e2.other(n);
      final points = [...e1.from(a), ...e2.from(n).skip(1)];
      _remove(g, e1);
      _remove(g, e2);
      g.nodes.remove(n);
      final joined = Edge(a, b, points);
      g.edges.add(joined);
      a.edges.add(joined);
      b.edges.add(joined);
      changed = true;
    }
  }
  g.nodes.removeWhere((n) => n.edges.isEmpty && g.edges.isNotEmpty);
}
