import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:route_map_matching/tiles.dart';
import 'package:test/test.dart';

import 'fixture.dart';

void main() {
  final tile = fixture['tile']! as Map<String, Object?>;
  final bytes = base64Decode(tile['base64']! as String);
  final (x, y, z) = (tile['x']! as int, tile['y']! as int, tile['z']! as int);
  final source = fixture['tileSource']! as Map<String, Object?>;
  final url = source['url']! as String;
  final trail = positions(source['trail']);
  final tileUrl = url.replaceFirst('{z}', '$z').replaceFirst('{x}', '$x').replaceFirst('{y}', '$y');

  test('decodeTile matches the JavaScript package (oneway in every value type, clipping, both schemas)', () {
    final roads = decodeTile(bytes, x, y, z);
    final expected = (tile['roads']! as List<Object?>).cast<Map<String, Object?>>();
    expect(roads.length, expected.length);
    for (final (i, e) in expected.indexed) {
      final r = roads[i];
      expect((r.penalty, r.factor, r.oneway), (e['penalty'], e['factor'], e['oneway']), reason: 'road $i');
      expectPositions(r.coordinates, e['coordinates'], 'road $i');
    }
  });

  test('decodeTile with custom layers', () {
    final roads = decodeTile(
      bytes,
      x,
      y,
      z,
      layers: {'water': (get) => get('kind') == 'river' ? (penalty: 1.0, factor: 2.0, oneway: 0) : null},
    );
    expect(roads.length, 1);
    expect((roads.single.penalty, roads.single.factor), (1.0, 2.0));
  });

  test('onewayOf', () {
    expect([for (final v in ['yes', 'true', '1', 1, true, 1.0]) onewayOf(v)], everyElement(1));
    expect([for (final v in ['-1', -1, -1.0]) onewayOf(v)], everyElement(-1));
    expect([for (final v in ['no', 0, false, null, 'reversible']) onewayOf(v)], everyElement(0));
  });

  test('tileCover matches the JavaScript package', () {
    Map<String, Object?> plain(TileCover c) => {'tiles': c.tiles, 'truncated': c.truncated};
    expect(plain(tileCover(trail)), source['tiles']);
    expect(plain(tileCover(positions(source['long']))), source['longTiles']);
    expect(tileX(106.8335, 14), x);
    expect(tileY(-5.94444, 14), y);
  });

  group('TileSource', () {
    late Map<String, int> fetched;
    TileSource create() {
      fetched = {};
      return TileSource(
        url: url,
        fetch: (u) async {
          fetched[u] = (fetched[u] ?? 0) + 1;
          if (u == tileUrl) return bytes;
          throw Exception('HTTP 404');
        },
      );
    }

    test('match and snap match the JavaScript package; a missing tile makes the result incomplete', () async {
      final tiles = create();
      final result = await tiles.match(trail);
      expectMatched(result.matched, source['matched']);
      expectPositions(result.coordinates, source['coordinates'], 'coordinates');
      expect(result.complete, source['complete']);
      final snapped = await tiles.snap(trail, radius: 30);
      final expected = source['snap']! as List<Object?>;
      for (final (i, p) in snapped.indexed) {
        expectPosition(p, expected[i], 'snap $i');
      }
      expect(fetched[tileUrl], 1, reason: 'a downloaded tile is cached');
      expect(fetched.length, 4);
    });

    test('short traces, empty input and a failed download', () async {
      final tiles = create();
      expect((await tiles.match([trail.first])).matched, isEmpty);
      expect(await tiles.snap([]), isEmpty);
      expect(fetched, isEmpty);
      await expectLater(tiles.match([(0, 0), (0.001, 0)]), throwsA(isA<TileException>()));
      final loaded = await tiles.loadNetwork(trail);
      expect(loaded.complete, isFalse);
      expect(loaded.network!.edgeCount, greaterThan(0));
    });

    test('fetch returning null or timing out counts as a failed tile', () async {
      final tiles = TileSource(
        url: url,
        fetch: (u) => u == tileUrl ? Future.value(null) : Completer<Uint8List?>().future,
        timeout: const Duration(milliseconds: 50),
      );
      await expectLater(tiles.loadNetwork(trail), throwsA(isA<TileException>()));
    });
  });
}
