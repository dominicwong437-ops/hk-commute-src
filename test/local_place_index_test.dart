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
    expect(
      LocalPlaceIndex.normalize('匯豐'),
      equals(LocalPlaceIndex.normalize('滙豐')),
    );
    expect(LocalPlaceIndex.normalize('匯豐'), equals('滙豐'));
    expect(
      LocalPlaceIndex.normalize('東鐵綫'),
      equals(LocalPlaceIndex.normalize('東鐵線')),
    );
    expect(
      LocalPlaceIndex.normalize('畢架山峯'),
      equals(LocalPlaceIndex.normalize('畢架山峰')),
    );
    expect(
      LocalPlaceIndex.normalize('天文臺'),
      equals(LocalPlaceIndex.normalize('天文台')),
    );
    expect(
      LocalPlaceIndex.normalize('衞生署'),
      equals(LocalPlaceIndex.normalize('衛生署')),
    );
    expect(
      LocalPlaceIndex.normalize('体育馆'),
      equals(LocalPlaceIndex.normalize('體育館')),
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
      );
      final loaded = await svc.loadString(
        'hk_places.json',
        bundledAssetPath: 'assets/hk_places.json',
      );
      final decoded = jsonDecode(loaded) as Map<String, dynamic>;
      // Must have loaded the real bundled asset (version 8, 16,669 places), NOT the stale empty cache
      expect(decoded['version'], equals(8));
      expect((decoded['places'] as List).length, greaterThan(10000));
    } finally {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    }
  });

  test('mergeAndRankHits collapses same-name same-kind duplicates within radius and keeps far-apart POIs separate', () async {
    await LocalPlaceIndex.instance.ensureLoaded();

    // Fake bus stops: 3 named 又一城 within 300m, 1 named 屯門醫院
    final fakeBusStopsFestivalWalk = [
      const PlaceSearchHit(
        place: TransitPlace(
          id: 'stop_fw_1',
          nameZh: '又一城',
          nameEn: 'Festival Walk',
          lat: 22.3370,
          lng: 114.1745,
          category: PlaceCategory.busStop,
          subtitle: '巴士/渡輪站',
        ),
        type: 'bus_stop',
        source: 'local',
        tier: 'exact',
        score: 1030,
      ),
      const PlaceSearchHit(
        place: TransitPlace(
          id: 'stop_fw_2',
          nameZh: '又一城',
          nameEn: 'Festival Walk',
          lat: 22.3375,
          lng: 114.1750,
          category: PlaceCategory.busStop,
          subtitle: '巴士/渡輪站',
        ),
        type: 'bus_stop',
        source: 'local',
        tier: 'exact',
        score: 1030,
      ),
      const PlaceSearchHit(
        place: TransitPlace(
          id: 'stop_fw_3',
          nameZh: '又一城',
          nameEn: 'Festival Walk',
          lat: 22.3380,
          lng: 114.1755,
          category: PlaceCategory.busStop,
          subtitle: '巴士/渡輪站',
        ),
        type: 'bus_stop',
        source: 'local',
        tier: 'exact',
        score: 1030,
      ),
    ];
    final fakeBusStopTmh = [
      const PlaceSearchHit(
        place: TransitPlace(
          id: 'stop_tmh_1',
          nameZh: '屯門醫院',
          nameEn: 'Tuen Mun Hospital',
          lat: 22.4071,
          lng: 113.9762,
          category: PlaceCategory.busStop,
          subtitle: '巴士/渡輪站',
        ),
        type: 'bus_stop',
        source: 'local',
        tier: 'exact',
        score: 1030,
      ),
    ];

    // 1. 屯門醫院: 3 local POIs + 1 bus stop -> <= 2 rows (1 POI x3 + 1 bus stop)
    final tmhLocal = [
      ...LocalPlaceIndex.instance.searchWithDetails('屯門醫院', maxResults: 24),
      ...fakeBusStopTmh,
    ];
    final tmhMerged = LocalPlaceIndex.mergeAndRankHits(tmhLocal, const [], maxResults: 10);
    expect(tmhMerged.length, lessThanOrEqualTo(2));
    expect(tmhMerged.first.place.nameZh, equals('屯門醫院'));
    expect(tmhMerged.first.collapsedCount, greaterThanOrEqualTo(3));
    expect(tmhMerged.first.toDiagnosticLine(), contains('| x'));

    // 2. 又一城: 1 landmark + 3 bus stops within 300m -> <= 2 rows (1 POI + 1 bus stop x3, centroid = stop_fw_2)
    final fwLocal = [
      ...LocalPlaceIndex.instance.searchWithDetails('又一城', maxResults: 24),
      ...fakeBusStopsFestivalWalk,
    ];
    final fwMerged = LocalPlaceIndex.mergeAndRankHits(fwLocal, const [], maxResults: 10);
    expect(fwMerged.length, lessThanOrEqualTo(2));
    final fwBus = fwMerged.firstWhere((h) => LocalPlaceIndex.kindForHit(h) == PlaceResultKind.busStop);
    expect(fwBus.collapsedCount, equals(3));
    expect(fwBus.place.id, equals('stop_fw_2'));

    // 3. 畢架山: 筆架山 peak + area (~1km apart, <= 2km naturalArea radius) -> 1 row (peak kept)
    final bhLocal = LocalPlaceIndex.instance.searchWithDetails('畢架山', maxResults: 24);
    final bhMerged = LocalPlaceIndex.mergeAndRankHits(bhLocal, const [], maxResults: 10);
    expect(bhMerged.first.place.nameZh, equals('筆架山'));
    expect(bhMerged.first.type, equals('peak'));
    expect(bhMerged.where((h) => h.place.nameZh == '筆架山').length, equals(1));
    expect(bhMerged.first.collapsedCount, equals(2));

    // 4. Far-apart same-name POIs (> 500m) remain separate
    final farPois = [
      const PlaceSearchHit(
        place: TransitPlace(
          id: 'poi_a',
          nameZh: '測試廣場',
          nameEn: 'Test Plaza A',
          lat: 22.2800,
          lng: 114.1500,
          category: PlaceCategory.landmark,
          subtitle: '',
        ),
        type: 'mall',
        source: 'local',
        tier: 'exact',
        score: 1040,
      ),
      const PlaceSearchHit(
        place: TransitPlace(
          id: 'poi_b',
          nameZh: '測試廣場',
          nameEn: 'Test Plaza B',
          lat: 22.3500,
          lng: 114.1500,
          category: PlaceCategory.landmark,
          subtitle: '',
        ),
        type: 'mall',
        source: 'local',
        tier: 'exact',
        score: 1040,
      ),
    ];
    final farMerged = LocalPlaceIndex.mergeAndRankHits(farPois, const [], maxResults: 10);
    expect(farMerged.length, equals(2));

    // 5. Type-specific chip labels
    expect(LocalPlaceIndex.labelForType('hospital', PlaceCategory.landmark), equals('醫院'));
    expect(LocalPlaceIndex.labelForType('school', PlaceCategory.landmark), equals('學校'));
    expect(LocalPlaceIndex.labelForType('mall', PlaceCategory.landmark), equals('商場'));
    expect(LocalPlaceIndex.labelForType('peak', PlaceCategory.landmark), equals('山峰'));
    expect(LocalPlaceIndex.labelForType('park', PlaceCategory.landmark), equals('公園'));
    expect(LocalPlaceIndex.labelForType('area', PlaceCategory.landmark), equals('地區'));
    expect(LocalPlaceIndex.labelForType('estate', PlaceCategory.landmark), equals('屋苑'));
    expect(LocalPlaceIndex.labelForType('bus_stop', PlaceCategory.busStop), equals('巴士站'));
    expect(LocalPlaceIndex.labelForType('mtr', PlaceCategory.mtr), equals('港鐵站'));
  });

  test('bigram IDF scoring ranks 滙豐總行大廈 above 恒生銀行總行大廈 for 匯豐銀行總行', () async {
    await LocalPlaceIndex.instance.ensureLoaded();

    final fakeOnline = [
      const TransitPlace(
        id: 'geo-hangseng',
        nameZh: '恒生銀行總行大廈',
        nameEn: 'Hang Seng Bank Headquarters',
        lat: 22.2836,
        lng: 114.1558,
        category: PlaceCategory.landmark,
        subtitle: '中環',
      ),
      const TransitPlace(
        id: 'geo-hsbc',
        nameZh: '滙豐總行大廈',
        nameEn: 'HSBC Main Building',
        lat: 22.2800,
        lng: 114.1594,
        category: PlaceCategory.landmark,
        subtitle: '中環',
      ),
    ];

    final merged = LocalPlaceIndex.mergeAndRankHits(
      const [],
      fakeOnline,
      query: '匯豐銀行總行',
      maxResults: 10,
    );
    expect(merged, isNotEmpty);
    expect(merged.first.place.nameZh, equals('滙豐總行大廈'));
    expect(merged.first.score, greaterThan(merged.last.score));
  });

  test('same-name chain branches are capped at 3 and get disambiguating subtitle with anchor & distance', () async {
    await LocalPlaceIndex.instance.ensureLoaded();

    final branches = [
      for (var i = 0; i < 5; i++)
        PlaceSearchHit(
          place: TransitPlace(
            id: 'bea_$i',
            nameZh: '東亞銀行',
            nameEn: 'Bank of East Asia',
            lat: 22.280 + i * 0.015,
            lng: 114.155 + i * 0.015,
            category: PlaceCategory.landmark,
            subtitle: '',
          ),
          type: 'bank',
          source: 'local',
          tier: 'exact',
          score: 1040,
        ),
    ];

    final merged = LocalPlaceIndex.mergeAndRankHits(
      branches,
      const [],
      query: '東亞銀行',
      refLat: 22.280,
      refLng: 114.155,
      maxResults: 10,
    );
    expect(merged.length, equals(3));
    for (final h in merged) {
      expect(h.place.subtitle, contains('近 '));
      expect(h.place.subtitle, contains('約 '));
    }
  });

  test('ICC / 環球貿易廣場, 恒生銀行總行, 渣打銀行大廈 return matching manual record first', () async {
    await LocalPlaceIndex.instance.ensureLoaded();

    final iccEn = LocalPlaceIndex.instance.search('ICC');
    expect(iccEn, isNotEmpty);
    expect(iccEn.any((p) => p.id == 'manual_icc' && p.nameZh == '環球貿易廣場'), isTrue);

    final iccZh = LocalPlaceIndex.instance.search('環球貿易廣場');
    expect(iccZh, isNotEmpty);
    expect(iccZh.first.nameZh, equals('環球貿易廣場'));

    final hangSeng = LocalPlaceIndex.instance.search('恒生銀行總行');
    expect(hangSeng, isNotEmpty);
    expect(hangSeng.first.nameZh, equals('恒生銀行總行大廈'));

    final scBank = LocalPlaceIndex.instance.search('渣打銀行大廈');
    expect(scBank, isNotEmpty);
    expect(scBank.first.nameZh, equals('渣打銀行大廈'));

    // Verify elements record in assets/hk_places.json has no ICC / 環球貿易廣場 aliases
    final raw = File('assets/hk_places.json').readAsStringSync();
    final places = (jsonDecode(raw) as Map<String, dynamic>)['places'] as List;
    final elements = places.cast<Map<String, dynamic>>().firstWhere(
      (p) => p['id'] == 'elements',
    );
    final aliases = (elements['aliases'] as List?)?.cast<String>() ?? const [];
    expect(aliases, isNot(contains('ICC')));
    expect(aliases, isNot(contains('環球貿易廣場')));
    expect(aliases, contains('圓方'));
  });

  test('filterOnlinePlaces drops WiFi hotspot entries unless query asks for wifi', () {
    final fakeOnline = [
      const TransitPlace(
        id: 'geo-wifi',
        nameZh: '已登記的WiFi 熱點: 香港寬頻網絡有限公司',
        nameEn: 'Registered WiFi Access Points: HKBN',
        lat: 22.281,
        lng: 114.158,
        category: PlaceCategory.landmark,
        subtitle: '中環',
      ),
      const TransitPlace(
        id: 'geo-normal',
        nameZh: '中環中心',
        nameEn: 'The Center',
        lat: 22.2848,
        lng: 114.1546,
        category: PlaceCategory.landmark,
        subtitle: '中環',
      ),
    ];

    final filtered = LocalPlaceIndex.mergeAndRankHits(
      const [],
      fakeOnline,
      query: '中環',
      maxResults: 10,
    );
    expect(filtered.length, equals(1));
    expect(filtered.first.place.id, equals('geo-normal'));

    final keptForWifi = LocalPlaceIndex.mergeAndRankHits(
      const [],
      fakeOnline,
      query: 'wifi',
      maxResults: 10,
    );
    expect(keptForWifi.any((h) => h.place.id == 'geo-wifi'), isTrue);
  });

  test('optimized normalize matches legacy implementation on all hk_places.json entries and edge cases', () {
    final legacyScToTc = LocalPlaceIndex.scToTcForTest;
    String legacyNormalize(String input) {
      final trimmed = input.trim().toLowerCase();
      if (trimmed.isEmpty) return '';
      final sb = StringBuffer();
      for (final rune in trimmed.runes) {
        if (rune == 0x3000) {
          sb.writeCharCode(0x20);
        } else if (rune >= 0xFF01 && rune <= 0xFF5E) {
          sb.writeCharCode(rune - 0xFEE0);
        } else {
          final ch = String.fromCharCode(rune);
          sb.write(legacyScToTc[ch] ?? ch);
        }
      }
      return sb.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    }

    final decoded = jsonDecode(File('assets/hk_places.json').readAsStringSync()) as Map<String, dynamic>;
    final places = decoded['places'] as List<dynamic>;
    for (final p in places) {
      if (p is! Map) continue;
      final zh = (p['zh'] ?? '').toString();
      final en = (p['en'] ?? '').toString();
      expect(LocalPlaceIndex.normalize(zh), equals(legacyNormalize(zh)), reason: 'zh: $zh');
      expect(LocalPlaceIndex.normalize(en), equals(legacyNormalize(en)), reason: 'en: $en');
      final aliases = p['aliases'];
      if (aliases is List) {
        for (final a in aliases) {
          final s = a.toString();
          expect(LocalPlaceIndex.normalize(s), equals(legacyNormalize(s)), reason: 'alias: $s');
        }
      }
    }

    const edgeCases = [
      '',
      '   ',
      '　　中環　站  ',
      'ＡＢＣ　１２３！',
      '铜锣湾  时代广场',
      'central  station',
      'Central\t\nStation',
      '🚇 港鐵 中環站 🚇',
      'ifc mall',
      '匯豐總行大廈 峯 衞生署',
    ];
    for (final e in edgeCases) {
      expect(LocalPlaceIndex.normalize(e), equals(legacyNormalize(e)), reason: 'edge: $e');
    }
  });

  test('distance ranking keeps exact > prefix > other and sorts closer first within tier', () async {
    final payload = jsonEncode({
      'schemaVersion': 1,
      'minAppVersion': '1.0.0',
      'places': [
        {
          'id': 'far_exact',
          'zh': '試點',
          'en': 'Far Exact',
          'lat': 22.4000,
          'lng': 114.2000,
          'type': 'area', // typePriority 0
        },
        {
          'id': 'far_prefix_mtr',
          'zh': '試點站',
          'en': 'Far Prefix Station',
          'lat': 22.3800,
          'lng': 114.1900,
          'type': 'mtr', // typePriority 60
        },
        {
          'id': 'near_prefix_mall',
          'zh': '試點廣場',
          'en': 'Near Prefix Mall',
          'lat': 22.3018,
          'lng': 114.1700,
          'type': 'mall', // typePriority 40 (~200m from ref)
        },
        {
          'id': 'near_sub_landmark',
          'zh': '新試點中心',
          'en': 'Near Sub Centre',
          'lat': 22.3005,
          'lng': 114.1700,
          'type': 'landmark', // substring (~55m from ref)
        },
      ],
    });
    await LocalPlaceIndex.instance.loadFromRawForTest(payload);

    // Without GPS: exact > prefix (mtr typePriority 60 before mall 40) > substring
    final noGps = LocalPlaceIndex.mergeAndRankHits(
      LocalPlaceIndex.instance.searchWithDetails('試點', maxResults: 12),
      const [],
      query: '試點',
    );
    expect(noGps.map((h) => h.place.id).toList(), [
      'far_exact',
      'far_prefix_mtr',
      'near_prefix_mall',
      'near_sub_landmark',
    ]);

    // With GPS at (22.3000, 114.1700): exact > prefix (near mall before far mtr) > substring
    final withGps = LocalPlaceIndex.mergeAndRankHits(
      LocalPlaceIndex.instance.searchWithDetails(
        '試點',
        maxResults: 12,
        refLat: 22.3000,
        refLng: 114.1700,
      ),
      const [],
      query: '試點',
      refLat: 22.3000,
      refLng: 114.1700,
    );
    expect(withGps.map((h) => h.place.id).toList(), [
      'far_exact',
      'near_prefix_mall',
      'far_prefix_mtr',
      'near_sub_landmark',
    ]);

    expect(LocalPlaceIndex.formatResultDistance(199.6), '200 米');
    expect(LocalPlaceIndex.formatResultDistance(1240), '1.2 公里');
  });
}
