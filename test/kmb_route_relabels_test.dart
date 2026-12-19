import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('D3-3b: 6 relabeled KMB-family keys are unique and expected', () async {
    final db = TransitDatabase.instance;
    await db.ensureLoaded();

    final kmbFam = db.routes
        .where((r) => r.opCode == 0 || r.opCode == 3 || r.opCode == 5)
        .toList();

    final expected = <(String, String, String, String)>[
      ('73B', 'O', '3', '1000238'),
      ('83X', 'I', '2', '1348'),
      ('101', 'O', '3', '8341'),
      ('101', 'O', '2', '8340'),
      ('118P', 'O', '4', '1506'),
      ('307', 'O', '3', '8656'),
    ];

    for (final (routeNo, bound, st, gtfsId) in expected) {
      final hits = kmbFam
          .where((r) =>
              r.routeNo == routeNo && r.bound == bound && r.serviceType == st)
          .toList();
      expect(hits.length, 1, reason: 'expected 1 row for $routeNo $bound $st');
      expect(hits.first.gtfsId, gtfsId);
    }

    // Old duplicated keys now each appear exactly once.
    for (final (routeNo, bound, st, keptGtfs) in <(String, String, String, String)>[
      ('73B', 'O', '2', '1000237'),
      ('83X', 'I', '1', '8492'),
      ('101', 'I', '1', '1482'),
      ('101', 'I', '2', '8663'),
      ('118P', 'O', '1', '1505'),
      ('307', 'O', '1', '1757'),
    ]) {
      final hits = kmbFam
          .where((r) =>
              r.routeNo == routeNo && r.bound == bound && r.serviceType == st)
          .toList();
      expect(hits.length, 1, reason: 'old key $routeNo $bound $st should be unique');
      expect(hits.first.gtfsId, keptGtfs);
    }

    // Only remaining duplicate KMB-family triples are the 3 known ones.
    final counts = <String, int>{};
    for (final r in kmbFam) {
      final key = '${r.routeNo}|${r.bound}|${r.serviceType}';
      counts[key] = (counts[key] ?? 0) + 1;
    }
    final dupKeys = counts.entries
        .where((e) => e.value > 1)
        .map((e) => e.key)
        .toSet();
    expect(dupKeys, {'110|O|1', '110|O|2', 'N691|O|1'});
  });
}
