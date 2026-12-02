import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_detail_screen.dart';
import 'package:hk_transit_app/screens/route_search_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/fare_calculator.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';
import 'package:hk_transit_app/widgets/route_option_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

DbRoute _routeWithSchedules(List<List<dynamic>> schedules,
    {TransportMode mode = TransportMode.kmb}) {
  return DbRoute(
    idx: 0,
    opCode: mode == TransportMode.ferry ? 10 : 0,
    mode: mode,
    routeNo: mode == TransportMode.ferry ? 'kaito' : '1',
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

  test('hasUnknownFare flags zero-fare non-walk/MTR legs except 34S/7S and avoids cheapest', () {
    final unknownOpt = RouteOption(
      id: 'unk',
      title: '68X',
      totalTimeMin: 15,
      originalAdultFare: 0.0,
      discountedAdultFare: 0.0,
      legs: [
        RouteLeg(
          mode: TransportMode.kmb,
          routeNo: '68X',
          routeDisplay: '九巴 68X',
          fromName: 'A',
          toName: 'B',
          stopsCount: 3,
          durationMin: 15,
          adultFare: 0.0,
          note: '',
        ),
      ],
    );
    final freeShuttleOpt = RouteOption(
      id: 'free',
      title: '34S',
      totalTimeMin: 15,
      originalAdultFare: 0.0,
      discountedAdultFare: 0.0,
      legs: [
        RouteLeg(
          mode: TransportMode.nlb,
          routeNo: '34S',
          routeDisplay: '嶼巴 34S',
          fromName: 'A',
          toName: 'B',
          stopsCount: 3,
          durationMin: 15,
          adultFare: 0.0,
          note: '',
        ),
      ],
    );
    final paidOpt = RouteOption(
      id: 'paid',
      title: '68M',
      totalTimeMin: 20,
      originalAdultFare: 11.1,
      discountedAdultFare: 11.1,
      legs: [
        RouteLeg(
          mode: TransportMode.kmb,
          routeNo: '68M',
          routeDisplay: '九巴 68M',
          fromName: 'A',
          toName: 'B',
          stopsCount: 4,
          durationMin: 20,
          adultFare: 11.1,
          note: '',
        ),
      ],
    );

    expect(unknownOpt.hasUnknownFare, isTrue);
    expect(freeShuttleOpt.hasUnknownFare, isFalse);
    expect(FareCalculator.formatOptionFareLabel(unknownOpt, PassengerType.adult), '車資待定');
    expect(FareCalculator.formatOptionFareLabel(freeShuttleOpt, PassengerType.adult), '\$0.0');

    final ctrl = PlannerController();
    addTearDown(ctrl.dispose);
    final pair = ctrl.cheapestAndFastest([unknownOpt, paidOpt]);
    expect(pair.cheapest?.id, 'paid');
    expect(pair.fastest?.id, 'unk');
  });

  testWidgets('RouteOptionCard shows 車資待定 instead of \$0.0 or partial sum when a leg has unknown fare', (tester) async {
    final opt = RouteOption(
      id: 'partial_unknown',
      title: '1 + 610',
      totalTimeMin: 30,
      originalAdultFare: 5.8,
      discountedAdultFare: 5.8,
      legs: [
        RouteLeg(
          mode: TransportMode.kmb,
          routeNo: '1',
          routeDisplay: '九巴 1',
          fromName: 'A',
          toName: 'B',
          stopsCount: 3,
          durationMin: 15,
          adultFare: 5.8,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.lrt,
          routeNo: '610*',
          routeDisplay: '輕鐵 610*',
          fromName: 'B',
          toName: 'C',
          stopsCount: 3,
          durationMin: 15,
          adultFare: 0.0,
          note: '',
        ),
      ],
    );

    final ctrl = PlannerController();
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteOptionCard(
            route: opt,
            controller: ctrl,
            isCheapest: false,
            isFastest: false,
            onRefreshLiveEta: () {},
            onPickPlaceForPlanner: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('車資待定'), findsOneWidget);
    expect(find.text('\$5.8'), findsNothing);
    expect(find.text('\$0.0'), findsNothing);
  });

  test('nextDepartureMin matches holiday-aware dayMask and iv[4] sorted minutes', () {
    // Tue/Thu (bits 2+4 = 20): 10:00 only (iv[3]=null)
    // Sat (bit 6 = 64): 10:00, 15:00 (iv[3]=300)
    // Sun/PH (bit 0 = 1): 08:15 only
    final kaito = _routeWithSchedules([
      [1, 495, 495, null, [495]],
      [20, 600, 600, null, [600]],
      [64, 600, 900, 300, [600, 900]],
    ], mode: TransportMode.ferry);
    final holidays = {'20260606'}; // Sat treated as PH -> bit 0

    // Regular Sat 2026-06-13: before, exact, between, after
    expect(kaito.nextDepartureMin(DateTime(2026, 6, 13, 9, 50), holidays), 600);
    expect(kaito.nextDepartureMin(DateTime(2026, 6, 13, 10, 0), holidays), 600);
    expect(kaito.nextDepartureMin(DateTime(2026, 6, 13, 10, 1), holidays), 900);
    expect(kaito.nextDepartureMin(DateTime(2026, 6, 13, 15, 1), holidays), isNull);

    // Public holiday falling on Sat 2026-06-06 -> uses bit 0 (08:15 = 495)
    expect(kaito.nextDepartureMin(DateTime(2026, 6, 6, 8, 0), holidays), 495);
    expect(kaito.nextDepartureMin(DateTime(2026, 6, 6, 9, 0), holidays), isNull);

    // Wed 2026-06-10 -> no sailing
    expect(kaito.nextDepartureMin(DateTime(2026, 6, 10, 9, 0), holidays), isNull);
  });

  test('statusAndScheduleBanner shows 下一班 HH:mm or 今日已無班次 without 估算 when iv[4] exists', () {
    final kaito = _routeWithSchedules([
      [20, 600, 600, null, [600]],
      [64, 600, 900, 300, [600, 900]],
    ], mode: TransportMode.ferry);
    const holidays = <String>{};

    final satBefore = kaito.statusAndScheduleBanner(DateTime(2026, 6, 6, 9, 50), holidays);
    expect(satBefore, '服務中 · 10:00–15:00 · 下一班 10:00 · 之後 15:00');
    expect(satBefore, isNot(contains('估算')));

    final satBetween = kaito.statusAndScheduleBanner(DateTime(2026, 6, 6, 12, 0), holidays);
    expect(satBetween, '服務中 · 10:00–15:00 · 下一班 15:00');
    expect(satBetween, isNot(contains('估算')));

    final satAfterLast = kaito.statusAndScheduleBanner(DateTime(2026, 6, 6, 15, 10), holidays);
    expect(satAfterLast, '服務中 · 10:00–15:00 · 今日已無班次');
    expect(satAfterLast, isNot(contains('估算')));

    final tueAfterLast = kaito.statusAndScheduleBanner(DateTime(2026, 6, 2, 10, 10), holidays);
    expect(tueAfterLast, '服務中 · 10:00–15:00 · 今日已無班次');
    expect(tueAfterLast, isNot(contains('估算')));
  });

  testWidgets('RouteOptionCard 360dp 3-ride itinerary (MTR + MTR + ferry) shows route labels without 分鐘 or overflow',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final opt = RouteOption(
      id: '3ride_360',
      title: 'EAL + ISL + Ferry',
      totalTimeMin: 64,
      originalAdultFare: 30.0,
      discountedAdultFare: 30.0,
      legs: [
        RouteLeg(
          mode: TransportMode.mtr,
          routeNo: 'EAL',
          mtrLine: 'EAL',
          routeDisplay: '東鐵綫',
          fromName: '沙田',
          toName: '金鐘',
          stopsCount: 6,
          durationMin: 22,
          rideMin: 19,
          adultFare: 12.0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.mtr,
          routeNo: 'ISL',
          mtrLine: 'ISL',
          routeDisplay: '港島綫',
          fromName: '金鐘',
          toName: '中環',
          stopsCount: 1,
          durationMin: 22,
          rideMin: 19,
          adultFare: 0.0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.ferry,
          routeNo: '中環-長洲',
          routeDisplay: '渡輪 中環-長洲',
          fromName: '中環五號碼頭',
          toName: '長洲渡輪碼頭',
          stopsCount: 1,
          durationMin: 20,
          rideMin: 20,
          adultFare: 18.0,
          note: '',
        ),
      ],
    );

    final ctrl = PlannerController();
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteOptionCard(
            route: opt,
            controller: ctrl,
            isCheapest: false,
            isFastest: false,
            onRefreshLiveEta: () {},
            onPickPlaceForPlanner: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('東鐵綫'), findsOneWidget);
    expect(find.text('港島綫'), findsOneWidget);
    expect(find.text('5號碼頭'), findsOneWidget);
    expect(find.textContaining('19 分鐘'), findsNothing);
    expect(find.textContaining('20 分鐘'), findsNothing);
  });

  test('DbRoute multi-interval day shows time window and between-intervals shows next interval without 估算', () {
    final multi = _routeWithSchedules([
      [62, 360, 540, 30],   // 06:00–09:00 every 30 min
      [62, 541, 1020, 20],  // 09:01–17:00 every 20 min
      [62, 1140, 1425, 25], // 19:00–23:45 every 25 min
      [64, 360, 1425, 18],  // Sat single interval
    ]);
    const hols = <String>{};

    // >1 interval today: 08:00 shows active window 06:00–09:00 約 30 分鐘一班
    expect(
      multi.statusAndScheduleBanner(DateTime(2026, 12, 2, 8, 0), hols),
      '服務中 · 06:00–23:45 · 06:00–09:00 約 30 分鐘一班',
    );
    // 16:00 -> 09:01–17:00 約 20 分鐘一班
    expect(
      multi.headwayOrEstimatedDisplay(DateTime(2026, 12, 2, 16, 0), hols),
      '09:01–17:00 約 20 分鐘一班',
    );
    // 17:30 (between 17:00 and 19:00) -> next interval 19:00–23:45 約 25 分鐘一班, never (估算)
    final gapBanner =
        multi.statusAndScheduleBanner(DateTime(2026, 12, 2, 17, 30), hols);
    expect(gapBanner, '暫停服務 · 06:00–23:45 · 下時段 19:00–23:45 約 25 分鐘一班');
    expect(gapBanner, isNot(contains('估算')));
    // Sat (single interval today) -> no redundant window
    expect(
      multi.statusAndScheduleBanner(DateTime(2026, 12, 5, 10, 0), hols),
      '服務中 · 06:00–23:45 · 約 18 分鐘一班',
    );
  });

  testWidgets('Real DB: KMB & CTB 170 weekday 08:00 vs 16:00 vs Sat/Sun in status line, header card, and planner', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
      await AppPrefs.instance.setEcoDataSaver(true);
      await TransitDatabase.instance.ensureLoaded();
      await ZoneService.instance.load();
    });
    addTearDown(() async {
      await tester.runAsync(() => AppPrefs.instance.setEcoDataSaver(false));
    });
    final db = TransitDatabase.instance;

    final out170 = db.routes.firstWhere(
      (r) =>
          r.routeNo == '170' &&
          r.bound == 'O' &&
          r.serviceType == '1' &&
          r.origZh.contains('沙田'),
    );
    final in170 = db.routes.firstWhere(
      (r) =>
          r.routeNo == '170' &&
          r.bound == 'I' &&
          r.serviceType == '1' &&
          r.origZh.contains('華富'),
    );

    final wed08 = DateTime(2026, 12, 2, 8, 0);
    final wed16 = DateTime(2026, 12, 2, 16, 0);
    final sat10 = DateTime(2026, 12, 5, 10, 0);
    final sun10 = DateTime(2026, 12, 6, 10, 0); // between Sun [360..520] and [730..1425]
    final sun16 = DateTime(2026, 12, 6, 16, 0);

    // Outbound 170: weekday 08:00 = 07:30-15:00 30m, 16:00 = 15:00-17:05 25m, Sat 10:00 = 09:40-10:30 25m,
    // Sun 10:00 between intervals -> 下時段 12:10–12:35 約 25 分鐘一班 (no 估算)
    expect(
      out170.headwayOrEstimatedDisplay(wed08, db.holidays),
      '07:30–15:00 約 30 分鐘一班',
    );
    expect(
      out170.headwayOrEstimatedDisplay(wed16, db.holidays),
      '15:00–17:05 約 25 分鐘一班',
    );
    expect(
      out170.headwayOrEstimatedDisplay(sat10, db.holidays),
      '09:40–10:30 約 25 分鐘一班',
    );
    expect(
      out170.headwayOrEstimatedDisplay(sun10, db.holidays),
      '下時段 12:10–12:35 約 25 分鐘一班',
    );
    expect(
      out170.headwayOrEstimatedDisplay(sun16, db.holidays),
      '12:35–17:35 約 20 分鐘一班',
    );
    expect(out170.statusAndScheduleBanner(sun10, db.holidays), isNot(contains('估算')));

    // Inbound 170: Sun 10:00 in 07:40–10:20 約 20 分鐘一班; Sun 16:00 between -> 下時段 18:50–19:10 約 20 分鐘一班
    expect(
      in170.headwayOrEstimatedDisplay(sun10, db.holidays),
      '07:40–10:20 約 20 分鐘一班',
    );
    expect(
      in170.headwayOrEstimatedDisplay(sun16, db.holidays),
      '下時段 18:50–19:10 約 20 分鐘一班',
    );

    // KMB 39M preserves distinct time-of-day headway bands (never collapsed to all-day 5m)
    final r39m = db.routes.firstWhere(
      (r) => r.opCode == 0 && r.routeNo == '39M' && r.serviceType == '1',
    );
    expect(
      r39m.headwayOrEstimatedDisplay(DateTime(2026, 12, 2, 7, 2), db.holidays),
      '07:00–07:05 約 5 分鐘一班',
    );
    expect(
      r39m.headwayOrEstimatedDisplay(DateTime(2026, 12, 2, 10, 0), db.holidays),
      '09:29–13:05 約 12 分鐘一班',
    );
    expect(
      r39m.headwayOrEstimatedDisplay(DateTime(2026, 12, 2, 23, 30), db.holidays),
      '23:20–00:40 約 20 分鐘一班',
    );

    // Mixed explicit + frequency route (e.g. KMB 11C Sun 05:30 fixed + 05:50+ freq)
    final mixed = _routeWithSchedules([
      [1, 330, 330, null, [330]],
      [1, 350, 560, 30],
    ]);
    expect(mixed.hasExplicitDeparturesAt(DateTime(2026, 12, 6, 5, 20), db.holidays), isTrue);
    expect(mixed.hasExplicitDeparturesAt(DateTime(2026, 12, 6, 8, 0), db.holidays), isFalse);
    expect(
      mixed.statusAndScheduleBanner(DateTime(2026, 12, 6, 8, 0), db.holidays),
      '服務中 · 05:30–09:20 · 05:50–09:20 約 30 分鐘一班',
    );

    // Verify RoutePlanner leg headwayHint on 170 uses real intervals cleanly
    final shaTinStop = db.stops[out170.stopIndices.first];
    final wahFuStop = db.stops[out170.stopIndices.last];
    final shaTinPlace = TransitPlace(
      id: 'st_170',
      nameZh: shaTinStop.nameZh,
      nameEn: shaTinStop.nameEn,
      category: PlaceCategory.busStop,
      subtitle: '',
      lat: shaTinStop.lat,
      lng: shaTinStop.lng,
    );
    final wahFuPlace = TransitPlace(
      id: 'wf_170',
      nameZh: wahFuStop.nameZh,
      nameEn: wahFuStop.nameEn,
      category: PlaceCategory.busStop,
      subtitle: '',
      lat: wahFuStop.lat,
      lng: wahFuStop.lng,
    );

    final optsSat = await tester.runAsync(
      () => RoutePlanner.planRoutes(
        shaTinPlace,
        wahFuPlace,
        departureTimeHk: sat10,
        fetchLiveEta: false,
      ),
    );
    final sat170Leg = optsSat!
        .expand((o) => o.legs)
        .firstWhere((l) => l.routeNo == '170');
    expect(sat170Leg.headwayHint, '09:40–10:30 約 25 分鐘一班');

    final optsSun16 = await tester.runAsync(
      () => RoutePlanner.planRoutes(
        shaTinPlace,
        wahFuPlace,
        departureTimeHk: sun16,
        fetchLiveEta: false,
      ),
    );
    final sun170Leg = optsSun16!
        .expand((o) => o.legs)
        .firstWhere((l) => l.routeNo == '170');
    expect(sun170Leg.headwayHint, '12:35–17:35 約 20 分鐘一班');

    // Verify RouteDetailScreen injectable clock renders exact status banner
    await tester.pumpWidget(
      MaterialApp(
        home: RouteDetailScreen(
          route: out170,
          nowHkProvider: () => sat10,
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('route_detail_header_status')),
      findsOneWidget,
    );
    expect(find.textContaining('09:40–10:30 約 25 分鐘一班'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: RouteDetailScreen(
          route: out170,
          nowHkProvider: () => sun10,
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('下時段 12:10–12:35 約 25 分鐘一班'), findsOneWidget);

    // Verify RouteSearchTab header card updates via TransitDatabase.clockOverrideForTesting
    addTearDown(() => TransitDatabase.clockOverrideForTesting = null);
    TransitDatabase.clockOverrideForTesting = () => sun16;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: (_, __) {},
            initialQuery: '170',
            overrideRoutes: [out170],
            overrideStops: db.stops,
            overrideStopEtas: const {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('170').first);
    await tester.pump();
    expect(find.textContaining('12:35–17:35 約 20 分鐘一班'), findsOneWidget);
  });
}
