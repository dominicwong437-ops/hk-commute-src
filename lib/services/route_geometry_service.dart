import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart';
import '../models/transit_models.dart';

Map<String, List<LatLng>> _decodeRouteGeometries(Uint8List compressed) {
  final raw = utf8.decode(gzip.decode(compressed));
  final decoded = jsonDecode(raw);
  final map = <String, List<LatLng>>{};
  if (decoded is Map<String, dynamic>) {
    decoded.forEach((key, value) {
      if (value is List && value.length >= 2) {
        final pts = <LatLng>[];
        for (final pair in value) {
          if (pair is List && pair.length >= 2) {
            final lat = (pair[0] as num?)?.toDouble();
            final lng = (pair[1] as num?)?.toDouble();
            if (lat != null && lng != null) {
              pts.add(LatLng(lat, lng));
            }
          }
        }
        if (pts.length >= 2) {
          map[key] = pts;
        }
      }
    });
  }
  return map;
}

/// Loads pre-computed CSDI/OSRM road-following route geometries from
/// `assets/route_geometries.bin` (gzip-compressed JSON; `.bin` prevents
/// Android aapt2 from stripping/decompressing `.gz` extensions in APKs).
class RouteGeometryService {
  RouteGeometryService._();
  static final RouteGeometryService instance = RouteGeometryService._();

  Map<String, List<LatLng>>? _cache;
  final Map<String, List<LatLng>> _simplifiedCache = {};
  Future<void>? _loading;

  static String routeKey(DbRoute r) =>
      '${r.opCode}|${r.routeNo}|${r.bound}|${r.serviceType}|${r.gtfsId}';

  int get loadedRouteCount => _cache?.length ?? 0;

  Future<void> ensureLoaded() {
    if (_cache != null) return Future.value();
    _loading ??= _doLoad();
    return _loading!;
  }

  Future<void> _doLoad() async {
    try {
      final data = await rootBundle.load('assets/route_geometries.bin');
      final compressed = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      _cache = await compute(_decodeRouteGeometries, compressed);
    } catch (e) {
      debugPrint('RouteGeometryService failed to load route_geometries.bin: $e');
      _cache = {};
    }
  }

  /// Returns pre-computed road/rail/ferry geometry for [route], or `null` if unavailable.
  List<LatLng>? getGeometry(DbRoute route) {
    return _cache?[routeKey(route)];
  }

  /// Maps map zoom to one of 3 simplification buckets (0: overview, 1: mid, 2: detail).
  static int zoomBucketFor(double zoom) {
    if (zoom < 12.5) return 0;
    if (zoom < 15.0) return 1;
    return 2;
  }

  /// Approximate 1-pixel ground tolerance in meters at HK latitude (~22.3 deg)
  /// using `156543 * cos(lat) / 2^zoom`.
  static double toleranceMetersForBucket(int bucket, {double latDeg = 22.3}) {
    final repZoom = switch (bucket) {
      0 => 11.5,
      1 => 13.5,
      _ => 15.5,
    };
    return 156543.03392 * math.cos(latDeg * math.pi / 180.0) / math.pow(2.0, repZoom);
  }

  static double _perpDistanceMeters(
    LatLng p,
    LatLng a,
    LatLng b,
    double cosLat,
  ) {
    const metersPerDegLat = 111320.0;
    final metersPerDegLng = 111320.0 * cosLat;
    final px = (p.longitude - a.longitude) * metersPerDegLng;
    final py = (p.latitude - a.latitude) * metersPerDegLat;
    final bx = (b.longitude - a.longitude) * metersPerDegLng;
    final by = (b.latitude - a.latitude) * metersPerDegLat;
    final lenSq = bx * bx + by * by;
    if (lenSq <= 1e-9) {
      return math.sqrt(px * px + py * py);
    }
    final t = ((px * bx + py * by) / lenSq).clamp(0.0, 1.0);
    final dx = px - t * bx;
    final dy = py - t * by;
    return math.sqrt(dx * dx + dy * dy);
  }

  /// Douglas-Peucker polyline simplification keeping exact start/end and >=2 points.
  static List<LatLng> simplifyDouglasPeucker(
    List<LatLng> points,
    double toleranceMeters,
  ) {
    if (points.length <= 2 || toleranceMeters <= 0) {
      return points;
    }
    final keep = List<bool>.filled(points.length, false);
    keep[0] = true;
    keep[points.length - 1] = true;
    final cosLat = math.cos(points.first.latitude * math.pi / 180.0);

    final stack = <(int, int)>[(0, points.length - 1)];
    while (stack.isNotEmpty) {
      final (start, end) = stack.removeLast();
      if (end - start <= 1) continue;
      double maxDist = -1.0;
      int maxIdx = -1;
      final a = points[start];
      final b = points[end];
      for (var i = start + 1; i < end; i++) {
        final d = _perpDistanceMeters(points[i], a, b, cosLat);
        if (d > maxDist) {
          maxDist = d;
          maxIdx = i;
        }
      }
      if (maxDist > toleranceMeters && maxIdx != -1) {
        keep[maxIdx] = true;
        stack.add((start, maxIdx));
        stack.add((maxIdx, end));
      }
    }

    final result = <LatLng>[
      for (var i = 0; i < points.length; i++)
        if (keep[i]) points[i],
    ];
    return result.length >= 2 ? result : [points.first, points.last];
  }

  /// Lazily simplifies and caches geometry for ([route], [zoom]) across 3 zoom buckets.
  List<LatLng>? getSimplifiedGeometry(DbRoute route, {required double zoom}) {
    final raw = getGeometry(route);
    if (raw == null || raw.length <= 2) return raw;
    final bucket = zoomBucketFor(zoom);
    final cacheKey = '${routeKey(route)}|$bucket';
    return _simplifiedCache.putIfAbsent(cacheKey, () {
      final tol = toleranceMetersForBucket(bucket, latDeg: raw.first.latitude);
      return simplifyDouglasPeucker(raw, tol);
    });
  }
}
