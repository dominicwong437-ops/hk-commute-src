import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_adapter.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_matcher.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_store.dart';
import 'package:hk_transit_app/services/route_planner.dart';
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
      // 1-based boardStopSeq=2, stopsCount=4 -> 0-based boarding=1, alighting=5.
      expect(adapted.first.boardingStopSeq, 1);
      expect(adapted.first.alightingStopSeq, 5);

      expect(adapted.second.routeId, '0|60X|O|1|1262');
      expect(adapted.second.boardingStopId, '376C4835851621D4 ');
      expect(adapted.second.isFullFare, isFalse);
      expect(adapted.second.boardingStopSeq, isNull);
      expect(adapted.second.alightingStopSeq, isNull);
    });

    test('invalid boardStopSeq (< 1) or stopsCount (< 1) become null', () {
      final seqZero = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 12.6,
        boardStopSeq: 0,
        stopsCount: 2,
      );
      final seqNeg = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 12.6,
        boardStopSeq: -1,
        stopsCount: 2,
      );
      final zeroStops = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 12.6,
        boardStopSeq: 2,
        stopsCount: 0,
      );

      final dZero = adaptTransitLegsToV2Descriptor(
        [seqZero],
        db: db,
        isFirstLeg: true,
      )!;
      expect(dZero.boardingStopSeq, isNull);
      expect(dZero.alightingStopSeq, isNull);

      final dNeg = adaptTransitLegsToV2Descriptor(
        [seqNeg],
        db: db,
        isFirstLeg: true,
      )!;
      expect(dNeg.boardingStopSeq, isNull);
      expect(dNeg.alightingStopSeq, isNull);

      final dZeroStops = adaptTransitLegsToV2Descriptor(
        [zeroStops],
        db: db,
        isFirstLeg: true,
      )!;
      expect(dZeroStops.boardingStopSeq, 1);
      expect(dZeroStops.alightingStopSeq, isNull);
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
      final zeroAdultOnly = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 0.0,
        fullAdultFare: 12.6,
      );
      final zeroFullOnly = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 12.6,
        fullAdultFare: 0.0,
      );
      final nanFare = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|60X|O|1|1262',
        adultFare: double.nan,
        fullAdultFare: 14.6,
      );
      final negFull = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|60X|O|1|1262',
        adultFare: 12.6,
        fullAdultFare: -1.0,
      );

      for (final leg in [zeroBoth, zeroAdultOnly, zeroFullOnly, nanFare, negFull]) {
        final desc = adaptTransitLegsToV2Descriptor(
          [leg],
          db: db,
          isFirstLeg: true,
        )!;
        expect(desc.isFullFare, isNull);
      }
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

    test('same route opposite bound (68A|O -> 68A|I) returns noDiscount', () {
      final legOut = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 12.6,
        fullAdultFare: 12.6,
      );
      final legIn = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|I|1|1286',
        adultFare: 12.6,
        fullAdultFare: 12.6,
        stopId: '376C4835851621D4',
      );
      final res = adapter.evaluatePair(
        firstLegs: [legOut],
        secondLegs: [legIn],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 1260,
        leg2FareCents: 1260,
        leg2FullFareCents: 1260,
      );
      expect(res, isA<BbiV2PairNoDiscount>());
    });

    test('negative fare-cent inputs return noDiscount', () {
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

      for (final fares in [
        (-1, 1460, 1460),
        (1260, -1, 1460),
        (1260, 1460, -1),
      ]) {
        final res = adapter.evaluatePair(
          firstLegs: [leg1],
          secondLegs: [leg2],
          travelDate: travelDate,
          passengerType: PassengerType.adult,
          leg1FareCents: fares.$1,
          leg2FareCents: fares.$2,
          leg2FullFareCents: fares.$3,
        );
        expect(res, isA<BbiV2PairNoDiscount>());
      }
    });

    test('mixed MTR+LRT group and multi-leg non-MTR group return noDiscount', () {
      final mtrLeg = RouteLeg(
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
      final lrtLeg = RouteLeg(
        mode: TransportMode.lrt,
        routeNo: '505',
        routeDisplay: '505',
        fromName: 'TUM',
        toName: 'SIA',
        stopsCount: 2,
        durationMin: 6,
        adultFare: 5.0,
        fullAdultFare: 5.0,
        note: '',
        mtrLine: 'LRT',
        mtrFromSta: 'TUM',
        mtrToSta: 'SIA',
      );
      final nlb37 = _busLeg(
        db: db,
        mode: TransportMode.nlb,
        canonicalRouteId: v2Data.legToRouteIds['NLB|37@東涌站轉乘']!.first,
        adultFare: 4.0,
        fullAdultFare: 4.0,
      );

      expect(
        adaptTransitLegsToV2Descriptor(
          [mtrLeg, lrtLeg],
          db: db,
          isFirstLeg: true,
        ),
        isNull,
      );
      expect(
        adapter.evaluatePair(
          firstLegs: [mtrLeg, lrtLeg],
          secondLegs: [nlb37],
          travelDate: travelDate,
          passengerType: PassengerType.adult,
          leg1FareCents: 1700,
          leg2FareCents: 400,
          leg2FullFareCents: 400,
        ),
        isA<BbiV2PairNoDiscount>(),
      );

      final bus1 = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 12.6,
        fullAdultFare: 12.6,
      );
      final bus2 = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|60X|O|1|1262',
        adultFare: 14.6,
        fullAdultFare: 14.6,
        stopId: '376C4835851621D4',
      );
      expect(
        adaptTransitLegsToV2Descriptor(
          [bus1, bus1],
          db: db,
          isFirstLeg: true,
        ),
        isNull,
      );
      expect(
        adapter.evaluatePair(
          firstLegs: [bus1, bus1],
          secondLegs: [bus2],
          travelDate: travelDate,
          passengerType: PassengerType.adult,
          leg1FareCents: 1260,
          leg2FareCents: 1460,
          leg2FullFareCents: 1460,
        ),
        isA<BbiV2PairNoDiscount>(),
      );
    });

    test('R8 converts 1-based RouteLeg sequences to 0-based for both directions and boundary stops', () {
      final a30 = _busLeg(
        db: db,
        mode: TransportMode.lwb,
        canonicalRouteId: v2Data.legToRouteIds['LWB|A30@往梨木樹']!.first,
        adultFare: 19.8,
        fullAdultFare: 19.8,
      );

      // (routeId, toLantauValid1Based, toLantauInvalid1Based, toDisneyValid1Based, toDisneyInvalid1Based)
      const cases = [
        (
          '5|R8|O|1|1453',
          [1],
          [2, 3, 4],
          [2, 3],
          [1, 4],
        ),
        (
          '5|R8|O|2|8769',
          [1, 2],
          [3, 4, 5, 6],
          [3, 4, 5],
          [1, 2, 6],
        ),
      ];

      for (final (
        r8RouteId,
        toLantauOk,
        toLantauBad,
        toDisneyOk,
        toDisneyBad,
      ) in cases) {
        // Outbound to Lantau Link (R0943: LWB|A30 -> LWB|R8@往青嶼幹線轉車站).
        for (final boardSeq1Based in toLantauOk) {
          final r8 = _busLeg(
            db: db,
            mode: TransportMode.lwb,
            canonicalRouteId: r8RouteId,
            adultFare: 7.5,
            fullAdultFare: 7.5,
            boardStopSeq: boardSeq1Based,
            stopsCount: 1,
          );
          final res = adapter.evaluatePair(
            firstLegs: [a30],
            secondLegs: [r8],
            travelDate: travelDate,
            passengerType: PassengerType.adult,
            leg1FareCents: 1980,
            leg2FareCents: 750,
            leg2FullFareCents: 750,
          );
          expect(
            res,
            isA<BbiV2PairApplied>(),
            reason: 'Expected R0943 match for $r8RouteId 1-based seq=$boardSeq1Based',
          );
          expect((res as BbiV2PairApplied).ruleId, 'R0943');
          expect(res.secondLegPayableCents, 450);
        }

        // Inbound to Disneyland (R0942: LWB|A30 -> LWB|R8@往迪士尼樂園).
        for (final boardSeq1Based in toDisneyOk) {
          final r8 = _busLeg(
            db: db,
            mode: TransportMode.lwb,
            canonicalRouteId: r8RouteId,
            adultFare: 7.5,
            fullAdultFare: 7.5,
            boardStopSeq: boardSeq1Based,
            stopsCount: 1,
          );
          final res = adapter.evaluatePair(
            firstLegs: [a30],
            secondLegs: [r8],
            travelDate: travelDate,
            passengerType: PassengerType.adult,
            leg1FareCents: 1980,
            leg2FareCents: 750,
            leg2FullFareCents: 750,
          );
          expect(
            res,
            isA<BbiV2PairApplied>(),
            reason: 'Expected R0942 match for $r8RouteId 1-based seq=$boardSeq1Based',
          );
          expect((res as BbiV2PairApplied).ruleId, 'R0942');
          expect(res.secondLegPayableCents, 450);
        }

        // Verify boundary stops are mutually exclusive between the two directions.
        for (final boardSeq1Based in toLantauBad) {
          final r8 = _busLeg(
            db: db,
            mode: TransportMode.lwb,
            canonicalRouteId: r8RouteId,
            adultFare: 7.5,
            fullAdultFare: 7.5,
            boardStopSeq: boardSeq1Based,
            stopsCount: 1,
          );
          final desc = adaptTransitLegsToV2Descriptor(
            [r8],
            db: db,
            isFirstLeg: false,
          )!;
          final matches = matcher.match(
            adaptTransitLegsToV2Descriptor([a30], db: db, isFirstLeg: true)!,
            desc,
            travelDate: travelDate,
          );
          expect(
            matches.any((r) => r.ruleId == 'R0943'),
            isFalse,
            reason: 'Did not expect R0943 for $r8RouteId 1-based seq=$boardSeq1Based',
          );
        }

        for (final boardSeq1Based in toDisneyBad) {
          final r8 = _busLeg(
            db: db,
            mode: TransportMode.lwb,
            canonicalRouteId: r8RouteId,
            adultFare: 7.5,
            fullAdultFare: 7.5,
            boardStopSeq: boardSeq1Based,
            stopsCount: 1,
          );
          final desc = adaptTransitLegsToV2Descriptor(
            [r8],
            db: db,
            isFirstLeg: false,
          )!;
          final matches = matcher.match(
            adaptTransitLegsToV2Descriptor([a30], db: db, isFirstLeg: true)!,
            desc,
            travelDate: travelDate,
          );
          expect(
            matches.any((r) => r.ruleId == 'R0942'),
            isFalse,
            reason: 'Did not expect R0942 for $r8RouteId 1-based seq=$boardSeq1Based',
          );
        }
      }
    });
  });

  group('groupJourneyLegsForBbiV2', () {
    RouteLeg walkLeg({String routeNo = '步行', bool isTransfer = false}) =>
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: routeNo,
          routeDisplay: routeNo,
          fromName: 'A',
          toName: 'B',
          stopsCount: 0,
          durationMin: 3,
          adultFare: 0,
          fullAdultFare: 0,
          note: '',
          isTransferLeg: isTransfer,
        );

    RouteLeg mtrLeg(String line, String fromSta, String toSta) => RouteLeg(
          mode: TransportMode.mtr,
          routeNo: line,
          routeDisplay: line,
          fromName: fromSta,
          toName: toSta,
          stopsCount: 2,
          durationMin: 6,
          adultFare: 10.0,
          fullAdultFare: 10.0,
          note: '',
          mtrLine: line,
          mtrFromSta: fromSta,
          mtrToSta: toSta,
        );

    TransitPlace place(String id, String name, double lat, double lng) =>
        TransitPlace(
          id: id,
          nameZh: name,
          nameEn: name,
          lat: lat,
          lng: lng,
          category: PlaceCategory.landmark,
          subtitle: '',
        );

    test('empty list and walk-only return empty groups', () {
      expect(groupJourneyLegsForBbiV2(const []), isEmpty);
      expect(
        groupJourneyLegsForBbiV2([walkLeg(), walkLeg(routeNo: '站內轉線')]),
        isEmpty,
      );
    });

    test('bus-MTR-bus preserves original indices and groups across in-station walk', () {
      final bus1 = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|68A|O|1|1286',
        adultFare: 12.6,
      );
      final bus2 = _busLeg(
        db: db,
        mode: TransportMode.kmb,
        canonicalRouteId: '0|60X|O|1|1262',
        adultFare: 14.6,
      );
      final legs = [
        walkLeg(), // 0
        bus1, // 1
        walkLeg(isTransfer: true), // 2 (out-of-station)
        mtrLeg('EAL', 'SHT', 'ADM'), // 3
        walkLeg(routeNo: '站內轉線', isTransfer: true), // 4 (in-station)
        mtrLeg('ISL', 'ADM', 'CEN'), // 5
        walkLeg(isTransfer: true), // 6 (out-of-station)
        bus2, // 7
        walkLeg(), // 8
      ];

      final groups = groupJourneyLegsForBbiV2(legs);
      expect(groups.length, 3);
      expect(groups[0].indices, [1]);
      expect(groups[0].legs, [bus1]);
      expect(groups[1].indices, [3, 5]);
      expect(groups[1].legs.map((l) => l.mtrLine).toList(), ['EAL', 'ISL']);
      expect(groups[2].indices, [7]);
      expect(groups[2].legs, [bus2]);
    });

    test('out-of-station walk splits MTR legs into separate groups', () {
      final legs = [
        mtrLeg('EAL', 'SHT', 'MKK'), // 0
        walkLeg(routeNo: '步行', isTransfer: true), // 1 (out-of-station)
        mtrLeg('TWL', 'MOK', 'CEN'), // 2
      ];
      final groups = groupJourneyLegsForBbiV2(legs);
      expect(groups.length, 2);
      expect(groups[0].indices, [0]);
      expect(groups[1].indices, [2]);
    });

    test('LRT next to MTR stays in separate groups', () {
      final lrt = RouteLeg(
        mode: TransportMode.lrt,
        routeNo: '505',
        routeDisplay: '505',
        fromName: 'TUM',
        toName: 'SIA',
        stopsCount: 2,
        durationMin: 6,
        adultFare: 5.0,
        fullAdultFare: 5.0,
        note: '',
        mtrLine: 'LRT',
        mtrFromSta: 'TUM',
        mtrToSta: 'SIA',
      );
      final legs = [
        mtrLeg('TML', 'TWF', 'TUM'), // 0
        walkLeg(routeNo: '步行', isTransfer: true), // 1
        lrt, // 2
        walkLeg(routeNo: '站內轉線', isTransfer: true), // 3
        mtrLeg('TML', 'TUM', 'MEF'), // 4
      ];
      final groups = groupJourneyLegsForBbiV2(legs);
      expect(groups.length, 3);
      expect(groups[0].indices, [0]);
      expect(groups[1].indices, [2]);
      expect(groups[1].legs.single.mode, TransportMode.lrt);
      expect(groups[2].indices, [4]);
    });

    test('real RoutePlanner: MTR line change and AEL route preserve all lines and indices', () async {
      final refTime = DateTime(2026, 12, 25, 9, 0);

      // 1) MTR route with a line change (Sha Tin -> Central).
      final lineChangeOpts = await RoutePlanner.planRoutes(
        place('st', 'Sha Tin', 22.3820, 114.1878),
        place('cen', 'Central', 22.2820, 114.1583),
        departureTimeHk: refTime,
        fetchLiveEta: false,
      );
      RouteOption? lineChangeOpt;
      BbiV2LegGroup? lineChangeMtrGroup;
      for (final opt in lineChangeOpts) {
        final groups = groupJourneyLegsForBbiV2(opt.legs);
        for (final g in groups) {
          final lines = g.legs
              .where((l) => l.mode == TransportMode.mtr && l.mtrLine != null)
              .map((l) => l.mtrLine!)
              .toSet();
          if (lines.length >= 2) {
            lineChangeOpt = opt;
            lineChangeMtrGroup = g;
            break;
          }
        }
        if (lineChangeOpt != null) break;
      }
      expect(lineChangeOpt, isNotNull);
      expect(lineChangeMtrGroup, isNotNull);
      for (int k = 0; k < lineChangeMtrGroup!.legs.length; k++) {
        expect(
          lineChangeOpt!.legs[lineChangeMtrGroup.indices[k]],
          same(lineChangeMtrGroup.legs[k]),
        );
      }
      final expectedLines = lineChangeOpt!.legs
          .where((l) => l.mode == TransportMode.mtr && l.mtrLine != null)
          .map((l) => l.mtrLine!)
          .toSet();
      final lineChangeDesc = adaptTransitLegsToV2Descriptor(
        lineChangeMtrGroup.legs,
        db: db,
        isFirstLeg: true,
      )!;
      expect(lineChangeDesc.lines, expectedLines);

      // 2) MTR route containing AEL (Hong Kong Sta -> Airport Sta).
      final aelOpts = await RoutePlanner.planRoutes(
        place('hok', 'Hong Kong Sta', 22.2850, 114.1583),
        place('air', 'Airport Sta', 22.3160, 113.9367),
        departureTimeHk: refTime,
        fetchLiveEta: false,
      );
      RouteOption? aelOpt;
      BbiV2LegGroup? aelMtrGroup;
      for (final opt in aelOpts) {
        final groups = groupJourneyLegsForBbiV2(opt.legs);
        for (final g in groups) {
          final lines = g.legs
              .where((l) => l.mode == TransportMode.mtr && l.mtrLine != null)
              .map((l) => l.mtrLine!)
              .toSet();
          if (lines.contains('AEL')) {
            aelOpt = opt;
            aelMtrGroup = g;
            break;
          }
        }
        if (aelOpt != null) break;
      }
      expect(aelOpt, isNotNull);
      expect(aelMtrGroup, isNotNull);
      for (int k = 0; k < aelMtrGroup!.legs.length; k++) {
        expect(
          aelOpt!.legs[aelMtrGroup.indices[k]],
          same(aelMtrGroup.legs[k]),
        );
      }
      final aelDesc = adaptTransitLegsToV2Descriptor(
        aelMtrGroup.legs,
        db: db,
        isFirstLeg: true,
      )!;
      expect(aelDesc.lines, contains('AEL'));
      final expectedAelLines = aelMtrGroup.legs
          .where((l) => l.mode == TransportMode.mtr && l.mtrLine != null)
          .map((l) => l.mtrLine!)
          .toSet();
      expect(aelDesc.lines, expectedAelLines);
    });
  });

  group('LRT routeId real-asset evaluation', () {
    RouteLeg mtrYulLeg({String from = 'YUL', String to = 'MEF'}) => RouteLeg(
          mode: TransportMode.mtr,
          routeNo: 'TML',
          routeDisplay: 'TML',
          fromName: from,
          toName: to,
          stopsCount: 3,
          durationMin: 12,
          adultFare: 20.8,
          fullAdultFare: 20.8,
          note: '',
          mtrLine: 'TML',
          mtrFromSta: from,
          mtrToSta: to,
        );

    test('LRT 610/614/615 carry routeId while heavy-rail MTR stays null', () {
      for (final rno in ['610', '614', '615']) {
        final lrt = _busLeg(
          db: db,
          mode: TransportMode.lrt,
          canonicalRouteId: '6|$rno|O|1|',
          adultFare: 5.3,
        );
        final desc = adaptTransitLegsToV2Descriptor(
          [lrt],
          db: db,
          isFirstLeg: true,
        )!;
        expect(desc.routeId, '6|$rno|O|1|');
        expect(desc.isLightRail, isTrue);
      }

      final mtrDesc = adaptTransitLegsToV2Descriptor(
        [mtrYulLeg()],
        db: db,
        isFirstLeg: false,
      )!;
      expect(mtrDesc.routeId, isNull);
    });

    test('LRT 610/614/615 -> TML at Yuen Long applies R3600', () {
      final mtr = mtrYulLeg(from: 'YUL', to: 'MEF');
      for (final rno in ['610', '614', '615']) {
        final lrt = _busLeg(
          db: db,
          mode: TransportMode.lrt,
          canonicalRouteId: '6|$rno|O|1|',
          adultFare: 5.3,
        );
        final res = adapter.evaluatePair(
          firstLegs: [lrt],
          secondLegs: [mtr],
          travelDate: travelDate,
          passengerType: PassengerType.adult,
          leg1FareCents: 530,
          leg2FareCents: 2080,
          leg2FullFareCents: 2080,
        );
        expect(res, isA<BbiV2PairApplied>());
        final applied = res as BbiV2PairApplied;
        expect(applied.ruleId, 'R3600');
        expect(applied.secondLegPayableCents, 1550);
      }
    });

    test('LRT fare above 5.4 yields full second-leg payable under R3600', () {
      final lrt = _busLeg(
        db: db,
        mode: TransportMode.lrt,
        canonicalRouteId: '6|610|O|1|',
        adultFare: 6.0,
      );
      final mtr = mtrYulLeg(from: 'YUL', to: 'MEF');
      final res = adapter.evaluatePair(
        firstLegs: [lrt],
        secondLegs: [mtr],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 600,
        leg2FareCents: 2080,
        leg2FullFareCents: 2080,
      );
      expect(res, isA<BbiV2PairApplied>());
      final applied = res as BbiV2PairApplied;
      expect(applied.ruleId, 'R3600');
      expect(applied.secondLegPayableCents, 2080);
    });

    test('LRT -> TML at wrong entry station returns noDiscount', () {
      final lrt = _busLeg(
        db: db,
        mode: TransportMode.lrt,
        canonicalRouteId: '6|610|O|1|',
        adultFare: 5.3,
      );
      final mtr = mtrYulLeg(from: 'MEF', to: 'MOK');
      final res = adapter.evaluatePair(
        firstLegs: [lrt],
        secondLegs: [mtr],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 530,
        leg2FareCents: 2080,
        leg2FullFareCents: 2080,
      );
      expect(res, isA<BbiV2PairNoDiscount>());
    });

    test('MTR -> LRT at Yuen Long applies R3602 (LR_PAY_ABOVE 5.4)', () {
      final mtr = mtrYulLeg(from: 'MEF', to: 'YUL');
      final lrt = _busLeg(
        db: db,
        mode: TransportMode.lrt,
        canonicalRouteId: '6|610|O|1|',
        adultFare: 6.0,
      );
      final aboveRes = adapter.evaluatePair(
        firstLegs: [mtr],
        secondLegs: [lrt],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 2080,
        leg2FareCents: 600,
        leg2FullFareCents: 600,
      );
      expect(aboveRes, isA<BbiV2PairApplied>());
      expect((aboveRes as BbiV2PairApplied).ruleId, 'R3602');
      expect(aboveRes.secondLegPayableCents, 60);

      final underRes = adapter.evaluatePair(
        firstLegs: [mtr],
        secondLegs: [lrt],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 2080,
        leg2FareCents: 530,
        leg2FullFareCents: 530,
      );
      expect(underRes, isA<BbiV2PairApplied>());
      expect((underRes as BbiV2PairApplied).ruleId, 'R3602');
      expect(underRes.secondLegPayableCents, 0);
    });

    test('LRT -> same LRT route returns noDiscount', () {
      final lrt = _busLeg(
        db: db,
        mode: TransportMode.lrt,
        canonicalRouteId: '6|610|O|1|',
        adultFare: 5.3,
      );
      final res = adapter.evaluatePair(
        firstLegs: [lrt],
        secondLegs: [lrt],
        travelDate: travelDate,
        passengerType: PassengerType.adult,
        leg1FareCents: 530,
        leg2FareCents: 530,
        leg2FullFareCents: 530,
      );
      expect(res, isA<BbiV2PairNoDiscount>());
    });
  });
}
