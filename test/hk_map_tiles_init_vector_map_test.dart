import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/map_pmtiles_installer.dart';
import 'package:hk_transit_app/widgets/hk_map_tiles.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    HkMapTiles.useVectorMapOverrideForTesting = null;
    HkMapTiles.pmtilesInstallerOverrideForTesting = null;
    HkMapTiles.vectorLayerFactoryOverrideForTesting = null;
  });

  tearDown(() {
    HkMapTiles.useVectorMapOverrideForTesting = null;
    HkMapTiles.pmtilesInstallerOverrideForTesting = null;
    HkMapTiles.vectorLayerFactoryOverrideForTesting = null;
  });

  group('HkMapTiles engine selection characterization', () {
    test('resolveMapEngine selects vector only for exact "vector" string', () {
      expect(HkMapTiles.resolveMapEngine('vector'), 'vector');
      expect(HkMapTiles.resolveMapEngine('raster'), 'raster');
      expect(HkMapTiles.resolveMapEngine(''), 'raster');
      expect(HkMapTiles.resolveMapEngine('VECTOR'), 'raster');
      expect(HkMapTiles.resolveMapEngine('unknown'), 'raster');
    });

    test('useVectorMap defaults to vector and honors testing override', () {
      expect(HkMapTiles.mapEngine, 'vector');
      expect(HkMapTiles.useVectorMap, isTrue);

      HkMapTiles.useVectorMapOverrideForTesting = false;
      expect(HkMapTiles.useVectorMap, isFalse);

      HkMapTiles.useVectorMapOverrideForTesting = true;
      expect(HkMapTiles.useVectorMap, isTrue);
    });
  });

  group('HkMapTiles vector map init characterization', () {
    test('ensureVectorMapInstalled returns ready result from override', () async {
      var calls = 0;
      HkMapTiles.pmtilesInstallerOverrideForTesting = () async {
        calls++;
        return const MapPmTilesInstallResult.ready(
          filePath: '/fake/hong-kong.pmtiles',
          copied: false,
        );
      };

      final result = await HkMapTiles.ensureVectorMapInstalled();
      expect(calls, 1);
      expect(result.ok, isTrue);
      expect(result.filePath, '/fake/hong-kong.pmtiles');
    });

    test('ensureVectorMapInstalled returns failure result for fallback path', () async {
      HkMapTiles.pmtilesInstallerOverrideForTesting = () async {
        return const MapPmTilesInstallResult.failure('disk full');
      };

      final result = await HkMapTiles.ensureVectorMapInstalled();
      expect(result.ok, isFalse);
      expect(result.filePath, isNull);
    });

    test('openVectorLayer delegates to factory override with null provider', () async {
      String? receivedPath;
      const fakeLayer = SizedBox.shrink(key: ValueKey('char-vector-layer'));
      HkMapTiles.vectorLayerFactoryOverrideForTesting = (path) async {
        receivedPath = path;
        return fakeLayer;
      };

      final opened = await HkMapTiles.openVectorLayer(
        '/fake/hong-kong.pmtiles',
        labelLang: 'tc',
      );
      expect(receivedPath, '/fake/hong-kong.pmtiles');
      expect(opened.provider, isNull);
      expect(opened.layer, same(fakeLayer));
    });

    test('initVectorMap returns opened layer when installer succeeds', () async {
      const fakeLayer = SizedBox.shrink(key: ValueKey('init-vector-layer'));
      String? receivedPath;
      HkMapTiles.pmtilesInstallerOverrideForTesting = () async {
        return const MapPmTilesInstallResult.ready(
          filePath: '/fake/hong-kong.pmtiles',
          copied: false,
        );
      };
      HkMapTiles.vectorLayerFactoryOverrideForTesting = (path) async {
        receivedPath = path;
        return fakeLayer;
      };

      final opened = await HkMapTiles.initVectorMap(labelLang: 'tc');
      expect(opened, isNotNull);
      expect(receivedPath, '/fake/hong-kong.pmtiles');
      expect(opened!.provider, isNull);
      expect(opened.layer, same(fakeLayer));
    });

    test('initVectorMap returns null when installer fails', () async {
      var factoryCalls = 0;
      HkMapTiles.pmtilesInstallerOverrideForTesting = () async {
        return const MapPmTilesInstallResult.failure('disk full');
      };
      HkMapTiles.vectorLayerFactoryOverrideForTesting = (_) async {
        factoryCalls++;
        return const SizedBox.shrink();
      };

      final opened = await HkMapTiles.initVectorMap(labelLang: 'tc');
      expect(opened, isNull);
      expect(factoryCalls, 0);
    });

    test('initVectorMap returns null when installer or factory throws', () async {
      HkMapTiles.pmtilesInstallerOverrideForTesting = () async {
        throw StateError('boom');
      };

      final opened = await HkMapTiles.initVectorMap(labelLang: 'tc');
      expect(opened, isNull);
    });
  });
}
