import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'transit_database.dart';

class _ElevationData {
  final int offset;
  final Map<String, int> byId;

  const _ElevationData({required this.offset, required this.byId});
}

_ElevationData _decodeElevationBytes(Uint8List compressed) {
  final raw = gzip.decode(compressed);
  final decoded = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
  final offset = (decoded['offset'] as num?)?.toInt() ?? 50;
  final ids = decoded['ids'] as List<dynamic>? ?? const [];
  final elev = decoded['elev'] as List<dynamic>? ?? const [];
  final n = min(ids.length, elev.length);
  final byId = <String, int>{};
  for (int i = 0; i < n; i++) {
    byId[ids[i].toString()] = (elev[i] as num).toInt() - offset;
  }
  return _ElevationData(offset: offset, byId: byId);
}

/// Offline 5 m DTM elevation lookup (`assets/elevation.bin`) for stops and
/// `hk_places` entries, plus calibrated terrain climb/descent walk-time cost.
class ElevationService {
  ElevationService._();

  static final ElevationService instance = ElevationService._();

  // ---- Calibrated terrain walk-time constants (judgement values) ----
  static const double kTierMeters = 3.0;
  static const double kClimbMarginalStepMin = 0.15;
  static const double kClimbMaxMin = 45.0;
  static const double kDescentFreeMeters = 12.0;
  static const double kDescentPerTierMin = 0.10;
  static const double defaultSnapMeters = 35.0;
  /// Snap radius for MTR station (`mtr:<code>`) / exit (`exit:<id>`) origins.
  static const double stationSnapMeters = 60.0;
  static const double _cellSizeDeg = 0.002;

  bool _loaded = false;
  bool get isLoaded => _loaded;
  Future<void>? _loadFuture;

  Map<String, int> _byId = const {};
  Float64List _placeLat = Float64List(0);
  Float64List _placeLng = Float64List(0);
  Int32List _placeElev = Int32List(0);
  Float64List _placeSnap = Float64List(0);
  Map<int, List<int>> _placeGrid = const {};

  static int _cellKey(int gx, int gy) => (gx << 20) ^ (gy & 0xFFFFF);

  static String? validateElevationBytes(Uint8List bytes) {
    if (bytes.isEmpty) return 'empty elevation.bin';
    try {
      final raw = gzip.decode(bytes);
      final decoded = jsonDecode(utf8.decode(raw));
      if (decoded is! Map<String, dynamic>) return 'elevation root not object';
      if (decoded['v'] != 1) return 'elevation unsupported v=${decoded['v']}';
      if (decoded['ids'] is! List || decoded['elev'] is! List) {
        return 'elevation missing ids/elev';
      }
      return null;
    } catch (e) {
      return 'elevation corrupt: $e';
    }
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    _loadFuture ??= _doLoad()
        .timeout(loadTimeout)
        .catchError((Object e) {
          loadFailed = true;
          debugPrint('[ElevationService] load failed/timed out: $e');
        })
        .whenComplete(() {
          if (!_loaded) _loadFuture = null;
        });
    return _loadFuture!;
  }

  /// Max time planning may wait on the elevation load; on timeout elevation
  /// stays off (climb 0) and [loadFailed] is set.
  static const Duration loadTimeout = Duration(seconds: 10);

  /// Debug flag: true if the last load failed or timed out.
  bool loadFailed = false;

  /// Debug counters (walks >150 m): total and those with a null elevation end.
  int debugLongWalks = 0;
  int debugLongWalksNullElev = 0;

  @visibleForTesting
  void resetForTesting() {
    _loaded = false;
    _loadFuture = null;
    loadFailed = false;
    _byId = const {};
    _placeGrid = const {};
    debugLongWalks = 0;
    debugLongWalksNullElev = 0;
  }

  /// Decode off the UI isolate via compute() in production. Under flutter
  /// test (FakeAsync in testWidgets never completes real isolate work) or when
  /// forced, decode inline.
  @visibleForTesting
  static bool? forceInlineDecode;

  static bool get _inlineDecode =>
      forceInlineDecode ?? Platform.environment.containsKey('FLUTTER_TEST');

  Future<void> _doLoad() async {
    try {
      final compressed = await rootBundle.load('assets/elevation.bin');
      final bytes = compressed.buffer.asUint8List();
      final data = _inlineDecode
          ? _decodeElevationBytes(bytes)
          : await compute(_decodeElevationBytes, bytes);
      _byId = data.byId;

      final placesStr = await rootBundle.loadString('assets/hk_places.json');
      final placesJson = jsonDecode(placesStr);
      final rawPlaces = placesJson is Map<String, dynamic>
          ? (placesJson['places'] as List<dynamic>? ?? const [])
          : (placesJson as List<dynamic>? ?? const []);

      final lats = <double>[];
      final lngs = <double>[];
      final elevs = <int>[];
      final snaps = <double>[];
      final grid = <int, List<int>>{};
      for (final p in rawPlaces) {
        if (p is! Map<String, dynamic>) continue;
        final id = (p['id'] ?? '').toString().trim();
        final lat = (p['lat'] as num?)?.toDouble();
        final lng = (p['lng'] as num?)?.toDouble();
        final e = _byId[id];
        if (id.isEmpty || lat == null || lng == null || e == null) continue;
        final idx = elevs.length;
        lats.add(lat);
        lngs.add(lng);
        elevs.add(e);
        snaps.add(defaultSnapMeters);
        final gx = (lat / _cellSizeDeg).floor();
        final gy = (lng / _cellSizeDeg).floor();
        (grid[_cellKey(gx, gy)] ??= []).add(idx);
      }
      // Official MTR exits (keyed `exit:MTR_EXIT_<sta>_<code>` in elevation.bin).
      try {
        final exitsStr = await rootBundle.loadString('assets/mtr_exits_official.json');
        final exitsRoot = jsonDecode(exitsStr);
        final exitsMap = (exitsRoot is Map<String, dynamic> ? exitsRoot['exits'] : null) as Map<String, dynamic>? ?? const {};
        exitsMap.forEach((sta, list) {
          if (list is! List) return;
          for (final ex in list) {
            if (ex is! Map<String, dynamic>) continue;
            final code = (ex['code'] ?? '').toString().trim();
            final lat = (ex['lat'] as num?)?.toDouble();
            final lng = (ex['lng'] as num?)?.toDouble();
            final e = _byId['exit:MTR_EXIT_${sta}_$code'];
            if (code.isEmpty || lat == null || lng == null || e == null) continue;
            final idx = elevs.length;
            lats.add(lat);
            lngs.add(lng);
            elevs.add(e);
            snaps.add(stationSnapMeters);
            final gx = (lat / _cellSizeDeg).floor();
            final gy = (lng / _cellSizeDeg).floor();
            (grid[_cellKey(gx, gy)] ??= []).add(idx);
          }
        });
      } catch (e) {
        debugPrint('[ElevationService] exits skipped: $e');
      }
      _placeSnap = Float64List.fromList(snaps);
      _placeLat = Float64List.fromList(lats);
      _placeLng = Float64List.fromList(lngs);
      _placeElev = Int32List.fromList(elevs);
      _placeGrid = grid;
      _loaded = true;
    } catch (e) {
      debugPrint('[ElevationService] load skipped: $e');
    }
  }

  int? elevationById(String id) => _loaded ? _byId[id] : null;

  int? elevationAt(
    double lat,
    double lng, {
    double maxSnapMeters = defaultSnapMeters,
  }) {
    if (!_loaded) return null;
    int? bestElev;
    // Search up to the station snap; each candidate enforces its own limit
    // (35 m default, 60 m for MTR station / exit origins).
    double bestDist = max(maxSnapMeters, stationSnapMeters);

    final db = TransitDatabase.instance;
    if (db.isLoaded) {
      for (final (sIdx, d) in db.findNearbyStops(lat, lng, bestDist)) {
        final id = db.stops[sIdx].stopId;
        final stationElev = _byId['mtr:$id'];
        final e = stationElev ?? _byId[id];
        final limit = stationElev != null ? stationSnapMeters : maxSnapMeters;
        if (e != null && d <= limit && d <= bestDist) {
          bestDist = d;
          bestElev = e;
        }
      }
    }

    final gx = (lat / _cellSizeDeg).floor();
    final gy = (lng / _cellSizeDeg).floor();
    for (int dx = -1; dx <= 1; dx++) {
      for (int dy = -1; dy <= 1; dy++) {
        final bucket = _placeGrid[_cellKey(gx + dx, gy + dy)];
        if (bucket == null) continue;
        for (final pIdx in bucket) {
          final d = TransitDatabase.distanceMeters(
            lat,
            lng,
            _placeLat[pIdx],
            _placeLng[pIdx],
          );
          final lim = _placeSnap.length > pIdx ? _placeSnap[pIdx] : defaultSnapMeters;
          if (d <= bestDist && d <= max(lim, 0.0) && (lim >= stationSnapMeters || d <= maxSnapMeters)) {
            bestDist = d;
            bestElev = _placeElev[pIdx];
          }
        }
      }
    }
    return bestElev;
  }

  /// Terrain walk-time penalty (minutes) for elevation change [dhMeters] = elev(to) - elev(from).
  /// Convex 3 m tiers for climb: cumulative = 0.15 * n * (n - 1) / 2, capped at 45 min.
  /// Linear 0.1 min per 3 m beyond the first 12 m for descent.
  static double terrainPenaltyMinutes(int dhMeters) {
    if (dhMeters >= 0) {
      final n = (dhMeters / kTierMeters).floor();
      if (n <= 1) return 0.0;
      final raw = kClimbMarginalStepMin * n * (n - 1) / 2.0;
      return raw > kClimbMaxMin ? kClimbMaxMin : raw;
    }
    final drop = -dhMeters;
    if (drop <= kDescentFreeMeters) return 0.0;
    final tiers = ((drop - kDescentFreeMeters) / kTierMeters).floor();
    return tiers * kDescentPerTierMin;
  }
}
