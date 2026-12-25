import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_fare_calculator.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_store.dart';
import 'package:hk_transit_app/services/fare_calculator.dart';

void main() {
  late Map<String, BbiRuleV2> rulesById;

  setUpAll(() async {
    final bytes = await File('assets/bbi_rules_v2.bin').readAsBytes();
    final store = BbiRulesV2Store.parseBytes(bytes);
    rulesById = {for (final r in store.rules) r.ruleId: r};
  });

  group('S4 real rule IDs (adult, integer cents)', () {
    test('R0006 FIXED_OFF: l2=650 -> 450; l2=150 -> 0', () {
      final rule = rulesById['R0006']!;
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg2FareCents: 650,
        ).secondLegPayableCents,
        450,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg2FareCents: 150,
        ).secondLegPayableCents,
        0,
      );
    });

    test('R0001 PAY_HIGHER: l1=600, l2=1050 -> 450', () {
      final rule = rulesById['R0001']!;
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 600,
          leg2FareCents: 1050,
        ).secondLegPayableCents,
        450,
      );
    });

    test(
      'R8070 PAY_HIGHER_MIN_OFF: (1000,1000,1000)->0; (600,500,1200)->80; no l2full -> not computable',
      () {
        final rule = rulesById['R8070']!;
        expect(
          BbiRulesV2FareCalculator.calculateSecondLegPayable(
            rule: rule,
            leg1PaidCents: 1000,
            leg2FareCents: 1000,
            leg2FullFareCents: 1000,
          ).secondLegPayableCents,
          0,
        );
        expect(
          BbiRulesV2FareCalculator.calculateSecondLegPayable(
            rule: rule,
            leg1PaidCents: 600,
            leg2FareCents: 500,
            leg2FullFareCents: 1200,
          ).secondLegPayableCents,
          80,
        );
        final missingFull = BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 600,
          leg2FareCents: 500,
        );
        expect(missingFull.isComputable, isFalse);
      },
    );

    test('R0672 SECOND_PAYABLE_CONST: l2=1500 -> 1210; l2=1000 -> 1210', () {
      final rule = rulesById['R0672']!;
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg2FareCents: 1500,
        ).secondLegPayableCents,
        1210,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg2FareCents: 1000,
        ).secondLegPayableCents,
        1210,
      );
    });

    test('R2429 TOTAL_AMOUNT: l1=600 -> 860; l1=1600 -> 0', () {
      final rule = rulesById['R2429']!;
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 600,
        ).secondLegPayableCents,
        860,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 1600,
        ).secondLegPayableCents,
        0,
      );
    });

    test('R2354 LR_PAY_ABOVE: l2=700 -> 160; l2=540 -> 0', () {
      final rule = rulesById['R2354']!;
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg2FareCents: 700,
        ).secondLegPayableCents,
        160,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg2FareCents: 540,
        ).secondLegPayableCents,
        0,
      );
    });

    test('R2353 LR_REFUND_IF_AT_MOST: (540,1000)->460; (550,1000)->1000', () {
      final rule = rulesById['R2353']!;
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 540,
          leg2FareCents: 1000,
        ).secondLegPayableCents,
        460,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 550,
          leg2FareCents: 1000,
        ).secondLegPayableCents,
        1000,
      );
    });
  });

  group('Passengers & elderly stacking', () {
    test('child and student return not computable', () {
      final rule = rulesById['R0006']!;
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg2FareCents: 650,
          passengerType: PassengerType.child,
        ).isComputable,
        isFalse,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg2FareCents: 650,
          passengerType: PassengerType.student,
        ).isComputable,
        isFalse,
      );
    });

    test('elderly stacks via FareCalculator.computeStackedLeg2Fare (KMB)', () {
      final rule = rulesById['R0006']!;
      // adult: 650 - 200 = 450 -> discount = 200
      // KMB: BBI first (450c = $4.5) then $2/20% -> $2.0 = 200c
      final res = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: rule,
        leg2FareCents: 650,
        passengerType: PassengerType.elderly,
      );
      expect(res.secondLegPayableCents, 200);
    });

    test('elderly returns not computable for unmapped operator MTR/LRT', () {
      final rule = rulesById['R8731']!; // secondOperator = MTR/LRT
      final res = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: rule,
        leg1PaidCents: 510,
        leg2FareCents: 1000,
        passengerType: PassengerType.elderly,
      );
      expect(res.isComputable, isFalse);
    });

    test('Elderly R0006 l2=1500 -> 260; direct MTR bbiSaved 2.0 -> 100', () {
      final rule = rulesById['R0006']!;
      // BBI first: 1500 - 200 = 1300 ($13.0) -> 20% = $2.6 = 260c
      final res = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: rule,
        leg2FareCents: 1500,
        passengerType: PassengerType.elderly,
      );
      expect(res.secondLegPayableCents, 260);

      // MTR: $2/20% first ($15.0 * 0.2 = $3.0) then subtract bbiSaved $2.0 -> $1.0 (100c)
      final mtrStacked = FareCalculator.computeStackedLeg2Fare(
        mode: TransportMode.mtr,
        leg2AdultFare: 15.0,
        bbiSaved: 2.0,
        isElderlyJoyYou: true,
      );
      expect((mtrStacked * 100).round(), 100);
    });
  });

  group('S1 additional real rule IDs (adult, integer cents)', () {
    test('R8730 CAPPED_BUS_FARE_OFF: l2=1010 -> 500; l2=400 -> 0', () {
      final rule = rulesById['R8730']!;
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg2FareCents: 1010,
        ).secondLegPayableCents,
        500,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg2FareCents: 400,
        ).secondLegPayableCents,
        0,
      );
    });

    test('R8731 CAPPED_BUS_FARE_OFF: (300,1000)->700; (600,1000)->490', () {
      final rule = rulesById['R8731']!;
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 300,
          leg2FareCents: 1000,
        ).secondLegPayableCents,
        700,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 600,
          leg2FareCents: 1000,
        ).secondLegPayableCents,
        490,
      );
    });

    test('R0047 FREE: (600,800) -> 0', () {
      final rule = rulesById['R0047']!;
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 600,
          leg2FareCents: 800,
        ).secondLegPayableCents,
        0,
      );
    });

    test('R0048 SECOND_MINUS_FIRST: (800,600)->0; (500,900)->400', () {
      final rule = rulesById['R0048']!;
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 800,
          leg2FareCents: 600,
        ).secondLegPayableCents,
        0,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 500,
          leg2FareCents: 900,
        ).secondLegPayableCents,
        400,
      );
    });

    test('R0071 REFUND_FIRST_LEG: (500,900) -> 400', () {
      final rule = rulesById['R0071']!;
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 500,
          leg2FareCents: 900,
        ).secondLegPayableCents,
        400,
      );
    });

    test('R1006 and R5994: not computable with expected reasons', () {
      final r1006 = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: rulesById['R1006']!,
        leg1PaidCents: 500,
        leg2FareCents: 1000,
      );
      expect(r1006.isComputable, isFalse);
      expect(r1006.reason, 'Mode CONDITIONAL_TEXT is not computable');

      final r5994 = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: rulesById['R5994']!,
        leg1PaidCents: 500,
        leg2FareCents: 1000,
      );
      expect(r5994.isComputable, isFalse);
      expect(r5994.reason, 'Mode TOTAL_BY_DAY_VARIANT is not computable');
    });
  });

  group('S2 all 8,728 rules', () {
    test('adult (l1=500, l2=1000, l2full=1000) counts by mode and reason', () {
      final compByMode = <String, int>{};
      final nonCompByMode = <String, int>{};
      final nonCompByReason = <String, int>{};
      final unexpectedIds = <String>[];

      for (final rule in rulesById.values) {
        final res = BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 500,
          leg2FareCents: 1000,
          leg2FullFareCents: 1000,
        );
        final modeName = rule.mode.wireValue;
        if (res.isComputable) {
          compByMode[modeName] = (compByMode[modeName] ?? 0) + 1;
        } else {
          nonCompByMode[modeName] = (nonCompByMode[modeName] ?? 0) + 1;
          final reason = res.reason ?? 'unknown';
          nonCompByReason[reason] = (nonCompByReason[reason] ?? 0) + 1;
          final allowed = rule.mode == BbiRuleMode.conditionalText ||
              rule.mode == BbiRuleMode.totalByDayVariant ||
              (rule.mode == BbiRuleMode.totalAmount &&
                  rule.modeParams['amount_hkd'] == null &&
                  rule.totalAdultHkd == null);
          if (!allowed) {
            unexpectedIds.add('${rule.ruleId} ($modeName: $reason)');
          }
        }
      }

      // ignore: avoid_print
      print('S2 total rules: ${rulesById.length}');
      // ignore: avoid_print
      print('S2 computable by mode: $compByMode');
      // ignore: avoid_print
      print('S2 non-computable by mode: $nonCompByMode');
      // ignore: avoid_print
      print('S2 non-computable by reason: $nonCompByReason');

      expect(rulesById.length, 8740);
      expect(unexpectedIds, isEmpty, reason: 'Unexpected non-computable: $unexpectedIds');
      expect(compByMode, {
        'FIXED_OFF': 5434,
        'FREE': 1442,
        'TOTAL_AMOUNT': 816,
        'SECOND_MINUS_FIRST': 606,
        'REFUND_FIRST_LEG': 304,
        'PAY_HIGHER': 68,
        'SECOND_PAYABLE_CONST': 45,
        'LR_REFUND_IF_AT_MOST': 4,
        'LR_PAY_ABOVE': 4,
        'CAPPED_BUS_FARE_OFF': 2,
        'PAY_HIGHER_MIN_OFF': 1,
      });
      expect(nonCompByMode, {
        'CONDITIONAL_TEXT': 9,
        'TOTAL_BY_DAY_VARIANT': 5,
      });
      expect(nonCompByReason, {
        'Mode CONDITIONAL_TEXT is not computable': 9,
        'Mode TOTAL_BY_DAY_VARIANT is not computable': 5,
      });
    });
  });

  group('SECOND_MINUS_FIRST surcharge_hkd', () {
    BbiRuleV2 makeRule(Map<String, dynamic> modeParams) {
      return BbiRuleV2.fromJson({
        'rule_id': 'TEST_SMF_SURCHARGE',
        'first_operator': 'KMB',
        'second_operator': 'KMB',
        'from_set_id': '-',
        'to_set_id': '-',
        'from_legs': <String>[],
        'to_legs': <String>[],
        'exclude_self': true,
        'covered_pairs': 1,
        'mode': 'SECOND_MINUS_FIRST',
        'mode_params': modeParams,
        'discount_type': 'formula',
        'stop_restriction': 'PHYSICAL_STOP_ONLY',
        'joint_route': false,
        'payment': 'octopus',
        'status': 'verified',
        'priority': 2,
      });
    }

    test('1460/1260/+0.7 = 270; 2400/1220/+0.7 = 1250; l2 == l1 = 70', () {
      final rule = makeRule({'surcharge_hkd': 0.7});
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 1260,
          leg2FareCents: 1460,
        ).secondLegPayableCents,
        270,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 1220,
          leg2FareCents: 2400,
        ).secondLegPayableCents,
        1250,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 1260,
          leg2FareCents: 1260,
        ).secondLegPayableCents,
        70,
      );
    });

    test('l2 < l1 with surcharge is not computable', () {
      final rule = makeRule({'surcharge_hkd': 0.7});
      final res = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: rule,
        leg1PaidCents: 1260,
        leg2FareCents: 1000,
      );
      expect(res.isComputable, isFalse);
    });

    test('missing l1 or l2 with surcharge is not computable', () {
      final rule = makeRule({'surcharge_hkd': 0.7});
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg2FareCents: 1460,
        ).isComputable,
        isFalse,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 1260,
        ).isComputable,
        isFalse,
      );
    });

    test('invalid surcharge (non-numeric, negative, NaN, inf) is not computable', () {
      for (final bad in <dynamic>['0.7', -0.7, null, double.nan, double.infinity]) {
        final rule = makeRule({'surcharge_hkd': bad});
        final res = BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 1260,
          leg2FareCents: 1460,
        );
        expect(res.isComputable, isFalse, reason: 'Expected not computable for $bad');
      }
    });

    test('elderly with surcharge is not computable', () {
      final rule = makeRule({'surcharge_hkd': 0.7});
      final res = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: rule,
        leg1PaidCents: 1260,
        leg2FareCents: 1460,
        passengerType: PassengerType.elderly,
      );
      expect(res.isComputable, isFalse);
    });

    test('no-surcharge regression', () {
      final rule = makeRule({});
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 500,
          leg2FareCents: 900,
        ).secondLegPayableCents,
        400,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 800,
          leg2FareCents: 600,
        ).secondLegPayableCents,
        0,
      );
    });
  });

  group('mode_params.elderly_free', () {
    BbiRuleV2 makeModeRule(String mode, Map<String, dynamic> modeParams) {
      return BbiRuleV2.fromJson({
        'rule_id': 'T27_TEST',
        'first_operator': 'KMB',
        'second_operator': 'KMB',
        'from_set_id': '-',
        'to_set_id': '-',
        'from_legs': <String>[],
        'to_legs': <String>[],
        'exclude_self': true,
        'covered_pairs': 1,
        'mode': mode,
        'mode_params': modeParams,
        'discount_type': 'formula',
        'stop_restriction': 'PHYSICAL_STOP_ONLY',
        'joint_route': false,
        'payment': 'octopus',
        'status': 'verified',
        'priority': 2,
      });
    }

    test('elderly_free == true returns 0 even with missing l1/l2 and surcharge_hkd', () {
      final smf = makeModeRule('SECOND_MINUS_FIRST', {
        'surcharge_hkd': 0.7,
        'elderly_free': true,
      });
      final smfWithFares = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: smf,
        leg1PaidCents: 1260,
        leg2FareCents: 1460,
        passengerType: PassengerType.elderly,
      );
      expect(smfWithFares.isComputable, isTrue);
      expect(smfWithFares.secondLegPayableCents, 0);

      final smfMissing = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: smf,
        passengerType: PassengerType.elderly,
      );
      expect(smfMissing.isComputable, isTrue);
      expect(smfMissing.secondLegPayableCents, 0);

      final constRule = makeModeRule('SECOND_PAYABLE_CONST', {
        'amount_hkd': 5.0,
        'elderly_free': true,
      });
      final constRes = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: constRule,
        passengerType: PassengerType.elderly,
      );
      expect(constRes.isComputable, isTrue);
      expect(constRes.secondLegPayableCents, 0);

      final freeRule = makeModeRule('FREE', {'elderly_free': true});
      final freeRes = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: freeRule,
        passengerType: PassengerType.elderly,
      );
      expect(freeRes.isComputable, isTrue);
      expect(freeRes.secondLegPayableCents, 0);
    });

    test('absent or false elderly_free leaves elderly behaviour unchanged', () {
      for (final params in <Map<String, dynamic>>[
        {'surcharge_hkd': 0.7},
        {'surcharge_hkd': 0.7, 'elderly_free': false},
      ]) {
        final smf = makeModeRule('SECOND_MINUS_FIRST', params);
        expect(
          BbiRulesV2FareCalculator.calculateSecondLegPayable(
            rule: smf,
            leg1PaidCents: 1260,
            leg2FareCents: 1460,
            passengerType: PassengerType.elderly,
          ).isComputable,
          isFalse,
        );
      }

      final constAbsent = makeModeRule('SECOND_PAYABLE_CONST', {'amount_hkd': 5.0});
      final constFalse = makeModeRule('SECOND_PAYABLE_CONST', {
        'amount_hkd': 5.0,
        'elderly_free': false,
      });
      final resAbsent = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: constAbsent,
        leg2FareCents: 1000,
        passengerType: PassengerType.elderly,
      );
      final resFalse = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: constFalse,
        leg2FareCents: 1000,
        passengerType: PassengerType.elderly,
      );
      expect(resFalse.isComputable, resAbsent.isComputable);
      expect(resFalse.secondLegPayableCents, resAbsent.secondLegPayableCents);

      final freeFalse = makeModeRule('FREE', {'elderly_free': false});
      final freeRes = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: freeFalse,
        leg2FareCents: 1000,
        passengerType: PassengerType.elderly,
      );
      expect(freeRes.isComputable, isTrue);
      expect(freeRes.secondLegPayableCents, 0);
    });

    test('non-bool elderly_free returns not computable for elderly', () {
      for (final bad in <dynamic>['true', 1, null, <String>[]]) {
        for (final entry in <String, Map<String, dynamic>>{
          'SECOND_MINUS_FIRST': {'surcharge_hkd': 0.7, 'elderly_free': bad},
          'SECOND_PAYABLE_CONST': {'amount_hkd': 5.0, 'elderly_free': bad},
          'FREE': {'elderly_free': bad},
        }.entries) {
          final rule = makeModeRule(entry.key, entry.value);
          final res = BbiRulesV2FareCalculator.calculateSecondLegPayable(
            rule: rule,
            leg1PaidCents: 1260,
            leg2FareCents: 1460,
            passengerType: PassengerType.elderly,
          );
          expect(res.isComputable, isFalse, reason: '${entry.key} with $bad');
        }
      }
    });

    test('adult, child, and student results are unchanged by elderly_free', () {
      final smfTrue = makeModeRule('SECOND_MINUS_FIRST', {
        'surcharge_hkd': 0.7,
        'elderly_free': true,
      });
      final smfBad = makeModeRule('SECOND_MINUS_FIRST', {
        'surcharge_hkd': 0.7,
        'elderly_free': 'invalid',
      });
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: smfTrue,
          leg1PaidCents: 1260,
          leg2FareCents: 1460,
          passengerType: PassengerType.adult,
        ).secondLegPayableCents,
        270,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: smfBad,
          leg1PaidCents: 1260,
          leg2FareCents: 1460,
          passengerType: PassengerType.adult,
        ).secondLegPayableCents,
        270,
      );
      for (final pt in [PassengerType.child, PassengerType.student]) {
        expect(
          BbiRulesV2FareCalculator.calculateSecondLegPayable(
            rule: smfTrue,
            leg1PaidCents: 1260,
            leg2FareCents: 1460,
            passengerType: pt,
          ).isComputable,
          isFalse,
        );
      }
    });
  });

  group('SECOND_MINUS_FIRST ref_l2_hkd', () {
    BbiRuleV2 makeRule(Map<String, dynamic> modeParams) {
      return BbiRuleV2.fromJson({
        'rule_id': 'TEST_SMF_REF_L2',
        'first_operator': 'KMB',
        'second_operator': 'KMB',
        'from_set_id': '-',
        'to_set_id': '-',
        'from_legs': <String>[],
        'to_legs': <String>[],
        'exclude_self': true,
        'covered_pairs': 1,
        'mode': 'SECOND_MINUS_FIRST',
        'mode_params': modeParams,
        'discount_type': 'formula',
        'stop_restriction': 'PHYSICAL_STOP_ONLY',
        'joint_route': false,
        'payment': 'octopus',
        'status': 'verified',
        'priority': 2,
      });
    }

    test('1220/1080 = 140; 1220/960 = 260; 1210/1300 = 0; l2 null and l2 = 1000 ignored', () {
      final ref122 = makeRule({'ref_l2_hkd': 12.2});
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: ref122,
          leg1PaidCents: 1080,
          leg2FareCents: null,
        ).secondLegPayableCents,
        140,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: ref122,
          leg1PaidCents: 960,
        ).secondLegPayableCents,
        260,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: ref122,
          leg1PaidCents: 1080,
          leg2FareCents: 1000,
        ).secondLegPayableCents,
        140,
      );

      final ref121 = makeRule({'ref_l2_hkd': 12.1});
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: ref121,
          leg1PaidCents: 1300,
          leg2FareCents: 1000,
        ).secondLegPayableCents,
        0,
      );
    });

    test('missing l1 with ref_l2_hkd is not computable', () {
      final rule = makeRule({'ref_l2_hkd': 12.2});
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg2FareCents: 1000,
        ).isComputable,
        isFalse,
      );
    });

    test('invalid ref_l2_hkd (non-numeric, negative, NaN, inf) is not computable', () {
      for (final bad in <dynamic>[
        '12.2',
        null,
        true,
        <String>[],
        -12.2,
        -0.001,
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        final rule = makeRule({'ref_l2_hkd': bad});
        final res = BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 1080,
          leg2FareCents: 1000,
        );
        expect(res.isComputable, isFalse, reason: 'Expected not computable for $bad');
      }
    });

    test('ref_l2_hkd combined with surcharge_hkd is not computable', () {
      final rule = makeRule({'ref_l2_hkd': 12.2, 'surcharge_hkd': 0.7});
      final res = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: rule,
        leg1PaidCents: 1080,
        leg2FareCents: 1000,
      );
      expect(res.isComputable, isFalse);
    });

    test('elderly: elderly_free true returns 0; absent or false is not computable', () {
      final freeRule = makeRule({'ref_l2_hkd': 12.2, 'elderly_free': true});
      final freeRes = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: freeRule,
        leg1PaidCents: 1080,
        passengerType: PassengerType.elderly,
      );
      expect(freeRes.isComputable, isTrue);
      expect(freeRes.secondLegPayableCents, 0);

      final freeMissingRes = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: freeRule,
        passengerType: PassengerType.elderly,
      );
      expect(freeMissingRes.isComputable, isTrue);
      expect(freeMissingRes.secondLegPayableCents, 0);

      for (final params in <Map<String, dynamic>>[
        {'ref_l2_hkd': 12.2},
        {'ref_l2_hkd': 12.2, 'elderly_free': false},
      ]) {
        final rule = makeRule(params);
        final res = BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 1080,
          leg2FareCents: 1220,
          passengerType: PassengerType.elderly,
        );
        expect(res.isComputable, isFalse, reason: 'Expected not computable for $params');
      }
    });

    test('no-ref regression', () {
      final rule = makeRule({});
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 500,
          leg2FareCents: 900,
        ).secondLegPayableCents,
        400,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 800,
          leg2FareCents: 600,
        ).secondLegPayableCents,
        0,
      );
      expect(
        BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 500,
        ).isComputable,
        isFalse,
      );
    });
  });
}
