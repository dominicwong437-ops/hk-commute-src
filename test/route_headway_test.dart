import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';

DbRoute _routeWithSchedules(List<List<int>> schedules) {
  return DbRoute(
    idx: 0,
    opCode: 0,
    mode: TransportMode.kmb,
    routeNo: '1',
    bound: 'O',
    serviceType: '1',
    origZh: '竹園邨',
    destZh: '尖沙咀碼頭',
    jtMin: 40,
    stopIndices: const [0, 1],
    fares: const [6.7],
    gtfsId: '1001',
    schedules: schedules,
  );
}

void main() {
  test('realHeadwayMin matches dayMask, holidays, and overnight end >= 1440', () {
    // mask 62 = Mon-Fri (bits 1..5), mask 1 = Sun/PH (bit 0)
    final route = _routeWithSchedules([
      [62, 360, 1470, 12], // 06:00..24:30 (overnight wrap to 00:30), 12 min
      [1, 420, 1380],      // Sun/PH 07:00..23:00, no iv[3]
    ]);
    final holidays = {'20261204'}; // Friday treated as PH -> bit 0

    // Regular Thursday 08:00 -> 12 min
    expect(route.realHeadwayMin(DateTime(2026, 12, 3, 8, 0), holidays), 12);
    // Saturday 00:20 wraps from Friday (2026-12-04 was PH, bit 0 has no >=1440 -> null;
    // Tuesday 00:20 wraps from Monday 2026-11-30 (weekday -> bit 1) -> 12 min)
    expect(route.realHeadwayMin(DateTime(2026, 12, 1, 0, 20), holidays), 12);
    // Friday 2026-12-04 is a holiday -> matches mask 1 (no iv[3]) -> null
    expect(route.realHeadwayMin(DateTime(2026, 12, 4, 10, 0), holidays), isNull);
  });

  test('statusAndScheduleBanner drops (估算) when realHeadwayMin present and keeps heuristic + (估算) when null', () {
    final withHw = _routeWithSchedules([
      [62, 360, 1380, 10],
      [1, 420, 1380],
    ]);
    final holidays = <String>{};

    final monBanner = withHw.statusAndScheduleBanner(DateTime(2026, 11, 30, 8, 30), holidays);
    expect(monBanner, '服務中 · 06:00–23:00 · 約 10 分鐘一班');
    expect(monBanner, isNot(contains('估算')));

    final sunBanner = withHw.statusAndScheduleBanner(DateTime(2026, 11, 29, 8, 30), holidays);
    expect(sunBanner, contains('分鐘一班（估算）'));
  });
}
