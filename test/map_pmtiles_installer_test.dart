import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/map_pmtiles_installer.dart';
import 'package:hk_transit_app/widgets/hk_map_tiles.dart';

class _FakeAssetBundle extends CachingAssetBundle {
  final Uint8List? data;
  final bool shouldThrow;
  int loadCount = 0;

  _FakeAssetBundle({this.data, this.shouldThrow = false});

  @override
  Future<ByteData> load(String key) async {
    loadCount++;
    if (shouldThrow || data == null) {
      throw Exception('Fake asset load failure for $key');
    }
    return ByteData.sublistView(data!);
  }
}

Future<String> _sha256Hex(List<int> bytes) async {
  final digest = await Sha256().hash(bytes);
  return digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

void main() {
  late Directory tempDir;
  late Uint8List payload;
  late String payloadSha;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('pmtiles_installer_test_');
    payload = Uint8List.fromList(List<int>.generate(256, (i) => i));
    payloadSha = await _sha256Hex(payload);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('first copy writes target and marker and reports copied=true', () async {
    final bundle = _FakeAssetBundle(data: payload);
    final installer = MapPmTilesInstaller(
      bundle: bundle,
      supportDirProvider: () async => tempDir,
      expectedSize: payload.length,
      expectedSha256: payloadSha,
      verifyShaAfterCopy: true,
    );

    final res = await installer.ensureInstalled();
    expect(res.ok, isTrue);
    expect(res.copied, isTrue);
    expect(bundle.loadCount, 1);
    final target = File(res.filePath!);
    expect(await target.exists(), isTrue);
    expect(await target.length(), payload.length);
  });

  test('idempotent second call skips copy without reloading asset', () async {
    final bundle = _FakeAssetBundle(data: payload);
    final installer = MapPmTilesInstaller(
      bundle: bundle,
      supportDirProvider: () async => tempDir,
      expectedSize: payload.length,
      expectedSha256: payloadSha,
      verifyShaAfterCopy: true,
    );

    final first = await installer.ensureInstalled();
    expect(first.ok, isTrue);
    expect(first.copied, isTrue);

    final second = await installer.ensureInstalled();
    expect(second.ok, isTrue);
    expect(second.copied, isFalse);
    expect(bundle.loadCount, 1);
  });

  test('recovers from truncated target file by re-copying', () async {
    final bundle = _FakeAssetBundle(data: payload);
    final installer = MapPmTilesInstaller(
      bundle: bundle,
      supportDirProvider: () async => tempDir,
      expectedSize: payload.length,
      expectedSha256: payloadSha,
      verifyShaAfterCopy: true,
    );

    final first = await installer.ensureInstalled();
    final target = File(first.filePath!);
    await target.writeAsBytes([1, 2, 3], flush: true);

    final second = await installer.ensureInstalled();
    expect(second.ok, isTrue);
    expect(second.copied, isTrue);
    expect(bundle.loadCount, 2);
    expect(await target.length(), payload.length);
  });

  test('failure path returns failure result without throwing', () async {
    final bundle = _FakeAssetBundle(shouldThrow: true);
    final installer = MapPmTilesInstaller(
      bundle: bundle,
      supportDirProvider: () async => tempDir,
      expectedSize: payload.length,
      expectedSha256: payloadSha,
      verifyShaAfterCopy: true,
    );

    final res = await installer.ensureInstalled();
    expect(res.ok, isFalse);
    expect(res.error, isNotNull);
  });

  test('engine selection resolves raster by default, vector only for exact match',
      () {
    expect(HkMapTiles.mapEngine, 'raster');
    expect(HkMapTiles.useVectorMap, isFalse);
    expect(HkMapTiles.resolveMapEngine('raster'), 'raster');
    expect(HkMapTiles.resolveMapEngine('vector'), 'vector');
    expect(HkMapTiles.resolveMapEngine('garbage'), 'raster');
    expect(HkMapTiles.resolveMapEngine(''), 'raster');
  });

  test('attribution text matches map mode', () {
    expect(HkMapTiles.attributionText(), '© Map from Lands Department');
    expect(
      HkMapTiles.attributionText(useVector: false),
      '© Map from Lands Department',
    );
    expect(
      HkMapTiles.attributionText(useVector: true),
      '© OpenStreetMap contributors',
    );
  });
}
