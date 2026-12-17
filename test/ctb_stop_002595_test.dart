import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('CTB stop 002595 has updated zh/en name in bundled DB', () {
    final bytes = File('assets/hk_transit_db.bin').readAsBytesSync();
    final db = jsonDecode(utf8.decode(gzip.decode(bytes))) as Map<String, dynamic>;
    final stops = db['stops'] as List<dynamic>;

    final matches = stops.where((raw) {
      final s = raw as List<dynamic>;
      return s[0].toString() == '002595';
    }).toList();

    expect(matches.length, 1);
    expect(matches.first, [
      '002595',
      '麗翠苑, 東京街',
      'Lai Tsui Court, Tonkin Street',
      22.33307,
      114.15595,
      2,
    ]);
  });
}
