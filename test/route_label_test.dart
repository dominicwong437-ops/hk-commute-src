import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/route_label.dart';

void main() {
  test('shortStopName applies mode-specific suffix rules without mutating full names', () {
    const cases = <(String input, TransportMode mode, bool compact, String expShort, String expFull)>[
      ('長洲渡輪碼頭', TransportMode.ferry, true, '長洲', '長洲渡輪碼頭'),
      ('北角(東)渡輪碼頭', TransportMode.ferry, true, '北角(東)', '北角(東)渡輪碼頭'),
      ('蒲台島蒲台公眾碼頭', TransportMode.ferry, true, '蒲台島蒲台', '蒲台島蒲台公眾碼頭'),
      ('香港仔|香港仔海濱公園旁浮躉', TransportMode.ferry, true, '香港仔海濱公園旁', '香港仔海濱公園旁浮躉'),
      ('科學園路馬料水渡輪碼頭|馬料水', TransportMode.ferry, true, '科學園路馬料水', '科學園路馬料水渡輪碼頭'),
      ('天水圍(天慈)碼頭(離島)', TransportMode.ferry, true, '天水圍(天慈)', '天水圍(天慈)碼頭(離島)'),
      ('天星碼頭', TransportMode.starFerry, true, '天星', '天星碼頭'),
      ('竹園邨巴士總站', TransportMode.kmb, true, '竹園邨', '竹園邨巴士總站'),
      ('數碼港公共運輸交匯處', TransportMode.gmb, true, '數碼港', '數碼港公共運輸交匯處'),
      ('竹園邨巴士總站', TransportMode.kmb, false, '竹園邨巴士總站', '竹園邨巴士總站'),
      ('中環站', TransportMode.mtr, true, '中環站', '中環站'),
      ('屯門碼頭', TransportMode.lrt, true, '屯門碼頭', '屯門碼頭'),
      ('筲箕灣', TransportMode.tram, true, '筲箕灣', '筲箕灣'),
    ];

    for (final c in cases) {
      final res = RouteLabel.shortStopName(c.$1, c.$2, compactList: c.$3);
      expect(res.short, c.$4, reason: 'short for ${c.$1} (${c.$2})');
      expect(res.full, c.$5, reason: 'full for ${c.$1} (${c.$2})');
    }
  });

  test('shortStopNamesForRoute falls back to full names on empty or intra-route collision', () {
    // Two distinct stops in one ferry route shorten to the same stem -> both fall back to full
    final collided = RouteLabel.shortStopNamesForRoute(
      const ['長洲渡輪碼頭', '長洲公眾碼頭', '中環五號碼頭'],
      TransportMode.ferry,
    );
    expect(collided[0].short, '長洲渡輪碼頭');
    expect(collided[1].short, '長洲公眾碼頭');
    expect(collided[2].short, '中環五號');

    // Empty-after-strip fallback (e.g. literally named "渡輪碼頭")
    final emptyFallback = RouteLabel.shortStopName('渡輪碼頭', TransportMode.ferry);
    expect(emptyFallback.short, '渡輪碼頭');
    expect(emptyFallback.full, '渡輪碼頭');
  });
}
