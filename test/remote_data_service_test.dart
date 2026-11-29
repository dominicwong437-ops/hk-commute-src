import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/ferry_fare_service.dart';
import 'package:hk_transit_app/services/remote_data_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('remote_data_test_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  String makeManifest({
    int schemaVersion = 1,
    int dataVersion = 1,
    required Map<String, Map<String, dynamic>> files,
  }) {
    return jsonEncode({
      'schemaVersion': schemaVersion,
      'dataVersion': dataVersion,
      'generatedAt': '2026-11-28T00:00:00Z',
      'files': files,
    });
  }

  test('1) newer version + good hash -> cache updated, loaded value changes', () async {
    const updatedJson = '{"rules":{"lrtMtrFreeCap":{"value":99.0}}}';
    final sha = RemoteDataService.sha256Hex(utf8.encode(updatedJson));

    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json')) {
        return http.Response(
          makeManifest(files: {
            'bbi_rules_config.json': {
              'url': 'bbi_rules_config.json',
              'sha256': sha,
              'version': 2,
              'minAppSchema': 1,
            },
          }),
          200,
        );
      }
      if (req.url.path.endsWith('bbi_rules_config.json')) {
        return http.Response(updatedJson, 200);
      }
      return http.Response('Not found', 404);
    });

    final service = RemoteDataService(
      allowUnsignedForDebug: true,
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      baseUrlOverride: 'https://example.com/data/',
    );
    service.registerValidator('bbi_rules_config.json', (raw) {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return m.containsKey('rules');
    });

    final before = await service.loadString(
      'bbi_rules_config.json',
      bundledAssetPath: 'assets/bbi_rules_config.json',
    );
    expect(before, isNot(equals(updatedJson)));

    final ok = await service.checkForUpdates();
    expect(ok, isTrue);

    final after = await service.loadString(
      'bbi_rules_config.json',
      bundledAssetPath: 'assets/bbi_rules_config.json',
    );
    expect(after, equals(updatedJson));
  });

  test('2) bad hash -> cache unchanged, bundled/cached data still used', () async {
    const existingCache = '{"rules":{"lrtMtrFreeCap":{"value":5.0}}}';
    await File('${tempDir.path}/bbi_rules_config.json').writeAsString(existingCache);
    await File('${tempDir.path}/bbi_rules_config.json.meta.json')
        .writeAsString('{"version":1,"sha256":"abc"}');

    const newPayload = '{"rules":{"lrtMtrFreeCap":{"value":88.0}}}';
    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json')) {
        return http.Response(
          makeManifest(files: {
            'bbi_rules_config.json': {
              'url': 'bbi_rules_config.json',
              'sha256': '0000000000000000000000000000000000000000000000000000000000000000',
              'version': 2,
              'minAppSchema': 1,
            },
          }),
          200,
        );
      }
      return http.Response(newPayload, 200);
    });

    final service = RemoteDataService(
      allowUnsignedForDebug: true,
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      baseUrlOverride: 'https://example.com/data/',
    );
    await service.checkForUpdates();

    final loaded = await service.loadString(
      'bbi_rules_config.json',
      bundledAssetPath: 'assets/bbi_rules_config.json',
    );
    expect(loaded, equals(existingCache));
  });

  test('3) invalid JSON / failed parse -> cache unchanged', () async {
    const existingCache = '{"rules":{"lrtMtrFreeCap":{"value":5.0}}}';
    await File('${tempDir.path}/bbi_rules_config.json').writeAsString(existingCache);
    await File('${tempDir.path}/bbi_rules_config.json.meta.json')
        .writeAsString('{"version":1,"sha256":"abc"}');

    const badJson = '{not valid json';
    final sha = RemoteDataService.sha256Hex(utf8.encode(badJson));
    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json')) {
        return http.Response(
          makeManifest(files: {
            'bbi_rules_config.json': {
              'url': 'bbi_rules_config.json',
              'sha256': sha,
              'version': 2,
              'minAppSchema': 1,
            },
          }),
          200,
        );
      }
      return http.Response(badJson, 200);
    });

    final service = RemoteDataService(
      allowUnsignedForDebug: true,
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      baseUrlOverride: 'https://example.com/data/',
    );
    await service.checkForUpdates();

    final loaded = await service.loadString(
      'bbi_rules_config.json',
      bundledAssetPath: 'assets/bbi_rules_config.json',
    );
    expect(loaded, equals(existingCache));
  });

  test('4) offline/timeout -> bundled data used, no exception', () async {
    final client = MockClient((req) async {
      throw const SocketException('No route to host');
    });

    final service = RemoteDataService(
      allowUnsignedForDebug: true,
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      baseUrlOverride: 'https://example.com/data/',
    );

    final ok = await service.checkForUpdates();
    expect(ok, isFalse);

    final loaded = await service.loadString(
      'bbi_rules_config.json',
      bundledAssetPath: 'assets/bbi_rules_config.json',
    );
    expect(jsonDecode(loaded), contains('rules'));
  });

  test('5) incompatible schemaVersion/minAppSchema -> ignored', () async {
    const newPayload = '{"rules":{"lrtMtrFreeCap":{"value":77.0}}}';
    final sha = RemoteDataService.sha256Hex(utf8.encode(newPayload));

    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json')) {
        return http.Response(
          makeManifest(
            schemaVersion: 99,
            files: {
              'bbi_rules_config.json': {
                'url': 'bbi_rules_config.json',
                'sha256': sha,
                'version': 2,
                'minAppSchema': 99,
              },
            },
          ),
          200,
        );
      }
      return http.Response(newPayload, 200);
    });

    final service = RemoteDataService(
      allowUnsignedForDebug: true,
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      baseUrlOverride: 'https://example.com/data/',
    );
    final ok = await service.checkForUpdates();
    expect(ok, isFalse);
    expect(File('${tempDir.path}/bbi_rules_config.json').existsSync(), isFalse);
  });

  test('6) 24h rate limit: second call within 24h does no network call', () async {
    var networkCalls = 0;
    var now = DateTime(2026, 11, 28, 10, 0);

    final client = MockClient((req) async {
      networkCalls++;
      return http.Response(makeManifest(files: {}), 200);
    });

    final service = RemoteDataService(
      allowUnsignedForDebug: true,
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      clock: () => now,
      baseUrlOverride: 'https://example.com/data/',
    );

    expect(await service.checkForUpdates(), isTrue);
    expect(networkCalls, equals(1));

    // 1 hour later (<24h): should skip network call
    now = now.add(const Duration(hours: 1));
    expect(await service.checkForUpdates(), isFalse);
    expect(networkCalls, equals(1));

    // 25 hours later (>24h): should perform network call
    now = now.add(const Duration(hours: 25));
    expect(await service.checkForUpdates(), isTrue);
    expect(networkCalls, equals(2));
  });

  test('7) atomic write: leftover .tmp file leaves old cache intact', () async {
    const oldCache = '{"rules":{"lrtMtrFreeCap":{"value":10.0}}}';
    await File('${tempDir.path}/bbi_rules_config.json').writeAsString(oldCache);
    // Simulate an interrupted write leaving a corrupt .tmp file behind
    await File('${tempDir.path}/bbi_rules_config.json.tmp').writeAsString('{corrupt');

    final service = RemoteDataService(
      allowUnsignedForDebug: true,
      cacheDirProvider: () async => tempDir,
      baseUrlOverride: 'https://example.com/data/',
    );

    final loaded = await service.loadString(
      'bbi_rules_config.json',
      bundledAssetPath: 'assets/bbi_rules_config.json',
    );
    expect(loaded, equals(oldCache));
  });

  test('8) effectiveFrom picks correct table for a date before/after', () {
    final table = jsonEncode([
      {
        'effectiveFrom': '2026-01-01',
        'data': {'fare': 10.0},
      },
      {
        'effectiveFrom': '2026-06-01',
        'data': {'fare': 12.5},
      },
    ]);

    final before = jsonDecode(
      RemoteDataService.resolveEffectiveData(table, DateTime(2026, 5, 31)),
    ) as Map<String, dynamic>;
    expect(before['fare'], equals(10.0));

    final onDate = jsonDecode(
      RemoteDataService.resolveEffectiveData(table, DateTime(2026, 6, 1)),
    ) as Map<String, dynamic>;
    expect(onDate['fare'], equals(12.5));

    final after = jsonDecode(
      RemoteDataService.resolveEffectiveData(table, DateTime(2026, 12, 1)),
    ) as Map<String, dynamic>;
    expect(after['fare'], equals(12.5));
  });

  test('9) FerryFareService effectiveFrom picks table for selected departure date', () async {
    final table = jsonEncode([
      {
        'effectiveFrom': '2026-01-01',
        'data': {
          'routes': {
            '9_CEN-TST_O': {
              'classes': [
                {'name': 'Lower Deck', 'dayType': 'mon_fri', 'adult': 5.0}
              ]
            }
          }
        },
      },
      {
        'effectiveFrom': '2027-01-01',
        'data': {
          'routes': {
            '9_CEN-TST_O': {
              'classes': [
                {'name': 'Lower Deck', 'dayType': 'mon_fri', 'adult': 6.5}
              ]
            }
          }
        },
      },
    ]);
    await File('${tempDir.path}/ferry_fares.json').writeAsString(table);

    final service = RemoteDataService(
      allowUnsignedForDebug: true,
      cacheDirProvider: () async => tempDir,
      baseUrlOverride: 'https://example.com/data/',
    );
    final ferry = FerryFareService.instance;
    ferry.resetForTesting();
    await ferry.ensureLoaded(remoteDataService: service);

    final before = ferry.getClasses(
      9,
      'CEN-TST',
      'O',
      hkTime: DateTime(2026, 6, 1, 10, 0),
    );
    expect(before.single.adult, equals(5.0));

    final future = ferry.getClasses(
      9,
      'CEN-TST',
      'O',
      hkTime: DateTime(2027, 2, 1, 10, 0),
    );
    expect(future.single.adult, equals(6.5));

    ferry.resetForTesting();
  });

  test('10) Integration: valid cache used by FerryFareService & BbiRuleEngine; corrupt cache falls back to bundled', () async {
    // Valid cached ferry_fares.json
    final validFerry = jsonEncode({
      'routes': {
        '7005_7005_1': {
          'classes': [
            {'name': 'Ordinary', 'dayType': 'mon_fri', 'adult': 99.9}
          ]
        }
      }
    });
    await File('${tempDir.path}/ferry_fares.json').writeAsString(validFerry);

    final service = RemoteDataService(
      allowUnsignedForDebug: true,
      cacheDirProvider: () async => tempDir,
      baseUrlOverride: 'https://example.com/data/',
    );
    final ferry = FerryFareService.instance;
    ferry.resetForTesting();
    await ferry.ensureLoaded(remoteDataService: service);
    expect(
      ferry.getClasses(7005, '7005', '1', hkTime: DateTime(2026, 6, 1)).single.adult,
      equals(99.9),
    );

    // Corrupt cached ferry_fares.json -> falls back to bundled asset
    await File('${tempDir.path}/ferry_fares.json').writeAsString('{corrupt');
    ferry.resetForTesting();
    await ferry.ensureLoaded(remoteDataService: service);
    final bundledClasses = ferry.getClasses(7005, '7005', '1', hkTime: DateTime(2026, 6, 1));
    expect(bundledClasses, isEmpty);
    ferry.resetForTesting();

    // Valid cached bbi_rules_config.json vs corrupt fallback
    await File('${tempDir.path}/bbi_rules_config.json')
        .writeAsString('{"rules":{"lrtMtrFreeCap":{"value":42.0}}}');
    final bbiRaw = await service.loadString(
      'bbi_rules_config.json',
      bundledAssetPath: 'assets/bbi_rules_config.json',
    );
    expect((jsonDecode(bbiRaw) as Map)['rules']['lrtMtrFreeCap']['value'], equals(42.0));

    await File('${tempDir.path}/bbi_rules_config.json').writeAsString('{corrupt');
    final bbiFallback = await service.loadString(
      'bbi_rules_config.json',
      bundledAssetPath: 'assets/bbi_rules_config.json',
    );
    expect((jsonDecode(bbiFallback) as Map)['rules'], isNotNull);
  });

  test('11) minCheckIntervalMinutes manifest override & min 5m clamp', () async {
    var now = DateTime.utc(2026, 11, 28, 12, 0);
    var networkCalls = 0;
    var manifestInterval = 2; // below min 5 -> clamped to 5

    final client = MockClient((req) async {
      networkCalls++;
      return http.Response(
        jsonEncode({
          'schemaVersion': 1,
          'dataVersion': 1,
          'minCheckIntervalMinutes': manifestInterval,
          'files': {},
        }),
        200,
      );
    });

    final service = RemoteDataService(
      allowUnsignedForDebug: true,
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      clock: () => now,
      baseUrlOverride: 'https://example.com/data/',
    );

    expect(await service.checkForUpdates(), isTrue);
    expect(networkCalls, equals(1));

    // 3 minutes later: clamped min is 5m, so still skipped
    now = now.add(const Duration(minutes: 3));
    expect(await service.checkForUpdates(), isFalse);
    expect(networkCalls, equals(1));

    // 3 more minutes later (6m total >= 5m): allowed
    manifestInterval = 10;
    now = now.add(const Duration(minutes: 3));
    expect(await service.checkForUpdates(), isTrue);
    expect(networkCalls, equals(2));

    // 7 minutes later (< 10m): skipped
    now = now.add(const Duration(minutes: 7));
    expect(await service.checkForUpdates(), isFalse);
    expect(networkCalls, equals(2));
  });

  test('12) checkForUpdatesNow() bypasses interval and reports updated/alreadyLatest/failed', () async {
    var now = DateTime.utc(2026, 11, 28, 12, 0);
    const updatedJson = '{"rules":{"lrtMtrFreeCap":{"value":77.0}}}';
    final sha = RemoteDataService.sha256Hex(utf8.encode(updatedJson));
    var returnFail = false;

    final client = MockClient((req) async {
      if (returnFail) return http.Response('Server Error', 500);
      if (req.url.path.endsWith('manifest.json')) {
        return http.Response(
          makeManifest(files: {
            'bbi_rules_config.json': {
              'url': 'bbi_rules_config.json',
              'sha256': sha,
              'version': 2,
              'minAppSchema': 1,
            },
          }),
          200,
        );
      }
      if (req.url.path.endsWith('bbi_rules_config.json')) {
        return http.Response(updatedJson, 200);
      }
      return http.Response('Not found', 404);
    });

    final service = RemoteDataService(
      allowUnsignedForDebug: true,
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      clock: () => now,
      baseUrlOverride: 'https://example.com/data/',
    );

    expect(await service.checkForUpdatesNow(), equals(RemoteDataCheckResult.updated));
    expect(await service.checkForUpdatesNow(), equals(RemoteDataCheckResult.alreadyLatest));

    returnFail = true;
    expect(await service.checkForUpdatesNow(), equals(RemoteDataCheckResult.failed));
  });

  test('13) later manifest without minCheckIntervalMinutes resets interval to 1440', () async {
    var now = DateTime.utc(2026, 11, 28, 12, 0);
    var networkCalls = 0;
    var includeOverride = true;

    final client = MockClient((req) async {
      networkCalls++;
      final body = <String, dynamic>{
        'schemaVersion': 1,
        'dataVersion': 1,
        'files': {},
      };
      if (includeOverride) {
        body['minCheckIntervalMinutes'] = 10;
      }
      return http.Response(jsonEncode(body), 200);
    });

    final service = RemoteDataService(
      allowUnsignedForDebug: true,
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      clock: () => now,
      baseUrlOverride: 'https://example.com/data/',
    );

    expect(await service.checkForUpdates(), isTrue);
    expect(networkCalls, equals(1));

    // 11 minutes later: override 10m allows check; this manifest omits it -> resets to 1440m (24h)
    includeOverride = false;
    now = now.add(const Duration(minutes: 11));
    expect(await service.checkForUpdates(), isTrue);
    expect(networkCalls, equals(2));

    // 2 hours later: reset to 24h, so skipped
    now = now.add(const Duration(hours: 2));
    expect(await service.checkForUpdates(), isFalse);
    expect(networkCalls, equals(2));

    // 23 hours later (25h total >= 24h): allowed
    now = now.add(const Duration(hours: 23));
    expect(await service.checkForUpdates(), isTrue);
    expect(networkCalls, equals(3));
  });
}
