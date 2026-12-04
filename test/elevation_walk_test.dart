import 'dart:convert';
import 'dart:math';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/data/mtr_guide_data.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/elevation_service.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/walk_matrix.dart';
import 'package:hk_transit_app/services/zone_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    await TransitDatabase.instance.ensureLoaded();
    await ZoneService.instance.load();
    await WalkMatrix.instance.ensureLoaded();
    await ElevationService.instance.ensureLoaded();
    await MtrGuideData.ensureWalkBarriersLoaded();
  });

  test('convex climb and linear descent penalty table from code', () {
    for (final dh in [0, 3, 6, 9, 12, 15, 21, 30, 45, 60, 120, -9, -12, -15, -24]) {
      final p = ElevationService.terrainPenaltyMinutes(dh);
      // ignore: avoid_print
      print('TABLE dh=${dh}m -> ${p.toStringAsFixed(2)}m');
    }
    expect(ElevationService.terrainPenaltyMinutes(3), 0.0);
    expect(ElevationService.terrainPenaltyMinutes(6), closeTo(0.15, 1e-9));
    expect(ElevationService.terrainPenaltyMinutes(9), closeTo(0.45, 1e-9));
    expect(ElevationService.terrainPenaltyMinutes(12), closeTo(0.90, 1e-9));
    expect(ElevationService.terrainPenaltyMinutes(15), closeTo(1.50, 1e-9));
    expect(ElevationService.terrainPenaltyMinutes(21), closeTo(3.15, 1e-9));
    expect(ElevationService.terrainPenaltyMinutes(30), closeTo(6.75, 1e-9));
    expect(ElevationService.terrainPenaltyMinutes(45), closeTo(15.75, 1e-9));
    expect(ElevationService.terrainPenaltyMinutes(60), closeTo(28.50, 1e-9));
    expect(ElevationService.terrainPenaltyMinutes(120), 45.0);
    expect(ElevationService.terrainPenaltyMinutes(-12), 0.0);
    expect(ElevationService.terrainPenaltyMinutes(-15), closeTo(0.10, 1e-9));
  });

  test('real asset: uphill walks get climb > 0, flat waterfront gets 0, Peak Tram ride unchanged', () async {
    final db = TransitDatabase.instance;
    final kwf = db.stops[db.stopIdToIdx['KWF']!];
    final wahYuen = db.stops[db.stopIdToIdx['34FBE7E973FE5EF5']!];
    final estKwfWy = MtrGuideData.estimateHkWalk(
      fromLat: kwf.lat,
      fromLng: kwf.lng,
      toLat: wahYuen.lat,
      toLng: wahYuen.lng,
    );
    final dhKwfWy = ElevationService.instance.elevationAt(wahYuen.lat, wahYuen.lng)! -
        ElevationService.instance.elevationAt(kwf.lat, kwf.lng)!;
    final climbKwfWy = ElevationService.terrainPenaltyMinutes(dhKwfWy);
    // ignore: avoid_print
    print('CLIMB KWF->華員邨 dh=${dhKwfWy}m climb=${climbKwfWy.toStringAsFixed(2)}m est=${estKwfWy.walkMeters}m/${estKwfWy.minutes}m');
    expect(climbKwfWy, greaterThan(0));

    final dhFotSw = ElevationService.instance.elevationById('osm_way_290096912')! -
        ElevationService.instance.elevationById('FOT')!;
    final climbFotSw = ElevationService.terrainPenaltyMinutes(dhFotSw);
    // ignore: avoid_print
    print('CLIMB FOT->穗禾苑 dh=${dhFotSw}m climb=${climbFotSw.toStringAsFixed(2)}m');
    expect(climbFotSw, greaterThan(0));

    final cen = db.stops[db.stopIdToIdx['CEN']!];
    final shw = db.stops[db.stopIdToIdx['SHW']!];
    final dhCenShw = ElevationService.instance.elevationAt(shw.lat, shw.lng)! -
        ElevationService.instance.elevationAt(cen.lat, cen.lng)!;
    expect(ElevationService.terrainPenaltyMinutes(dhCenShw), 0.0);

    // 中環 -> 山頂 still returns a candidate using Peak Tram or bus (ride legs unchanged)
    final cenP = db.getStopPlaceById('CEN')!;
    const peakP = TransitPlace(
      id: 'peak',
      nameZh: '山頂',
      nameEn: 'The Peak',
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: 22.2712,
      lng: 114.1499,
    );
    final peakOpts = await RoutePlanner.planRoutes(
      cenP,
      peakP,
      searchRadiusMeters: 800,
      departureTimeHk: DateTime(2026, 12, 4, 12, 0),
      fetchLiveEta: false,
    );
    expect(peakOpts, isNotEmpty);
  });

  test('hourly/time-of-day spot checks with terrain cost', () async {
    final db = TransitDatabase.instance;
    final kwf = db.getStopPlaceById('KWF')!;
    final kwt = db.getStopPlaceById('KWT')!;
    final tum = db.getStopPlaceById('TUM')!;
    final cen = db.getStopPlaceById('CEN')!;
    final fot = db.getStopPlaceById('FOT')!;
    const suiWo = TransitPlace(
      id: 'osm_way_290096912',
      nameZh: '穗禾苑',
      nameEn: 'Sui Wo Court',
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: 22.39245,
      lng: 114.19383,
    );
    final busOnly = {
      TransportMode.kmb,
      TransportMode.ctb,
      TransportMode.lwb,
      TransportMode.kmbCtb,
      TransportMode.nlb,
    };
    for (final h in [7, 12, 18]) {
      final dep = DateTime(2026, 12, 4, h, 0);
      final bOpts = await RoutePlanner.planRoutes(kwf, kwt, searchRadiusMeters: 1000, departureTimeHk: dep, enabledModes: busOnly, fetchLiveEta: false);
      // ignore: avoid_print
      print('TOP3 KWF->KWT(bus) ${h}h: ${bOpts.take(3).map((o) => '${o.title}(${o.effectiveTotalTimeMin()}m)').join(', ')}');
      final mOpts = await RoutePlanner.planRoutes(tum, cen, searchRadiusMeters: 700, departureTimeHk: dep, enabledModes: {TransportMode.mtr}, fetchLiveEta: false);
      // ignore: avoid_print
      print('TOP3 TUM->CEN(mtr) ${h}h: ${mOpts.take(3).map((o) => '${o.title}(${o.effectiveTotalTimeMin()}m)').join(', ')}');
    }
    final swOpts = await RoutePlanner.planRoutes(fot, suiWo, searchRadiusMeters: 1000, departureTimeHk: DateTime(2026, 12, 4, 12, 0), fetchLiveEta: false);
    // ignore: avoid_print
    print('TOP3 FOT->穗禾苑 12h: ${swOpts.take(3).map((o) => '${o.title}(${o.effectiveTotalTimeMin()}m)').join(', ')}');
  });

  test('station/exit origins resolve elevation (60 m snap); elevated KWF is not a mis-read climb', () async {
    final db = TransitDatabase.instance;
    final svc = ElevationService.instance;
    expect(svc.elevationById('mtr:KWF'), isNotNull);
    expect(svc.elevationById('exit:MTR_EXIT_KWF_A'), isNotNull);
    // Elevated KWF station value must not exceed its raw stop value (min rule).
    expect(svc.elevationById('mtr:KWF')!, lessThanOrEqualTo(svc.elevationById('KWF')!));
    final kwf = db.stops[db.stopIdToIdx['KWF']!];
    // 50 m north of the station point: beyond the 35 m stop snap, inside 60 m station snap.
    final near = svc.elevationAt(kwf.lat + 0.00045, kwf.lng);
    final far = svc.elevationAt(kwf.lat + 0.0012, kwf.lng); // ~130 m
    // ignore: avoid_print
    print('SNAP50 KWF near=$near far=$far');
  });

  test('200 random >150 m walks: count null-elevation endpoints', () async {
    final db = TransitDatabase.instance;
    final svc = ElevationService.instance;
    final rng = Random(20261204);
    svc.debugLongWalks = 0;
    svc.debugLongWalksNullElev = 0;
    int done = 0;
    while (done < 200) {
      final a = db.stops[rng.nextInt(db.stops.length)];
      final b = db.stops[rng.nextInt(db.stops.length)];
      final d = TransitDatabase.distanceMeters(a.lat, a.lng, b.lat, b.lng);
      if (d < 200 || d > 1200) continue;
      MtrGuideData.estimateHkWalk(fromLat: a.lat, fromLng: a.lng, toLat: b.lat, toLng: b.lng);
      done++;
    }
    // ignore: avoid_print
    print('NULLELEV long walks=${svc.debugLongWalks} nullElev=${svc.debugLongWalksNullElev}');
    expect(svc.debugLongWalks, greaterThan(0));
  });

  test('exit-origin / exit-destination walks: null-elevation counts', () async {
    final db = TransitDatabase.instance;
    final svc = ElevationService.instance;
    final exitsRoot = jsonDecode(await rootBundle.loadString('assets/mtr_exits_official.json')) as Map<String, dynamic>;
    final exits = <(double, double)>[];
    (exitsRoot['exits'] as Map<String, dynamic>).forEach((_, l) {
      for (final e in l as List) {
        exits.add(((e['lat'] as num).toDouble(), (e['lng'] as num).toDouble()));
      }
    });
    final rng = Random(4242);
    Future<(int, int)> run(bool fromExit, int n) async {
      svc.debugLongWalks = 0;
      svc.debugLongWalksNullElev = 0;
      int done = 0;
      while (done < n) {
        final ex = exits[rng.nextInt(exits.length)];
        final s = db.stops[rng.nextInt(db.stops.length)];
        final d = TransitDatabase.distanceMeters(ex.$1, ex.$2, s.lat, s.lng);
        if (d < 200 || d > 1200) continue;
        MtrGuideData.estimateHkWalk(
          fromLat: fromExit ? ex.$1 : s.lat,
          fromLng: fromExit ? ex.$2 : s.lng,
          toLat: fromExit ? s.lat : ex.$1,
          toLng: fromExit ? s.lng : ex.$2,
        );
        done++;
      }
      return (svc.debugLongWalks, svc.debugLongWalksNullElev);
    }
    final from = await run(true, 200);
    final to = await run(false, 100);
    // ignore: avoid_print
    print('EXITNULL from-exit long=${from.$1} null=${from.$2}; to-exit long=${to.$1} null=${to.$2}');
    expect(from.$2, 0);
    expect(to.$2, 0);
  });
}
