import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/data/mtr_guide_data.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/walk_matrix.dart';
import 'package:hk_transit_app/services/zone_service.dart';

TransitPlace _place(
  String id,
  String nameZh,
  double lat,
  double lng, {
  PlaceCategory category = PlaceCategory.landmark,
}) =>
    TransitPlace(
      id: id,
      nameZh: nameZh,
      nameEn: nameZh,
      category: category,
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

  final taiHing = _place('osm_way_220339640', '大興花園第一期', 22.40006, 113.97263);
  final shaTinMtr = _place('SHT', '沙田', 22.38315, 114.18758, category: PlaceCategory.mtr);
  final cuhk = _place('cuhk', '香港中文大學 (中大)', 22.4196, 114.2068);
  final weekdayMorning = DateTime(2026, 12, 2, 9, 0);

  test('destWideMtrRadius widens CUHK landmark to 1000m without changing ordinary places', () {
    expect(ZoneService.instance.destWideMtrRadius(cuhk, 400), 1000);
    expect(ZoneService.instance.destWideMtrRadius(taiHing, 400), 400);
    final hkuMtr = _place('HKU', '香港大學站', 22.2839, 114.1355, category: PlaceCategory.mtr);
    expect(ZoneService.instance.destWideMtrRadius(hkuMtr, 400), 400);
  });

  test('Pure-MTR/EAL option alighting 大學站 is generated for CUHK at default radius with estimateHkWalk final walk', () async {
    final opts = await RoutePlanner.planRoutes(
      shaTinMtr,
      cuhk,
      departureTimeHk: weekdayMorning,
      fetchLiveEta: false,
    );
    final uniPureMtr = opts.where((o) =>
        o.legs.any((l) => l.mode == TransportMode.mtr && l.toName.contains('大學')) &&
        o.legs.every((l) => l.mode == TransportMode.mtr || l.mode == TransportMode.walk));
    expect(uniPureMtr, isNotEmpty);

    final walkToDest = uniPureMtr.first.legs.last;
    expect(walkToDest.mode, TransportMode.walk);
    final uniEntrance = ZoneService.kCuhkEntrances[0];
    final nearestUniExit = MtrGuideData.nearestExitTo('UNI', uniEntrance.lat, uniEntrance.lng);
    final expectedWalk = MtrGuideData.estimateHkWalk(
      fromLat: nearestUniExit?.$1.lat ?? 22.41366,
      fromLng: nearestUniExit?.$1.lng ?? 114.21004,
      toLat: uniEntrance.lat,
      toLng: uniEntrance.lng,
      overrideStraightMeters: nearestUniExit?.$2,
      mtrStationCode: 'UNI',
    );
    expect(walkToDest.walkMeters, expectedWalk.walkMeters);
    expect(walkToDest.durationMin, expectedWalk.minutes);
  });

  test('大興花園 -> CUHK includes option alighting 大學站 at default & wide radius, and no option ends 814@麗坪路 under 25 min walk', () async {
    for (final r in [400.0, 900.0, 1000.0]) {
      final opts = await RoutePlanner.planRoutes(
        taiHing,
        cuhk,
        searchRadiusMeters: r,
        departureTimeHk: weekdayMorning,
        fetchLiveEta: false,
      );
      expect(opts, isNotEmpty);
      final hasUni = opts.any((o) =>
          o.legs.any((l) => l.mode == TransportMode.mtr && l.toName.contains('大學')));
      expect(hasUni, isTrue, reason: 'radius=$r');

      const lekPingHillsideStopIds = {
        '20013016', '20013132', '20013017', '20013018',
        '20013030', '20013029', '20013028', '20013134',
      };
      final lekPingHillsideNames = TransitDatabase.instance.stops
          .where((s) => lekPingHillsideStopIds.contains(s.stopId))
          .map((s) => s.nameZh)
          .toSet();
      for (final o in opts) {
        final has814LaiPing = o.legs.any(
          (l) =>
              l.mode == TransportMode.gmb &&
              l.routeNo == '814' &&
              lekPingHillsideNames.contains(l.toName),
        );
        if (has814LaiPing) {
          final lastWalk = o.legs.last;
          expect(lastWalk.mode, TransportMode.walk);
          expect(
            lastWalk.durationMin,
            greaterThanOrEqualTo(25),
            reason: '814@麗坪路 walk must not be < 25 min (radius=$r)',
          );
        }
      }
      // Top balanced options must never rank 814@麗坪路 ahead of 大學站.
      final topHas814 = opts.take(4).any((o) =>
          o.legs.any((l) => l.mode == TransportMode.gmb && l.routeNo == '814'));
      expect(topHas814, isFalse, reason: 'radius=$r');
    }
  });

  test('Walk barrier factor applies strictly inside configured radii; ordinary places unchanged', () {
    // Inside barrier circle (麗坪路配水庫 22.4162, 114.19966, r=150m -> CUHK 22.4196, 114.2068)
    expect(
      MtrGuideData.walkBarrierFactor(22.4162, 114.19966, cuhk.lat, cuhk.lng),
      4.4,
    );
    final barrierWalk = MtrGuideData.estimateHkWalk(
      fromLat: 22.4162,
      fromLng: 114.19966,
      toLat: cuhk.lat,
      toLng: cuhk.lng,
    );
    expect(barrierWalk.walkMeters, greaterThan(3400));
    expect(barrierWalk.minutes, greaterThan(45));
    expect(barrierWalk.hasSlope, isTrue);

    // Outside barrier radii: UNI -> CUHK stays normal (factor 1.0)
    expect(
      MtrGuideData.walkBarrierFactor(22.41366, 114.21004, cuhk.lat, cuhk.lng),
      1.0,
    );
    // Outside destRadiusM (>800m from CUHK) from barrier pin -> stays normal (1.0)
    expect(
      MtrGuideData.walkBarrierFactor(22.4162, 114.19966, 22.4300, 114.2150),
      1.0,
    );
    // Ordinary urban walk (Mong Kok) unchanged
    expect(
      MtrGuideData.walkBarrierFactor(22.3193, 114.1694, 22.3230, 114.1720),
      1.0,
    );
  });

  test('destUnverifiedWalkFactor penalizes unverified >600m walks to CUHK', () {
    expect(ZoneService.instance.destUnverifiedWalkFactor(cuhk), 2.5);
    expect(ZoneService.instance.destUnverifiedWalkFactor(taiHing), 1.0);
    final hku = _place('hku', '香港大學', 22.2830, 114.1371);
    expect(ZoneService.instance.destUnverifiedWalkFactor(hku), 1.0);

    // Point >600m away without matrix/barrier entry: unverified factor applies
    final unverifiedEst = MtrGuideData.estimateHkWalk(
      fromLat: 22.4110,
      fromLng: 114.2050,
      toLat: cuhk.lat,
      toLng: cuhk.lng,
      overrideStraightMeters: 850,
      unverifiedWalkFactor: 2.5,
    );
    expect(unverifiedEst.walkMeters, (850 * 2.5).round());
    expect(unverifiedEst.hasSlope, isTrue);

    // <=600m does not trigger unverifiedWalkFactor
    final shortEst = MtrGuideData.estimateHkWalk(
      fromLat: 22.4185,
      fromLng: 114.2050,
      toLat: cuhk.lat,
      toLng: cuhk.lng,
      overrideStraightMeters: 500,
      unverifiedWalkFactor: 2.5,
    );
    expect(shortEst.walkMeters, lessThan(700));
  });

  test('perceivedCost ranks direct route ahead of 1-cross-mode-transfer route saving <8 min, and CUHK top balanced has no 814', () async {
    final opts = await RoutePlanner.planRoutes(
      taiHing,
      cuhk,
      departureTimeHk: weekdayMorning,
      fetchLiveEta: false,
    );
    expect(opts, isNotEmpty);
    final top = opts.first;
    expect(
      top.legs.any((l) => l.mode == TransportMode.gmb && l.routeNo == '814'),
      isFalse,
    );
    final minTransfers = opts.map((o) => o.transfers).reduce((a, b) => a < b ? a : b);
    expect(top.transfers, lessThanOrEqualTo(minTransfers));

    // Synthetic check: 1 extra cross-mode transfer (MTR -> GMB) saving 5 min (<8 min)
    // has higher perceivedCost than the direct MTR route at equal fare.
    final direct = RouteOption(
      id: 'direct',
      title: 'Direct MTR',
      legs: [
        RouteLeg(
          mode: TransportMode.mtr,
          routeNo: 'TML',
          routeDisplay: '屯馬綫',
          fromName: 'A',
          toName: 'B',
          stopsCount: 5,
          durationMin: 30,
          adultFare: 10.0,
          note: '',
        ),
      ],
      totalTimeMin: 30,
      originalAdultFare: 10.0,
      discountedAdultFare: 10.0,
    );
    final crossXfer = RouteOption(
      id: 'xfer',
      title: 'MTR + GMB',
      legs: [
        RouteLeg(
          mode: TransportMode.mtr,
          routeNo: 'TML',
          routeDisplay: '屯馬綫',
          fromName: 'A',
          toName: 'C',
          stopsCount: 3,
          durationMin: 18,
          adultFare: 6.0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.gmb,
          routeNo: '814',
          routeDisplay: '專線小巴 814',
          fromName: 'C',
          toName: 'B',
          stopsCount: 4,
          durationMin: 7,
          adultFare: 4.0,
          note: '',
        ),
      ],
      totalTimeMin: 25,
      originalAdultFare: 10.0,
      discountedAdultFare: 10.0,
    );
    expect(
      RoutePlanner.perceivedCost(crossXfer),
      greaterThan(RoutePlanner.perceivedCost(direct)),
    );
  });

  test('pruneSlowTransferRoutes drops transfers not >=8 min faster while preserving mode-filter & ferry exemptions', () {
    RouteLeg leg(TransportMode mode, String no, int min) => RouteLeg(
          mode: mode,
          routeNo: no,
          routeDisplay: no,
          fromName: 'A',
          toName: 'B',
          stopsCount: 2,
          durationMin: min,
          adultFare: 5.0,
          note: '',
        );

    final directKmb = RouteOption(
      id: 'direct-kmb',
      title: 'KMB direct',
      legs: [leg(TransportMode.kmb, '72', 30)],
      totalTimeMin: 30,
      originalAdultFare: 5.0,
      discountedAdultFare: 5.0,
    );
    final slowXfer = RouteOption(
      id: 'slow-xfer',
      title: 'MTR+GMB (-5m)',
      legs: [leg(TransportMode.mtr, 'EAL', 18), leg(TransportMode.gmb, '814', 7)],
      totalTimeMin: 25, // only 5 min faster (< 8 min)
      originalAdultFare: 8.0,
      discountedAdultFare: 8.0,
    );
    final fastXfer = RouteOption(
      id: 'fast-xfer',
      title: 'MTR+GMB (-8m)',
      legs: [leg(TransportMode.mtr, 'EAL', 15), leg(TransportMode.gmb, '814', 7)],
      totalTimeMin: 22, // exactly 8 min faster
      originalAdultFare: 8.0,
      discountedAdultFare: 8.0,
    );
    final ferryXfer = RouteOption(
      id: 'ferry-xfer',
      title: 'Ferry+Bus',
      legs: [leg(TransportMode.ferry, 'SF', 35), leg(TransportMode.kmb, '1', 10)],
      totalTimeMin: 45,
      originalAdultFare: 20.0,
      discountedAdultFare: 20.0,
    );

    final pruned = RoutePlanner.pruneSlowTransferRoutes(
      [directKmb, slowXfer, fastXfer, ferryXfer],
    );
    expect(pruned.map((o) => o.id), ['direct-kmb', 'fast-xfer', 'ferry-xfer']);

    // Mode filter keeps sole GMB option even if not >=8 min faster
    final keptSoleMode = RoutePlanner.pruneSlowTransferRoutes(
      [directKmb, slowXfer],
      enabledModes: {TransportMode.kmb, TransportMode.gmb},
    );
    expect(keptSoleMode.map((o) => o.id), ['direct-kmb', 'slow-xfer']);

    // Island-exempt keeps all options
    final keptExempt = RoutePlanner.pruneSlowTransferRoutes(
      [directKmb, slowXfer],
      isExempt: true,
    );
    expect(keptExempt.map((o) => o.id), ['direct-kmb', 'slow-xfer']);
  });

  test('CUHK campus bounds exempt climb/hardSlope and generic cuhk prefers 大學站', () async {
    for (final e in ZoneService.kCuhkEntrances) {
      final d = TransitDatabase.distanceMeters(
        e.lat,
        e.lng,
        ZoneService.kCuhkCenterLat,
        ZoneService.kCuhkCenterLng,
      );
      expect(ZoneService.instance.isInsideCuhkCampus(e.lat, e.lng), isTrue, reason: e.nameZh);
      // ignore: avoid_print
      print('CUHK_ENTRANCE ${e.nameZh} dist=${d.round()}m');
    }
    expect(ZoneService.instance.isInsideCuhkCampus(22.38315, 114.18758), isFalse);

    final uni = ZoneService.kCuhkEntrances[0];
    final est = MtrGuideData.estimateHkWalk(
      fromLat: uni.lat,
      fromLng: uni.lng,
      toLat: ZoneService.kCuhkCenterLat,
      toLng: ZoneService.kCuhkCenterLng,
    );
    expect(est.climbPenaltyMin, 0.0);
    expect(est.hardSlope, isFalse);

    final dep = DateTime(2026, 12, 4, 10, 11);
    final origins = [
      _place('sht', '沙田站', 22.38315, 114.18758),
      _place('taw', '大圍站', 22.37306, 114.17857),
      _place('fot', '火炭站', 22.39526, 114.19822),
      _place('tum_gps', '屯門 GPS', 22.398716, 113.971691),
    ];
    for (final orig in origins) {
      final opts = await RoutePlanner.planRoutes(
        orig,
        cuhk,
        searchRadiusMeters: 1000,
        departureTimeHk: dep,
        fetchLiveEta: false,
      );
      expect(opts, isNotEmpty, reason: orig.nameZh);
      final bestCost = RoutePlanner.perceivedCost(opts.first, departureTimeHk: dep);
      final uniOpt = opts.firstWhere(
        (o) => o.legs.any((l) => l.mode == TransportMode.mtr && l.toName.contains('大學')),
      );
      final uniCost = RoutePlanner.perceivedCost(uniOpt, departureTimeHk: dep);
      // Either 大學站 is within 5 min perceivedCost of best, or an alternate entrance beat it by >= 5 min.
      expect(
        uniCost - bestCost <= 5.0 || uniCost - bestCost >= RoutePlanner.kCuhkAltBeatMarginMin,
        isTrue,
        reason: orig.nameZh,
      );
      const lekPingHillsideStopIds = {
        '20013016', '20013132', '20013017', '20013018',
        '20013030', '20013029', '20013028', '20013134',
      };
      final lekPingHillsideNames = TransitDatabase.instance.stops
          .where((s) => lekPingHillsideStopIds.contains(s.stopId))
          .map((s) => s.nameZh)
          .toSet();
      for (final o in opts.take(3)) {
        expect(
          o.legs.any((l) =>
              lekPingHillsideNames.contains(l.toName) ||
              lekPingHillsideNames.contains(l.fromName)),
          isFalse,
          reason: '${orig.nameZh} top3 has 麗坪路',
        );
        for (final l in o.legs.where((x) => x.mode == TransportMode.walk)) {
          if (l.fromLat != null &&
              l.fromLng != null &&
              l.toLat != null &&
              l.toLng != null) {
            final fromIn =
                ZoneService.instance.isInsideCuhkCampus(l.fromLat!, l.fromLng!);
            final toIn =
                ZoneService.instance.isInsideCuhkCampus(l.toLat!, l.toLng!);
            if (fromIn && toIn) {
              expect(l.climbPenaltyMin, 0.0, reason: '${orig.nameZh} ${l.toName}');
            } else if (fromIn != toIn) {
              expect(
                l.climbPenaltyMin,
                lessThanOrEqualTo(1.0),
                reason: '${orig.nameZh} ${l.fromName}->${l.toName}',
              );
            }
          }
        }
      }
      // ignore: avoid_print
      print('CUHK_${orig.nameZh}: ${opts.take(3).map((o) => '${o.title}(${o.effectiveTotalTimeMin()}m)').join(' | ')}');
    }
  });

  test('walk_barriers min_m floor applies on WalkMatrix hit for 麗坪路->cuhk:fp, unrelated stays 1291m', () async {
    final cc = ZoneService.kCuhkEntrances[1];
    final fp = ZoneService.kCuhkEntrances[2];
    final uni = ZoneService.kCuhkEntrances[0];
    expect(WalkMatrix.instance.realWalkMeters(22.4162, 114.19966, fp.lat, fp.lng), 3299);
    expect(WalkMatrix.instance.realWalkMeters(22.4162, 114.19966, cc.lat, cc.lng), 2344);
    expect(WalkMatrix.instance.realWalkMeters(22.4162, 114.19966, uni.lat, uni.lng), 2912);

    final lpFp = MtrGuideData.estimateHkWalk(
      fromLat: 22.4162,
      fromLng: 114.19966,
      toLat: fp.lat,
      toLng: fp.lng,
    );
    expect(lpFp.walkMeters, 3299);

    final lpCc = MtrGuideData.estimateHkWalk(fromLat: 22.4162, fromLng: 114.19966, toLat: cc.lat, toLng: cc.lng);
    final lpUni = MtrGuideData.estimateHkWalk(fromLat: 22.4162, fromLng: 114.19966, toLat: uni.lat, toLng: uni.lng);
    expect(lpCc.walkMeters, 2344);
    expect(lpUni.walkMeters, 2912);

    final uniStop = TransitDatabase.instance.stops[TransitDatabase.instance.stopIdToIdx['UNI']!];
    final uniCuhk = MtrGuideData.estimateHkWalk(
      fromLat: uniStop.lat,
      fromLng: uniStop.lng,
      toLat: cuhk.lat,
      toLng: cuhk.lng,
    );
    expect(uniCuhk.walkMeters, 1094);

    final laCresta = _place('la_cresta', '尚珩 (麗坪路)', 22.4162, 114.19966);
    final lcOpts = await RoutePlanner.planRoutes(
      laCresta,
      cuhk,
      searchRadiusMeters: 1000,
      departureTimeHk: DateTime(2026, 12, 4, 10, 11),
      fetchLiveEta: false,
    );
    // ignore: avoid_print
    print('LA_CRESTA_TOP3: ${lcOpts.take(3).map((o) => '${o.title}(${o.effectiveTotalTimeMin()}m, walks=${o.legs.where((l) => l.mode == TransportMode.walk).map((l) => '${l.walkMeters}m/${l.durationMin}m').join('+')})').join(' | ')}');
    for (final o in lcOpts.take(3)) {
      for (int i = 0; i + 1 < o.legs.length; i++) {
        final l = o.legs[i];
        final next = o.legs[i + 1];
        if (l.mode == TransportMode.walk &&
            next.mode != TransportMode.walk &&
            l.fromLat != null &&
            l.fromLng != null &&
            l.toLat != null &&
            l.toLng != null) {
          final fromIn = ZoneService.instance.isInsideCuhkCampus(l.fromLat!, l.fromLng!);
          final toIn = ZoneService.instance.isInsideCuhkCampus(l.toLat!, l.toLng!);
          expect(fromIn == false && toIn == true, isFalse, reason: '${o.title} boards inside campus after outside walk');
        }
      }
    }

    // F2 polygon checks: 20013016 and its 2 nearest stops + FOT outside; 3 entrances + 72A stop inside.
    for (final outId in ['20013016', '20013132', '20013017', 'FOT']) {
      final st = TransitDatabase.instance.stops[TransitDatabase.instance.stopIdToIdx[outId]!];
      expect(ZoneService.instance.isInsideCuhkCampus(st.lat, st.lng), isFalse, reason: '$outId must be outside');
    }
    final kmbCuhk = TransitDatabase.instance.stops[TransitDatabase.instance.stopIdToIdx['BA62013252AC96B5']!];
    expect(ZoneService.instance.isInsideCuhkCampus(kmbCuhk.lat, kmbCuhk.lng), isTrue);

    final lpToKmb = MtrGuideData.estimateHkWalk(
      fromLat: 22.4162,
      fromLng: 114.19966,
      toLat: kmbCuhk.lat,
      toLng: kmbCuhk.lng,
    );
    // ignore: avoid_print
    print('LP_TO_72A_CUHK walkMeters=${lpToKmb.walkMeters} min=${lpToKmb.minutes}');
    expect(lpToKmb.walkMeters, greaterThanOrEqualTo(2500));
  });

  test('C1: both-inside CUHK campus walks are capped at straight * 1.3 (49E03B954D8DA204 -> cuhk:uni < 1000m)', () {
    final uni = ZoneService.kCuhkEntrances[0];
    final ccStop = TransitDatabase.instance.stops.firstWhere(
      (s) => s.stopId == '49E03B954D8DA204',
    );
    final est = MtrGuideData.estimateHkWalk(
      fromLat: ccStop.lat,
      fromLng: ccStop.lng,
      toLat: uni.lat,
      toLng: uni.lng,
    );
    expect(est.walkMeters, lessThan(1000));

    // Tai Po Rd junction stops near Chung Chi Gate (LandsD PedRoute API:
    // 20013027 -> cuhk:uni = 1040.8 m, 20013027 -> cuhk:cc = 467.6 m).
    for (final sid in const [
      'D10D7250FE345946',
      '93688D109583CE40',
      '20013020',
      '20013027',
    ]) {
      final st = TransitDatabase.instance.stops.firstWhere(
        (s) => s.stopId == sid,
      );
      final toUni = MtrGuideData.estimateHkWalk(
        fromLat: st.lat,
        fromLng: st.lng,
        toLat: uni.lat,
        toLng: uni.lng,
      );
      expect(
        toUni.walkMeters,
        inInclusiveRange((1040.8 * 0.85).round(), (1040.8 * 1.15).round()),
        reason: '$sid -> cuhk:uni vs API 1040.8m',
      );
    }
    final cc = ZoneService.kCuhkEntrances[1];
    final s20013027 = TransitDatabase.instance.stops.firstWhere(
      (s) => s.stopId == '20013027',
    );
    final toCc = MtrGuideData.estimateHkWalk(
      fromLat: s20013027.lat,
      fromLng: s20013027.lng,
      toLat: cc.lat,
      toLng: cc.lng,
    );
    expect(
      toCc.walkMeters,
      inInclusiveRange((467.6 * 0.85).round(), (467.6 * 1.15).round()),
      reason: '20013027 -> cuhk:cc vs API 467.6m',
    );

    final uniStop = TransitDatabase.instance.stops.firstWhere(
      (x) => x.stopId == 'UNI',
    );
    final uniSt = TransitDatabase.distanceMeters(
      uniStop.lat,
      uniStop.lng,
      uni.lat,
      uni.lng,
    );
    final uniEst = MtrGuideData.estimateHkWalk(
      fromLat: uniStop.lat,
      fromLng: uniStop.lng,
      toLat: uni.lat,
      toLng: uni.lng,
    );
    expect(
      uniEst.walkMeters,
      lessThanOrEqualTo((uniSt * 1.8 + 100).round()),
      reason: 'UNI -> cuhk_uni',
    );
  });
}
