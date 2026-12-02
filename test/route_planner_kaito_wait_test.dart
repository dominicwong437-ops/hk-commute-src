import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Small self-contained fixture (no real hk_transit_db.bin).
  // Stop 0: Wong Chuk Hang (origin)
  // Stop 1: Aberdeen Pier (ferry boarding pier, >1 km from origin)
  // Stop 2: Po Toi Pier (dest)
  const stops = [
    DbStop(
      idx: 0,
      stopId: 'CTB_WCH',
      nameZh: '黃竹坑',
      nameEn: 'Wong Chuk Hang',
      lat: 22.2480,
      lng: 114.1680,
      mask: 2,
    ),
    DbStop(
      idx: 1,
      stopId: 'KAITO_ABD',
      nameZh: '香港仔海濱公園碼頭',
      nameEn: 'Aberdeen Promenade Pier',
      lat: 22.2475,
      lng: 114.1550,
      mask: 512,
    ),
    DbStop(
      idx: 2,
      stopId: 'KAITO_POTOI',
      nameZh: '蒲台島碼頭',
      nameEn: 'Po Toi Pier',
      lat: 22.1640,
      lng: 114.2580,
      mask: 512,
    ),
  ];

  // Route 0: CTB 70 Wong Chuk Hang -> Aberdeen Pier (~10 min ride)
  // Route 1: Kaito ferry Aberdeen Pier -> Po Toi Pier (45 min ride)
  //   Sun/PH (1): 08:15; Tue/Thu (20): 10:00; Sat (64): 10:00, 15:00
  const routes = [
    DbRoute(
      idx: 0,
      opCode: 1,
      mode: TransportMode.ctb,
      routeNo: '70',
      bound: 'O',
      serviceType: '1',
      origZh: '黃竹坑',
      destZh: '香港仔海濱公園碼頭',
      jtMin: 10,
      stopIndices: [0, 1],
      fares: [4.5],
      gtfsId: '1070',
      schedules: [
        [127, 360, 1440, 10],
      ],
    ),
    DbRoute(
      idx: 1,
      opCode: 10,
      mode: TransportMode.ferry,
      routeNo: 'KAITO_POT',
      bound: 'O',
      serviceType: '1',
      origZh: '香港仔海濱公園碼頭',
      destZh: '蒲台島碼頭',
      jtMin: 45,
      stopIndices: [1, 2],
      fares: [25.0],
      gtfsId: 'kaito_potoi',
      schedules: [
        [1, 495, 495, null, [495]],
        [20, 600, 600, null, [600]],
        [64, 600, 900, 300, [600, 900]],
      ],
    ),
  ];

  const poToiPlace = TransitPlace(
    id: 'potoi',
    nameZh: '蒲台島碼頭',
    nameEn: 'Po Toi',
    lat: 22.1640,
    lng: 114.2580,
    category: PlaceCategory.landmark,
    subtitle: '渡輪碼頭',
    dbStopIdx: 2,
  );

  const wchPlace = TransitPlace(
    id: 'wch',
    nameZh: '黃竹坑',
    nameEn: 'Wong Chuk Hang',
    lat: 22.2480,
    lng: 114.1680,
    category: PlaceCategory.busStop,
    subtitle: '巴士站',
    dbStopIdx: 0,
  );

  const abdPierPlace = TransitPlace(
    id: 'abd',
    nameZh: '香港仔海濱公園碼頭',
    nameEn: 'Aberdeen Pier',
    lat: 22.2475,
    lng: 114.1550,
    category: PlaceCategory.landmark,
    subtitle: '渡輪碼頭',
    dbStopIdx: 1,
  );

  setUp(() {
    TransitDatabase.instance.seedForTest(stops: stops, routes: routes);
  });

  tearDown(() {
    TransitDatabase.instance.resetForTest();
  });

  test('Po Toi transfer uses next iv[4] sailing on Sat and skips Wed/after-last', () async {
    // Wednesday 2026-06-03 09:30 -> Po Toi has no Wed sailing -> empty
    final wedResults = await RoutePlanner.planRoutes(
      wchPlace,
      poToiPlace,
      departureTimeHk: DateTime(2026, 6, 3, 9, 30),
      fetchLiveEta: false,
      avoidHighFareRoutesOverride: false,
    );
    expect(wedResults, isEmpty);

    // Saturday 2026-06-06 09:20 -> bus wait + ride arrives before 10:00 -> catches 10:00 sailing
    final satMorning = await RoutePlanner.planRoutes(
      wchPlace,
      poToiPlace,
      departureTimeHk: DateTime(2026, 6, 6, 9, 20),
      fetchLiveEta: false,
      avoidHighFareRoutesOverride: false,
    );
    expect(satMorning, isNotEmpty);
    final morningFerryLeg =
        satMorning.first.legs.firstWhere((l) => l.mode == TransportMode.ferry);
    expect(morningFerryLeg.headwayHint, '下一班 10:00 · 之後 15:00');
    final busWait = satMorning.first.legs
            .firstWhere((l) => l.mode == TransportMode.ctb)
            .estimatedWaitMin ??
        0;
    final busRide = satMorning.first.legs
            .firstWhere((l) => l.mode == TransportMode.ctb)
            .rideMin ??
        10;
    expect(morningFerryLeg.estimatedWaitMin, 40 - busWait - busRide);

    // Saturday 2026-06-06 11:00 -> catches 15:00 sailing (actual long wait, not 3..12 min guess)
    final satMidday = await RoutePlanner.planRoutes(
      wchPlace,
      poToiPlace,
      departureTimeHk: DateTime(2026, 6, 6, 11, 0),
      fetchLiveEta: false,
      avoidHighFareRoutesOverride: false,
    );
    expect(satMidday, isNotEmpty);
    final middayFerryLeg =
        satMidday.first.legs.firstWhere((l) => l.mode == TransportMode.ferry);
    expect(middayFerryLeg.headwayHint, '下一班 15:00');
    expect(middayFerryLeg.estimatedWaitMin, greaterThan(180));

    // Saturday 2026-06-06 15:05 -> after last sailing -> skipped (no routes)
    final satAfterLast = await RoutePlanner.planRoutes(
      wchPlace,
      poToiPlace,
      departureTimeHk: DateTime(2026, 6, 6, 15, 5),
      fetchLiveEta: false,
      avoidHighFareRoutesOverride: false,
    );
    expect(satAfterLast, isEmpty);
  });

  test('Direct iv[4] boarding computes exact wait to next sailing and skips after last', () async {
    // Saturday 2026-06-06 09:42 at Aberdeen Pier -> waits 18 min for 10:00 sailing
    final directSat = await RoutePlanner.planRoutes(
      abdPierPlace,
      poToiPlace,
      departureTimeHk: DateTime(2026, 6, 6, 9, 42),
      fetchLiveEta: false,
      avoidHighFareRoutesOverride: false,
    );
    expect(directSat, isNotEmpty);
    final ferryLeg =
        directSat.first.legs.firstWhere((l) => l.mode == TransportMode.ferry);
    expect(ferryLeg.estimatedWaitMin, 18);
    expect(ferryLeg.headwayHint, '下一班 10:00 · 之後 15:00');
    expect(ferryLeg.rideMin, isPositive);
    expect(directSat.first.totalTimeMin, 18 + ferryLeg.rideMin!);

    // Tuesday 2026-06-02 10:05 (after sole 10:00 sailing, within grace) -> skipped
    final tueAfterLast = await RoutePlanner.planRoutes(
      abdPierPlace,
      poToiPlace,
      departureTimeHk: DateTime(2026, 6, 2, 10, 5),
      fetchLiveEta: false,
      avoidHighFareRoutesOverride: false,
    );
    expect(tueAfterLast, isEmpty);
  });
}
