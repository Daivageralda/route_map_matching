// Regenerates test/fixtures/parity.json with the JavaScript package route-map-matching as the reference.
//
//   node tool/generate_fixtures.mjs <path to node_modules/route-map-matching> [input.json] > test/fixtures/parity.json
//
// Inputs (roads and traces) are read from [input.json] (default: the current fixture); every expected output is
// recomputed by the JavaScript package, so the Dart tests check that both give the same results.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const [pkgDir, inputPath = path.join(path.dirname(fileURLToPath(import.meta.url)), '../test/fixtures/parity.json')] =
  process.argv.slice(2);
const load = (f) => import(pathToFileURL(path.resolve(pkgDir, f)).href);
const rmm = await load('dist/index.js');
const tiles = await load('dist/tiles/index.js');
const side = await load('dist/traffic-side.js');
const version = JSON.parse(fs.readFileSync(path.resolve(pkgDir, 'package.json'), 'utf8')).version;
const input = JSON.parse(fs.readFileSync(inputPath, 'utf8'));

let seed = 7;
const random = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
const round = (v) => Number(v.toFixed(5));
const lngLat = (points) => points.map(([lng, lat]) => ({ lng, lat }));
const plain = (matched) =>
  matched.map((p) => ({
    index: p.index,
    position: [p.position.lng, p.position.lat],
    path: p.path.map((q) => [q.lng, q.lat]),
    skipped: p.skipped,
    matched: p.matched,
  }));

// Matching on a hand-made network: grid, one-way roads (1 and -1), divided roads, Jakarta (left) and Manila (right).
const roads = input.roads;
const network = rmm.buildNetwork(roads);
const traces = input.traces.map(({ name, points, include }) => ({
  name,
  points,
  include,
  leftHandTraffic: side.leftHandTrafficFlags(points),
  matched: plain(rmm.matchPoints(lngLat(points), network, { include })),
}));
const variants = [
  { trace: 'lajur-kiri-jakarta', leftHandTraffic: false },
  { trace: 'lajur-kanan-manila', leftHandTraffic: true },
  { trace: 'zigzag-noise', radius: 20 },
].map((v) => {
  const t = traces.find((x) => x.name === v.trace);
  const options = { include: t.include, ...(v.radius ? { radius: v.radius } : {}) };
  if (v.leftHandTraffic !== undefined) options.leftHandTraffic = v.leftHandTraffic;
  return { ...v, matched: plain(rmm.matchPoints(lngLat(t.points), network, options)) };
});

const snapPoints = traces.flatMap((t) => t.points.filter((_, i) => i % 3 === 0));
const snap = {
  points: snapPoints,
  default: snapPoints.map((p) => rmm.snapToRoad(network, p)),
  radius30: snapPoints.map((p) => rmm.snapToRoad(network, p, 30)),
};
const distance = [];
for (let i = 1; i < snapPoints.length; i += 7) distance.push([...snapPoints[i - 1], ...snapPoints[i]]);
for (let i = 0; i < 10; i += 1) distance.push([random() * 360 - 180, random() * 140 - 70, random() * 360 - 180, random() * 140 - 70]);
for (const d of distance) d.push(rmm.distance(d[0], d[1], d[2], d[3]));

// Traffic side at random points of the world and of Asia / Oceania (many borders and coasts).
const trafficSide = [];
for (let i = 0; i < 3000; i += 1) {
  const lng = round(i < 1000 ? random() * 360 - 180 : 60 + random() * 100);
  const lat = round(i < 1000 ? random() * 140 - 60 : -15 + random() * 50);
  trafficSide.push([lng, lat, side.isLeftHandTraffic(lng, lat)]);
}
const polygons = side.leftHandTrafficPolygons();

// Hand-made MVT tile: `oneway` in every value type (string, int64, uint, sint, bool, float, double).
const varint = (n) => {
  let v = BigInt.asUintN(64, BigInt(n));
  const out = [];
  do {
    let b = Number(v & 0x7fn);
    v >>= 7n;
    if (v) b |= 0x80;
    out.push(b);
  } while (v);
  return out;
};
const key = (f, t) => varint(f * 8 + t);
const message = (f, bytes) => [...key(f, 2), ...varint(bytes.length), ...bytes];
const text = (s) => [...Buffer.from(s, 'utf8')];
const zz = (n) => (n < 0 ? -2 * n - 1 : 2 * n);
const geometry = (pts) => {
  const out = [9, zz(pts[0][0]), zz(pts[0][1]), 2 | ((pts.length - 1) << 3)];
  for (let i = 1; i < pts.length; i += 1) out.push(zz(pts[i][0] - pts[i - 1][0]), zz(pts[i][1] - pts[i - 1][1]));
  return out;
};
const value = {
  text: (s) => message(1, text(s)),
  int64: (n) => [...key(4, 0), ...varint(n)],
  uint: (n) => [...key(5, 0), ...varint(n)],
  sint: (n) => [...key(6, 0), ...varint(zz(n))],
  bool: (v) => [...key(7, 0), v ? 1 : 0],
  float: (v) => {
    const b = Buffer.alloc(4);
    b.writeFloatLE(v);
    return [...key(2, 5), ...b];
  },
  double: (v) => {
    const b = Buffer.alloc(8);
    b.writeDoubleLE(v);
    return [...key(3, 1), ...b];
  },
};
const layer = (name, keys, values, features) =>
  message(3, [
    ...message(1, text(name)),
    ...features.flatMap(([tags, pts, type = 2]) =>
      message(2, [...message(2, tags.flatMap(varint)), ...key(3, 0), ...varint(type), ...message(4, geometry(pts).flatMap(varint))])
    ),
    ...keys.flatMap((k) => message(3, text(k))),
    ...values.flatMap((v) => message(4, v)),
    ...key(5, 0),
    ...varint(4096),
  ]);
// roads (Protomaps): keys 0 kind, 1 kind_detail, 2 oneway
const roadValues = [
  value.text('major_road'), value.text('minor_road'), value.text('medium_road'), value.text('highway'),
  value.text('service'), value.text('yes'), value.int64(-1), value.uint(1), value.sint(-1), value.bool(true),
  value.float(1), value.text('path'), value.int64(1), value.text('no'), value.double(-1),
];
const protomaps = layer('roads', ['kind', 'kind_detail', 'oneway'], roadValues, [
  [[0, 0, 2, 5], [[100, 100], [900, 120], [1800, 400]]],
  [[0, 1, 1, 4, 2, 6], [[200, 300], [-300, 900]]], // leaves the tile (clipped)
  [[0, 2, 2, 7], [[300, 3000], [3300, 3100]]],
  [[0, 3, 2, 8], [[4000, 10], [4000, 4090], [3000, 4090]]],
  [[0, 1, 2, 9], [[500, 500], [600, 1500]]],
  [[0, 1, 2, 10], [[700, 500], [800, 1500]]],
  [[0, 11, 2, 5], [[900, 500], [1000, 1500]]], // not a road
  [[0, 1, 2, 13], [[1100, 500], [1200, 1500], [1300, 2600]]],
  [[0, 0, 2, 12], [[50, 50], [60, 60]], 3], // polygon: ignored
  [[0, 1, 2, 14], [[1400, 500], [1500, 1500]]],
]);
const openMapTiles = layer('transportation', ['class', 'oneway'], [
  value.text('primary'), value.int64(1), value.text('service'), value.text('-1'), value.text('footway'), value.uint(0),
], [
  [[0, 0, 1, 1], [[2000, 2000], [2500, 2600]]],
  [[0, 2, 1, 3], [[2100, 2000], [2600, 2600]]],
  [[0, 4, 1, 1], [[2200, 2000], [2700, 2600]]],
  [[0, 0, 1, 5], [[2300, 2000], [2800, 2600]]],
]);
const water = layer('water', ['kind'], [value.text('river')], [[[0, 0], [[10, 10], [20, 20]]]]);
const buf = Uint8Array.from([...water, ...protomaps, ...openMapTiles]);
const [x, y, z] = [13054, 8463, 14];
const tile = { x, y, z, base64: Buffer.from(buf).toString('base64'), roads: tiles.decodeTile(buf, x, y, z) };

// Tile source: only tile x/y exists, its neighbours answer 404 (result incomplete).
const url = 'https://tiles.test/{z}/{x}/{y}.pbf';
const fetchTile = async (u) =>
  u === `https://tiles.test/${z}/${x}/${y}.pbf`
    ? { ok: true, status: 200, arrayBuffer: async () => buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength) }
    : { ok: false, status: 404, arrayBuffer: async () => new ArrayBuffer(0) };
const source = tiles.createTileSource({ url, fetch: fetchTile });
const trail = [[106.832, -5.9444], [106.8335, -5.94444], [106.838, -5.9452], [106.8395, -5.9457]];
const sourceMatch = await source.match(trail);
const long = Array.from({ length: 200 }, (_, i) => [106 + i * 0.03, -6.2]);
const tileSource = {
  url,
  trail,
  tiles: source.tilesFor(trail),
  long,
  longTiles: source.tilesFor(long),
  matched: plain(sourceMatch.matched),
  coordinates: sourceMatch.coordinates,
  complete: sourceMatch.complete,
  snap: await source.snap(trail, 30),
};

process.stdout.write(
  JSON.stringify({
    reference: `route-map-matching@${version}`,
    roads,
    traces,
    variants,
    snap,
    distance,
    trafficSide,
    polygons: { count: polygons.length, rings: polygons.reduce((n, p) => n + p.length, 0), first: polygons[0][0][0] },
    tile,
    tileSource,
  })
);
