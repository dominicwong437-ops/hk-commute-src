import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/stop_cluster_splitter.dart';
import 'package:hk_transit_app/services/stop_merger.dart';
import 'package:hk_transit_app/services/transit_database.dart';

String _normName(String s) =>
    s.replaceAll(RegExp(r'[（(][^）)]*[）)]'), '').replaceAll(RegExp(r'\s+'), '').trim();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await TransitDatabase.instance.ensureLoaded();
  });

  test('Real DB: StopClusterSplitter Rule R8 matches A0 reference numbers', () {
    final db = TransitDatabase.instance;
    final allStops = db.stops.map((s) => (s, 0.0)).toList();
    final merged = StopMerger.buildClusters(allStops, maxClusters: null);
    final splitter = StopClusterSplitter();
    final afterR8 = splitter.split(merged, db: db);

    // v15 GMB 503/503K stops (20023890, 20023891) added +1 StopMerger cluster.
    expect(merged.length, 10213, reason: 'Today StopMerger cluster count');
    expect(afterR8.length, 10960, reason: 'R8 total marker count');
    expect(afterR8.length - merged.length, 747, reason: 'R8 split count');

    final todayMap = <int, int>{};
    for (int ci = 0; ci < merged.length; ci++) {
      for (final s in merged[ci].stops) {
        todayMap[s.idx] = ci;
      }
    }
    final r8Map = <int, int>{};
    for (int ci = 0; ci < afterR8.length; ci++) {
      for (final s in afterR8[ci].stops) {
        r8Map[s.idx] = ci;
      }
    }

    const expectedNamed = <String, (int today, int r8)>{
      '沙田市中心總站': (1, 1),
      '城門隧道轉車站': (1, 1),
      '觀塘轉車站': (5, 5),
      '大圍轉車站': (5, 5),
      '荃灣站': (8, 9),
      '旺角站': (4, 5),
      '太子站,旺角花墟': (2, 3),
      '屯門公路轉車站': (4, 4),
      '紅磡站總站': (1, 1),
      '青衣轉車站 - 長安總站': (1, 1),
      '上水轉車站 - 上水總站': (1, 1),
      '大埔中心總站': (1, 1),
      '機場地面運輸中心': (4, 4),
      '東涌發展碼頭': (2, 2),
      '觀塘碼頭': (4, 4),
      '尖沙咀碼頭,海港城': (2, 2),
      '香港仔隧道巴士轉乘站': (1, 1),
    };

    for (final entry in expectedNamed.entries) {
      final nn = _normName(entry.key);
      final hits = db.stops.where((s) => _normName(s.nameZh).contains(nn)).toList();
      final todayCount = hits.map((s) => todayMap[s.idx]).toSet().length;
      final r8Count = hits.map((s) => r8Map[s.idx]).toSet().length;
      expect(
        (todayCount, r8Count),
        entry.value,
        reason: 'Named station ${entry.key} (stops=${hits.length})',
      );
    }
  });
}
