/// Which side of the road traffic keeps to: left-hand-traffic regions of 75 countries and territories (Natural Earth
/// 1:10m, widened 0.15 degrees out to sea). The matcher uses [isLeftHandTraffic] by default.
library;

import 'src/traffic_side.dart';

export 'src/traffic_side.dart' show isLeftHandTraffic, leftHandTrafficFlags, leftHandTrafficPolygons;
