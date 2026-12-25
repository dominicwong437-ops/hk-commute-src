import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/bbi_rule_engine.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_adapter.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_store.dart';
import 'package:hk_transit_app/services/fare_calculator.dart';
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

RouteLeg _busLeg(
  TransitDatabase db,
  TransportMode mode,
  String canonicalRouteId, {
  required double adultFare,
  double? fullAdultFare,
  String? stopId,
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
    stopsCount: 3,
    durationMin: 10,
    adultFare: adultFare,
    fullAdultFare: fullAdultFare ?? adultFare,
    note: '',
    stopId: stopId,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TransitDatabase db;
  late Uint8List realV2Bytes;
  late BbiRulesV2Data realV2Data;
  final travelDate = DateTime(2026, 12, 25);

  setUpAll(() async {
    await TransitDatabase.instance.ensureLoaded();
    await BbiRuleEngine.instance.ensureLoaded();
    db = TransitDatabase.instance;
    realV2Bytes = await File(kBbiRulesV2AssetPath).readAsBytes();
    realV2Data = BbiRulesV2Store.parseBytes(realV2Bytes);
  });

  tearDown(() async {
    db.setBbiRulesV2StoreForTest(BbiRulesV2Store(engine: 'legacy'));
    await db.loadBbiRulesV2IfEnabled();
  });

  Future<void> enableV2() async {
    final store = BbiRulesV2Store(
      engine: 'v2',
      byteLoader: () async => realV2Bytes,
    );
    db.setBbiRulesV2StoreForTest(store);
    await db.loadBbiRulesV2IfEnabled();
    expect(db.bbiRulesV2Data, isNotNull);
  }

  void disableV2() {
    db.setBbiRulesV2StoreForTest(BbiRulesV2Store(engine: 'legacy'));
    expect(db.bbiRulesV2Data, isNull);
  }

  test('bbiRulesV2Data null returns results identical to legacy evaluate', () {
    disableV2();
    final legs = [
      _busLeg(db, TransportMode.kmb, '0|68A|O|1|1286', adultFare: 12.6),
      _busLeg(
        db,
        TransportMode.kmb,
        '0|60X|O|1|1262',
        adultFare: 14.6,
        stopId: '376C4835851621D4',
      ),
    ];
    final legacy = BbiRuleEngine.instance.evaluate(
      legs: legs,
      paymentMethod: PaymentMethod.octopus,
    );
    final result = FareCalculator.calculateAdultWithBbi(
      legs,
      paymentMethod: PaymentMethod.octopus,
      travelDate: travelDate,
    );
    expect(result.originalAdultFare, legacy.originalAdultFare);
    expect(result.discountedAdultFare, legacy.discountedAdultFare);
    expect(result.description, legacy.description);
  });

  test('v2 68A -> 60X full fare applies S0001 and computes integer-cent total', () async {
    await enableV2();
    final legs = [
      _busLeg(db, TransportMode.kmb, '0|68A|O|1|1286', adultFare: 12.6),
      _busLeg(
        db,
        TransportMode.kmb,
        '0|60X|O|1|1262',
        adultFare: 14.6,
        stopId: '376C4835851621D4',
      ),
    ];
    final res = FareCalculator.calculateAdultWithBbi(
      legs,
      paymentMethod: PaymentMethod.octopus,
      travelDate: travelDate,
    );
    expect(res.originalAdultFare, 27.2);
    // S0001 payable = 1460 - 1260 + 70 = 270 cents; saving = 1190 cents; total = 1530 cents.
    expect(res.discountedAdultFare, 15.3);
    expect(res.description, 'BBI v2 (S0001)');
  });

  test('v2 no match returns original fare without legacy fallback', () async {
    await enableV2();
    final sameRoute = _busLeg(
      db,
      TransportMode.kmb,
      '0|68A|O|1|1286',
      adultFare: 12.6,
      stopId: '376C4835851621D4',
    );
    final res = FareCalculator.calculateAdultWithBbi(
      [sameRoute, sameRoute],
      paymentMethod: PaymentMethod.octopus,
      travelDate: travelDate,
    );
    expect(res.originalAdultFare, 25.2);
    expect(res.discountedAdultFare, 25.2);
    expect(res.hasDiscount, isFalse);
  });

  test('v2 3 rides where both pairs qualify applies ONLY the first pair', () async {
    await enableV2();
    final leg57M = _busLeg(
      db,
      TransportMode.kmb,
      realV2Data.legToRouteIds['KMB|57M@往屯門(山景邨)']!.first,
      adultFare: 10.6,
    );
    final leg68AIn = _busLeg(
      db,
      TransportMode.kmb,
      realV2Data.legToRouteIds['KMB|68A@往朗屏邨']!.first,
      adultFare: 12.1,
      stopId: '872110C8ADA14DA1',
    );
    final leg60X = _busLeg(
      db,
      TransportMode.kmb,
      '0|60X|O|1|1262',
      adultFare: 14.6,
      stopId: '376C4835851621D4',
    );

    final res = FareCalculator.calculateAdultWithBbi(
      [leg57M, leg68AIn, leg60X],
      paymentMethod: PaymentMethod.octopus,
      travelDate: travelDate,
    );
    // orig = 10.6 + 12.1 + 14.6 = 37.3
    // pair 0 (57M -> 68A@朗屏邨): S0012, payable = 1210 - 1060 = 150 cents, saving = 1060 cents.
    // total = 37.3 - 10.6 = 26.7 (pair 1 is NOT chained).
    expect(res.originalAdultFare, 37.3);
    expect(res.discountedAdultFare, 26.7);
    expect(res.description, 'BBI v2 (S0012)');
  });

  test('v2 3 rides where first pair ineligible applies second pair', () async {
    await enableV2();
    final leg68A1 = _busLeg(
      db,
      TransportMode.kmb,
      '0|68A|O|1|1286',
      adultFare: 12.6,
    );
    final leg68A2 = _busLeg(
      db,
      TransportMode.kmb,
      '0|68A|O|1|1286',
      adultFare: 12.6,
    );
    final leg60X = _busLeg(
      db,
      TransportMode.kmb,
      '0|60X|O|1|1262',
      adultFare: 14.6,
      stopId: '376C4835851621D4',
    );

    final res = FareCalculator.calculateAdultWithBbi(
      [leg68A1, leg68A2, leg60X],
      paymentMethod: PaymentMethod.octopus,
      travelDate: travelDate,
    );
    // orig = 12.6 + 12.6 + 14.6 = 39.8
    // pair 0 (68A -> 68A): noDiscount (same route).
    // pair 1 (68A -> 60X): S0001, payable = 270 cents, saving = 1190 cents.
    // total = 39.8 - 11.9 = 27.9.
    expect(res.originalAdultFare, 39.8);
    expect(res.discountedAdultFare, 27.9);
    expect(res.description, 'BBI v2 (S0001)');
  });

  test('v2 multi-leg MTR group fare sums legs including AEL, zero/invalid -> null', () async {
    await enableV2();
    expect(
      sumBbiV2GroupCents(
        [
          RouteLeg(
            mode: TransportMode.mtr,
            routeNo: 'EAL',
            routeDisplay: 'EAL',
            fromName: 'SHT',
            toName: 'TUC',
            stopsCount: 2,
            durationMin: 6,
            adultFare: 0.0,
            note: '',
          ),
        ],
        (l) => l.adultFare,
      ),
      isNull,
    );
    expect(
      sumBbiV2GroupCents(
        [
          RouteLeg(
            mode: TransportMode.mtr,
            routeNo: 'EAL',
            routeDisplay: 'EAL',
            fromName: 'SHT',
            toName: 'TUC',
            stopsCount: 2,
            durationMin: 6,
            adultFare: double.nan,
            note: '',
          ),
        ],
        (l) => l.adultFare,
      ),
      isNull,
    );

    final nlb37 = _busLeg(
      db,
      TransportMode.nlb,
      realV2Data.legToRouteIds['NLB|37@東涌站轉乘']!.first,
      adultFare: 4.0,
    );
    final ealDomestic = RouteLeg(
      mode: TransportMode.mtr,
      routeNo: 'EAL',
      routeDisplay: 'EAL',
      fromName: 'SHT',
      toName: 'HKG',
      stopsCount: 4,
      durationMin: 15,
      adultFare: 12.0,
      note: '',
      mtrLine: 'EAL',
      mtrFromSta: 'SHT',
      mtrToSta: 'HKG',
    );
    final inStationWalk = RouteLeg(
      mode: TransportMode.walk,
      routeNo: '站內轉線',
      routeDisplay: '站內轉線',
      fromName: 'HKG',
      toName: 'HKG',
      stopsCount: 0,
      durationMin: 4,
      adultFare: 0.0,
      note: '',
      isTransferLeg: true,
    );
    final islSecond = RouteLeg(
      mode: TransportMode.mtr,
      routeNo: 'ISL',
      routeDisplay: 'ISL',
      fromName: 'HKG',
      toName: 'TUC',
      stopsCount: 2,
      durationMin: 10,
      adultFare: 0.0,
      note: '',
      mtrLine: 'ISL',
      mtrFromSta: 'HKG',
      mtrToSta: 'TUC',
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
      note: '',
      mtrLine: 'AEL',
      mtrFromSta: 'HKG',
      mtrToSta: 'TUC',
    );

    final domesticRes = FareCalculator.calculateAdultWithBbi(
      [ealDomestic, inStationWalk, islSecond, nlb37],
      paymentMethod: PaymentMethod.octopus,
      travelDate: travelDate,
    );
    expect(domesticRes.originalAdultFare, 16.0);
    expect(domesticRes.discountedAdultFare, 15.0);
    expect(domesticRes.description, 'BBI v2 (R1865)');

    final aelRes = FareCalculator.calculateAdultWithBbi(
      [ealDomestic, inStationWalk, aelSecond, nlb37],
      paymentMethod: PaymentMethod.octopus,
      travelDate: travelDate,
    );
    expect(aelRes.originalAdultFare, 126.0);
    expect(aelRes.discountedAdultFare, 126.0);
    expect(aelRes.hasDiscount, isFalse);
  });

  test('v2 respects paymentMethod for octopus-only rule R0007', () async {
    await enableV2();
    final legs = [
      _busLeg(db, TransportMode.kmb, '0|108|O|1|1014', adultFare: 10.0),
      _busLeg(db, TransportMode.gmb, '4|10|I|1|2006706', adultFare: 5.0),
    ];

    final octopusRes = FareCalculator.calculateAdultWithBbi(
      legs,
      paymentMethod: PaymentMethod.octopus,
      travelDate: travelDate,
    );
    expect(octopusRes.originalAdultFare, 15.0);
    expect(octopusRes.discountedAdultFare, 14.0);
    expect(octopusRes.description, 'BBI v2 (R0007)');

    final ePayRes = FareCalculator.calculateAdultWithBbi(
      legs,
      paymentMethod: PaymentMethod.ePayment,
      travelDate: travelDate,
    );
    expect(ePayRes.originalAdultFare, 15.0);
    expect(ePayRes.discountedAdultFare, 15.0);
    expect(ePayRes.hasDiscount, isFalse);
  });
}
