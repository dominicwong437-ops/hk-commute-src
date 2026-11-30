import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/error_diagnostics_service.dart';
import 'package:hk_transit_app/services/local_place_index.dart';
import 'package:hk_transit_app/services/remote_data_service.dart';

TransitPlace _onlinePlace(String id, String zh, {String en = ''}) =>
    TransitPlace(
      id: id,
      nameZh: zh,
      nameEn: en,
      lat: 22.281,
      lng: 114.158,
      category: PlaceCategory.landmark,
      subtitle: '香港',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    final raw = File('assets/search_denylist.json').readAsStringSync();
    LocalPlaceIndex.loadDenylistFromRaw(raw);
    ErrorDiagnosticsService.instance.lastFilteredOnlineResults.clear();
  });

  test('drops non-place infrastructure entries and keeps legitimate places', () {
    final online = [
      _onlinePlace('g1', 'Wi-Fi.HK 熱點位置: 1樓票務大堂', en: 'Wi-Fi.HK Hotspot'),
      _onlinePlace('g2', '已登記的WiFi 熱點: 香港寬頻網絡有限公司'),
      _onlinePlace('g3', '中環海濱長廊公廁', en: 'Public Toilet'),
      _onlinePlace('g4', '燈柱 AB1234', en: 'Lamp Post AB1234'),
      _onlinePlace('g5', '消防喉: 德輔道中'),
      _onlinePlace('g6', '電話亭: 皇后大道中'),
      _onlinePlace('g7', '流動電話發射站'),
      _onlinePlace('ok1', '環球貿易廣場', en: 'International Commerce Centre'),
      _onlinePlace('ok2', '九龍塘站', en: 'Kowloon Tong Station'),
      _onlinePlace('ok3', '屯門醫院', en: 'Tuen Mun Hospital'),
      _onlinePlace('ok4', '又一城', en: 'Festival Walk'),
      _onlinePlace('ok5', '渣打銀行大廈', en: 'Standard Chartered Bank Building'),
    ];

    final kept = LocalPlaceIndex.filterOnlinePlaces(online, '中環');
    expect(
      kept.map((e) => e.id).toList(),
      equals(['ok1', 'ok2', 'ok3', 'ok4', 'ok5']),
    );
    expect(
      ErrorDiagnosticsService.instance.lastFilteredOnlineResults.length,
      equals(7),
    );
  });

  test('bypasses filter when query itself contains the matched pattern', () {
    final online = [
      _onlinePlace('g3', '中環海濱長廊公廁', en: 'Public Toilet'),
      _onlinePlace('g1', 'Wi-Fi.HK 熱點位置: 1樓票務大堂', en: 'Wi-Fi.HK Hotspot'),
    ];

    final keptToilet = LocalPlaceIndex.filterOnlinePlaces(online, '公廁');
    expect(keptToilet.any((e) => e.id == 'g3'), isTrue);

    final keptWifi = LocalPlaceIndex.filterOnlinePlaces(online, 'wifi');
    expect(keptWifi.any((e) => e.id == 'g1'), isTrue);
  });

  test('invalid remote search_denylist.json falls back to bundled asset', () async {
    final tmpDir = Directory.systemTemp.createTempSync('denylist_test_');
    try {
      // Write invalid remote cache (patterns empty)
      File('${tmpDir.path}/search_denylist.json').writeAsStringSync(
        jsonEncode({'version': 2, 'patterns': []}),
      );

      final svc = RemoteDataService(cacheDirProvider: () async => tmpDir);
      svc.registerValidator(
        'search_denylist.json',
        LocalPlaceIndex.validateDenylistPayload,
      );
      final raw = await svc.loadString(
        'search_denylist.json',
        bundledAssetPath: 'assets/search_denylist.json',
      );
      expect(LocalPlaceIndex.validateDenylistPayload(raw), isTrue);
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      expect((decoded['patterns'] as List).length, greaterThan(50));
    } finally {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    }
  });

  test('filtered-online diagnostics are scoped to latest query', () {
    final diag = ErrorDiagnosticsService.instance;
    final wifi = TransitPlace(
      id: 'wifi-1',
      nameZh: 'Wi-Fi.HK 熱點位置: apm',
      nameEn: 'Wi-Fi.HK Hotspot: apm',
      lat: 22.3122,
      lng: 114.2251,
      category: PlaceCategory.landmark,
      subtitle: '觀塘',
    );

    final first = LocalPlaceIndex.filterOnlinePlaces([wifi], 'wi');
    expect(first, isEmpty);
    expect(diag.lastFilteredOnlineQuery, equals('wi'));
    expect(diag.lastFilteredOnlineResults, isNotEmpty);

    final second = LocalPlaceIndex.filterOnlinePlaces([wifi], 'wi-fi.hk');
    expect(second, hasLength(1));
    expect(diag.lastFilteredOnlineQuery, equals('wi-fi.hk'));
    expect(diag.lastFilteredOnlineResults, isEmpty);
  });
}
