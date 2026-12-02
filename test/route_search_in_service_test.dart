import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hk_transit_app/l10n/app_strings.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_search_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/ferry_fare_service.dart';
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

  testWidgets('RouteSearchTab hides out-of-service exact searches with fake clock and shows empty message', (tester) async {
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

    // At 12:00 HKT, searching exact 'N263' hides it and displays 目前沒有服務中的路線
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
    expect(find.byKey(ValueKey('route_badge_${nightBus.idx}')), findsNothing);
    expect(find.byKey(const ValueKey('route_search_header_title')), findsNothing);
    expect(find.text(AppStrings.emptyInServiceSearchRoutes), findsOneWidget);

    // At 23:45 HKT, N263 is shown
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            key: const ValueKey('night_exact'),
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            initialQuery: 'N263',
            overrideRoutes: [nightBus, noSchedBus, mtr],
            overrideStops: stops,
            overrideStopEtas: const {},
            nowHkProvider: () => DateTime(2026, 12, 2, 23, 45),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('route_search_header_badge')), findsOneWidget);
    expect(find.text(AppStrings.emptyInServiceSearchRoutes), findsNothing);

    // Unfiltered at 12:00: noSchedBus + mtr shown, nightBus hidden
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
    expect(find.text('2 條結果'), findsOneWidget);
    expect(find.text('258X'), findsOneWidget);
    expect(find.byKey(ValueKey('route_badge_${mtr.idx}')), findsOneWidget);
    expect(find.text('EAL'), findsOneWidget);
    expect(find.byKey(ValueKey('route_badge_${nightBus.idx}')), findsNothing);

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
}
