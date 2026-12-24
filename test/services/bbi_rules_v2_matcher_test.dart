import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_matcher.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_store.dart';

void main() {
  late BbiRulesV2Data data;
  late BbiRulesV2Matcher matcher;
  final validDate = DateTime(2026, 12, 24);

  setUpAll(() async {
    final bytes = await File('assets/bbi_rules_v2.bin').readAsBytes();
    final store = BbiRulesV2Store(byteLoader: () async => bytes, engine: 'v2');
    data = (await store.loadIfEnabled())!;
    matcher = BbiRulesV2Matcher(data);
  });

  group('BbiRulesV2Matcher real asset', () {
    test('returns single and multi-rule matches sorted by priority desc', () {
      // GMB 508 -> MTR matches R5910 (priority=1) and R0039 (priority=0).
      final gmbId = data.legToRouteIds['GMB|508']!.first;
      final matches = matcher.match(
        BbiLegDescriptor(operator: 'GMB', routeId: gmbId),
        const BbiLegDescriptor(
          operator: 'MTR',
          stationCodes: {'CEN'},
          lines: {'ISL'},
        ),
        travelDate: validDate,
      );
      expect(matches, isNotEmpty);
      expect(matches.first.ruleId, 'R5910');
      expect(matches.first.priority, 1);
      for (var i = 1; i < matches.length; i++) {
        expect(
          matches[i - 1].priority,
          greaterThanOrEqualTo(matches[i].priority),
        );
      }
    });

    test('matches in both directions independently', () {
      // Find any KMB->CTB and CTB->KMB pair sharing bound legs.
      final forwardRule = data.rules.firstWhere(
        (r) =>
            r.firstOperator == 'KMB' &&
            r.secondOperator == 'CTB' &&
            r.fromLegs.any((l) => data.legToRouteIds.containsKey('KMB|$l')) &&
            r.toLegs.any((l) => data.legToRouteIds.containsKey('CTB|$l')),
      );
      final kmbLeg = forwardRule.fromLegs.firstWhere(
        (l) => data.legToRouteIds.containsKey('KMB|$l'),
      );
      final ctbLeg = forwardRule.toLegs.firstWhere(
        (l) => data.legToRouteIds.containsKey('CTB|$l'),
      );
      final kmbId = data.legToRouteIds['KMB|$kmbLeg']!.first;
      final ctbId = data.legToRouteIds['CTB|$ctbLeg']!.first;

      final forward = matcher.match(
        BbiLegDescriptor(operator: 'KMB', routeId: kmbId),
        BbiLegDescriptor(operator: 'CTB', routeId: ctbId),
        travelDate: validDate,
      );
      final reverse = matcher.match(
        BbiLegDescriptor(operator: 'CTB', routeId: ctbId),
        BbiLegDescriptor(operator: 'KMB', routeId: kmbId),
        travelDate: validDate,
      );
      expect(forward.any((r) => r.ruleId == forwardRule.ruleId), isTrue);
      // Forward rule is strictly directional: KMB->CTB rule must not appear in CTB->KMB.
      expect(reverse.any((r) => r.ruleId == forwardRule.ruleId), isFalse);
    });

    test('exclude_self skips same single leg key on both sides', () {
      final rule = data.rules.firstWhere(
        (r) =>
            r.excludeSelf &&
            r.firstOperator == r.secondOperator &&
            r.fromLegs.any((l) => r.toLegs.contains(l)) &&
            data.legToRouteIds.containsKey(
              '${r.firstOperator}|${r.fromLegs.firstWhere((l) => r.toLegs.contains(l))}',
            ),
      );
      final sharedLeg = rule.fromLegs.firstWhere(
        (l) => rule.toLegs.contains(l),
      );
      final exactKey = '${rule.firstOperator}|$sharedLeg';
      final routeId = data.legToRouteIds[exactKey]!.first;

      final matches = matcher.match(
        BbiLegDescriptor(operator: rule.firstOperator, routeId: routeId),
        BbiLegDescriptor(operator: rule.secondOperator, routeId: routeId),
        travelDate: validDate,
      );
      expect(matches.any((r) => r.ruleId == rule.ruleId), isFalse);
    });

    test(
      'valid_until boundary is inclusive (R0039 expires after 2028-06-30)',
      () {
        final r0039 = data.rules.firstWhere((r) => r.ruleId == 'R0039');
        expect(r0039.validUntil, '2028-06-30');
        final gmbLeg = r0039.fromLegs.firstWhere(
          (l) => data.legToRouteIds.containsKey('${r0039.firstOperator}|$l'),
        );
        final gmbId =
            data.legToRouteIds['${r0039.firstOperator}|$gmbLeg']!.first;

        final onBoundary = matcher.match(
          BbiLegDescriptor(operator: r0039.firstOperator, routeId: gmbId),
          const BbiLegDescriptor(
            operator: 'MTR',
            stationCodes: {'CEN'},
            lines: {'ISL'},
          ),
          travelDate: DateTime(2028, 6, 30),
        );
        final afterBoundary = matcher.match(
          BbiLegDescriptor(operator: r0039.firstOperator, routeId: gmbId),
          const BbiLegDescriptor(
            operator: 'MTR',
            stationCodes: {'CEN'},
            lines: {'ISL'},
          ),
          travelDate: DateTime(2028, 7, 1),
        );
        expect(onBoundary.any((r) => r.ruleId == 'R0039'), isTrue);
        expect(afterBoundary.any((r) => r.ruleId == 'R0039'), isFalse);
      },
    );

    test('wildcard * never matches AEL as second line or Light Rail', () {
      final r0039 = data.rules.firstWhere((r) => r.ruleId == 'R0039');
      final gmbLeg = r0039.fromLegs.firstWhere(
        (l) => data.legToRouteIds.containsKey('${r0039.firstOperator}|$l'),
      );
      final gmbId = data.legToRouteIds['${r0039.firstOperator}|$gmbLeg']!.first;

      final aelSecondLine = matcher.match(
        BbiLegDescriptor(operator: r0039.firstOperator, routeId: gmbId),
        const BbiLegDescriptor(
          operator: 'MTR',
          stationCodes: {'TSY'},
          lines: {'TCL', 'AEL'},
        ),
        travelDate: validDate,
      );
      final lightRail = matcher.match(
        BbiLegDescriptor(operator: r0039.firstOperator, routeId: gmbId),
        const BbiLegDescriptor(
          operator: 'MTR',
          stationCodes: {'LR600'},
          lines: {'LRT'},
          isLightRail: true,
        ),
        travelDate: validDate,
      );
      expect(aelSecondLine.any((r) => r.ruleId == 'R0039'), isFalse);
      expect(lightRail.any((r) => r.ruleId == 'R0039'), isFalse);
    });

    test(
      'Long Ping MTR/LRT leg has empty lrt_codes and matches LOP heavy rail',
      () {
        final lopEntry = data.mtrLegs['MTR/LRT|ANY@朗屏站入閘/入站']!;
        expect(lopEntry.codes, ['LOP']);
        expect(lopEntry.lrtCodes, isEmpty);

        final rule = data.rules.firstWhere(
          (r) =>
              r.secondOperator == 'MTR/LRT' &&
              r.toLegs.contains('ANY@朗屏站入閘/入站') &&
              r.fromLegs.any(
                (l) => data.legToRouteIds.containsKey('${r.firstOperator}|$l'),
              ),
        );
        final firstLeg = rule.fromLegs.firstWhere(
          (l) => data.legToRouteIds.containsKey('${rule.firstOperator}|$l'),
        );
        final firstId =
            data.legToRouteIds['${rule.firstOperator}|$firstLeg']!.first;

        final matches = matcher.match(
          BbiLegDescriptor(operator: rule.firstOperator, routeId: firstId),
          const BbiLegDescriptor(
            operator: 'MTR/LRT',
            stationCodes: {'LOP'},
            lines: {'TML'},
          ),
          travelDate: validDate,
        );
        expect(matches.any((r) => r.ruleId == rule.ruleId), isTrue);
      },
    );

    test('heavy-rail operator MTR matches MTR/LRT rule for Long Ping without duplicates', () {
      final rule = data.rules.firstWhere(
        (r) =>
            r.secondOperator == 'MTR/LRT' &&
            r.toLegs.contains('ANY@朗屏站入閘/入站') &&
            r.fromLegs.any(
              (l) => data.legToRouteIds.containsKey('${r.firstOperator}|$l'),
            ),
      );
      final firstLeg = rule.fromLegs.firstWhere(
        (l) => data.legToRouteIds.containsKey('${rule.firstOperator}|$l'),
      );
      final firstId =
          data.legToRouteIds['${rule.firstOperator}|$firstLeg']!.first;

      final matches = matcher.match(
        BbiLegDescriptor(operator: rule.firstOperator, routeId: firstId),
        const BbiLegDescriptor(
          operator: 'MTR',
          stationCodes: {'LOP'},
          lines: {'TML'},
        ),
        travelDate: validDate,
      );
      expect(matches.where((r) => r.ruleId == rule.ruleId).length, 1);
    });

    test('R8722 (MTR -> ANY_GMB PHYSICAL_STOP_ONLY) does not match', () {
      final gmbId = data.legToRouteIds['GMB|10']!.first;
      final matches = matcher.match(
        const BbiLegDescriptor(
          operator: 'MTR',
          stationCodes: {'CEN'},
          lines: {'ISL'},
        ),
        BbiLegDescriptor(operator: 'GMB', routeId: gmbId),
        travelDate: validDate,
      );
      expect(matches.any((r) => r.ruleId == 'R8722'), isFalse);
    });

    test('PHYSICAL_STOP_ONLY rules with wildcard MTR * do not match (all exercisable of 22)', () {
      final starKeys = data.mtrLegs.entries
          .where((e) => e.value.isWildcard)
          .map((e) => e.key)
          .toSet();
      var exercised = 0;
      var unexercisable = 0;
      for (final r in data.rules) {
        if (r.stopRestriction != 'PHYSICAL_STOP_ONLY') continue;
        final fStar = r.fromLegs.any(
          (l) => starKeys.contains('${r.firstOperator}|$l'),
        );
        final tStar = r.toLegs.any(
          (l) => starKeys.contains('${r.secondOperator}|$l'),
        );
        if (!fStar && !tStar) continue;

        final nonMtrOp = fStar ? r.secondOperator : r.firstOperator;
        final nonMtrLegs = fStar ? r.toLegs : r.fromLegs;
        final boundLeg = nonMtrLegs.cast<String?>().firstWhere(
          (l) => data.legToRouteIds.containsKey('$nonMtrOp|$l'),
          orElse: () => null,
        );
        if (boundLeg == null) {
          unexercisable++;
          continue;
        }
        final routeId = data.legToRouteIds['$nonMtrOp|$boundLeg']!.first;
        final mtrDesc = const BbiLegDescriptor(
          operator: 'MTR',
          stationCodes: {'SUN'},
          lines: {'TCL'},
        );
        final busDesc = BbiLegDescriptor(operator: nonMtrOp, routeId: routeId);
        final matches = matcher.match(
          fStar ? mtrDesc : busDesc,
          fStar ? busDesc : mtrDesc,
          travelDate: validDate,
        );
        expect(
          matches.any((m) => m.ruleId == r.ruleId),
          isFalse,
          reason: r.ruleId,
        );
        exercised++;
      }
      expect(exercised + unexercisable, 22);
      expect(exercised, greaterThan(0));
    });

    test(
      'excluded PHYSICAL_STOP_ONLY wildcard set is exactly 22 rules / 27 pairs',
      () {
        final starKeys = data.mtrLegs.entries
            .where((e) => e.value.isWildcard)
            .map((e) => e.key)
            .toSet();
        var ruleCount = 0;
        var pairCount = 0;
        for (final r in data.rules) {
          if (r.stopRestriction != 'PHYSICAL_STOP_ONLY') continue;
          final fStar = r.fromLegs.any(
            (l) => starKeys.contains('${r.firstOperator}|$l'),
          );
          final tStar = r.toLegs.any(
            (l) => starKeys.contains('${r.secondOperator}|$l'),
          );
          if (fStar || tStar) {
            ruleCount++;
            pairCount += r.coveredPairs;
          }
        }
        expect(ruleCount, 22);
        expect(pairCount, 27);
      },
    );

    test('AEL excludes station-code MTR/MTR/LRT rule with non-AEL positive control', () {
      final rule = data.rules.firstWhere(
        (r) =>
            r.secondOperator == 'MTR/LRT' &&
            r.toLegs.contains('ANY@朗屏站入閘/入站') &&
            r.fromLegs.any(
              (l) => data.legToRouteIds.containsKey('${r.firstOperator}|$l'),
            ),
      );
      final firstLeg = rule.fromLegs.firstWhere(
        (l) => data.legToRouteIds.containsKey('${rule.firstOperator}|$l'),
      );
      final firstId =
          data.legToRouteIds['${rule.firstOperator}|$firstLeg']!.first;

      final withoutAel = matcher.match(
        BbiLegDescriptor(operator: rule.firstOperator, routeId: firstId),
        const BbiLegDescriptor(
          operator: 'MTR',
          stationCodes: {'LOP'},
          lines: {'TML'},
        ),
        travelDate: validDate,
      );
      final withAel = matcher.match(
        BbiLegDescriptor(operator: rule.firstOperator, routeId: firstId),
        const BbiLegDescriptor(
          operator: 'MTR',
          stationCodes: {'LOP'},
          lines: {'TML', 'AEL'},
        ),
        travelDate: validDate,
      );
      expect(withoutAel.any((r) => r.ruleId == rule.ruleId), isTrue);
      expect(withAel, isEmpty);
    });

    test(
      'R8 direction filtering handles both route IDs and missing stop sequence',
      () {
        // LWB R8 -> CTB (R0278: LWB|R8@往青嶼幹線轉車站 -> CTB)
        final r0278 = data.rules.firstWhere((r) => r.ruleId == 'R0278');
        final ctbLeg = r0278.toLegs.firstWhere(
          (l) => data.legToRouteIds.containsKey('CTB|$l'),
        );
        final ctbId = data.legToRouteIds['CTB|$ctbLeg']!.first;

        for (final (rid, okSeq, wrongSeq) in [
          ('5|R8|O|1|1453', 1, 2),
          ('5|R8|O|2|8769', 2, 3),
        ]) {
          final ok = matcher.match(
            BbiLegDescriptor(
              operator: 'LWB',
              routeId: rid,
              alightingStopSeq: okSeq,
            ),
            BbiLegDescriptor(operator: 'CTB', routeId: ctbId),
            travelDate: validDate,
          );
          final wrong = matcher.match(
            BbiLegDescriptor(
              operator: 'LWB',
              routeId: rid,
              alightingStopSeq: wrongSeq,
            ),
            BbiLegDescriptor(operator: 'CTB', routeId: ctbId),
            travelDate: validDate,
          );
          final missing = matcher.match(
            BbiLegDescriptor(operator: 'LWB', routeId: rid),
            BbiLegDescriptor(operator: 'CTB', routeId: ctbId),
            travelDate: validDate,
          );
          expect(ok.any((r) => r.ruleId == 'R0278'), isTrue, reason: '$rid ok');
          expect(
            wrong.any((r) => r.ruleId == 'R0278'),
            isFalse,
            reason: '$rid wrong',
          );
          expect(
            missing.any((r) => r.ruleId == 'R0278'),
            isFalse,
            reason: '$rid missing',
          );
        }

        // Any LWB -> LWB R8@往迪士尼樂園 rule with a bound from_leg.
        final disneyRule = data.rules.firstWhere(
          (r) =>
              r.secondOperator == 'LWB' &&
              r.toLegs.contains('R8@往迪士尼樂園') &&
              r.fromLegs.any(
                (l) => data.legToRouteIds.containsKey('${r.firstOperator}|$l'),
              ),
        );
        final fromLeg = disneyRule.fromLegs.firstWhere(
          (l) =>
              data.legToRouteIds.containsKey('${disneyRule.firstOperator}|$l'),
        );
        final fromId =
            data.legToRouteIds['${disneyRule.firstOperator}|$fromLeg']!.first;

        for (final (rid, okSeq, wrongSeq) in [
          ('5|R8|O|1|1453', 2, 0),
          ('5|R8|O|2|8769', 3, 1),
        ]) {
          final ok = matcher.match(
            BbiLegDescriptor(
              operator: disneyRule.firstOperator,
              routeId: fromId,
            ),
            BbiLegDescriptor(
              operator: 'LWB',
              routeId: rid,
              boardingStopSeq: okSeq,
            ),
            travelDate: validDate,
          );
          final wrong = matcher.match(
            BbiLegDescriptor(
              operator: disneyRule.firstOperator,
              routeId: fromId,
            ),
            BbiLegDescriptor(
              operator: 'LWB',
              routeId: rid,
              boardingStopSeq: wrongSeq,
            ),
            travelDate: validDate,
          );
          final missing = matcher.match(
            BbiLegDescriptor(
              operator: disneyRule.firstOperator,
              routeId: fromId,
            ),
            BbiLegDescriptor(operator: 'LWB', routeId: rid),
            travelDate: validDate,
          );
          expect(
            ok.any((r) => r.ruleId == disneyRule.ruleId),
            isTrue,
            reason: '$rid ok',
          );
          expect(
            wrong.any((r) => r.ruleId == disneyRule.ruleId),
            isFalse,
            reason: '$rid wrong',
          );
          expect(
            missing.any((r) => r.ruleId == disneyRule.ruleId),
            isFalse,
            reason: '$rid missing',
          );
        }
      },
    );
  });
}
