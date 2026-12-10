// Port of route-map-matching@1.0.1 `src/candidates.ts` (MIT, Raya Prasetya).
import 'dart:typed_data';

import 'constants.dart';
import 'geo.dart';
import 'network.dart';

/// A position on edge [edge] at fraction [t] from its first node, with its emission [score] (metres, lower = better).
final class Candidate extends LngLat {
  Candidate(this.edge, this.t, super.lng, super.lat, this.score);

  final int edge;
  final double t;
  final double score;
}

/// Unit direction of travel (east, north); reused between points.
final class Heading {
  double x = 0;
  double y = 0;
}

final class CandidateFinder {
  CandidateFinder(Network net) : _net = net, _seen = Uint32List(net.edgeCount);

  final Network _net;
  final Uint32List _seen;
  var _epoch = 0;

  /// Up to [maxCandidates] positions on edges within [radius] m of ([lng], [lat]), best score first.
  List<Candidate> find(
    double lng,
    double lat,
    double cos,
    Heading? heading,
    double radius, {
    bool leftHand = false,
    bool confident = false,
  }) {
    final net = _net;
    if (++_epoch == 0xffffffff) {
      _seen.fillRange(0, _seen.length, 0);
      _epoch = 1;
    }
    final epoch = _epoch;
    final reach = (radius / (cell * metersPerDegree)).ceil();
    final gx = (lng / cell).floor();
    final gy = (lat / cell).floor();
    final list = <Candidate>[];
    for (var x = gx - reach; x <= gx + reach; x++) {
      for (var y = gy - reach; y <= gy + reach; y++) {
        final edges = net.cells[cellKey(x, y)];
        if (edges == null) continue;
        for (final e in edges) {
          if (_seen[e] == epoch) continue;
          _seen[e] = epoch;
          final a = net.edgeA[e];
          final b = net.edgeB[e];
          final pr = project(lng, lat, cos, net.nodeLng[a], net.nodeLat[a], net.nodeLng[b], net.nodeLat[b]);
          if (pr.d > radius) continue;
          final aligned = heading != null && net.edgeHasDir[e] == 1;
          final along = aligned ? heading.x * net.edgeDirX[e] + heading.y * net.edgeDirY[e] : 0.0;
          final parallel = aligned ? along.abs() : 1.0;
          if (parallel < parallelMin && pr.d > nearM) continue;
          var score = pr.d + headingPenaltyM * (1 - parallel) + net.edgePenalty[e];
          if (confident && heading != null && parallel >= parallelMin) {
            if (net.edgeOneway[e] * along < 0) score += wrongWayPenaltyM;
            if (leftHand) {
              score -= leftBias *
                  (heading.x * (pr.lat - lat) * metersPerDegree - heading.y * (pr.lng - lng) * cos * metersPerDegree);
            }
          }
          list.add(Candidate(e, pr.t, pr.lng, pr.lat, score));
        }
      }
    }
    sortStable(list, (c) => c.score);
    if (list.length > maxCandidates) list.length = maxCandidates;
    return list;
  }
}
