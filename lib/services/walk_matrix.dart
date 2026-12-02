import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'remote_data_service.dart';
import 'transit_database.dart';

class _WalkMatrixData {
  final List<String> stops;
  final Map<String, List<List<int>>> places;

  const _WalkMatrixData({required this.stops, required this.places});
}

_WalkMatrixData _decodeWalkMatrixBytes(Uint8List compressed) {
  final raw = gzip.decode(compressed);
  final decoded = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
  final stopsRaw = decoded['stops'] as List<dynamic>;
  final stops = stopsRaw.map((e) => e.toString()).toList(growable: false);
  final placesRaw = decoded['places'] as Map<String, dynamic>;
  final places = <String, List<List<int>>>{};
  for (final entry in placesRaw.entries) {
    final list = entry.value as List<dynamic>;
    places[entry.key] = [
      for (final item in list)
        if (item is List && item.length >= 2)
          [(item[0] as num).toInt(), (item[1] as num).toInt()],
    ];
  }
  return _WalkMatrixData(stops: stops, places: places);
}

/// Offline OSM foot-routing distance lookup (`place <-> stop/MTR exit`),
/// loaded from `assets/walk_matrix.bin` (or OTA update via [RemoteDataService]).
class WalkMatrix {
  WalkMatrix._();

  static final WalkMatrix instance = WalkMatrix._();

  static const double _cellSizeDeg = 0.002; // ~220 m
  static const double defaultSnapMeters = 25.0;

  bool _loaded = false;
  bool get isLoaded => _loaded;
  Future<void>? _loadFuture;

  List<String> _stops = const [];
  Float64List _placeLat = Float64List(0);
  Float64List _placeLng = Float64List(0);
  List<List<(int stopRef, int meters)>> _placePairs = const [];
  Map<int, List<int>> _placeGrid = const {};
  Map<String, (double lat, double lng)> _exitCoords = const {};
  Map<String, (double lat, double lng)>? _stopOverrideForTest;

  int get placeCount => _placePairs.length;

  static int _cellKey(int gx, int gy) => (gx << 20) ^ (gy & 0xFFFFF);

  /// Validator for `RemoteDataService.registerBinaryValidator`.
  static String? validateMatrixBytes(Uint8List bytes) {
    if (bytes.isEmpty) return 'empty walk_matrix.bin';
    try {
      final raw = gzip.decode(bytes);
      final decoded = jsonDecode(utf8.decode(raw));
      if (decoded is! Map<String, dynamic>) {
        return 'walk_matrix root is not JSON object';
      }
      if (decoded['v'] != 1) {
        return 'walk_matrix unsupported v=${decoded['v']}';
      }
      final stops = decoded['stops'];
      final places = decoded['places'];
      if (stops is! List || stops.isEmpty) {
        return 'walk_matrix missing stops';
      }
      if (places is! Map || places.isEmpty) {
        return 'walk_matrix missing places';
      }
      return null;
    } catch (e) {
      return 'walk_matrix corrupt: $e';
    }
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    _loadFuture ??= _doLoad().whenComplete(() {
      if (!_loaded) _loadFuture = null;
    });
    return _loadFuture!;
  }

  Future<void> _doLoad() async {
    RemoteDataService.instance.registerBinaryValidator(
      'walk_matrix.bin',
      validateMatrixBytes,
    );
    try {
      final compressed = await RemoteDataService.instance.loadBytes(
        'walk_matrix.bin',
        bundledAssetPath: 'assets/walk_matrix.bin',
        validator: validateMatrixBytes,
      );
      final matrix = await compute(_decodeWalkMatrixBytes, compressed);

      final placesStr = await RemoteDataService.instance.loadString(
        'hk_places.json',
        bundledAssetPath: 'assets/hk_places.json',
      );
      final placesJson = jsonDecode(placesStr);
      final rawPlaces = placesJson is Map<String, dynamic>
          ? (placesJson['places'] as List<dynamic>? ?? const [])
          : (placesJson as List<dynamic>? ?? const []);
      final placeCoords = <String, (double lat, double lng)>{};
      for (final p in rawPlaces) {
        if (p is! Map<String, dynamic>) continue;
        final id = (p['id'] ?? '').toString().trim();
        final lat = (p['lat'] as num?)?.toDouble();
        final lng = (p['lng'] as num?)?.toDouble();
        if (id.isEmpty || lat == null || lng == null) continue;
        placeCoords.putIfAbsent(id, () => (lat, lng));
      }

      final exitCoords = <String, (double lat, double lng)>{};
      try {
        final exitsRaw = await rootBundle.loadString('assets/mtr_exits_official.json');
        final exitsJson = jsonDecode(exitsRaw) as Map<String, dynamic>;
        final bySta = exitsJson['exits'] as Map<String, dynamic>? ?? const {};
        for (final entry in bySta.entries) {
          final sta = entry.key;
          final list = entry.value as List<dynamic>? ?? const [];
          for (final ex in list) {
            if (ex is! Map<String, dynamic>) continue;
            final code = (ex['code'] ?? '').toString().trim();
            final lat = (ex['lat'] as num?)?.toDouble();
            final lng = (ex['lng'] as num?)?.toDouble();
            if (code.isEmpty || lat == null || lng == null) continue;
            exitCoords['MTR_EXIT_${sta}_$code'] = (lat, lng);
          }
        }
      } catch (_) {}

      _buildIndex(
        stops: matrix.stops,
        places: matrix.places,
        placeCoords: placeCoords,
        exitCoords: exitCoords,
      );
      _loaded = true;
    } catch (e) {
      debugPrint('[WalkMatrix] load skipped: $e');
    }
  }

  void _buildIndex({
    required List<String> stops,
    required Map<String, List<List<int>>> places,
    required Map<String, (double lat, double lng)> placeCoords,
    required Map<String, (double lat, double lng)> exitCoords,
  }) {
    final lats = <double>[];
    final lngs = <double>[];
    final pairsList = <List<(int stopRef, int meters)>>[];
    final grid = <int, List<int>>{};

    for (final entry in places.entries) {
      final coord = placeCoords[entry.key];
      if (coord == null || entry.value.isEmpty) continue;
      final idx = pairsList.length;
      lats.add(coord.$1);
      lngs.add(coord.$2);
      pairsList.add([
        for (final p in entry.value)
          if (p.length >= 2) (p[0], p[1]),
      ]);
      final gx = (coord.$1 / _cellSizeDeg).floor();
      final gy = (coord.$2 / _cellSizeDeg).floor();
      (grid[_cellKey(gx, gy)] ??= []).add(idx);
    }

    _stops = stops;
    _placeLat = Float64List.fromList(lats);
    _placeLng = Float64List.fromList(lngs);
    _placePairs = pairsList;
    _placeGrid = grid;
    _exitCoords = exitCoords;
  }

  (double lat, double lng)? _stopLatLng(String stopId) {
    final override = _stopOverrideForTest?[stopId];
    if (override != null) return override;
    if (stopId.startsWith('MTR_EXIT_')) {
      final exit = _exitCoords[stopId];
      if (exit != null) return exit;
    }
    final db = TransitDatabase.instance;
    if (db.isLoaded) {
      final sIdx = db.stopIdToIdx[stopId];
      if (sIdx != null) {
        final s = db.stops[sIdx];
        return (s.lat, s.lng);
      }
    }
    return null;
  }

  int? _lookupDirectional(
    double placeLat,
    double placeLng,
    double stopLat,
    double stopLng,
    double maxSnapMeters,
  ) {
    final gx = (placeLat / _cellSizeDeg).floor();
    final gy = (placeLng / _cellSizeDeg).floor();
    int? bestMeters;
    double bestSnapSum = double.infinity;

    for (int dx = -1; dx <= 1; dx++) {
      for (int dy = -1; dy <= 1; dy++) {
        final bucket = _placeGrid[_cellKey(gx + dx, gy + dy)];
        if (bucket == null) continue;
        for (final pIdx in bucket) {
          final dPlace = TransitDatabase.distanceMeters(
            placeLat,
            placeLng,
            _placeLat[pIdx],
            _placeLng[pIdx],
          );
          if (dPlace > maxSnapMeters) continue;

          for (final (stopRef, meters) in _placePairs[pIdx]) {
            if (stopRef < 0 || stopRef >= _stops.length) continue;
            final sCoord = _stopLatLng(_stops[stopRef]);
            if (sCoord == null) continue;
            final dStop = TransitDatabase.distanceMeters(
              stopLat,
              stopLng,
              sCoord.$1,
              sCoord.$2,
            );
            if (dStop <= maxSnapMeters) {
              final snapSum = dPlace + dStop;
              if (snapSum < bestSnapSum) {
                bestSnapSum = snapSum;
                bestMeters = meters;
              }
            }
          }
        }
      }
    }
    return bestMeters;
  }

  /// Looks up precomputed OSM walking distance (meters) between two endpoints
  /// when one endpoint is within [maxSnapMeters] (25 m) of a matrix place and
  /// the other endpoint is within [maxSnapMeters] of an associated stop/exit.
  /// Works symmetrically in either direction; returns `null` when unavailable.
  int? realWalkMeters(
    double fromLat,
    double fromLng,
    double toLat,
    double toLng, {
    double maxSnapMeters = defaultSnapMeters,
  }) {
    if (!_loaded || _placePairs.isEmpty) return null;
    final forward = _lookupDirectional(
      fromLat,
      fromLng,
      toLat,
      toLng,
      maxSnapMeters,
    );
    if (forward != null) return forward;
    return _lookupDirectional(
      toLat,
      toLng,
      fromLat,
      fromLng,
      maxSnapMeters,
    );
  }

  @visibleForTesting
  void loadForTesting({
    required List<String> stops,
    required Map<String, List<List<int>>> places,
    required Map<String, (double lat, double lng)> placeCoords,
    required Map<String, (double lat, double lng)> stopCoords,
  }) {
    _stopOverrideForTest = stopCoords;
    _buildIndex(
      stops: stops,
      places: places,
      placeCoords: placeCoords,
      exitCoords: const {},
    );
    _loaded = true;
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _loadFuture = null;
    _stops = const [];
    _placeLat = Float64List(0);
    _placeLng = Float64List(0);
    _placePairs = const [];
    _placeGrid = const {};
    _exitCoords = const {};
    _stopOverrideForTest = null;
  }
}
