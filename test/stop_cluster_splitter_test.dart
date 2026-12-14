import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/stop_cluster_splitter.dart';
import 'package:hk_transit_app/services/stop_merger.dart';

DbStop _stop(int idx, String id, String nameZh, double lat, double lng) =>
    DbStop(
      idx: idx,
      stopId: id,
      nameZh: nameZh,
      nameEn: nameZh,
      lat: lat,
      lng: lng,
      mask: 1,
    );

DbRoute _route(
  int idx,
  String routeNo,
  String bound,
  List<int> stopIndices, {
  int opCode = 0,
}) =>
    DbRoute(
      idx: idx,
      opCode: opCode,
      mode: TransportMode.kmb,
      routeNo: routeNo,
      bound: bound,
      serviceType: '1',
      origZh: 'A',
      destZh: 'B',
      jtMin: 10,
      stopIndices: stopIndices,
      fares: const [],
      holidayFares: const [],
      gtfsId: '',
      schedules: const [],
    );

StopCluster _cluster(List<DbStop> stops, {double minDistM = 15.0}) {
  double lat = 0;
  double lng = 0;
  for (final s in stops) {
    lat += s.lat;
    lng += s.lng;
  }
  return StopCluster(
    lat: lat / stops.length,
    lng: lng / stops.length,
    stops: stops,
    minDistM: minDistM,
  );
}

void main() {
  group('StopClusterSplitter (Rule R8)', () {
    test('splits opposite-bearing roadside stops when gap >= 10m and dbear >= 120deg', () {
      // Northbound pair: 0 -> 1 (~0 deg), Southbound pair: 2 -> 3 (~180 deg)
      // Distance between stop 0 (22.30000, 114.17000) and stop 2 (22.30000, 114.17020) is ~20.6m
      final s0 = _stop(0, 'S0', '彌敦道', 22.30000, 114.17000);
      final s1 = _stop(1, 'S1', '下一站N', 22.30200, 114.17000);
      final s2 = _stop(2, 'S2', '彌敦道', 22.30000, 114.17020);
      final s3 = _stop(3, 'S3', '下一站S', 22.29800, 114.17020);
      final sPrevN = _stop(4, 'PN', '前站N', 22.29800, 114.17000);
      final sPrevS = _stop(5, 'PS', '前站S', 22.30200, 114.17020);

      final stops = [s0, s1, s2, s3, sPrevN, sPrevS];
      final routes = [
        _route(0, '1', 'O', [4, 0, 1]),
        _route(1, '1', 'I', [5, 2, 3]),
      ];

      final splitter = StopClusterSplitter();
      final out = splitter.splitWithData(
        [_cluster([s0, s2])],
        stops: stops,
        routes: routes,
      );

      expect(out.length, 2);
      expect(out[0].stops.map((s) => s.stopId).toList(), ['S0']);
      expect(out[1].stops.map((s) => s.stopId).toList(), ['S2']);
    });

    test('keeps cluster whole when gap < 10m', () {
      // ~5.1m apart
      final s0 = _stop(0, 'S0', '窄路站', 22.30000, 114.17000);
      final s1 = _stop(1, 'S1', 'N', 22.30200, 114.17000);
      final s2 = _stop(2, 'S2', '窄路站', 22.30000, 114.17005);
      final s3 = _stop(3, 'S3', 'S', 22.29800, 114.17005);
      final s4 = _stop(4, 'S4', 'PN', 22.29800, 114.17000);
      final s5 = _stop(5, 'S5', 'PS', 22.30200, 114.17005);

      final out = StopClusterSplitter().splitWithData(
        [_cluster([s0, s2])],
        stops: [s0, s1, s2, s3, s4, s5],
        routes: [
          _route(0, '1', 'O', [4, 0, 1]),
          _route(1, '1', 'I', [5, 2, 3]),
        ],
      );

      expect(out.length, 1);
      expect(out.single.stops.length, 2);
    });

    test('keeps cluster whole when 90 < dbear < 120deg', () {
      // 0 deg vs 105 deg -> dbear = 105 < 120
      final s0 = _stop(0, 'S0', '轉彎口', 22.30000, 114.17000);
      final s1 = _stop(1, 'S1', 'N', 22.30200, 114.17000);
      final s2 = _stop(2, 'S2', '轉彎口', 22.30000, 114.17030);
      final s3 = _stop(3, 'S3', 'ESE', 22.29948, 114.17200);
      final s4 = _stop(4, 'S4', 'PN', 22.29800, 114.17000);
      final s5 = _stop(5, 'S5', 'PESE', 22.30052, 114.16830);

      final out = StopClusterSplitter().splitWithData(
        [_cluster([s0, s2])],
        stops: [s0, s1, s2, s3, s4, s5],
        routes: [
          _route(0, '1', 'O', [4, 0, 1]),
          _route(1, '1', 'I', [5, 2, 3]),
        ],
      );

      expect(out.length, 1);
    });

    for (final kw in ['總站', '交匯處', '轉車站', '轉乘站', '口岸', '碼頭']) {
      test('protects cluster matching keyword "$kw"', () {
        final s0 = _stop(0, 'S0', '測試$kw', 22.30000, 114.17000);
        final s1 = _stop(1, 'S1', 'N', 22.30200, 114.17000);
        final s2 = _stop(2, 'S2', '測試$kw', 22.30000, 114.17030);
        final s3 = _stop(3, 'S3', 'S', 22.29800, 114.17030);
        final s4 = _stop(4, 'S4', 'PN', 22.29800, 114.17000);
        final s5 = _stop(5, 'S5', 'PS', 22.30200, 114.17030);

        final out = StopClusterSplitter().splitWithData(
          [_cluster([s0, s2])],
          stops: [s0, s1, s2, s3, s4, s5],
          routes: [
            _route(0, '1', 'O', [4, 0, 1]),
            _route(1, '1', 'I', [5, 2, 3]),
          ],
        );

        expect(out.length, 1);
      });
    }

    for (final roadName in ['貨櫃碼頭南路', '貨櫃碼頭路']) {
      test('does NOT protect road name "$roadName"', () {
        final s0 = _stop(0, 'S0', roadName, 22.30000, 114.17000);
        final s1 = _stop(1, 'S1', 'N', 22.30200, 114.17000);
        final s2 = _stop(2, 'S2', roadName, 22.30000, 114.17030);
        final s3 = _stop(3, 'S3', 'S', 22.29800, 114.17030);
        final s4 = _stop(4, 'S4', 'PN', 22.29800, 114.17000);
        final s5 = _stop(5, 'S5', 'PS', 22.30200, 114.17030);

        final out = StopClusterSplitter().splitWithData(
          [_cluster([s0, s2])],
          stops: [s0, s1, s2, s3, s4, s5],
          routes: [
            _route(0, '1', 'O', [4, 0, 1]),
            _route(1, '1', 'I', [5, 2, 3]),
          ],
        );

        expect(out.length, 2);
      });
    }

    test('route_ends = 1 splits, route_ends = 2 keeps whole', () {
      final s0 = _stop(0, 'S0', '某路', 22.30000, 114.17000);
      final s1 = _stop(1, 'S1', 'N', 22.30200, 114.17000);
      final s2 = _stop(2, 'S2', '某路', 22.30000, 114.17030);
      final s3 = _stop(3, 'S3', 'S', 22.29800, 114.17030);
      final s4 = _stop(4, 'S4', 'PN', 22.29800, 114.17000);
      final s5 = _stop(5, 'S5', 'PS', 22.30200, 114.17030);
      final stops = [s0, s1, s2, s3, s4, s5];

      // route_ends = 1 (only route 10/O ends at s0)
      final out1 = StopClusterSplitter().splitWithData(
        [_cluster([s0, s2])],
        stops: stops,
        routes: [
          _route(0, '1', 'O', [4, 0, 1]),
          _route(1, '1', 'I', [5, 2, 3]),
          _route(2, '10', 'O', [4, 0]),
        ],
      );
      expect(out1.length, 2);

      // route_ends = 2 (route 10/O ends at s0 AND route 10/I starts at s2)
      final out2 = StopClusterSplitter().splitWithData(
        [_cluster([s0, s2])],
        stops: stops,
        routes: [
          _route(0, '1', 'O', [4, 0, 1]),
          _route(1, '1', 'I', [5, 2, 3]),
          _route(2, '10', 'O', [4, 0]),
          _route(3, '10', 'I', [2, 3]),
        ],
      );
      expect(out2.length, 1);
    });

    test('null-bearing stop attaches to nearest group', () {
      final s0 = _stop(0, 'S0', '車站', 22.30000, 114.17000);
      final s1 = _stop(1, 'S1', 'N', 22.30200, 114.17000);
      final s2 = _stop(2, 'S2', '車站', 22.30000, 114.17030);
      final s3 = _stop(3, 'S3', 'S', 22.29800, 114.17030);
      final s4 = _stop(4, 'S4', 'PN', 22.29800, 114.17000);
      final s5 = _stop(5, 'S5', 'PS', 22.30200, 114.17030);
      // Null-bearing stop close to S2
      final sNull = _stop(6, 'SN', '車站', 22.30001, 114.17029);

      final out = StopClusterSplitter().splitWithData(
        [_cluster([s0, s2, sNull])],
        stops: [s0, s1, s2, s3, s4, s5, sNull],
        routes: [
          _route(0, '1', 'O', [4, 0, 1]),
          _route(1, '1', 'I', [5, 2, 3]),
        ],
      );

      expect(out.length, 2);
      expect(out[0].stops.map((s) => s.stopId).toList(), ['S0']);
      expect(out[1].stops.map((s) => s.stopId).toList(), ['S2', 'SN']);
    });

    test('no-bearing cluster is not split', () {
      final s0 = _stop(0, 'S0', '孤立站', 22.30000, 114.17000);
      final s1 = _stop(1, 'S1', '孤立站', 22.30000, 114.17030);

      final out = StopClusterSplitter().splitWithData(
        [_cluster([s0, s1])],
        stops: [s0, s1],
        routes: const [],
      );

      expect(out.length, 1);
      expect(out.single.stops.length, 2);
    });

    test('3-group all-pass splits; 3-group one-pair-fail keeps whole', () {
      // Three directions separated by 120 deg each: 0 deg (N), 120 deg (ESE), 240 deg (WSW)
      // At radius ~0.0002 deg (~21-22m) from center, pairwise distances are ~37m (>=10m)
      final sA = _stop(0, 'SA', '三岔口', 22.30020, 114.17000); // N
      final sB = _stop(1, 'SB', '三岔口', 22.29990, 114.17017); // SE
      final sC = _stop(2, 'SC', '三岔口', 22.29990, 114.16983); // SW

      // Next stops far along 0, 120, 240 deg
      final nA = _stop(3, 'NA', 'NA', 22.301998345573423, 114.17003392818647);
      final pA = _stop(4, 'PA', 'PA', 22.29820, 114.17000);
      final nB = _stop(5, 'NB', 'NB', 22.298973624284475, 114.17183634934861);
      final pB = _stop(6, 'PB', 'PB', 22.30090, 114.16844);
      final nC = _stop(7, 'NC', 'NC', 22.299027991541745, 114.16812971740806);
      final pC = _stop(8, 'PC', 'PC', 22.30090, 114.17156);

      final outPass = StopClusterSplitter().splitWithData(
        [_cluster([sA, sB, sC])],
        stops: [sA, sB, sC, nA, pA, nB, pB, nC, pC],
        routes: [
          _route(0, '1', 'O', [4, 0, 3]),
          _route(1, '2', 'O', [6, 1, 5]),
          _route(2, '3', 'O', [8, 2, 7]),
        ],
      );
      expect(outPass.length, 3);

      // Now move sC close to sB (<10m) so one pair fails -> whole cluster kept
      final sCClose = _stop(2, 'SC', '三岔口', 22.29990, 114.17012);
      final outFail = StopClusterSplitter().splitWithData(
        [_cluster([sA, sB, sCClose])],
        stops: [sA, sB, sCClose, nA, pA, nB, pB, nC, pC],
        routes: [
          _route(0, '1', 'O', [4, 0, 3]),
          _route(1, '2', 'O', [6, 1, 5]),
          _route(2, '3', 'O', [8, 2, 7]),
        ],
      );
      expect(outFail.length, 1);
      expect(outFail.single.stops.length, 3);
    });

    test('deterministic output on repeated calls', () {
      final s0 = _stop(0, 'S0', '彌敦道', 22.30000, 114.17000);
      final s1 = _stop(1, 'S1', 'N', 22.30200, 114.17000);
      final s2 = _stop(2, 'S2', '彌敦道', 22.30000, 114.17020);
      final s3 = _stop(3, 'S3', 'S', 22.29800, 114.17020);
      final s4 = _stop(4, 'S4', 'PN', 22.29800, 114.17000);
      final s5 = _stop(5, 'S5', 'PS', 22.30200, 114.17020);
      final input = [_cluster([s0, s2])];
      final stops = [s0, s1, s2, s3, s4, s5];
      final routes = [
        _route(0, '1', 'O', [4, 0, 1]),
        _route(1, '1', 'I', [5, 2, 3]),
      ];

      final splitter = StopClusterSplitter();
      final out1 = splitter.splitWithData(input, stops: stops, routes: routes);
      final out2 = splitter.splitWithData(input, stops: stops, routes: routes);

      expect(
        out1.map((c) => c.stops.map((s) => s.stopId).toList()).toList(),
        equals(out2.map((c) => c.stops.map((s) => s.stopId).toList()).toList()),
      );
    });

    test('recomputes sub-cluster minDistM and stably re-sorts interleaved clusters', () {
      final s0 = _stop(0, 'S0', '彌敦道', 22.30000, 114.17000);
      final s1 = _stop(1, 'S1', 'N', 22.30200, 114.17000);
      final s2 = _stop(2, 'S2', '彌敦道', 22.30000, 114.17020);
      final s3 = _stop(3, 'S3', 'S', 22.29800, 114.17020);
      final s4 = _stop(4, 'S4', 'PN', 22.29800, 114.17000);
      final s5 = _stop(5, 'S5', 'PS', 22.30200, 114.17020);
      final sMid = _stop(6, 'SM', '中間站', 22.30100, 114.17100);

      final stops = [s0, s1, s2, s3, s4, s5, sMid];
      final routes = [
        _route(0, '1', 'O', [4, 0, 1]),
        _route(1, '1', 'I', [5, 2, 3]),
      ];
      final dists = <int, double>{
        s0.idx: 100.0,
        s2.idx: 180.0,
        sMid.idx: 150.0,
      };

      final splitter = StopClusterSplitter();
      // Case 1: single split cluster [100, 180]
      final outSingle = splitter.splitWithData(
        [_cluster([s0, s2], minDistM: 100.0)],
        stops: stops,
        routes: routes,
        stopDistancesM: dists,
      );
      expect(outSingle.map((c) => c.minDistM).toList(), [100.0, 180.0]);
      expect(outSingle.map((c) => c.stops.single.stopId).toList(), ['S0', 'S2']);

      // Case 2: interleaved with another cluster at 150m -> [100, 150, 180]
      final outInterleaved = splitter.splitWithData(
        [
          _cluster([s0, s2], minDistM: 100.0),
          _cluster([sMid], minDistM: 150.0),
        ],
        stops: stops,
        routes: routes,
        stopDistancesM: dists,
      );
      expect(outInterleaved.map((c) => c.minDistM).toList(), [100.0, 150.0, 180.0]);
      expect(
        outInterleaved.map((c) => c.stops.single.stopId).toList(),
        ['S0', 'SM', 'S2'],
      );
    });
  });
}
