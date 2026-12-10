// Port of route-map-matching@1.0.1 `src/geo.ts` (MIT, Raya Prasetya).
import 'dart:math' as math;

import 'constants.dart';

/// A point given as longitude and latitude in degrees (WGS 84).
class LngLat {
  /// Creates a point at [lng], [lat] (degrees).
  const LngLat(this.lng, this.lat);

  /// Longitude in degrees.
  final double lng;

  /// Latitude in degrees.
  final double lat;

  @override
  bool operator ==(Object other) => other is LngLat && other.lng == lng && other.lat == lat;

  @override
  int get hashCode => Object.hash(lng, lat);

  @override
  String toString() => 'LngLat($lng, $lat)';
}

/// A coordinate pair `(lng, lat)` in degrees, like a GeoJSON position `[lng, lat]`.
typedef Position = (double, double);

/// Distance in metres between (`aLng`, `aLat`) and (`bLng`, `bLat`) on an equirectangular projection around their
/// mean latitude: fast and accurate to well under a metre at road-matching distances.
double distance(double aLng, double aLat, double bLng, double bLat) {
  final cos = math.cos(((aLat + bLat) / 2) * rad);
  final dx = (bLng - aLng) * cos * metersPerDegree;
  final dy = (bLat - aLat) * metersPerDegree;
  return math.sqrt(dx * dx + dy * dy);
}

double distanceOf(LngLat a, LngLat b) => distance(a.lng, a.lat, b.lng, b.lat);

/// Result of [project]; one shared instance, read it before the next call (like the JavaScript original).
final class Projection {
  double t = 0;
  double lng = 0;
  double lat = 0;
  double d = 0;
}

final _projection = Projection();

/// Projects (`pLng`, `pLat`) onto segment a–b; [cosP] = cosine of the point's latitude.
Projection project(double pLng, double pLat, double cosP, double aLng, double aLat, double bLng, double bLat) {
  final ax = aLng * cosP;
  final dx = bLng * cosP - ax;
  final dy = bLat - aLat;
  final pj = dx * dx + dy * dy;
  final t = pj > 0 ? math.max(0.0, math.min(1.0, ((pLng * cosP - ax) * dx + (pLat - aLat) * dy) / pj)) : 0.0;
  final lng = aLng + (bLng - aLng) * t;
  final lat = aLat + (bLat - aLat) * t;
  return _projection
    ..t = t
    ..lng = lng
    ..lat = lat
    ..d = distance(pLng, pLat, lng, lat);
}

/// Whether the path a → b → c turns back by more than about 135 degrees.
bool reverses(LngLat a, LngLat b, LngLat c) {
  final cos = math.cos(b.lat * rad);
  final ux = (b.lng - a.lng) * cos;
  final uy = b.lat - a.lat;
  final vx = (c.lng - b.lng) * cos;
  final vy = c.lat - b.lat;
  final n = math.sqrt(ux * ux + uy * uy) * math.sqrt(vx * vx + vy * vy);
  return n > 0 && (ux * vx + uy * vy) / n < -0.7;
}

double lineLength(List<LngLat> line) {
  var total = 0.0;
  for (var i = 1; i < line.length; i++) {
    total += distance(line[i - 1].lng, line[i - 1].lat, line[i].lng, line[i].lat);
  }
  return total;
}
