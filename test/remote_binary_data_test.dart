import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/config/trusted_keys.dart';
import 'package:hk_transit_app/services/error_diagnostics_service.dart';
import 'package:hk_transit_app/services/remote_data_service.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _makeValidMiniDb({
  int stopCount = 10,
  int routeCount = 6,
  int mtrFareCount = 6,
  double? badFare,
  bool omitMtr = false,
}) {
  final stops = List.generate(
    stopCount,
    (i) => ['S$i', '站$i', 'Stop $i', 22.3 + i * 0.001, 114.17, 1],
  );
  final routes = List.generate(routeCount, (i) {
    final op = omitMtr ? (i % 2) : (i % 3); // 0=KMB, 1=CTB, 2=MTR
    return [
      op,
      'R$i',
      'O',
      '1',
      '起點',
      '終點',
      20,
      [0, 1],
      [badFare ?? 5.5, 5.5],
      'GTFS_$i',
    ];
  });
  final mtrFares = <String, List<double>>{
    for (var i = 0; i < mtrFareCount; i++) '1-2-$i': [5.0, 2.5, 2.0, 4.5],
  };
  final rawJson = jsonEncode({
    'stops': stops,
    'routes': routes,
    'mtrFares': mtrFares,
    'kmbBbi': {},
    'holidays': [],
  });
  return Uint8List.fromList(gzip.encode(utf8.encode(rawJson)));
}

String? _miniValidator(Uint8List bytes) => TransitDatabase.validateDbBytes(
      bytes,
      baselineStops: 10,
      baselineRoutes: 6,
      baselineMtrFares: 6,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final ed25519 = Ed25519();
  late SimpleKeyPair keyPair;
  late TrustedPublicKey trustedKey;
  late Directory tempDir;

  setUpAll(() async {
    keyPair = await ed25519.newKeyPair();
    final pub = await keyPair.extractPublicKey();
    trustedKey = TrustedPublicKey(
      keyId: 'test-bin-key',
      publicKeyBase64: base64Encode(pub.bytes),
    );
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('remote_bin_test_');
    ErrorDiagnosticsService.instance.logFileProviderForTest =
        () => File('${tempDir.path}/err.json');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<String> sign(List<int> manifestBytes) async {
    final sig = await ed25519.sign(manifestBytes, keyPair: keyPair);
    return jsonEncode({
      'keyId': 'test-bin-key',
      'signature': base64Encode(sig.bytes),
    });
  }

  test('1) valid bin download -> cached -> used at next loadBytes', () async {
    final validBin = _makeValidMiniDb();
    final sha = RemoteDataService.sha256Hex(validBin);
    final manifestBytes = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'dataVersion': 2,
      'files': {
        'hk_transit_db.bin': {
          'url': 'hk_transit_db.bin',
          'sha256': sha,
          'size': validBin.length,
          'version': 2,
          'minAppSchema': 1,
        },
      },
    }));
    final sig = await sign(manifestBytes);

    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json.sig')) return http.Response(sig, 200);
      if (req.url.path.endsWith('manifest.json')) return http.Response.bytes(manifestBytes, 200);
      if (req.url.path.endsWith('hk_transit_db.bin')) return http.Response.bytes(validBin, 200);
      return http.Response('Not Found', 404);
    });

    final svc = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [trustedKey],
      bundledFileVersions: const {'hk_transit_db.bin': 1},
    );
    svc.registerBinaryValidator('hk_transit_db.bin', _miniValidator);

    expect(await svc.checkForUpdatesNow(), RemoteDataCheckResult.updated);
    expect(svc.lastUpdateIncludedBinary, isTrue);
    expect(svc.lastDownloadedBytes, equals(validBin.length));

    final loaded = await svc.loadBytes(
      'hk_transit_db.bin',
      bundledAssetPath: 'assets/hk_transit_db.bin',
      validator: _miniValidator,
    );
    expect(loaded, equals(validBin));
    expect(svc.fileStatuses['hk_transit_db.bin']?.source, equals('cache'));
  });

  test('2) sha256 mismatch -> rejected, bundled used', () async {
    final validBin = _makeValidMiniDb();
    final manifestBytes = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'dataVersion': 2,
      'files': {
        'hk_transit_db.bin': {
          'url': 'hk_transit_db.bin',
          'sha256': '0000000000000000000000000000000000000000000000000000000000000000',
          'version': 2,
          'minAppSchema': 1,
        },
      },
    }));
    final sig = await sign(manifestBytes);

    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json.sig')) return http.Response(sig, 200);
      if (req.url.path.endsWith('manifest.json')) return http.Response.bytes(manifestBytes, 200);
      if (req.url.path.endsWith('hk_transit_db.bin')) return http.Response.bytes(validBin, 200);
      return http.Response('Not Found', 404);
    });

    final svc = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [trustedKey],
      bundledFileVersions: const {'hk_transit_db.bin': 1},
    );

    expect(await svc.checkForUpdatesNow(), RemoteDataCheckResult.alreadyLatest);
    expect(File('${tempDir.path}/hk_transit_db.bin').existsSync(), isFalse);
    expect(svc.fileStatuses['hk_transit_db.bin']?.lastRejection, equals('sha256_mismatch'));
  });

  test('3) manifest signature invalid -> nothing downloaded', () async {
    var binDownloads = 0;
    final manifestBytes = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'dataVersion': 2,
      'files': {
        'hk_transit_db.bin': {
          'url': 'hk_transit_db.bin',
          'sha256': 'abc',
          'version': 2,
          'minAppSchema': 1,
        },
      },
    }));
    final badSig = jsonEncode({
      'keyId': 'test-bin-key',
      'signature': base64Encode(List<int>.filled(64, 7)),
    });

    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json.sig')) return http.Response(badSig, 200);
      if (req.url.path.endsWith('manifest.json')) return http.Response.bytes(manifestBytes, 200);
      binDownloads++;
      return http.Response('should not be called', 200);
    });

    final svc = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [trustedKey],
    );

    expect(await svc.checkForUpdatesNow(), RemoteDataCheckResult.failed);
    expect(binDownloads, equals(0));
  });

  test('4) minAppSchema too high / minAppVersion too high -> ignored', () async {
    var binDownloads = 0;
    final manifestBytes = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'dataVersion': 2,
      'files': {
        'future_schema.bin': {
          'url': 'future_schema.bin',
          'sha256': 'abc',
          'version': 2,
          'minAppSchema': 99,
        },
        'future_app.bin': {
          'url': 'future_app.bin',
          'sha256': 'abc',
          'version': 2,
          'minAppSchema': 1,
          'minAppVersion': '9.0.0',
        },
      },
    }));
    final sig = await sign(manifestBytes);

    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json.sig')) return http.Response(sig, 200);
      if (req.url.path.endsWith('manifest.json')) return http.Response.bytes(manifestBytes, 200);
      binDownloads++;
      return http.Response('nope', 200);
    });

    final svc = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [trustedKey],
      currentAppVersion: '1.0.0',
    );

    expect(await svc.checkForUpdatesNow(), RemoteDataCheckResult.alreadyLatest);
    expect(binDownloads, equals(0));
    expect(svc.fileStatuses['future_schema.bin']?.lastRejection, contains('minAppSchema'));
    expect(svc.fileStatuses['future_app.bin']?.lastRejection, contains('minAppVersion'));
  });

  test('5) corrupted / truncated / sanity-failed bin falls back to LKG then bundled; bad sha not re-downloaded', () async {
    final goodV2 = _makeValidMiniDb();
    final badSanityV3 = _makeValidMiniDb(omitMtr: true);
    final badShaV3 = RemoteDataService.sha256Hex(badSanityV3);

    // Seed LKG (v2) + corrupted active cache (random bytes)
    File('${tempDir.path}/hk_transit_db.bin.lkg').writeAsBytesSync(goodV2);
    File('${tempDir.path}/hk_transit_db.bin.lkg.meta.json')
        .writeAsStringSync(jsonEncode({'version': 2, 'sha256': RemoteDataService.sha256Hex(goodV2)}));
    File('${tempDir.path}/hk_transit_db.bin').writeAsBytesSync(Uint8List.fromList([1, 2, 3, 4, 5]));
    File('${tempDir.path}/hk_transit_db.bin.meta.json')
        .writeAsStringSync(jsonEncode({'version': 3, 'sha256': 'corrupt'}));

    final svc = RemoteDataService(
      cacheDirProvider: () async => tempDir,
      trustedKeys: [trustedKey],
      bundledFileVersions: const {'hk_transit_db.bin': 1},
    );

    // Corrupted cache -> deleted, falls back to LKG (goodV2)
    final loadedLkg = await svc.loadBytes(
      'hk_transit_db.bin',
      bundledAssetPath: 'assets/hk_transit_db.bin',
      validator: _miniValidator,
    );
    expect(loadedLkg, equals(goodV2));
    expect(svc.fileStatuses['hk_transit_db.bin']?.source, equals('lkg'));
    expect(File('${tempDir.path}/hk_transit_db.bin').existsSync(), isFalse);

    // Now corrupt LKG too -> falls back to bundled real asset
    File('${tempDir.path}/hk_transit_db.bin.lkg').writeAsBytesSync(goodV2.sublist(0, 10));
    final loadedBundled = await svc.loadBytes(
      'hk_transit_db.bin',
      bundledAssetPath: 'assets/hk_transit_db.bin',
      validator: TransitDatabase.validateDbBytes,
    );
    expect(loadedBundled.length, greaterThan(100000));
    expect(svc.fileStatuses['hk_transit_db.bin']?.source, equals('bundled'));

    // Sanity-check failure on remote download remembers bad sha and does not re-download
    var downloads = 0;
    final manifestBytes = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'dataVersion': 3,
      'files': {
        'hk_transit_db.bin': {
          'url': 'hk_transit_db.bin',
          'sha256': badShaV3,
          'version': 3,
          'minAppSchema': 1,
        },
      },
    }));
    final sig = await sign(manifestBytes);
    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json.sig')) return http.Response(sig, 200);
      if (req.url.path.endsWith('manifest.json')) return http.Response.bytes(manifestBytes, 200);
      downloads++;
      return http.Response.bytes(badSanityV3, 200);
    });
    final svc2 = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [trustedKey],
      bundledFileVersions: const {'hk_transit_db.bin': 1},
    );
    svc2.registerBinaryValidator('hk_transit_db.bin', _miniValidator);

    await svc2.checkForUpdatesNow();
    expect(downloads, equals(1));
    expect(svc2.fileStatuses['hk_transit_db.bin']?.lastRejection, contains('missing_required_operator'));

    // Second check with same bad sha -> skipped (downloads stays 1)
    await svc2.checkForUpdatesNow();
    expect(downloads, equals(1));
    expect(svc2.fileStatuses['hk_transit_db.bin']?.lastRejection, equals('bad_sha_remembered'));
  });

  test('6) bundled version >= remote -> bundled used', () async {
    var downloads = 0;
    final manifestBytes = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'dataVersion': 2,
      'files': {
        'hk_transit_db.bin': {
          'url': 'hk_transit_db.bin',
          'sha256': 'abc',
          'version': 2,
          'minAppSchema': 1,
        },
      },
    }));
    final sig = await sign(manifestBytes);
    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json.sig')) return http.Response(sig, 200);
      if (req.url.path.endsWith('manifest.json')) return http.Response.bytes(manifestBytes, 200);
      downloads++;
      return http.Response('nope', 200);
    });

    final svc = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [trustedKey],
      bundledFileVersions: const {'hk_transit_db.bin': 2},
    );

    expect(await svc.checkForUpdatesNow(), RemoteDataCheckResult.alreadyLatest);
    expect(downloads, equals(0));
  });

  test('7) size cap exceeded -> rejected; timeout leaves no partial cache file', () async {
    final huge = Uint8List(RemoteDataService.maxBinarySizeBytes + 1);
    final manifestBytes = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'dataVersion': 2,
      'files': {
        'hk_transit_db.bin': {
          'url': 'hk_transit_db.bin',
          'sha256': 'unused',
          'version': 2,
          'minAppSchema': 1,
        },
      },
    }));
    final sig = await sign(manifestBytes);
    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json.sig')) return http.Response(sig, 200);
      if (req.url.path.endsWith('manifest.json')) return http.Response.bytes(manifestBytes, 200);
      return http.Response.bytes(huge, 200);
    });

    final svc = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [trustedKey],
      bundledFileVersions: const {'hk_transit_db.bin': 1},
    );
    expect(await svc.checkForUpdatesNow(), RemoteDataCheckResult.alreadyLatest);
    expect(svc.fileStatuses['hk_transit_db.bin']?.lastRejection, equals('size_cap_exceeded'));
    expect(File('${tempDir.path}/hk_transit_db.bin').existsSync(), isFalse);
    expect(File('${tempDir.path}/hk_transit_db.bin.tmp').existsSync(), isFalse);

    // Timeout case
    final timeoutClient = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json.sig')) return http.Response(sig, 200);
      if (req.url.path.endsWith('manifest.json')) return http.Response.bytes(manifestBytes, 200);
      throw TimeoutException('simulated timeout');
    });
    final svcTimeout = RemoteDataService(
      httpClient: timeoutClient,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [trustedKey],
      bundledFileVersions: const {'hk_transit_db.bin': 1},
    );
    expect(await svcTimeout.checkForUpdatesNow(), RemoteDataCheckResult.failed);
    expect(File('${tempDir.path}/hk_transit_db.bin').existsSync(), isFalse);
    expect(File('${tempDir.path}/hk_transit_db.bin.tmp').existsSync(), isFalse);
  });

  test('8) data-saver mode skips automatic .bin download but manual check downloads', () async {
    final validBin = _makeValidMiniDb();
    final sha = RemoteDataService.sha256Hex(validBin);
    final manifestBytes = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'dataVersion': 2,
      'files': {
        'hk_transit_db.bin': {
          'url': 'hk_transit_db.bin',
          'sha256': sha,
          'size': 900 * 1024, // > 500 KB
          'version': 2,
          'minAppSchema': 1,
        },
      },
    }));
    final sig = await sign(manifestBytes);
    var downloads = 0;
    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json.sig')) return http.Response(sig, 200);
      if (req.url.path.endsWith('manifest.json')) return http.Response.bytes(manifestBytes, 200);
      downloads++;
      return http.Response.bytes(validBin, 200);
    });

    final svc = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [trustedKey],
      bundledFileVersions: const {'hk_transit_db.bin': 1},
      ecoDataSaverProvider: () => true,
    );
    svc.registerBinaryValidator('hk_transit_db.bin', _miniValidator);

    // Automatic check skips .bin > 500 KB
    await svc.checkForUpdates(force: false);
    expect(downloads, equals(0));
    expect(svc.fileStatuses['hk_transit_db.bin']?.lastRejection, equals('eco_mode_skipped'));

    // Manual check downloads it
    expect(await svc.checkForUpdatesNow(), RemoteDataCheckResult.updated);
    expect(downloads, equals(1));
  });

  test('9) concurrent checks share one download', () async {
    final validBin = _makeValidMiniDb();
    final sha = RemoteDataService.sha256Hex(validBin);
    final manifestBytes = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'dataVersion': 2,
      'files': {
        'hk_transit_db.bin': {
          'url': 'hk_transit_db.bin',
          'sha256': sha,
          'version': 2,
          'minAppSchema': 1,
        },
      },
    }));
    final sig = await sign(manifestBytes);
    var downloads = 0;
    final gate = Completer<void>();

    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json.sig')) return http.Response(sig, 200);
      if (req.url.path.endsWith('manifest.json')) return http.Response.bytes(manifestBytes, 200);
      downloads++;
      await gate.future;
      return http.Response.bytes(validBin, 200);
    });

    final svc = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [trustedKey],
      bundledFileVersions: const {'hk_transit_db.bin': 1},
    );
    svc.registerBinaryValidator('hk_transit_db.bin', _miniValidator);

    final f1 = svc.checkForUpdatesNow();
    final f2 = svc.checkForUpdatesNow();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    gate.complete();
    final results = await Future.wait([f1, f2]);
    expect(results, equals([RemoteDataCheckResult.updated, RemoteDataCheckResult.updated]));
    expect(downloads, equals(1));
  });
}
