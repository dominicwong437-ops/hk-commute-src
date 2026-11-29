import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/l10n/app_strings.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void main() {
  DbStop makeStop(int idx, String nameZh, [String? nameEn]) => DbStop(
        idx: idx,
        stopId: 'S$idx',
        nameZh: nameZh,
        nameEn: nameEn ?? 'Stop $idx',
        lat: 22.3 + idx * 0.001,
        lng: 114.1 + idx * 0.001,
        mask: 1,
      );

  DbRoute makeRoute({
    required int idx,
    int opCode = 0,
    TransportMode mode = TransportMode.kmb,
    String routeNo = '41A',
    String bound = 'O',
    String serviceType = '1',
    String origZh = '起點A',
    String destZh = '終點Z',
    required List<int> stopIndices,
    List<double>? fares,
  }) =>
      DbRoute(
        idx: idx,
        opCode: opCode,
        mode: mode,
        routeNo: routeNo,
        bound: bound,
        serviceType: serviceType,
        origZh: origZh,
        destZh: destZh,
        jtMin: 30,
        stopIndices: stopIndices,
        fares: fares ?? List<double>.filled(stopIndices.length, 6.5),
        gtfsId: 'G$idx',
        schedules: const [],
      );

  group('postBoardingCompatible & groupPostBoardingEntries', () {
    test('identical remainder merges', () {
      final stops = [
        makeStop(0, '起點A'),
        makeStop(1, '起點B'),
        makeStop(2, '上車站'),
        makeStop(3, '站1'),
        makeStop(4, '站2'),
        makeStop(5, '站3'),
        makeStop(6, '終點Z'),
      ];
      final r1 = makeRoute(idx: 0, origZh: '起點A', stopIndices: [0, 2, 3, 4, 5, 6]);
      final r2 = makeRoute(
        idx: 1,
        serviceType: '2',
        origZh: '起點B',
        stopIndices: [1, 2, 3, 4, 5, 6],
      );
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, r2]);

      expect(db.postBoardingCompatible(r1, stops[2], r2, stops[2]), isTrue);
      final grouped = db.groupPostBoardingEntries<(DbRoute, DbStop)>(
        [(r1, stops[2]), (r2, stops[2])],
        (e) => e.$1,
        (e) => e.$2,
      );
      expect(grouped.length, 1);
      expect(grouped.first.primary.$1.serviceType, '1');
      expect(grouped.first.peers.length, 1);
      expect(grouped.first.variants, isEmpty);
    });

    test('superset with 2 extra stops merges and produces extra-stops hint', () {
      // Primary: 7 remaining stops; Variant: 9 remaining stops (2 extra, 2/9 = 22.2% <= 30%)
      final stops = [
        makeStop(0, '沙田市中心'),
        makeStop(1, '站1'),
        makeStop(2, '站2'),
        makeStop(3, '站3'),
        makeStop(4, '站4'),
        makeStop(5, '站5'),
        makeStop(6, '站6'),
        makeStop(7, '機場'),
        makeStop(8, '國泰城', 'Cathay City'),
        makeStop(9, '民航處總部', 'CAD HQ'),
      ];
      final r1 = makeRoute(
        idx: 0,
        routeNo: 'A41',
        destZh: '機場',
        stopIndices: [0, 1, 2, 3, 4, 5, 6, 7],
      );
      final r2 = makeRoute(
        idx: 1,
        routeNo: 'A41',
        serviceType: '3',
        destZh: '機場',
        stopIndices: [0, 1, 2, 3, 4, 5, 8, 6, 9, 7],
      );
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, r2]);

      expect(db.postBoardingCompatible(r1, stops[0], r2, stops[0]), isTrue);
      final extraZh = db.extraStopsForPeers(r1, stops[0], [(r2, stops[0])]);
      expect(extraZh, ['國泰城', '民航處總部']);
      expect(AppStrings.extraStopsHint(extraZh), '部分班次加停：國泰城、民航處總部');
      final extraEn =
          db.extraStopsForPeers(r1, stops[0], [(r2, stops[0])], isEn: true);
      expect(
        AppStrings.extraStopsHint(extraEn, isEn: true),
        'Some trips also stop at: Cathay City, CAD HQ',
      );
    });

    test('superset with 10 extra stops does not merge', () {
      final stops = List.generate(20, (i) => makeStop(i, '站$i'));
      final r1 = makeRoute(idx: 0, stopIndices: [0, 1, 2, 3, 4, 5, 19]);
      final r2 = makeRoute(
        idx: 1,
        serviceType: '3',
        stopIndices: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 19],
      );
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, r2]);

      expect(db.postBoardingCompatible(r1, stops[0], r2, stops[0]), isFalse);
    });

    test('different destination does not merge', () {
      final stops = List.generate(10, (i) => makeStop(i, '站$i'));
      final r1 = makeRoute(idx: 0, destZh: '站8', stopIndices: [0, 1, 2, 3, 4, 5, 8]);
      final r2 = makeRoute(
        idx: 1,
        serviceType: '3',
        destZh: '站9',
        stopIndices: [0, 1, 2, 3, 4, 5, 9],
      );
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, r2]);

      expect(db.postBoardingCompatible(r1, stops[0], r2, stops[0]), isFalse);
    });

    test('non-subsequence detour does not merge', () {
      final stops = List.generate(10, (i) => makeStop(i, '站$i'));
      final r1 = makeRoute(idx: 0, stopIndices: [0, 1, 2, 3, 4, 5, 9]);
      final r2 = makeRoute(
        idx: 1,
        serviceType: '3',
        stopIndices: [0, 1, 2, 7, 4, 5, 9], // replaces 3 with 7
      );
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, r2]);

      expect(db.postBoardingCompatible(r1, stops[0], r2, stops[0]), isFalse);
    });

    test('circular route uses old rule only', () {
      final stops = List.generate(10, (i) => makeStop(i, '站$i'));
      final r1 = makeRoute(
        idx: 0,
        origZh: '旺角',
        destZh: '旺角(循環線)',
        stopIndices: [0, 1, 2, 3, 4, 5, 6, 0],
      );
      final r2Same = makeRoute(
        idx: 1,
        serviceType: '2',
        origZh: '旺角',
        destZh: '旺角(循環線)',
        stopIndices: [0, 1, 2, 3, 4, 5, 6, 0],
      );
      final r3Extra = makeRoute(
        idx: 2,
        serviceType: '3',
        origZh: '旺角',
        destZh: '旺角(循環線)',
        stopIndices: [0, 1, 2, 3, 4, 5, 6, 7, 0],
      );
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, r2Same, r3Extra]);

      expect(db.postBoardingCompatible(r1, stops[0], r2Same, stops[0]), isTrue);
      expect(db.postBoardingCompatible(r1, stops[0], r3Extra, stops[0]), isFalse);
    });

    test('duplicate physical stopIdx in remainder uses old rule only', () {
      final stops = [
        makeStop(0, '上車站'),
        makeStop(1, '站1'),
        makeStop(2, '站2'),
        makeStop(3, '站3'),
        makeStop(4, '站4'),
        makeStop(5, '站5'),
        makeStop(6, '終點'),
      ];
      final r1 = makeRoute(idx: 0, stopIndices: [0, 1, 2, 3, 4, 6]);
      final r2DupIdx = makeRoute(
        idx: 1,
        serviceType: '3',
        stopIndices: [0, 1, 2, 3, 2, 4, 6], // physical stopIdx 2 repeated
      );
      final r3DupSame = makeRoute(
        idx: 2,
        serviceType: '4',
        stopIndices: [0, 1, 2, 3, 2, 4, 6],
      );
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, r2DupIdx, r3DupSame]);

      expect(db.postBoardingCompatible(r1, stops[0], r2DupIdx, stops[0]), isFalse);
      expect(db.postBoardingCompatible(r2DupIdx, stops[0], r3DupSame, stops[0]), isTrue);
    });

    test('81K-like case: 7 vs 11 stops with 4 extra and repeated name (different stopIdx) merges', () {
      final stops = [
        makeStop(0, '沙田市中心'),
        makeStop(1, '好運中心'),
        makeStop(2, '田園閣'),
        makeStop(3, '博康邨'),
        makeStop(4, '田家炳學校'),
        makeStop(5, '秦石邨'),
        makeStop(6, '秦石邨石瑩樓'),
        makeStop(7, '新田圍'),
        makeStop(8, '車公廟'),
        makeStop(9, '大圍轉車站'),
        makeStop(10, '大圍站總站'),
        makeStop(11, '車公廟'), // same name, different physical stopIdx
      ];
      final r1 = makeRoute(
        idx: 0,
        routeNo: '81K',
        destZh: '新田圍',
        stopIndices: [0, 1, 2, 3, 4, 5, 6, 7],
      );
      final r3 = makeRoute(
        idx: 1,
        routeNo: '81K',
        serviceType: '3',
        destZh: '新田圍',
        stopIndices: [0, 1, 2, 3, 4, 5, 8, 9, 10, 11, 6, 7],
      );
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, r3]);

      expect(db.postBoardingCompatible(r1, stops[0], r3, stops[0]), isTrue);
    });

    test('extra stops 5 of 11 does not merge', () {
      final stops = List.generate(12, (i) => makeStop(i, '站$i'));
      final r1 = makeRoute(idx: 0, stopIndices: [0, 1, 2, 3, 4, 5, 11]); // 6 remaining
      final r2 = makeRoute(
        idx: 1,
        serviceType: '3',
        stopIndices: [0, 1, 6, 2, 7, 3, 8, 4, 9, 5, 10, 11], // 11 remaining (5 extra)
      );
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, r2]);

      expect(db.postBoardingCompatible(r1, stops[0], r2, stops[0]), isFalse);
    });

    test('short remainder of 3 stops uses old rule only', () {
      final stops = List.generate(6, (i) => makeStop(i, '站$i'));
      final r1 = makeRoute(idx: 0, stopIndices: [0, 1, 2, 3]); // 3 remaining
      final r2Same = makeRoute(idx: 1, serviceType: '2', stopIndices: [0, 1, 2, 3]);
      final r3Extra = makeRoute(idx: 2, serviceType: '3', stopIndices: [0, 1, 4, 2, 3]);
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, r2Same, r3Extra]);

      expect(db.postBoardingCompatible(r1, stops[0], r2Same, stops[0]), isTrue);
      expect(db.postBoardingCompatible(r1, stops[0], r3Extra, stops[0]), isFalse);
    });

    test('fare mismatch does not merge', () {
      final stops = List.generate(10, (i) => makeStop(i, '站$i'));
      final r1 = makeRoute(
        idx: 0,
        stopIndices: [0, 1, 2, 3, 4, 5, 6, 7],
        fares: [6.5, 6.5, 6.5, 6.5, 6.5, 6.5, 5.0, 5.0],
      );
      final r2 = makeRoute(
        idx: 1,
        serviceType: '3',
        stopIndices: [0, 1, 2, 3, 4, 5, 8, 6, 7],
        fares: [8.0, 8.0, 8.0, 8.0, 8.0, 8.0, 8.0, 5.0, 5.0],
      );
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, r2]);

      expect(db.postBoardingCompatible(r1, stops[0], r2, stops[0]), isFalse);
    });

    test('hint text appears only when peers have extra stops and caps at 2 names', () {
      final stops = [
        makeStop(0, '上車站'),
        makeStop(1, '站1'),
        makeStop(2, '站2'),
        makeStop(3, '站3'),
        makeStop(4, '站4'),
        makeStop(5, '站5'),
        makeStop(6, '站6'),
        makeStop(7, '站7'),
        makeStop(8, '加停A'),
        makeStop(9, '加停B'),
        makeStop(10, '加停C'),
        makeStop(11, '終點'),
      ];
      final r1 = makeRoute(idx: 0, stopIndices: [0, 1, 2, 3, 4, 5, 6, 7, 11]);
      final rSame = makeRoute(
        idx: 1,
        serviceType: '2',
        stopIndices: [0, 1, 2, 3, 4, 5, 6, 7, 11],
      );
      final rExtra3 = makeRoute(
        idx: 2,
        serviceType: '3',
        stopIndices: [0, 1, 8, 2, 3, 9, 4, 5, 10, 6, 7, 11],
      );
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, rSame, rExtra3]);

      expect(db.extraStopsForPeers(r1, stops[0], [(rSame, stops[0])]), isEmpty);
      expect(AppStrings.extraStopsHint(const []), isEmpty);

      final extra3 = db.extraStopsForPeers(r1, stops[0], [(rExtra3, stops[0])]);
      expect(extra3, ['加停A', '加停B', '加停C']);
      expect(AppStrings.extraStopsHint(extra3), '部分班次加停：加停A、加停B等');
      expect(
        AppStrings.extraStopsHint(extra3, isEn: true),
        'Some trips also stop at: 加停A, 加停B, etc.',
      );
    });

    test('269D-like cluster with two adjacent same-name stops picks canonical earliest stop and merges', () {
      final stops = [
        makeStop(0, '天富'),
        makeStop(1, '天水圍站'),
        makeStop(2, '城門隧道轉車站'), // pos 1 (rem=4)
        makeStop(3, '城門隧道轉車站'), // pos 2 (rem=3)
        makeStop(4, '沙田市中心'),
        makeStop(5, '祿泉樓'),
        makeStop(6, '瀝源'),
      ];
      final r1 = makeRoute(
        idx: 678,
        routeNo: '269D',
        origZh: '天富',
        destZh: '瀝源',
        stopIndices: [0, 2, 3, 4, 5, 6],
      );
      final r2 = makeRoute(
        idx: 679,
        routeNo: '269D',
        serviceType: '2',
        origZh: '天水圍站',
        destZh: '瀝源',
        stopIndices: [1, 2, 3, 4, 5, 6],
      );
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, r2]);

      // Simulate cluster containing both stop 2 and stop 3, with r2 encountering stop 3 first
      final grouped = db.groupPostBoardingEntries<(DbRoute, DbStop)>(
        [
          (r1, stops[2]),
          (r1, stops[3]),
          (r2, stops[3]),
          (r2, stops[2]),
        ],
        (e) => e.$1,
        (e) => e.$2,
      );
      expect(grouped.length, 1);
      expect(grouped.first.primary.$1.idx, 678);
      expect(grouped.first.primary.$2.idx, 2);
      expect(grouped.first.peers.length, 1);
      expect(grouped.first.peers.first.$1.idx, 679);
      expect(grouped.first.peers.first.$2.idx, 2);
    });

    test('extraStopsForPeers shortens long Chinese names and dedupes', () {
      final stops = [
        makeStop(0, '沙田市中心'),
        makeStop(1, '站1'),
        makeStop(2, '站2'),
        makeStop(3, '站3'),
        makeStop(4, '新田圍'),
        makeStop(5, '車公廟'),
        makeStop(6, '大圍轉車站新翠邨新明樓'),
        makeStop(7, '車公廟'),
      ];
      final r1 = makeRoute(idx: 0, stopIndices: [0, 1, 2, 3, 4]);
      final r3 = makeRoute(
        idx: 1,
        serviceType: '3',
        stopIndices: [0, 1, 2, 5, 6, 7, 3, 4],
      );
      final db = TransitDatabase.forTest(stops: stops, routes: [r1, r3]);

      final extra = db.extraStopsForPeers(r1, stops[0], [(r3, stops[0])]);
      expect(extra, ['車公廟', '大圍轉車站']);
      expect(AppStrings.extraStopsHint(extra), '部分班次加停：車公廟、大圍轉車站');
    });

    test('mergeOverrides force-merges a listed route pair', () {
      final stops = List.generate(10, (i) => makeStop(i, '站$i'));
      final r1 = makeRoute(idx: 10, destZh: '站8', stopIndices: [0, 1, 2, 3, 4, 8]);
      final r2 = makeRoute(
        idx: 20,
        serviceType: '3',
        destZh: '站9', // different destination, would not merge normally
        stopIndices: [0, 1, 2, 3, 4, 9],
      );
      final db = TransitDatabase.forTest(
        stops: stops,
        routes: [r1, r2],
        mergeOverrides: [(10, 20)],
      );

      final grouped = db.groupPostBoardingEntries<(DbRoute, DbStop)>(
        [(r1, stops[0]), (r2, stops[0])],
        (e) => e.$1,
        (e) => e.$2,
      );
      expect(grouped.length, 1);
      expect(grouped.first.peers.length, 1);
      expect(grouped.first.peers.first.$1.idx, 20);
    });
  });
}
