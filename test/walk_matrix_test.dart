import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/data/mtr_guide_data.dart';
import 'package:hk_transit_app/services/elevation_service.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/walk_matrix.dart';
import 'package:hk_transit_app/services/zone_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    WalkMatrix.instance.resetForTest();
  });

  test('WalkMatrix symmetric lookup, 25m snap tolerance, and null fallback', () {
    const pLat = 22.41960;
    const pLng = 114.20680;
    const sLat = 22.41366;
    const sLng = 114.21004;

    WalkMatrix.instance.loadForTesting(
      stops: const ['STOP_UNI'],
      places: const {
        'cuhk': [
          [0, 1012],
        ],
      },
      placeCoords: const {'cuhk': (pLat, pLng)},
      stopCoords: const {'STOP_UNI': (sLat, sLng)},
    );

    // Exact match both directions
    expect(WalkMatrix.instance.realWalkMeters(pLat, pLng, sLat, sLng), 1012);
    expect(WalkMatrix.instance.realWalkMeters(sLat, sLng, pLat, pLng), 1012);

    // Within 25 m (~15 m lat shift = 0.000135 deg) still matches both directions
    expect(
      WalkMatrix.instance.realWalkMeters(pLat + 0.000135, pLng, sLat, sLng - 0.00010),
      1012,
    );
    expect(
      WalkMatrix.instance.realWalkMeters(sLat, sLng - 0.00010, pLat + 0.000135, pLng),
      1012,
    );

    // Beyond 25 m (~35 m lat shift = 0.00032 deg) returns null (GPS/unmatched fallback)
    expect(
      WalkMatrix.instance.realWalkMeters(pLat + 0.00032, pLng, sLat, sLng),
      isNull,
    );
    expect(
      WalkMatrix.instance.realWalkMeters(pLat, pLng, sLat + 0.00032, sLng),
      isNull,
    );
    expect(
      WalkMatrix.instance.realWalkMeters(22.3193, 114.1694, 22.3230, 114.1720),
      isNull,
    );
  });

  test('WalkMatrix validator and bundled walk_matrix.bin integration with estimateHkWalk', () async {
    expect(WalkMatrix.validateMatrixBytes(Uint8List(0)), isNotNull);
    final badVer = gzip.encode(utf8.encode('{"v":2,"stops":["a"],"places":{"p":[[0,10]]}}'));
    expect(WalkMatrix.validateMatrixBytes(Uint8List.fromList(badVer)), isNotNull);

    final bundledBytes = await rootBundle.load('assets/walk_matrix.bin');
    expect(
      WalkMatrix.validateMatrixBytes(bundledBytes.buffer.asUint8List()),
      isNull,
    );

    await TransitDatabase.instance.ensureLoaded();
    await ZoneService.instance.load();
    await WalkMatrix.instance.ensureLoaded();
    expect(WalkMatrix.instance.placeCount, greaterThan(10000));

    // cuhk (22.4196, 114.2068) <-> 20007587 (from DB stops) is 575m in bundled matrix
    final sIdx = TransitDatabase.instance.stopIdToIdx['20007587']!;
    final s = TransitDatabase.instance.stops[sIdx];
    final fwd = WalkMatrix.instance.realWalkMeters(22.4196, 114.2068, s.lat, s.lng);
    final rev = WalkMatrix.instance.realWalkMeters(s.lat, s.lng, 22.4196, 114.2068);
    expect(fwd, 1706);
    expect(rev, 1706);

    final est = MtrGuideData.estimateHkWalk(
      fromLat: 22.4196,
      fromLng: 114.2068,
      toLat: s.lat,
      toLng: s.lng,
    );
    expect(est.walkMeters, 1706);
    // Tobler downhill speed factor (elev 42m -> 17m) scales 575/68 + 1.5s crossing wait to 9 min.
    final g575 = (ElevationService.instance.elevationAt(s.lat, s.lng)! -
            ElevationService.instance.elevationAt(22.4196, 114.2068)!) /
        TransitDatabase.distanceMeters(22.4196, 114.2068, s.lat, s.lng);
    final expectedMin575 = (1706 / (68.0 * MtrGuideData.toblerSpeedFactor(g575)) + 1.5).round();
    expect(est.minutes, expectedMin575);
  });

  group('station/exit origins', () {
    const stLat = 22.35680;
    const stLng = 114.12790;
    // ~380 m north (paired) and ~600 m east (in 1000 m coverage, no pair)
    const nearLat = stLat + 380 / 111320.0;
    const nearLng = stLng;
    const gapLat = stLat;
    const gapLng = stLng + 600 / (111320.0 * 0.9254);
    const pLat = 22.41960;
    const pLng = 114.20680;
    const sLat = 22.41366;
    const sLng = 114.21004;

    void load({bool withStation = true}) {
      WalkMatrix.instance.loadForTesting(
        stops: const ['S_NEAR', 'S_UNI'],
        places: {
          'cuhk': [
            [1, 1012],
          ],
          if (withStation)
            'mtr:KWF': [
              [0, 455],
            ],
        },
        placeCoords: {
          'cuhk': (pLat, pLng),
          if (withStation) 'mtr:KWF': (stLat, stLng),
        },
        stopCoords: const {
          'S_NEAR': (nearLat, nearLng),
          'S_GAP': (gapLat, gapLng),
          'S_UNI': (sLat, sLng),
        },
      );
    }

    test('station origin hits, 25 m tolerance, symmetric; hk_places unchanged', () {
      load();
      expect(WalkMatrix.instance.realWalkMeters(stLat, stLng, nearLat, nearLng), 455);
      expect(WalkMatrix.instance.realWalkMeters(nearLat, nearLng, stLat, stLng), 455);
      // 15 m off the station and 15 m off the stop still match.
      expect(
        WalkMatrix.instance.realWalkMeters(
            stLat + 0.000135, stLng, nearLat, nearLng - 0.000135),
        455,
      );
      // 35 m off the station: no hit.
      expect(
        WalkMatrix.instance.realWalkMeters(stLat + 0.00032, stLng, nearLat, nearLng),
        isNull,
      );
      // Place-only lookups return the same meters as before station origins.
      expect(WalkMatrix.instance.realWalkMeters(pLat, pLng, sLat, sLng), 1012);
      expect(WalkMatrix.instance.realWalkMeters(sLat, sLng, pLat, pLng), 1012);
    });

    test('missing in-range station pair is unverified -> detour factor 2.0', () {
      load();
      final straight =
          TransitDatabase.distanceMeters(stLat, stLng, gapLat, gapLng);
      expect(straight, inInclusiveRange(590, 610));
      expect(WalkMatrix.instance.realWalkMeters(stLat, stLng, gapLat, gapLng), isNull);
      final est = MtrGuideData.estimateHkWalk(
        fromLat: stLat,
        fromLng: stLng,
        toLat: gapLat,
        toLng: gapLng,
      );
      expect(est.walkMeters, (straight * MtrGuideData.kStationGapDetourFactor).round());
      // Reverse direction behaves the same.
      final rev = MtrGuideData.estimateHkWalk(
        fromLat: gapLat,
        fromLng: gapLng,
        toLat: stLat,
        toLng: stLng,
      );
      expect(rev.walkMeters, est.walkMeters);
      // A far-away pair (no station origin nearby) keeps the 1.18 factor.
      final plain = MtrGuideData.estimateHkWalk(
        fromLat: 22.30,
        fromLng: 114.10,
        toLat: 22.305,
        toLng: 114.10,
      );
      final plainStraight =
          TransitDatabase.distanceMeters(22.30, 114.10, 22.305, 114.10);
      expect(plain.walkMeters, (plainStraight * 1.18).round());
    });

    test('without station origins loaded the coverage rule is inert', () {
      load(withStation: false);
      final straight =
          TransitDatabase.distanceMeters(stLat, stLng, gapLat, gapLng);
      final est = MtrGuideData.estimateHkWalk(
        fromLat: stLat,
        fromLng: stLng,
        toLat: gapLat,
        toLng: gapLng,
      );
      expect(est.walkMeters, (straight * 1.18).round());
    });

    test('new-format bin with additive origins key passes the v1 validator', () {
      final bytes = gzip.encode(utf8.encode(jsonEncode({
        'v': 1,
        'osm': '2026-12-01',
        'stops': ['S_NEAR'],
        'places': {
          'cuhk': [
            [0, 10],
          ],
          'mtr:KWF': [
            [0, 455],
          ],
        },
        'origins': {
          'mtr:KWF': [stLat, stLng],
        },
      })));
      expect(WalkMatrix.validateMatrixBytes(Uint8List.fromList(bytes)), isNull);
    });

    test('real DB station coordinates hit mtr:KWF/TUM/MOK/SHT/CEN/KWT origins', () async {
      await TransitDatabase.instance.ensureLoaded();
      final db = TransitDatabase.instance;
      const codes = ['KWF', 'TUM', 'MOK', 'SHT', 'CEN', 'KWT'];
      final places = <String, List<List<int>>>{};
      final placeCoords = <String, (double, double)>{};
      final stopCoords = <String, (double, double)>{};
      final stopsList = <String>[];
      for (int i = 0; i < codes.length; i++) {
        final s = db.stops[db.stopIdToIdx[codes[i]]!];
        final bsId = 'BS_${codes[i]}';
        stopsList.add(bsId);
        stopCoords[bsId] = (s.lat + 0.001, s.lng);
        places['mtr:${codes[i]}'] = [
          [i, 150 + i],
        ];
        placeCoords['mtr:${codes[i]}'] = (s.lat, s.lng);
      }
      WalkMatrix.instance.loadForTesting(
        stops: stopsList,
        places: places,
        placeCoords: placeCoords,
        stopCoords: stopCoords,
      );
      for (int i = 0; i < codes.length; i++) {
        final s = db.stops[db.stopIdToIdx[codes[i]]!];
        expect(
          WalkMatrix.instance.realWalkMeters(
            s.lat,
            s.lng,
            s.lat + 0.001,
            s.lng,
          ),
          150 + i,
        );
      }
    });
  });

  test('CUHK entrances in walk_matrix.bin (25 m snap + spot-checks)', () async {
    await TransitDatabase.instance.ensureLoaded();
    await ZoneService.instance.load();
    await WalkMatrix.instance.ensureLoaded();

    final db = TransitDatabase.instance;
    final kmbCuhk = db.stops[db.stopIdToIdx['BA62013252AC96B5']!];
    final uniStop = db.stops[db.stopIdToIdx['UNI']!];

    for (final e in ZoneService.kCuhkEntrances) {
      // Exact coordinate and 15 m offset (within 25 m snap) must both hit
      final mExact = WalkMatrix.instance.realWalkMeters(kmbCuhk.lat, kmbCuhk.lng, e.lat, e.lng);
      final mSnap = WalkMatrix.instance.realWalkMeters(kmbCuhk.lat, kmbCuhk.lng, e.lat + 0.00013, e.lng);
      expect(mExact, isNotNull, reason: e.id);
      expect(mSnap, mExact, reason: '${e.id} 15m snap');

      final lpM = WalkMatrix.instance.realWalkMeters(22.4162, 114.19966, e.lat, e.lng);
      final lpEst = MtrGuideData.estimateHkWalk(fromLat: 22.4162, fromLng: 114.19966, toLat: e.lat, toLng: e.lng);
      final uniM = WalkMatrix.instance.realWalkMeters(uniStop.lat, uniStop.lng, e.lat, e.lng);
      final kmbEst = MtrGuideData.estimateHkWalk(fromLat: kmbCuhk.lat, fromLng: kmbCuhk.lng, toLat: e.lat, toLng: e.lng);
      // ignore: avoid_print
      print('CUHK_SPOT ${e.nameZh}: 麗坪路=${lpM}m(${lpEst.minutes}m) UNI=${uniM}m KMB中文大學=${mExact}m(${kmbEst.minutes}m)');
    }
  });

  test('stop->stop pairs: 15m snap, symmetric, and bundled 20013029->DF3F6652DC307265', () async {
    await TransitDatabase.instance.ensureLoaded();
    await WalkMatrix.instance.ensureLoaded();

    // Bundled stop->stop hit: 20013029 -> DF3F6652DC307265 (API 2793.5m, gov 2835m)
    final fwd = WalkMatrix.instance.realWalkMeters(22.41342, 114.20201, 22.4183, 114.2018);
    final rev = WalkMatrix.instance.realWalkMeters(22.4183, 114.2018, 22.41342, 114.20201);
    expect(fwd, 2835);
    expect(rev, 2835);

    // Synthetic 15m snap boundary check
    WalkMatrix.instance.loadForTesting(
      stops: ['S1', 'S2'],
      places: const {},
      placeCoords: const {},
      stopCoords: {
        'S1': (22.3000, 114.1700),
        'S2': (22.3030, 114.1720),
      },
      stopPairs: [
        [0, 1, 642],
      ],
    );
    expect(WalkMatrix.instance.realWalkMeters(22.30009, 114.1700, 22.3030, 114.1720), 642);
    expect(WalkMatrix.instance.realWalkMeters(22.3030, 114.1720, 22.3000, 114.1700), 642);
    expect(WalkMatrix.instance.realWalkMeters(22.3002, 114.1700, 22.3030, 114.1720), isNull); // > 15m
    WalkMatrix.instance.resetForTest();
  });

  test('bundled walk_matrix.bin returns exit+90 values for guarded mtr:STA->stop pairs', () async {
    await TransitDatabase.instance.ensureLoaded();
    await WalkMatrix.instance.ensureLoaded();
    final db = TransitDatabase.instance;
    final adm = db.stops[db.stopIdToIdx['ADM']!];
    final s1 = db.stops[db.stopIdToIdx['0B5173319F41B63C']!];
    final s2 = db.stops[db.stopIdToIdx['003337']!];
    expect(WalkMatrix.instance.realWalkMeters(adm.lat, adm.lng, s1.lat, s1.lng), 371);
    expect(WalkMatrix.instance.realWalkMeters(adm.lat, adm.lng, s2.lat, s2.lng), 367);

    final cen = db.stops[db.stopIdToIdx['CEN']!];
    final aus = db.stops[db.stopIdToIdx['AUS']!];
    final jor = db.stops[db.stopIdToIdx['JOR']!];
    final cab = db.stops[db.stopIdToIdx['CAB']!];
    final tih = db.stops[db.stopIdToIdx['TIH']!];
    expect(WalkMatrix.instance.realWalkMeters(adm.lat, adm.lng, cen.lat, cen.lng), 968);
    expect(WalkMatrix.instance.realWalkMeters(aus.lat, aus.lng, jor.lat, jor.lng), 753);
    expect(WalkMatrix.instance.realWalkMeters(cab.lat, cab.lng, tih.lat, tih.lng), 954);
  });
}
