import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/data/mtr_guide_data.dart';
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
    expect(fwd, 575);
    expect(rev, 575);

    final est = MtrGuideData.estimateHkWalk(
      fromLat: 22.4196,
      fromLng: 114.2068,
      toLat: s.lat,
      toLng: s.lng,
    );
    expect(est.walkMeters, 575);
    expect(est.minutes, 10); // (575 / 68 + 1.5).round()
  });
}
