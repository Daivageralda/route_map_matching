// Reads test/fixtures/parity.json: results of the JavaScript package route-map-matching for the same inputs
// (regenerate with tool/generate_fixtures.mjs).
import 'dart:convert';
import 'dart:io';

import 'package:route_map_matching/route_map_matching.dart';
import 'package:test/test.dart';

final Map<String, Object?> fixture =
    jsonDecode(File('test/fixtures/parity.json').readAsStringSync()) as Map<String, Object?>;

const tolerance = 1e-9;

Position position(Object? p) {
  final [lng, lat] = p! as List<Object?>;
  return ((lng! as num).toDouble(), (lat! as num).toDouble());
}

List<Position> positions(Object? list) => [for (final p in list! as List<Object?>) position(p)];

List<Road> roadsOf(Object? list) => [
  for (final r in (list! as List<Object?>).cast<Map<String, Object?>>())
    Road(
      positions(r['coordinates']),
      penalty: (r['penalty']! as num).toDouble(),
      factor: (r['factor']! as num).toDouble(),
      oneway: r['oneway']! as int,
    ),
];

void expectPosition(Position? actual, Object? expected, String reason) {
  if (expected == null) {
    expect(actual, isNull, reason: reason);
    return;
  }
  final (lng, lat) = position(expected);
  expect(actual, isNotNull, reason: reason);
  expect(actual!.$1, closeTo(lng, tolerance), reason: reason);
  expect(actual.$2, closeTo(lat, tolerance), reason: reason);
}

void expectPositions(List<Position> actual, Object? expected, String reason) {
  final list = expected! as List<Object?>;
  expect(actual.length, list.length, reason: reason);
  for (var i = 0; i < list.length; i++) {
    expectPosition(actual[i], list[i], '$reason, point $i');
  }
}

void expectMatched(List<MatchedPoint> actual, Object? expected) {
  final list = (expected! as List<Object?>).cast<Map<String, Object?>>();
  expect(actual.length, list.length);
  for (final (i, e) in list.indexed) {
    final m = actual[i];
    final reason = 'point $i';
    expect((m.index, m.skipped, m.matched), (e['index'], e['skipped'], e['matched']), reason: reason);
    expectPosition((m.position.lng, m.position.lat), e['position'], reason);
    expectPositions([for (final q in m.path) (q.lng, q.lat)], e['path'], '$reason path');
  }
}
