import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_detail_screen.dart';
import 'package:hk_transit_app/screens/route_search_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/ferry_fare_service.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';
import 'package:hk_transit_app/widgets/route_leg_timeline.dart';
import 'package:hk_transit_app/widgets/route_option_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final monday = DateTime(2026, 6, 1, 9, 0);
  final sunday = DateTime(2026, 6, 7, 9, 0);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PlannerInputPersistence.instance.resetForTesting();
    FerryFareService.instance.resetForTesting();
    await FerryFareService.instance.ensureLoaded();
  });

  tearDown(() {
    FerryFareService.instance.resetForTesting();
  });

  Widget wrapCard(PlannerController controller, RouteOption opt) {
    return MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ListenableBuilder(
            listenable: controller,
            builder: (_, __) => RouteOptionCard(
              route: opt,
              controller: controller,
              isCheapest: false,
              isFastest: false,
              onRefreshLiveEta: () {},
              onPickPlaceForPlanner: (_, __) {},
            ),
          ),
        ),
      ),
    );
  }

  RouteOption buildTuenMunTaiO() => RouteOption(
        id: 'tm_o',
        title: '屯門 - 大澳',
        totalTimeMin: 87,
        originalAdultFare: 25.8,
        discountedAdultFare: 25.8,
        legs: [
          RouteLeg(
            mode: TransportMode.ferry,
            routeNo: '屯門Ｄ泊位-大嶼山大澳海',
            routeDisplay: '屯門 - 大澳',
            bound: 'O',
            fromName: '屯門Ｄ泊位',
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

  RouteOption buildCentralCheungChau() => RouteOption(
        id: 'cc_o',
        title: '中環 - 長洲',
        totalTimeMin: 60,
        originalAdultFare: 16.7,
        discountedAdultFare: 16.7,
        legs: [
          RouteLeg(
            mode: TransportMode.ferry,
            routeNo: '民光街中環五-新興海傍街長',
            routeDisplay: '中環 - 長洲',
            bound: 'O',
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

  RouteOption buildCentralTst() => RouteOption(
        id: 'sf_o',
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

  testWidgets('1) Tuen Mun-Tai O: fastest -> only Fast (53m, no chips); cheapest -> only Ordinary (87m, no chips); transfers -> both chips', (tester) async {
    final controller = PlannerController();
    controller.setCustomDeparture(monday);
    final opt = buildTuenMunTaiO();
    controller.routes = [opt];
    controller.expandedIds.add(opt.id);

    controller.setSortBy('fastest');
    await tester.pumpWidget(wrapCard(controller, opt));
    expect(find.byType(FerryClassButton), findsNothing);
    expect(find.text('高速船・平日'), findsOneWidget);
    expect(find.text('約 53 分鐘'), findsOneWidget);
    expect(controller.effectiveTimeMin(opt), 53);

    controller.setSortBy('cheapest');
    await tester.pump();
    expect(find.byType(FerryClassButton), findsNothing);
    expect(find.text('普通位・平日'), findsOneWidget);
    expect(find.text('約 87 分鐘'), findsOneWidget);
    expect(controller.effectiveTimeMin(opt), 87);

    controller.setSortBy('transfers');
    await tester.pump();
    expect(find.byType(FerryClassButton), findsNWidgets(2));
    expect(controller.ferryClassForLeg(opt.id, opt.legs[0]), 'Ordinary');

    await tester.pump(const Duration(milliseconds: 350));
    controller.dispose();
  });

  testWidgets('2) Central-Cheung Chau: fastest -> only Fast (40m); cheapest -> only Ordinary (16.7 Mon, 24.8 Sun); less_walk -> 3 chips', (tester) async {
    final controller = PlannerController();
    controller.setCustomDeparture(monday);
    final opt = buildCentralCheungChau();
    controller.routes = [opt];
    controller.expandedIds.add(opt.id);

    controller.setSortBy('fastest');
    await tester.pumpWidget(wrapCard(controller, opt));
    expect(find.byType(FerryClassButton), findsNothing);
    expect(find.text('高速船・平日'), findsOneWidget);
    expect(find.text('約 40 分鐘'), findsOneWidget);
    expect(controller.effectiveTimeMin(opt), 40);

    controller.setSortBy('cheapest');
    await tester.pump();
    expect(find.byType(FerryClassButton), findsNothing);
    expect(find.text('普通位・平日'), findsOneWidget);
    expect(controller.fareFor(opt), closeTo(16.7, 0.01));

    controller.setCustomDeparture(sunday);
    await tester.pump();
    expect(find.byType(FerryClassButton), findsNothing);
    expect(controller.fareFor(opt), closeTo(24.8, 0.01));

    controller.setCustomDeparture(monday);
    controller.setSortBy('less_walk');
    await tester.pump();
    expect(find.byType(FerryClassButton), findsNWidgets(3));
    expect(find.text('普通位'), findsOneWidget);
    expect(find.text('豪華位'), findsOneWidget);
    expect(find.text('高速船'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 350));
    controller.dispose();
  });

  testWidgets('3) Central-TST Star Ferry: fastest -> Upper+Lower chips, default Lower Deck; cheapest -> only Lower Deck; transfers -> Upper/Lower chips', (tester) async {
    final controller = PlannerController();
    // Task 39b check: default sort mode on start
    expect(controller.sortBy, 'less_walk');

    controller.setCustomDeparture(monday);
    final opt = buildCentralTst();
    controller.routes = [opt];

    // Under fastest: Upper & Lower have equal journeyMin -> both chips shown, default Lower Deck ($4.0)
    controller.setSortBy('fastest');
    await tester.pumpWidget(wrapCard(controller, opt));
    expect(find.byType(FerryClassButton), findsNWidgets(2));
    expect(find.text('上層'), findsOneWidget);
    expect(find.text('下層'), findsOneWidget);
    expect(find.text('下層・平日'), findsOneWidget);
    expect(controller.ferryClassForLeg(opt.id, opt.legs[0]), 'Lower Deck');
    expect(controller.fareFor(opt), closeTo(4.0, 0.01));

    // Under cheapest: Lower ($4.0) < Upper ($5.0) -> only Lower Deck, no chips
    controller.setSortBy('cheapest');
    await tester.pump();
    expect(find.byType(FerryClassButton), findsNothing);
    expect(find.text('下層・平日'), findsOneWidget);
    expect(controller.fareFor(opt), closeTo(4.0, 0.01));

    // Under transfers: both chips shown, default Lower Deck
    controller.setSortBy('transfers');
    await tester.pump();
    expect(find.byType(FerryClassButton), findsNWidgets(2));
    expect(find.text('上層'), findsOneWidget);
    expect(find.text('下層'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 350));
    controller.dispose();
  });

  testWidgets('4) Route without journeyMin under fastest -> all chips available, default lowest fare', (tester) async {
    FerryFareService.instance.loadForTesting({
      '10_TEST_NO_TIME_O': const [
        FerryFareClass(name: 'Fast', dayType: 'daily', adult: 30.0),
        FerryFareClass(name: 'Ordinary', dayType: 'daily', adult: 15.0),
      ],
    });

    final controller = PlannerController();
    controller.setCustomDeparture(monday);
    final opt = RouteOption(
      id: 'no_time',
      title: 'Test Ferry',
      totalTimeMin: 45,
      originalAdultFare: 15.0,
      discountedAdultFare: 15.0,
      legs: [
        RouteLeg(
          mode: TransportMode.ferry,
          routeNo: 'TEST_NO_TIME',
          routeDisplay: 'Test Ferry',
          bound: 'O',
          fromName: 'A',
          toName: 'B',
          stopsCount: 2,
          durationMin: 45,
          rideMin: 45,
          estimatedWaitMin: 0,
          adultFare: 15.0,
          note: '',
        ),
      ],
    );
    controller.routes = [opt];
    controller.setSortBy('fastest');

    await tester.pumpWidget(wrapCard(controller, opt));
    expect(find.byType(FerryClassButton), findsNWidgets(2));
    expect(controller.ferryClassForLeg(opt.id, opt.legs[0]), 'Ordinary');

    await tester.pump(const Duration(milliseconds: 350));
    controller.dispose();
  });

  testWidgets('5) Switching sort mode updates available chips and default without re-search', (tester) async {
    final controller = PlannerController();
    controller.setCustomDeparture(monday);
    final opt = buildTuenMunTaiO();
    controller.routes = [opt];

    controller.setSortBy('less_walk');
    await tester.pumpWidget(wrapCard(controller, opt));
    expect(find.byType(FerryClassButton), findsNWidgets(2));
    expect(controller.ferryClassForLeg(opt.id, opt.legs[0]), 'Ordinary');

    // Switch to fastest without re-search -> immediately Fast, no chips
    controller.setSortBy('fastest');
    await tester.pump();
    expect(find.byType(FerryClassButton), findsNothing);
    expect(controller.ferryClassForLeg(opt.id, opt.legs[0]), 'Fast');

    // Switch back to less_walk without re-search -> immediately 2 chips, default Ordinary
    controller.setSortBy('less_walk');
    await tester.pump();
    expect(find.byType(FerryClassButton), findsNWidgets(2));
    expect(controller.ferryClassForLeg(opt.id, opt.legs[0]), 'Ordinary');

    await tester.pump(const Duration(milliseconds: 350));
    controller.dispose();
  });

  testWidgets('6) Cheapest tie rule: equal actual fare, different total time -> keeps single shorter-time variant', (tester) async {
    FerryFareService.instance.loadForTesting({
      '10_TEST_CHEAPEST_TIE_O': const [
        FerryFareClass(name: 'Ordinary', dayType: 'daily', adult: 20.0, journeyMin: 60),
        FerryFareClass(name: 'Fast', dayType: 'daily', adult: 20.0, journeyMin: 35),
      ],
    });

    final controller = PlannerController();
    controller.setCustomDeparture(monday);
    final opt = RouteOption(
      id: 'cheapest_tie',
      title: 'Test Tie Ferry',
      totalTimeMin: 60,
      originalAdultFare: 20.0,
      discountedAdultFare: 20.0,
      legs: [
        RouteLeg(
          mode: TransportMode.ferry,
          routeNo: 'TEST_CHEAPEST_TIE',
          routeDisplay: 'Test Tie Ferry',
          bound: 'O',
          fromName: 'A',
          toName: 'B',
          stopsCount: 2,
          durationMin: 60,
          rideMin: 60,
          estimatedWaitMin: 0,
          adultFare: 20.0,
          note: '',
        ),
      ],
    );
    controller.routes = [opt];
    controller.setSortBy('cheapest');

    await tester.pumpWidget(wrapCard(controller, opt));
    expect(find.byType(FerryClassButton), findsNothing);
    expect(controller.availableFerryClassesForLeg(opt.legs[0]), ['Fast']);
    expect(controller.ferryClassForLeg(opt.id, opt.legs[0]), 'Fast');
    expect(controller.effectiveTimeMin(opt), 35);

    await tester.pump(const Duration(milliseconds: 350));
    controller.dispose();
  });

  testWidgets('7) Ferry meta line stays below FerryClassButton at textScaler 1.0 and 1.3', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final controller = PlannerController();
    controller.setCustomDeparture(monday);
    final opt = buildCentralCheungChau();
    controller.routes = [opt];
    controller.setSortBy('less_walk');

    for (final scale in [1.0, 1.3]) {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: wrapCard(controller, opt),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      final chipButtons = find.byType(FerryClassButton);
      expect(chipButtons, findsNWidgets(3));
      final chipBottom = tester.getRect(chipButtons.first).bottom;
      final metaTop = tester.getRect(find.text('普通位・平日')).top;
      expect(
        metaTop,
        greaterThanOrEqualTo(chipBottom + 10),
        reason: 'Ferry meta line overlapped class buttons at textScaler $scale',
      );
    }

    await tester.pump(const Duration(milliseconds: 350));
    controller.dispose();
  });

  testWidgets('8) Timeline transit leg header drops 方向 and allows 2-line wrap without ellipsis', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final opt = RouteOption(
      id: 'long_dir_mtr',
      title: '東鐵線',
      totalTimeMin: 23,
      originalAdultFare: 9.4,
      discountedAdultFare: 9.4,
      legs: [
        RouteLeg(
          mode: TransportMode.mtr,
          routeNo: 'EAL',
          mtrLine: 'EAL',
          routeDisplay: '東鐵線',
          fromName: '金鐘',
          toName: '沙田',
          bound: 'UT',
          stopsCount: 6,
          durationMin: 23,
          rideMin: 23,
          adultFare: 9.4,
          note: '',
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: RouteLegTimeline(
              route: opt,
              passengerType: PassengerType.adult,
              paymentMethod: PaymentMethod.octopus,
              depTime: monday,
              isCustomDeparture: false,
              etaChecked: false,
              totalDiscount: 0,
              walkBeforeFirstTransit: 0,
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

    final headerFinder = find.text('往羅湖／落馬洲 · 約 23 分鐘');
    expect(headerFinder, findsOneWidget);
    final headerText = tester.widget<Text>(headerFinder);
    expect(headerText.maxLines, 2);
    expect(headerText.overflow, isNull);
    expect(find.textContaining('方向'), findsNothing);
  });

  testWidgets('9) Leg strip allocates >=44 transit / >=16 walk taking from walk first, and shows overflow row at 360px textScaler 1.3', (tester) async {
    final widths = RouteOptionCard.allocateLegStripWidths(
      const [
        (isWalk: true, flex: 20),
        (isWalk: false, flex: 2),
        (isWalk: false, flex: 2),
      ],
      200.0,
    );
    expect(widths[0] + widths[1] + widths[2], closeTo(200.0, 0.01));
    expect(widths[1], greaterThanOrEqualTo(44.0));
    expect(widths[2], greaterThanOrEqualTo(44.0));
    expect(widths[0], greaterThanOrEqualTo(16.0));

    tester.view.physicalSize = const Size(360, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final controller = PlannerController();
    controller.setCustomDeparture(monday);
    final opt = RouteOption(
      id: 'strip_tight_360',
      title: '城巴 N969R → 東涌線',
      totalTimeMin: 35,
      originalAdultFare: 20.0,
      discountedAdultFare: 20.0,
      legs: [
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: '步行',
          routeDisplay: '步行',
          fromName: 'A',
          toName: 'B',
          stopsCount: 0,
          durationMin: 18,
          walkMin: 18,
          adultFare: 0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.ctb,
          routeNo: 'N969R',
          routeDisplay: '城巴 N969R',
          fromName: 'B',
          toName: 'C',
          stopsCount: 3,
          durationMin: 2,
          rideMin: 2,
          adultFare: 10.0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.mtr,
          routeNo: 'TCL',
          mtrLine: 'TCL',
          routeDisplay: '東涌線',
          fromName: 'C',
          toName: 'D',
          stopsCount: 4,
          durationMin: 15,
          rideMin: 15,
          adultFare: 10.0,
          note: '',
        ),
      ],
    );
    controller.routes = [opt];

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
        child: wrapCard(controller, opt),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    // Walk 18m vs bus 2m at 360px scales bus up to >= 44px; N969R won't fit at 1.3x -> shown below strip.
    expect(find.text('城巴 N969R'), findsOneWidget);
    expect(find.text('2 分鐘'), findsNothing);

    await tester.pump(const Duration(milliseconds: 350));
    controller.dispose();
  });

  testWidgets('10) Beyond-forecast ETA shows 「約 N 分鐘（估算）」 when headway available, else keeps 超出預報範圍', (tester) async {
    Widget buildTimeline(RouteLeg leg, DateTime depTime) {
      final opt = RouteOption(
        id: 'headway_opt',
        title: leg.routeDisplay,
        totalTimeMin: 30,
        originalAdultFare: 9.4,
        discountedAdultFare: 9.4,
        legs: [
          RouteLeg(
            mode: TransportMode.walk,
            routeNo: '步行',
            routeDisplay: '步行',
            fromName: 'A',
            toName: 'B',
            stopsCount: 0,
            durationMin: 20,
            walkMin: 20,
            adultFare: 0,
            note: '',
          ),
          leg,
        ],
      );
      return MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: RouteLegTimeline(
              route: opt,
              passengerType: PassengerType.adult,
              paymentMethod: PaymentMethod.octopus,
              depTime: depTime,
              isCustomDeparture: false,
              etaChecked: true,
              totalDiscount: 0,
              walkBeforeFirstTransit: 20,
              firstLegMatch: null,
              userGpsLocation: null,
              onPickPlaceForPlanner: (_, _) {},
            ),
          ),
        ),
      );
    }

    // With headwayHint ('約 8–12 分鐘一班' -> (8+12)~/4 = 5 min), etas=[2,5] < 20 min walk -> estimated wait shown.
    await tester.pumpWidget(
      buildTimeline(
        RouteLeg(
          mode: TransportMode.kmb,
          routeNo: '68X',
          routeDisplay: '九巴 68X',
          fromName: 'B',
          toName: 'C',
          stopsCount: 5,
          durationMin: 10,
          rideMin: 10,
          adultFare: 9.4,
          headwayHint: '約 8–12 分鐘一班',
          etas: const [EtaEntry(minutes: 2), EtaEntry(minutes: 5)],
          note: '',
        ),
        monday,
      ),
    );
    await tester.pump();
    expect(find.text('約 5 分鐘（估算）'), findsOneWidget);
    expect(find.textContaining('超出預報範圍'), findsNothing);

    // Without headway data, keeps 超出預報範圍 fallback.
    await tester.pumpWidget(
      buildTimeline(
        RouteLeg(
          mode: TransportMode.kmb,
          routeNo: '68X',
          routeDisplay: '九巴 68X',
          fromName: 'B',
          toName: 'C',
          stopsCount: 5,
          durationMin: 10,
          rideMin: 10,
          adultFare: 9.4,
          etas: const [EtaEntry(minutes: 2), EtaEntry(minutes: 5)],
          note: '',
        ),
        monday,
      ),
    );
    await tester.pump();
    expect(find.text('超出預報範圍（抵站時班次尚未公佈）'), findsOneWidget);
  });

  testWidgets('11) Real DB: Sha Tin -> Cheung Chau weekday tags and separate Fast vs Ordinary timetables', (tester) async {
    await tester.runAsync(() async {
      await TransitDatabase.instance.ensureLoaded();
      await ZoneService.instance.load();
      await FerryFareService.instance.ensureLoaded();
    });

    final dep = DateTime(2026, 12, 2, 9, 45); // Wed 09:45
    const shaTin = TransitPlace(
      id: 'st',
      nameZh: '沙田站',
      nameEn: 'Sha Tin Station',
      category: PlaceCategory.mtr,
      subtitle: '',
      lat: 22.38315,
      lng: 114.18758,
    );
    const cheungChau = TransitPlace(
      id: 'cc',
      nameZh: '長洲',
      nameEn: 'Cheung Chau',
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: 22.20963,
      lng: 114.02919,
    );

    final opts = await RoutePlanner.planRoutes(
      shaTin,
      cheungChau,
      departureTimeHk: dep,
      fetchLiveEta: false,
    );
    expect(opts, isNotEmpty);

    final ctrl = PlannerController();
    ctrl.customDepartureHk = dep;
    ctrl.sortBy = 'less_walk';
    ctrl.routes = opts;
    ctrl.recomputeRouteOrder();
    final visible = ctrl.getFilteredSortedRoutes();
    final route = visible.first;
    final ferryLeg = route.legs.firstWhere((l) => l.mode == TransportMode.ferry);

    final ordTt = ctrl.ferryTimetableForLeg(route, ferryLeg, className: 'Ordinary')!;
    final delTt = ctrl.ferryTimetableForLeg(route, ferryLeg, className: 'Deluxe')!;
    final fastTt = ctrl.ferryTimetableForLeg(route, ferryLeg, className: 'Fast')!;

    // Fast catches 10:45 (645); Ordinary & Deluxe share the 11:15 (675) ordinary vessel.
    expect(fastTt.nextDepartureMin, 645);
    expect(ordTt.nextDepartureMin, 675);
    expect(delTt.nextDepartureMin, ordTt.nextDepartureMin);
    expect(delTt.waitMin, ordTt.waitMin);
    expect(fastTt.waitMin, lessThan(ordTt.waitMin!));
    expect(ordTt.sharesOrdinaryVessel, isTrue);
    expect(fastTt.sharesOrdinaryVessel, isFalse);

    // Ordinary (default under less_walk): 最平, NOT 最快
    expect(ctrl.ferryClassForLeg(route.id, ferryLeg), 'Ordinary');
    expect(ctrl.cardTagBadges(route, visible), (isFastest: false, isCheapest: true));

    // Deluxe: neither 最快 nor 最平
    ctrl.setFerryClass(route.id, ferryLeg, 'Deluxe');
    expect(ctrl.cardTagBadges(route, visible), (isFastest: false, isCheapest: false));

    // Fast: 最快, NOT 最平
    ctrl.setFerryClass(route.id, ferryLeg, 'Fast');
    expect(ctrl.cardTagBadges(route, visible), (isFastest: true, isCheapest: false));

    // Verify rendered widget updates badges + shared vessel timetable line
    ctrl.setFerryClass(route.id, ferryLeg, 'Ordinary');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: ctrl,
              builder: (_, __) {
                final b = ctrl.cardTagBadges(route, visible);
                return RouteOptionCard(
                  route: route,
                  controller: ctrl,
                  isPrimary: true,
                  isCheapest: b.isCheapest,
                  isFastest: b.isFastest,
                  onRefreshLiveEta: () {},
                  onPickPlaceForPlanner: (_, __) {},
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('最平'), findsWidgets); // chip + sort segment
    expect(find.textContaining('普通渡輪（普通／豪華位同船） · 下一班 11:15'), findsOneWidget);

    await tester.tap(find.text('豪華位'));
    await tester.pump();
    expect(find.textContaining('普通渡輪（與普通位同船） · 下一班 11:15'), findsOneWidget);

    await tester.tap(find.text('高速船'));
    await tester.pump();
    expect(find.textContaining('高速船'), findsWidgets);

    await tester.pump(const Duration(milliseconds: 350));
    ctrl.dispose();
  });

  test('12) cardTagBadges and cheapestAndFastest respect ties and exclude 車資待定', () {
    final ctrl = PlannerController();
    ctrl.customDepartureHk = monday;

    RouteOption makeBus(String id, int durMin, double fare) => RouteOption(
          id: id,
          title: id,
          totalTimeMin: durMin,
          originalAdultFare: fare,
          discountedAdultFare: fare,
          legs: [
            RouteLeg(
              mode: TransportMode.kmb,
              routeNo: id,
              routeDisplay: '九巴 $id',
              fromName: 'A',
              toName: 'B',
              stopsCount: 5,
              durationMin: durMin,
              rideMin: durMin,
              adultFare: fare,
              note: '',
            ),
          ],
        );

    final tiedA = makeBus('A', 20, 8.5);
    final tiedB = makeBus('B', 20, 8.5);
    final unknown = makeBus('U', 15, 0.0); // hasUnknownFare == true (車資待定)

    // Unknown fare is fastest by time (15m) but must NOT win 最平
    final visible = [unknown, tiedA, tiedB];
    ctrl.routes = visible;
    final hl = ctrl.cheapestAndFastest(visible);
    expect(hl.fastest?.id, 'U');
    expect(hl.cheapest?.id, anyOf('A', 'B'));

    expect(ctrl.cardTagBadges(unknown, visible), (isFastest: true, isCheapest: false));
    expect(ctrl.cardTagBadges(tiedA, visible), (isFastest: false, isCheapest: true));
    expect(ctrl.cardTagBadges(tiedB, visible), (isFastest: false, isCheapest: true));

    // When only unknown-fare options exist, 最平 is excluded everywhere
    final onlyUnknown = [unknown];
    ctrl.routes = onlyUnknown;
    expect(ctrl.cheapestAndFastest(onlyUnknown).cheapest, isNull);
    expect(ctrl.cardTagBadges(unknown, onlyUnknown), (isFastest: true, isCheapest: false));

    ctrl.dispose();
  });

  testWidgets('13) Real DB + injectable clock: 沙田站 -> 長洲 ordinary beats fast when fast sailing is later, fast wins when earlier, Ordinary/Deluxe tie rule', (tester) async {
    await tester.runAsync(() async {
      await TransitDatabase.instance.ensureLoaded();
      await ZoneService.instance.load();
      await FerryFareService.instance.ensureLoaded();
    });
    addTearDown(() => TransitDatabase.clockOverrideForTesting = null);

    const shaTin = TransitPlace(
      id: 'st',
      nameZh: '沙田站',
      nameEn: 'Sha Tin Station',
      category: PlaceCategory.mtr,
      subtitle: '',
      lat: 22.38315,
      lng: 114.18758,
    );
    const cheungChau = TransitPlace(
      id: 'cc',
      nameZh: '長洲',
      nameEn: 'Cheung Chau',
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: 22.20963,
      lng: 114.02919,
    );

    // 1) Wed 09:20: Ordinary & Deluxe catch 10:15 (+60m -> 11:18, 118m total);
    //    Fast catches 10:45 (+40m -> 11:28, 128m total). Ordinary arrives first!
    TransitDatabase.clockOverrideForTesting = () => DateTime(2026, 12, 2, 9, 20);
    final optsEarly = await tester.runAsync(
      () => RoutePlanner.planRoutes(
        shaTin,
        cheungChau,
        fetchLiveEta: false,
      ),
    );
    expect(optsEarly, isNotEmpty);

    final ctrlEarly = PlannerController();
    ctrlEarly.sortBy = 'less_walk';
    ctrlEarly.routes = optsEarly!;
    ctrlEarly.recomputeRouteOrder();
    final visEarly = ctrlEarly.getFilteredSortedRoutes();
    final routeEarly = visEarly.first;
    final legEarly =
        routeEarly.legs.firstWhere((l) => l.mode == TransportMode.ferry);

    expect(ctrlEarly.effectiveTimeMin(routeEarly), 119); // Ordinary default (4m OSM walk)
    expect(ctrlEarly.cardTagBadges(routeEarly, visEarly), (isFastest: true, isCheapest: true));

    // Deluxe shares the 10:15 ordinary sailing -> tied at 119m -> ALSO tagged 最快, not 最平
    ctrlEarly.setFerryClass(routeEarly.id, legEarly, 'Deluxe');
    expect(ctrlEarly.effectiveTimeMin(routeEarly), 119);
    expect(ctrlEarly.cardTagBadges(routeEarly, visEarly), (isFastest: true, isCheapest: false));

    // Fast catches later 10:45 -> 129m (>119m) -> NOT tagged 最快
    ctrlEarly.setFerryClass(routeEarly.id, legEarly, 'Fast');
    expect(ctrlEarly.effectiveTimeMin(routeEarly), 129);
    expect(ctrlEarly.cardTagBadges(routeEarly, visEarly), (isFastest: false, isCheapest: false));

    // Even under sortBy = 'fastest', door-to-door fastest is Ordinary/Deluxe (118m < 128m)
    ctrlEarly.setSortBy('fastest');
    expect(ctrlEarly.availableFerryClassesForLeg(legEarly), ['Ordinary', 'Deluxe']);
    expect(ctrlEarly.ferryClassForLeg(routeEarly.id, legEarly), 'Ordinary');
    expect(ctrlEarly.cardTagBadges(routeEarly, visEarly), (isFastest: true, isCheapest: true));

    // Verify rendered RouteOptionCard updates tags across Ordinary / Deluxe / Fast taps
    ctrlEarly.setSortBy('less_walk');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: ctrlEarly,
              builder: (_, __) {
                final b = ctrlEarly.cardTagBadges(routeEarly, visEarly);
                return RouteOptionCard(
                  route: routeEarly,
                  controller: ctrlEarly,
                  isPrimary: true,
                  isCheapest: b.isCheapest,
                  isFastest: b.isFastest,
                  onRefreshLiveEta: () {},
                  onPickPlaceForPlanner: (_, __) {},
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('最快'), findsOneWidget);
    expect(find.text('最平'), findsOneWidget);

    await tester.tap(find.text('豪華位'));
    await tester.pump();
    expect(find.text('最快'), findsOneWidget); // tie rule: Deluxe still tagged 最快
    expect(find.text('最平'), findsNothing);

    await tester.tap(find.text('高速船'));
    await tester.pump();
    expect(find.text('最快'), findsNothing); // Fast is slower (128m > 118m)
    expect(find.text('最平'), findsNothing);

    await tester.pump(const Duration(milliseconds: 350));
    ctrlEarly.dispose();

    // 2) Wed 09:45: Fast catches 10:45 (+40m -> 11:28, 103m);
    //    Ordinary/Deluxe wait until 11:15 (+60m -> 12:18, 153m). Fast arrives first!
    TransitDatabase.clockOverrideForTesting = () => DateTime(2026, 12, 2, 9, 45);
    final optsFast = await tester.runAsync(
      () => RoutePlanner.planRoutes(
        shaTin,
        cheungChau,
        fetchLiveEta: false,
      ),
    );
    expect(optsFast, isNotEmpty);

    final ctrlFast = PlannerController();
    ctrlFast.sortBy = 'less_walk';
    ctrlFast.routes = optsFast!;
    ctrlFast.recomputeRouteOrder();
    final visFast = ctrlFast.getFilteredSortedRoutes();
    final routeFast = visFast.first;
    final legFast =
        routeFast.legs.firstWhere((l) => l.mode == TransportMode.ferry);

    expect(ctrlFast.effectiveTimeMin(routeFast), 154);
    expect(ctrlFast.cardTagBadges(routeFast, visFast), (isFastest: false, isCheapest: true));

    ctrlFast.setFerryClass(routeFast.id, legFast, 'Deluxe');
    expect(ctrlFast.effectiveTimeMin(routeFast), 154);
    expect(ctrlFast.cardTagBadges(routeFast, visFast), (isFastest: false, isCheapest: false));

    ctrlFast.setFerryClass(routeFast.id, legFast, 'Fast');
    expect(ctrlFast.effectiveTimeMin(routeFast), 104);
    expect(ctrlFast.cardTagBadges(routeFast, visFast), (isFastest: true, isCheapest: false));

    ctrlFast.dispose();
  });

  testWidgets('14) Item A: Real DB + injectable clock per-tab variant policy and day-tier fares on Weekday & Sunday/PH (沙田站 -> 長洲)', (tester) async {
    await tester.runAsync(() async {
      await TransitDatabase.instance.ensureLoaded();
      await ZoneService.instance.load();
      await FerryFareService.instance.ensureLoaded();
    });
    addTearDown(() => TransitDatabase.clockOverrideForTesting = null);

    const shaTin = TransitPlace(
      id: 'st',
      nameZh: '沙田站',
      nameEn: 'Sha Tin Station',
      category: PlaceCategory.mtr,
      subtitle: '',
      lat: 22.38315,
      lng: 114.18758,
    );
    const cheungChau = TransitPlace(
      id: 'cc',
      nameZh: '長洲',
      nameEn: 'Cheung Chau',
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: 22.20963,
      lng: 114.02919,
    );

    Future<({PlannerController ctrl, RouteOption route, RouteLeg leg})> planAt(
      DateTime hkNow,
    ) async {
      TransitDatabase.clockOverrideForTesting = () => hkNow;
      final opts = await tester.runAsync(
        () => RoutePlanner.planRoutes(
          shaTin,
          cheungChau,
          fetchLiveEta: false,
        ),
      );
      expect(opts, isNotEmpty);
      final ctrl = PlannerController();
      ctrl.routes = opts!;
      ctrl.recomputeRouteOrder();
      final route = ctrl.getFilteredSortedRoutes().first;
      final leg = route.legs.firstWhere((l) => l.mode == TransportMode.ferry);
      return (ctrl: ctrl, route: route, leg: leg);
    }

    // 1) Weekday (Wed 2026-12-02):
    //    - 09:20: Ordinary wins fastest -> 最快 shows Ordinary + Deluxe; 最平 shows Ordinary only ($33.8);
    //      少步行 / 少轉車 show all 3 classes.
    final wdEarly = await planAt(DateTime(2026, 12, 2, 9, 20));
    wdEarly.ctrl.setSortBy('fastest');
    expect(wdEarly.ctrl.availableFerryClassesForLeg(wdEarly.leg), ['Ordinary', 'Deluxe']);
    expect(wdEarly.ctrl.ferryClassForLeg(wdEarly.route.id, wdEarly.leg), 'Ordinary');

    wdEarly.ctrl.setSortBy('cheapest');
    expect(wdEarly.ctrl.availableFerryClassesForLeg(wdEarly.leg), ['Ordinary']);
    expect(wdEarly.ctrl.fareFor(wdEarly.route), closeTo(33.8, 0.05));
    await tester.pumpWidget(wrapCard(wdEarly.ctrl, wdEarly.route));
    expect(find.byType(FerryClassButton), findsNothing);
    expect(find.textContaining('普通位・平日'), findsOneWidget);

    wdEarly.ctrl.setSortBy('less_walk');
    expect(wdEarly.ctrl.availableFerryClassesForLeg(wdEarly.leg), ['Ordinary', 'Deluxe', 'Fast']);
    wdEarly.ctrl.setSortBy('transfers');
    expect(wdEarly.ctrl.availableFerryClassesForLeg(wdEarly.leg), ['Ordinary', 'Deluxe', 'Fast']);
    await tester.pump(const Duration(milliseconds: 350));
    wdEarly.ctrl.dispose();

    //    - 09:45: Fast wins fastest -> 最快 shows Fast only; 最平 shows Ordinary only.
    final wdFast = await planAt(DateTime(2026, 12, 2, 9, 45));
    wdFast.ctrl.setSortBy('fastest');
    expect(wdFast.ctrl.availableFerryClassesForLeg(wdFast.leg), ['Fast']);
    expect(wdFast.ctrl.ferryClassForLeg(wdFast.route.id, wdFast.leg), 'Fast');
    await tester.pumpWidget(wrapCard(wdFast.ctrl, wdFast.route));
    expect(find.byType(FerryClassButton), findsNothing);
    expect(find.textContaining('高速船・平日'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 350));
    wdFast.ctrl.dispose();

    // 2) Sunday (Sun 2026-12-06):
    //    - 08:35: Ordinary (09:30 -> 10:30) beats Fast (10:00 -> 10:40) -> 最快 shows Ordinary + Deluxe;
    //      最平 shows Ordinary only with Sunday fare ($17.1 + $24.8 = $41.9).
    final sunEarly = await planAt(DateTime(2026, 12, 6, 8, 35));
    sunEarly.ctrl.setSortBy('fastest');
    expect(sunEarly.ctrl.availableFerryClassesForLeg(sunEarly.leg), ['Ordinary', 'Deluxe']);
    await tester.pumpWidget(wrapCard(sunEarly.ctrl, sunEarly.route));
    expect(find.byType(FerryClassButton), findsNWidgets(2));
    expect(find.text('普通位'), findsOneWidget);
    expect(find.text('豪華位'), findsOneWidget);
    expect(find.text('高速船'), findsNothing);

    sunEarly.ctrl.setSortBy('cheapest');
    expect(sunEarly.ctrl.availableFerryClassesForLeg(sunEarly.leg), ['Ordinary']);
    expect(sunEarly.ctrl.fareFor(sunEarly.route), closeTo(41.9, 0.05));
    await tester.pump();
    expect(find.byType(FerryClassButton), findsNothing);
    expect(find.textContaining('普通位・假日(星期日或公眾假期)'), findsOneWidget);

    sunEarly.ctrl.setSortBy('less_walk');
    expect(sunEarly.ctrl.availableFerryClassesForLeg(sunEarly.leg), ['Ordinary', 'Deluxe', 'Fast']);
    sunEarly.ctrl.setSortBy('transfers');
    expect(sunEarly.ctrl.availableFerryClassesForLeg(sunEarly.leg), ['Ordinary', 'Deluxe', 'Fast']);
    await tester.pump(const Duration(milliseconds: 350));
    sunEarly.ctrl.dispose();

    //    - 09:00: Fast (10:00 -> 10:40) beats Ordinary (10:30 -> 11:30) -> 最快 shows Fast only ($64.7).
    final sunFast = await planAt(DateTime(2026, 12, 6, 9, 0));
    sunFast.ctrl.setSortBy('fastest');
    expect(sunFast.ctrl.availableFerryClassesForLeg(sunFast.leg), ['Fast']);
    expect(sunFast.ctrl.fareFor(sunFast.route), closeTo(64.7, 0.05));
    sunFast.ctrl.dispose();

    // 3) Public holiday falling on a weekday (Fri 2026-12-25 Christmas Day in db.holidays):
    expect(TransitDatabase.instance.holidays.contains('20261225'), isTrue);
    final ph = await planAt(DateTime(2026, 12, 25, 8, 35));
    ph.ctrl.setSortBy('fastest');
    expect(ph.ctrl.availableFerryClassesForLeg(ph.leg), ['Ordinary', 'Deluxe']);
    ph.ctrl.setSortBy('cheapest');
    expect(ph.ctrl.availableFerryClassesForLeg(ph.leg), ['Ordinary']);
    expect(ph.ctrl.fareFor(ph.route), closeTo(41.9, 0.05));
    await tester.pump(const Duration(milliseconds: 350));
    ph.ctrl.dispose();
  });

  testWidgets('15) Item B: Pure tag recomputation across displayed options when switching seat class or boat type on real-DB 沙田 -> 長洲', (tester) async {
    await tester.runAsync(() async {
      await TransitDatabase.instance.ensureLoaded();
      await ZoneService.instance.load();
      await FerryFareService.instance.ensureLoaded();
    });
    addTearDown(() => TransitDatabase.clockOverrideForTesting = null);

    const shaTin = TransitPlace(
      id: 'st',
      nameZh: '沙田站',
      nameEn: 'Sha Tin Station',
      category: PlaceCategory.mtr,
      subtitle: '',
      lat: 22.38315,
      lng: 114.18758,
    );
    const cheungChau = TransitPlace(
      id: 'cc',
      nameZh: '長洲',
      nameEn: 'Cheung Chau',
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: 22.20963,
      lng: 114.02919,
    );

    // Wed 09:20: Sha Tin -> Cheung Chau ferry option has:
    // Ordinary = 118m ($33.8), Deluxe = 118m ($43.2), Fast = 128m ($50.0)
    TransitDatabase.clockOverrideForTesting = () => DateTime(2026, 12, 2, 9, 20);
    final realOpts = await tester.runAsync(
      () => RoutePlanner.planRoutes(shaTin, cheungChau, fetchLiveEta: false),
    );
    expect(realOpts, isNotEmpty);
    final ferryOpt = realOpts!.first;
    final ferryLeg = ferryOpt.legs.firstWhere((l) => l.mode == TransportMode.ferry);

    // Add a competing alternative card (120m, $40.0):
    // - While Ordinary (118m, $33.8) selected: ferryOpt wins 最快 & 最平; alt gets neither.
    // - Switch to Deluxe (118m, $43.2): same sailing -> ferryOpt keeps 最快, loses 最平; alt gains 最平!
    // - Switch to Fast (128m, $50.0): ferryOpt loses 最快 & 最平; alt gains BOTH 最快 (120 < 128) & 最平 (40 < 50)!
    // - Switch back to Ordinary: ferryOpt regains both 最快 & 最平; alt loses both!
    final altOpt = RouteOption(
      id: 'alt_competing',
      title: '替代方案',
      totalTimeMin: 120,
      originalAdultFare: 40.0,
      discountedAdultFare: 40.0,
      legs: [
        RouteLeg(
          mode: TransportMode.kmb,
          routeNo: '988',
          routeDisplay: '九巴 988',
          fromName: '沙田',
          toName: '長洲',
          stopsCount: 10,
          durationMin: 120,
          rideMin: 120,
          adultFare: 40.0,
          note: '',
        ),
      ],
    );

    final ctrl = PlannerController();
    ctrl.sortBy = 'less_walk';
    ctrl.routes = [ferryOpt, altOpt];
    ctrl.recomputeRouteOrder();
    final visible = ctrl.getFilteredSortedRoutes();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: ctrl,
              builder: (_, __) => Column(
                children: [
                  for (final opt in visible)
                    Builder(builder: (_) {
                      final b = ctrl.cardTagBadges(opt, visible);
                      return RouteOptionCard(
                        route: opt,
                        controller: ctrl,
                        isPrimary: opt.id == visible.first.id,
                        isCheapest: b.isCheapest,
                        isFastest: b.isFastest,
                        onRefreshLiveEta: () {},
                        onPickPlaceForPlanner: (_, __) {},
                      );
                    }),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    Finder badgesOnCard(String id, String tag) => find.descendant(
          of: find.byKey(ValueKey(id)),
          matching: find.text(tag),
        );

    // 1) Initial Ordinary (118m, $33.8) + same-departure caption + selected indicator
    expect(ctrl.ferryClassForLeg(ferryOpt.id, ferryLeg), 'Ordinary');
    expect(badgesOnCard(ferryOpt.id, '最快'), findsOneWidget);
    expect(badgesOnCard(ferryOpt.id, '最平'), findsOneWidget);
    expect(badgesOnCard(altOpt.id, '最快'), findsNothing);
    expect(badgesOnCard(altOpt.id, '最平'), findsNothing);
    expect(find.textContaining('普通渡輪（普通／豪華位同船） · 下一班 10:15'), findsOneWidget);
    expect(find.textContaining('普通位・平日'), findsOneWidget);

    // 2) Switch seat class Ordinary -> Deluxe (same 10:15 sailing, 118m, $43.2)
    await tester.tap(find.text('豪華位'));
    await tester.pump();
    expect(badgesOnCard(ferryOpt.id, '最快'), findsOneWidget); // tie on sailing time keeps 最快
    expect(badgesOnCard(ferryOpt.id, '最平'), findsNothing); // $43.2 > $40.0 removes 最平
    expect(badgesOnCard(altOpt.id, '最快'), findsNothing);
    expect(badgesOnCard(altOpt.id, '最平'), findsOneWidget); // alt becomes cheapest ($40.0 < $43.2)
    expect(find.textContaining('普通渡輪（與普通位同船） · 下一班 10:15'), findsOneWidget);
    expect(find.textContaining('豪華位・平日'), findsOneWidget);

    // 3) Switch boat type Deluxe -> Fast (later 10:45 sailing, 128m, $50.0)
    await tester.tap(find.text('高速船'));
    await tester.pump();
    expect(badgesOnCard(ferryOpt.id, '最快'), findsNothing); // 128m > 120m
    expect(badgesOnCard(ferryOpt.id, '最平'), findsNothing); // $50.0 > $40.0
    expect(badgesOnCard(altOpt.id, '最快'), findsOneWidget); // alt wins 最快 against Fast (120 < 128)
    expect(badgesOnCard(altOpt.id, '最平'), findsOneWidget);
    expect(find.textContaining('高速船'), findsWidgets);
    expect(find.textContaining('高速船・平日'), findsOneWidget);

    // 4) Switch back Fast -> Ordinary (118m, $33.8) -> tags & caption restore cleanly
    await tester.tap(find.text('普通位'));
    await tester.pump();
    expect(badgesOnCard(ferryOpt.id, '最快'), findsOneWidget);
    expect(badgesOnCard(ferryOpt.id, '最平'), findsOneWidget);
    expect(badgesOnCard(altOpt.id, '最快'), findsNothing);
    expect(badgesOnCard(altOpt.id, '最平'), findsNothing);

    await tester.pump(const Duration(milliseconds: 350));
    ctrl.dispose();
  });

  testWidgets('16) Real DB: 中環–長洲 displays separate ordinary (普通位／豪華位同船) and fast timetable lines in RouteSearchTab and RouteDetailScreen', (tester) async {
    await tester.runAsync(() async {
      await TransitDatabase.instance.ensureLoaded();
      await AppPrefs.instance.ensureLoaded();
      await AppPrefs.instance.setEcoDataSaver(true);
      await FerryFareService.instance.ensureLoaded();
    });

    final ccRoute = TransitDatabase.instance.routes.firstWhere(
      (r) =>
          r.mode == TransportMode.ferry &&
          r.opCode == 10 &&
          r.routeNo == '民光街中環五-新興海傍街長' &&
          r.bound == 'O',
    );
    final testNow = DateTime(2026, 11, 30, 8, 15); // Monday 08:15 HKT

    // 1) RouteSearchTab detail view
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: (_, _) {},
            overrideRoutes: [ccRoute],
            overrideStops: TransitDatabase.instance.stops,
            overrideStopEtas: const {},
            nowHkProvider: () => testNow,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('ferry_timetable_section')), findsOneWidget);
    final ordSearch = find.byKey(const ValueKey('ferry_timetable_group_Ordinary'));
    final fastSearch = find.byKey(const ValueKey('ferry_timetable_group_Fast'));
    expect(ordSearch, findsOneWidget);
    expect(fastSearch, findsOneWidget);

    expect(find.descendant(of: ordSearch, matching: find.text('普通渡輪')), findsOneWidget);
    expect(find.descendant(of: ordSearch, matching: find.text('普通位／豪華位同船')), findsOneWidget);
    expect(
      find.descendant(of: ordSearch, matching: find.textContaining('下一班 09:00')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: ordSearch, matching: find.textContaining('之後 ')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: ordSearch, matching: find.textContaining('約 60 分鐘')),
      findsNothing,
    );
    expect(
      find.descendant(of: fastSearch, matching: find.textContaining('下一班 08:40')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: fastSearch, matching: find.textContaining('之後 ')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: fastSearch, matching: find.textContaining('約 60 分鐘')),
      findsNothing,
    );
    expect(
      find.descendant(of: fastSearch, matching: find.text('普通位／豪華位同船')),
      findsNothing,
    );

    final searchHeaderStatus = tester
        .widget<Text>(find.byKey(const ValueKey('route_search_header_status')))
        .data!;
    expect(searchHeaderStatus, isNot(contains('約 60 分鐘')));
    expect(searchHeaderStatus, isNot(contains('下一班')));

    // 2) RouteDetailScreen detail view
    await tester.pumpWidget(
      MaterialApp(
        home: RouteDetailScreen(
          route: ccRoute,
          onPickPlaceForPlanner: (_, _) {},
          nowHkProvider: () => testNow,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('ferry_timetable_section')), findsOneWidget);
    final ordDetail = find.byKey(const ValueKey('ferry_timetable_group_Ordinary'));
    final fastDetail = find.byKey(const ValueKey('ferry_timetable_group_Fast'));
    expect(ordDetail, findsOneWidget);
    expect(fastDetail, findsOneWidget);
    expect(find.descendant(of: ordDetail, matching: find.text('普通渡輪')), findsOneWidget);
    expect(find.descendant(of: ordDetail, matching: find.text('普通位／豪華位同船')), findsOneWidget);
    expect(
      find.descendant(of: ordDetail, matching: find.textContaining('下一班 09:00')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: ordDetail, matching: find.textContaining('約 60 分鐘')),
      findsNothing,
    );
    expect(
      find.descendant(of: fastDetail, matching: find.textContaining('下一班 08:40')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: fastDetail, matching: find.textContaining('約 60 分鐘')),
      findsNothing,
    );

    final detailHeaderStatus = tester
        .widget<Text>(find.byKey(const ValueKey('route_detail_header_status')))
        .data!;
    expect(detailHeaderStatus, isNot(contains('約 60 分鐘')));
    expect(detailHeaderStatus, isNot(contains('下一班')));

    // 3) Sunday 08:00 on real DB 中環–長洲 also shows next departure + upcoming list, never 約 N 分鐘
    final sun0800 = DateTime(2026, 12, 6, 8, 0);
    await tester.pumpWidget(
      MaterialApp(
        home: RouteDetailScreen(
          route: ccRoute,
          onPickPlaceForPlanner: (_, _) {},
          nowHkProvider: () => sun0800,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final sunOrd = find.byKey(const ValueKey('ferry_timetable_group_Ordinary'));
    final sunFast = find.byKey(const ValueKey('ferry_timetable_group_Fast'));
    expect(find.descendant(of: sunOrd, matching: find.textContaining('下一班 08:30')), findsOneWidget);
    expect(find.descendant(of: sunOrd, matching: find.textContaining('之後 09:30、10:30、11:30')), findsOneWidget);
    expect(find.descendant(of: sunOrd, matching: find.textContaining('約 60 分鐘一班')), findsOneWidget);
    expect(find.descendant(of: sunFast, matching: find.textContaining('下一班 ')), findsOneWidget);
    expect(find.descendant(of: sunFast, matching: find.textContaining('之後 ')), findsOneWidget);
    expect(find.descendant(of: sunFast, matching: find.textContaining(RegExp(r'約 \d+ 分鐘'))), findsNothing);

    // 4) Equal-gap explicit schedule (within 1 min) still displays 約 N 分鐘一班
    expect(
      DbRoute.formatExplicitScheduleGaps([480, 510, 540, 570]),
      '約 30 分鐘一班',
    );
    expect(
      DbRoute.formatExplicitScheduleGaps([480, 500, 545]),
      '08:00–09:05 每 20–45 分鐘一班',
    );
  });
}
