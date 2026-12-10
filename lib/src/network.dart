// Port of route-map-matching@1.0.1 `src/network.ts` (MIT, Raya Prasetya).
import 'dart:math' as math;
import 'dart:typed_data';

import 'constants.dart';
import 'geo.dart';

/// A road polyline and how the matcher should weigh it.
class Road {
  /// Creates a road along [coordinates].
  const Road(this.coordinates, {this.penalty = 0, this.factor = 1, this.oneway = 0});

  /// The polyline as `(lng, lat)` pairs.
  final List<Position> coordinates;

  /// Metres added to the score of a candidate on this road. Raise it for service roads and tracks.
  final double penalty;

  /// Cost multiplier when routing across gaps. Raise it to prefer main roads.
  final double factor;

  /// `1` = one-way in the drawing direction, `-1` = one-way against it, `0` = two-way. Driving the wrong way costs
  /// three times the distance.
  final int oneway;
}

/// A road graph built by [buildNetwork]: nodes, edges in compressed sparse row form and a spatial grid of edges.
///
/// Build it once and reuse it for many traces. It holds only typed lists and a map, so it can be sent to another
/// isolate. Treat every list as read-only.
final class Network {
  Network._({
    required this.nodeCount,
    required this.nodeLng,
    required this.nodeLat,
    required this.arcStart,
    required this.arcNode,
    required this.arcDistance,
    required this.arcWeight,
    required this.edgeCount,
    required this.edgeA,
    required this.edgeB,
    required this.edgeLength,
    required this.edgePenalty,
    required this.edgeFactor,
    required this.edgeForward,
    required this.edgeBackward,
    required this.edgeOneway,
    required this.edgeDirX,
    required this.edgeDirY,
    required this.edgeHasDir,
    required this.cells,
  });

  /// Number of nodes.
  final int nodeCount;

  /// Longitude of each node.
  final Float64List nodeLng;

  /// Latitude of each node.
  final Float64List nodeLat;

  /// Arcs leaving node `n` are `arcStart[n]` (inclusive) to `arcStart[n + 1]` (exclusive).
  final Int32List arcStart;

  /// Target node of each arc.
  final Int32List arcNode;

  /// Length of each arc in metres, times 3 against a one-way road.
  final Float64List arcDistance;

  /// [arcDistance] times the road's [Road.factor].
  final Float64List arcWeight;

  /// Number of edges (each edge is two arcs).
  final int edgeCount;

  /// First node of each edge.
  final Int32List edgeA;

  /// Second node of each edge.
  final Int32List edgeB;

  /// Length of each edge in metres.
  final Float64List edgeLength;

  /// [Road.penalty] of each edge.
  final Float64List edgePenalty;

  /// [Road.factor] of each edge.
  final Float64List edgeFactor;

  /// Cost multiplier from A to B (3 when the road is one-way from B to A, else 1).
  final Float64List edgeForward;

  /// Cost multiplier from B to A (3 when the road is one-way from A to B, else 1).
  final Float64List edgeBackward;

  /// [Road.oneway] of each edge.
  final Int8List edgeOneway;

  /// Unit direction A → B of each edge, east component (scaled by the cosine of the latitude).
  final Float64List edgeDirX;

  /// Unit direction A → B of each edge, north component.
  final Float64List edgeDirY;

  /// 1 when the edge has a direction (non-zero length).
  final Uint8List edgeHasDir;

  /// Edges per grid cell of 0.0005 degrees, keyed by [cellKey].
  final Map<int, Int32List> cells;
}

const _offset = 16777216;
const _span = 33554432;

/// Key of grid cell ([gx], [gy]) in [Network.cells].
int cellKey(int gx, int gy) => (gx + _offset) * _span + (gy + _offset);

const _pair = 67108864;
int _pairKey(int a, int b) => a < b ? a * _pair + b : b * _pair + a;

void _forCells(double aLng, double aLat, double bLng, double bLat, void Function(int key) fn) {
  final x0 = (math.min(aLng, bLng) / cell).floor();
  final x1 = (math.max(aLng, bLng) / cell).floor();
  final y0 = (math.min(aLat, bLat) / cell).floor();
  final y1 = (math.max(aLat, bLat) / cell).floor();
  for (var gx = x0; gx <= x1; gx++) {
    for (var gy = y0; gy <= y1; gy++) {
      fn(cellKey(gx, gy));
    }
  }
}

/// Builds a road graph from [roads]. Vertices closer than 1.5 m are merged, and a line that ends within 3 m of the
/// middle of another line is joined to it. Coordinates must be finite.
Network buildNetwork(Iterable<Road> roads) {
  final lngs = <double>[];
  final lats = <double>[];
  final nodeCells = <int, List<int>>{};
  int nodeAt(double lng, double lat) {
    final gx = (lng / nodeCell).floor();
    final gy = (lat / nodeCell).floor();
    for (var x = gx - 1; x <= gx + 1; x++) {
      for (var y = gy - 1; y <= gy + 1; y++) {
        final list = nodeCells[cellKey(x, y)];
        if (list == null) continue;
        for (final n in list) {
          if (distance(lngs[n], lats[n], lng, lat) <= mergeM) return n;
        }
      }
    }
    final n = lngs.length;
    lngs.add(lng);
    lats.add(lat);
    (nodeCells[cellKey(gx, gy)] ??= []).add(n);
    return n;
  }

  final pieceA = <int>[];
  final pieceB = <int>[];
  final piecePenalty = <double>[];
  final pieceFactor = <double>[];
  final pieceOneway = <int>[];
  final pieceSplits = <List<({double t, int n})>?>[];
  final pairs = <int>{};
  final degree = <int, int>{};
  for (final road in roads) {
    final line = road.coordinates;
    for (var i = 1; i < line.length; i++) {
      final a = nodeAt(line[i - 1].$1, line[i - 1].$2);
      final b = nodeAt(line[i].$1, line[i].$2);
      final key = _pairKey(a, b);
      if (a == b || pairs.contains(key)) continue;
      pairs.add(key);
      pieceA.add(a);
      pieceB.add(b);
      piecePenalty.add(road.penalty);
      pieceFactor.add(road.factor);
      pieceOneway.add(road.oneway);
      pieceSplits.add(null);
      degree[a] = (degree[a] ?? 0) + 1;
      degree[b] = (degree[b] ?? 0) + 1;
    }
  }

  final pieceCells = <int, List<int>>{};
  for (var p = 0; p < pieceA.length; p++) {
    final a = pieceA[p];
    final b = pieceB[p];
    _forCells(lngs[a], lats[a], lngs[b], lats[b], (key) => (pieceCells[key] ??= []).add(p));
  }
  for (final MapEntry(key: n, value: d) in degree.entries) {
    if (d != 1) continue;
    final nLng = lngs[n];
    final nLat = lats[n];
    final cosN = math.cos(nLat * rad);
    final gx = (nLng / cell).floor();
    final gy = (nLat / cell).floor();
    var bestPiece = -1;
    var bestT = 0.0;
    var bestD = double.infinity;
    for (var x = gx - 1; x <= gx + 1; x++) {
      for (var y = gy - 1; y <= gy + 1; y++) {
        final list = pieceCells[cellKey(x, y)];
        if (list == null) continue;
        for (final p in list) {
          final a = pieceA[p];
          final b = pieceB[p];
          if (a == n || b == n) continue;
          final pr = project(nLng, nLat, cosN, lngs[a], lats[a], lngs[b], lats[b]);
          if (pr.d > joinM || pr.t <= 0 || pr.t >= 1) continue;
          if (bestPiece < 0 || pr.d < bestD) {
            bestPiece = p;
            bestT = pr.t;
            bestD = pr.d;
          }
        }
      }
    }
    if (bestPiece >= 0) (pieceSplits[bestPiece] ??= []).add((t: bestT, n: n));
  }

  final edgeA = <int>[];
  final edgeB = <int>[];
  final edgeLength = <double>[];
  final edgePenalty = <double>[];
  final edgeFactor = <double>[];
  final edgeForward = <double>[];
  final edgeBackward = <double>[];
  final edgeOneway = <int>[];
  final linked = <int>{};
  void addEdge(int a, int b, double penalty, double factor, int oneway) {
    final key = _pairKey(a, b);
    if (a == b || linked.contains(key)) return;
    linked.add(key);
    edgeA.add(a);
    edgeB.add(b);
    edgeLength.add(distance(lngs[a], lats[a], lngs[b], lats[b]));
    edgePenalty.add(penalty);
    edgeFactor.add(factor);
    edgeForward.add(oneway < 0 ? wrongWayFactor : 1.0);
    edgeBackward.add(oneway > 0 ? wrongWayFactor : 1.0);
    edgeOneway.add(oneway);
  }

  for (var p = 0; p < pieceA.length; p++) {
    final splits = pieceSplits[p];
    if (splits == null) {
      addEdge(pieceA[p], pieceB[p], piecePenalty[p], pieceFactor[p], pieceOneway[p]);
      continue;
    }
    sortStable(splits, (s) => s.t);
    final order = [pieceA[p], for (final s in splits) s.n, pieceB[p]];
    for (var i = 1; i < order.length; i++) {
      addEdge(order[i - 1], order[i], piecePenalty[p], pieceFactor[p], pieceOneway[p]);
    }
  }

  final nodeCount = lngs.length;
  final edgeCount = edgeA.length;
  final arcStart = Int32List(nodeCount + 1);
  for (var e = 0; e < edgeCount; e++) {
    arcStart[edgeA[e] + 1] += 1;
    arcStart[edgeB[e] + 1] += 1;
  }
  for (var n = 0; n < nodeCount; n++) {
    arcStart[n + 1] += arcStart[n];
  }
  final fill = arcStart.sublist(0, nodeCount);
  final arcNode = Int32List(edgeCount * 2);
  final arcDistance = Float64List(edgeCount * 2);
  final arcWeight = Float64List(edgeCount * 2);
  final dirX = Float64List(edgeCount);
  final dirY = Float64List(edgeCount);
  final hasDir = Uint8List(edgeCount);
  final edgeCells = <int, List<int>>{};
  for (var e = 0; e < edgeCount; e++) {
    final a = edgeA[e];
    final b = edgeB[e];
    final d = edgeLength[e];
    var i = fill[a]++;
    arcNode[i] = b;
    arcDistance[i] = d * edgeForward[e];
    arcWeight[i] = d * edgeFactor[e] * edgeForward[e];
    i = fill[b]++;
    arcNode[i] = a;
    arcDistance[i] = d * edgeBackward[e];
    arcWeight[i] = d * edgeFactor[e] * edgeBackward[e];
    final cos = math.cos(((lats[a] + lats[b]) / 2) * rad);
    final dx = (lngs[b] - lngs[a]) * cos;
    final dy = lats[b] - lats[a];
    final len = math.sqrt(dx * dx + dy * dy);
    if (len > 0) {
      dirX[e] = dx / len;
      dirY[e] = dy / len;
      hasDir[e] = 1;
    }
    _forCells(lngs[a], lats[a], lngs[b], lats[b], (key) => (edgeCells[key] ??= []).add(e));
  }

  return Network._(
    nodeCount: nodeCount,
    nodeLng: Float64List.fromList(lngs),
    nodeLat: Float64List.fromList(lats),
    arcStart: arcStart,
    arcNode: arcNode,
    arcDistance: arcDistance,
    arcWeight: arcWeight,
    edgeCount: edgeCount,
    edgeA: Int32List.fromList(edgeA),
    edgeB: Int32List.fromList(edgeB),
    edgeLength: Float64List.fromList(edgeLength),
    edgePenalty: Float64List.fromList(edgePenalty),
    edgeFactor: Float64List.fromList(edgeFactor),
    edgeForward: Float64List.fromList(edgeForward),
    edgeBackward: Float64List.fromList(edgeBackward),
    edgeOneway: Int8List.fromList(edgeOneway),
    edgeDirX: dirX,
    edgeDirY: dirY,
    edgeHasDir: hasDir,
    cells: {for (final MapEntry(:key, :value) in edgeCells.entries) key: Int32List.fromList(value)},
  );
}
