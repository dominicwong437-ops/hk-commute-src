import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_fare_calculator.dart';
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
      // GMB 508 -> MTR matches R5910 (priority=1).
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

      // Multi-rule ordering: KMB|260C@往葵芳站 -> KMB|48X@往禾輋 returns R2547 then R2548.
      final kmbFromId = data.legToRouteIds['KMB|260C@往葵芳站']!.first;
      final kmbToId = data.legToRouteIds['KMB|48X@往禾輋']!.first;
      final multi = matcher.match(
        BbiLegDescriptor(operator: 'KMB', routeId: kmbFromId),
        BbiLegDescriptor(operator: 'KMB', routeId: kmbToId),
        travelDate: validDate,
      );
      expect(
        multi.map((r) => r.ruleId).toList(),
        containsAllInOrder(['R2547', 'R2548']),
      );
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
      final unexercisableIds = <String>[];
      List<String> expandLegs(BbiRuleV2 r, {required bool isFrom}) {
        final sid = isFrom ? r.fromSetId : r.toSetId;
        if (sid.isNotEmpty && sid != '-') return data.routeSets[sid]!.legs;
        return isFrom ? r.fromLegs : r.toLegs;
      }

      for (final r in data.rules) {
        if (r.stopRestriction != 'PHYSICAL_STOP_ONLY') continue;
        final fl = expandLegs(r, isFrom: true);
        final tl = expandLegs(r, isFrom: false);
        final fStar = fl.any((l) => starKeys.contains('${r.firstOperator}|$l'));
        final tStar = tl.any(
          (l) => starKeys.contains('${r.secondOperator}|$l'),
        );
        if (!fStar && !tStar) continue;

        final nonMtrOp = fStar ? r.secondOperator : r.firstOperator;
        final nonMtrLegs = fStar ? tl : fl;
        final boundLeg = nonMtrLegs.cast<String?>().firstWhere(
          (l) => data.legToRouteIds.containsKey('$nonMtrOp|$l'),
          orElse: () => null,
        );
        if (boundLeg == null) {
          unexercisableIds.add(r.ruleId);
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
      expect(exercised, 19);
      expect(unexercisableIds, ['R5908', 'R8603', 'R8719']);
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
          ('5|R8|O|1|1453', 1, 3),
          ('5|R8|O|2|8769', 2, 4),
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

    test('R8 boundary matrix covers CTB interchange keys, Disneyland, and LWB rules', () {
      const variants = [('5|R8|O|1|1453', 1, 3), ('5|R8|O|2|8769', 2, 5)];

      // Helper to find first bound leg on the opposite side of a rule.
      String firstBoundId(BbiRuleV2 r, {required bool fromSide}) {
        final op = fromSide ? r.firstOperator : r.secondOperator;
        final setId = fromSide ? r.fromSetId : r.toSetId;
        final legs = (setId.isNotEmpty && setId != '-')
            ? data.routeSets[setId]!.legs
            : (fromSide ? r.fromLegs : r.toLegs);
        final leg = legs.firstWhere(
          (l) => data.legToRouteIds.containsKey('$op|$l'),
        );
        return data.legToRouteIds['$op|$leg']!.first;
      }

      // R0487 (CTB|R8@青嶼幹線巴士轉乘站, first leg) and R1668 (CTB|R8@青嶼幹線轉乘站, first leg):
      // alighting must be t or t+1.
      for (final ruleId in ['R0487', 'R1668']) {
        final rule = data.rules.firstWhere((r) => r.ruleId == ruleId);
        final toId = firstBoundId(rule, fromSide: false);
        for (final (rid, t, maxSeq) in variants) {
          for (var s = 0; s <= maxSeq; s++) {
            final expected = s == t || s == t + 1;
            final matches = matcher.match(
              BbiLegDescriptor(
                operator: rule.firstOperator,
                routeId: rid,
                alightingStopSeq: s,
              ),
              BbiLegDescriptor(operator: rule.secondOperator, routeId: toId),
              travelDate: validDate,
            );
            expect(
              matches.any((r) => r.ruleId == ruleId),
              expected,
              reason: '$ruleId $rid alighting=$s',
            );
          }
          final missing = matcher.match(
            BbiLegDescriptor(operator: rule.firstOperator, routeId: rid),
            BbiLegDescriptor(operator: rule.secondOperator, routeId: toId),
            travelDate: validDate,
          );
          expect(
            missing.any((r) => r.ruleId == ruleId),
            isFalse,
            reason: '$ruleId $rid missing',
          );
        }
      }

      // R0996 (CTB|R8@迪士尼樂園, second leg): boarding t..maxSeq-1.
      {
        final rule = data.rules.firstWhere((r) => r.ruleId == 'R0996');
        final fromId = firstBoundId(rule, fromSide: true);
        for (final (rid, t, maxSeq) in variants) {
          for (var s = 0; s <= maxSeq; s++) {
            final expected = s >= t && s <= maxSeq - 1;
            final matches = matcher.match(
              BbiLegDescriptor(operator: rule.firstOperator, routeId: fromId),
              BbiLegDescriptor(
                operator: rule.secondOperator,
                routeId: rid,
                boardingStopSeq: s,
              ),
              travelDate: validDate,
            );
            expect(
              matches.any((r) => r.ruleId == 'R0996'),
              expected,
              reason: 'R0996 $rid boarding=$s',
            );
          }
          final missing = matcher.match(
            BbiLegDescriptor(operator: rule.firstOperator, routeId: fromId),
            BbiLegDescriptor(operator: rule.secondOperator, routeId: rid),
            travelDate: validDate,
          );
          expect(
            missing.any((r) => r.ruleId == 'R0996'),
            isFalse,
            reason: 'R0996 $rid missing',
          );
        }
      }

      // R0943 (LWB|R8@往青嶼幹線轉車站, second leg): boarding 0..t-1.
      {
        final rule = data.rules.firstWhere((r) => r.ruleId == 'R0943');
        final fromId = firstBoundId(rule, fromSide: true);
        for (final (rid, t, maxSeq) in variants) {
          for (var s = 0; s <= maxSeq; s++) {
            final expected = s >= 0 && s <= t - 1;
            final matches = matcher.match(
              BbiLegDescriptor(operator: rule.firstOperator, routeId: fromId),
              BbiLegDescriptor(
                operator: rule.secondOperator,
                routeId: rid,
                boardingStopSeq: s,
              ),
              travelDate: validDate,
            );
            expect(
              matches.any((r) => r.ruleId == 'R0943'),
              expected,
              reason: 'R0943 $rid boarding=$s',
            );
          }
          final missing = matcher.match(
            BbiLegDescriptor(operator: rule.firstOperator, routeId: fromId),
            BbiLegDescriptor(operator: rule.secondOperator, routeId: rid),
            travelDate: validDate,
          );
          expect(
            missing.any((r) => r.ruleId == 'R0943'),
            isFalse,
            reason: 'R0943 $rid missing',
          );
        }
      }

      // R0942 (LWB|R8@往迪士尼樂園, second leg): boarding t..maxSeq-1.
      {
        final rule = data.rules.firstWhere((r) => r.ruleId == 'R0942');
        final fromId = firstBoundId(rule, fromSide: true);
        for (final (rid, t, maxSeq) in variants) {
          for (var s = 0; s <= maxSeq; s++) {
            final expected = s >= t && s <= maxSeq - 1;
            final matches = matcher.match(
              BbiLegDescriptor(operator: rule.firstOperator, routeId: fromId),
              BbiLegDescriptor(
                operator: rule.secondOperator,
                routeId: rid,
                boardingStopSeq: s,
              ),
              travelDate: validDate,
            );
            expect(
              matches.any((r) => r.ruleId == 'R0942'),
              expected,
              reason: 'R0942 $rid boarding=$s',
            );
          }
          final missing = matcher.match(
            BbiLegDescriptor(operator: rule.firstOperator, routeId: fromId),
            BbiLegDescriptor(operator: rule.secondOperator, routeId: rid),
            travelDate: validDate,
          );
          expect(
            missing.any((r) => r.ruleId == 'R0942'),
            isFalse,
            reason: 'R0942 $rid missing',
          );
        }
      }

      // R0944 (both LWB keys on first leg): 1..maxSeq match; 0 and missing do not.
      {
        final rule = data.rules.firstWhere((r) => r.ruleId == 'R0944');
        final toId = firstBoundId(rule, fromSide: false);
        for (final (rid, _, maxSeq) in variants) {
          for (var s = 0; s <= maxSeq; s++) {
            final expected = s >= 1 && s <= maxSeq;
            final matches = matcher.match(
              BbiLegDescriptor(
                operator: rule.firstOperator,
                routeId: rid,
                alightingStopSeq: s,
              ),
              BbiLegDescriptor(operator: rule.secondOperator, routeId: toId),
              travelDate: validDate,
            );
            expect(
              matches.any((r) => r.ruleId == 'R0944'),
              expected,
              reason: 'R0944 $rid alighting=$s',
            );
          }
          final missing = matcher.match(
            BbiLegDescriptor(operator: rule.firstOperator, routeId: rid),
            BbiLegDescriptor(operator: rule.secondOperator, routeId: toId),
            travelDate: validDate,
          );
          expect(
            missing.any((r) => r.ruleId == 'R0944'),
            isFalse,
            reason: 'R0944 $rid missing',
          );
        }
      }
    });
  });

  group('Same-route exclusion (Task 21)', () {
    BbiRulesV2Matcher buildMatcher({
      required String op1,
      required String op2,
      required String leg1,
      required String leg2,
      required Map<String, List<String>> legToRouteIds,
      bool excludeSelf = false,
    }) {
      final rule = BbiRuleV2(
        adultHkd: null,
        childHkd: null,
        conditions: null,
        coveredPairs: 1,
        discountType: 'formula',
        elderlyHkd: null,
        excludeSelf: excludeSelf,
        firstOperator: op1,
        formula: null,
        formulaSemantics: null,
        formulaZh: null,
        fromLegs: <String>[leg1],
        fromSetId: '-',
        groupId: null,
        jointRoute: false,
        maxConsecutiveInterchanges: null,
        mode: BbiRuleMode.secondMinusFirst,
        modeParams: const <String, dynamic>{},
        otherHkd: null,
        payment: '',
        priority: 100,
        ruleId: 'T21_01',
        secondLegPayableFormula: null,
        secondLegPayableHkd: null,
        secondOperator: op2,
        status: 'verified',
        stopRestriction: 'physical_stop_only',
        studentHkd: null,
        timeLimitMinutes: null,
        toLegs: <String>[leg2],
        toSetId: '-',
        totalAdultHkd: null,
        validUntil: null,
      );
      final data = BbiRulesV2Data(
        formatVersion: 2,
        sourceDbSha256: 'test',
        blueprintHashes: const <String, String>{},
        stats: const <String, dynamic>{},
        exclusions: const BbiExclusionsV2(
          description: '',
          lightRailAndAirportExpress: false,
        ),
        rules: <BbiRuleV2>[rule],
        routeSets: const <String, BbiRouteSetV2>{},
        legToRouteIds: legToRouteIds,
        mtrLegs: const <String, BbiMtrLegV2>{},
        unresolvedLegs: const <BbiUnresolvedLegV2>[],
        unresolvedLegsByKey: const <String, List<BbiUnresolvedLegV2>>{},
      );
      return BbiRulesV2Matcher(data);
    }

    final travelDate = DateTime(2026, 12, 24);

    test('excludes same route number, same bound', () {
      final matcher = buildMatcher(
        op1: 'KMB',
        op2: 'KMB',
        leg1: '68A@O',
        leg2: '68A@O',
        legToRouteIds: const {
          'KMB|68A@O': ['0|68A|O|1|1286'],
        },
      );
      expect(
        matcher.match(
          const BbiLegDescriptor(operator: 'KMB', routeId: '0|68A|O|1|1286'),
          const BbiLegDescriptor(operator: 'KMB', routeId: '0|68A|O|1|1286'),
          travelDate: travelDate,
        ),
        isEmpty,
      );
    });

    test('excludes same route number, opposite bound', () {
      final matcher = buildMatcher(
        op1: 'KMB',
        op2: 'KMB',
        leg1: '68A@O',
        leg2: '68A@I',
        legToRouteIds: const {
          'KMB|68A@O': ['0|68A|O|1|1286'],
          'KMB|68A@I': ['0|68A|I|1|1286'],
        },
      );
      expect(
        matcher.match(
          const BbiLegDescriptor(operator: 'KMB', routeId: '0|68A|O|1|1286'),
          const BbiLegDescriptor(operator: 'KMB', routeId: '0|68A|I|1|1286'),
          travelDate: travelDate,
        ),
        isEmpty,
      );
    });

    test('excludes same route number, different serviceType', () {
      final matcher = buildMatcher(
        op1: 'KMB',
        op2: 'KMB',
        leg1: '59M@O1',
        leg2: '59M@O2',
        legToRouteIds: const {
          'KMB|59M@O1': ['0|59M|O|1|100'],
          'KMB|59M@O2': ['0|59M|O|2|100'],
        },
      );
      expect(
        matcher.match(
          const BbiLegDescriptor(operator: 'KMB', routeId: '0|59M|O|1|100'),
          const BbiLegDescriptor(operator: 'KMB', routeId: '0|59M|O|2|100'),
          travelDate: travelDate,
        ),
        isEmpty,
      );
    });

    test('excludes same route number, joint/different operator', () {
      final matcher = buildMatcher(
        op1: 'KMB',
        op2: 'CTB',
        leg1: '960@O',
        leg2: '960@O',
        legToRouteIds: const {
          'KMB|960@O': ['0|960|O|1|200'],
          'CTB|960@O': ['1|960|O|1|200'],
        },
      );
      expect(
        matcher.match(
          const BbiLegDescriptor(operator: 'KMB', routeId: '0|960|O|1|200'),
          const BbiLegDescriptor(operator: 'CTB', routeId: '1|960|O|1|200'),
          travelDate: travelDate,
        ),
        isEmpty,
      );
    });

    test('control: different route numbers still match', () {
      final matcher = buildMatcher(
        op1: 'KMB',
        op2: 'KMB',
        leg1: '53@O',
        leg2: '68A@O',
        legToRouteIds: const {
          'KMB|53@O': ['0|53|O|1|1240'],
          'KMB|68A@O': ['0|68A|O|1|1286'],
        },
      );
      final matches = matcher.match(
        const BbiLegDescriptor(operator: 'KMB', routeId: '0|53|O|1|1240'),
        const BbiLegDescriptor(operator: 'KMB', routeId: '0|68A|O|1|1286'),
        travelDate: travelDate,
      );
      expect(matches.map((r) => r.ruleId), ['T21_01']);
    });
  });

  group('Optional interchange_stop_ids and requires_leg1_full_fare', () {
    final travelDate = DateTime(2026, 12, 25);

    BbiRulesV2Matcher makeMatcher({
      List<String>? interchangeStopIds,
      bool? requiresLeg1FullFare,
    }) {
      final rule = BbiRuleV2.fromJson({
        'rule_id': 'T25_01',
        'first_operator': 'KMB',
        'second_operator': 'KMB',
        'from_set_id': '-',
        'to_set_id': '-',
        'from_legs': <String>['53@O'],
        'to_legs': <String>['68A@O'],
        'exclude_self': true,
        'covered_pairs': 1,
        'mode': 'SECOND_MINUS_FIRST',
        'mode_params': <String, dynamic>{},
        'discount_type': 'formula',
        'stop_restriction': 'PHYSICAL_STOP_ONLY',
        'joint_route': false,
        'payment': 'octopus',
        'status': 'verified',
        'priority': 2,
        'interchange_stop_ids': ?interchangeStopIds,
        'requires_leg1_full_fare': ?requiresLeg1FullFare,
      });
      return BbiRulesV2Matcher(
        BbiRulesV2Data(
          formatVersion: 2,
          sourceDbSha256: 'test',
          blueprintHashes: const {},
          stats: const {},
          exclusions: const BbiExclusionsV2(
            lightRailAndAirportExpress: true,
            description: 'test',
          ),
          rules: [rule],
          routeSets: const {},
          legToRouteIds: const {
            'KMB|53@O': ['0|53|O|1|1240'],
            'KMB|68A@O': ['0|68A|O|1|1286'],
          },
          mtrLegs: const {},
          unresolvedLegs: const [],
          unresolvedLegsByKey: const {},
        ),
      );
    }

    test('interchange_stop_ids matches second.boardingStopId and ignores first.boardingStopId', () {
      final matcher = makeMatcher(interchangeStopIds: ['TMR_STOP_1']);
      expect(
        matcher.match(
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|53|O|1|1240',
            boardingStopId: 'WRONG_STOP',
          ),
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|68A|O|1|1286',
            boardingStopId: 'TMR_STOP_1',
          ),
          travelDate: travelDate,
        ).map((r) => r.ruleId),
        ['T25_01'],
      );
      expect(
        matcher.match(
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|53|O|1|1240',
            boardingStopId: 'TMR_STOP_1',
          ),
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|68A|O|1|1286',
            boardingStopId: 'WRONG_STOP',
          ),
          travelDate: travelDate,
        ),
        isEmpty,
      );
      expect(
        matcher.match(
          const BbiLegDescriptor(operator: 'KMB', routeId: '0|53|O|1|1240'),
          const BbiLegDescriptor(operator: 'KMB', routeId: '0|68A|O|1|1286'),
          travelDate: travelDate,
        ),
        isEmpty,
      );
    });

    test('empty interchange_stop_ids list never matches', () {
      final matcher = makeMatcher(interchangeStopIds: <String>[]);
      expect(
        matcher.match(
          const BbiLegDescriptor(operator: 'KMB', routeId: '0|53|O|1|1240'),
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|68A|O|1|1286',
            boardingStopId: 'TMR_STOP_1',
          ),
          travelDate: travelDate,
        ),
        isEmpty,
      );
    });

    test('requires_leg1_full_fare checks first.isFullFare strictly', () {
      final matcherTrue = makeMatcher(requiresLeg1FullFare: true);
      expect(
        matcherTrue.match(
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|53|O|1|1240',
            isFullFare: true,
          ),
          const BbiLegDescriptor(operator: 'KMB', routeId: '0|68A|O|1|1286'),
          travelDate: travelDate,
        ).map((r) => r.ruleId),
        ['T25_01'],
      );
      for (final val in <bool?>[false, null]) {
        expect(
          matcherTrue.match(
            BbiLegDescriptor(
              operator: 'KMB',
              routeId: '0|53|O|1|1240',
              isFullFare: val,
            ),
            const BbiLegDescriptor(operator: 'KMB', routeId: '0|68A|O|1|1286'),
            travelDate: travelDate,
          ),
          isEmpty,
        );
      }

      final matcherFalse = makeMatcher(requiresLeg1FullFare: false);
      expect(
        matcherFalse.match(
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|53|O|1|1240',
            isFullFare: false,
          ),
          const BbiLegDescriptor(operator: 'KMB', routeId: '0|68A|O|1|1286'),
          travelDate: travelDate,
        ).map((r) => r.ruleId),
        ['T25_01'],
      );
      for (final val in <bool?>[true, null]) {
        expect(
          matcherFalse.match(
            BbiLegDescriptor(
              operator: 'KMB',
              routeId: '0|53|O|1|1240',
              isFullFare: val,
            ),
            const BbiLegDescriptor(operator: 'KMB', routeId: '0|68A|O|1|1286'),
            travelDate: travelDate,
          ),
          isEmpty,
        );
      }
    });

    test('both fields combined: one passes and one fails = no match', () {
      final matcher = makeMatcher(
        interchangeStopIds: ['TMR_STOP_1'],
        requiresLeg1FullFare: true,
      );
      expect(
        matcher.match(
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|53|O|1|1240',
            isFullFare: true,
          ),
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|68A|O|1|1286',
            boardingStopId: 'TMR_STOP_1',
          ),
          travelDate: travelDate,
        ).map((r) => r.ruleId),
        ['T25_01'],
      );
      expect(
        matcher.match(
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|53|O|1|1240',
            isFullFare: true,
          ),
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|68A|O|1|1286',
            boardingStopId: 'OTHER',
          ),
          travelDate: travelDate,
        ),
        isEmpty,
      );
      expect(
        matcher.match(
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|53|O|1|1240',
            isFullFare: false,
          ),
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|68A|O|1|1286',
            boardingStopId: 'TMR_STOP_1',
          ),
          travelDate: travelDate,
        ),
        isEmpty,
      );
    });

    test('both fields null: unchanged behaviour regardless of descriptor fields', () {
      final matcher = makeMatcher();
      expect(
        matcher.match(
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|53|O|1|1240',
            boardingStopId: 'ANY_1',
            isFullFare: false,
          ),
          const BbiLegDescriptor(
            operator: 'KMB',
            routeId: '0|68A|O|1|1286',
            boardingStopId: 'ANY_2',
          ),
          travelDate: travelDate,
        ).map((r) => r.ruleId),
        ['T25_01'],
      );
    });
  });

  group('Special rule S0001 (real bin)', () {
    test('ranks first for 68A -> 59X at 376C4835851621D4 with full fare; absent otherwise; payable(1260, 1460) = 270', () {
      final matched = matcher.match(
        const BbiLegDescriptor(
          operator: 'KMB',
          routeId: '0|68A|O|1|1286',
          isFullFare: true,
        ),
        const BbiLegDescriptor(
          operator: 'KMB',
          routeId: '0|59X|O|1|1249',
          boardingStopId: '376C4835851621D4',
        ),
        travelDate: validDate,
      );
      expect(matched, isNotEmpty);
      expect(matched.first.ruleId, 'S0001');
      expect(matched.first.priority, 2);

      // Absent when leg1 is not full fare
      final notFullFare = matcher.match(
        const BbiLegDescriptor(
          operator: 'KMB',
          routeId: '0|68A|O|1|1286',
          isFullFare: false,
        ),
        const BbiLegDescriptor(
          operator: 'KMB',
          routeId: '0|59X|O|1|1249',
          boardingStopId: '376C4835851621D4',
        ),
        travelDate: validDate,
      );
      expect(notFullFare.map((r) => r.ruleId), isNot(contains('S0001')));

      // Absent at another stop
      final otherStop = matcher.match(
        const BbiLegDescriptor(
          operator: 'KMB',
          routeId: '0|68A|O|1|1286',
          isFullFare: true,
        ),
        const BbiLegDescriptor(
          operator: 'KMB',
          routeId: '0|59X|O|1|1249',
          boardingStopId: '0000000000000000',
        ),
        travelDate: validDate,
      );
      expect(otherStop.map((r) => r.ruleId), isNot(contains('S0001')));

      // payable(l1=1260, l2=1460) = max(0, 1460 - 1260 + 70) = 270
      final result = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: matched.first,
        leg1PaidCents: 1260,
        leg2FareCents: 1460,
      );
      expect(result.isComputable, isTrue);
      expect(result.secondLegPayableCents, 270);
    });
  });

  group('Special rules S0001-S0010 (real bin)', () {
    const cases = <({
      String ruleId,
      String leg1RouteId,
      String leg2RouteId,
      String stopId,
      bool? isFullFare,
      int adultPayableCents,
      bool elderlyComputable,
      int? elderlyPayableCents,
    })>[
      (
        ruleId: 'S0001',
        leg1RouteId: '0|53|O|1|1240',
        leg2RouteId: '0|252S|O|1|1000664',
        stopId: '18C9D0216996D75A',
        isFullFare: true,
        adultPayableCents: 270,
        elderlyComputable: true,
        elderlyPayableCents: 0,
      ),
      (
        ruleId: 'S0002',
        leg1RouteId: '0|53|O|1|1240',
        leg2RouteId: '0|P960|O|1|1000044',
        stopId: '18C9D0216996D75A',
        isFullFare: true,
        adultPayableCents: 270,
        elderlyComputable: false,
        elderlyPayableCents: null,
      ),
      (
        ruleId: 'S0003',
        leg1RouteId: '0|68A|O|1|1286',
        leg2RouteId: '0|53|O|1|1240',
        stopId: '0CF05B00D82FECB2',
        isFullFare: true,
        adultPayableCents: 0,
        elderlyComputable: true,
        elderlyPayableCents: 0,
      ),
      (
        ruleId: 'S0004',
        leg1RouteId: '0|53|O|1|1240',
        leg2RouteId: '0|59M|O|1|1247',
        stopId: '0CF05B00D82FECB2',
        isFullFare: true,
        adultPayableCents: 0,
        elderlyComputable: true,
        elderlyPayableCents: 0,
      ),
      (
        ruleId: 'S0005',
        leg1RouteId: '0|53|O|1|1240',
        leg2RouteId: '0|57M|O|1|1242',
        stopId: '0CF05B00D82FECB2',
        isFullFare: true,
        adultPayableCents: 40,
        elderlyComputable: true,
        elderlyPayableCents: 0,
      ),
      (
        ruleId: 'S0006',
        leg1RouteId: '0|59M|O|1|1247',
        leg2RouteId: '0|60X|O|1|1262',
        stopId: '21FC719DAF5F9D28',
        isFullFare: null,
        adultPayableCents: 340,
        elderlyComputable: true,
        elderlyPayableCents: 0,
      ),
      (
        ruleId: 'S0007',
        leg1RouteId: '0|252S|I|1|1000671',
        leg2RouteId: '0|53|I|1|1240',
        stopId: '872110C8ADA14DA1',
        isFullFare: null,
        adultPayableCents: 70,
        elderlyComputable: true,
        elderlyPayableCents: 0,
      ),
      (
        ruleId: 'S0008',
        leg1RouteId: '0|P960|I|1|1000044',
        leg2RouteId: '0|53|I|1|1240',
        stopId: '872110C8ADA14DA1',
        isFullFare: null,
        adultPayableCents: 70,
        elderlyComputable: true,
        elderlyPayableCents: 70,
      ),
      (
        ruleId: 'S0009',
        leg1RouteId: '0|53|I|1|1240',
        leg2RouteId: '0|68A|I|1|1286',
        stopId: '872110C8ADA14DA1',
        isFullFare: null,
        adultPayableCents: 0,
        elderlyComputable: true,
        elderlyPayableCents: 0,
      ),
      (
        ruleId: 'S0010',
        leg1RouteId: '0|68A|I|1|1286',
        leg2RouteId: '0|53|I|1|1240',
        stopId: '872110C8ADA14DA1',
        isFullFare: null,
        adultPayableCents: 0,
        elderlyComputable: true,
        elderlyPayableCents: 0,
      ),
    ];

    for (final c in cases) {
      test('${c.ruleId}: ranks first, adult & elderly fare, absent on wrong stop', () {
        final matched = matcher.match(
          BbiLegDescriptor(
            operator: 'KMB',
            routeId: c.leg1RouteId,
            isFullFare: c.isFullFare,
          ),
          BbiLegDescriptor(
            operator: 'KMB',
            routeId: c.leg2RouteId,
            boardingStopId: c.stopId,
          ),
          travelDate: validDate,
        );
        expect(matched, isNotEmpty, reason: '${c.ruleId} should match');
        expect(matched.first.ruleId, c.ruleId);
        expect(matched.first.priority, 2);

        final adult = BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: matched.first,
          leg1PaidCents: 1260,
          leg2FareCents: 1460,
          passengerType: PassengerType.adult,
        );
        expect(adult.isComputable, isTrue);
        expect(adult.secondLegPayableCents, c.adultPayableCents);

        final elderly = BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: matched.first,
          leg1PaidCents: 1260,
          leg2FareCents: 1460,
          passengerType: PassengerType.elderly,
        );
        expect(elderly.isComputable, c.elderlyComputable);
        expect(elderly.secondLegPayableCents, c.elderlyPayableCents);

        // Negative case: wrong stop
        final wrongStop = matcher.match(
          BbiLegDescriptor(
            operator: 'KMB',
            routeId: c.leg1RouteId,
            isFullFare: c.isFullFare,
          ),
          BbiLegDescriptor(
            operator: 'KMB',
            routeId: c.leg2RouteId,
            boardingStopId: '0000000000000000',
          ),
          travelDate: validDate,
        );
        expect(wrongStop.map((r) => r.ruleId), isNot(contains(c.ruleId)));
      });
    }
  });

  group('Special rules S0011-S0012 (real bin)', () {
    const cases = <({
      String label,
      String ruleId,
      String leg1RouteId,
      String leg2RouteId,
      String stopId,
      int leg1PaidCents,
      int adultPayableCents,
    })>[
      (
        label: 'S0011 57M->53 l1=1080 -> 140',
        ruleId: 'S0011',
        leg1RouteId: '0|57M|I|1|1242',
        leg2RouteId: '0|53|I|1|1240',
        stopId: '872110C8ADA14DA1',
        leg1PaidCents: 1080,
        adultPayableCents: 140,
      ),
      (
        label: 'S0011 59M->53 l1=960 -> 260',
        ruleId: 'S0011',
        leg1RouteId: '0|59M|I|1|1247',
        leg2RouteId: '0|53|I|1|1240',
        stopId: '872110C8ADA14DA1',
        leg1PaidCents: 960,
        adultPayableCents: 260,
      ),
      (
        label: 'S0012 57M->68A l1=1080 -> 130',
        ruleId: 'S0012',
        leg1RouteId: '0|57M|I|1|1242',
        leg2RouteId: '0|68A|I|1|1286',
        stopId: '872110C8ADA14DA1',
        leg1PaidCents: 1080,
        adultPayableCents: 130,
      ),
    ];

    for (final c in cases) {
      test('${c.label}, elderly 0, wrong stop absent', () {
        final matched = matcher.match(
          BbiLegDescriptor(
            operator: 'KMB',
            routeId: c.leg1RouteId,
          ),
          BbiLegDescriptor(
            operator: 'KMB',
            routeId: c.leg2RouteId,
            boardingStopId: c.stopId,
          ),
          travelDate: validDate,
        );
        expect(matched, isNotEmpty, reason: '${c.label} should match');
        expect(matched.first.ruleId, c.ruleId);
        expect(matched.first.priority, 2);

        final adult = BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: matched.first,
          leg1PaidCents: c.leg1PaidCents,
          passengerType: PassengerType.adult,
        );
        expect(adult.isComputable, isTrue);
        expect(adult.secondLegPayableCents, c.adultPayableCents);

        final elderly = BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: matched.first,
          leg1PaidCents: c.leg1PaidCents,
          passengerType: PassengerType.elderly,
        );
        expect(elderly.isComputable, isTrue);
        expect(elderly.secondLegPayableCents, 0);

        final wrongStop = matcher.match(
          BbiLegDescriptor(
            operator: 'KMB',
            routeId: c.leg1RouteId,
          ),
          BbiLegDescriptor(
            operator: 'KMB',
            routeId: c.leg2RouteId,
            boardingStopId: '0000000000000000',
          ),
          travelDate: validDate,
        );
        expect(wrongStop.map((r) => r.ruleId), isNot(contains(c.ruleId)));
      });
    }
  });

  group('Task 47 MTRBUS K65 -> TML (R5999, R2356)', () {
    test('K65 bound I -> TML YUL applies R5999', () {
      final matches = matcher.match(
        const BbiLegDescriptor(operator: 'MTRBUS', routeId: '7|K65|I|1|1876'),
        const BbiLegDescriptor(
          operator: 'MTR',
          stationCodes: {'YUL'},
          lines: {'TML'},
        ),
        travelDate: validDate,
      );
      expect(matches.map((r) => r.ruleId), contains('R5999'));
      final rule = matches.firstWhere((r) => r.ruleId == 'R5999');
      final calc = BbiRulesV2FareCalculator.calculateSecondLegPayable(
        rule: rule,
        leg1PaidCents: 490,
        leg2FareCents: 1000,
        passengerType: PassengerType.adult,
      );
      expect(calc.isComputable, isTrue);
      expect(calc.secondLegPayableCents, 510);
    });

    test('K65 both bounds (I and O) -> TML TIS apply R2356', () {
      for (final routeId in ['7|K65|I|1|1876', '7|K65|O|1|1876']) {
        final matches = matcher.match(
          BbiLegDescriptor(operator: 'MTRBUS', routeId: routeId),
          const BbiLegDescriptor(
            operator: 'MTR',
            stationCodes: {'TIS'},
            lines: {'TML'},
          ),
          travelDate: validDate,
        );
        expect(matches.map((r) => r.ruleId), contains('R2356'), reason: routeId);
        final rule = matches.firstWhere((r) => r.ruleId == 'R2356');
        final calc = BbiRulesV2FareCalculator.calculateSecondLegPayable(
          rule: rule,
          leg1PaidCents: 490,
          leg2FareCents: 1000,
          passengerType: PassengerType.adult,
        );
        expect(calc.isComputable, isTrue);
        expect(calc.secondLegPayableCents, 510);
      }
    });

    test('wrong K65 bound (O) -> TML YUL does not match R5999', () {
      final matches = matcher.match(
        const BbiLegDescriptor(operator: 'MTRBUS', routeId: '7|K65|O|1|1876'),
        const BbiLegDescriptor(
          operator: 'MTR',
          stationCodes: {'YUL'},
          lines: {'TML'},
        ),
        travelDate: validDate,
      );
      expect(matches.map((r) => r.ruleId), isNot(contains('R5999')));
    });

    test('wrong entry station (CEN) -> no R5999 or R2356 (noDiscount)', () {
      for (final routeId in ['7|K65|I|1|1876', '7|K65|O|1|1876']) {
        final matches = matcher.match(
          BbiLegDescriptor(operator: 'MTRBUS', routeId: routeId),
          const BbiLegDescriptor(
            operator: 'MTR',
            stationCodes: {'CEN'},
            lines: {'ISL'},
          ),
          travelDate: validDate,
        );
        expect(matches, isEmpty, reason: '$routeId at CEN should have noDiscount');
      }
    });
  });
}
