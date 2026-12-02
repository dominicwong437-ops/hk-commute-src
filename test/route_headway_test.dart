import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/fare_calculator.dart';
import 'package:hk_transit_app/widgets/route_option_card.dart';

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
    expect(satBefore, '服務中 · 10:00–15:00 · 下一班 10:00');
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
}
