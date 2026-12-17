import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

List<double> _expandFares(String spec) {
  final out = <double>[];
  for (final part in spec.split(' ')) {
    final pieces = part.split('x');
    final val = double.parse(pieces[0]);
    final count = int.parse(pieces[1]);
    for (var i = 0; i < count; i++) {
      out.add(val);
    }
  }
  return out;
}

Map<String, dynamic> _loadDb(String path) {
  final bytes = File(path).readAsBytesSync();
  final jsonStr = utf8.decode(gzip.decode(bytes));
  return jsonDecode(jsonStr) as Map<String, dynamic>;
}

List<dynamic> _findUniqueGmbRoute(
  List<dynamic> routes,
  String gtfsId,
  String bound,
  String st,
  int stopCount,
) {
  final matches = <List<dynamic>>[];
  for (final raw in routes) {
    final r = raw as List<dynamic>;
    if (r.length > 9 &&
        r[0] == 4 &&
        r[9] == gtfsId &&
        r[2] == bound &&
        r[3].toString() == st &&
        (r[7] as List<dynamic>).length == stopCount) {
      matches.add(r);
    }
  }
  expect(matches.length, 1, reason: 'Expected 1 row for $gtfsId $bound/$st ($stopCount stops)');
  return matches.first;
}

void main() {
  late Map<String, dynamic> db;
  late List<dynamic> routes;

  setUpAll(() {
    db = _loadDb('assets/hk_transit_db.bin');
    routes = db['routes'] as List<dynamic>;
  });

  const targets = <(String, String, String, String, int, String)>[
    ('22', '2003045', 'I', '1', 21, '9.9x1 7.1x12 5.7x5 2.9x3'),
    ('22', '2003045', 'O', '1', 31, '9.9x7 7.1x24'),
    ('22', '2000997', 'O', '2', 28, '9.9x4 7.1x24'),
    ('22', '2000997', 'I', '3', 19, '9.9x1 7.1x13 5.7x3 2.9x2'),
    ('22S', '2001004', 'O', '2', 21, '9.9x1 7.1x12 5.7x5 2.9x3'),
    ('22S', '2000999', 'O', '2', 28, '9.9x4 7.1x24'),
    ('22S', '2000999', 'I', '3', 18, '9.9x1 7.1x12 5.7x3 2.9x2'),
    ('22S', '2003050', 'O', '3', 31, '9.9x7 7.1x24'),
    ('22X', '2003048', 'O', '2', 10, '9.9x4 7.1x6'),
    ('22X', '2003048', 'I', '3', 14, '9.9x2 7.1x5 5.7x4 2.9x3'),
    ('23', '2003042', 'O', '1', 27, '7.8x10 5.7x3 7.8x6 5.7x8'),
    ('23M', '2003043', 'O', '2', 9, '7.8x2 5.7x7'),
    ('23M', '2003043', 'I', '3', 12, '7.8x6 5.7x6'),
    ('301', '2001689', 'O', '1', 6, '5.0x1'),
    ('302', '2001890', 'O', '1', 28, '10.7x2 8.5x1 7.9x2 6.4x9 10.7x4 7.9x1 7.5x7 5.0x2'),
    ('302', '2001891', 'O', '2', 22, '10.7x2 8.5x1 7.9x1 6.4x7 7.9x5 7.5x6'),
    ('65X', '2011160', 'O', '2', 9, '5.8x4 4.8x5'),
    ('808P', '2004761', 'O', '2', 13, '6.6x6 4.3x7'),
  ];

  const locks = <(String, String, String, String, int, String, String)>[
    ('101M', '2003240', 'I', '1', 9, '10.9x4 6.6x5', '10.4x4 6.6x5'),
    ('55K', '2001015', 'O', '2', 9, '11.5x1', '5.2x1'),
    ('803K', '2010274', 'I', '3', 5, '4.2x1', '3.9x1'),
    ('807K', '2001229', 'O', '2', 8, '9.3x1', '6.2x1'),
    ('N4C', '2004089', 'I', '3', 6, '12.5x1 6.6x3 4.7x2', '11.7x1 6.6x3 4.7x2'),
  ];

  group('D2-6a target rows (18 routes)', () {
    for (final (route, gtfsId, bound, st, stopCount, expectedSpec) in targets) {
      test('$route $gtfsId $bound/$st ($stopCount stops)', () {
        final r = _findUniqueGmbRoute(routes, gtfsId, bound, st, stopCount);
        final actual = (r[8] as List<dynamic>).map((e) => (e as num).toDouble()).toList();
        expect(actual, _expandFares(expectedSpec));
      });
    }
  });

  group('D2-6a lock rows (5 routes)', () {
    for (final (route, gtfsId, bound, st, stopCount, dbSpec, _) in locks) {
      test('$route $gtfsId $bound/$st ($stopCount stops)', () {
        final r = _findUniqueGmbRoute(routes, gtfsId, bound, st, stopCount);
        final actual = (r[8] as List<dynamic>).map((e) => (e as num).toDouble()).toList();
        expect(actual, _expandFares(dbSpec));
      });
    }
  });

  test('D2-6a lock override restores DB fares from hkbus-derived fares (temp files)', () {
    final tmpDir = Directory.systemTemp.createTempSync('d26_lock_test_');
    try {
      final mutated = _loadDb('assets/hk_transit_db.bin');
      final mutatedRoutes = mutated['routes'] as List<dynamic>;
      for (final (_, gtfsId, bound, st, stopCount, _, hkbusSpec) in locks) {
        final r = _findUniqueGmbRoute(mutatedRoutes, gtfsId, bound, st, stopCount);
        r[8] = _expandFares(hkbusSpec);
      }
      final inFile = File('${tmpDir.path}/in.bin');
      final outFile = File('${tmpDir.path}/out.bin');
      inFile.writeAsBytesSync(gzip.encode(utf8.encode(jsonEncode(mutated))));

      final res = Process.runSync('python3', [
        'tools/db_overrides_c7.py',
        inFile.path,
        outFile.path,
      ]);
      expect(res.exitCode, 0, reason: 'stderr: ${res.stderr}');

      final restored = _loadDb(outFile.path);
      final restoredRoutes = restored['routes'] as List<dynamic>;
      for (final (route, gtfsId, bound, st, stopCount, dbSpec, _) in locks) {
        final r = _findUniqueGmbRoute(restoredRoutes, gtfsId, bound, st, stopCount);
        final actual = (r[8] as List<dynamic>).map((e) => (e as num).toDouble()).toList();
        expect(actual, _expandFares(dbSpec), reason: 'Lock $route $gtfsId failed to restore');
      }
    } finally {
      tmpDir.deleteSync(recursive: true);
    }
  });
}
