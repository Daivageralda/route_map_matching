import 'package:route_map_matching/traffic_side.dart';
import 'package:test/test.dart';

import 'fixture.dart';

void main() {
  test('isLeftHandTraffic matches the JavaScript package at 3000 points', () {
    final samples = (fixture['trafficSide']! as List<Object?>).cast<List<Object?>>();
    expect(samples.where((s) => s[2] == true), isNotEmpty);
    expect(samples.where((s) => s[2] == false), isNotEmpty);
    for (final [lng, lat, left] in samples) {
      expect(isLeftHandTraffic((lng! as num).toDouble(), (lat! as num).toDouble()), left, reason: '$lng, $lat');
    }
  });

  test('known places', () {
    expect(leftHandTrafficFlags([(106.8456, -6.2088), (120.9842, 14.5995), (-0.1276, 51.5072), (2.3522, 48.8566)]), [
      true, // Jakarta
      false, // Manila
      true, // London
      false, // Paris
    ]);
  });

  test('leftHandTrafficPolygons', () {
    final summary = fixture['polygons']! as Map<String, Object?>;
    final polygons = leftHandTrafficPolygons();
    expect(polygons.length, summary['count']);
    expect(polygons.fold<int>(0, (n, p) => n + p.length), summary['rings']);
    expectPosition(polygons.first.first.first, summary['first'], 'first point');
  });
}
