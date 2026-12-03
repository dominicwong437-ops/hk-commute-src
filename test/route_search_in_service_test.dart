import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_search_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/ferry_fare_service.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';

void _noopPick(TransitPlace _, bool _) {}

DbRoute _makeRoute({
  required int idx,
  required int opCode,
  required TransportMode mode,
  required String routeNo,
  List<List<dynamic>> schedules = const [],
}) =>
    DbRoute(
      idx: idx,
      opCode: opCode,
      mode: mode,
      routeNo: routeNo,
      bound: 'O',
      serviceType: '1',
      origZh: '總站A',
      destZh: '總站B',
      jtMin: 20,
      stopIndices: const [0, 1],
      fares: const [5.0],
      gtfsId: 'T_$routeNo',
      schedules: schedules,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('isInServiceForSearch handles midnight crossing, 10-min grace, holidays, empty iv, and MTR/LRT/ferry', () {
    const holidays = {'20261201'}; // Tue 2026-12-01 simulated PH
    // Night-only route: every day (127 = all 7 bits), 23:30 (1410) to 00:30 (1470)
    final nightBus = _makeRoute(
      idx: 0,
      opCode: 0,
      mode: TransportMode.kmb,
      routeNo: 'N263',
      schedules: const [
        [127, 23 * 60 + 30, 24 * 60 + 30, 20],
      ],
    );
    // Same night interval written with wrapped end (30 < 1410)
    final nightBusWrapped = _makeRoute(
      idx: 1,
      opCode: 0,
      mode: TransportMode.kmb,
      routeNo: 'N264',
      schedules: const [
        [127, 23 * 60 + 30, 30, 20],
      ],
    );

    for (final r in [nightBus, nightBusWrapped]) {
      expect(r.isInServiceForSearch(DateTime(2026, 12, 2, 12, 0), holidays), isFalse);
      expect(r.isInServiceForSearch(DateTime(2026, 12, 2, 23, 19), holidays), isFalse);
      expect(r.isInServiceForSearch(DateTime(2026, 12, 2, 23, 20), holidays), isTrue); // 10m lead grace
      expect(r.isInServiceForSearch(DateTime(2026, 12, 2, 23, 45), holidays), isTrue);
      expect(r.isInServiceForSearch(DateTime(2026, 12, 3, 0, 20), holidays), isTrue); // crossing midnight
      expect(r.isInServiceForSearch(DateTime(2026, 12, 3, 0, 40), holidays), isTrue); // 10m tail grace
      expect(r.isInServiceForSearch(DateTime(2026, 12, 3, 0, 41), holidays), isFalse);
    }

    // Mon-Fri (bits 1..5 = 62) daytime route respects HK holidays
    final weekdayBus = _makeRoute(
      idx: 2,
      opCode: 0,
      mode: TransportMode.kmb,
      routeNo: '960P',
      schedules: const [
        [62, 7 * 60, 9 * 60, 15],
      ],
    );
    expect(weekdayBus.isInServiceForSearch(DateTime(2026, 12, 2, 8, 0), holidays), isTrue); // Wed
    expect(weekdayBus.isInServiceForSearch(DateTime(2026, 12, 1, 8, 0), holidays), isFalse); // Tue PH

    // Route without iv is always shown
    final noScheduleBus = _makeRoute(
      idx: 3,
      opCode: 0,
      mode: TransportMode.kmb,
      routeNo: '258X',
      schedules: const [],
    );
    expect(noScheduleBus.isInServiceForSearch(DateTime(2026, 12, 2, 3, 0), holidays), isTrue);

    // MTR / LRT / ferry are always shown even outside schedule intervals
    final mtrClosed = _makeRoute(
      idx: 4,
      opCode: 2,
      mode: TransportMode.mtr,
      routeNo: 'EAL',
      schedules: const [
        [127, 5 * 60 + 50, 24 * 60 + 55, 6],
      ],
    );
    expect(mtrClosed.isInServiceForSearch(DateTime(2026, 12, 2, 3, 0), holidays), isTrue);
  });

  testWidgets('RouteSearchTab shows all matching routes regardless of service hours while keeping hd:1 hidden', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
      await TransitDatabase.instance.ensureLoaded();
      await ZoneService.instance.load();
      await FerryFareService.instance.ensureLoaded();
    });

    const stops = [
      DbStop(idx: 0, stopId: 'S0', nameZh: '總站A', nameEn: 'A', lat: 22.3, lng: 114.1, mask: 1),
      DbStop(idx: 1, stopId: 'S1', nameZh: '總站B', nameEn: 'B', lat: 22.31, lng: 114.11, mask: 1),
    ];
    final nightBus = _makeRoute(
      idx: 0,
      opCode: 0,
      mode: TransportMode.kmb,
      routeNo: 'N263',
      schedules: const [
        [127, 23 * 60 + 30, 24 * 60 + 30, 20],
      ],
    );
    final noSchedBus = _makeRoute(
      idx: 1,
      opCode: 0,
      mode: TransportMode.kmb,
      routeNo: '258X',
      schedules: const [],
    );
    final mtr = _makeRoute(
      idx: 2,
      opCode: 2,
      mode: TransportMode.mtr,
      routeNo: 'EAL',
      schedules: const [
        [127, 6 * 60, 24 * 60, 5],
      ],
    );

    // At 12:00 HKT, searching exact 'N263' STILL shows it in RouteSearchTab
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            key: const ValueKey('noon_exact'),
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            initialQuery: 'N263',
            overrideRoutes: [nightBus, noSchedBus, mtr],
            overrideStops: stops,
            overrideStopEtas: const {},
            nowHkProvider: () => DateTime(2026, 12, 2, 12, 0),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('route_search_header_badge')), findsOneWidget);
    expect(find.text('1 條結果'), findsOneWidget);

    // Unfiltered at 12:00: ALL 3 routes (nightBus, noSchedBus, mtr) remain visible
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            key: const ValueKey('noon_all'),
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            overrideRoutes: [nightBus, noSchedBus, mtr],
            overrideStops: stops,
            overrideStopEtas: const {},
            nowHkProvider: () => DateTime(2026, 12, 2, 12, 0),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('3 條結果'), findsOneWidget);
    expect(find.text('N263'), findsOneWidget);
    expect(find.text('258X'), findsOneWidget);
    expect(find.byKey(ValueKey('route_badge_${mtr.idx}')), findsOneWidget);
    expect(find.text('EAL'), findsOneWidget);

    // Real DB hd:1 hidden route check via TransitDatabase.searchRoutes
    final db = TransitDatabase.instance;
    final hiddenIdx = ZoneService.instance.isPrecomputed || db.isLoaded
        ? db.routes.indexWhere((r) => db.isRouteHidden(r.idx))
        : -1;
    if (hiddenIdx >= 0) {
      final hr = db.routes[hiddenIdx];
      expect(
        db.searchRoutes(hr.routeNo).any((r) => r.idx == hr.idx),
        isFalse,
      );
    }
  });

  test('RoutePlanner excludes night-only routes at 12:00, includes them at 23:45/00:20, and always allows routes without iv', () async {
    final db = TransitDatabase.instance;
    await db.ensureLoaded();
    await ZoneService.instance.load();

    final prevStops = db.stops;
    final prevRoutes = db.routes;
    final prevHolidays = db.holidays;
    addTearDown(() {
      db.seedForTest(
        stops: prevStops,
        routes: prevRoutes,
        holidays: prevHolidays,
      );
    });

    const s0 = DbStop(
      idx: 0,
      stopId: 'T_S0',
      nameZh: '測試總站甲',
      nameEn: 'Test A',
      lat: 22.3000,
      lng: 114.1700,
      mask: 1,
    );
    const s1 = DbStop(
      idx: 1,
      stopId: 'T_S1',
      nameZh: '測試總站乙',
      nameEn: 'Test B',
      lat: 22.3150,
      lng: 114.1700,
      mask: 1,
    );
    final nightHeadway = _makeRoute(
      idx: 0,
      opCode: 0,
      mode: TransportMode.kmb,
      routeNo: 'N263',
      schedules: const [
        [127, 23 * 60 + 30, 24 * 60 + 30, 15],
      ],
    );
    final nightExplicitAfterLast = _makeRoute(
      idx: 1,
      opCode: 0,
      mode: TransportMode.kmb,
      routeNo: 'N263S',
      schedules: const [
        [127, 23 * 60 + 20, 23 * 60 + 30, 30, [23 * 60 + 30]],
      ],
    );
    final noSchedule = _makeRoute(
      idx: 2,
      opCode: 0,
      mode: TransportMode.kmb,
      routeNo: '258X',
      schedules: const [],
    );

    final ferryExplicit = _makeRoute(
      idx: 3,
      opCode: 10,
      mode: TransportMode.ferry,
      routeNo: 'FERRY4H',
      schedules: const [
        [127, 16 * 60, 16 * 60, 240, [16 * 60]],
      ],
    );

    db.seedForTest(
      stops: const [s0, s1],
      routes: [nightHeadway, nightExplicitAfterLast, noSchedule, ferryExplicit],
      holidays: const {},
    );

    final origin = TransitPlace(
      id: 'orig',
      nameZh: '測試起點',
      nameEn: 'Origin',
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: 22.3000,
      lng: 114.1700,
    );
    final dest = TransitPlace(
      id: 'dest',
      nameZh: '測試終點',
      nameEn: 'Dest',
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: 22.3150,
      lng: 114.1700,
    );

    // At 12:00 HKT: headway N263 and >180m-away explicit N263S are excluded;
    // empty-iv 258X and explicit ferry 4h away (16:00) stay allowed.
    final noonOpts = await RoutePlanner.planRoutes(
      origin,
      dest,
      departureTimeHk: DateTime(2026, 12, 2, 12, 0),
      avoidHighFareRoutesOverride: false,
      fetchLiveEta: false,
    );
    final noonRouteNos = noonOpts
        .expand((o) => o.legs)
        .where((l) => l.mode != TransportMode.walk)
        .map((l) => l.routeNo)
        .toSet();
    expect(noonRouteNos, containsAll(['258X', 'FERRY4H']));
    expect(noonRouteNos, isNot(contains('N263')));
    expect(noonRouteNos, isNot(contains('N263S')));

    // At 22:30 HKT (60 min <= 180 min before 23:30): explicit N263S is included
    final withinCapOpts = await RoutePlanner.planRoutes(
      origin,
      dest,
      departureTimeHk: DateTime(2026, 12, 2, 22, 30),
      avoidHighFareRoutesOverride: false,
      fetchLiveEta: false,
    );
    expect(
      withinCapOpts
          .expand((o) => o.legs)
          .where((l) => l.mode != TransportMode.walk)
          .map((l) => l.routeNo),
      contains('N263S'),
    );

    // At 23:20 HKT (10-min headway lead grace): N263 is active
    final graceOpts = await RoutePlanner.planRoutes(
      origin,
      dest,
      departureTimeHk: DateTime(2026, 12, 2, 23, 20),
      avoidHighFareRoutesOverride: false,
      fetchLiveEta: false,
    );
    expect(
      graceOpts
          .expand((o) => o.legs)
          .where((l) => l.mode != TransportMode.walk)
          .map((l) => l.routeNo),
      contains('N263'),
    );

    // At 23:35 HKT (5 min after sole explicit N263S 23:30 sailing, inside 10m window):
    // N263 is active, but explicit iv[4] N263S has no remaining departure and gets NO grace.
    final afterExplicitOpts = await RoutePlanner.planRoutes(
      origin,
      dest,
      departureTimeHk: DateTime(2026, 12, 2, 23, 35),
      avoidHighFareRoutesOverride: false,
      fetchLiveEta: false,
    );
    final afterExplicitNos = afterExplicitOpts
        .expand((o) => o.legs)
        .where((l) => l.mode != TransportMode.walk)
        .map((l) => l.routeNo)
        .toSet();
    expect(afterExplicitNos, containsAll(['N263', '258X']));
    expect(afterExplicitNos, isNot(contains('N263S')));

    // At 00:20 HKT (midnight crossing): headway night route N263 and empty-iv 258X are active
    final afterMidnightOpts = await RoutePlanner.planRoutes(
      origin,
      dest,
      departureTimeHk: DateTime(2026, 12, 3, 0, 20),
      avoidHighFareRoutesOverride: false,
      fetchLiveEta: false,
    );
    final afterMidnightNos = afterMidnightOpts
        .expand((o) => o.legs)
        .where((l) => l.mode != TransportMode.walk)
        .map((l) => l.routeNo)
        .toSet();
    expect(afterMidnightNos, containsAll(['N263', '258X']));
  });
}
