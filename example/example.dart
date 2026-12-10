import 'package:route_map_matching/route_map_matching.dart';

void main() {
  // A small street grid; in practice the roads come from vector tiles (package:route_map_matching/tiles.dart) or
  // from your own road data.
  final network = buildNetwork([
    const Road([(106.8200, -6.2000), (106.8250, -6.2000), (106.8300, -6.2000)]),
    const Road([(106.8250, -6.2050), (106.8250, -6.2000), (106.8250, -6.1950)]),
    const Road([(106.8300, -6.2000), (106.8300, -6.1950)], oneway: 1),
  ]);

  // A noisy GPS trace: east along the first road, then north on the cross street.
  final trace = [
    (106.8202, -6.20004),
    (106.8221, -6.19993),
    (106.8240, -6.20008),
    (106.82508, -6.19985),
    (106.82495, -6.19900),
    (106.82504, -6.19800),
    (106.82497, -6.19700),
  ];

  final matched = matchPoints([for (final (lng, lat) in trace) LngLat(lng, lat)], network);
  for (final p in matched) {
    final state = p.skipped ? 'skipped' : (p.matched ? 'on a road' : 'unmatched');
    print('#${p.index} $state ${p.position} (+${p.path.length} road points before it)');
  }

  // The same, flattened into one line to draw.
  print(matchCoordinates(trace, network));

  // The nearest road point within 50 m.
  print(snapToRoad(network, (106.8251, -6.1990)));
}
