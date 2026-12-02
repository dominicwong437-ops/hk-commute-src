import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/ferry_fare_service.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/widgets/route_leg_timeline.dart';
import 'package:hk_transit_app/widgets/route_option_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final mondayMorning = DateTime(2026, 6, 1, 9, 0); // Monday

  setUpAll(() async {
    FerryFareService.instance.resetForTesting();
    await FerryFareService.instance.ensureLoaded();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlannerInputPersistence.instance.resetForTesting();
  });

  RouteOption buildCentralCheungChauOption({
    String id = 'cc_ferry_o',
    String routeNo = '民光街中環五-新興海傍街長',
    String bound = 'O',
  }) {
    return RouteOption(
      id: id,
      title: '中環五號碼頭 - 長洲',
      totalTimeMin: 65,
      originalAdultFare: 16.7,
      discountedAdultFare: 16.7,
      legs: [
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: '步行',
          routeDisplay: '步行',
          fromName: '中環',
          toName: '中環五號碼頭',
          stopsCount: 0,
          durationMin: 5,
          walkMin: 5,
          adultFare: 0.0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.ferry,
          routeNo: routeNo,
          routeDisplay: '中環 - 長洲',
          bound: bound,
          fromName: '中環五號碼頭',
          toName: '長洲碼頭',
          stopsCount: 2,
          durationMin: 60,
          rideMin: 60,
          estimatedWaitMin: 0,
          adultFare: 16.7,
          note: '',
        ),
      ],
    );
  }

  RouteOption buildCentralTstOption({String id = 'sf_central'}) {
    return RouteOption(
      id: id,
      title: '中環線',
      totalTimeMin: 10,
      originalAdultFare: 4.0,
      discountedAdultFare: 4.0,
      legs: [
        RouteLeg(
          mode: TransportMode.starFerry,
          routeNo: '中環線',
          routeDisplay: '中環線',
          bound: 'O',
          fromName: '中環天星碼頭',
          toName: '尖沙咀天星碼頭',
          stopsCount: 2,
          durationMin: 10,
          rideMin: 10,
          estimatedWaitMin: 0,
          adultFare: 4.0,
          note: '',
        ),
      ],
    );
  }

  RouteOption buildTuenMunTaiOOption({String id = 'tm_taio'}) {
    return RouteOption(
      id: id,
      title: '屯門 - 大澳',
      totalTimeMin: 60,
      originalAdultFare: 25.0,
      discountedAdultFare: 25.0,
      legs: [
        RouteLeg(
          mode: TransportMode.ferry,
          routeNo: '屯門Ｄ泊位-大嶼山大澳海',
          routeDisplay: '屯門 - 大澳',
          bound: 'O',
          fromName: '屯門',
          toName: '大澳',
          stopsCount: 4,
          durationMin: 60,
          rideMin: 60,
          estimatedWaitMin: 0,
          adultFare: 25.0,
          note: '',
        ),
      ],
    );
  }

  RouteOption buildAlternativeOption({
    required String id,
    required int durationMin,
    required double fare,
  }) {
    return RouteOption(
      id: id,
      title: '替代路線 $id',
      totalTimeMin: durationMin,
      originalAdultFare: fare,
      discountedAdultFare: fare,
      legs: [
        RouteLeg(
          mode: TransportMode.kmb,
          routeNo: '999',
          routeDisplay: '999',
          bound: 'O',
          fromName: 'A',
          toName: 'B',
          stopsCount: 5,
          durationMin: durationMin,
          rideMin: durationMin,
          estimatedWaitMin: 0,
          adultFare: fare,
          note: '',
        ),
      ],
    );
  }

  test('Real asset: Central-Cheung Chau (_O & _I) sort fastest -> Fast (40m), sort cheapest -> Ordinary (60m)', () {
    for (final dir in [
      (id: 'cc_o', routeNo: '民光街中環五-新興海傍街長', bound: 'O'),
      (id: 'cc_i', routeNo: '新興海傍街長-民光街中環五', bound: 'I'),
    ]) {
      final controller = PlannerController();
      controller.customDepartureHk = mondayMorning;
      final opt = buildCentralCheungChauOption(
        id: dir.id,
        routeNo: dir.routeNo,
        bound: dir.bound,
      );
      final ferryLeg = opt.legs[1];
      controller.routes = [opt];

      // Sort fastest -> Fast (40m ferry + 5m walk = 45m -> 09:45, $32.9)
      controller.sortBy = 'fastest';
      controller.recomputeRouteOrder();
      expect(controller.ferryClassForLeg(opt.id, ferryLeg), 'Fast');
      expect(controller.effectiveTimeMin(opt), 45);
      expect(
        PlannerController.formatArrivalTime(mondayMorning, controller.effectiveTimeMin(opt)),
        '09:45',
      );
      expect(controller.fareFor(opt), closeTo(32.9, 0.01));

      // Sort cheapest -> Ordinary (60m ferry + 5m walk = 65m -> 10:05, $16.7)
      controller.sortBy = 'cheapest';
      controller.recomputeRouteOrder();
      expect(controller.ferryClassForLeg(opt.id, ferryLeg), 'Ordinary');
      expect(controller.effectiveTimeMin(opt), 65);
      expect(
        PlannerController.formatArrivalTime(mondayMorning, controller.effectiveTimeMin(opt)),
        '10:05',
      );
      expect(controller.fareFor(opt), closeTo(16.7, 0.01));

      controller.dispose();
    }
  });

  test('Real asset: Chip tap Fast / Ordinary / Deluxe updates duration, total, arrival, fare', () {
    final controller = PlannerController();
    controller.customDepartureHk = mondayMorning;
    final opt = buildCentralCheungChauOption();
    final ferryLeg = opt.legs[1];
    controller.routes = [opt];
    controller.sortBy = 'less_walk';

    // Default Ordinary
    expect(controller.ferryClassForLeg(opt.id, ferryLeg), 'Ordinary');
    expect(controller.effectiveTimeMin(opt), 65);
    expect(PlannerController.formatArrivalTime(mondayMorning, 65), '10:05');
    expect(controller.fareFor(opt), closeTo(16.7, 0.01));

    // Tap Fast -> 40m + 5m = 45m, 09:45, $32.9
    controller.setFerryClass(opt.id, ferryLeg, 'Fast');
    expect(controller.effectiveTimeMin(opt), 45);
    expect(
      PlannerController.formatArrivalTime(mondayMorning, controller.effectiveTimeMin(opt)),
      '09:45',
    );
    expect(controller.fareFor(opt), closeTo(32.9, 0.01));

    // Tap Deluxe -> 60m + 5m = 65m, 10:05, $26.1
    controller.setFerryClass(opt.id, ferryLeg, 'Deluxe');
    expect(controller.effectiveTimeMin(opt), 65);
    expect(
      PlannerController.formatArrivalTime(mondayMorning, controller.effectiveTimeMin(opt)),
      '10:05',
    );
    expect(controller.fareFor(opt), closeTo(26.1, 0.01));

    // Tap Ordinary -> 60m + 5m = 65m, 10:05, $16.7
    controller.setFerryClass(opt.id, ferryLeg, 'Ordinary');
    expect(controller.effectiveTimeMin(opt), 65);
    expect(controller.fareFor(opt), closeTo(16.7, 0.01));

    controller.dispose();
  });

  test('Real asset: Central-TST (no per-class time split) -> Lower Deck in all sort modes', () {
    final controller = PlannerController();
    controller.customDepartureHk = mondayMorning;
    final opt = buildCentralTstOption();
    final sfLeg = opt.legs[0];
    controller.routes = [opt];

    for (final mode in ['fastest', 'cheapest', 'walk', 'transfers']) {
      controller.sortBy = mode;
      controller.recomputeRouteOrder();
      expect(controller.ferryClassForLeg(opt.id, sfLeg), 'Lower Deck');
      expect(controller.effectiveTimeMin(opt), 10);
      expect(controller.fareFor(opt), closeTo(4.0, 0.01));
    }

    controller.dispose();
  });

  test('Real asset: Tuen Mun-Tai O (_O & _I) sort fastest -> Fast (53m), sort cheapest -> Ordinary (87m), chip tap updates', () {
    for (final dir in [
      (id: 'tm_o', routeNo: '屯門Ｄ泊位-大嶼山大澳海', bound: 'O'),
      (id: 'tm_i', routeNo: '大嶼山大澳海-屯門Ｄ泊位', bound: 'I'),
    ]) {
      final controller = PlannerController();
      controller.customDepartureHk = mondayMorning;
      final opt = RouteOption(
        id: dir.id,
        title: '屯門 - 大澳',
        totalTimeMin: 87,
        originalAdultFare: 25.8,
        discountedAdultFare: 25.8,
        legs: [
          RouteLeg(
            mode: TransportMode.ferry,
            routeNo: dir.routeNo,
            routeDisplay: '屯門 - 大澳',
            bound: dir.bound,
            fromName: '屯門',
            toName: '大澳',
            stopsCount: 4,
            durationMin: 87,
            rideMin: 87,
            estimatedWaitMin: 0,
            adultFare: 25.8,
            note: '',
          ),
        ],
      );
      final leg = opt.legs[0];
      controller.routes = [opt];

      // Sort fastest -> Fast (53m, 09:53, $32.2)
      controller.sortBy = 'fastest';
      controller.recomputeRouteOrder();
      expect(controller.ferryClassForLeg(opt.id, leg), 'Fast');
      expect(controller.effectiveTimeMin(opt), 53);
      expect(
        PlannerController.formatArrivalTime(mondayMorning, controller.effectiveTimeMin(opt)),
        '09:53',
      );
      expect(controller.fareFor(opt), closeTo(32.2, 0.01));

      // Sort cheapest -> Ordinary (87m, 10:27, $25.8)
      controller.sortBy = 'cheapest';
      controller.recomputeRouteOrder();
      expect(controller.ferryClassForLeg(opt.id, leg), 'Ordinary');
      expect(controller.effectiveTimeMin(opt), 87);
      expect(
        PlannerController.formatArrivalTime(mondayMorning, controller.effectiveTimeMin(opt)),
        '10:27',
      );
      expect(controller.fareFor(opt), closeTo(25.8, 0.01));

      // Switch to less_walk -> chip tap Fast updates duration, total, arrival, fare
      controller.setSortBy('less_walk');
      controller.setFerryClass(opt.id, leg, 'Fast');
      expect(controller.effectiveTimeMin(opt), 53);
      expect(
        PlannerController.formatArrivalTime(mondayMorning, controller.effectiveTimeMin(opt)),
        '09:53',
      );
      expect(controller.fareFor(opt), closeTo(32.2, 0.01));

      controller.dispose();
    }
  });

  test('Task 38: Chip picks clear on sort change, departure change, and new search', () async {
    final controller = PlannerController();
    controller.setCustomDeparture(mondayMorning);
    final opt = buildTuenMunTaiOOption(id: 'tm_o');
    final leg = opt.legs[0];
    controller.routes = [opt];

    // 1) Start under less_walk -> default Ordinary; tap Fast -> overrides to Fast
    controller.setSortBy('less_walk');
    expect(controller.ferryClassForLeg(opt.id, leg), 'Ordinary');
    controller.setFerryClass(opt.id, leg, 'Fast');
    expect(controller.ferryClassForLeg(opt.id, leg), 'Fast');

    // 2) Change sort to transfers (少轉車) -> clears pick, default Ordinary (lowest fare)
    controller.setSortBy('transfers');
    expect(controller.selectedFerryClasses, isEmpty);
    expect(controller.ferryClassForLeg(opt.id, leg), 'Ordinary');

    // 3) Change sort to fastest -> default Fast (only Fast available)
    controller.setSortBy('fastest');
    expect(controller.ferryClassForLeg(opt.id, leg), 'Fast');

    // 4) Switch to less_walk, tap Fast -> change departure time -> clears pick -> default Ordinary
    controller.setSortBy('less_walk');
    controller.setFerryClass(opt.id, leg, 'Fast');
    expect(controller.ferryClassForLeg(opt.id, leg), 'Fast');
    controller.setCustomDeparture(DateTime(2026, 6, 7, 22, 33)); // Sunday
    expect(controller.selectedFerryClasses, isEmpty);
    expect(controller.ferryClassForLeg(opt.id, leg), 'Ordinary');

    // 5) Tap Fast -> run new search (planRoutes) -> clears pick -> default Ordinary
    controller.setFerryClass(opt.id, leg, 'Fast');
    expect(controller.ferryClassForLeg(opt.id, leg), 'Fast');
    controller.origin = const TransitPlace(
      id: 'tm_pier',
      nameZh: '屯門碼頭',
      nameEn: 'Tuen Mun Ferry Pier',
      lat: 22.372,
      lng: 113.966,
      category: PlaceCategory.landmark,
      subtitle: '',
    );
    controller.dest = const TransitPlace(
      id: 'taio',
      nameZh: '大澳',
      nameEn: 'Tai O',
      lat: 22.254,
      lng: 113.861,
      category: PlaceCategory.landmark,
      subtitle: '',
    );
    await controller.planRoutes();
    expect(controller.selectedFerryClasses, isEmpty);
    expect(controller.ferryClassForLeg(opt.id, leg), 'Ordinary');

    controller.dispose();
  });

  testWidgets('Task 38: RouteOptionCard leg row shows ride time only (53/87m) and total = walk + wait + ride (76/110m)', (tester) async {
    final controller = PlannerController();
    controller.setCustomDeparture(DateTime(2026, 6, 1, 22, 31)); // Mon 22:31
    controller.setSortBy('less_walk');

    // 11m walk + 12m wait + 87m base ride (53m Fast) -> total 110m Ordinary / 76m Fast
    final tmOpt = RouteOption(
      id: 'tm_taio_widget',
      title: '屯門 - 大澳',
      totalTimeMin: 110,
      originalAdultFare: 25.8,
      discountedAdultFare: 25.8,
      legs: [
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: '步行',
          routeDisplay: '步行',
          fromName: '屯門碼頭',
          toName: '屯門Ｄ泊位',
          stopsCount: 0,
          durationMin: 11,
          walkMin: 11,
          adultFare: 0.0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.ferry,
          routeNo: '屯門Ｄ泊位-大嶼山大澳海',
          routeDisplay: '屯門 - 大澳',
          bound: 'O',
          fromName: '屯門Ｄ泊位',
          toName: '大澳',
          stopsCount: 4,
          durationMin: 99, // ride 87 + wait 12
          rideMin: 87,
          estimatedWaitMin: 12,
          adultFare: 25.8,
          note: '',
        ),
      ],
    );
    controller.routes = [tmOpt];
    controller.expandedIds.add(tmOpt.id);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: controller,
              builder: (_, __) => RouteOptionCard(
                route: tmOpt,
                controller: controller,
                isCheapest: false,
                isFastest: true,
                onRefreshLiveEta: () {},
                onPickPlaceForPlanner: (_, __) {},
              ),
            ),
          ),
        ),
      ),
    );

    // Under less_walk: Ordinary default -> leg row shows 約 87 分鐘 (NOT 約 99 分鐘), total = 110 分鐘
    expect(find.text('約 87 分鐘'), findsOneWidget);
    expect(find.text('約 99 分鐘'), findsNothing);
    expect(find.textContaining('110 分鐘'), findsOneWidget);
    expect(find.textContaining('00:21'), findsWidgets); // 22:31 + 110m = 翌日 00:21
    expect(find.textContaining('25.8'), findsWidgets);

    // Tap 高速船 -> leg row shows 約 53 分鐘 (NOT 約 65 分鐘), total = 76 分鐘
    await tester.tap(find.text('高速船'));
    await tester.pump();
    expect(find.text('約 53 分鐘'), findsOneWidget);
    expect(find.text('約 65 分鐘'), findsNothing);
    expect(find.textContaining('76 分鐘'), findsOneWidget);
    expect(find.textContaining('23:47'), findsWidgets); // 22:31 + 76m = 23:47
    expect(find.textContaining('32.2'), findsWidgets);

    await tester.pump(const Duration(milliseconds: 350));
    controller.dispose();
  });

  test('Real asset: Ranking by fastest/cheapest is class-independent and does not flip on chip tap', () {
    final controller = PlannerController();
    controller.customDepartureHk = mondayMorning;
    final ferryOpt = buildCentralCheungChauOption(id: 'cc_ferry');
    // Alternative: 50 min, $20.0
    // Ferry Fast is 45 min (< 50), Ferry Ordinary is 65 min (> 50)
    // Ferry Ordinary is $16.7 (< 20), Ferry Fast is $32.9 (> 20)
    final altOpt = buildAlternativeOption(id: 'alt_bus', durationMin: 50, fare: 20.0);
    controller.routes = [altOpt, ferryOpt];

    controller.sortBy = 'fastest';
    controller.setFerryClass(ferryOpt.id, ferryOpt.legs[1], 'Ordinary');
    controller.recomputeRouteOrder();
    expect(controller.getFilteredSortedRoutes().first.id, 'cc_ferry');
    expect(controller.cheapestAndFastest(controller.routes).fastest?.id, 'cc_ferry');

    controller.sortBy = 'cheapest';
    controller.setFerryClass(ferryOpt.id, ferryOpt.legs[1], 'Fast');
    controller.recomputeRouteOrder();
    expect(controller.getFilteredSortedRoutes().first.id, 'cc_ferry');
    expect(controller.cheapestAndFastest(controller.routes).cheapest?.id, 'cc_ferry');

    controller.dispose();
  });

  testWidgets(
      'IFC -> Cheung Chau ferry leg header two-line layout at 360px width textScaler 1.3',
      (tester) async {
    await tester.runAsync(() => TransitDatabase.instance.ensureLoaded());
    final db = TransitDatabase.instance;
    final ferryRoute = db.routes.firstWhere(
      (r) =>
          r.mode == TransportMode.ferry &&
          r.origZh.contains('中環') &&
          r.destZh.contains('長洲'),
    );

    final opt = RouteOption(
      id: 'ifc_cc',
      title: 'IFC → 長洲',
      totalTimeMin: 68,
      originalAdultFare: 16.7,
      discountedAdultFare: 16.7,
      legs: [
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: '步行',
          routeDisplay: '步行',
          fromName: '國際金融中心 (IFC)',
          toName: '中環五號碼頭',
          stopsCount: 0,
          durationMin: 8,
          walkMin: 8,
          adultFare: 0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.ferry,
          routeIdx: ferryRoute.idx,
          routeNo: ferryRoute.routeNo,
          routeDisplay: '中環 - 長洲',
          bound: ferryRoute.bound,
          fromName: '民光街中環五號碼頭',
          toName: '新興海傍街長洲渡輪碼頭',
          stopsCount: 2,
          durationMin: 60,
          rideMin: 60,
          estimatedWaitMin: 0,
          adultFare: 16.7,
          note: '',
        ),
      ],
    );

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.3),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: RouteLegTimeline(
              route: opt,
              passengerType: PassengerType.adult,
              paymentMethod: PaymentMethod.octopus,
              depTime: mondayMorning,
              isCustomDeparture: false,
              etaChecked: false,
              totalDiscount: 0,
              walkBeforeFirstTransit: 8,
              firstLegMatch: null,
              userGpsLocation: null,
              onPickPlaceForPlanner: (_, _) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    // Line 1: non-shrinking mode badge + line name + unified boat type
    expect(find.text('5號碼頭'), findsOneWidget);
    expect(find.text('長洲線'), findsOneWidget);
    expect(find.textContaining('普通渡輪'), findsOneWidget);
    // Line 2: direction + minutes (never dropped)
    expect(find.textContaining('往'), findsWidgets);
    expect(find.text('往新興海傍街長洲渡輪碼頭 · 約 60 分鐘'), findsOneWidget);
    expect(find.text('2 站 ›'), findsOneWidget);
    // Walk icon used consistently (no dashed custom paint)
    expect(find.byIcon(Icons.directions_walk), findsOneWidget);
  });
}
