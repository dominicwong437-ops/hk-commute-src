import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_adapter.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_matcher.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_store.dart';
import 'package:hk_transit_app/services/transit_database.dart';

int _findRouteIdx(TransitDatabase db, String canonicalRouteId) {
  final parts = canonicalRouteId.split('|');
  final opCode = int.parse(parts[0]);
  final routeNo = parts[1];
  final bound = parts[2];
  final serviceType = parts[3];
  final gtfsId = parts[4];
  for (int i = 0; i < db.routes.length; i++) {
    final r = db.routes[i];
    if (r.opCode == opCode &&
        r.routeNo == routeNo &&
        r.bound == bound &&
        r.serviceType == serviceType &&
        r.gtfsId == gtfsId) {
      return i;
    }
  }
  throw StateError('Route not found in TransitDatabase: $canonicalRouteId');
}

RouteLeg _busLeg({
  required TransitDatabase db,
  required TransportMode mode,
  required String canonicalRouteId,
  required double adultFare,
  double? fullAdultFare,
  String? stopId,
  int? boardStopSeq,
  int stopsCount = 3,
}) {
  final routeIdx = _findRouteIdx(db, canonicalRouteId);
  final route = db.routes[routeIdx];
  return RouteLeg(
    mode: mode,
    routeIdx: routeIdx,
    routeNo: route.routeNo,
    routeDisplay: route.routeNo,
    fromName: 'A',
    toName: 'B',
    stopsCount: stopsCount,
    durationMin: 10,
    adultFare: adultFare,
    fullAdultFare: fullAdultFare ?? adultFare,
    note: '',
    stopId: stopId,
    boardStopSeq: boardStopSeq,
  );
}

void main() {
  late TransitDatabase db;
  late BbiRulesV2Data v2Data;
  late BbiRulesV2Matcher matcher;
  late BbiRulesV2Adapter adapter;

  final travelDate = DateTime(2026, 12, 25);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await TransitDatabase.instance.ensureLoaded();
    db = TransitDatabase.instance;
    final bytes = await File('assets/bbi_rules_v2.bin').readAsBytes();
    v2Data = BbiRulesV2Store.parseBytes(bytes);
    matcher = BbiRulesV2Matcher(v2Data);
    adapter = BbiRulesV2Adapter(matcher: matcher, db: db);
  });

  group('Descriptor adaptation', () {
    test('preserves untrimmed boardingStopId, stop sequences, and integer-cent isFullFare', () {
      final leg1 = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 12.6,
        fullAdultFare: 12.6,
        stopId: ' STOP_A ',
        boardStopSeq: 2,
        stopsCount: 4,
      );
      final leg2 = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|60X|O|1|1262',
        adultFare: 11.1,
        fullAdultFare: 14.6,
        stopId: '376C4835851621D4 ',
      );

      final adapted = adaptLegPairToV2(
        firstLegs: [leg1],
        secondLegs: [leg2],
        db: db,
      )!;

      expect(adapted.first.routeId, '0|68A|O|1|1286');
      expect(adapted.first.boardingStopId, ' STOP_A ');
      expect(adapted.first.isFullFare, isTrue);
      expect(adapted.first.boardingStopSeq, 2);
      expect(adapted.first.alightingStopSeq, 6);

      expect(adapted.second.routeId, '0|60X|O|1|1262');
      expect(adapted.second.boardingStopId, '376C4835851621D4 ');
      expect(adapted.second.isFullFare, isFalse);
      expect(adapted.second.boardingStopSeq, isNull);
      expect(adapted.second.alightingStopSeq, isNull);
    });

    test('missing/zero/invalid fares keep isFullFare null and never become 0', () {
      expect(toBbiV2NonNegativeCents(null), isNull);
      expect(toBbiV2NonNegativeCents(double.nan), isNull);
      expect(toBbiV2NonNegativeCents(-1.0), isNull);
      expect(toBbiV2NonNegativeCents(0.0), 0);

      final zeroBoth = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 0.0,
        fullAdultFare: 0.0,
      );
      final nanFare = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|60X|O|1|1262',
        adultFare: double.nan,
        fullAdultFare: 14.6,
      );

      final adapted = adaptLegPairToV2(
        firstLegs: [zeroBoth],
        secondLegs: [nanFare],
        db: db,
      )!;
      expect(adapted.first.isFullFare, isNull);
      expect(adapted.second.isFullFare, isNull);
    });

    test('unmerged consecutive MTR legs collect all lines and side station code', () {
      final mtrLeg1 = RouteLeg(
        mode: TransportMode.mtr,
        routeNo: 'EAL',
        routeDisplay: 'EAL',
        fromName: 'SHT',
        toName: 'HKG',
        stopsCount: 5,
        durationMin: 20,
        adultFare: 12.0,
        fullAdultFare: 12.0,
        note: '',
        mtrLine: 'EAL',
        mtrFromSta: 'SHT',
        mtrToSta: 'HKG',
      );
      final mtrLeg2 = RouteLeg(
        mode: TransportMode.mtr,
        routeNo: 'AEL',
        routeDisplay: 'AEL',
        fromName: 'HKG',
        toName: 'TUC',
        stopsCount: 2,
        durationMin: 18,
        adultFare: 110.0,
        fullAdultFare: 110.0,
        note: '',
        mtrLine: 'AEL',
        mtrFromSta: 'HKG',
        mtrToSta: 'TUC',
      );

      final asFirst = adaptTransitLegsToV2Descriptor(
        [mtrLeg1, mtrLeg2],
        db: db,
        isFirstLeg: true,
      )!;
      expect(asFirst.operator, 'MTR');
      expect(asFirst.lines, {'EAL', 'AEL'});
      expect(asFirst.stationCodes, {'TUC'});
      expect(asFirst.routeId, isNull);
      expect(asFirst.boardingStopId, isNull);
      expect(asFirst.isFullFare, isNull);

      final asSecond = adaptTransitLegsToV2Descriptor(
        [mtrLeg1, mtrLeg2],
        db: db,
        isFirstLeg: false,
      )!;
      expect(asSecond.lines, {'EAL', 'AEL'});
      expect(asSecond.stationCodes, {'SHT'});
    });

    test('walk mode returns null descriptor and noDiscount', () {
      final walk = RouteLeg(
        mode: TransportMode.walk,
        routeNo: '',
        routeDisplay: 'Walk',
        fromName: 'A',
        toName: 'B',
        stopsCount: 0,
        durationMin: 3,
        adultFare: 0,
        fullAdultFare: 0,
        note: '',
      );
      expect(
        adaptTransitLegsToV2Descriptor([walk], db: db, isFirstLeg: true),
        isNull,
      );
      final result = adapter.evaluatePair(
        firstLegs: [walk],
        secondLegs: [walk],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 0,
        leg2FareCents: 0,
        leg2FullFareCents: 0,
      );
      expect(result, isA<BbiV2PairNoDiscount>());
    });
  });

  group('Real asset evaluation (assets/bbi_rules_v2.bin)', () {
    test('68A -> 60X full fare applies S0001 (270 cents); sectional applies R0061 (difference only)', () {
      final leg1Full = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 12.6,
        fullAdultFare: 12.6,
      );
      final leg2 = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|60X|O|1|1262',
        adultFare: 14.6,
        fullAdultFare: 14.6,
        stopId: '376C4835851621D4',
      );

      final fullRes = adapter.evaluatePair(
        firstLegs: [leg1Full],
        secondLegs: [leg2],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 1260,
        leg2FareCents: 1460,
        leg2FullFareCents: 1460,
      );
      expect(fullRes, isA<BbiV2PairApplied>());
      final fullApplied = fullRes as BbiV2PairApplied;
      expect(fullApplied.ruleId, 'S0001');
      expect(fullApplied.secondLegPayableCents, 270);

      final leg1Sectional = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 11.1,
        fullAdultFare: 12.6,
      );
      final sectionalRes = adapter.evaluatePair(
        firstLegs: [leg1Sectional],
        secondLegs: [leg2],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 1110,
        leg2FareCents: 1460,
        leg2FullFareCents: 1460,
      );
      expect(sectionalRes, isA<BbiV2PairApplied>());
      final sectionalApplied = sectionalRes as BbiV2PairApplied;
      expect(sectionalApplied.ruleId, 'R0061');
      expect(sectionalApplied.secondLegPayableCents, 350);
    });

    test('N2 rules S0011 and S0012 apply at designated stop IDs', () {
      final leg57M = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: v2Data.legToRouteIds['KMB|57M@往屯門(山景邨)']!.first,
        adultFare: 10.6,
        fullAdultFare: 10.6,
      );
      final leg53 = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: v2Data.legToRouteIds['KMB|53@往元朗 形點']!.first,
        adultFare: 12.2,
        fullAdultFare: 12.2,
        stopId: '872110C8ADA14DA1',
      );
      final leg68AIn = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: v2Data.legToRouteIds['KMB|68A@往朗屏邨']!.first,
        adultFare: 12.1,
        fullAdultFare: 12.1,
        stopId: '872110C8ADA14DA1',
      );

      final s0011Res = adapter.evaluatePair(
        firstLegs: [leg57M],
        secondLegs: [leg53],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 1060,
        leg2FareCents: 1220,
        leg2FullFareCents: 1220,
      );
      expect(s0011Res, isA<BbiV2PairApplied>());
      expect((s0011Res as BbiV2PairApplied).ruleId, 'S0011');
      expect(s0011Res.secondLegPayableCents, 160);

      final s0012Res = adapter.evaluatePair(
        firstLegs: [leg57M],
        secondLegs: [leg68AIn],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 1060,
        leg2FareCents: 1210,
        leg2FullFareCents: 1210,
      );
      expect(s0012Res, isA<BbiV2PairApplied>());
      expect((s0012Res as BbiV2PairApplied).ruleId, 'S0012');
      expect(s0012Res.secondLegPayableCents, 150);
    });

    test('same route returns noDiscount', () {
      final leg = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 12.6,
        fullAdultFare: 12.6,
        stopId: '376C4835851621D4',
      );
      final res = adapter.evaluatePair(
        firstLegs: [leg],
        secondLegs: [leg],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 1260,
        leg2FareCents: 1260,
        leg2FullFareCents: 1260,
      );
      expect(res, isA<BbiV2PairNoDiscount>());
    });

    test('AEL as second MTR line returns noDiscount', () {
      final nlb37RouteId = v2Data.legToRouteIds['NLB|37@東涌站轉乘']!.first;
      final nlb37 = _busLeg(
        db: db,
        mode: TransportMode.nlb,
        canonicalRouteId: nlb37RouteId,
        adultFare: 4.0,
        fullAdultFare: 4.0,
      );
      final ealOnly = RouteLeg(
        mode: TransportMode.mtr,
        routeNo: 'EAL',
        routeDisplay: 'EAL',
        fromName: 'SHT',
        toName: 'TUC',
        stopsCount: 5,
        durationMin: 20,
        adultFare: 12.0,
        fullAdultFare: 12.0,
        note: '',
        mtrLine: 'EAL',
        mtrFromSta: 'SHT',
        mtrToSta: 'TUC',
      );

      final withoutAel = adapter.evaluatePair(
        firstLegs: [ealOnly],
        secondLegs: [nlb37],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 1200,
        leg2FareCents: 400,
        leg2FullFareCents: 400,
      );
      expect(withoutAel, isA<BbiV2PairApplied>());
      expect((withoutAel as BbiV2PairApplied).ruleId, 'R1865');
      expect(withoutAel.secondLegPayableCents, 300);

      final ealFirst = RouteLeg(
        mode: TransportMode.mtr,
        routeNo: 'EAL',
        routeDisplay: 'EAL',
        fromName: 'SHT',
        toName: 'HKG',
        stopsCount: 4,
        durationMin: 15,
        adultFare: 12.0,
        fullAdultFare: 12.0,
        note: '',
        mtrLine: 'EAL',
        mtrFromSta: 'SHT',
        mtrToSta: 'HKG',
      );
      final aelSecond = RouteLeg(
        mode: TransportMode.mtr,
        routeNo: 'AEL',
        routeDisplay: 'AEL',
        fromName: 'HKG',
        toName: 'TUC',
        stopsCount: 2,
        durationMin: 18,
        adultFare: 110.0,
        fullAdultFare: 110.0,
        note: '',
        mtrLine: 'AEL',
        mtrFromSta: 'HKG',
        mtrToSta: 'TUC',
      );
      final withAelSecond = adapter.evaluatePair(
        firstLegs: [ealFirst, aelSecond],
        secondLegs: [nlb37],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 11000,
        leg2FareCents: 400,
        leg2FullFareCents: 400,
      );
      expect(withAelSecond, isA<BbiV2PairNoDiscount>());
    });

    test('child and student passenger types return noDiscount', () {
      final leg1 = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 12.6,
        fullAdultFare: 12.6,
      );
      final leg2 = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|60X|O|1|1262',
        adultFare: 14.6,
        fullAdultFare: 14.6,
        stopId: '376C4835851621D4',
      );

      for (final type in [PassengerType.child, PassengerType.student]) {
        final res = adapter.evaluatePair(
          firstLegs: [leg1],
          secondLegs: [leg2],
          travelDate: travelDate,
          passengerType: type,
          leg1FareCents: 1260,
          leg2FareCents: 1460,
          leg2FullFareCents: 1460,
        );
        expect(res, isA<BbiV2PairNoDiscount>());
      }
    });

    test('missing fare returns noDiscount (never coerced to 0)', () {
      final leg1 = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 12.6,
        fullAdultFare: 12.6,
      );
      final leg2 = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|60X|O|1|1262',
        adultFare: 14.6,
        fullAdultFare: 14.6,
        stopId: '376C4835851621D4',
      );

      final missingLeg1 = adapter.evaluatePair(
        firstLegs: [leg1],
        secondLegs: [leg2],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: null,
        leg2FareCents: 1460,
        leg2FullFareCents: 1460,
      );
      expect(missingLeg1, isA<BbiV2PairNoDiscount>());

      final missingLeg2 = adapter.evaluatePair(
        firstLegs: [leg1],
        secondLegs: [leg2],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 1260,
        leg2FareCents: null,
        leg2FullFareCents: 1460,
      );
      expect(missingLeg2, isA<BbiV2PairNoDiscount>());
    });

    test('trailing-space leg key matches via exact untrimmed key', () {
      const trailingKey = 'KMB|281@往新田圍 ';
      expect(v2Data.legToRouteIds.containsKey(trailingKey), isTrue);
      expect(v2Data.legToRouteIds.containsKey(trailingKey.trim()), isFalse);

      final kmb281RouteId = v2Data.legToRouteIds[trailingKey]!.first;
      final lwbA31RouteId =
          v2Data.legToRouteIds['LWB|A31@往機場(地面運輸中心)']!.first;

      final leg1 = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: kmb281RouteId,
        adultFare: 5.0,
        fullAdultFare: 5.0,
      );
      final leg2 = _busLeg(
        db: db,
        mode: TransportMode.lwb,
        canonicalRouteId: lwbA31RouteId,
        adultFare: 19.8,
        fullAdultFare: 19.8,
      );

      final res = adapter.evaluatePair(
        firstLegs: [leg1],
        secondLegs: [leg2],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 500,
        leg2FareCents: 1980,
        leg2FullFareCents: 1980,
      );
      expect(res, isA<BbiV2PairApplied>());
      final applied = res as BbiV2PairApplied;
      expect(applied.ruleId, 'R0001');
      expect(applied.secondLegPayableCents, 1480);
    });
  });
}
