/// Snap noisy GPS traces onto the roads they were driven on: a hidden Markov model with Viterbi decoding, one-way
/// roads, divided roads, GPS gaps, spikes, detours and false U-turns. Pure Dart, no dependencies.
///
/// Dart port of the npm package `route-map-matching` 1.0.1 by Raya Prasetya (MIT), with the same parameters and the
/// same results. Roads from vector tiles: `package:route_map_matching/tiles.dart`; the side of the road traffic keeps
/// to: `package:route_map_matching/traffic_side.dart`.
library;

export 'src/geo.dart' show LngLat, Position, distance;
export 'src/match.dart' show MatchedPoint, matchCoordinates, matchPoints, snapToRoad, toCoordinates;
export 'src/network.dart' show Network, Road, buildNetwork;
