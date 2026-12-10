// Port of route-map-matching@1.0.1 `src/tiles/decode.ts` (MIT, Raya Prasetya): Mapbox vector tile (MVT) roads.
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../constants.dart';
import '../geo.dart';
import '../network.dart';

/// Reads a feature tag: the decoded value (a [String], [int], [double] or [bool]) or null when the feature has none.
typedef TagGetter = Object? Function(String key);

/// Matching weights of a road; see [Road.penalty], [Road.factor] and [Road.oneway].
typedef RoadProperties = ({double penalty, double factor, int oneway});

/// Turns the tags of a line feature into [RoadProperties], or null when the feature is not a road to match on.
typedef RoadClassifier = RoadProperties? Function(TagGetter get);

const _kindPenalty = {'highway': 0.0, 'major_road': 0.0, 'medium_road': 2.0, 'minor_road': 6.0};
const _detailPenalty = {'service': 6.0, 'track': 10.0, 'driveway': 10.0, 'parking_aisle': 10.0, 'alley': 6.0};
const _kindFactor = {'highway': 1.0, 'major_road': 1.0, 'medium_road': 1.2, 'minor_road': 1.6};
const _detailFactor = {'service': 1.6, 'track': 2.0, 'driveway': 2.0, 'parking_aisle': 2.0, 'alley': 1.5};
const _openMapTilesClass = {
  'motorway': (0.0, 1.0),
  'trunk': (0.0, 1.0),
  'primary': (0.0, 1.0),
  'secondary': (0.0, 1.0),
  'tertiary': (2.0, 1.2),
  'minor': (6.0, 1.6),
  'service': (12.0, 2.56),
  'track': (16.0, 3.2),
};

/// The `oneway` tag as [Road.oneway]: `'yes'`, `'true'`, `'1'`, `1` or `true` → 1; `'-1'` or `-1` → -1; anything else → 0.
int onewayOf(Object? v) => v == 'yes' || v == 'true' || v == '1' || v == 1 || v == true
    ? 1
    : v == '-1' || v == -1
    ? -1
    : 0;

RoadProperties? _protomapsRoads(TagGetter get) {
  final kind = get('kind');
  if (kind is! String || !roadKinds.contains(kind)) return null;
  final detail = get('kind_detail');
  final d = detail is String ? detail : '';
  return (
    penalty: (_kindPenalty[kind] ?? 0) + (_detailPenalty[d] ?? 0),
    factor: (_kindFactor[kind] ?? 1) * (_detailFactor[d] ?? 1),
    oneway: onewayOf(get('oneway')),
  );
}

RoadProperties? _openMapTilesTransportation(TagGetter get) {
  final cls = get('class');
  final weights = cls is String ? _openMapTilesClass[cls] : null;
  return weights == null ? null : (penalty: weights.$1, factor: weights.$2, oneway: onewayOf(get('oneway')));
}

/// Road layers read by default: `roads` (Protomaps schema: highway, major, medium and minor roads) and
/// `transportation` (OpenMapTiles schema: motorway … track). Minor roads, service roads and tracks get a higher
/// penalty and routing factor.
const Map<String, RoadClassifier> defaultLayers = {
  'roads': _protomapsRoads,
  'transportation': _openMapTilesTransportation,
};

final class _Reader {
  _Reader(this.buf);

  final Uint8List buf;
  var pos = 0;

  // Past the end reads 0 (JavaScript reads `undefined`, which acts as 0 here).
  int _byte() {
    final b = pos < buf.length ? buf[pos] : 0;
    pos += 1;
    return b;
  }

  int varint() {
    var result = 0;
    var scale = 1;
    int b;
    do {
      b = _byte();
      result += (b & 0x7f) * scale;
      scale *= 128;
    } while (b >= 0x80);
    return result;
  }

  int int64() {
    var result = BigInt.zero;
    var shift = 0;
    int b;
    do {
      b = _byte();
      result |= BigInt.from(b & 0x7f) << shift;
      shift += 7;
    } while (b >= 0x80);
    return result.toSigned(64).toInt();
  }

  void skip(int type) {
    if (type == 0) {
      varint();
    } else if (type == 1) {
      pos += 8;
    } else if (type == 2) {
      pos += varint();
    } else if (type == 5) {
      pos += 4;
    }
  }
}

double _zigzag(int n) => n % 2 != 0 ? -(n + 1) / 2 : n / 2;

String _utf8(Uint8List buf, int start, int end) =>
    utf8.decode(Uint8List.sublistView(buf, math.min(start, buf.length), math.min(end, buf.length)), allowMalformed: true);

Object? _readValue(Uint8List buf, int start, int end) {
  final r = _Reader(buf)..pos = start;
  Object? value;
  while (r.pos < end) {
    final tag = r.varint();
    final field = tag ~/ 8;
    final type = tag & 7;
    if (field == 1 && type == 2) {
      final len = r.varint();
      value = _utf8(buf, r.pos, r.pos + len);
      r.pos += len;
    } else if (field == 2 && type == 5) {
      value = ByteData.sublistView(buf, r.pos, r.pos + 4).getFloat32(0, Endian.little);
      r.pos += 4;
    } else if (field == 3 && type == 1) {
      value = ByteData.sublistView(buf, r.pos, r.pos + 8).getFloat64(0, Endian.little);
      r.pos += 8;
    } else if (field == 4 && type == 0) {
      value = r.int64();
    } else if ((field == 5 || field == 6 || field == 7) && type == 0) {
      final v = r.varint();
      value = field == 6 ? _zigzag(v) : (field == 7 ? v == 1 : v);
    } else {
      r.skip(type);
    }
  }
  return value;
}

List<double>? _clipSegment(double ax, double ay, double bx, double by, int ext) {
  var t0 = 0.0;
  var t1 = 1.0;
  final dx = bx - ax;
  final dy = by - ay;
  for (final (p, q) in [(-dx, ax), (dx, ext - ax), (-dy, ay), (dy, ext - ay)]) {
    if (p == 0) {
      if (q < 0) return null;
      continue;
    }
    final r = q / p;
    if (p < 0) {
      if (r > t1) return null;
      if (r > t0) t0 = r;
    } else {
      if (r < t0) return null;
      if (r < t1) t1 = r;
    }
  }
  return [ax + dx * t0, ay + dy * t0, ax + dx * t1, ay + dy * t1];
}

/// Clips a flat line (x0, y0, x1, y1, …) to the tile square 0..[ext] (Liang–Barsky per segment).
List<List<double>> _clipLine(List<double> line, int ext) {
  final out = <List<double>>[];
  List<double>? current;
  for (var i = 2; i < line.length; i += 2) {
    final c = _clipSegment(line[i - 2], line[i - 1], line[i], line[i + 1], ext);
    if (c == null) {
      current = null;
      continue;
    }
    if (current == null || current[current.length - 2] != c[0] || current[current.length - 1] != c[1]) {
      current = [c[0], c[1]];
      out.add(current);
    }
    current
      ..add(c[2])
      ..add(c[3]);
  }
  return out;
}

double _sinh(double x) => (math.exp(x) - math.exp(-x)) / 2;

Position _toLngLat(double px, double py, int x, int y, int z, int extent) {
  final n = math.pow(2, z);
  final lng = ((x + px / extent) / n) * 360 - 180;
  final yy = math.pi * (1 - (2 * (y + py / extent)) / n);
  return (lng, (math.atan(_sinh(yy)) * 180) / math.pi);
}

/// Decodes the line features of the road layers in an MVT tile ([data], tile [x]/[y] at zoom [z]) into roads.
///
/// [layers] maps a layer name to a [RoadClassifier] (default: [defaultLayers]). Lines are clipped to the tile square,
/// so adjacent tiles join at their shared border.
List<Road> decodeTile(Uint8List data, int x, int y, int z, {Map<String, RoadClassifier>? layers}) {
  final buf = data;
  final classifiers = layers ?? defaultLayers;
  final roads = <Road>[];
  final r = _Reader(buf);
  while (r.pos < buf.length) {
    final tag = r.varint();
    final type = tag & 7;
    if (tag ~/ 8 != 3 || type != 2) {
      r.skip(type);
      continue;
    }
    final len = r.varint();
    final layerEnd = r.pos + len;
    var name = '';
    var extent = 4096;
    final keys = <String>[];
    final values = <(int, int)>[];
    final features = <(int, int)>[];
    while (r.pos < layerEnd) {
      final t = r.varint();
      final f = t ~/ 8;
      final ty = t & 7;
      if (ty == 2) {
        final l = r.varint();
        final s = r.pos;
        r.pos += l;
        if (f == 1) {
          name = _utf8(buf, s, s + l);
        } else if (f == 2) {
          features.add((s, s + l));
        } else if (f == 3) {
          keys.add(_utf8(buf, s, s + l));
        } else if (f == 4) {
          values.add((s, s + l));
        }
      } else if (f == 5 && ty == 0) {
        extent = r.varint();
      } else {
        r.skip(ty);
      }
    }
    r.pos = layerEnd;
    final classify = classifiers[name];
    if (classify == null) continue;
    final keyIndex = <String, int>{};
    for (var i = 0; i < keys.length; i++) {
      keyIndex[keys[i]] = i;
    }
    final valueCache = <int, Object?>{};
    Object? valueAt(int i) => valueCache.putIfAbsent(
      i,
      () => i >= 0 && i < values.length ? _readValue(buf, values[i].$1, values[i].$2) : null,
    );
    final fr = _Reader(buf);
    for (final (fs, fe) in features) {
      fr.pos = fs;
      var tags = <int>[];
      var geomType = 0;
      List<int>? geom;
      while (fr.pos < fe) {
        final t = fr.varint();
        final f = t ~/ 8;
        final ty = t & 7;
        if ((f == 2 || f == 4) && ty == 2) {
          final end = fr.varint() + fr.pos;
          final packed = <int>[];
          while (fr.pos < end) {
            packed.add(fr.varint());
          }
          if (f == 2) {
            tags = packed;
          } else {
            geom = packed;
          }
        } else if (f == 3 && ty == 0) {
          geomType = fr.varint();
        } else {
          fr.skip(ty);
        }
      }
      if (geomType != 2 || geom == null) continue;
      final tagMap = <int, int>{};
      for (var i = 0; i + 1 < tags.length; i += 2) {
        tagMap[tags[i]] = tags[i + 1];
      }
      final props = classify((k) {
        final ki = keyIndex[k];
        if (ki == null) return null;
        final vi = tagMap[ki];
        return vi == null ? null : valueAt(vi);
      });
      if (props == null) continue;
      final lines = <List<double>>[];
      List<double>? current;
      var cx = 0.0;
      var cy = 0.0;
      for (var i = 0; i < geom.length;) {
        final cmd = geom[i] & 7;
        final count = geom[i] >> 3;
        i += 1;
        if (cmd == 7) continue;
        for (var j = 0; j < count; j++) {
          cx += _zigzag(geom[i]);
          cy += _zigzag(geom[i + 1]);
          i += 2;
          if (cmd == 1) {
            current = [];
            lines.add(current);
          }
          current
            ?..add(cx)
            ..add(cy);
        }
      }
      for (final line in lines) {
        for (final part in _clipLine(line, extent)) {
          if (part.length < 4) continue;
          roads.add(
            Road(
              [for (var i = 0; i < part.length; i += 2) _toLngLat(part[i], part[i + 1], x, y, z, extent)],
              penalty: props.penalty,
              factor: props.factor,
              oneway: props.oneway,
            ),
          );
        }
      }
    }
  }
  return roads;
}
