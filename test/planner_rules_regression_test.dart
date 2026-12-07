import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/data/mtr_guide_data.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    await TransitDatabase.instance.ensureLoaded();
  });

  group('A1 backtracking & over-ride-then-walk-back penalty', () {
    test('penalizes backtracking leg where d(B,D) > d(A,D) + 150m', () {
      final db = TransitDatabase.instance;
      // 74A -> 大埔尾 -> 73A 麗坪路 style: board A closer to D than alight B
      const dest = TransitPlace(
        id: 'dest_lp',
        nameZh: '麗坪路',
        nameEn: 'Lai Ping Rd',
        subtitle: '',
        lat: 22.4110,
        lng: 114.2100,
        category: PlaceCategory.landmark,
      );
      final backtrackOpt = RouteOption(
        id: 'bt',
        title: '74A -> 73A',
        legs: [
          RouteLeg(
            mode: TransportMode.kmb,
            routeNo: '74A',
            routeDisplay: '74A',
            fromName: 'A',
            toName: 'B',
            stopsCount: 3,
            durationMin: 10,
            adultFare: 6.0,
            note: '',
            fromLat: 22.4160, // ~556m from dest
            fromLng: 114.2100,
            toLat: 22.4260, // ~1668m from dest (backtracked ~1112m!)
            toLng: 114.2100,
          ),
        ],
        totalTimeMin: 15,
        originalAdultFare: 6.0,
        discountedAdultFare: 6.0,
      );

      final pen = RoutePlanner.computeBacktrackPenaltyMin(
        backtrackOpt,
        db: db,
        dest: dest,
      );
      // extra ~ 1112 - 150 = 962m => (300 + 0.5*962)/60 ~ 13.0 min
      expect(pen, greaterThan(10.0));

      final penalized = backtrackOpt.copyWith(backtrackPenaltyMin: pen);
      expect(
        penalized.effectiveTotalTimeMin(),
        equals(15 + pen.round()),
      );
      expect(
        RoutePlanner.perceivedCost(penalized),
        greaterThan(RoutePlanner.perceivedCost(backtrackOpt)),
      );
    });

    test('penalizes over-ride-then-walk-back (cos < -0.5 and walk > 250m)', () {
      final db = TransitDatabase.instance;
      const dest = TransitPlace(
        id: 'dest_mid',
        nameZh: '中途',
        nameEn: 'Mid',
        subtitle: '',
        lat: 22.3050,
        lng: 114.1700,
        category: PlaceCategory.landmark,
      );
      final overrideOpt = RouteOption(
        id: 'or',
        title: 'Override',
        legs: [
          RouteLeg(
            mode: TransportMode.kmb,
            routeNo: '1',
            routeDisplay: '1',
            fromName: 'A',
            toName: 'B',
            stopsCount: 2,
            durationMin: 8,
            adultFare: 5.0,
            note: '',
            fromLat: 22.3000,
            fromLng: 114.1700,
            toLat: 22.3090, // over-rode north past dest (22.3050)
            toLng: 114.1700,
          ),
          RouteLeg(
            mode: TransportMode.walk,
            routeNo: '步行',
            routeDisplay: '步行',
            fromName: 'B',
            toName: '中途',
            stopsCount: 0,
            durationMin: 6,
            adultFare: 0.0,
            note: '',
            walkMin: 6,
            walkMeters: 450,
            fromLat: 22.3090,
            fromLng: 114.1700,
            toLat: 22.3050, // walking south back toward dest (cos = -1.0)
            toLng: 114.1700,
          ),
        ],
        totalTimeMin: 14,
        originalAdultFare: 5.0,
        discountedAdultFare: 5.0,
      );

      final pen = RoutePlanner.computeBacktrackPenaltyMin(
        overrideOpt,
        db: db,
        dest: dest,
      );
      expect(pen, greaterThanOrEqualTo(3.0));
    });
  });

  group('A2 short-trip filter', () {
    test('keeps pure-walk <=10m and drops transit not saving >=4m or walk >0.6x', () {
      final pureWalk = RouteOption(
        id: 'walk-direct',
        title: '直接步行前往（免費）',
        legs: [
          RouteLeg(
            mode: TransportMode.walk,
            routeNo: '步行',
            routeDisplay: '步行',
            fromName: 'A',
            toName: 'B',
            stopsCount: 0,
            durationMin: 9,
            adultFare: 0,
            note: '',
            walkMin: 9,
            walkMeters: 600,
          ),
        ],
        totalTimeMin: 9,
        originalAdultFare: 0,
        discountedAdultFare: 0,
      );
      final slowTransit = RouteOption(
        id: 'bus-slow',
        title: '九巴 1',
        legs: [
          RouteLeg(
            mode: TransportMode.walk,
            routeNo: '步行',
            routeDisplay: '步行',
            fromName: 'A',
            toName: 'S1',
            stopsCount: 0,
            durationMin: 3,
            adultFare: 0,
            note: '',
            walkMin: 3,
            walkMeters: 200,
          ),
          RouteLeg(
            mode: TransportMode.kmb,
            routeNo: '1',
            routeDisplay: '1',
            fromName: 'S1',
            toName: 'S2',
            stopsCount: 1,
            durationMin: 5,
            adultFare: 5.0,
            note: '',
          ),
        ],
        totalTimeMin: 8, // only 1m faster than 9m walk -> drop
        originalAdultFare: 5.0,
        discountedAdultFare: 5.0,
      );
      final fastLowWalkTransit = RouteOption(
        id: 'bus-fast',
        title: '專線小巴 2',
        legs: [
          RouteLeg(
            mode: TransportMode.walk,
            routeNo: '步行',
            routeDisplay: '步行',
            fromName: 'A',
            toName: 'S1',
            stopsCount: 0,
            durationMin: 2,
            adultFare: 0,
            note: '',
            walkMin: 2,
            walkMeters: 150, // <= 0.6 * 600 = 360
          ),
          RouteLeg(
            mode: TransportMode.gmb,
            routeNo: '2',
            routeDisplay: '2',
            fromName: 'S1',
            toName: 'S2',
            stopsCount: 1,
            durationMin: 3,
            adultFare: 4.0,
            note: '',
          ),
        ],
        totalTimeMin: 5, // <= 9 - 4 = 5 -> keep
        originalAdultFare: 4.0,
        discountedAdultFare: 4.0,
      );

      final filtered = RoutePlanner.filterShortTripTransitOptions(
        [pureWalk, slowTransit, fastLowWalkTransit],
      );
      expect(filtered.map((o) => o.id).toList(), ['walk-direct', 'bus-fast']);
    });
  });

  group('A3 minimum transfer buffer', () {
    test('minTransferBufferMin clamps 0.15 * headway to [2, 5]', () {
      expect(RoutePlanner.minTransferBufferMin(5), 2);
      expect(RoutePlanner.minTransferBufferMin(20), 3);
      expect(RoutePlanner.minTransferBufferMin(60), 5);
      expect(
        RoutePlanner.isTransferSlackFeasible(
          slackMin: 4,
          walkMin: 3,
          nextHeadwayMin: 20, // needs 3 + 3 = 6
        ),
        isFalse,
      );
      expect(
        RoutePlanner.isTransferSlackFeasible(
          slackMin: 6,
          walkMin: 3,
          nextHeadwayMin: 20,
        ),
        isTrue,
      );
    });
  });

  group('Real-query regressions', () {
    test('5 real queries produce sane non-empty options without regressions',
        () async {
      final db = TransitDatabase.instance;
      final dep = DateTime(2026, 12, 6, 8, 50);

      // 1. 74A/73A 麗坪路 (Tai Po Market -> 麗坪路)
      final tpo = db.getStopPlaceById('TAP')!;
      const laiPing = TransitPlace(
        id: 'lp_test',
        nameZh: '麗坪路',
        nameEn: 'Lai Ping Rd',
        subtitle: '',
        lat: 22.41045,
        lng: 114.21007,
        category: PlaceCategory.landmark,
      );
      final q1 = await RoutePlanner.planRoutes(tpo, laiPing, departureTimeHk: dep);
      expect(q1, isNotEmpty);

      // 2. 火炭站 -> 中大 (CUHK)
      final fot = db.getStopPlaceById('FOT')!;
      const cuhk = TransitPlace(
        id: 'cuhk:uni',
        nameZh: '香港中文大學 (大學站)',
        nameEn: 'CUHK (University Station)',
        subtitle: '',
        lat: 22.4137,
        lng: 114.2102,
        category: PlaceCategory.landmark,
      );
      final q2 = await RoutePlanner.planRoutes(fot, cuhk, departureTimeHk: dep);
      expect(q2, isNotEmpty);
      expect(q2.first.legs.any((l) => l.mode == TransportMode.mtr), isTrue);

      // 3. 屯門 -> 中環 (港鐵 only)
      final tum = db.getStopPlaceById('TUM')!;
      final cen = db.getStopPlaceById('CEN')!;
      final q3 = await RoutePlanner.planRoutes(
        tum,
        cen,
        departureTimeHk: dep,
        enabledModes: const {TransportMode.mtr},
      );
      expect(q3, isNotEmpty);
      expect(
        q3.first.legs.every(
            (l) => l.mode == TransportMode.mtr || l.mode == TransportMode.walk),
        isTrue,
      );

      // 4. 葵芳 -> 觀塘
      final kwf = db.getStopPlaceById('KWF')!;
      final kwt = db.getStopPlaceById('KWT')!;
      final q4 = await RoutePlanner.planRoutes(kwf, kwt, departureTimeHk: dep);
      expect(q4, isNotEmpty);

      // 5. 荃景花園二期 -> 穗禾苑商場
      const tsuenKing = TransitPlace(
        id: 'osm_way_176355915',
        nameZh: '荃景花園',
        nameEn: 'Tsuen King Garden',
        subtitle: '',
        lat: 22.3782,
        lng: 114.10995,
        category: PlaceCategory.landmark,
      );
      const suiWo = TransitPlace(
        id: 'osm_way_290097243',
        nameZh: '穗禾苑商場',
        nameEn: 'Sui Wo Court Shopping Centre',
        subtitle: '',
        lat: 22.39208,
        lng: 114.19423,
        category: PlaceCategory.landmark,
      );
      final q5 =
          await RoutePlanner.planRoutes(tsuenKing, suiWo, departureTimeHk: dep);
      expect(q5, isNotEmpty);

      // 6. 麗坪路近尚珩 (20013029) -> 香港中文大學 (Mon 08:20): no 74A->72A reversal,
      // and walk 20013029 -> DF3F6652DC307265 (赤泥坪) >= 2500 m.
      final s20013029 = db.stops.firstWhere((s) => s.stopId == '20013029');
      final sCnp = db.stops.firstWhere((s) => s.stopId == 'DF3F6652DC307265');
      final lpToCuhk = await RoutePlanner.planRoutes(
        TransitPlace.fromDbStop(s20013029),
        cuhk,
        departureTimeHk: DateTime(2026, 12, 7, 8, 20),
      );
      expect(lpToCuhk, isNotEmpty);
      for (final o in lpToCuhk) {
        final tLegs =
            o.legs.where((l) => l.mode != TransportMode.walk).toList();
        for (int i = 0; i < tLegs.length - 1; i++) {
          expect(
            tLegs[i].routeNo == '74A' && tLegs[i + 1].routeNo == '72A',
            isFalse,
            reason: '74A->72A reversal must not appear for 20013029->CUHK',
          );
        }
      }
      final estCnp = MtrGuideData.estimateHkWalk(
        fromLat: s20013029.lat,
        fromLng: s20013029.lng,
        toLat: sCnp.lat,
        toLng: sCnp.lng,
      );
      expect(estCnp.walkMeters, greaterThanOrEqualTo(2500));

      // 7. 5 normal short transfers must not receive +10m reversal penalty.
      for (final pair in [
        ('KWF', 'KWT'),
        ('SHT', 'MOK'),
        ('TAW', 'HOK'),
        ('KOT', 'TST'),
        ('LAK', 'WHA'),
      ]) {
        final opts = await RoutePlanner.planRoutes(
          db.getStopPlaceById(pair.$1)!,
          db.getStopPlaceById(pair.$2)!,
          departureTimeHk: dep,
        );
        expect(opts, isNotEmpty);
        expect(opts.first.backtrackPenaltyMin, lessThan(10.0));
      }

      // 8. 沙田站 -> 穗禾苑商場 (bus only, radius 500): no option with final walk > 650m
      // unless fallback, and 182 (富豪花園) must not appear.
      final sht = db.getStopPlaceById('SHT')!;
      final busOnly = {
        TransportMode.kmb,
        TransportMode.ctb,
        TransportMode.lwb,
        TransportMode.kmbCtb,
        TransportMode.nlb,
        TransportMode.mtrBus,
      };
      final shtBusOpts = await RoutePlanner.planRoutes(
        sht,
        suiWo,
        departureTimeHk: dep,
        enabledModes: busOnly,
        searchRadiusMeters: 500.0,
      );
      expect(shtBusOpts, isNotEmpty);
      expect(
        shtBusOpts.any((o) => o.legs.any((l) => l.routeNo == '182')),
        isFalse,
      );
      for (final o in shtBusOpts) {
        if (!o.isWalkRadiusFallback && o.legs.last.mode == TransportMode.walk) {
          expect(o.legs.last.walkMeters ?? 0, lessThanOrEqualTo(650));
        }
      }
      // Also at radius 900 with 182's 富豪花園 (walk=4124m > 1170m), 182 is dropped.
      final shtBus900 = await RoutePlanner.planRoutes(
        sht,
        suiWo,
        departureTimeHk: dep,
        enabledModes: busOnly,
        searchRadiusMeters: 900.0,
      );
      expect(
        shtBus900.any((o) => o.legs.any((l) => l.routeNo == '182')),
        isFalse,
      );

      // 9. filterByRealWalkRadius fallback: when all transit options exceed cap,
      // keeps top 3 by perceivedCost with isWalkRadiusFallback = true.
      RouteOption makeLongWalkOpt(String id, int totalMin, int walkM) =>
          RouteOption(
            id: id,
            title: id,
            legs: [
              RouteLeg(
                mode: TransportMode.kmb,
                routeNo: '1',
                routeDisplay: '1',
                fromName: 'A',
                toName: 'B',
                stopsCount: 1,
                durationMin: totalMin - 10,
                adultFare: 5.0,
                note: '',
              ),
              RouteLeg(
                mode: TransportMode.walk,
                routeNo: '步行',
                routeDisplay: '步行',
                fromName: 'B',
                toName: 'C',
                stopsCount: 0,
                durationMin: 10,
                adultFare: 0.0,
                note: '',
                walkMin: 10,
                walkMeters: walkM,
              ),
            ],
            totalTimeMin: totalMin,
            originalAdultFare: 5.0,
            discountedAdultFare: 5.0,
          );
      final fb = RoutePlanner.filterByRealWalkRadius(
        [
          makeLongWalkOpt('opt4', 40, 900),
          makeLongWalkOpt('opt1', 20, 900),
          makeLongWalkOpt('opt3', 30, 900),
          makeLongWalkOpt('opt2', 25, 900),
        ],
        radiusMeters: 400.0, // cap = 520m, all 4 exceed
      );
      expect(fb.map((o) => o.id).toList(), ['opt1', 'opt2', 'opt3']);
      expect(fb.every((o) => o.isWalkRadiusFallback), isTrue);
    });

    test('Case C: keep up to 2 similar direct alternatives within +5m and +20% pc', () {
      RouteOption makeDirect(String id, int totalMin, int walkM, double fare) =>
          RouteOption(
            id: id,
            title: id,
            legs: [
              RouteLeg(
                mode: TransportMode.kmb,
                routeNo: id,
                routeDisplay: id,
                fromName: 'A',
                toName: 'B',
                stopsCount: 5,
                durationMin: totalMin - (walkM / 75).round(),
                adultFare: fare,
                note: '',
              ),
              RouteLeg(
                mode: TransportMode.walk,
                routeNo: '步行',
                routeDisplay: '步行',
                fromName: 'B',
                toName: 'C',
                stopsCount: 0,
                durationMin: (walkM / 75).round(),
                adultFare: 0.0,
                note: '',
                walkMin: (walkM / 75).round(),
                walkMeters: walkM,
              ),
            ],
            totalTimeMin: totalMin,
            originalAdultFare: fare,
            discountedAdultFare: fare,
          );
      final best = makeDirect('66M', 40, 200, 9.6);
      final sim1 = makeDirect('60M', 42, 250, 9.6); // +2m, +50m walk (dominated, within +5m & +20% pc)
      final sim2 = makeDirect('58M', 44, 300, 9.6); // +4m, +100m walk (dominated, within +5m & +20% pc)
      final sim3 = makeDirect('67M', 45, 350, 9.6); // +5m, 3rd similar -> capped at 2
      final tooSlow = makeDirect('99M', 50, 300, 9.6); // +10m -> dropped

      final kept = RoutePlanner.filterPassThroughAndDominated(
        [best, sim1, sim2, sim3, tooSlow],
        db: TransitDatabase.instance,
        dest: const TransitPlace(
          id: 'test_c',
          nameZh: 'C',
          nameEn: 'C',
          subtitle: '',
          lat: 22.37,
          lng: 114.11,
          category: PlaceCategory.landmark,
        ),
      );
      final ids = kept.map((o) => o.id).toList();
      expect(ids, containsAll(['66M', '60M', '58M']));
      expect(ids, isNot(contains('67M')));
      expect(ids, isNot(contains('99M')));
    });

    test('Case C: 大興花園 -> 荃景花園 and 屯門站 -> 荃景花園 at r=1000', () async {
      final db = TransitDatabase.instance;
      await db.ensureLoaded();
      const taiHing = TransitPlace(
        id: 'osm_way_220339640',
        nameZh: '大興花園第一期',
        nameEn: 'Tai Hing Garden Phase 1',
        subtitle: '',
        lat: 22.40006,
        lng: 113.97263,
        category: PlaceCategory.landmark,
      );
      final tum = db.getStopPlaceById('TUM')!;
      const tk = TransitPlace(
        id: 'osm_way_176355915',
        nameZh: '荃景花園',
        nameEn: 'Tsuen King Garden',
        subtitle: '',
        lat: 22.3782,
        lng: 114.10995,
        category: PlaceCategory.landmark,
      );

      final dep = DateTime(2026, 12, 6, 8, 50);
      final resA = await RoutePlanner.planRoutes(
        taiHing,
        tk,
        departureTimeHk: dep,
        searchRadiusMeters: 1000,
      );
      expect(resA, isNotEmpty);
      expect(resA.any((o) => o.legs.any((l) => l.routeNo == '66M')), isTrue);
      expect(resA.any((o) => o.legs.any((l) => l.mode == TransportMode.mtr)), isTrue);

      final resB = await RoutePlanner.planRoutes(
        tum,
        tk,
        departureTimeHk: dep,
        searchRadiusMeters: 1000,
      );
      expect(resB, isNotEmpty);
      expect(resB.any((o) => o.legs.any((l) => l.routeNo == '60M')), isTrue);
      expect(resB.any((o) => o.legs.any((l) => l.mode == TransportMode.mtr)), isTrue);
    });
  });
}
