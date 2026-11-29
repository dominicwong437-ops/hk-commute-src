import 'package:flutter_test/flutter_test.dart';
import '../lib/models/transit_models.dart';
import '../lib/services/route_planner.dart';
import '../lib/services/transit_database.dart';
import '../lib/services/zone_service.dart';

TransitPlace _p(String nameZh, double lat, double lng) => TransitPlace(
      id: nameZh,
      nameZh: nameZh,
      nameEn: nameZh,
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: lat,
      lng: lng,
    );

int _median(List<int> values) {
  final sorted = List<int>.from(values)..sort();
  return sorted[sorted.length ~/ 2];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Benchmark RoutePlanner ON vs OFF', () async {
    final dbSw = Stopwatch()..start();
    await TransitDatabase.instance.ensureLoaded();
    dbSw.stop();

    final zsSw = Stopwatch()..start();
    await ZoneService.instance.load();
    zsSw.stop();

    // Warm up MTR graph & JIT
    final mk = _p('旺角', 22.3193, 114.1694);
    final tst = _p('尖沙咀', 22.2976, 114.1722);
    await RoutePlanner.planRoutes(mk, tst,
        avoidHighFareRoutesOverride: false, fetchLiveEta: false);
    await RoutePlanner.planRoutes(mk, tst,
        avoidHighFareRoutesOverride: true, fetchLiveEta: false);

    final pairs = <(String, TransitPlace, TransitPlace)>[
      ('旺角→尖沙咀', mk, tst),
      ('中環→灣仔', _p('中環', 22.2819, 114.1585), _p('灣仔', 22.2775, 114.1731)),
      ('尖沙咀→大圍', tst, _p('大圍', 22.3730, 114.1785)),
      ('屯門→元朗', _p('屯門', 22.3916, 113.9770), _p('元朗', 22.4445, 114.0226)),
      ('屯門→落馬洲', _p('屯門', 22.3916, 113.9770), _p('落馬洲', 22.5150, 114.0655)),
      ('旺角→機場', mk, _p('機場', 22.3156, 113.9367)),
      ('旺角→中環', mk, _p('中環', 22.2819, 114.1585)),
      ('荃灣→銅鑼灣', _p('荃灣', 22.3714, 114.1142), _p('銅鑼灣', 22.2802, 114.1850)),
      ('沙田→機場', _p('沙田', 22.3820, 114.1879), _p('機場', 22.3156, 113.9367)),
      ('元朗→上水', _p('元朗', 22.4445, 114.0226), _p('上水', 22.5011, 114.1280)),
    ];

    int totalOnMedianMs = 0;
    int totalOffMedianMs = 0;
    int pass2Count = 0;

    print('DB load: ${dbSw.elapsedMilliseconds}ms, ZoneService load: ${zsSw.elapsedMilliseconds}ms');
    print('Pair | OFF median (ms) | ON median (ms) | Pass2? | Diff%');

    for (final (label, o, d) in pairs) {
      final offTimes = <int>[];
      final onTimes = <int>[];
      bool usedPass2 = false;

      for (int i = 0; i < 15; i++) {
        final swOff = Stopwatch()..start();
        await RoutePlanner.planRoutes(o, d,
            avoidHighFareRoutesOverride: false, fetchLiveEta: false);
        swOff.stop();
        if (i >= 3) offTimes.add(swOff.elapsedMilliseconds);

        final swOn = Stopwatch()..start();
        final resOn = await RoutePlanner.planRoutes(o, d,
            avoidHighFareRoutesOverride: true, fetchLiveEta: false);
        swOn.stop();
        if (i >= 3) onTimes.add(swOn.elapsedMilliseconds);
        if (resOn.any((r) => r.isHigherFareFallback)) {
          usedPass2 = true;
        }
      }

      if (usedPass2) pass2Count++;
      final offMed = _median(offTimes);
      final onMed = _median(onTimes);
      totalOffMedianMs += offMed;
      totalOnMedianMs += onMed;
      final pct = offMed > 0 ? ((onMed - offMed) * 100.0 / offMed).toStringAsFixed(1) : 'N/A';
      print('$label | $offMed | $onMed | $usedPass2 | $pct%');
    }

    final totalPct = totalOffMedianMs > 0
        ? ((totalOnMedianMs - totalOffMedianMs) * 100.0 / totalOffMedianMs).toStringAsFixed(1)
        : 'N/A';
    print('TOTAL | $totalOffMedianMs | $totalOnMedianMs | pass2=$pass2Count/10 | $totalPct%');
  });
}
