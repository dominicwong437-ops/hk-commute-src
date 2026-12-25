import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/l10n/app_strings.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/ferry_fare_service.dart';
import 'package:hk_transit_app/widgets/route_option_card.dart';

void main() {
  group('AppStrings.ferryOrdinaryWeekdayLabel', () {
    const holidays = {'20260406'}; // Easter Monday (public holiday)

    test('Monday (weekday, non-holiday)', () {
      final mon = DateTime(2026, 4, 20, 10, 0);
      expect(
        AppStrings.ferryOrdinaryWeekdayLabel(hkTime: mon, holidays: holidays),
        '普通位・平日',
      );
      expect(
        AppStrings.ferryOrdinaryWeekdayLabel(
          hkTime: mon,
          holidays: holidays,
          isEn: true,
        ),
        'Ordinary class, weekday',
      );
    });

    test('Sunday', () {
      final sun = DateTime(2026, 4, 19, 10, 0);
      expect(
        AppStrings.ferryOrdinaryWeekdayLabel(hkTime: sun, holidays: holidays),
        '假日車費可能較高',
      );
      expect(
        AppStrings.ferryOrdinaryWeekdayLabel(
          hkTime: sun,
          holidays: holidays,
          isEn: true,
        ),
        'Sun/PH fare may be higher',
      );
    });

    test('Public holiday (Monday)', () {
      final ph = DateTime(2026, 4, 6, 10, 0);
      expect(
        AppStrings.ferryOrdinaryWeekdayLabel(hkTime: ph, holidays: holidays),
        '假日車費可能較高',
      );
      expect(
        AppStrings.ferryOrdinaryWeekdayLabel(
          hkTime: ph,
          holidays: holidays,
          isEn: true,
        ),
        'Sun/PH fare may be higher',
      );
    });
  });

  group('FerryFareService (Central - Peng Chau)', () {
    const holidays = {'20260406'};
    const opCode = 10;
    const routeNo = '民光街中環六-露坪街坪洲';
    const bound = 'O';

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await FerryFareService.instance.ensureLoaded();
    });

    test('weekday vs Sunday vs public holiday (Ordinary, Adult)', () {
      final mon = DateTime(2026, 4, 20, 10, 0);
      final sun = DateTime(2026, 4, 19, 10, 0);
      final ph = DateTime(2026, 4, 6, 10, 0);

      final monFare = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: mon,
        holidays: holidays,
        passengerType: PassengerType.adult,
      );
      final sunFare = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: sun,
        holidays: holidays,
        passengerType: PassengerType.adult,
      );
      final phFare = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: ph,
        holidays: holidays,
        passengerType: PassengerType.adult,
      );

      expect(monFare, isNotNull);
      expect(sunFare, isNotNull);
      expect(sunFare!, greaterThanOrEqualTo(monFare!));
      expect(phFare, equals(sunFare));
    });

    test('ordinary vs fast, elderly, child', () {
      final mon = DateTime(2026, 4, 20, 10, 0);
      final ordAdult = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: mon,
        holidays: holidays,
        passengerType: PassengerType.adult,
        className: 'Ordinary',
      );
      final fastAdult = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: mon,
        holidays: holidays,
        passengerType: PassengerType.adult,
        className: 'Fast',
      );
      final ordElderly = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: mon,
        holidays: holidays,
        passengerType: PassengerType.elderly,
        className: 'Ordinary',
      );
      final ordChild = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: mon,
        holidays: holidays,
        passengerType: PassengerType.child,
        className: 'Ordinary',
      );

      expect(ordAdult, isNotNull);
      expect(fastAdult, isNotNull);
      expect(fastAdult!, greaterThanOrEqualTo(ordAdult!));
      expect(ordElderly, isNotNull);
      expect(ordElderly!, lessThan(ordAdult));
      expect(ordChild, isNotNull);
      expect(ordChild!, lessThan(ordAdult));
    });
  });

  group('Task 16: Central -> Cheung Chau (7005) & Elderly/JoyYou/Child', () {
    const holidays = {'20260406'};
    const opCode = 10;
    const routeNo = '民光街中環五-新興海傍街長';
    const bound = 'O';

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await FerryFareService.instance.ensureLoaded();
    });

    test('Planned departure: Monday vs Saturday vs Sunday 10:00 vs public holiday', () {
      final mon = DateTime(2026, 4, 20, 10, 0);
      final sat = DateTime(2026, 4, 18, 10, 0);
      final sun = DateTime(2026, 4, 19, 10, 0);
      final ph = DateTime(2026, 4, 6, 10, 0);

      final monFare = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: mon,
        holidays: holidays,
        passengerType: PassengerType.adult,
      );
      final satFare = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: sat,
        holidays: holidays,
        passengerType: PassengerType.adult,
      );
      final sunFare = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: sun,
        holidays: holidays,
        passengerType: PassengerType.adult,
      );
      final phFare = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: ph,
        holidays: holidays,
        passengerType: PassengerType.adult,
      );

      expect(monFare, equals(16.7));
      expect(satFare, equals(16.7));
      expect(sunFare, equals(24.8));
      expect(phFare, equals(24.8));

      // Mui Wo Sun 48.5 & Peng Chau Mon 31.9 / Sun 46.6
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 10,
          routeNo: '民光街中環六-大嶼山梅窩路',
          bound: 'O',
          hkTime: sun,
          holidays: holidays,
          passengerType: PassengerType.adult,
        ),
        equals(48.5),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 10,
          routeNo: '民光街中環六-露坪街坪洲',
          bound: 'O',
          hkTime: mon,
          holidays: holidays,
          passengerType: PassengerType.adult,
        ),
        equals(31.9),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 10,
          routeNo: '民光街中環六-露坪街坪洲',
          bound: 'O',
          hkTime: sun,
          holidays: holidays,
          passengerType: PassengerType.adult,
        ),
        equals(46.6),
      );
    });

    test('65+ elderly Mon 8.3 / Sun 12.4, 60-64 JoyYou 16.7, child 8.3', () {
      final mon = DateTime(2026, 4, 20, 10, 0);
      final sun = DateTime(2026, 4, 19, 10, 0);
      final elderlyMon = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: mon,
        holidays: holidays,
        passengerType: PassengerType.elderly,
      );
      final elderlySun = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: sun,
        holidays: holidays,
        passengerType: PassengerType.elderly,
      );
      final joyYou60 = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: mon,
        holidays: holidays,
        passengerType: PassengerType.elderly,
        isJoyYou60to64: true,
      );
      final child = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: mon,
        holidays: holidays,
        passengerType: PassengerType.child,
      );

      expect(elderlyMon, equals(8.3));
      expect(elderlySun, equals(12.4));
      expect(joyYou60, equals(16.7));
      expect(child, equals(8.3));
    });

    test('End-to-end planRoutes: Central -> Cheung Chau Mon vs Sat vs Sun',
        () async {
      await TransitDatabase.instance.ensureLoaded();
      final centralPier5 = TransitPlace(
        id: 'c_p5',
        nameZh: '中環五號碼頭',
        nameEn: 'Central Pier 5',
        subtitle: '',
        lat: 22.2869,
        lng: 114.1585,
        category: PlaceCategory.landmark,
      );
      final cheungChau = TransitPlace(
        id: 'cc',
        nameZh: '長洲碼頭',
        nameEn: 'Cheung Chau Pier',
        subtitle: '',
        lat: 22.2089,
        lng: 114.0282,
        category: PlaceCategory.landmark,
      );

      final mon = DateTime(2026, 4, 20, 10, 0);
      final sat = DateTime(2026, 4, 18, 10, 0);
      final sun = DateTime(2026, 4, 19, 10, 0);

      final monOpts = await RoutePlanner.planRoutes(
        centralPier5,
        cheungChau,
        departureTimeHk: mon,
        fetchLiveEta: false,
      );
      final satOpts = await RoutePlanner.planRoutes(
        centralPier5,
        cheungChau,
        departureTimeHk: sat,
        fetchLiveEta: false,
      );
      final sunOpts = await RoutePlanner.planRoutes(
        centralPier5,
        cheungChau,
        departureTimeHk: sun,
        fetchLiveEta: false,
      );

      expect(monOpts, isNotEmpty);
      expect(satOpts, isNotEmpty);
      expect(sunOpts, isNotEmpty);
    });
  });

  group('Task 21: Star Ferry (opCode 9)', () {
    const holidays = {'20260406'};

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await FerryFareService.instance.ensureLoaded();
    });

    test('Central<->TST Upper & Lower Deck, Wan Chai<->TST, 65+, Child, JoyYou', () {
      final mon = DateTime(2026, 4, 20, 10, 0);
      final sat = DateTime(2026, 4, 18, 10, 0);
      final sun = DateTime(2026, 4, 19, 10, 0);
      final ph = DateTime(2026, 4, 6, 10, 0);

      // Central Upper: Mon 5.0 / Sat 6.5 / Sun 6.5 / PH 6.5
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '中環線',
          bound: 'O',
          hkTime: mon,
          holidays: holidays,
          passengerType: PassengerType.adult,
          className: 'Upper Deck',
        ),
        equals(5.0),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '中環線',
          bound: 'O',
          hkTime: sat,
          holidays: holidays,
          passengerType: PassengerType.adult,
          className: 'Upper Deck',
        ),
        equals(6.5),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '中環線',
          bound: 'O',
          hkTime: sun,
          holidays: holidays,
          passengerType: PassengerType.adult,
          className: 'Upper Deck',
        ),
        equals(6.5),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '中環線',
          bound: 'O',
          hkTime: ph,
          holidays: holidays,
          passengerType: PassengerType.adult,
          className: 'Upper Deck',
        ),
        equals(6.5),
      );

      // Central Lower: Mon 4.0 / Sat 5.6
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '中環線',
          bound: 'O',
          hkTime: mon,
          holidays: holidays,
          passengerType: PassengerType.adult,
          className: 'Lower Deck',
        ),
        equals(4.0),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '中環線',
          bound: 'O',
          hkTime: sat,
          holidays: holidays,
          passengerType: PassengerType.adult,
          className: 'Lower Deck',
        ),
        equals(5.6),
      );

      // Wan Chai: Mon 5.0 / Sat 6.5
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '灣仔線',
          bound: 'O',
          hkTime: mon,
          holidays: holidays,
          passengerType: PassengerType.adult,
        ),
        equals(5.0),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '灣仔線',
          bound: 'O',
          hkTime: sat,
          holidays: holidays,
          passengerType: PassengerType.adult,
        ),
        equals(6.5),
      );

      // 65+ Central Upper Mon 2.9 / Sun 3.9; Child Lower Sat 3.7; JoyYou 60-64 = adult
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '中環線',
          bound: 'O',
          hkTime: mon,
          holidays: holidays,
          passengerType: PassengerType.elderly,
          className: 'Upper Deck',
        ),
        equals(2.9),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '中環線',
          bound: 'O',
          hkTime: sun,
          holidays: holidays,
          passengerType: PassengerType.elderly,
          className: 'Upper Deck',
        ),
        equals(3.9),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '中環線',
          bound: 'O',
          hkTime: sat,
          holidays: holidays,
          passengerType: PassengerType.child,
          className: 'Lower Deck',
        ),
        equals(3.7),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '中環線',
          bound: 'O',
          hkTime: mon,
          holidays: holidays,
          passengerType: PassengerType.elderly,
          className: 'Upper Deck',
          isJoyYou60to64: true,
        ),
        equals(5.0),
      );
    });

    test('End-to-end planRoutes: 中環 -> 尖沙咀 Monday vs Saturday', () async {
      await TransitDatabase.instance.ensureLoaded();
      final central = TransitPlace(
        id: 'c_p7',
        nameZh: '中環七號碼頭',
        nameEn: 'Central Pier 7',
        subtitle: '',
        lat: 22.2869,
        lng: 114.1612,
        category: PlaceCategory.landmark,
      );
      final tst = TransitPlace(
        id: 'tst_sf',
        nameZh: '尖沙咀天星碼頭',
        nameEn: 'Tsim Sha Tsui Star Ferry Pier',
        subtitle: '',
        lat: 22.2938,
        lng: 114.1686,
        category: PlaceCategory.landmark,
      );

      final monOpts = await RoutePlanner.planRoutes(
        central,
        tst,
        departureTimeHk: DateTime(2026, 4, 20, 10, 0),
        fetchLiveEta: false,
      );
      final satOpts = await RoutePlanner.planRoutes(
        central,
        tst,
        departureTimeHk: DateTime(2026, 4, 18, 10, 0),
        fetchLiveEta: false,
      );

      expect(monOpts, isNotEmpty);
      expect(satOpts, isNotEmpty);
    });
  });

  group('Task 22: Saturday & PH-on-Saturday regression', () {
    const holidays = {'20260404', '20260406'}; // 2026-04-04 is Saturday PH

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await FerryFareService.instance.ensureLoaded();
    });

    test('Saturday non-PH uses mon_sat for outlying islands and sat_sun_ph for Star Ferry', () {
      final sat = DateTime(2026, 4, 18, 10, 0);
      final sun = DateTime(2026, 4, 19, 10, 0);

      expect(
        FerryFareService.dayTypeCandidates(sat, holidays),
        equals(const ['sat', 'sat_sun_ph', 'mon_sat', 'weekday', 'daily']),
      );

      expect(
        FerryFareService.instance.resolveFare(
          opCode: 10,
          routeNo: '民光街中環五-新興海傍街長',
          bound: 'O',
          hkTime: sat,
          holidays: holidays,
          passengerType: PassengerType.adult,
        ),
        equals(16.7),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 10,
          routeNo: '民光街中環五-新興海傍街長',
          bound: 'O',
          hkTime: sun,
          holidays: holidays,
          passengerType: PassengerType.adult,
        ),
        equals(24.8),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 10,
          routeNo: '民光街中環六-大嶼山梅窩路',
          bound: 'O',
          hkTime: sat,
          holidays: holidays,
          passengerType: PassengerType.adult,
        ),
        equals(33.5),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 10,
          routeNo: '民光街中環六-露坪街坪洲',
          bound: 'O',
          hkTime: sat,
          holidays: holidays,
          passengerType: PassengerType.adult,
        ),
        equals(31.9),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '中環線',
          bound: 'O',
          hkTime: sat,
          holidays: holidays,
          passengerType: PassengerType.adult,
          className: 'Upper Deck',
        ),
        equals(6.5),
      );
    });

    test('Public holiday falling on Saturday uses sun_ph / sat_sun_ph fare', () {
      final satPh = DateTime(2026, 4, 4, 10, 0);
      expect(
        FerryFareService.dayTypeCandidates(satPh, holidays),
        equals(const ['sun_ph', 'sat_sun_ph', 'daily']),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 10,
          routeNo: '民光街中環五-新興海傍街長',
          bound: 'O',
          hkTime: satPh,
          holidays: holidays,
          passengerType: PassengerType.adult,
        ),
        equals(24.8),
      );
      expect(
        FerryFareService.instance.resolveFare(
          opCode: 9,
          routeNo: '中環線',
          bound: 'O',
          hkTime: satPh,
          holidays: holidays,
          passengerType: PassengerType.adult,
          className: 'Upper Deck',
        ),
        equals(6.5),
      );
    });
  });

  group('Task 23: PlannerController & RouteOptionCard real-flow tests', () {
    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await TransitDatabase.instance.ensureLoaded();
      await FerryFareService.instance.ensureLoaded();
    });

    RouteOption makeFerryOption({
      required String id,
      required TransportMode mode,
      required String routeNo,
      required double adultFare,
    }) {
      return RouteOption(
        id: id,
        title: routeNo,
        legs: [
          RouteLeg(
            mode: mode,
            routeNo: routeNo,
            routeDisplay: routeNo,
            bound: 'O',
            fromName: '中環碼頭',
            toName: '目的地碼頭',
            stopsCount: 2,
            durationMin: 15,
            adultFare: adultFare,
            fullAdultFare: adultFare,
            note: '',
          ),
        ],
        totalTimeMin: 15,
        originalAdultFare: adultFare,
        discountedAdultFare: adultFare,
      );
    }

    test('PlannerController fareFor uses customDepartureHk (Mon/Sat/Sun)', () {
      final ctrl = PlannerController();
      final sfOpt = makeFerryOption(
        id: 'sf_cen',
        mode: TransportMode.starFerry,
        routeNo: '中環線',
        adultFare: 6.5,
      );
      final ccOpt = makeFerryOption(
        id: 'cc_ferry',
        mode: TransportMode.ferry,
        routeNo: '民光街中環五-新興海傍街長',
        adultFare: 24.8,
      );

      final mon = DateTime(2026, 11, 30, 16, 8);
      final sat = DateTime(2026, 11, 28, 16, 8);
      final sun = DateTime(2026, 11, 29, 16, 8);

      // Star Ferry Elderly: Mon 2.0 / Sat 2.0 / Sun 2.0 ($2 Scheme)
      ctrl.passengerType = PassengerType.elderly;
      ctrl.paymentMethod = PaymentMethod.octopus;
      ctrl.customDepartureHk = mon;
      expect(ctrl.fareFor(sfOpt), equals(2.0));
      ctrl.customDepartureHk = sat;
      expect(ctrl.fareFor(sfOpt), equals(2.0));
      ctrl.customDepartureHk = sun;
      expect(ctrl.fareFor(sfOpt), equals(2.0));

      // Star Ferry Adult default = Lower Deck: Mon 4.0 / Sat 5.6; Upper Deck Adult Mon 5.0
      ctrl.passengerType = PassengerType.adult;
      ctrl.customDepartureHk = mon;
      expect(ctrl.fareFor(sfOpt), equals(4.0));
      ctrl.customDepartureHk = sat;
      expect(ctrl.fareFor(sfOpt), equals(5.6));
      ctrl.customDepartureHk = mon;
      ctrl.setFerryClass(sfOpt.id, sfOpt.legs.first, 'Upper Deck');
      expect(ctrl.fareFor(sfOpt), equals(5.0));

      // Cheung Chau Ordinary Adult: Mon 16.7 / Sat 16.7 / Sun 24.8
      ctrl.passengerType = PassengerType.adult;
      ctrl.customDepartureHk = mon;
      expect(ctrl.fareFor(ccOpt), equals(16.7));
      ctrl.customDepartureHk = sat;
      expect(ctrl.fareFor(ccOpt), equals(16.7));
      ctrl.customDepartureHk = sun;
      expect(ctrl.fareFor(ccOpt), equals(24.8));

      // Cheung Chau Elderly: Mon 3.3 / Sun 5.0 ($2 / 20% Scheme)
      ctrl.passengerType = PassengerType.elderly;
      ctrl.customDepartureHk = mon;
      expect(ctrl.fareFor(ccOpt), equals(3.3));
      ctrl.customDepartureHk = sun;
      expect(ctrl.fareFor(ccOpt), equals(5.0));

      // Star Ferry Lower Deck Elderly Mon 2.0
      ctrl.customDepartureHk = mon;
      ctrl.setFerryClass(sfOpt.id, sfOpt.legs.first, 'Lower Deck');
      expect(ctrl.fareFor(sfOpt), equals(2.0));

      // Cheung Chau Fast Elderly Mon 6.6 (32.9 * 0.2 = 6.58 -> 6.6)
      ctrl.setFerryClass(ccOpt.id, ccOpt.legs.first, 'Fast');
      expect(ctrl.fareFor(ccOpt), equals(6.6));

      // Mui Wo Ordinary Elderly Sun 9.7 (48.5 * 0.2 = 9.7)
      final mwOpt = makeFerryOption(
        id: 'mw_ferry',
        mode: TransportMode.ferry,
        routeNo: '民光街中環六-大嶼山梅窩路',
        adultFare: 48.5,
      );
      ctrl.customDepartureHk = sun;
      expect(ctrl.fareFor(mwOpt), equals(9.7));

      // Peng Chau Ordinary Elderly Mon 6.4 (31.9 * 0.2 = 6.38 -> 6.4)
      final pcOpt = makeFerryOption(
        id: 'pc_ferry',
        mode: TransportMode.ferry,
        routeNo: '民光街中環六-露坪街坪洲',
        adultFare: 46.6,
      );
      ctrl.customDepartureHk = mon;
      expect(ctrl.fareFor(pcOpt), equals(6.4));
    });

    testWidgets('RouteOptionCard chip tap updates fare and day label',
        (tester) async {
      final ctrl = PlannerController();
      ctrl.passengerType = PassengerType.adult;
      ctrl.paymentMethod = PaymentMethod.octopus;
      ctrl.customDepartureHk = DateTime(2026, 11, 30, 16, 8); // Monday

      final sfOpt = makeFerryOption(
        id: 'sf_cen_w',
        mode: TransportMode.starFerry,
        routeNo: '中環線',
        adultFare: 6.5,
      );
      final ccOpt = makeFerryOption(
        id: 'cc_ferry_w',
        mode: TransportMode.ferry,
        routeNo: '民光街中環五-新興海傍街長',
        adultFare: 24.8,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnimatedBuilder(
              animation: ctrl,
              builder: (_, __) => ListView(
                children: [
                  RouteOptionCard(
                    route: sfOpt,
                    controller: ctrl,
                    isCheapest: true,
                    isFastest: true,
                    onRefreshLiveEta: () {},
                    onPickPlaceForPlanner: (_, __) {},
                  ),
                  RouteOptionCard(
                    route: ccOpt,
                    controller: ctrl,
                    isCheapest: false,
                    isFastest: false,
                    onRefreshLiveEta: () {},
                    onPickPlaceForPlanner: (_, __) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // Initial Monday fares & labels (default = lowest adult fare: Lower Deck 4.0)
      expect(find.text('\$4.0'), findsWidgets);
      expect(ctrl.fareFor(sfOpt), closeTo(4.0, 0.01));
      expect(find.text('下層・平日'), findsOneWidget);
      expect(find.text('\$16.7'), findsOneWidget);
      expect(find.text('普通位・平日'), findsWidgets);
      expect(find.text('天星'), findsOneWidget);
      expect(find.text('渡輪'), findsOneWidget);
      expect(find.text('中環線 15 分鐘'), findsNothing);
      expect(find.text('長洲線 60 分鐘'), findsNothing);

      // Tap 上層 on Star Ferry card -> $5.0
      await tester.tap(find.text('上層'));
      await tester.pump();
      expect(find.text('\$5.0'), findsWidgets);
      expect(ctrl.fareFor(sfOpt), closeTo(5.0, 0.01));
      expect(find.text('上層・平日'), findsOneWidget);

      // Tap 高速船 on Cheung Chau card -> $32.9 (chip keeps route-only label)
      await tester.tap(find.text('高速船'));
      await tester.pump();
      expect(find.text('\$32.9'), findsOneWidget);
      expect(find.text('高速船・平日'), findsOneWidget);
      expect(find.text('渡輪'), findsOneWidget);
      expect(find.text('長洲線 40 分鐘'), findsNothing);
    });

    testWidgets('Task 24: Chip tap on 高速船 updates elderly fare (3.3 -> 6.6)',
        (tester) async {
      final ctrl = PlannerController();
      ctrl.passengerType = PassengerType.elderly;
      ctrl.paymentMethod = PaymentMethod.octopus;
      ctrl.customDepartureHk = DateTime(2026, 11, 30, 16, 8); // Monday

      final ccOpt = makeFerryOption(
        id: 'cc_ferry_elderly',
        mode: TransportMode.ferry,
        routeNo: '民光街中環五-新興海傍街長',
        adultFare: 24.8,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnimatedBuilder(
              animation: ctrl,
              builder: (_, __) => ListView(
                children: [
                  RouteOptionCard(
                    route: ccOpt,
                    controller: ctrl,
                    isCheapest: true,
                    isFastest: true,
                    onRefreshLiveEta: () {},
                    onPickPlaceForPlanner: (_, __) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.text('\$3.3'), findsOneWidget);
      await tester.tap(find.text('高速船'));
      await tester.pump();
      expect(find.text('\$6.6'), findsOneWidget);
    });





    test('Task 27: P960/P968/HK1/A41/NA10 excluded, normal route 41 not excluded',
        () {
      final ctrl = PlannerController();
      ctrl.passengerType = PassengerType.elderly;
      ctrl.paymentMethod = PaymentMethod.octopus;

      RouteOption makeBus(String routeNo, double fare) {
        return RouteOption(
          id: 'bus_$routeNo',
          title: routeNo,
          legs: [
            RouteLeg(
              mode: TransportMode.kmb,
              routeNo: routeNo,
              routeDisplay: routeNo,
              fromName: 'A',
              toName: 'B',
              stopsCount: 5,
              durationMin: 20,
              adultFare: fare,
              fullAdultFare: fare,
              note: '',
            ),
          ],
          totalTimeMin: 20,
          originalAdultFare: fare,
          discountedAdultFare: fare,
        );
      }

      expect(ctrl.fareFor(makeBus('P960', 32.8)), equals(32.8));
      expect(ctrl.fareFor(makeBus('P968', 36.9)), equals(36.9));
      expect(ctrl.fareFor(makeBus('HK1', 20.0)), equals(20.0));
      expect(ctrl.fareFor(makeBus('A41', 23.4)), equals(23.4));
      expect(ctrl.fareFor(makeBus('NA10', 60.5)), equals(60.5));
      expect(ctrl.fareFor(makeBus('41', 9.4)), equals(2.0));
    });
  });

  group('Batch 6: Planner ferry transfer exemptions', () {
    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await TransitDatabase.instance.ensureLoaded();
      await FerryFareService.instance.ensureLoaded();
    });

    test('Tuen Mun -> Cheung Chau & IFC -> Cheung Chau include ferry leg; Mong Kok -> Sha Tin unchanged', () async {
      final dep = DateTime(2026, 6, 1, 10, 0);
      const cheungChau = TransitPlace(
        id: 'cc',
        nameZh: '長洲',
        nameEn: 'Cheung Chau',
        subtitle: '離島',
        lat: 22.20963,
        lng: 114.02919,
        category: PlaceCategory.landmark,
      );
      const tuenMun = TransitPlace(
        id: 'tm_tai_hing',
        nameZh: '大興花園第一期',
        nameEn: 'Tai Hing Gardens',
        subtitle: '屯門',
        lat: 22.3935,
        lng: 113.9740,
        category: PlaceCategory.landmark,
      );
      const ifc = TransitPlace(
        id: 'ifc',
        nameZh: '國際金融中心',
        nameEn: 'IFC',
        subtitle: '中環',
        lat: 22.2855,
        lng: 114.1577,
        category: PlaceCategory.landmark,
      );
      const mongKok = TransitPlace(
        id: 'mk',
        nameZh: '旺角',
        nameEn: 'Mong Kok',
        subtitle: '九龍',
        lat: 22.3193,
        lng: 114.1694,
        category: PlaceCategory.landmark,
      );
      const shaTin = TransitPlace(
        id: 'st',
        nameZh: '沙田',
        nameEn: 'Sha Tin',
        subtitle: '新界',
        lat: 22.3820,
        lng: 114.1877,
        category: PlaceCategory.landmark,
      );

      final tmToCc = await RoutePlanner.planRoutes(
        tuenMun,
        cheungChau,
        searchRadiusMeters: 400,
        departureTimeHk: dep,
        avoidHighFareRoutesOverride: false,
        fetchLiveEta: false,
      );
      expect(tmToCc, isNotEmpty);
      expect(
        tmToCc.any((o) => o.legs.any((l) => l.mode == TransportMode.ferry)),
        isTrue,
      );

      final ifcToCc = await RoutePlanner.planRoutes(
        ifc,
        cheungChau,
        searchRadiusMeters: 600,
        departureTimeHk: dep,
        avoidHighFareRoutesOverride: false,
        fetchLiveEta: false,
      );
      expect(ifcToCc, isNotEmpty);
      expect(
        ifcToCc.any((o) => o.legs.any((l) => l.mode == TransportMode.ferry)),
        isTrue,
      );

      final mkToSt = await RoutePlanner.planRoutes(
        mongKok,
        shaTin,
        searchRadiusMeters: 400,
        departureTimeHk: dep,
        avoidHighFareRoutesOverride: false,
        fetchLiveEta: false,
      );
      expect(mkToSt.length, inInclusiveRange(1, 10));
      expect(
        mkToSt.every((o) => o.legs.every(
            (l) => l.mode != TransportMode.ferry && l.mode != TransportMode.starFerry)),
        isTrue,
      );
    });
  });
}
