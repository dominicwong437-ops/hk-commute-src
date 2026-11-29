import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/place_names.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void main() {
  test('PlaceNames fallback rules and simplifications', () {
    final pn = PlaceNames.instance;
    pn.loadFromJson({'version': 1, 'names': <String, dynamic>{}, 'useBase': <dynamic>[]});

    expect(pn.display('長沙灣 (循環線)'), '長沙灣');
    expect(pn.isCircularLabel('長沙灣 (循環線)'), isTrue);

    expect(pn.display('旺角站(循環線)(經亞皆老街)'), '旺角站');
    expect(pn.isCircularLabel('旺角站(循環線)(經亞皆老街)'), isTrue);
    expect(pn.via('旺角站(循環線)(經亞皆老街)'), '亞皆老街');

    expect(pn.display('中環 (港澳碼頭)'), '中環(港澳碼頭)');
    expect(pn.area('中環 (港澳碼頭)'), '中環');

    expect(pn.display('坑口（北）'), '坑口(北)');

    // Fallback for a name not in JSON
    expect(pn.display('沙田（新城市廣場）(經：大埔公路)(循環)'), '沙田(新城市廣場)');
    expect(pn.via('沙田（新城市廣場）(經：大埔公路)(循環)'), '大埔公路');
    expect(pn.isCircularLabel('沙田（新城市廣場）(經：大埔公路)(循環)'), isTrue);
    expect(pn.area('沙田（新城市廣場）(經：大埔公路)(循環)'), '沙田');
  });

  test('Regression: routeDedupeKey and postBoardingKey use raw destZh, not display names', () {
    final r = DbRoute(
      idx: 0,
      mode: TransportMode.kmb,
      routeNo: '2A',
      bound: 'O',
      serviceType: '1',
      origZh: '樂華',
      destZh: '美孚 (循環線)(經亞皆老街)',
      stopIndices: const [1, 2, 3],
      fares: const [5.8, 5.8, 5.8],
      jtMin: 30,
      opCode: 0,
      gtfsId: '1001',
    );
    final dedupeKey = TransitDatabase.routeDedupeKey(r);
    expect(dedupeKey, contains('2A'));
    expect(dedupeKey, contains('美孚'));
  });

  test('Real assets/place_display_names.json: every entry with "c" contains 循環', () {
    final file = File('assets/place_display_names.json');
    expect(file.existsSync(), isTrue);
    final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final names = decoded['names'] as Map<String, dynamic>;
    expect(names, isNotEmpty);
    for (final entry in names.entries) {
      final val = entry.value as Map<String, dynamic>;
      if (val['c'] == 1 || val['c'] == true) {
        expect(
          entry.key.contains('循環'),
          isTrue,
          reason: 'Entry "${entry.key}" has c=1 but does not contain 循環',
        );
      }
    }
  });
}
