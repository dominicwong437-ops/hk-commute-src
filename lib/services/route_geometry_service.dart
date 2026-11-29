import 'dart:convert';
import 'dart:io';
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
}
