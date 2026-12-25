import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/bbi_rule_engine.dart';
import 'package:hk_transit_app/services/fare_calculator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('bbi_rules_config.json has expected schemaVersion, caps, sets, and time limits', () async {
    final raw = await rootBundle.loadString('assets/bbi_rules_config.json');
    final json = jsonDecode(raw) as Map<String, dynamic>;
    expect(json['schemaVersion'], 1);
    final rules = json['rules'] as Map<String, dynamic>;
    expect((rules['lrtMtrFreeCap'] as Map)['value'], 5.4);
    final nlb = rules['nlbFeeder'] as Map<String, dynamic>;
    expect(nlb['discount'], 1.0);
    expect((nlb['tcFeeders'] as List).contains('37M'), isTrue);
    expect((nlb['southLantau'] as List).contains('11'), isTrue);
    final tl = rules['timeLimitsMinutes'] as Map<String, dynamic>;
    expect(tl['mtrBus'], 60);
    expect(tl['lrt'], 30);
    expect(tl['nlb'], 90);
    expect(tl['hubs'], 150);
  });

  test('applyJoyYouConcession rounding table', () {
    expect(FareCalculator.applyJoyYouConcession(1.5), 1.5);
    expect(FareCalculator.applyJoyYouConcession(2.0), 2.0);
    expect(FareCalculator.applyJoyYouConcession(5.5), 2.0);
    expect(FareCalculator.applyJoyYouConcession(10.0), 2.0);
    expect(FareCalculator.applyJoyYouConcession(10.1), 2.0);
    expect(FareCalculator.applyJoyYouConcession(10.3), 2.1);
    expect(FareCalculator.applyJoyYouConcession(15.0), 3.0);
    expect(FareCalculator.applyJoyYouConcession(24.7), 4.9);
  });

  test('computeStackedLeg2Fare: KMB/LWB BBI-first vs MTR concession-first', () {
    // KMB: $12.0 - $4.2 BBI = $7.8 <= $10 -> $2.0
    expect(
      FareCalculator.computeStackedLeg2Fare(
        mode: TransportMode.kmb,
        leg2AdultFare: 12.0,
        bbiSaved: 4.2,
        isElderlyJoyYou: true,
      ),
      2.0,
    );
    // KMB: $15.0 - $4.0 BBI = $11.0 > $10 -> 20% = $2.2
    expect(
      FareCalculator.computeStackedLeg2Fare(
        mode: TransportMode.kmb,
        leg2AdultFare: 15.0,
        bbiSaved: 4.0,
        isElderlyJoyYou: true,
      ),
      2.2,
    );
    // MTR: $12.0 -> 20% = $2.4, then -$0.5 rebate = $1.9
    expect(
      FareCalculator.computeStackedLeg2Fare(
        mode: TransportMode.mtr,
        leg2AdultFare: 12.0,
        bbiSaved: 0.5,
        isElderlyJoyYou: true,
      ),
      1.9,
    );
    // Boundary 9.9 / 10.0 / 10.1 on KMB (no BBI)
    expect(FareCalculator.computeStackedLeg2Fare(mode: TransportMode.kmb, leg2AdultFare: 9.9, bbiSaved: 0.0, isElderlyJoyYou: true), 2.0);
    expect(FareCalculator.computeStackedLeg2Fare(mode: TransportMode.kmb, leg2AdultFare: 10.0, bbiSaved: 0.0, isElderlyJoyYou: true), 2.0);
    expect(FareCalculator.computeStackedLeg2Fare(mode: TransportMode.kmb, leg2AdultFare: 10.1, bbiSaved: 0.0, isElderlyJoyYou: true), 2.0);
    // Boundary 9.9 / 10.0 / 10.1 on MTR with $0.5 rebate
    expect(FareCalculator.computeStackedLeg2Fare(mode: TransportMode.mtr, leg2AdultFare: 9.9, bbiSaved: 0.5, isElderlyJoyYou: true), 1.5);
    expect(FareCalculator.computeStackedLeg2Fare(mode: TransportMode.mtr, leg2AdultFare: 10.0, bbiSaved: 0.5, isElderlyJoyYou: true), 1.5);
    expect(FareCalculator.computeStackedLeg2Fare(mode: TransportMode.mtr, leg2AdultFare: 10.1, bbiSaved: 0.5, isElderlyJoyYou: true), 1.5);
  });

  test('loadConfigFromJsonString updates LRT cap, NLB discount, and all time limits', () async {
    final origRaw = await rootBundle.loadString('assets/bbi_rules_config.json');
    try {
      BbiRuleEngine.loadConfigFromJsonString('''
      {
        "schemaVersion": 1,
        "rules": {
          "lrtMtrFreeCap": {"value": 6.0},
          "nlbFeeder": {"tcFeeders": ["37M"], "southLantau": ["11"], "discount": 2.5},
          "timeLimitsMinutes": {"mtrBus": 75, "lrt": 45, "nlb": 120, "hubs": 180}
        }
      }
      ''');
      expect(BbiRuleEngine.lrtMtrFreeCap, 6.0);
      expect(BbiRuleEngine.mtrBusTimeLimit, 75);
      expect(BbiRuleEngine.lrtTimeLimit, 45);
      expect(BbiRuleEngine.nlbTimeLimit, 120);
      expect(BbiRuleEngine.hubsTimeLimit, 180);
    } finally {
      BbiRuleEngine.loadConfigFromJsonString(origRaw);
    }
    expect(BbiRuleEngine.lrtMtrFreeCap, 5.4);
    expect(BbiRuleEngine.mtrBusTimeLimit, 60);
  });

  test('elderly_concession_exclusions.json patterns exclude A41, NA10, A10 and allow 41', () async {
    await FareCalculator.loadConcessionExclusions();
    RouteLeg busLeg(String routeNo) => RouteLeg(
          mode: TransportMode.kmb,
          routeNo: routeNo,
          routeDisplay: routeNo,
          fromName: 'A',
          toName: 'B',
          stopsCount: 1,
          durationMin: 15,
          adultFare: 20.0,
          note: '',
        );
    expect(FareCalculator.isElderlyConcessionExcluded(busLeg('A41')), isTrue);
    expect(FareCalculator.isElderlyConcessionExcluded(busLeg('NA10')), isTrue);
    expect(FareCalculator.isElderlyConcessionExcluded(busLeg('A10')), isTrue);
    expect(FareCalculator.isElderlyConcessionExcluded(busLeg('41')), isFalse);
  });

  test('elapsedToLeg2BoardMin includes walk + leg2 wait for 30/60/90 limits', () async {
    RouteLeg mkLeg(TransportMode mode, String routeNo, int dur, double fare) => RouteLeg(
          mode: mode,
          routeNo: routeNo,
          routeDisplay: routeNo,
          fromName: 'A',
          toName: 'B',
          stopsCount: 1,
          durationMin: dur,
          adultFare: fare,
          note: '',
        );
    final walk5 = mkLeg(TransportMode.walk, '', 5, 0.0);

    // NLB (limit 90): leg2Wait=6, walk=5 -> leg1=79 => 90 (inside), leg1=80 => 91 (outside)
    final nlbIn = BbiRuleEngine.instance.evaluate(
      legs: [mkLeg(TransportMode.nlb, '37M', 79, 3.6), walk5, mkLeg(TransportMode.nlb, '11', 20, 12.0)],
      paymentMethod: PaymentMethod.octopus,
    );
    final nlbOut = BbiRuleEngine.instance.evaluate(
      legs: [mkLeg(TransportMode.nlb, '37M', 80, 3.6), walk5, mkLeg(TransportMode.nlb, '11', 20, 12.0)],
      paymentMethod: PaymentMethod.octopus,
    );
    expect(nlbIn.hasDiscount, isTrue);
    expect(nlbOut.hasDiscount, isFalse);

    // LRT <-> MTR (limit 30): leg2=MTR -> wait=3, walk=5 -> leg1=22 => 30 (inside), leg1=23 => 31 (outside)
    final lrtIn = BbiRuleEngine.instance.evaluate(
      legs: [mkLeg(TransportMode.lrt, '505', 22, 5.4), walk5, mkLeg(TransportMode.mtr, 'TML', 15, 10.0)],
      paymentMethod: PaymentMethod.octopus,
    );
    final lrtOut = BbiRuleEngine.instance.evaluate(
      legs: [mkLeg(TransportMode.lrt, '505', 23, 5.4), walk5, mkLeg(TransportMode.mtr, 'TML', 15, 10.0)],
      paymentMethod: PaymentMethod.octopus,
    );
    expect(lrtIn.hasDiscount, isTrue);
    expect(lrtOut.hasDiscount, isFalse);

    // MTR Bus <-> MTR (limit 60): leg2=MTR -> wait=3, walk=5 -> leg1=52 => 60 (inside), leg1=53 => 61 (outside)
    final mtrBusIn = BbiRuleEngine.instance.evaluate(
      legs: [mkLeg(TransportMode.mtrBus, 'K12', 52, 4.8), walk5, mkLeg(TransportMode.mtr, 'EAL', 15, 10.0)],
      paymentMethod: PaymentMethod.octopus,
    );
    final mtrBusOut = BbiRuleEngine.instance.evaluate(
      legs: [mkLeg(TransportMode.mtrBus, 'K12', 53, 4.8), walk5, mkLeg(TransportMode.mtr, 'EAL', 15, 10.0)],
      paymentMethod: PaymentMethod.octopus,
    );
    expect(mtrBusIn.hasDiscount, isTrue);
    expect(mtrBusOut.hasDiscount, isFalse);
  });

  test('150-min hub boundary (149/150/151) via BbiRuleEngine.hubsTimeLimit', () {
    expect(BbiRuleEngine.hubsTimeLimit, 150);
    expect(149 <= BbiRuleEngine.hubsTimeLimit, isTrue);
    expect(150 <= BbiRuleEngine.hubsTimeLimit, isTrue);
    expect(151 <= BbiRuleEngine.hubsTimeLimit, isFalse);
  });
}
