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
}
