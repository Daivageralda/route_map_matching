// Port of route-map-matching@1.0.1 `src/tiles/index.ts` (MIT, Raya Prasetya). The download itself is a callback
// ([TileFetcher]) so the package needs no HTTP client and runs on every platform.
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../constants.dart';
import '../geo.dart';
import '../match.dart';
import '../network.dart';
import 'decode.dart';

/// Downloads one tile: its bytes, or null (or an exception) when it is not available.
typedef TileFetcher = Future<Uint8List?> Function(String url);

/// Tiles (`"x/y"`) a trace needs; [truncated] = more than the limit were needed (the farthest ones are left out).
typedef TileCover = ({List<String> tiles, bool truncated});

/// Network of a set of tiles: [network] is null when the tiles hold no roads; [complete] is false when a tile failed.
typedef LoadedNetwork = ({Network? network, bool complete});

/// Result of [TileSource.match]: [complete] is false when a tile failed or the trace needed more tiles than allowed.
typedef TileMatch = ({List<MatchedPoint> matched, List<Position> coordinates, bool complete});

/// Thrown by [TileSource] when every tile a trace needs failed to download.
final class TileException implements Exception {
  /// Creates the exception with [message].
  const TileException(this.message);

  /// What went wrong.
  final String message;

  @override
  String toString() => 'TileException: $message';
}

/// Column of the tile at zoom [z] that contains longitude [lng] (Web Mercator / slippy map tiles).
int tileX(double lng, int z) => (((lng + 180) / 360) * math.pow(2, z)).floor();

/// Row of the tile at zoom [z] that contains latitude [lat] (Web Mercator / slippy map tiles).
int tileY(double lat, int z) {
  final r = (lat * math.pi) / 180;
  return (((1 - math.log(math.tan(r) + 1 / math.cos(r)) / math.pi) / 2) * math.pow(2, z)).floor();
}

/// Tiles at [zoom] within [margin] metres of the `(lng, lat)` [coordinates]: at most [maxTiles], the ones the most
/// points need, sorted by key. Same choice as [TileSource.tilesFor].
TileCover tileCover(List<Position> coordinates, {int zoom = 14, double margin = 250, int maxTiles = 64}) {
  final count = <String, int>{};
  final dLat = margin / metersPerDegree;
  for (final (lng, lat) in coordinates) {
    final dLng = dLat / math.max(0.2, math.cos((lat * math.pi) / 180));
    for (var x = tileX(lng - dLng, zoom); x <= tileX(lng + dLng, zoom); x++) {
      for (var y = tileY(lat + dLat, zoom); y <= tileY(lat - dLat, zoom); y++) {
        final k = '$x/$y';
        count[k] = (count[k] ?? 0) + 1;
      }
    }
  }
  final entries = count.entries.toList();
  sortStable(entries, (e) => -e.value.toDouble());
  final tiles = [for (final e in entries.take(maxTiles)) e.key]..sort();
  return (tiles: tiles, truncated: count.length > maxTiles);
}

/// Loads roads from Mapbox vector tiles (OpenMapTiles or Protomaps schema) and matches traces on them.
///
/// Picks the tiles a trace passes through, downloads them [concurrency] at a time with [fetch], caches decoded tiles
/// and built networks, and builds the graph. Use the same tile URL your map already loads.
///
/// ```dart
/// final tiles = TileSource(
///   url: 'https://tiles.example.org/{z}/{x}/{y}.pbf',
///   fetch: (url) async => (await http.get(Uri.parse(url))).bodyBytes,
/// );
/// final result = await tiles.match(gpsPoints);
/// ```
final class TileSource {
  /// Creates a tile source for the template [url] (`{z}`, `{x}` and `{y}` are replaced) downloaded with [fetch].
  TileSource({
    required this.url,
    required TileFetcher fetch,
    this.zoom = 14,
    this.maxTiles = 64,
    this.margin = 250,
    this.concurrency = 6,
    this.timeout = const Duration(seconds: 10),
    this.tileCacheSize = 96,
    this.networkCacheSize = 4,
    Map<String, RoadClassifier>? layers,
  }) : _fetch = fetch,
       _layers = layers;

  /// Tile URL template, e.g. `https://tiles.example.org/{z}/{x}/{y}.pbf`.
  final String url;

  /// Zoom level of the tiles that are loaded.
  final int zoom;

  /// Most tiles loaded for one trace; more makes the result incomplete.
  final int maxTiles;

  /// Metres around each point that must be covered by tiles.
  final double margin;

  /// Tiles downloaded at the same time.
  final int concurrency;

  /// Time allowed for one tile download.
  final Duration timeout;

  /// Decoded tiles kept in memory (least recently used are dropped).
  final int tileCacheSize;

  /// Built networks kept in memory, per set of tiles.
  final int networkCacheSize;

  final TileFetcher _fetch;
  final Map<String, RoadClassifier>? _layers;
  final _tileCache = <String, Future<List<Road>?>>{};
  final _networkCache = <String, LoadedNetwork>{};

  /// Tiles that [coordinates] need, see [tileCover].
  TileCover tilesFor(List<Position> coordinates) =>
      tileCover(coordinates, zoom: zoom, margin: margin, maxTiles: maxTiles);

  Future<List<Road>?> _loadTile(String key) {
    final cached = _tileCache.remove(key);
    if (cached != null) return _tileCache[key] = cached;
    final [x, y] = [for (final part in key.split('/')) int.parse(part)];
    final src = url.replaceFirst('{z}', '$zoom').replaceFirst('{x}', '$x').replaceFirst('{y}', '$y');
    final future = _download(key, src, x, y);
    _tileCache[key] = future;
    while (_tileCache.length > tileCacheSize) {
      _tileCache.remove(_tileCache.keys.first);
    }
    return future;
  }

  Future<List<Road>?> _download(String key, String src, int x, int y) async {
    try {
      final bytes = await Future.sync(() => _fetch(src)).timeout(timeout);
      if (bytes == null) throw TileException('no data for $src');
      return decodeTile(bytes, x, y, zoom, layers: _layers);
    } catch (_) {
      _tileCache.remove(key);
      return null;
    }
  }

  Future<LoadedNetwork> _loadTiles(List<String> tiles) async {
    final key = tiles.join(',');
    final cached = _networkCache[key];
    if (cached != null) return cached;
    final roads = <Road>[];
    var failed = 0;
    for (var i = 0; i < tiles.length; i += concurrency) {
      for (final part in await Future.wait(tiles.skip(i).take(concurrency).map(_loadTile))) {
        if (part != null) {
          roads.addAll(part);
        } else {
          failed += 1;
        }
      }
    }
    if (tiles.isNotEmpty && failed == tiles.length) throw const TileException('Road tiles could not be downloaded');
    final LoadedNetwork result = (network: roads.isEmpty ? null : buildNetwork(roads), complete: failed == 0);
    if (failed > 0) return result;
    _networkCache[key] = result;
    while (_networkCache.length > networkCacheSize) {
      _networkCache.remove(_networkCache.keys.first);
    }
    return result;
  }

  /// The road network around [coordinates]. Throws [TileException] when every tile failed.
  Future<LoadedNetwork> loadNetwork(List<Position> coordinates) => _loadTiles(tilesFor(coordinates).tiles);

  /// Loads the roads around [coordinates] and matches them with [matchPoints] (same options). Traces of fewer than
  /// two points, and traces without roads around them, come back unmatched (`matched` empty). Throws
  /// [TileException] when every tile failed.
  Future<TileMatch> match(
    List<Position> coordinates, {
    double radius = radiusM,
    bool Function(int index)? include,
    bool Function(int index)? leftHandTraffic,
  }) async {
    if (coordinates.length < 2) return (matched: <MatchedPoint>[], coordinates: [...coordinates], complete: true);
    final cover = tilesFor(coordinates);
    final loaded = await _loadTiles(cover.tiles);
    final network = loaded.network;
    final complete = loaded.complete && !cover.truncated;
    if (network == null) return (matched: <MatchedPoint>[], coordinates: [...coordinates], complete: complete);
    final matched = matchPoints(
      [for (final (lng, lat) in coordinates) LngLat(lng, lat)],
      network,
      radius: radius,
      include: include,
      leftHandTraffic: leftHandTraffic,
    );
    return (matched: matched, coordinates: toCoordinates(matched), complete: complete);
  }

  /// [snapToRoad] for each of [coordinates] on the roads around them (null = no road within [radius] metres).
  /// Throws [TileException] when every tile failed.
  Future<List<Position?>> snap(List<Position> coordinates, {double radius = radiusM}) async {
    if (coordinates.isEmpty) return [];
    final network = (await _loadTiles(tilesFor(coordinates).tiles)).network;
    return [for (final c in coordinates) network == null ? null : snapToRoad(network, c, radius: radius)];
  }
}
