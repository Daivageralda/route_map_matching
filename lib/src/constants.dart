// Port of route-map-matching@1.0.1 `src/constants.ts` (MIT, Raya Prasetya): same values, same meaning.
import 'dart:math' as math;

const metersPerDegree = 111320.0;
const rad = math.pi / 180;
const cell = 0.0005;
const nodeCell = 2e-5;
const mergeM = 1.5;
const joinM = 3.0;
const radiusM = 50.0;
const wideRadiiM = [100.0, 200.0];
const headingPenaltyM = 15.0;
const detourFactor = 3.0;
const detourExtraM = 80.0;
const maxCandidates = 6;
const sigmaM = 8.0;
const betaM = 6.0;
const breakM = 1500.0;
const maxSkipped = 3;
const jitterM = 8.0;
const parallelMin = 0.85;
const nearM = 12.0;
const minChain = 3;
const gapMinM = 30.0;
const gapMaxM = 5000.0;
const gapFactor = 2.0;
const gapExtraM = 150.0;
const gapSnappedFactor = 3.0;
const gapSnappedExtraM = 300.0;
const weightFactorMax = 3.0;
const badM = 20.0;
const unmatchedErrorM = 80.0;
const lookaheadM = 600.0;
const straightenMaxM = 1200.0;
const straightenWeightMax = 2500.0;
const straightenSaving = 1.08;
const straightenSavingM = 15.0;
const toleranceMinM = 25.0;
const toleranceMaxM = 120.0;
const toleranceFactor = 2.5;
const reversalM = 400.0;
const hookM = 12.0;
const hookNodes = 8;
const wrongWayPenaltyM = 40.0;
const wrongWayFactor = 3.0;
const leftBias = 0.3;
const headingMinM = 3.0;
const headingConfidentM = 15.0;
const roadKinds = ['highway', 'major_road', 'medium_road', 'minor_road'];

/// Sorts [list] in place by [key], keeping equal keys in their original order (= JavaScript `Array.prototype.sort`,
/// which is stable; Dart's `List.sort` is not guaranteed to be).
void sortStable<T>(List<T> list, double Function(T item) key) {
  if (list.length < 2) return;
  final keys = [for (final item in list) key(item)];
  final order = List<int>.generate(list.length, (i) => i)
    ..sort((a, b) => keys[a] < keys[b] ? -1 : (keys[a] > keys[b] ? 1 : a - b));
  final copy = List<T>.of(list);
  for (var i = 0; i < order.length; i++) {
    list[i] = copy[order[i]];
  }
}
