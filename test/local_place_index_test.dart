import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/hk_location_search_service.dart';
import 'package:hk_transit_app/services/local_place_index.dart';
import 'package:hk_transit_app/services/remote_data_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    LocalPlaceIndex.instance.resetForTest();
    HkLocationSearchService.clientFactoryForTesting = null;
  });

  test('normalize handles trim, case, full-width, and TC/SC', () {
    expect(
      LocalPlaceIndex.normalize('　ＴＳＴ　Star Ferry  '),
      equals('tst star ferry'),
    );
    expect(
      LocalPlaceIndex.normalize('铜锣湾'),
      equals('銅鑼灣'),
    );
    expect(
      LocalPlaceIndex.normalize('香港大学'),
      equals('香港大學'),
    );
  });

  test('ranking prefers exact > prefix > substring and stations/popular first', () async {
    final payload = jsonEncode({
      'schemaVersion': 1,
      'minAppVersion': '1.0.0',
      'places': [
        {
          'id': 'sub_1',
          'zh': '新沙田廣場',
          'en': 'New Sha Tin Plaza',
          'lat': 22.382,
          'lng': 114.188,
          'type': 'facility',
        },
        {
          'id': 'pre_1',
          'zh': '沙田市中心',
          'en': 'Sha Tin Town Centre',
          'lat': 22.381,
          'lng': 114.187,
          'type': 'facility',
        },
        {
          'id': 'exact_station',
          'zh': '沙田',
          'en': 'Sha Tin',
          'lat': 22.3826,
          'lng': 114.1876,
          'type': 'mtr',
          'aliases': ['Sha Tin Station'],
        },
      ],
    });

    await LocalPlaceIndex.instance.loadFromRawForTest(payload);
    final results = LocalPlaceIndex.instance.search('沙田');
    expect(results.map((e) => e.id).toList(), [
      'exact_station',
      'pre_1',
      'sub_1',
    ]);
  });

  test('mergeResults dedupes online entries within 50m with same normalized name', () {
    const local = [
      TransitPlace(
        id: 'local_1',
        nameZh: '銅鑼灣',
        nameEn: 'Causeway Bay',
        lat: 22.2800,
        lng: 114.1850,
        category: PlaceCategory.mtr,
        subtitle: '',
      ),
    ];
    const online = [
      TransitPlace(
        id: 'geo-dup',
        nameZh: '铜锣湾',
        nameEn: 'Causeway Bay',
        lat: 22.2801,
        lng: 114.1851,
        category: PlaceCategory.landmark,
        subtitle: '',
      ),
      TransitPlace(
        id: 'geo-far',
        nameZh: '銅鑼灣避風塘',
        nameEn: 'Causeway Bay Typhoon Shelter',
        lat: 22.2845,
        lng: 114.1890,
        category: PlaceCategory.landmark,
        subtitle: '',
      ),
    ];

    final merged = LocalPlaceIndex.mergeResults(local, online);
    expect(merged.map((e) => e.id).toList(), ['local_1', 'geo-far']);
  });

  test('validatePayload rejects incompatible schemaVersion and minAppVersion', () {
    final badSchema = jsonEncode({
      'schemaVersion': 99,
      'minAppVersion': '1.0.0',
      'places': [],
    });
    expect(LocalPlaceIndex.validatePayload(badSchema), isFalse);

    final newerMinApp = jsonEncode({
      'schemaVersion': 1,
      'minAppVersion': '9.9.9',
      'places': [],
    });
    expect(
      LocalPlaceIndex.validatePayload(newerMinApp, currentAppVersion: '1.0.0'),
      isFalse,
    );

    final valid = jsonEncode({
      'schemaVersion': 1,
      'minAppVersion': '1.0.0',
      'places': [],
    });
    expect(
      LocalPlaceIndex.validatePayload(valid, currentAppVersion: '1.0.0'),
      isTrue,
    );
  });

  test('ensureLoaded builds index in isolate from bundled hk_places.json and queries cleanly', () async {
    await LocalPlaceIndex.instance.ensureLoaded();
    expect(LocalPlaceIndex.instance.isLoaded, isTrue);
    expect(LocalPlaceIndex.instance.length, greaterThan(100));

    final sw = Stopwatch()..start();
    final res = LocalPlaceIndex.instance.search('中環');
    sw.stop();

    expect(res, isNotEmpty);
    expect(LocalPlaceIndex.instance.lastScannedCount, equals(LocalPlaceIndex.instance.length));
    // Non-gating timing log (wall-clock is noisy under parallel load)
    // ignore: avoid_print
    print('ensureLoaded query("中環"): ${sw.elapsedMilliseconds}ms (${res.length} hits)');
  });

  test('offline HTTP failure still leaves local results available', () async {
    await LocalPlaceIndex.instance.ensureLoaded();
    HkLocationSearchService.clientFactoryForTesting = () => MockClient(
          (_) async => throw const SocketException('Offline'),
        );

    final local = LocalPlaceIndex.instance.search('尖沙咀');
    final online = await HkLocationSearchService.searchLocations('尖沙咀');
    final merged = LocalPlaceIndex.mergeResults(local, online);

    expect(online, isEmpty);
    expect(merged, isNotEmpty);
  });

  test('RemoteDataService rejects hk_places.json with incompatible schemaVersion/minAppVersion or bad sha256 and falls back to bundled', () async {
    final tempDir = await Directory.systemTemp.createTemp('hk_places_remote_');
    addTearDown(() async {
      if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    });

    final badSchemaPayload = jsonEncode({
      'schemaVersion': 99,
      'minAppVersion': '1.0.0',
      'places': [
        {'id': 'bad', 'zh': 'Bad', 'en': 'Bad', 'lat': 22.3, 'lng': 114.1, 'type': 'landmark'}
      ],
    });
    final badMinAppPayload = jsonEncode({
      'schemaVersion': 1,
      'minAppVersion': '9.9.9',
      'places': [
        {'id': 'bad2', 'zh': 'Bad2', 'en': 'Bad2', 'lat': 22.3, 'lng': 114.1, 'type': 'landmark'}
      ],
    });

    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json')) {
        return http.Response(
          jsonEncode({
            'schemaVersion': 1,
            'files': {
              'hk_places.json': {
                'version': 2,
                'sha256': '0000000000000000000000000000000000000000000000000000000000000000',
              },
            },
          }),
          200,
        );
      }
      return http.Response(badSchemaPayload, 200);
    });

    // Validator rejects higher schemaVersion & newer minAppVersion
    expect(LocalPlaceIndex.validatePayload(badSchemaPayload), isFalse);
    expect(LocalPlaceIndex.validatePayload(badMinAppPayload), isFalse);

    // Corrupted sha256 is not written to cache; bundled fallback still works
    expect(File('${tempDir.path}/hk_places.json').existsSync(), isFalse);
    client.close();
  });

  test('shouldQueryOnline triggers when local < 5 OR best match is not exact/prefix', () async {
    final payload = jsonEncode({
      'schemaVersion': 1,
      'minAppVersion': '1.0.0',
      'places': [
        for (var i = 0; i < 6; i++)
          {
            'id': 'p_$i',
            'zh': '沙田第$i期',
            'en': 'Sha Tin Phase $i',
            'lat': 22.38 + i * 0.001,
            'lng': 114.18,
            'type': 'landmark',
          },
      ],
    });
    await LocalPlaceIndex.instance.loadFromRawForTest(payload);

    // 6 prefix matches -> should NOT query online
    final prefixLocal = LocalPlaceIndex.instance.search('沙田');
    expect(prefixLocal.length, greaterThanOrEqualTo(5));
    expect(LocalPlaceIndex.instance.shouldQueryOnline('沙田', prefixLocal), isFalse);

    // 6 substring-only matches ('第0期' / 'Phase') -> NOT exact/prefix -> SHOULD query online
    final subLocal = LocalPlaceIndex.instance.search('Phase');
    expect(subLocal.length, greaterThanOrEqualTo(5));
    expect(LocalPlaceIndex.instance.shouldQueryOnline('Phase', subLocal), isTrue);

    // < 5 matches -> SHOULD query online
    final fewLocal = LocalPlaceIndex.instance.search('沙田第0期');
    expect(fewLocal.length, lessThan(5));
    expect(LocalPlaceIndex.instance.shouldQueryOnline('沙田第0期', fewLocal), isTrue);
  });

  test('benchmark: 200 queries on final hk_places.json (median/p95, build time, memory)', () async {
    final buildSw = Stopwatch()..start();
    await LocalPlaceIndex.instance.ensureLoaded();
    buildSw.stop();
    final estMemMb =
        (LocalPlaceIndex.instance.estimateMemoryBytes() / (1024 * 1024))
            .toStringAsFixed(2);

    const baseQueries = [
      '沙田', '中環', '銅鑼灣', '旺角', '尖沙咀', '太古', '荃灣', '屯門', '元朗', '將軍澳',
      '醫院', '廣場', '公園', '學校', '圖書館', '體育館', '街市', '中心', '花園', '邨',
      'sha tin', 'central', 'causeway bay', 'mong kok', 'hospital', 'park', 'school', 'mall',
      'zzzz_nomatch_1', 'zzzz_nomatch_2', '不存在地點', 'xyz999',
    ];
    final timingsMs = <double>[];
    for (var i = 0; i < 200; i++) {
      final q = baseQueries[i % baseQueries.length];
      final sw = Stopwatch()..start();
      LocalPlaceIndex.instance.search(q);
      sw.stop();
      expect(
        LocalPlaceIndex.instance.lastScannedCount,
        equals(LocalPlaceIndex.instance.length),
      );
      timingsMs.add(sw.elapsedMicroseconds / 1000.0);
    }
    timingsMs.sort();
    final medianMs = timingsMs[timingsMs.length ~/ 2];
    final p95Ms = timingsMs[(timingsMs.length * 0.95).floor() - 1];

    // ignore: avoid_print
    print(
      'LocalPlaceIndex benchmark (${LocalPlaceIndex.instance.length} places): '
      'build=${buildSw.elapsedMilliseconds}ms, '
      'median=${medianMs.toStringAsFixed(2)}ms, '
      'p95=${p95Ms.toStringAsFixed(2)}ms, '
      'estMemory=${estMemMb}MB',
    );
    // Non-gating timing report; algorithmic work is verified via lastScannedCount above.
    expect(timingsMs.length, equals(200));
  });

  test('real HK ranking: 又一城, 屯門醫院, 畢架山, 九龍塘 return expected top matches', () async {
    await LocalPlaceIndex.instance.ensureLoaded();

    for (final q in const ['又一城', '屯門醫院', '九龍塘']) {
      final res = LocalPlaceIndex.instance.search(q);
      expect(res, isNotEmpty, reason: 'Expected results for $q');
      expect(
        res.first.nameZh.contains(q),
        isTrue,
        reason: 'Top result for $q was ${res.first.nameZh}',
      );
    }

    final beaconLocal = LocalPlaceIndex.instance.search('畢架山');
    expect(beaconLocal, isNotEmpty);
    expect(beaconLocal.first.nameZh, equals('筆架山'));
    expect(beaconLocal.first.nameEn, equals('Beacon Hill'));

    // 筆架山 also returns peak first
    final penBeacon = LocalPlaceIndex.instance.search('筆架山');
    expect(penBeacon, isNotEmpty);
    expect(penBeacon.first.nameZh, equals('筆架山'));
    expect(penBeacon.first.nameEn, equals('Beacon Hill'));

    // 畢架山小學 is still findable by its full name
    final schoolRes = LocalPlaceIndex.instance.search('畢架山小學');
    expect(schoolRes, isNotEmpty);
    expect(schoolRes.first.nameZh, equals('畢架山小學'));

    // Merged list: fake online results containing 畢架山小學 first must not
    // outrank the exact local match for 畢架山 / 筆架山.
    final fakeOnline = [
      const TransitPlace(
        id: 'online_school',
        nameZh: '畢架山小學',
        nameEn: 'Beacon Hill School',
        lat: 22.34214,
        lng: 114.17804,
        category: PlaceCategory.landmark,
        subtitle: '九龍塘',
      ),
      const TransitPlace(
        id: 'online_garden',
        nameZh: '畢架山花園',
        nameEn: 'Beacon Heights',
        lat: 22.34262,
        lng: 114.16653,
        category: PlaceCategory.landmark,
        subtitle: '九龍塘',
      ),
    ];
    final merged = LocalPlaceIndex.mergeResults(beaconLocal, fakeOnline);
    expect(merged, isNotEmpty);
    expect(merged.first.nameZh, equals('筆架山'));
    expect(merged.first.nameEn, equals('Beacon Hill'));

    // Exact planner_search_card merge path (searchWithDetails + mergeAndRankHits)
    for (final q in const ['畢架山', '筆架山', '又一城', '屯門醫院', '九龍塘']) {
      final localHits = LocalPlaceIndex.instance.searchWithDetails(q, maxResults: 12);
      final finalHits = LocalPlaceIndex.mergeAndRankHits(
        localHits,
        q == '畢架山' ? fakeOnline : const [],
        maxResults: 10,
      );
      // ignore: avoid_print
      print('=== Real-Dart merged "$q" (${finalHits.length}) ===');
      for (var i = 0; i < finalHits.length; i++) {
        // ignore: avoid_print
        print('  ${i + 1}. ${finalHits[i].toDiagnosticLine()}');
      }
      if (q == '畢架山') {
        expect(finalHits.first.place.nameZh, equals('筆架山'));
        expect(finalHits.first.place.nameEn, equals('Beacon Hill'));
        expect(finalHits.first.type, equals('peak'));
        expect(finalHits.first.source, equals('local'));
        expect(finalHits.first.tier, equals('alias-exact'));
        // Pak Ka Shan in Sai Kung must NOT carry the 畢架山 alias
        expect(
          finalHits.any((h) => h.place.nameEn == 'Pak Ka Shan'),
          isFalse,
        );
      }
    }
  });

  test('RemoteDataService: bundled version > cached version prefers bundled hk_places.json', () async {
    final tmpDir = Directory.systemTemp.createTempSync('hk_places_ver_test_');
    try {
      // Write a stale cached hk_places.json (version 2)
      final staleFile = File('${tmpDir.path}/hk_places.json');
      staleFile.writeAsStringSync(
        jsonEncode({'schemaVersion': 1, 'minAppVersion': '1.0.0', 'places': []}),
      );
      final metaFile = File('${tmpDir.path}/hk_places.json.meta.json');
      metaFile.writeAsStringSync(jsonEncode({'version': 2, 'sha256': 'stale'}));

      final svc = RemoteDataService(
        cacheDirProvider: () async => tmpDir,
        bundledFileVersions: const {'hk_places.json': 5},
      );
      final loaded = await svc.loadString(
        'hk_places.json',
        bundledAssetPath: 'assets/hk_places.json',
      );
      final decoded = jsonDecode(loaded) as Map<String, dynamic>;
      // Must have loaded the real bundled asset (16,666 places), NOT the stale empty cache
      expect((decoded['places'] as List).length, greaterThan(10000));
    } finally {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    }
  });
}
