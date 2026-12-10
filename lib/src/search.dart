// Port of route-map-matching@1.0.1 `src/search.ts` (MIT, Raya Prasetya): bounded Dijkstra with reusable buffers.
import 'dart:typed_data';

import 'candidates.dart';
import 'geo.dart';
import 'network.dart';

/// Result of [Search.routeTo]; one shared instance.
final class Route {
  double length = double.infinity;

  /// Node the route enters the target edge from; -1 = along the start edge only.
  int node = -1;
}

final class Search {
  Search(Network net)
    : _net = net,
      _cost = Float64List(net.nodeCount),
      _parent = Int32List(net.nodeCount),
      _parentArc = Int32List(net.nodeCount),
      _reached = Uint32List(net.nodeCount),
      _settled = Uint32List(net.nodeCount),
      _wanted = Uint32List(net.nodeCount);

  final Network _net;
  final Float64List _cost;
  final Int32List _parent;
  final Int32List _parentArc;
  final Uint32List _reached;
  final Uint32List _settled;
  final Uint32List _wanted;
  var _epoch = 0;
  var _heapCost = Float64List(256);
  var _heapNode = Int32List(256);
  var _heapSize = 0;
  Candidate? _source;
  var _weighted = false;
  var _popCost = 0.0;
  final route = Route();

  void _push(double c, int node) {
    if (_heapSize == _heapCost.length) {
      _heapCost = Float64List(_heapSize * 2)..setRange(0, _heapSize, _heapCost);
      _heapNode = Int32List(_heapSize * 2)..setRange(0, _heapSize, _heapNode);
    }
    final hc = _heapCost;
    final hn = _heapNode;
    var i = _heapSize++;
    while (i > 0) {
      final up = (i - 1) >> 1;
      final pc = hc[up];
      if (pc <= c) break;
      hc[i] = pc;
      hn[i] = hn[up];
      i = up;
    }
    hc[i] = c;
    hn[i] = node;
  }

  int _pop() {
    final hc = _heapCost;
    final hn = _heapNode;
    final top = hn[0];
    _popCost = hc[0];
    final last = --_heapSize;
    if (last > 0) {
      final mc = hc[last];
      final mn = hn[last];
      var i = 0;
      for (;;) {
        final l = i * 2 + 1;
        var m = i;
        var vm = mc;
        if (l < last && hc[l] < vm) {
          m = l;
          vm = hc[l];
        }
        final r = l + 1;
        if (r < last && hc[r] < vm) {
          m = r;
          vm = hc[r];
        }
        if (m == i) break;
        hc[i] = vm;
        hn[i] = hn[m];
        i = m;
      }
      hc[i] = mc;
      hn[i] = mn;
    }
    return top;
  }

  void _seed(int node, double c) {
    if (_reached[node] == _epoch && c >= _cost[node]) return;
    _reached[node] = _epoch;
    _cost[node] = c;
    _parent[node] = -1;
    _parentArc[node] = -1;
    _push(c, node);
  }

  /// Dijkstra from candidate [from] up to cost [limit] ([weighted] = arc weights instead of distances); stops once
  /// both nodes of every edge in [targets] are settled (null = explore everything within [limit]).
  void run(Candidate from, double limit, bool weighted, List<Candidate>? targets) {
    final net = _net;
    if (++_epoch == 0xffffffff) {
      _reached.fillRange(0, _reached.length, 0);
      _settled.fillRange(0, _settled.length, 0);
      _wanted.fillRange(0, _wanted.length, 0);
      _epoch = 1;
    }
    final epoch = _epoch;
    _source = from;
    _weighted = weighted;
    _heapSize = 0;
    var remaining = -1;
    if (targets != null) {
      remaining = 0;
      for (final t in targets) {
        for (final node in [net.edgeA[t.edge], net.edgeB[t.edge]]) {
          if (_wanted[node] != epoch) {
            _wanted[node] = epoch;
            remaining += 1;
          }
        }
      }
    }
    final e = from.edge;
    final f = weighted ? net.edgeFactor[e] : 1.0;
    final length = net.edgeLength[e];
    _seed(net.edgeA[e], from.t * length * f * net.edgeBackward[e]);
    _seed(net.edgeB[e], (1 - from.t) * length * f * net.edgeForward[e]);
    final cost = _cost;
    final reached = _reached;
    final settled = _settled;
    final arcStart = net.arcStart;
    final arcNode = net.arcNode;
    final arcCost = weighted ? net.arcWeight : net.arcDistance;
    while (_heapSize > 0) {
      final n = _pop();
      final c = _popCost;
      if (settled[n] == epoch) continue;
      settled[n] = epoch;
      if (remaining >= 0) {
        if (_wanted[n] == epoch) {
          _wanted[n] = 0;
          remaining -= 1;
        }
        if (remaining == 0) break;
      }
      for (var i = arcStart[n], end = arcStart[n + 1]; i < end; i++) {
        final k = arcNode[i];
        final cb = c + arcCost[i];
        if (cb <= limit && (reached[k] != epoch || cb < cost[k])) {
          reached[k] = epoch;
          cost[k] = cb;
          _parent[k] = n;
          _parentArc[k] = i;
          _push(cb, k);
        }
      }
    }
  }

  double costTo(int node) => _reached[node] == _epoch ? _cost[node] : double.infinity;

  /// Cheapest route from the last [run] source to candidate [to].
  Route routeTo(Candidate to) {
    final net = _net;
    final from = _source!;
    final e = to.edge;
    final f = _weighted ? net.edgeFactor[e] : 1.0;
    final forward = f * net.edgeForward[e];
    final backward = f * net.edgeBackward[e];
    final length = net.edgeLength[e];
    var best = double.infinity;
    var node = -1;
    if (from.edge == e) best = (to.t - from.t).abs() * length * (to.t >= from.t ? forward : backward);
    final a = net.edgeA[e];
    final ca = costTo(a) + to.t * length * forward;
    if (ca < best) {
      best = ca;
      node = a;
    }
    final b = net.edgeB[e];
    final cb = costTo(b) + (1 - to.t) * length * backward;
    if (cb < best) {
      best = cb;
      node = b;
    }
    route
      ..length = best
      ..node = node;
    return route;
  }

  /// Whether the route to [to] through [node] drives against a one-way road somewhere.
  bool wrongWay(Candidate to, int node) {
    final net = _net;
    final from = _source!;
    if (node < 0) {
      return from.edge == to.edge &&
          (to.t >= from.t ? net.edgeForward[from.edge] : net.edgeBackward[from.edge]) > 1;
    }
    if ((node == net.edgeA[to.edge] ? net.edgeForward[to.edge] : net.edgeBackward[to.edge]) > 1) return true;
    var s = node;
    for (var p = _parent[s]; p >= 0; s = p, p = _parent[s]) {
      final straight = distance(net.nodeLng[p], net.nodeLat[p], net.nodeLng[s], net.nodeLat[s]);
      if (net.arcDistance[_parentArc[s]] > straight * 1.5) return true;
    }
    return (s == net.edgeA[from.edge] ? net.edgeBackward[from.edge] : net.edgeForward[from.edge]) > 1;
  }

  /// Node positions from the source to [node].
  List<LngLat> path(int node) {
    final net = _net;
    final out = <LngLat>[];
    for (var s = node; s >= 0; s = _parent[s]) {
      out.add(LngLat(net.nodeLng[s], net.nodeLat[s]));
    }
    return out.reversed.toList();
  }

  /// Node indices from the source to [node].
  Int32List pathNodes(int node) {
    var count = 0;
    for (var s = node; s >= 0; s = _parent[s]) {
      count += 1;
    }
    final out = Int32List(count);
    for (var s = node, i = count - 1; s >= 0; s = _parent[s], i -= 1) {
      out[i] = s;
    }
    return out;
  }
}
