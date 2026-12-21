import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/ped_route_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const String _samplePedRouteJson = '''
{
  "routes": {
    "features": [
      {
        "attributes": {
          "Total_Length": 420.5
        },
        "geometry": {
          "paths": [
            [
              [114.2090, 22.4130, 12.0],
              [114.2095, 22.4134, 14.0],
              [114.2102, 22.4140, 15.0]
            ]
          ]
        }
      }
    ]
  }
}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    PedRouteService.instance.resetForTesting();
  });

  test('parsePedRouteResponse parses recorded LandsD PedRoute JSON fixture',
      () {
    final pts = PedRouteService.parsePedRouteResponse(
      _samplePedRouteJson,
      shownMeters: 410,
    );
    expect(pts, isNotNull);
    expect(pts!.length, 3);
    expect(pts[0].latitude, closeTo(22.4130, 1e-6));
    expect(pts[0].longitude, closeTo(114.2090, 1e-6));
    expect(pts[2].latitude, closeTo(22.4140, 1e-6));
    expect(pts[2].longitude, closeTo(114.2102, 1e-6));
  });

  test('getWalkPolyline caches hits in memory and disk', () async {
    final tmpDir = await Directory.systemTemp.createTemp('ped_route_cache_');
    int httpCalls = 0;
    try {
      final client = MockClient((req) async {
        httpCalls++;
        expect(req.url.host, 'mapapi.hkmapservice.gov.hk');
        expect(
          req.url.queryParameters['travelMode'],
          PedRouteService.travelModeShortestPath,
        );
        expect(req.url.queryParameters['outSR'], '4326');
        return http.Response(_samplePedRouteJson, 200);
      });

      PedRouteService.instance.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
      );

      final first = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
      );
      expect(first, isNotNull);
      expect(first!.length, 3);
      expect(httpCalls, 1);

      // Second call hits memory cache (no HTTP).
      final second = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
      );
      expect(second, isNotNull);
      expect(httpCalls, 1);
    } finally {
      PedRouteService.instance.resetForTesting();
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  test('getWalkPolyline returns null silently on HTTP error or exception',
      () async {
    final tmpDir = await Directory.systemTemp.createTemp('ped_route_err_');
    try {
      final errClient = MockClient((_) async => http.Response('Server Error', 500));
      PedRouteService.instance.setTestOverrides(
        client: errClient,
        dirProvider: () async => tmpDir,
      );

      final res500 = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.3000,
        fromLng: 114.1700,
        toLat: 22.3010,
        toLng: 114.1710,
      );
      expect(res500, isNull);

      final throwClient = MockClient((_) async => throw Exception('offline'));
      PedRouteService.instance.setTestOverrides(
        client: throwClient,
        dirProvider: () async => tmpDir,
      );
      final resThrow = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.3020,
        fromLng: 114.1720,
        toLat: 22.3030,
        toLng: 114.1730,
      );
      expect(resThrow, isNull);
    } finally {
      PedRouteService.instance.resetForTesting();
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  test('negative cache skips retries within 10 min and retries after expiry',
      () async {
    final tmpDir = await Directory.systemTemp.createTemp('ped_route_neg_');
    var now = DateTime(2026, 12, 6, 12, 0, 0);
    int calls = 0;
    try {
      final client = MockClient((_) async {
        calls++;
        if (calls == 1) {
          return http.Response(
            '{"error":{"message":"Unable to complete operation."}}',
            200,
          );
        }
        return http.Response(_samplePedRouteJson, 200);
      });

      PedRouteService.instance.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
        clock: () => now,
      );

      final first = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
      );
      expect(first, isNull);
      expect(calls, 1);

      // Within 10 min: returns null without hitting HTTP.
      now = now.add(const Duration(minutes: 9));
      final second = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
      );
      expect(second, isNull);
      expect(calls, 1);

      // After 10 min: retries and succeeds.
      now = now.add(const Duration(minutes: 2));
      final third = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
      );
      expect(third, isNotNull);
      expect(calls, 2);
    } finally {
      PedRouteService.instance.resetForTesting();
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  test('retries transient 503/SocketException with backoff and succeeds',
      () async {
    final tmpDir = await Directory.systemTemp.createTemp('ped_route_retry_');
    final delays = <Duration>[];
    int calls = 0;
    try {
      final client = MockClient((_) async {
        calls++;
        if (calls == 1) return http.Response('rate limit', 503);
        if (calls == 2) throw const SocketException('reset');
        return http.Response(_samplePedRouteJson, 200);
      });

      PedRouteService.instance.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
        delay: (d) async => delays.add(d),
      );

      final res = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
      );
      expect(res, isNotNull);
      expect(res!.length, 3);
      expect(calls, 3);
      expect(delays, [
        const Duration(milliseconds: 250),
        const Duration(milliseconds: 500),
      ]);
    } finally {
      PedRouteService.instance.resetForTesting();
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  test('429 exhaustion does not populate negative cache', () async {
    final tmpDir = await Directory.systemTemp.createTemp('ped_route_429_');
    final delays = <Duration>[];
    int calls = 0;
    try {
      final client = MockClient((_) async {
        calls++;
        if (calls <= 3) return http.Response('too many requests', 429);
        return http.Response(_samplePedRouteJson, 200);
      });

      PedRouteService.instance.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
        delay: (d) async => delays.add(d),
      );

      final first = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
      );
      expect(first, isNull);
      expect(calls, 3);
      expect(delays.length, 2);

      // Immediate retry (without advancing clock) is NOT blocked by _negCache.
      final second = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
      );
      expect(second, isNotNull);
      expect(calls, 4);
    } finally {
      PedRouteService.instance.resetForTesting();
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  test('TimeoutException retries and does not populate negative cache',
      () async {
    final tmpDir = await Directory.systemTemp.createTemp('ped_route_to_');
    int calls = 0;
    try {
      final client = MockClient((_) async {
        calls++;
        if (calls <= 3) throw TimeoutException('timed out');
        return http.Response(_samplePedRouteJson, 200);
      });

      PedRouteService.instance.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
        delay: (_) async {},
      );

      final first = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
      );
      expect(first, isNull);
      expect(calls, 3);

      // Immediate retry succeeds because TimeoutException was not neg-cached.
      final second = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
      );
      expect(second, isNotNull);
      expect(calls, 4);
    } finally {
      PedRouteService.instance.resetForTesting();
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  String routeJsonWithLength(double totalLength) => '''
{
  "routes": {
    "features": [
      {
        "attributes": { "Total_Length": $totalLength },
        "geometry": {
          "paths": [
            [
              [114.2090, 22.4130, 12.0],
              [114.2095, 22.4134, 14.0],
              [114.2102, 22.4140, 15.0]
            ]
          ]
        }
      }
    ]
  }
}
''';

  test('isAnomalousRoute threshold boundaries', () {
    // shownMeters condition: apiLen > shownMeters*1.5 && (apiLen - shownMeters) > 120
    expect(
      PedRouteService.isAnomalousRoute(apiLen: 300, shownMeters: 200),
      isFalse, // exact 1.5x and diff 100
    );
    expect(
      PedRouteService.isAnomalousRoute(apiLen: 301, shownMeters: 200),
      isFalse, // > 1.5x but diff 101 <= 120
    );
    expect(
      PedRouteService.isAnomalousRoute(apiLen: 320, shownMeters: 200),
      isFalse, // diff == 120 (not > 120)
    );
    expect(
      PedRouteService.isAnomalousRoute(apiLen: 321, shownMeters: 200),
      isTrue, // > 1.5x AND diff 121 > 120
    );
    expect(
      PedRouteService.isAnomalousRoute(apiLen: 450, shownMeters: 300),
      isFalse, // exact 1.5x even though diff == 150 > 120
    );
    expect(
      PedRouteService.isAnomalousRoute(apiLen: 451, shownMeters: 300),
      isTrue, // > 1.5x AND diff 151 > 120
    );

    // straightM condition: straightM > 30 && apiLen > straightM*2.5 + 150
    expect(
      PedRouteService.isAnomalousRoute(apiLen: 1000, straightM: 30),
      isFalse, // straightM == 30 (not > 30)
    );
    expect(
      PedRouteService.isAnomalousRoute(apiLen: 400, straightM: 100),
      isFalse, // exact 100*2.5 + 150 == 400
    );
    expect(
      PedRouteService.isAnomalousRoute(apiLen: 401, straightM: 100),
      isTrue, // > 100*2.5 + 150
    );
  });

  test('legitimate hillside-like route just under thresholds is NOT rejected',
      () {
    // Example: 200m straight-line hillside walk with switchbacks -> 649m actual path
    // straightM*2.5 + 150 = 650m (649m is just under).
    // shownMeters = 440m -> 440*1.5 = 660m (649m is just under).
    final pts = PedRouteService.parsePedRouteResponse(
      routeJsonWithLength(649.0),
      shownMeters: 440,
      straightM: 200.0,
    );
    expect(pts, isNotNull);
    expect(pts!.length, 3);
  });

  test('anomalous mode 1 retries with travelMode 3 and succeeds', () async {
    final tmpDir = await Directory.systemTemp.createTemp('ped_route_detour3_');
    final modes = <String>[];
    try {
      final client = MockClient((req) async {
        final mode = req.url.queryParameters['travelMode']!;
        modes.add(mode);
        if (mode == '1') return http.Response(routeJsonWithLength(900), 200);
        return http.Response(routeJsonWithLength(250), 200);
      });

      PedRouteService.instance.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
      );

      final pts = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
        shownMeters: 200,
      );
      expect(pts, isNotNull);
      expect(modes, ['1', '3']);
    } finally {
      PedRouteService.instance.resetForTesting();
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  test('anomalous modes 1 and 3 retry with travelMode 5 and succeed', () async {
    final tmpDir = await Directory.systemTemp.createTemp('ped_route_detour5_');
    final modes = <String>[];
    try {
      final client = MockClient((req) async {
        final mode = req.url.queryParameters['travelMode']!;
        modes.add(mode);
        if (mode == '1' || mode == '3') {
          return http.Response(routeJsonWithLength(900), 200);
        }
        return http.Response(routeJsonWithLength(250), 200);
      });

      PedRouteService.instance.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
      );

      final pts = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
        shownMeters: 200,
      );
      expect(pts, isNotNull);
      expect(modes, ['1', '3', '5']);
    } finally {
      PedRouteService.instance.resetForTesting();
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  test('persistent anomaly across modes 1, 3, 5 returns null', () async {
    final tmpDir = await Directory.systemTemp.createTemp('ped_route_anom_all_');
    final modes = <String>[];
    try {
      final client = MockClient((req) async {
        modes.add(req.url.queryParameters['travelMode']!);
        return http.Response(routeJsonWithLength(1200), 200);
      });

      PedRouteService.instance.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
      );

      final pts = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
        shownMeters: 200,
      );
      expect(pts, isNull);
      expect(modes, ['1', '3', '5']);
    } finally {
      PedRouteService.instance.resetForTesting();
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  test('normal route untouched (single request with travelMode 1)', () async {
    final tmpDir = await Directory.systemTemp.createTemp('ped_route_normal_');
    final modes = <String>[];
    try {
      final client = MockClient((req) async {
        modes.add(req.url.queryParameters['travelMode']!);
        return http.Response(routeJsonWithLength(240), 200);
      });

      PedRouteService.instance.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
      );

      final pts = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
        shownMeters: 200,
      );
      expect(pts, isNotNull);
      expect(modes, ['1']);
    } finally {
      PedRouteService.instance.resetForTesting();
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  test('disk cache uses ped_route_cache_v2.json filename', () async {
    final tmpDir = await Directory.systemTemp.createTemp('ped_route_v2_');
    try {
      expect(PedRouteService.cacheFileName, 'ped_route_cache_v2.json');
      final client = MockClient((_) async {
        return http.Response(_samplePedRouteJson, 200);
      });

      PedRouteService.instance.setTestOverrides(
        client: client,
        dirProvider: () async => tmpDir,
      );

      final pts = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.4130,
        fromLng: 114.2090,
        toLat: 22.4140,
        toLng: 114.2102,
      );
      expect(pts, isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(File('${tmpDir.path}/ped_route_cache_v2.json').existsSync(), isTrue);
      expect(File('${tmpDir.path}/ped_route_cache_v1.json').existsSync(), isFalse);
    } finally {
      PedRouteService.instance.resetForTesting();
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });
}
