import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/data/mtr_guide_data.dart';
import 'package:hk_transit_app/services/elevation_service.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/walk_matrix.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Hillside fallback calibration across 6 sampled pairs + Lek Ping Rd anchor', () async {
    await TransitDatabase.instance.ensureLoaded();
    await ElevationService.instance.ensureLoaded();
    await MtrGuideData.ensureWalkBarriersLoaded();
    WalkMatrix.instance.resetForTest();
    MtrGuideData.clearWalkEstimateMemo();

    const fixtures = <({
      String district,
      String fromId,
      String toId,
      double fromLat,
      double fromLng,
      double toLat,
      double toLng,
      double apiMeters,
    })>[
      (
        district: 'LekPingRd',
        fromId: '20013029',
        toId: 'DF3F6652DC307265',
        fromLat: 22.41342,
        fromLng: 114.20201,
        toLat: 22.4183,
        toLng: 114.2018,
        apiMeters: 2793.5,
      ),
      (
        district: 'ShaTin',
        fromId: 'A7AFBCA40D458E0D',
        toId: '8EE5AC5D519C140E',
        fromLat: 22.37552,
        fromLng: 114.19218,
        toLat: 22.37276,
        toLng: 114.19669,
        apiMeters: 912.7,
      ),
      (
        district: 'TsuenWan',
        fromId: 'B97161BE6BCBD04D',
        toId: 'C5C940CF1281B923',
        fromLat: 22.37731,
        fromLng: 114.10393,
        toLat: 22.37637,
        toLng: 114.11071,
        apiMeters: 1043.0,
      ),
      (
        district: 'MidLevels',
        fromId: '20006958',
        toId: 'F0E38F5F6B40F1F3',
        fromLat: 22.28193,
        fromLng: 114.16132,
        toLat: 22.2765,
        toLng: 114.15739,
        apiMeters: 1394.6,
      ),
      (
        district: 'PokFuLam',
        fromId: '20004547',
        toId: '20014876',
        fromLat: 22.26969,
        fromLng: 114.13057,
        toLat: 22.27025,
        toLng: 114.12752,
        apiMeters: 512.9,
      ),
      (
        district: 'TaiPo',
        fromId: '20003192',
        toId: 'D03560F5A7014BB3',
        fromLat: 22.4424,
        fromLng: 114.17895,
        toLat: 22.43788,
        toLng: 114.18259,
        apiMeters: 756.6,
      ),
    ];

    final errors = <double>[];
    for (final f in fixtures) {
      final est = MtrGuideData.estimateHkWalk(
        fromLat: f.fromLat,
        fromLng: f.fromLng,
        toLat: f.toLat,
        toLng: f.toLng,
      );
      final errPct = ((est.walkMeters - f.apiMeters).abs() / f.apiMeters) * 100.0;
      errors.add(errPct);
      if (f.fromId == '20013029') {
        expect(errPct, lessThanOrEqualTo(15.0));
      }
      expect(errPct, lessThan(45.0), reason: '${f.district} ${f.fromId}->${f.toId}');
    }
    errors.sort();
    final medianErr = errors[errors.length ~/ 2];
    expect(medianErr, lessThan(20.0));
  });
}
