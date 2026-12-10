// Port of route-map-matching@1.0.1 `src/match.ts` (MIT, Raya Prasetya): HMM candidates, Viterbi decoding, gap
// routing, straightening of bad stretches and removal of hooks and false U-turns.
import 'dart:math' as math;
import 'dart:typed_data';

import 'candidates.dart';
import 'constants.dart';
import 'geo.dart';
import 'network.dart';
import 'search.dart';
import 'traffic_side.dart';

/// One input point after [matchPoints].
final class MatchedPoint {
  /// Creates a matched point.
  const MatchedPoint({
    required this.index,
    required this.position,
    required this.path,
    required this.skipped,
    required this.matched,
  });

  /// Position of the point in the input.
  final int index;

  /// The snapped location, or the original fix when it could not be matched.
  final LngLat position;

  /// Road points to insert before [position], following the street from the previous drawn point.
  final List<LngLat> path;

  /// The point was dropped as a spike, a detour or a duplicate. Leave it out when drawing.
  final bool skipped;

  /// The point sits on a road.
  final bool matched;
}

final class _State {
  _State(this.m, this.cost, this.from, this.prev, this.node, this.route);

  final Candidate m;
  final double cost;
  final int from;
  final int prev;
  final int node;
  final Int32List? route;
}

final class _Draft {
  _Draft(this.index, this.position, this.path, {required this.skipped, required this.matched, this.m});

  final int index;
  final LngLat position;
  List<LngLat> path;
  bool skipped;
  final bool matched;
  final Candidate? m;
}

typedef _Tools = ({CandidateFinder finder, Search search});

final _tools = Expando<_Tools>();

_Tools _toolsFor(Network net) => _tools[net] ??= (finder: CandidateFinder(net), search: Search(net));

double _emission(Candidate m) {
  final r = m.score / sigmaM;
  return (r * r) / 2;
}

List<_State> _startChain(List<Candidate> cands) => [for (final m in cands) _State(m, _emission(m), -1, -1, -1, null)];

List<LngLat> _trimSpikes(LngLat start, List<LngLat> path, LngLat end) {
  final pts = [start, ...path, end];
  for (var i = 1; i < pts.length - 1;) {
    if (reverses(pts[i - 1], pts[i], pts[i + 1])) {
      pts.removeAt(i);
      i = math.max(1, i - 1);
    } else {
      i += 1;
    }
  }
  for (var i = 0; i < pts.length - 2; i++) {
    var walked = 0.0;
    final stop = math.min(pts.length, i + 1 + hookNodes);
    for (var j = i + 1; j < stop; j++) {
      walked += distanceOf(pts[j - 1], pts[j]);
      if (j > i + 1) {
        final gap = distanceOf(pts[i], pts[j]);
        if (gap < hookM && walked > gap * 3 + hookM) {
          pts.removeRange(i + 1, j);
          break;
        }
      }
    }
  }
  return pts.sublist(1, pts.length - 1);
}

double _lengthThrough(LngLat start, List<LngLat> path, LngLat end) {
  var total = 0.0;
  var prev = start;
  for (final q in path) {
    total += distance(prev.lng, prev.lat, q.lng, q.lat);
    prev = q;
  }
  return total + distance(prev.lng, prev.lat, end.lng, end.lat);
}

/// Matches the GPS fixes [input] onto [network]; returns one [MatchedPoint] per input point, in order.
///
/// - [radius]: search radius in metres; widens to 100 m and 200 m when no road is closer.
/// - [include]: whether point `index` takes part (default: every point). Leave parked or stationary fixes out;
///   an excluded point keeps its position and breaks the chain.
/// - [leftHandTraffic]: whether traffic keeps left at point `index`. Default: looked up per point with
///   `isLeftHandTraffic` from `package:route_map_matching/traffic_side.dart`.
///
/// Pure and synchronous: safe to run in another isolate.
List<MatchedPoint> matchPoints(
  List<LngLat> input,
  Network network, {
  double radius = radiusM,
  bool Function(int index)? include,
  bool Function(int index)? leftHandTraffic,
}) {
  final n = input.length;
  if (n == 0) return [];
  final included = include ?? (i) => true;
  final tools = _toolsFor(network);
  final finder = tools.finder;
  final search = tools.search;
  final pts = input;
  final bool Function(int) leftHand;
  if (leftHandTraffic != null) {
    leftHand = leftHandTraffic;
  } else {
    final flags = [for (final p in pts) isLeftHandTraffic(p.lng, p.lat)];
    leftHand = (i) => flags[i];
  }
  final cos = Float64List(n);
  final step = Float64List(n);
  for (var i = 0; i < n; i++) {
    cos[i] = math.cos(pts[i].lat * rad);
    if (i > 0) step[i] = distanceOf(pts[i - 1], pts[i]);
  }
  final heading = Heading();

  final layers = <List<_State>>[];
  var last = -1;
  for (var i = 0; i < n; i++) {
    final p = pts[i];
    if (!included(i)) {
      layers.add(const []);
      last = -1;
      continue;
    }
    final from = i > 0 ? pts[i - 1] : p;
    final to = i > 0 ? p : (n > 1 ? pts[1] : null);
    final length = to != null ? distanceOf(from, to) : 0.0;
    Heading? dir;
    if (to != null && length >= headingMinM) {
      final c = math.cos(((from.lat + to.lat) / 2) * rad);
      final dx = (to.lng - from.lng) * c;
      final dy = to.lat - from.lat;
      final len = math.sqrt(dx * dx + dy * dy);
      if (len > 0) {
        heading
          ..x = dx / len
          ..y = dy / len;
        dir = heading;
      }
    }
    final left = leftHand(i);
    final confident = length >= headingConfidentM;
    var cands = finder.find(p.lng, p.lat, cos[i], dir, radius, leftHand: left, confident: confident);
    for (final r in wideRadiiM) {
      if (cands.isNotEmpty || r <= radius) break;
      cands = finder.find(p.lng, p.lat, cos[i], dir, r, leftHand: left, confident: confident);
    }
    if (cands.isEmpty) {
      layers.add(const []);
      if (last >= 0 && i - last > maxSkipped) last = -1;
      continue;
    }
    if (last < 0) {
      layers.add(_startChain(cands));
      last = i;
      continue;
    }
    var straight = 0.0;
    for (var j = last + 1; j <= i; j++) {
      straight += step[j];
    }
    if (straight > breakM) {
      layers.add(_startChain(cands));
      last = i;
      continue;
    }
    final before = layers[last];
    final limit = math.max(straight * detourFactor, straight + detourExtraM);
    final best = List<_State?>.filled(cands.length, null);
    for (var j = 0; j < before.length; j++) {
      final s = before[j];
      search.run(s.m, limit, false, cands);
      for (var c = 0; c < cands.length; c++) {
        final m = cands[c];
        final r = search.routeTo(m);
        if (r.length > limit) continue;
        final cost = s.cost + (r.length - straight).abs() / betaM + _emission(m);
        final cur = best[c];
        if (cur == null || cost < cur.cost) {
          final node = r.node;
          best[c] = _State(m, cost, last, j, node, node >= 0 ? search.pathNodes(node) : null);
        }
      }
    }
    final row = [for (final s in best) if (s != null) s];
    layers.add(row.isNotEmpty ? row : _startChain(cands));
    last = i;
  }

  final chosen = List<_State?>.filled(n, null);
  final skipped = Uint8List(n);
  for (var i = n - 1; i >= 0;) {
    final layer = layers[i];
    if (layer.isEmpty) {
      i -= 1;
      continue;
    }
    var idx = 0;
    for (var j = 1; j < layer.length; j++) {
      if (layer[j].cost < layer[idx].cost) idx = j;
    }
    for (;;) {
      final s = layers[i][idx];
      chosen[i] = s;
      if (s.from < 0) break;
      for (var j = s.from + 1; j < i; j++) {
        skipped[j] = 1;
      }
      idx = s.prev;
      i = s.from;
    }
    i -= 1;
  }

  final chain = Int32List(n)..fillRange(0, n, -1);
  final chainSize = <int>[];
  for (var i = 0; i < n; i++) {
    final s = chosen[i];
    if (s == null) continue;
    if (s.from >= 0) {
      chain[i] = chain[s.from];
      for (var j = s.from + 1; j < i; j++) {
        chain[j] = chain[i];
      }
    } else {
      chain[i] = chainSize.length;
      chainSize.add(0);
    }
    chainSize[chain[i]] += 1;
  }
  for (var i = 0; i < n; i++) {
    if (chain[i] < 0 || chainSize[chain[i]] >= minChain) continue;
    chosen[i] = null;
    skipped[i] = 0;
  }

  List<LngLat> nodePoints(Int32List nodes) => [
    for (final k in nodes) LngLat(network.nodeLng[k], network.nodeLat[k]),
  ];
  final inserted = <List<LngLat>>[
    for (var i = 0; i < n; i++)
      if (chosen[i] case final s? when s.from >= 0 && s.node >= 0)
        _trimSpikes(chosen[s.from]!.m, nodePoints(s.route!), s.m)
      else
        <LngLat>[],
  ];

  double rawLength(int p, int q) {
    var total = 0.0;
    for (var j = p + 1; j <= q; j++) {
      total += step[j];
    }
    return total;
  }

  void fillGap(int p, int q) {
    final raw = rawLength(p, q);
    final start = chosen[p]!.m;
    final end = chosen[q]!.m;
    final snapped = distanceOf(start, end);
    if ((q == p + 1 && raw < gapMinM && snapped < gapMinM) || raw > gapMaxM) return;
    final limit = math.max(raw * gapFactor + gapExtraM, snapped * gapSnappedFactor + gapSnappedExtraM);
    search.run(start, limit * weightFactorMax, true, [end]);
    final r = search.routeTo(end);
    if (!r.length.isFinite) return;
    final path = r.node >= 0 ? search.path(r.node) : <LngLat>[];
    if (_lengthThrough(start, path, end) > limit) return;
    for (var j = p + 1; j < q; j++) {
      skipped[j] = 1;
    }
    inserted[q] = _trimSpikes(start, path, end);
  }

  final connected = Uint8List(n);
  for (var i = 0; i < n; i++) {
    connected[i] = chosen[i] != null && chosen[i]!.from >= 0 ? 1 : 0;
  }
  void connect() {
    var prev = -1;
    for (var q = 0; q < n; q++) {
      if (!included(q)) {
        prev = -1;
        continue;
      }
      if (chosen[q] == null || skipped[q] != 0) continue;
      if (prev >= 0 && connected[q] == 0) {
        fillGap(prev, q);
        connected[q] = 1;
      }
      prev = q;
    }
  }

  connect();
  for (var i = 0; i < n; i++) {
    if (!included(i) || chosen[i] != null || skipped[i] != 0) continue;
    final p = pts[i];
    for (final r in [radius, ...wideRadiiM]) {
      final found = finder.find(p.lng, p.lat, cos[i], null, r);
      if (found.isEmpty) continue;
      chosen[i] = _State(found.first, 0, -1, -1, -1, null);
      break;
    }
  }
  connect();

  var nearSegment = 1;
  bool nearLine(int k, List<LngLat> line, double tolerance) {
    final p = pts[k];
    final count = line.length;
    final start = nearSegment < count ? nearSegment : 1;
    for (var scan = 0, j = start; scan < count - 1; scan += 1, j = j + 1 < count ? j + 1 : 1) {
      if (project(p.lng, p.lat, cos[k], line[j - 1].lng, line[j - 1].lat, line[j].lng, line[j].lat).d <= tolerance) {
        nearSegment = j;
        return true;
      }
    }
    return false;
  }

  final snapDistance = Float64List(n);
  for (var k = 0; k < n; k++) {
    final s = chosen[k];
    if (s != null) snapDistance[k] = distanceOf(pts[k], s.m);
  }
  double error(int k) => chosen[k] != null && skipped[k] == 0 ? snapDistance[k] : unmatchedErrorM;
  final badState = Uint8List(n);
  bool bad(int k) {
    final cached = badState[k];
    if (cached != 0) return cached == 2;
    final s = chosen[k];
    final bool result;
    if (s == null || skipped[k] != 0) {
      result = true;
    } else if (snapDistance[k] > badM) {
      result = true;
    } else if (s.from < 0 || chosen[s.from] == null) {
      result = false;
    } else {
      result = _lengthThrough(chosen[s.from]!.m, inserted[k], s.m) > distanceOf(pts[s.from], pts[k]) * 1.5 + badM;
    }
    badState[k] = result ? 2 : 1;
    return result;
  }

  int next(int i) {
    for (var k = i + 1; k < n; k++) {
      if (included(k) && chosen[k] != null && skipped[k] == 0) return k;
    }
    return -1;
  }

  for (var i = next(-1); i >= 0;) {
    var hasBad = false;
    var ahead = 0.0;
    for (var k = i + 1; k < n && included(k); k++) {
      ahead += step[k];
      if (ahead > lookaheadM) break;
      if (bad(k)) {
        hasBad = true;
        break;
      }
    }
    if (!hasBad) {
      i = next(i);
      continue;
    }
    var windowLength = 0.0;
    final targets = <Candidate>[];
    for (var k = i + 1; k < n && included(k); k++) {
      windowLength += step[k];
      if (windowLength > straightenMaxM) break;
      if (chosen[k] case final s? when skipped[k] == 0) targets.add(s.m);
    }
    final origin = chosen[i]!.m;
    search.run(origin, math.min(straightenWeightMax, math.min(windowLength, straightenMaxM) * 2 + 300), true, targets);
    var bestJ = -1;
    var bestPath = <LngLat>[];
    var raw = 0.0;
    var currentLength = 0.0;
    LngLat currentLast = origin;
    var errorTotal = 0.0;
    for (var j = i + 1; j < n; j++) {
      if (!included(j)) break;
      raw += step[j];
      if (raw > straightenMaxM) break;
      if (j > i + 1) errorTotal += error(j - 1);
      if (skipped[j] == 0) {
        final sj = chosen[j];
        if (sj != null) {
          for (final q in inserted[j]) {
            currentLength += distance(currentLast.lng, currentLast.lat, q.lng, q.lat);
            currentLast = q;
          }
          currentLength += distance(currentLast.lng, currentLast.lat, sj.m.lng, sj.m.lat);
          currentLast = sj.m;
        } else {
          currentLength += distance(currentLast.lng, currentLast.lat, pts[j].lng, pts[j].lat);
          currentLast = pts[j];
        }
      }
      final target = chosen[j];
      if (target == null || skipped[j] != 0 || j == i + 1) continue;
      final r = search.routeTo(target.m);
      final node = r.node;
      if (!r.length.isFinite || search.wrongWay(target.m, node)) continue;
      final path = node >= 0 ? search.path(node) : <LngLat>[];
      if (currentLength < _lengthThrough(origin, path, target.m) * straightenSaving + straightenSavingM) continue;
      final tolerance =
          math.min(toleranceMaxM, math.max(toleranceMinM, (errorTotal / (j - i - 1)) * toleranceFactor));
      final line = [origin, ...path, target.m];
      nearSegment = 1;
      var fits = true;
      for (var k = i + 1; k < j && fits; k++) {
        if (!nearLine(k, line, tolerance)) fits = false;
      }
      if (fits) {
        bestJ = j;
        bestPath = path;
      }
    }
    if (bestJ < 0) {
      i = next(i);
      continue;
    }
    for (var k = i + 1; k < bestJ; k++) {
      skipped[k] = 1;
    }
    inserted[bestJ] = _trimSpikes(origin, bestPath, chosen[bestJ]!.m);
    for (var k = i + 1; k <= bestJ; k++) {
      badState[k] = 0;
    }
    i = bestJ;
  }

  final out = [
    for (var i = 0; i < n; i++)
      if (skipped[i] != 0)
        _Draft(i, pts[i], <LngLat>[], skipped: true, matched: false)
      else if (chosen[i] case final s?)
        _Draft(i, LngLat(s.m.lng, s.m.lat), inserted[i], skipped: false, matched: true, m: s.m)
      else
        _Draft(i, pts[i], <LngLat>[], skipped: false, matched: false),
  ];

  List<LngLat>? routeBetween(_Draft a, _Draft c, List<LngLat> current) {
    final am = a.m;
    final cm = c.m;
    if (am == null || cm == null) return null;
    final straight = distanceOf(a.position, c.position);
    search.run(am, (straight * gapFactor + gapExtraM) * weightFactorMax, true, [cm]);
    final r = search.routeTo(cm);
    final node = r.node;
    if (!r.length.isFinite || search.wrongWay(cm, node)) return null;
    final path = node >= 0 ? search.path(node) : <LngLat>[];
    return _lengthThrough(a.position, path, c.position) < lineLength(current) ? path : null;
  }

  // Drafts are updated in place: the JavaScript original replaces out[i] / out[ic] with copies, and only those two
  // entries ever change, so the result is the same.
  _Draft? a;
  for (var i = 0; i < n; i++) {
    final h = out[i];
    if (h.skipped) continue;
    var ic = i + 1;
    while (ic < n && out[ic].skipped) {
      ic += 1;
    }
    final c = ic < n ? out[ic] : null;
    if (a != null && c != null && h.matched && a.matched && c.matched) {
      final before = [a.position, ...h.path];
      final after = [...c.path, c.position];
      var hu = -1;
      var hv = -1;
      for (var u = before.length - 1; u >= 0 && hu < 0; u -= 1) {
        final ahead = [...before.sublist(u + 1), h.position];
        for (var v = 0; v < after.length && hu < 0; v += 1) {
          final d = distanceOf(before[u], after[v]);
          if (d < hookM && lineLength([before[u], ...ahead, ...after.sublist(0, v + 1)]) > d * 3 + hookM) {
            hu = u;
            hv = v;
          }
        }
      }
      if (hu >= 0) {
        h.skipped = true;
        c.path = _trimSpikes(
          a.position,
          [...before.sublist(1, hu + 1), ...after.sublist(hv, after.length - 1)],
          c.position,
        );
        continue;
      }
      final enter = h.path.isNotEmpty ? h.path.last : a.position;
      final exit = c.path.isNotEmpty ? c.path.first : c.position;
      final leg = math.min(distanceOf(enter, h.position), distanceOf(h.position, exit));
      if (leg < reversalM && reverses(enter, h.position, exit)) {
        if (leg < jitterM) {
          h.skipped = true;
          c.path = _trimSpikes(a.position, [...h.path, ...c.path], c.position);
          continue;
        }
        final path = routeBetween(a, c, [a.position, ...h.path, h.position, ...c.path, c.position]);
        if (path != null) {
          h.skipped = true;
          c.path = _trimSpikes(a.position, path, c.position);
          continue;
        }
      }
    }
    a = h;
  }

  return [
    for (final d in out)
      MatchedPoint(
        index: d.index,
        position: d.position,
        path: d.path,
        skipped: d.skipped,
        matched: d.matched && !d.skipped,
      ),
  ];
}

/// Flattens [matched] into the matched line: each kept point's [MatchedPoint.path] followed by its position.
List<Position> toCoordinates(List<MatchedPoint> matched) => [
  for (final m in matched)
    if (!m.skipped) ...[
      for (final q in m.path) (q.lng, q.lat),
      (m.position.lng, m.position.lat),
    ],
];

/// [matchPoints] for `(lng, lat)` pairs, flattened with [toCoordinates].
List<Position> matchCoordinates(
  List<Position> coordinates,
  Network network, {
  double radius = radiusM,
  bool Function(int index)? include,
  bool Function(int index)? leftHandTraffic,
}) {
  if (coordinates.isEmpty) return [];
  return toCoordinates(
    matchPoints(
      [for (final (lng, lat) in coordinates) LngLat(lng, lat)],
      network,
      radius: radius,
      include: include,
      leftHandTraffic: leftHandTraffic,
    ),
  );
}

/// The nearest point on a road of [network] within [radius] metres of [position], or null when there is none.
Position? snapToRoad(Network network, Position position, {double radius = radiusM}) {
  final (lng, lat) = position;
  final found = _toolsFor(network).finder.find(lng, lat, math.cos(lat * rad), null, radius);
  return found.isEmpty ? null : (found.first.lng, found.first.lat);
}
