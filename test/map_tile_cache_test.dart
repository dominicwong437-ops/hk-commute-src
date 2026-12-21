import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/widgets/hk_map_tiles.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugSharedTileProvider.resetForTesting();
  });

  test('tile cache hits memory and disk without extra network requests',
      () async {
    final tmpDir = await Directory.systemTemp.createTemp('tile_cache_hit_');
    int httpCalls = 0;
    final tileBytes = Uint8List.fromList(List<int>.filled(64, 42));
    try {
      final client = MockClient((_) async {
        httpCalls++;
        return http.Response.bytes(tileBytes, 200);
      });
      debugSharedTileProvider.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
      );

      const url =
          'https://mapapi.hkmapservice.gov.hk/gs/api/v1.0.0/xyz/basemap/WGS84/15/26776/14301.png';
      final first = await debugSharedTileProvider.fetchBytes(url);
      expect(first, equals(tileBytes));
      expect(httpCalls, 1);

      // Memory hit
      final memHit = await debugSharedTileProvider.fetchBytes(url);
      expect(memHit, equals(tileBytes));
      expect(httpCalls, 1);

      // Disk hit (clear memory first)
      debugSharedTileProvider.clearMemoryForTesting();
      final diskHit = await debugSharedTileProvider.fetchBytes(url);
      expect(diskHit, equals(tileBytes));
      expect(httpCalls, 1);
    } finally {
      debugSharedTileProvider.resetForTesting();
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    }
  });

  test('tile cache evicts oldest files when exceeding disk cap and expires TTL',
      () async {
    final tmpDir = await Directory.systemTemp.createTemp('tile_cache_evict_');
    var now = DateTime(2026, 12, 6, 12, 0, 0);
    int httpCalls = 0;
    final tileBytes = Uint8List.fromList(List<int>.filled(100, 7));
    try {
      final client = MockClient((_) async {
        httpCalls++;
        return http.Response.bytes(tileBytes, 200);
      });
      debugSharedTileProvider.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
        clock: () => now,
        maxDiskBytes: 150, // fits 1 tile (100B), evicts oldest on 2nd tile
        tileTtl: const Duration(days: 7),
      );

      const url1 = 'https://example.com/tile/1.png';
      const url2 = 'https://example.com/tile/2.png';

      await debugSharedTileProvider.fetchBytes(url1);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await debugSharedTileProvider.fetchBytes(url2);
      expect(httpCalls, 2);

      // Disk cache should have evicted url1 so only 1 file (<= 150B) remains.
      final cacheSubdir = Directory('${tmpDir.path}/map_tiles_v1');
      final remaining = await cacheSubdir.list().toList();
      expect(remaining.length, 1);

      // Advance clock past 7-day TTL -> disk entry expires and re-fetches.
      (remaining.first as File).setLastModifiedSync(now);
      debugSharedTileProvider.clearMemoryForTesting();
      now = now.add(const Duration(days: 8));
      await debugSharedTileProvider.fetchBytes(url2);
      expect(httpCalls, 3);
    } finally {
      debugSharedTileProvider.resetForTesting();
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    }
  });

  test('sends User-Agent header with userAgentPackageName', () async {
    final tmpDir = await Directory.systemTemp.createTemp('tile_ua_');
    String? seenUa;
    final tileBytes = Uint8List.fromList(List<int>.filled(32, 9));
    try {
      final client = MockClient((req) async {
        seenUa = req.headers['User-Agent'] ?? req.headers['user-agent'];
        return http.Response.bytes(tileBytes, 200);
      });
      debugSharedTileProvider.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
      );

      final res = await debugSharedTileProvider.fetchBytes(
        'https://mapapi.hkmapservice.gov.hk/gs/api/v1.0.0/xyz/basemap/WGS84/14/13388/7149.png',
        userAgentPackageName: 'com.hktransit.hk_transit_app',
      );
      expect(res, equals(tileBytes));
      expect(seenUa, 'flutter_map (com.hktransit.hk_transit_app)');
    } finally {
      debugSharedTileProvider.resetForTesting();
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    }
  });

  test('HTTP 204 returns null and does not write to memory or disk cache',
      () async {
    final tmpDir = await Directory.systemTemp.createTemp('tile_204_');
    int httpCalls = 0;
    try {
      final client = MockClient((_) async {
        httpCalls++;
        return http.Response('', 204);
      });
      debugSharedTileProvider.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
      );

      const url =
          'https://mapapi.hkmapservice.gov.hk/gs/api/v1.0.0/xyz/basemap/WGS84/14/13388/7149.png';
      final first = await debugSharedTileProvider.fetchBytes(url);
      expect(first, isNull);
      expect(httpCalls, 1);

      final second = await debugSharedTileProvider.fetchBytes(url);
      expect(second, isNull);
      expect(httpCalls, 2);

      final cacheSubdir = Directory('${tmpDir.path}/map_tiles_v1');
      if (await cacheSubdir.exists()) {
        expect(await cacheSubdir.list().toList(), isEmpty);
      }
    } finally {
      debugSharedTileProvider.resetForTesting();
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    }
  });

  test('LandsD raster fallback URLs use hkmapservice host and uppercase WGS84',
      () {
    for (final url in [
      HkMapTiles.landsBasemapUrl,
      HkMapTiles.landsLabelTcUrl,
      HkMapTiles.landsLabelEnUrl,
    ]) {
      expect(url, contains('mapapi.hkmapservice.gov.hk'));
      expect(url, contains('/WGS84/'));
      expect(url, isNot(contains('geodata.gov.hk')));
      expect(url, isNot(contains('/wgs84/')));
    }
  });
}
