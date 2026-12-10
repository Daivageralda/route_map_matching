import 'dart:isolate';

import 'package:route_map_matching/route_map_matching.dart';
import 'package:route_map_matching/traffic_side.dart';
import 'package:test/test.dart';

import 'fixture.dart';

void main() {
  final network = buildNetwork(roadsOf(fixture['roads']));
  final traces = (fixture['traces']! as List<Object?>).cast<Map<String, Object?>>();
  Map<String, Object?> trace(String name) => traces.firstWhere((t) => t['name'] == name);
  List<LngLat> pointsOf(Map<String, Object?> t) => [for (final (lng, lat) in positions(t['points'])) LngLat(lng, lat)];
  bool Function(int) includeOf(Map<String, Object?> t) {
    final include = (t['include']! as List<Object?>).cast<bool>();
    return (i) => include[i];
  }

  group('matchPoints matches the JavaScript package', () {
    for (final t in traces) {
      test('${t['name']}', () {
        final points = pointsOf(t);
        expect(leftHandTrafficFlags([for (final p in points) (p.lng, p.lat)]), t['leftHandTraffic']);
        expectMatched(matchPoints(points, network, include: includeOf(t)), t['matched']);
      });
    }
    for (final v in (fixture['variants']! as List<Object?>).cast<Map<String, Object?>>()) {
      test('${v['trace']} with ${v.keys.where((k) => k != 'trace' && k != 'matched').join(', ')}', () {
        final t = trace(v['trace']! as String);
        final left = v['leftHandTraffic'] as bool?;
        final matched = matchPoints(
          pointsOf(t),
          network,
          radius: (v['radius'] as num?)?.toDouble() ?? 50,
          include: includeOf(t),
          leftHandTraffic: left == null ? null : (i) => left,
        );
        expectMatched(matched, v['matched']);
      });
    }
  });

  test('matchCoordinates = toCoordinates(matchPoints)', () {
    final t = trace('dense-turns');
    final coords = positions(t['points']);
    final expected = toCoordinates(matchPoints(pointsOf(t), network, include: includeOf(t)));
    expect(matchCoordinates(coords, network, include: includeOf(t)), expected);
    expect(expected.length, greaterThan(coords.length));
    expect(matchCoordinates([], network), isEmpty);
    expect(matchPoints([], network), isEmpty);
  });

  test('snapToRoad matches the JavaScript package', () {
    final snap = fixture['snap']! as Map<String, Object?>;
    final points = positions(snap['points']);
    final byDefault = snap['default']! as List<Object?>;
    final radius30 = snap['radius30']! as List<Object?>;
    for (final (i, p) in points.indexed) {
      expectPosition(snapToRoad(network, p), byDefault[i], 'default $i');
      expectPosition(snapToRoad(network, p, radius: 30), radius30[i], 'radius 30 $i');
    }
    expect(byDefault.contains(null), isTrue);
  });

  test('distance matches the JavaScript package', () {
    for (final d in (fixture['distance']! as List<Object?>).cast<List<Object?>>()) {
      final [aLng, aLat, bLng, bLat, metres] = [for (final v in d) (v! as num).toDouble()];
      expect(distance(aLng, aLat, bLng, bLat), closeTo(metres, 1e-6));
    }
  });

  test('a network can be matched in another isolate', () async {
    final t = trace('sparse-gaps');
    final points = pointsOf(t);
    final include = (t['include']! as List<Object?>).cast<bool>();
    final here = matchPoints(points, network, include: (i) => include[i]);
    final there = await Isolate.run(() => matchPoints(points, network, include: (i) => include[i]));
    expect([for (final m in there) (m.position, m.skipped, m.matched)], [
      for (final m in here) (m.position, m.skipped, m.matched),
    ]);
  });
}
