// Port of route-map-matching@1.0.1 `src/traffic-side.ts` (MIT, Raya Prasetya).
import 'dart:typed_data';

import 'geo.dart';
import 'traffic_side_data.dart';

typedef _Region = ({double minLng, double minLat, double maxLng, double maxLat, List<Float64List> rings});

List<_Region>? _regions;

List<_Region> _decode() => [
  for (final polygon in leftHandTrafficData.split(',')) _decodePolygon(polygon),
];

_Region _decodePolygon(String polygon) {
  var minLng = double.infinity;
  var minLat = double.infinity;
  var maxLng = double.negativeInfinity;
  var maxLat = double.negativeInfinity;
  final rings = <Float64List>[];
  for (final s in polygon.split(' ')) {
    final out = <double>[];
    var i = 0;
    var x = 0;
    var y = 0;
    int next() {
      var shift = 0;
      var value = 0;
      int b;
      do {
        b = s.codeUnitAt(i++) - 63;
        value |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      return value & 1 != 0 ? ~(value >> 1) : value >> 1;
    }

    while (i < s.length) {
      x += next();
      y += next();
      final lng = x / 1000;
      final lat = y / 1000;
      out
        ..add(lng)
        ..add(lat);
      if (lng < minLng) minLng = lng;
      if (lat < minLat) minLat = lat;
      if (lng > maxLng) maxLng = lng;
      if (lat > maxLat) maxLat = lat;
    }
    rings.add(Float64List.fromList(out));
  }
  return (minLng: minLng, minLat: minLat, maxLng: maxLng, maxLat: maxLat, rings: rings);
}

/// Whether traffic keeps left at [lng], [lat] (75 countries and territories, coastal waters included).
///
/// The matcher uses it by default to lean towards the left carriageway of divided roads. A lookup takes a few
/// microseconds; the regions are decoded on first use.
bool isLeftHandTraffic(double lng, double lat) {
  for (final r in _regions ??= _decode()) {
    if (lng < r.minLng || lng > r.maxLng || lat < r.minLat || lat > r.maxLat) continue;
    var inside = false;
    for (final t in r.rings) {
      for (var i = 0, j = t.length - 2; i < t.length; j = i, i += 2) {
        if ((t[i + 1] > lat) != (t[j + 1] > lat) &&
            lng < ((t[j] - t[i]) * (lat - t[i + 1])) / (t[j + 1] - t[i + 1]) + t[i]) {
          inside = !inside;
        }
      }
    }
    if (inside) return true;
  }
  return false;
}

/// [isLeftHandTraffic] for every `(lng, lat)` in [coordinates].
List<bool> leftHandTrafficFlags(List<Position> coordinates) => [
  for (final (lng, lat) in coordinates) isLeftHandTraffic(lng, lat),
];

/// The left-hand-traffic regions as GeoJSON-style polygon coordinates: polygons → rings → `(lng, lat)` points.
List<List<List<Position>>> leftHandTrafficPolygons() => [
  for (final r in _regions ??= _decode())
    [
      for (final ring in r.rings) [for (var i = 0; i < ring.length; i += 2) (ring[i], ring[i + 1])],
    ],
];
