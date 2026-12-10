# route_map_matching

Snap noisy GPS traces onto the roads they were driven on. Pure Dart, no dependencies, runs on every platform
(Flutter, server, web) and inside isolates.

This is a Dart port of the npm package [route-map-matching](https://www.npmjs.com/package/route-map-matching)
1.0.1 by Raya Prasetya. It uses the same algorithm, the same parameters and the same data, and gives the same results:
the tests compare it with the JavaScript package on recorded outputs (to 1e-9 degrees).

## What it does

- **Hidden Markov model with Viterbi decoding.** It takes up to 6 road candidates per GPS fix within 50 m, widening to
  100 m and 200 m when no road is closer. Distance to the road, heading and road class score each candidate, and
  route length against straight-line distance scores each transition.
- **One-way roads.** Driving against a one-way road costs three times the distance. Divided roads (two parallel
  one-way carriageways) resolve to the right side.
- **Traffic side.** In the 75 countries and territories that drive on the left, it leans towards the left
  carriageway.
- **Gaps.** Sparse fixes and short outages are routed along the road network instead of being drawn as straight
  lines.
- **Cleanup.** It drops spikes, detours, hooks and false U-turns, and straightens stretches where the fixes wander
  off the road.
- **Exclusions.** You can leave points out, such as parked or stationary fixes. They keep their position and break
  the chain.

## Usage

```dart
import 'package:route_map_matching/route_map_matching.dart';

final network = buildNetwork([
  const Road([(106.8200, -6.2000), (106.8250, -6.2000), (106.8300, -6.2000)]),
  const Road([(106.8250, -6.2050), (106.8250, -6.1950)], oneway: 1),
]);

// One result per input point: the snapped position, the road points to draw before it, and whether it was skipped.
final matched = matchPoints([LngLat(106.8202, -6.20004), LngLat(106.8240, -6.20008)], network);

// Or flattened into a line to draw.
final line = matchCoordinates([(106.8202, -6.20004), (106.8240, -6.20008)], network);

// The nearest road point within 50 m, or null.
final onRoad = snapToRoad(network, (106.8251, -6.1990));
```

The options are `radius` (metres), `include` (whether point `i` takes part) and `leftHandTraffic` (whether traffic
keeps left at point `i`; by default it is looked up per point).

### Roads from vector tiles

`package:route_map_matching/tiles.dart` reads roads from Mapbox vector tiles. It supports the OpenMapTiles
`transportation` layer and the Protomaps `roads` layer. The package has no HTTP client, so you pass the download
function yourself:

```dart
import 'package:http/http.dart' as http;
import 'package:route_map_matching/tiles.dart';

final tiles = TileSource(
  url: 'https://tiles.example.org/{z}/{x}/{y}.pbf',
  fetch: (url) async {
    final res = await http.get(Uri.parse(url));
    return res.statusCode == 200 ? res.bodyBytes : null;
  },
);

final result = await tiles.match(gpsPoints); // matched, coordinates, complete
```

`TileSource` works like this:

- It loads the zoom-14 tiles within 250 m of the trace, at most 64. With more than 64, `complete` is false.
- It downloads 6 tiles at a time with a 10 s timeout per tile.
- It caches 96 decoded tiles and 4 built networks.
- It throws `TileException` only when every tile fails.

For full control, call `tileCover`, `decodeTile` and `buildNetwork` yourself. A custom `RoadClassifier` per layer
lets you weigh roads your own way.

### Isolates

`matchPoints` is synchronous and pure. A `Network` holds only typed lists and a map, so you can hand both to another
isolate:

```dart
final matched = await Isolate.run(() => matchPoints(points, network));
```

### Traffic side

`package:route_map_matching/traffic_side.dart` exposes `isLeftHandTraffic(lng, lat)`, `leftHandTrafficFlags` and
`leftHandTrafficPolygons`. The regions are built from Natural Earth 1:10m countries (public domain).

## Credits and license

Dart port of [route-map-matching](https://www.npmjs.com/package/route-map-matching) by Raya Prasetya, MIT. This port
is MIT licensed as well; see [LICENSE](LICENSE). The left-hand-traffic regions are derived from
[Natural Earth](https://www.naturalearthdata.com/) (public domain).

`test/fixtures/parity.json` holds the outputs of the JavaScript package. Regenerate it with
`node tool/generate_fixtures.mjs <path to node_modules/route-map-matching> > test/fixtures/parity.json`.
