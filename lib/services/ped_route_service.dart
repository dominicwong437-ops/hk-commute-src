import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';

/// Lazily fetches pedestrian street-network geometry from Lands Department
/// PedRoute NAServer (`mapapi.hkmapservice.gov.hk/PedRoute/NAServer/route/solve`,
/// travelMode 3, returnZ, outSR 4326) for displayed walk legs.
///
/// Attribution & Terms: DATA.GOV.HK / Lands Department CSDI Open Data requires
/// attribution (`地政總署 三維行人路網`, displayed in Settings -> 關於 / 資料來源
/// and map attribution badge `© Map from Lands Department`). Specific PedRoute
/// NAServer rate-limit / caching terms are not published in the repo; we keep
/// requests lazy, serialized (1 at a time), bounded to 200 cached pairs, and
/// negatively cache failures for 10 minutes.
class PedRouteService {
  PedRouteService._();
  static final PedRouteService instance = PedRouteService._();

  static const int maxCacheEntries = 200;
  static const int maxTransientRetries = 2;
  static const Duration initialBackoff = Duration(milliseconds: 250);
  static const Duration requestTimeout = Duration(seconds: 3);
  static const Duration negativeCacheTtl = Duration(minutes: 10);
  static const String cacheFileName = 'ped_route_cache_v2.json';
  static const String travelModeShortestPath = '1';
  static const List<String> _travelModes = [
    travelModeShortestPath,
    '3',
    '5',
  ];
  static const Distance _distance = Distance();
  static const String _endpoint =
      'https://mapapi.hkmapservice.gov.hk/PedRoute/NAServer/route/solve';

  final LinkedHashMap<String, List<LatLng>> _memCache = LinkedHashMap();
  final Map<String, DateTime> _negCache = {};
  Future<void> _serialQueue = Future<void>.value();
  http.Client? _injectedClient;
  Future<Directory> Function()? _dirProvider;
  DateTime Function() _clock = DateTime.now;
  Future<void> Function(Duration) _delay = Future<void>.delayed;
  bool _diskLoaded = false;

  @visibleForTesting
  void setTestOverrides({
    http.Client? client,
    Future<Directory> Function()? dirProvider,
    DateTime Function()? clock,
    Future<void> Function(Duration)? delay,
  }) {
    _injectedClient = client;
    _dirProvider = dirProvider;
    if (clock != null) _clock = clock;
    if (delay != null) _delay = delay;
  }

  @visibleForTesting
  void resetForTesting() {
    _memCache.clear();
    _negCache.clear();
    _serialQueue = Future<void>.value();
    _injectedClient = null;
    _dirProvider = null;
    _clock = DateTime.now;
    _delay = Future<void>.delayed;
    _diskLoaded = false;
  }

  static String cacheKey(
    double fromLat,
    double fromLng,
    double toLat,
    double toLng,
  ) {
    return '${fromLat.toStringAsFixed(5)},${fromLng.toStringAsFixed(5)}'
        '->${toLat.toStringAsFixed(5)},${toLng.toStringAsFixed(5)}';
  }

  Future<List<LatLng>?> getWalkPolyline({
    required double fromLat,
    required double fromLng,
    required double toLat,
    required double toLng,
    int? shownMeters,
  }) async {
    final key = cacheKey(fromLat, fromLng, toLat, toLng);
    final memHit = _memCache.remove(key);
    if (memHit != null) {
      _memCache[key] = memHit; // refresh LRU
      return memHit;
    }

    final negAt = _negCache[key];
    if (negAt != null) {
      if (_clock().difference(negAt) < negativeCacheTtl) {
        return null;
      }
      _negCache.remove(key);
    }

    await _ensureDiskLoaded();
    final diskHit = _memCache.remove(key);
    if (diskHit != null) {
      _memCache[key] = diskHit;
      return diskHit;
    }

    // Serialize network requests: 1 request at a time.
    final completer = Completer<List<LatLng>?>();
    _serialQueue = _serialQueue.then((_) async {
      try {
        final res = await _fetchFromApi(
          fromLat: fromLat,
          fromLng: fromLng,
          toLat: toLat,
          toLng: toLng,
          shownMeters: shownMeters,
        );
        if (res.pts != null && res.pts!.length >= 2) {
          _negCache.remove(key);
          _putCache(key, res.pts!);
          unawaited(_persistDiskCache());
        } else if (!res.isTransient) {
          _negCache[key] = _clock();
        }
        completer.complete(res.pts);
      } catch (_) {
        _negCache[key] = _clock();
        completer.complete(null);
      }
    });
    return completer.future;
  }

  void _putCache(String key, List<LatLng> pts) {
    _memCache.remove(key);
    _memCache[key] = pts;
    while (_memCache.length > maxCacheEntries) {
      _memCache.remove(_memCache.keys.first);
    }
  }

  @visibleForTesting
  static bool isAnomalousRoute({
    required double apiLen,
    int? shownMeters,
    double straightM = 0,
  }) {
    if (shownMeters != null &&
        apiLen > shownMeters * 1.5 &&
        (apiLen - shownMeters) > 120) {
      return true;
    }
    if (straightM > 30 && apiLen > straightM * 2.5 + 150) {
      return true;
    }
    return false;
  }

  Future<({List<LatLng>? pts, bool isTransient})> _fetchFromApi({
    required double fromLat,
    required double fromLng,
    required double toLat,
    required double toLng,
    int? shownMeters,
  }) async {
    final straightM = _distance.as(
      LengthUnit.Meter,
      LatLng(fromLat, fromLng),
      LatLng(toLat, toLng),
    );

    final client = _injectedClient ?? http.Client();
    final ownClient = _injectedClient == null;
    try {
      for (final travelMode in _travelModes) {
        final uri = Uri.parse(_endpoint).replace(
          queryParameters: {
            'stops': '$fromLng,$fromLat;$toLng,$toLat',
            'travelMode': travelMode,
            'returnZ': 'true',
            'outSR': '4326',
            'f': 'json',
          },
        );

        String? body;
        bool isTransient = false;
        for (int attempt = 0; attempt <= maxTransientRetries; attempt++) {
          if (attempt > 0) {
            await _delay(initialBackoff * (1 << (attempt - 1)));
          }
          try {
            final resp = await client.get(uri).timeout(requestTimeout);
            if (resp.statusCode == 429 || resp.statusCode >= 500) {
              if (attempt < maxTransientRetries) continue;
              isTransient = true;
              break;
            }
            if (resp.statusCode != 200) {
              return (pts: null, isTransient: false);
            }
            body = resp.body;
            break;
          } on TimeoutException {
            if (attempt < maxTransientRetries) continue;
            isTransient = true;
            break;
          } on SocketException {
            if (attempt < maxTransientRetries) continue;
            isTransient = true;
            break;
          } on HttpException {
            if (attempt < maxTransientRetries) continue;
            isTransient = true;
            break;
          } on http.ClientException {
            if (attempt < maxTransientRetries) continue;
            isTransient = true;
            break;
          } catch (_) {
            return (pts: null, isTransient: false);
          }
        }

        if (isTransient) {
          return (pts: null, isTransient: true);
        }
        if (body == null) {
          return (pts: null, isTransient: false);
        }

        final parsed = _parsePedRouteWithLength(body);
        if (parsed.pts == null) {
          return (pts: null, isTransient: false);
        }
        if (parsed.totalLength != null &&
            isAnomalousRoute(
              apiLen: parsed.totalLength!,
              shownMeters: shownMeters,
              straightM: straightM,
            )) {
          debugPrint(
            '[PedRouteService] Anomalous detour on travelMode $travelMode: '
            'apiLen=${parsed.totalLength!.round()}m, '
            'shown=${shownMeters}m, straight=${straightM.round()}m',
          );
          continue;
        }
        return (pts: parsed.pts, isTransient: false);
      }
      return (pts: null, isTransient: false);
    } finally {
      if (ownClient) client.close();
    }
  }

  static ({List<LatLng>? pts, double? totalLength}) _parsePedRouteWithLength(
    String jsonBody,
  ) {
    try {
      final decoded = jsonDecode(jsonBody);
      if (decoded is! Map<String, dynamic>) {
        return (pts: null, totalLength: null);
      }
      final routes = decoded['routes'];
      if (routes is! Map<String, dynamic>) {
        return (pts: null, totalLength: null);
      }
      final features = routes['features'];
      if (features is! List || features.isEmpty) {
        return (pts: null, totalLength: null);
      }
      final first = features.first;
      if (first is! Map<String, dynamic>) {
        return (pts: null, totalLength: null);
      }

      double? totalLength;
      final attrs = first['attributes'];
      if (attrs is Map<String, dynamic>) {
        totalLength = (attrs['Total_Length'] as num?)?.toDouble();
      }

      final geometry = first['geometry'];
      if (geometry is! Map<String, dynamic>) {
        return (pts: null, totalLength: totalLength);
      }
      final paths = geometry['paths'];
      if (paths is! List || paths.isEmpty) {
        return (pts: null, totalLength: totalLength);
      }

      final result = <LatLng>[];
      for (final path in paths) {
        if (path is! List) continue;
        for (final coord in path) {
          if (coord is! List || coord.length < 2) continue;
          final lng = (coord[0] as num?)?.toDouble();
          final lat = (coord[1] as num?)?.toDouble();
          if (lat == null || lng == null) continue;
          result.add(LatLng(lat, lng));
        }
      }
      return (
        pts: result.length >= 2 ? result : null,
        totalLength: totalLength,
      );
    } catch (_) {
      return (pts: null, totalLength: null);
    }
  }

  @visibleForTesting
  static List<LatLng>? parsePedRouteResponse(
    String jsonBody, {
    int? shownMeters,
    double straightM = 0,
  }) {
    final parsed = _parsePedRouteWithLength(jsonBody);
    if (parsed.pts == null) return null;
    if (parsed.totalLength != null &&
        isAnomalousRoute(
          apiLen: parsed.totalLength!,
          shownMeters: shownMeters,
          straightM: straightM,
        )) {
      return null;
    }
    return parsed.pts;
  }

  Future<File?> _cacheFile() async {
    try {
      final dir = _dirProvider != null
          ? await _dirProvider!()
          : await getApplicationSupportDirectory();
      return File('${dir.path}/$cacheFileName');
    } catch (_) {
      return null;
    }
  }

  Future<void> _ensureDiskLoaded() async {
    if (_diskLoaded) return;
    _diskLoaded = true;
    try {
      final file = await _cacheFile();
      if (file == null || !await file.exists()) return;
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      for (final entry in decoded.entries) {
        final list = entry.value;
        if (list is! List) continue;
        final pts = <LatLng>[];
        for (final p in list) {
          if (p is List && p.length >= 2) {
            final lat = (p[0] as num?)?.toDouble();
            final lng = (p[1] as num?)?.toDouble();
            if (lat != null && lng != null) {
              pts.add(LatLng(lat, lng));
            }
          }
        }
        if (pts.length >= 2) {
          _putCache(entry.key, pts);
        }
      }
    } catch (_) {
      // Ignore corrupt disk cache.
    }
  }

  Future<void> _persistDiskCache() async {
    try {
      final file = await _cacheFile();
      if (file == null) return;
      final payload = <String, List<List<double>>>{
        for (final e in _memCache.entries)
          e.key: [
            for (final p in e.value) [p.latitude, p.longitude],
          ],
      };
      await file.writeAsString(jsonEncode(payload));
    } catch (_) {
      // Ignore disk write errors.
    }
  }
}
