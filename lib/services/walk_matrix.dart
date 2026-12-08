import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'remote_data_service.dart';
import 'transit_database.dart';

class _WalkMatrixData {
  final List<String> stops;
  final Map<String, List<List<int>>> places;

  /// Additive (v1-compatible) coordinates for `mtr:<code>` / `exit:<id>` origins.
  final Map<String, (double lat, double lng)> origins;

  /// Additive (v1-compatible) symmetric `stopIdx <-> stopIdx` pairs `[s1, s2, meters]` (JSON fallback).
  final List<List<int>> stopPairs;

  /// WMB2 binary-section pre-packed stop pairs (sorted Int32 keys + Uint16 metres).
  final Int32List stopPairKeys;
  final Uint16List stopPairMeters;
  final Uint8List stopHasPair;

  _WalkMatrixData({
    required this.stops,
    required this.places,
    this.origins = const {},
    this.stopPairs = const [],
    Int32List? stopPairKeys,
    Uint16List? stopPairMeters,
    Uint8List? stopHasPair,
  })  : stopPairKeys = stopPairKeys ?? Int32List(0),
        stopPairMeters = stopPairMeters ?? Uint16List(0),
        stopHasPair = stopHasPair ?? Uint8List(0);
}

_WalkMatrixData _decodeWalkMatrixBytes(Uint8List compressed) {
  final rawList = gzip.decode(compressed);
  final raw = rawList is Uint8List ? rawList : Uint8List.fromList(rawList);
  final isWmb2 = raw.length >= 12 &&
      raw[0] == 0x57 &&
      raw[1] == 0x4D &&
      raw[2] == 0x42 &&
      raw[3] == 0x32; // "WMB2"

  final Map<String, dynamic> decoded;
  Int32List binKeys = Int32List(0);
  Uint16List binMeters = Uint16List(0);
  if (isWmb2) {
    final bd = ByteData.sublistView(raw);
    final jsonLen = bd.getUint32(4, Endian.little);
    final jsonEnd = 8 + jsonLen;
    decoded = jsonDecode(utf8.decode(Uint8List.sublistView(raw, 8, jsonEnd)))
        as Map<String, dynamic>;
    final pairCount = bd.getUint32(jsonEnd, Endian.little);
    final keysStart = jsonEnd + 4;
    final metersStart = keysStart + pairCount * 4;
    binKeys = Int32List(pairCount);
    for (int i = 0; i < pairCount; i++) {
      binKeys[i] = bd.getInt32(keysStart + i * 4, Endian.little);
    }
    binMeters = Uint16List(pairCount);
    for (int i = 0; i < pairCount; i++) {
      binMeters[i] = bd.getUint16(metersStart + i * 2, Endian.little);
    }
  } else {
    decoded = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
  }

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
  final origins = <String, (double lat, double lng)>{};
  final originsRaw = decoded['origins'];
  if (originsRaw is Map<String, dynamic>) {
    for (final entry in originsRaw.entries) {
      final v = entry.value;
      if (v is List && v.length >= 2 && v[0] is num && v[1] is num) {
        origins[entry.key] = ((v[0] as num).toDouble(), (v[1] as num).toDouble());
      }
    }
  }

  if (isWmb2) {
    final hasPair = Uint8List(stops.length);
    for (int i = 0; i < binKeys.length; i++) {
      final k = binKeys[i];
      final lo = k >> 15;
      final hi = k & 0x7FFF;
      if (lo >= 0 && lo < hasPair.length) hasPair[lo] = 1;
      if (hi >= 0 && hi < hasPair.length) hasPair[hi] = 1;
    }
    return _WalkMatrixData(
      stops: stops,
      places: places,
      origins: origins,
      stopPairKeys: binKeys,
      stopPairMeters: binMeters,
      stopHasPair: hasPair,
    );
  }

  final stopPairs = <List<int>>[];
  final stopPairsRaw = decoded['stopPairs'];
  if (stopPairsRaw is List) {
    for (final item in stopPairsRaw) {
      if (item is List && item.length >= 3) {
        stopPairs.add([
          (item[0] as num).toInt(),
          (item[1] as num).toInt(),
          (item[2] as num).toInt(),
        ]);
      }
    }
  }
  return _WalkMatrixData(
    stops: stops,
    places: places,
    origins: origins,
    stopPairs: stopPairs,
  );
}

/// Offline OSM foot-routing distance lookup (`place <-> stop/MTR exit`, plus
/// MTR station / exit origins keyed `mtr:<code>` / `exit:<id>`),
/// loaded from `assets/walk_matrix.bin` (or OTA update via [RemoteDataService]).
class WalkMatrix {
  WalkMatrix._();

  static final WalkMatrix instance = WalkMatrix._();

  static const double _cellSizeDeg = 0.002; // ~220 m
  static const double defaultSnapMeters = 25.0;
  static const double defaultStopSnapMeters = 15.0;

  /// Straight-line radius around a station/exit origin inside which every stop
  /// is expected to have a matrix pair (see `tools/build_walk_matrix.py`).
  static const double stationCoverageMeters = 1000.0;

  static bool _isStationOriginKey(String key) =>
      key.startsWith('mtr:') || key.startsWith('exit:');

  bool _loaded = false;
  bool get isLoaded => _loaded;
  Future<void>? _loadFuture;

  List<String> _stops = const [];
  Float64List _placeLat = Float64List(0);
  Float64List _placeLng = Float64List(0);
  List<bool> _isStationOrigin = const [];
  bool _hasStationOrigins = false;
  List<List<(int stopRef, int meters)>> _placePairs = const [];
  Map<int, List<int>> _placeGrid = const {};
  Int32List _stopPairKeys = Int32List(0);
  Uint16List _stopPairMeters = Uint16List(0);
  Uint8List _stopHasPair = Uint8List(0);
  Map<int, List<int>>? _stopGrid;
  Map<String, (double lat, double lng)> _exitCoords = const {};
  Map<String, (double lat, double lng)>? _stopOverrideForTest;

  int get placeCount => _placePairs.length;

  static int _cellKey(int gx, int gy) => (gx << 20) ^ (gy & 0xFFFFF);

  /// Validator for `RemoteDataService.registerBinaryValidator`.
  static String? validateMatrixBytes(Uint8List bytes) {
    if (bytes.isEmpty) return 'empty walk_matrix.bin';
    try {
      final rawList = gzip.decode(bytes);
      final raw = rawList is Uint8List ? rawList : Uint8List.fromList(rawList);
      final isWmb2 = raw.length >= 12 &&
          raw[0] == 0x57 &&
          raw[1] == 0x4D &&
          raw[2] == 0x42 &&
          raw[3] == 0x32;
      final dynamic decoded;
      if (isWmb2) {
        final bd = ByteData.sublistView(raw);
        final jsonLen = bd.getUint32(4, Endian.little);
        if (8 + jsonLen + 4 > raw.length) {
          return 'walk_matrix WMB2 truncated json';
        }
        final pairCount = bd.getUint32(8 + jsonLen, Endian.little);
        if (8 + jsonLen + 4 + pairCount * 6 > raw.length) {
          return 'walk_matrix WMB2 truncated stopPairs';
        }
        decoded = jsonDecode(utf8.decode(Uint8List.sublistView(raw, 8, 8 + jsonLen)));
      } else {
        decoded = jsonDecode(utf8.decode(raw));
      }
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
      placeCoords.addAll(matrix.origins);
      for (final p in rawPlaces) {
        if (p is! Map<String, dynamic>) continue;
        final id = (p['id'] ?? '').toString().trim();
        final lat = (p['lat'] as num?)?.toDouble();
        final lng = (p['lng'] as num?)?.toDouble();
        if (id.isEmpty || lat == null || lng == null) continue;
        placeCoords.putIfAbsent(id, () => (lat, lng));
      }

      try {
        final cuhkRaw = await rootBundle.loadString('assets/cuhk_entrances.json');
        final cuhkList = jsonDecode(cuhkRaw) as List<dynamic>? ?? const [];
        for (final e in cuhkList) {
          if (e is! Map<String, dynamic>) continue;
          final id = (e['id'] ?? '').toString().trim();
          final lat = (e['lat'] as num?)?.toDouble();
          final lng = (e['lng'] as num?)?.toDouble();
          if (id.isNotEmpty && lat != null && lng != null) {
            placeCoords.putIfAbsent(id, () => (lat, lng));
          }
        }
      } catch (e) {
        debugPrint('[WalkMatrix] cuhk_entrances.json load failed: $e');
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
        stopPairs: matrix.stopPairs,
        prepackedKeys: matrix.stopPairKeys,
        prepackedMeters: matrix.stopPairMeters,
        prepackedHasPair: matrix.stopHasPair,
      );
      _loaded = true;
      _generation++;
    } catch (e) {
      debugPrint('[WalkMatrix] load skipped: $e');
    }
  }

  void _buildIndex({
    required List<String> stops,
    required Map<String, List<List<int>>> places,
    required Map<String, (double lat, double lng)> placeCoords,
    required Map<String, (double lat, double lng)> exitCoords,
    List<List<int>> stopPairs = const [],
    Int32List? prepackedKeys,
    Uint16List? prepackedMeters,
    Uint8List? prepackedHasPair,
  }) {
    final lats = <double>[];
    final lngs = <double>[];
    final pairsList = <List<(int stopRef, int meters)>>[];
    final stationFlags = <bool>[];
    final grid = <int, List<int>>{};

    for (final entry in places.entries) {
      final coord = placeCoords[entry.key];
      if (coord == null || entry.value.isEmpty) continue;
      final idx = pairsList.length;
      lats.add(coord.$1);
      lngs.add(coord.$2);
      stationFlags.add(_isStationOriginKey(entry.key));
      pairsList.add([
        for (final p in entry.value)
          if (p.length >= 2) (p[0], p[1]),
      ]);
      final gx = (coord.$1 / _cellSizeDeg).floor();
      final gy = (coord.$2 / _cellSizeDeg).floor();
      (grid[_cellKey(gx, gy)] ??= []).add(idx);
    }

    final Int32List pairKeys;
    final Uint16List pairMeters;
    final Uint8List hasPair;
    if (prepackedKeys != null &&
        prepackedKeys.isNotEmpty &&
        prepackedMeters != null &&
        prepackedHasPair != null) {
      pairKeys = prepackedKeys;
      pairMeters = prepackedMeters;
      hasPair = prepackedHasPair;
    } else {
      final validPairs = <({int key, int meters})>[];
      hasPair = Uint8List(stops.length);
      for (final sp in stopPairs) {
        if (sp.length < 3) continue;
        final a = sp[0], b = sp[1], m = sp[2];
        if (a < 0 || b < 0 || a >= stops.length || b >= stops.length || a == b) {
          continue;
        }
        final lo = a < b ? a : b;
        final hi = a < b ? b : a;
        validPairs.add((key: (lo << 15) | hi, meters: m.clamp(0, 65535)));
        hasPair[lo] = 1;
        hasPair[hi] = 1;
      }
      validPairs.sort((x, y) => x.key.compareTo(y.key));
      pairKeys = Int32List(validPairs.length);
      pairMeters = Uint16List(validPairs.length);
      for (int i = 0; i < validPairs.length; i++) {
        pairKeys[i] = validPairs[i].key;
        pairMeters[i] = validPairs[i].meters;
      }
    }

    _stops = stops;
    _placeLat = Float64List.fromList(lats);
    _placeLng = Float64List.fromList(lngs);
    _isStationOrigin = stationFlags;
    _hasStationOrigins = stationFlags.contains(true);
    _placePairs = pairsList;
    _placeGrid = grid;
    _stopPairKeys = pairKeys;
    _stopPairMeters = pairMeters;
    _stopHasPair = hasPair;
    _stopGrid = null;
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
    double maxSnapMeters, {
    bool stationOrigins = false,
  }) {
    final gx = (placeLat / _cellSizeDeg).floor();
    final gy = (placeLng / _cellSizeDeg).floor();
    int? bestMeters;
    double bestSnapSum = double.infinity;

    for (int dx = -1; dx <= 1; dx++) {
      for (int dy = -1; dy <= 1; dy++) {
        final bucket = _placeGrid[_cellKey(gx + dx, gy + dy)];
        if (bucket == null) continue;
        for (final pIdx in bucket) {
          if (_isStationOrigin[pIdx] != stationOrigins) continue;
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
    if (!_loaded || (_placePairs.isEmpty && _stopPairKeys.isEmpty)) return null;
    final forward = _lookupDirectional(
      fromLat,
      fromLng,
      toLat,
      toLng,
      maxSnapMeters,
    );
    if (forward != null) return forward;
    final reverse = _lookupDirectional(
      toLat,
      toLng,
      fromLat,
      fromLng,
      maxSnapMeters,
    );
    if (reverse != null) return reverse;
    // hk_places pairs always win; station/exit origins are only a fallback so
    // existing place lookups return exactly the same meters as before.
    final stationForward = _lookupDirectional(
      fromLat,
      fromLng,
      toLat,
      toLng,
      maxSnapMeters,
      stationOrigins: true,
    );
    if (stationForward != null) return stationForward;
    final stationReverse = _lookupDirectional(
      toLat,
      toLng,
      fromLat,
      fromLng,
      maxSnapMeters,
      stationOrigins: true,
    );
    if (stationReverse != null) return stationReverse;
    return _lookupStopPair(fromLat, fromLng, toLat, toLng);
  }

  Map<int, List<int>> _getOrBuildStopGrid() {
    final existing = _stopGrid;
    if (existing != null && existing.isNotEmpty) return existing;
    final grid = <int, List<int>>{};
    for (int i = 0; i < _stops.length; i++) {
      if (i >= _stopHasPair.length || _stopHasPair[i] == 0) continue;
      final c = _stopLatLng(_stops[i]);
      if (c == null) continue;
      final gx = (c.$1 / _cellSizeDeg).floor();
      final gy = (c.$2 / _cellSizeDeg).floor();
      (grid[_cellKey(gx, gy)] ??= []).add(i);
    }
    if (grid.isNotEmpty) _stopGrid = grid;
    return grid;
  }

  int? _nearestStopIdx(
    double lat,
    double lng,
    double maxSnapMeters,
    Map<int, List<int>> grid,
  ) {
    final gx = (lat / _cellSizeDeg).floor();
    final gy = (lng / _cellSizeDeg).floor();
    int? bestIdx;
    double bestDist = double.infinity;
    for (int dx = -1; dx <= 1; dx++) {
      for (int dy = -1; dy <= 1; dy++) {
        final bucket = grid[_cellKey(gx + dx, gy + dy)];
        if (bucket == null) continue;
        for (final sIdx in bucket) {
          final c = _stopLatLng(_stops[sIdx]);
          if (c == null) continue;
          final d = TransitDatabase.distanceMeters(lat, lng, c.$1, c.$2);
          if (d <= maxSnapMeters && d < bestDist) {
            bestDist = d;
            bestIdx = sIdx;
          }
        }
      }
    }
    return bestIdx;
  }

  int? _lookupStopPair(
    double fromLat,
    double fromLng,
    double toLat,
    double toLng, {
    double maxStopSnapMeters = defaultStopSnapMeters,
  }) {
    if (_stopPairKeys.isEmpty) return null;
    final grid = _getOrBuildStopGrid();
    if (grid.isEmpty) return null;
    final s1 = _nearestStopIdx(fromLat, fromLng, maxStopSnapMeters, grid);
    if (s1 == null) return null;
    final s2 = _nearestStopIdx(toLat, toLng, maxStopSnapMeters, grid);
    if (s2 == null || s1 == s2) return null;
    final lo = s1 < s2 ? s1 : s2;
    final hi = s1 < s2 ? s2 : s1;
    final target = (lo << 15) | hi;
    int low = 0;
    int high = _stopPairKeys.length - 1;
    while (low <= high) {
      final mid = (low + high) >>> 1;
      final k = _stopPairKeys[mid];
      if (k < target) {
        low = mid + 1;
      } else if (k > target) {
        high = mid - 1;
      } else {
        return _stopPairMeters[mid];
      }
    }
    return null;
  }

  bool _nearStationOrigin(double lat, double lng, double snapMeters) {
    final gx = (lat / _cellSizeDeg).floor();
    final gy = (lng / _cellSizeDeg).floor();
    for (int dx = -1; dx <= 1; dx++) {
      for (int dy = -1; dy <= 1; dy++) {
        final bucket = _placeGrid[_cellKey(gx + dx, gy + dy)];
        if (bucket == null) continue;
        for (final pIdx in bucket) {
          if (!_isStationOrigin[pIdx]) continue;
          if (TransitDatabase.distanceMeters(
                lat,
                lng,
                _placeLat[pIdx],
                _placeLng[pIdx],
              ) <=
              snapMeters) {
            return true;
          }
        }
      }
    }
    return false;
  }

  bool _isStopPoint(double lat, double lng, double snapMeters) {
    final override = _stopOverrideForTest;
    if (override != null) {
      return override.values.any(
        (c) => TransitDatabase.distanceMeters(lat, lng, c.$1, c.$2) <= snapMeters,
      );
    }
    final db = TransitDatabase.instance;
    return db.isLoaded && db.findNearbyStops(lat, lng, snapMeters).isNotEmpty;
  }

  /// True when one endpoint is a loaded station/exit origin and the other is a
  /// transit stop within [stationCoverageMeters] straight-line, yet the matrix
  /// holds no pair for it (unreachable / road ratio / road cap in the build).
  /// Callers treat such walks as unverified. Always false when the loaded
  /// matrix has no station/exit origins (pre-regeneration bins).
  bool hasStationOriginGap(
    double fromLat,
    double fromLng,
    double toLat,
    double toLng, {
    double maxSnapMeters = defaultSnapMeters,
  }) {
    if (!_loaded || !_hasStationOrigins) return false;
    final straight =
        TransitDatabase.distanceMeters(fromLat, fromLng, toLat, toLng);
    if (straight > stationCoverageMeters) return false;
    if (_nearStationOrigin(fromLat, fromLng, maxSnapMeters) &&
        _isStopPoint(toLat, toLng, maxSnapMeters)) {
      return true;
    }
    return _nearStationOrigin(toLat, toLng, maxSnapMeters) &&
        _isStopPoint(fromLat, fromLng, maxSnapMeters);
  }

  @visibleForTesting
  void loadForTesting({
    required List<String> stops,
    required Map<String, List<List<int>>> places,
    required Map<String, (double lat, double lng)> placeCoords,
    required Map<String, (double lat, double lng)> stopCoords,
    List<List<int>> stopPairs = const [],
  }) {
    _stopOverrideForTest = stopCoords;
    _buildIndex(
      stops: stops,
      places: places,
      placeCoords: placeCoords,
      exitCoords: const {},
      stopPairs: stopPairs,
    );
    _loaded = true;
    _generation++;
  }

  int _generation = 0;
  int get generation => _generation;

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _generation++;
    _loadFuture = null;
    _stops = const [];
    _placeLat = Float64List(0);
    _placeLng = Float64List(0);
    _isStationOrigin = const [];
    _hasStationOrigins = false;
    _placePairs = const [];
    _placeGrid = const {};
    _stopPairKeys = Int32List(0);
    _stopPairMeters = Uint16List(0);
    _stopHasPair = Uint8List(0);
    _stopGrid = null;
    _exitCoords = const {};
    _stopOverrideForTest = null;
  }
}
