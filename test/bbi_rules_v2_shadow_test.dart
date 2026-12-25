import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/bbi_rule_engine.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_fare_calculator.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_matcher.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_store.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';

import 'bbi_rules_v2_shadow_adapter.dart';

TransitPlace _place(String id, String name, double lat, double lng) =>
    TransitPlace(
      id: id,
      nameZh: name,
      nameEn: name,
      lat: lat,
      lng: lng,
      category: PlaceCategory.landmark,
      subtitle: '',
    );

void main() {
  late TransitDatabase db;
  late BbiRulesV2Data v2Data;
  late BbiRulesV2Matcher v2Matcher;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await TransitDatabase.instance.ensureLoaded();
    await BbiRuleEngine.instance.ensureLoaded();
    expect(BbiRuleEngine.instance.isLoaded, isTrue);
    expect(BbiRuleEngine.instance.totalLoadedHubs, greaterThan(0));
    db = TransitDatabase.instance;
    final bytes = await File('assets/bbi_rules_v2.bin').readAsBytes();
    v2Data = BbiRulesV2Store.parseBytes(bytes);
    v2Matcher = BbiRulesV2Matcher(v2Data);
  });

  group('Shadow adapter unit tests', () {
    test('alightingStopSeq = boardStopSeq + stopsCount, null if missing', () {
      final leg1 = RouteLeg(
        mode: TransportMode.kmb,
        routeNo: '1',
        routeDisplay: '1',
        fromName: 'A',
        toName: 'B',
        stopsCount: 4,
        durationMin: 10,
        adultFare: 6.5,
        fullAdultFare: 6.5,
        note: '',
        boardStopSeq: 2,
      );
      final leg2 = RouteLeg(
        mode: TransportMode.kmb,
        routeNo: '1A',
        routeDisplay: '1A',
        fromName: 'B',
        toName: 'C',
        stopsCount: 3,
        durationMin: 8,
        adultFare: 7.2,
        fullAdultFare: 7.2,
        note: '',
      );
      final adapted = adaptLegPairToV2(leg1: leg1, leg2: leg2, db: db)!;
      expect(adapted.first.boardingStopSeq, 2);
      expect(adapted.first.alightingStopSeq, 6);
      expect(adapted.second.boardingStopSeq, isNull);
      expect(adapted.second.alightingStopSeq, isNull);
    });

    test('MTR station side: first uses mtrToSta, second uses mtrFromSta', () {
      final leg1 = RouteLeg(
        mode: TransportMode.mtr,
        routeNo: 'EAL',
        routeDisplay: 'EAL',
        fromName: 'SHT',
        toName: 'ADM',
        stopsCount: 5,
        durationMin: 20,
        adultFare: 12.0,
        fullAdultFare: 12.0,
        note: '',
        mtrLine: 'EAL',
        mtrFromSta: 'SHT',
        mtrToSta: 'ADM',
      );
      final leg2 = RouteLeg(
        mode: TransportMode.mtr,
        routeNo: 'AEL',
        routeDisplay: 'AEL',
        fromName: 'HOK',
        toName: 'AIR',
        stopsCount: 3,
        durationMin: 24,
        adultFare: 110.0,
        fullAdultFare: 110.0,
        note: '',
        mtrLine: 'AEL',
        mtrFromSta: 'HOK',
        mtrToSta: 'AIR',
      );
      final adapted = adaptLegPairToV2(leg1: leg1, leg2: leg2, db: db)!;
      expect(adapted.first.stationCodes, {'ADM'});
      expect(adapted.first.lines, {'EAL'});
      expect(adapted.second.stationCodes, {'HOK'});
      expect(adapted.second.lines, {'AEL'});
    });

    test('cents conversion and negative fare rejection', () {
      expect(toNonNegativeCents(6.5), 650);
      expect(toNonNegativeCents(0.0), 0);
      expect(toNonNegativeCents(-1.0), isNull);
      expect(toNonNegativeCents(double.nan), isNull);
    });

    test('unmapped walk mode returns null', () {
      final walk = RouteLeg(
        mode: TransportMode.walk,
        routeNo: '',
        routeDisplay: 'Walk',
        fromName: 'A',
        toName: 'B',
        stopsCount: 0,
        durationMin: 5,
        adultFare: 0,
        fullAdultFare: 0,
        note: '',
      );
      expect(adaptLegPairToV2(leg1: walk, leg2: walk, db: db), isNull);
    });

    test('full fare sets isFullFare true and passes untrimmed boardingStopId', () {
      final leg1 = RouteLeg(
        mode: TransportMode.kmb,
        routeNo: '68A',
        routeDisplay: '68A',
        fromName: 'A',
        toName: 'B',
        stopsCount: 5,
        durationMin: 12,
        adultFare: 12.6,
        fullAdultFare: 12.6,
        note: '',
        stopId: ' STOP_A ',
        boardStopSeq: 1,
      );
      final leg2 = RouteLeg(
        mode: TransportMode.kmb,
        routeNo: '60X',
        routeDisplay: '60X',
        fromName: 'B',
        toName: 'C',
        stopsCount: 4,
        durationMin: 15,
        adultFare: 14.6,
        fullAdultFare: 14.6,
        note: '',
        stopId: '376C4835851621D4 ',
        boardStopSeq: 3,
      );
      final adapted = adaptLegPairToV2(leg1: leg1, leg2: leg2, db: db)!;
      expect(adapted.first.isFullFare, isTrue);
      expect(adapted.first.boardingStopId, ' STOP_A ');
      expect(adapted.second.isFullFare, isTrue);
      expect(adapted.second.boardingStopId, '376C4835851621D4 ');
    });

    test('sectional fare sets isFullFare false using integer cents', () {
      final leg1 = RouteLeg(
        mode: TransportMode.kmb,
        routeNo: '68A',
        routeDisplay: '68A',
        fromName: 'A',
        toName: 'B',
        stopsCount: 3,
        durationMin: 8,
        adultFare: 11.1,
        fullAdultFare: 12.6,
        note: '',
        stopId: 'S1',
      );
      final leg2 = RouteLeg(
        mode: TransportMode.kmb,
        routeNo: '60X',
        routeDisplay: '60X',
        fromName: 'B',
        toName: 'C',
        stopsCount: 4,
        durationMin: 15,
        adultFare: 0.0,
        fullAdultFare: 14.6,
        note: '',
        stopId: 'S2',
      );
      final adapted = adaptLegPairToV2(leg1: leg1, leg2: leg2, db: db)!;
      expect(adapted.first.isFullFare, isFalse);
      expect(adapted.second.isFullFare, isFalse);
    });

    test('missing stopId and missing/zero/invalid fares yield null', () {
      final zeroBoth = RouteLeg(
        mode: TransportMode.kmb,
        routeNo: '263',
        routeDisplay: '263',
        fromName: 'A',
        toName: 'B',
        stopsCount: 2,
        durationMin: 5,
        adultFare: 0.0,
        fullAdultFare: 0.0,
        note: '',
      );
      final invalidFare = RouteLeg(
        mode: TransportMode.kmb,
        routeNo: 'N260',
        routeDisplay: 'N260',
        fromName: 'A',
        toName: 'B',
        stopsCount: 2,
        durationMin: 5,
        adultFare: double.nan,
        fullAdultFare: 12.6,
        note: '',
        stopId: '',
      );
      final negFull = RouteLeg(
        mode: TransportMode.kmb,
        routeNo: '53',
        routeDisplay: '53',
        fromName: 'A',
        toName: 'B',
        stopsCount: 2,
        durationMin: 5,
        adultFare: 12.2,
        fullAdultFare: -1.0,
        note: '',
      );
      final adapted1 = adaptLegPairToV2(leg1: zeroBoth, leg2: invalidFare, db: db)!;
      expect(adapted1.first.boardingStopId, isNull);
      expect(adapted1.first.isFullFare, isNull);
      expect(adapted1.second.boardingStopId, isNull);
      expect(adapted1.second.isFullFare, isNull);

      final adapted2 = adaptLegPairToV2(leg1: negFull, leg2: zeroBoth, db: db)!;
      expect(adapted2.first.isFullFare, isNull);
    });

    test('MTR leg keeps boardingStopId and isFullFare null', () {
      final mtr1 = RouteLeg(
        mode: TransportMode.mtr,
        routeNo: 'EAL',
        routeDisplay: 'EAL',
        fromName: 'SHT',
        toName: 'ADM',
        stopsCount: 5,
        durationMin: 20,
        adultFare: 12.0,
        fullAdultFare: 12.0,
        note: '',
        stopId: 'SHT',
        mtrLine: 'EAL',
        mtrFromSta: 'SHT',
        mtrToSta: 'ADM',
      );
      final mtr2 = RouteLeg(
        mode: TransportMode.mtr,
        routeNo: 'ISL',
        routeDisplay: 'ISL',
        fromName: 'ADM',
        toName: 'CEN',
        stopsCount: 1,
        durationMin: 3,
        adultFare: 5.0,
        fullAdultFare: 5.0,
        note: '',
        stopId: 'ADM',
        mtrLine: 'ISL',
        mtrFromSta: 'ADM',
        mtrToSta: 'CEN',
      );
      final adapted = adaptLegPairToV2(leg1: mtr1, leg2: mtr2, db: db)!;
      expect(adapted.first.stationCodes, {'ADM'});
      expect(adapted.first.lines, {'EAL'});
      expect(adapted.first.boardingStopId, isNull);
      expect(adapted.first.isFullFare, isNull);
      expect(adapted.second.stationCodes, {'ADM'});
      expect(adapted.second.lines, {'ISL'});
      expect(adapted.second.boardingStopId, isNull);
      expect(adapted.second.isFullFare, isNull);
    });
  });

  group('Shadow comparison harness (real RoutePlanner output)', () {
    test('compares legacy vs v2 and writes /tmp/task17c_report.tsv', () async {
      final travelDate = DateTime(2026, 12, 24, 9, 0);
      final counts = <String, int>{};
      final pairsByCorridor = <String, int>{};
      final noPlanOds = <String>[];
      final seenPairs = <String>{};
      int negativeSkipped = 0;

      // At least 3 OD coordinate pairs per corridor (9 corridors = 27 ODs).
      final ods = <(String corridor, String name, TransitPlace o, TransitPlace d)>[
        // Shing Mun Tunnels
        ('ShingMun', 'ShaTin->TsuenWan', _place('sm1o', 'Sha Tin', 22.3820, 114.1878), _place('sm1d', 'Tsuen Wan', 22.3714, 114.1135)),
        ('ShingMun', 'MaOnShan->KwaiFong', _place('sm2o', 'Ma On Shan', 22.4244, 114.2315), _place('sm2d', 'Kwai Fong', 22.3571, 114.1277)),
        ('ShingMun', 'TaiWo->TsuenWanWest', _place('sm3o', 'Tai Wo', 22.4511, 114.1613), _place('sm3d', 'Tsuen Wan West', 22.3687, 114.1097)),
        // Tate's Cairn
        ('TatesCairn', 'ShaTin->KwunTong', _place('tc1o', 'Sha Tin', 22.3820, 114.1878), _place('tc1d', 'Kwun Tong', 22.3122, 114.2266)),
        ('TatesCairn', 'MaOnShan->DiamondHill', _place('tc2o', 'Ma On Shan', 22.4244, 114.2315), _place('tc2d', 'Diamond Hill', 22.3401, 114.2016)),
        ('TatesCairn', 'Shatin->KowloonBay', _place('tc3o', 'Sha Tin', 22.3820, 114.1878), _place('tc3d', 'Kowloon Bay', 22.3235, 114.2143)),
        // Tai Lam
        ('TaiLam', 'YuenLong->MongKok', _place('tl1o', 'Yuen Long', 22.4445, 114.0222), _place('tl1d', 'Mong Kok', 22.3193, 114.1694)),
        ('TaiLam', 'TinShuiWai->CausewayBay', _place('tl2o', 'Tin Shui Wai', 22.4481, 114.0044), _place('tl2d', 'Causeway Bay', 22.2806, 114.1850)),
        ('TaiLam', 'KamSheungRd->Central', _place('tl3o', 'Kam Sheung Rd', 22.4348, 114.0634), _place('tl3d', 'Central', 22.2820, 114.1583)),
        // Tuen Mun Road
        ('TuenMunRd', 'TuenMun->MongKok', _place('tm1o', 'Tuen Mun', 22.3955, 113.9731), _place('tm1d', 'Mong Kok', 22.3193, 114.1694)),
        ('TuenMunRd', 'TuenMun->TsimShaTsui', _place('tm2o', 'Tuen Mun', 22.3955, 113.9731), _place('tm2d', 'Tsim Sha Tsui', 22.2988, 114.1722)),
        ('TuenMunRd', 'SiuHong->MeiFoo', _place('tm3o', 'Siu Hong', 22.4119, 113.9788), _place('tm3d', 'Mei Foo', 22.3372, 114.1376)),
        // HK Island CTB
        ('HKIslandCTB', 'Central->Stanley', _place('hk1o', 'Central', 22.2820, 114.1583), _place('hk1d', 'Stanley', 22.2186, 114.2128)),
        ('HKIslandCTB', 'ChaiWan->Aberdeen', _place('hk2o', 'Chai Wan', 22.2644, 114.2371), _place('hk2d', 'Aberdeen', 22.2484, 114.1553)),
        ('HKIslandCTB', 'NorthPoint->KennedyTown', _place('hk3o', 'North Point', 22.2913, 114.2005), _place('hk3d', 'Kennedy Town', 22.2812, 114.1286)),
        // KMB <-> LWB
        ('KMB_LWB', 'KwunTong->Airport', _place('kl1o', 'Kwun Tong', 22.3122, 114.2266), _place('kl1d', 'HK Airport', 22.3080, 113.9185)),
        ('KMB_LWB', 'ShaTin->TungChung', _place('kl2o', 'Sha Tin', 22.3820, 114.1878), _place('kl2d', 'Tung Chung', 22.2891, 113.9413)),
        ('KMB_LWB', 'TaiPo->Airport', _place('kl3o', 'Tai Po', 22.4446, 114.1707), _place('kl3d', 'HK Airport', 22.3080, 113.9185)),
        // GMB <-> MTR
        ('GMB_MTR', 'SaiKung->MongKok', _place('gm1o', 'Sai Kung', 22.3814, 114.2705), _place('gm1d', 'Mong Kok', 22.3193, 114.1694)),
        ('GMB_MTR', 'ClearWaterBay->Central', _place('gm2o', 'Clear Water Bay', 22.3372, 114.2654), _place('gm2d', 'Central', 22.2820, 114.1583)),
        ('GMB_MTR', 'RepulseBay->CausewayBay', _place('gm3o', 'Repulse Bay', 22.2367, 114.1972), _place('gm3d', 'Causeway Bay', 22.2806, 114.1850)),
        // R8
        ('R8', 'Disneyland->TuenMun', _place('r81o', 'Disneyland', 22.3130, 114.0413), _place('r81d', 'Tuen Mun', 22.3955, 113.9731)),
        ('R8', 'Disneyland->ShaTin', _place('r82o', 'Disneyland', 22.3130, 114.0413), _place('r82d', 'Sha Tin', 22.3820, 114.1878)),
        ('R8', 'LantauLink->Disneyland', _place('r83o', 'Lantau Link', 22.3455, 114.0445), _place('r83d', 'Disneyland', 22.3130, 114.0413)),
        // AEL
        ('AEL', 'Central->Airport', _place('ae1o', 'Central', 22.2820, 114.1583), _place('ae1d', 'HK Airport', 22.3080, 113.9185)),
        ('AEL', 'Kowloon->Airport', _place('ae2o', 'Kowloon Sta', 22.3049, 114.1616), _place('ae2d', 'HK Airport', 22.3080, 113.9185)),
        ('AEL', 'MongKok->AsiaWorldExpo', _place('ae3o', 'Mong Kok', 22.3193, 114.1694), _place('ae3d', 'AsiaWorld-Expo', 22.3215, 113.9412)),
      ];

      final rows = <String>[
        [
          'corridor',
          'od',
          'route_id1',
          'route_id2',
          'leg1_from',
          'leg1_to',
          'leg1_bseq',
          'leg2_from',
          'leg2_to',
          'leg2_bseq',
          'l1_cents',
          'l2_cents',
          'v2_rule_ids',
          'v2_mode',
          'legacy_desc',
          'legacy_saving_cents',
          'v2_saving_cents',
          'category',
          'reason',
        ].join('\t'),
      ];

      for (final (corridor, odName, o, d) in ods) {
        final opts = await RoutePlanner.planRoutes(
          o,
          d,
          departureTimeHk: travelDate,
          fetchLiveEta: false,
        );
        if (opts.isEmpty) {
          noPlanOds.add('$corridor:$odName');
          continue;
        }
        for (final opt in opts) {
          final merged = BbiRuleEngine.mergeConsecutiveMtrLegs(opt.legs);
          for (int i = 0; i < merged.length - 1; i++) {
            final leg1 = merged[i].leg;
            final leg2 = merged[i + 1].leg;
            final r1 = buildV2RouteId(leg1, db) ?? leg1.routeNo;
            final r2 = buildV2RouteId(leg2, db) ?? leg2.routeNo;
            final dedupeKey =
                '$r1|${leg1.boardStopSeq}|${leg1.mtrToSta}|$r2|${leg2.boardStopSeq}|${leg2.mtrFromSta}|${leg1.adultFare}|${leg2.adultFare}';
            if (!seenPairs.add(dedupeKey)) continue;

            final l1c = toNonNegativeCents(leg1.adultFare);
            final l2c = toNonNegativeCents(leg2.adultFare);
            final l2fc = toNonNegativeCents(leg2.fullAdultFare);
            if (l1c == null || l2c == null || l2fc == null) {
              negativeSkipped++;
              continue;
            }

            pairsByCorridor[corridor] = (pairsByCorridor[corridor] ?? 0) + 1;

            final slice = opt.legs.sublist(merged[i].startIdx, merged[i + 1].endIdx + 1);
            final legacyEval = BbiRuleEngine.instance.evaluate(
              legs: slice,
              paymentMethod: PaymentMethod.octopus,
            );
            final legacySaving =
                ((legacyEval.originalAdultFare - legacyEval.discountedAdultFare) * 100)
                    .round();
            final legacyDesc = (legacyEval.description ?? '').replaceAll(RegExp(r'[\t\r\n]+'), ' ');

            final adapted = adaptLegPairToV2(leg1: leg1, leg2: leg2, db: db);
            String cat;
            String ruleIds = '';
            String mode = '';
            String v2SavingStr = '';
            String reason = '';

            if (adapted == null) {
              cat = 'UNMAPPED';
              reason = 'unmapped_operator:${leg1.mode.name}/${leg2.mode.name}';
            } else {
              final v2Matches = v2Matcher.match(
                adapted.first,
                adapted.second,
                travelDate: travelDate,
              );
              if (v2Matches.isEmpty) {
                cat = legacySaving > 0 ? 'LEGACY_ONLY' : 'NEITHER';
              } else {
                final top = v2Matches.first;
                ruleIds = v2Matches.map((m) => '${m.ruleId}@${m.priority}').join(',');
                mode = top.mode.wireValue;
                final calc = BbiRulesV2FareCalculator.calculateSecondLegPayable(
                  rule: top,
                  leg1PaidCents: l1c,
                  leg2FareCents: l2c,
                  leg2FullFareCents: l2fc,
                );
                if (!calc.isComputable) {
                  cat = 'V2_NOT_COMPUTABLE';
                  reason = calc.reason ?? '';
                } else {
                  final v2Saving = l2c - calc.secondLegPayableCents!;
                  v2SavingStr = '$v2Saving';
                  if (legacySaving > 0 && v2Saving > 0) {
                    cat = legacySaving == v2Saving ? 'SAME' : 'DIFF';
                  } else if (legacySaving == 0 && v2Saving > 0) {
                    cat = 'V2_ONLY';
                  } else if (legacySaving > 0 && v2Saving == 0) {
                    cat = 'LEGACY_ONLY';
                  } else {
                    cat = 'NEITHER';
                  }
                }
              }
            }

            counts[cat] = (counts[cat] ?? 0) + 1;
            rows.add([
              corridor,
              odName,
              r1,
              r2,
              leg1.fromName,
              leg1.toName,
              '${leg1.boardStopSeq ?? ''}',
              leg2.fromName,
              leg2.toName,
              '${leg2.boardStopSeq ?? ''}',
              '$l1c',
              '$l2c',
              ruleIds,
              mode,
              legacyDesc,
              '$legacySaving',
              v2SavingStr,
              cat,
              reason,
            ].join('\t'));
          }
        }
      }

      await File('/tmp/task17c_report.tsv').writeAsString('${rows.join('\n')}\n');
      final allCorridors = ods.map((e) => e.$1).toSet();
      final uncovered = allCorridors.where((c) => (pairsByCorridor[c] ?? 0) == 0).toList();
      // ignore: avoid_print
      print('TASK17C totalPairs=${seenPairs.length} negativeSkipped=$negativeSkipped');
      // ignore: avoid_print
      print('TASK17C counts=$counts');
      // ignore: avoid_print
      print('TASK17C pairsByCorridor=$pairsByCorridor');
      // ignore: avoid_print
      print('TASK17C uncoveredCorridors=$uncovered');
      // ignore: avoid_print
      print('TASK17C noPlanOds=$noPlanOds');
      expect(seenPairs, isNotEmpty);
    });
  });
}
