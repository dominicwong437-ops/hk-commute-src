import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/config/trusted_keys.dart';
import 'package:hk_transit_app/services/error_diagnostics_service.dart';
import 'package:hk_transit_app/services/manifest_verifier.dart';
import 'package:hk_transit_app/services/remote_data_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<String> _signManifest(
  List<int> manifestBytes,
  SimpleKeyPair keyPair,
  String keyId,
) async {
  final sig = await Ed25519().sign(manifestBytes, keyPair: keyPair);
  return jsonEncode({
    'keyId': keyId,
    'signature': base64Encode(sig.bytes),
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SimpleKeyPair keyPair1;
  late SimpleKeyPair keyPair2;
  late TrustedPublicKey pubKey1;
  late TrustedPublicKey pubKey2;
  late Directory tempDir;
  late Directory diagDir;

  setUpAll(() async {
    final algo = Ed25519();
    keyPair1 = await algo.newKeyPair();
    keyPair2 = await algo.newKeyPair();
    final pub1 = await keyPair1.extractPublicKey();
    final pub2 = await keyPair2.extractPublicKey();
    pubKey1 = TrustedPublicKey(
      keyId: 'test-key-1',
      publicKeyBase64: base64Encode(pub1.bytes),
    );
    pubKey2 = TrustedPublicKey(
      keyId: 'test-key-2',
      publicKeyBase64: base64Encode(pub2.bytes),
    );
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('hk_manifest_sig_');
    diagDir = await Directory.systemTemp.createTemp('hk_manifest_diag_');
    ErrorDiagnosticsService.instance.logFileProviderForTest =
        () => File('${diagDir.path}/last_error.json');
  });

  tearDown(() async {
    ErrorDiagnosticsService.instance.logFileProviderForTest = null;
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    if (diagDir.existsSync()) await diagDir.delete(recursive: true);
  });

  test('ManifestVerifier: valid, tampered manifest, tampered sig, wrong key, unknown keyId, malformed', () async {
    final manifestBytes = utf8.encode('{"schemaVersion":1,"manifestVersion":1,"files":{}}');
    final validSig = await _signManifest(manifestBytes, keyPair1, 'test-key-1');

    expect(
      await ManifestVerifier.verify(manifestBytes, validSig, [pubKey1]),
      ManifestVerifyResult.ok,
    );

    // Tampered manifest
    final tamperedBytes = utf8.encode('{"schemaVersion":1,"manifestVersion":2,"files":{}}');
    expect(
      await ManifestVerifier.verify(tamperedBytes, validSig, [pubKey1]),
      ManifestVerifyResult.badSignature,
    );

    // Tampered sig
    final sigMap = jsonDecode(validSig) as Map<String, dynamic>;
    final sigBytes = base64Decode(sigMap['signature'] as String);
    sigBytes[0] ^= 0xff;
    final tamperedSig = jsonEncode({'keyId': 'test-key-1', 'signature': base64Encode(sigBytes)});
    expect(
      await ManifestVerifier.verify(manifestBytes, tamperedSig, [pubKey1]),
      ManifestVerifyResult.badSignature,
    );

    // Wrong key
    expect(
      await ManifestVerifier.verify(
        manifestBytes,
        await _signManifest(manifestBytes, keyPair2, 'test-key-1'),
        [pubKey1],
      ),
      ManifestVerifyResult.badSignature,
    );

    // Unknown keyId
    expect(
      await ManifestVerifier.verify(manifestBytes, validSig, [pubKey2]),
      ManifestVerifyResult.unknownKey,
    );

    // Malformed base64 / JSON
    expect(
      await ManifestVerifier.verify(manifestBytes, 'not-json', [pubKey1]),
      ManifestVerifyResult.malformed,
    );
    expect(
      await ManifestVerifier.verify(
        manifestBytes,
        jsonEncode({'keyId': 'test-key-1', 'signature': '!!!'}),
        [pubKey1],
      ),
      ManifestVerifyResult.malformed,
    );
  });

  test('Key rotation: two keys listed, either validates', () async {
    final manifestBytes = utf8.encode('{"schemaVersion":1,"manifestVersion":1,"files":{}}');
    final sig1 = await _signManifest(manifestBytes, keyPair1, 'test-key-1');
    final sig2 = await _signManifest(manifestBytes, keyPair2, 'test-key-2');

    expect(
      await ManifestVerifier.verify(manifestBytes, sig1, [pubKey1, pubKey2]),
      ManifestVerifyResult.ok,
    );
    expect(
      await ManifestVerifier.verify(manifestBytes, sig2, [pubKey1, pubKey2]),
      ManifestVerifyResult.ok,
    );
  });

  test('Rollback (lower manifestVersion) and expired manifest are rejected & logged', () async {
    final now = DateTime.utc(2026, 11, 29, 12, 0);
    final m5 = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'manifestVersion': 5,
      'expiresAt': now.add(const Duration(hours: 1)).toIso8601String(),
      'files': {},
    }));
    final sig5 = await _signManifest(m5, keyPair1, 'test-key-1');

    final m3 = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'manifestVersion': 3,
      'files': {},
    }));
    final sig3 = await _signManifest(m3, keyPair1, 'test-key-1');

    final mExpired = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'manifestVersion': 6,
      'expiresAt': now.subtract(const Duration(minutes: 1)).toIso8601String(),
      'files': {},
    }));
    final sigExpired = await _signManifest(mExpired, keyPair1, 'test-key-1');

    var step = 0;
    final client = MockClient((req) async {
      if (step == 0) {
        return req.url.path.endsWith('.sig')
            ? http.Response(sig5, 200)
            : http.Response.bytes(m5, 200);
      } else if (step == 1) {
        return req.url.path.endsWith('.sig')
            ? http.Response(sig3, 200)
            : http.Response.bytes(m3, 200);
      } else {
        return req.url.path.endsWith('.sig')
            ? http.Response(sigExpired, 200)
            : http.Response.bytes(mExpired, 200);
      }
    });

    final service = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      clock: () => now,
      trustedKeys: [pubKey1],
    );

    expect(await service.checkForUpdatesNow(), RemoteDataCheckResult.alreadyLatest);
    expect(service.lastVerificationStatus, 'ok');

    step = 1;
    expect(await service.checkForUpdatesNow(), RemoteDataCheckResult.failed);
    expect(service.lastVerificationStatus, startsWith('rollback'));

    step = 2;
    expect(await service.checkForUpdatesNow(), RemoteDataCheckResult.failed);
    expect(service.lastVerificationStatus, 'expired');

    final diag = await ErrorDiagnosticsService.instance.readLastError();
    expect(diag, isNotNull);
    expect(diag, contains('expired'));
  });

  test('Valid signature + sha256 mismatch rejects file and keeps fallback', () async {
    final manifestBytes = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'manifestVersion': 1,
      'files': {
        'bbi_rules_config.json': {
          'version': 99,
          'sha256': '0000000000000000000000000000000000000000000000000000000000000000',
          'url': 'bbi_rules_config.json',
        },
      },
    }));
    final sig = await _signManifest(manifestBytes, keyPair1, 'test-key-1');

    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json.sig')) return http.Response(sig, 200);
      if (req.url.path.endsWith('manifest.json')) return http.Response.bytes(manifestBytes, 200);
      return http.Response('{"rules":[]}', 200);
    });

    final service = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [pubKey1],
    );

    expect(await service.checkForUpdatesNow(), RemoteDataCheckResult.alreadyLatest);
    expect(File('${tempDir.path}/bbi_rules_config.json').existsSync(), isFalse);
  });

  test('Release-mode path rejects unsigned manifest even if allowUnsignedForDebug is true', () async {
    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json')) {
        return http.Response('{"schemaVersion":1,"files":{}}', 200);
      }
      return http.Response('Not Found', 404);
    });

    final service = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [pubKey1],
      allowUnsignedForDebug: true,
      isReleaseModeOverride: true,
    );

    expect(await service.checkForUpdatesNow(), RemoteDataCheckResult.failed);
    expect(service.lastVerificationStatus, 'missingSignature');
  });

  test('e2e: real docs/manifest.json layout with dataVersion anti-rollback', () async {
    final now = DateTime.utc(2026, 11, 29, 12, 0);
    final placesBytes = utf8.encode('{"schemaVersion":1,"minAppVersion":"1.0.0","places":[]}');
    final placesSha = RemoteDataService.sha256Hex(placesBytes);

    final m2 = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'dataVersion': 2,
      'generatedAt': now.toIso8601String(),
      'files': {
        'hk_places.json': {
          'url': 'hk_places.json',
          'sha256': placesSha,
          'version': 6,
          'minAppSchema': 1,
        },
      },
    }));
    final sig2 = await _signManifest(m2, keyPair1, 'test-key-1');

    final m1 = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'dataVersion': 1,
      'generatedAt': now.toIso8601String(),
      'files': {},
    }));
    final sig1 = await _signManifest(m1, keyPair1, 'test-key-1');

    var rollback = false;
    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json.sig')) {
        return http.Response(rollback ? sig1 : sig2, 200);
      }
      if (req.url.path.endsWith('manifest.json')) {
        return http.Response.bytes(rollback ? m1 : m2, 200);
      }
      if (req.url.path.endsWith('hk_places.json')) {
        return http.Response.bytes(placesBytes, 200);
      }
      return http.Response('Not Found', 404);
    });

    final service = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [pubKey1],
    );

    expect(await service.checkForUpdatesNow(), RemoteDataCheckResult.updated);
    expect(service.lastVerificationStatus, 'ok');
    expect(service.lastManifestVersion, 2);

    rollback = true;
    expect(await service.checkForUpdatesNow(), RemoteDataCheckResult.failed);
    expect(service.lastVerificationStatus, startsWith('rollback'));
  });

  test('unknownKey error text includes both sig keyId and trusted keyIds', () async {
    final manifestBytes = utf8.encode(jsonEncode({
      'schemaVersion': 1,
      'dataVersion': 5,
      'files': {},
    }));
    final sig = await _signManifest(manifestBytes, keyPair2, 'sig-key-rogue');

    final client = MockClient((req) async {
      if (req.url.path.endsWith('manifest.json.sig')) return http.Response(sig, 200);
      if (req.url.path.endsWith('manifest.json')) return http.Response.bytes(manifestBytes, 200);
      return http.Response('Not Found', 404);
    });

    final service = RemoteDataService(
      httpClient: client,
      cacheDirProvider: () async => tempDir,
      trustedKeys: [pubKey1],
    );

    expect(await service.checkForUpdatesNow(), RemoteDataCheckResult.failed);
    expect(service.lastVerificationStatus, contains('unknownKey'));
    expect(service.lastVerificationStatus, contains('sig keyId=sig-key-rogue'));
    expect(service.lastVerificationStatus, contains('trusted=[test-key-1]'));

    final logged = await ErrorDiagnosticsService.instance.readLastError();
    expect(logged, isNotNull);
    expect(logged, contains('sig keyId=sig-key-rogue'));
    expect(logged, contains('trusted=[test-key-1]'));
  });

  test('kTrustedManifestKeys keeps key-20261129-124457 first and includes key-20261203-1730', () {
    expect(kTrustedManifestKeys.length, 2);
    expect(kTrustedManifestKeys[0].keyId, 'key-20261129-124457');
    expect(kTrustedManifestKeys[1].keyId, 'key-20261203-1730');
    expect(
      kTrustedManifestKeys[1].publicKeyBase64,
      'VLyaLJ+r52fVW/iEcAQJQyv3cZ3eAxvgChWysoSmfA8=',
    );
    expect(hasOnlyPlaceholderTrustedKeys(kTrustedManifestKeys), isFalse);
  });
}
