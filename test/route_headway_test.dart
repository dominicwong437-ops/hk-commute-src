import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/fare_calculator.dart';
import 'package:hk_transit_app/widgets/route_option_card.dart';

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
}
