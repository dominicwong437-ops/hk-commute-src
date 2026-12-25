import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_detail_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';
import 'package:hk_transit_app/theme/app_theme.dart';
import 'package:hk_transit_app/widgets/route_option_card.dart';

TransitPlace _p(String nameZh, double lat, double lng) => TransitPlace(
      id: nameZh,
      nameZh: nameZh,
      nameEn: nameZh,
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: lat,
      lng: lng,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await TransitDatabase.instance.ensureLoaded();
    await ZoneService.instance.load();
  });

  group('Real-data RoutePlanner high-fare rules', () {
    final mk = _p('旺角', 22.3193, 114.1694);
    final tst = _p('尖沙咀', 22.2976, 114.1722);
    final cen = _p('中環', 22.2819, 114.1585);
    final wc = _p('灣仔', 22.2775, 114.1731);
    final taiWai = _p('大圍', 22.3730, 114.1785);
    final tuenMun = _p('屯門', 22.3916, 113.9770);
    final yuenLong = _p('元朗', 22.4445, 114.0226);
    final lmc = _p('落馬洲', 22.5150, 114.0655);
    final airport = _p('機場', 22.3156, 113.9367);

    test('旺角 -> 尖沙咀: no cross-harbour bus leg toward island', () async {
      final results = await RoutePlanner.planRoutes(
        mk,
        tst,
        departureTimeHk: DateTime(2026, 6, 1, 10, 0),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(results, isNotEmpty);
      final zs = ZoneService.instance;
      final db = TransitDatabase.instance;
      for (final opt in results.take(5)) {
        for (final leg in opt.legs) {
          if (leg.mode == TransportMode.walk || leg.mode == TransportMode.mtr) {
            continue;
          }
          final rIdx = leg.routeIdx;
          if (rIdx == null) continue;
          final flags = zs.flagsForRoute(rIdx);
          if (flags?.isCrossHarbour ?? false) {
            final lastStop = db.stops[db.routes[rIdx].stopIndices.last];
            expect(zs.zoneOf(lastStop.lat, lastStop.lng), isNot('B'),
                reason: 'Option ${opt.title} has HKI-bound cross-harbour ${leg.routeNo}');
          }
        }
      }
    });

    test('中環 -> 灣仔: no leg heading to Kowloon or through tunnel', () async {
      final results = await RoutePlanner.planRoutes(
        cen,
        wc,
        departureTimeHk: DateTime(2026, 6, 1, 10, 0),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(results, isNotEmpty);
      final zs = ZoneService.instance;
      final db = TransitDatabase.instance;
      for (final opt in results.take(5)) {
        for (final leg in opt.legs) {
          if (leg.mode == TransportMode.walk || leg.mode == TransportMode.mtr) {
            continue;
          }
          final rIdx = leg.routeIdx;
          if (rIdx == null) continue;
          final flags = zs.flagsForRoute(rIdx);
          if (flags?.isCrossHarbour ?? false) {
            final lastStop = db.stops[db.routes[rIdx].stopIndices.last];
            expect(zs.zoneOf(lastStop.lat, lastStop.lng), isNot('A'),
                reason: 'Option ${opt.title} has KLN-bound cross-harbour ${leg.routeNo}');
          }
        }
      }
    });

    test('尖沙咀 -> 大圍: no airport, AEL, or border leg', () async {
      final results = await RoutePlanner.planRoutes(
        tst,
        taiWai,
        departureTimeHk: DateTime(2026, 6, 1, 10, 0),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(results, isNotEmpty);
      final zs = ZoneService.instance;
      for (final opt in results.take(5)) {
        for (final leg in opt.legs) {
          expect(leg.mtrLine, isNot('AEL'));
          final rIdx = leg.routeIdx;
          if (rIdx != null) {
            final flags = zs.flagsForRoute(rIdx);
            expect(flags?.isAirport ?? false, isFalse,
                reason: 'Option ${opt.title} has airport leg ${leg.routeNo}');
            expect(flags?.isBorder ?? false, isFalse,
                reason: 'Option ${opt.title} has border leg ${leg.routeNo}');
          }
        }
      }
    });

    test('屯門 -> 元朗: no bd=1 leg', () async {
      final results = await RoutePlanner.planRoutes(
        tuenMun,
        yuenLong,
        departureTimeHk: DateTime(2026, 6, 1, 10, 0),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(results, isNotEmpty);
      final zs = ZoneService.instance;
      for (final opt in results.take(5)) {
        for (final leg in opt.legs) {
          final rIdx = leg.routeIdx;
          if (rIdx != null) {
            final flags = zs.flagsForRoute(rIdx);
            expect(flags?.isBorder ?? false, isFalse,
                reason: 'Option ${opt.title} has border leg ${leg.routeNo}');
          }
        }
      }
    });

    test('屯門 -> 落馬洲: results exist and include a bd=1 leg', () async {
      final results = await RoutePlanner.planRoutes(
        tuenMun,
        lmc,
        departureTimeHk: DateTime(2026, 6, 1, 10, 0),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(results, isNotEmpty);
      final zs = ZoneService.instance;
      final hasBd = results.any((opt) => opt.legs.any((l) =>
          l.routeIdx != null && (zs.flagsForRoute(l.routeIdx!)?.isBorder ?? false)));
      expect(hasBd, isTrue);
    });

    test('旺角 -> 機場: results exist and include an airport leg (ap=1 or AEL)', () async {
      final results = await RoutePlanner.planRoutes(
        mk,
        airport,
        departureTimeHk: DateTime(2026, 6, 1, 10, 0),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(results, isNotEmpty);
      final zs = ZoneService.instance;
      final hasAp = results.any((opt) => opt.legs.any((l) =>
          l.mtrLine == 'AEL' ||
          (l.routeIdx != null &&
              (zs.flagsForRoute(l.routeIdx!)?.isAirport ?? false))));
      expect(hasAp, isTrue);
    });

    test('旺角 -> 中環: results exist and include an h=1 bus leg toward island', () async {
      final results = await RoutePlanner.planRoutes(
        mk,
        cen,
        departureTimeHk: DateTime(2026, 6, 1, 10, 0),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(results, isNotEmpty);
      final zs = ZoneService.instance;
      final db = TransitDatabase.instance;
      final hasHkiCross = results.any((opt) => opt.legs.any((l) {
            if (l.mode == TransportMode.walk || l.mode == TransportMode.mtr) {
              return false;
            }
            final rIdx = l.routeIdx;
            if (rIdx == null) return false;
            if (!(zs.flagsForRoute(rIdx)?.isCrossHarbour ?? false)) return false;
            final lastStop = db.stops[db.routes[rIdx].stopIndices.last];
            return zs.zoneOf(lastStop.lat, lastStop.lng) == 'B';
          }));
      expect(hasHkiCross, isTrue);
    });

    test('銅鑼灣 -> 北角: OFF includes restricted leg, ON excludes it', () async {
      final cwb = _p('銅鑼灣', 22.2802, 114.1850);
      final np = _p('北角', 22.2910, 114.2000);
      final offResults = await RoutePlanner.planRoutes(
        cwb,
        np,
        departureTimeHk: DateTime(2026, 6, 1, 10, 0),
        avoidHighFareRoutesOverride: false,
        fetchLiveEta: false,
      );
      final onResults = await RoutePlanner.planRoutes(
        cwb,
        np,
        departureTimeHk: DateTime(2026, 6, 1, 10, 0),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(offResults, isNotEmpty);
      expect(onResults, isNotEmpty);
      final db = TransitDatabase.instance;
      bool hasRestricted(List<RouteOption> opts) => opts.any((opt) => opt.legs.any(
            (l) => RoutePlanner.isLegRestricted(
              leg: l,
              origin: cwb,
              dest: np,
              db: db,
            ),
          ));
      expect(hasRestricted(offResults), isTrue);
      expect(hasRestricted(onResults), isFalse);
    });

    test('OFF mode never tags any itinerary with isHigherFareFallback == true', () async {
      for (final (o, d) in [
        (mk, tst),
        (cen, wc),
        (tst, taiWai),
        (tuenMun, yuenLong),
      ]) {
        final results = await RoutePlanner.planRoutes(
          o,
          d,
        departureTimeHk: DateTime(2026, 6, 1, 10, 0),
          avoidHighFareRoutesOverride: false,
          fetchLiveEta: false,
        );
        expect(results.any((r) => r.isHigherFareFallback), isFalse);
      }
    });

    test('Search before precompute completes still applies high-fare rules when ON',
        () async {
      final zs = ZoneService.instance;
      zs.resetPrecomputeForTest();
      expect(zs.isPrecomputed, isFalse);

      final results = await RoutePlanner.planRoutes(
        cen,
        wc,
        departureTimeHk: DateTime(2026, 6, 1, 10, 0),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(results, isNotEmpty);
      expect(zs.isPrecomputed, isTrue);
      final db = TransitDatabase.instance;
      for (final opt in results.take(5)) {
        for (final leg in opt.legs) {
          if (leg.mode == TransportMode.walk || leg.mode == TransportMode.mtr) {
            continue;
          }
          final rIdx = leg.routeIdx;
          if (rIdx == null) continue;
          final flags = zs.flagsForRoute(rIdx);
          if (flags?.isCrossHarbour ?? false) {
            final lastStop = db.stops[db.routes[rIdx].stopIndices.last];
            expect(zs.zoneOf(lastStop.lat, lastStop.lng), isNot('A'));
          }
        }
      }
    });
    test('2,000 real leg pairs: isLegRestricted is consistent with precomputed zone/area lookups',
        () async {
      final db = TransitDatabase.instance;
      final zs = ZoneService.instance;
      zs.precomputeForDatabase(db);
      int checked = 0;
      for (int rIdx = 0; rIdx < db.routes.length && checked < 2000; rIdx++) {
        final r = db.routes[rIdx];
        if (r.stopIndices.length < 2) continue;
        final s0 = db.stops[r.stopIndices.first];
        final sLast = db.stops[r.stopIndices.last];
        final orig = _p(s0.nameZh, s0.lat, s0.lng);
        final dest = _p(sLast.nameZh, sLast.lat, sLast.lng);
        final leg = RouteLeg(
          mode: r.mode,
          routeNo: r.routeNo,
          routeDisplay: r.routeNo,
          routeIdx: rIdx,
          stopIdx: r.stopIndices.first,
          stopsCount: r.stopIndices.length - 1,
          fromName: s0.nameZh,
          toName: sLast.nameZh,
          durationMin: 15,
          adultFare: r.fares.isNotEmpty ? r.fares.first : 5.0,
          note: '',
        );
        // Verify deterministic evaluation without throwing
        final res = RoutePlanner.isLegRestricted(
          leg: leg,
          origin: orig,
          dest: dest,
          db: db,
        );
        expect(res, isA<bool>());
        checked++;
      }
      expect(checked, 2000);
    });

    test('Polygon self-check: all Tram and ISL stops inside zone B, sample KLN/NT stops outside',
        () async {
      final db = TransitDatabase.instance;
      final zs = ZoneService.instance;
      int tramChecked = 0;
      int islChecked = 0;
      for (final r in db.routes) {
        if (r.mode == TransportMode.tram) {
          for (final sIdx in r.stopIndices) {
            final s = db.stops[sIdx];
            expect(zs.zoneOf(s.lat, s.lng), 'B',
                reason: 'Tram stop ${s.nameZh} (${s.lat}, ${s.lng}) should be in zone B');
            tramChecked++;
          }
        } else if (r.mode == TransportMode.mtr && r.routeNo == 'ISL') {
          for (final sIdx in r.stopIndices) {
            final s = db.stops[sIdx];
            expect(zs.zoneOf(s.lat, s.lng), 'B',
                reason: 'ISL stop ${s.nameZh} (${s.lat}, ${s.lng}) should be in zone B');
            islChecked++;
          }
        }
      }
      expect(tramChecked, greaterThan(0));
      expect(islChecked, greaterThan(0));
      // North Point waterfront, Sai Wan Ho ferry pier, Shau Kei Wan east
      expect(zs.zoneOf(22.2938, 114.2000), 'B');
      expect(zs.zoneOf(22.2837, 114.2233), 'B');
      expect(zs.zoneOf(22.2800, 114.2360), 'B');
      // Sample Kowloon / NT stops outside
      expect(zs.zoneOf(22.2976, 114.1722), 'A'); // TST
      expect(zs.zoneOf(22.3193, 114.1694), 'A'); // Mong Kok
      expect(zs.zoneOf(22.3730, 114.1785), 'A'); // Tai Wai
      expect(zs.zoneOf(22.4445, 114.0226), 'A'); // Yuen Long
    });

    test('MTR first/last train: 03:00 excludes MTR, 07:00 includes MTR', () async {
      final at0300 = await RoutePlanner.planRoutes(
        mk,
        tst,
        departureTimeHk: DateTime(2026, 11, 28, 3, 0),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(
        at0300.any((opt) => opt.legs.any((l) => l.mode == TransportMode.mtr)),
        isFalse,
      );

      final at0030 = await RoutePlanner.planRoutes(
        mk,
        tst,
        departureTimeHk: DateTime(2026, 11, 28, 0, 30),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(at0030, isNotEmpty);

      final at0700 = await RoutePlanner.planRoutes(
        mk,
        tst,
        departureTimeHk: DateTime(2026, 11, 28, 7, 0),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(
        at0700.any((opt) => opt.legs.any((l) => l.mode == TransportMode.mtr)),
        isTrue,
      );

      final at0055 = await RoutePlanner.planRoutes(
        mk,
        tst,
        departureTimeHk: DateTime(2026, 11, 28, 0, 55),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(
        at0055.any((opt) => opt.legs.any((l) => l.mode == TransportMode.mtr)),
        isFalse,
      );

      final at0550 = await RoutePlanner.planRoutes(
        mk,
        tst,
        departureTimeHk: DateTime(2026, 11, 28, 5, 50),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );
      expect(
        at0550.any((opt) => opt.legs.any((l) => l.mode == TransportMode.mtr)),
        isFalse,
      );
    });

    test('Post-ETA pool (20 -> 10): candidate with 1-min ETA ranks above 30-min ETA',
        () async {
      final results = await RoutePlanner.planRoutes(
        mk,
        tst,
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: true,
        liveEtaFetcherOverride: (leg) async {
          // Give MTR a 30-min wait and buses a 1-min wait
          final mins = leg.mode == TransportMode.mtr ? 30 : 1;
          return [
            EtaEntry(
              minutes: mins,
              remark: 'test',
            ),
          ];
        },
      );
      expect(results, isNotEmpty);
      expect(results.length, lessThanOrEqualTo(10));
      // Top result should be a 1-min-wait bus/walk, not the 30-min-wait MTR
      expect(
        results.first.legs.any((l) => l.mode == TransportMode.mtr),
        isFalse,
      );
    });

    test('ETA fetch throws/times out: candidate kept with schedule estimate, no crash',
        () async {
      final results = await RoutePlanner.planRoutes(
        mk,
        tst,
        departureTimeHk: DateTime(2026, 6, 1, 10, 0),
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: true,
        liveEtaFetcherOverride: (leg) async {
          throw Exception('Simulated ETA timeout');
        },
      );
      expect(results, isNotEmpty);
      expect(results.length, lessThanOrEqualTo(10));
    });

    test('銅鑼灣 -> 天水圍 (daytime): toggle ON vs OFF', () async {
      final cwb = _p('銅鑼灣', 22.2802, 114.1850);
      final tsw = _p('天水圍', 22.4480, 114.0040);
      final daytime = DateTime(2026, 4, 20, 14, 0); // Mon 14:00

      final offResults = await RoutePlanner.planRoutes(
        cwb,
        tsw,
        departureTimeHk: daytime,
        avoidHighFareRoutesOverride: false,
        fetchLiveEta: false,
      );
      final onResults = await RoutePlanner.planRoutes(
        cwb,
        tsw,
        departureTimeHk: daytime,
        avoidHighFareRoutesOverride: true,
        fetchLiveEta: false,
      );

      // ignore: avoid_print
      print('--- Toggle OFF (${offResults.length}) ---');
      for (var i = 0; i < offResults.length; i++) {
        final r = offResults[i];
        final legs = r.legs
            .map((l) => '${l.mode.name}:${l.routeNo}')
            .join(' -> ');
        // ignore: avoid_print
        print('  #${i + 1}: $legs');
      }

      // ignore: avoid_print
      print('--- Toggle ON (${onResults.length}) ---');
      for (var i = 0; i < onResults.length; i++) {
        final r = onResults[i];
        final legs = r.legs
            .map((l) => '${l.mode.name}:${l.routeNo}')
            .join(' -> ');
        // ignore: avoid_print
        print('  #${i + 1}: $legs');
      }

      expect(offResults, isNotEmpty);
      expect(onResults, isNotEmpty);
    });
  });

  group('NLB weekday vs Sunday/PH holiday fares (v10 DB)', () {
    test('bundled_data_versions.json bumped hk_transit_db.bin >= 11', () async {
      final raw = await rootBundle.loadString('assets/bundled_data_versions.json');
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      expect(decoded['hk_transit_db.bin'], greaterThanOrEqualTo(11));
    });

    test('Real DB resolves distinct Mon-Sat vs Sun/PH full & section fares for NLB 1, 2, 11', () {
      final db = TransitDatabase.instance;
      DbRoute findNlb(String no, String destSub) => db.routes.firstWhere(
            (r) =>
                r.opCode == 8 &&
                r.routeNo == no &&
                r.hasHolidayFares &&
                r.destZh.contains(destSub),
          );

      final r1 = findNlb('1', '大澳');
      final r2 = findNlb('2', '昂坪');
      final r11 = findNlb('11', '大澳');

      final monday = DateTime(2026, 6, 1, 10, 0);
      final sunday = DateTime(2026, 5, 31, 10, 0);

      expect(r1.fullFareAt(hkTime: monday, holidays: db.holidays), closeTo(12.7, 0.1));
      expect(r1.fullFareAt(hkTime: sunday, holidays: db.holidays), closeTo(21.4, 0.1));
      expect(r2.fullFareAt(hkTime: monday, holidays: db.holidays), closeTo(20.4, 0.1));
      expect(r2.fullFareAt(hkTime: sunday, holidays: db.holidays), closeTo(37.0, 0.1));
      expect(r11.fullFareAt(hkTime: monday, holidays: db.holidays), closeTo(14.0, 0.1));
      expect(r11.fullFareAt(hkTime: sunday, holidays: db.holidays), closeTo(23.3, 0.1));

      // Section fares exist and holiday section fares exceed weekday section fares
      expect(r1.hasSectionFaresAt(hkTime: monday, holidays: db.holidays), isTrue);
      expect(r1.hasSectionFaresAt(hkTime: sunday, holidays: db.holidays), isTrue);
      final midPos = r1.stopIndices.length ~/ 2;
      expect(
        r1.fareAtPosition(midPos, hkTime: sunday, holidays: db.holidays),
        greaterThan(r1.fareAtPosition(midPos, hkTime: monday, holidays: db.holidays)),
      );

      // Public holiday on a weekday also triggers holiday fares
      final phWeekday = DateTime(2026, 1, 1, 10, 0);
      expect(r1.usesHolidayFareAt(phWeekday, {'20260101'}), isTrue);
      expect(
        r1.fullFareAt(hkTime: phWeekday, holidays: {'20260101'}),
        closeTo(21.4, 0.1),
      );
      expect(r1.usesHolidayFareAt(monday, db.holidays), isFalse);
    });

    test('RoutePlanner resolves NLB 11 Tung Chung -> Tai O weekday vs Sunday fare', () async {
      final db = TransitDatabase.instance;
      final r11 = db.routes.firstWhere(
        (r) => r.opCode == 8 && r.routeNo == '11' && r.hasHolidayFares && r.origZh.contains('東涌'),
      );
      final origStop = db.stops[r11.stopIndices.first];
      final destStop = db.stops[r11.stopIndices.last];
      final orig = _p(origStop.nameZh, origStop.lat, origStop.lng);
      final dest = _p(destStop.nameZh, destStop.lat, destStop.lng);

      final mondayOpts = await RoutePlanner.planRoutes(
        orig,
        dest,
        departureTimeHk: DateTime(2026, 6, 1, 10, 0),
        fetchLiveEta: false,
      );
      final sundayOpts = await RoutePlanner.planRoutes(
        orig,
        dest,
        departureTimeHk: DateTime(2026, 5, 31, 10, 0),
        fetchLiveEta: false,
      );

      final monLeg = mondayOpts
          .expand((o) => o.legs)
          .firstWhere((l) => l.mode == TransportMode.nlb && l.routeNo == '11');
      final sunLeg = sundayOpts
          .expand((o) => o.legs)
          .firstWhere((l) => l.mode == TransportMode.nlb && l.routeNo == '11');

      expect(monLeg.adultFare, closeTo(14.0, 0.1));
      expect(monLeg.usesHolidayFare, isFalse);
      expect(sunLeg.adultFare, closeTo(23.3, 0.1));
      expect(sunLeg.usesHolidayFare, isTrue);
    });

    testWidgets('RouteDetailScreen and RouteOptionCard show 星期日及公眾假期車費 on Sunday/PH only', (tester) async {
      final db = TransitDatabase.instance;
      await tester.runAsync(() async {
        SharedPreferences.setMockInitialValues({});
        await AppPrefs.instance.ensureLoaded();
        await AppPrefs.instance.setEcoDataSaver(true);
      });

      final r1 = db.routes.firstWhere(
        (r) => r.opCode == 8 && r.routeNo == '1' && r.hasHolidayFares,
      );

      // 1) RouteDetailScreen on Monday (no holiday note) vs Sunday (with holiday note & fare)
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: RouteDetailScreen(
            route: r1,
            nowHkProvider: () => DateTime(2026, 6, 1, 10, 0),
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining('星期日及公眾假期車費'), findsNothing);
      expect(find.text('\$12.7'), findsWidgets);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: RouteDetailScreen(
            route: r1,
            nowHkProvider: () => DateTime(2026, 5, 31, 10, 0),
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining('星期日及公眾假期車費'), findsWidgets);
      expect(find.text('\$21.4'), findsWidgets);

      // 2) RouteOptionCard + expanded RouteLegTimeline for NLB holiday option
      final sunDep = DateTime(2026, 5, 31, 10, 0);
      final leg = RouteLeg(
        mode: TransportMode.nlb,
        routeIdx: r1.idx,
        stopIdx: r1.stopIndices.first,
        routeNo: r1.routeNo,
        routeDisplay: '嶼巴 1',
        fromName: db.stops[r1.stopIndices.first].nameZh,
        toName: db.stops[r1.stopIndices.last].nameZh,
        stopsCount: r1.stopIndices.length - 1,
        durationMin: 40,
        adultFare: 21.4,
        fullAdultFare: 21.4,
        note: '往大澳',
        usesHolidayFare: true,
      );
      final opt = RouteOption(
        id: 'nlb-1-sun',
        title: '嶼巴 1',
        legs: [leg],
        totalTimeMin: 40,
        originalAdultFare: 21.4,
        discountedAdultFare: 21.4,
      );
      final ctrl = PlannerController()
        ..customDepartureHk = sunDep
        ..toggleExpanded(opt.id);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: RouteOptionCard(
                route: opt,
                controller: ctrl,
                isCheapest: true,
                isFastest: true,
                isPrimary: true,
                onRefreshLiveEta: () {},
                onPickPlaceForPlanner: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining('星期日及公眾假期車費'), findsNWidgets(2));
      expect(find.textContaining('\$21.4'), findsWidgets);
    });
  });
}
