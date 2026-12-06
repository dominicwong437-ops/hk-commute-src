import 'dart:convert';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import '../data/mtr_guide_data.dart';
import '../models/transit_models.dart';
import 'elevation_service.dart';
import 'remote_data_service.dart';
import 'transit_database.dart';
import 'walk_matrix.dart';

class _CircleZone {
  final double lat;
  final double lng;
  final double radiusMeters;
  const _CircleZone(this.lat, this.lng, this.radiusMeters);
}

class _AreaConfig {
  final List<String> keywords;
  final List<RegExp?> asciiRegexes;
  final List<_CircleZone> circles;
  const _AreaConfig(this.keywords, this.asciiRegexes, this.circles);

  factory _AreaConfig.fromJson(Map<String, dynamic> json) {
    final kws = (json['keywords'] as List<dynamic>? ?? const [])
        .map((e) => e.toString().toLowerCase())
        .toList();
    final regexes = kws.map((kw) {
      final isAscii = kw.codeUnits.every((c) => c < 128);
      return isAscii ? RegExp('\\b${RegExp.escape(kw)}\\b') : null;
    }).toList();
    final circles = (json['circles'] as List<dynamic>? ?? const []).map((c) {
      final m = c as Map<String, dynamic>;
      return _CircleZone(
        (m['lat'] as num).toDouble(),
        (m['lng'] as num).toDouble(),
        (m['radiusMeters'] as num).toDouble(),
      );
    }).toList();
    return _AreaConfig(kws, regexes, circles);
  }
}

class RouteFlags {
  final bool isCrossHarbour;
  final int harbourCrossAfterStopPos;
  final bool isAirport;
  final bool isBorder;
  final bool isHidden;

  const RouteFlags({
    required this.isCrossHarbour,
    required this.harbourCrossAfterStopPos,
    required this.isAirport,
    required this.isBorder,
    this.isHidden = false,
  });
}

class ZoneService {
  ZoneService._();
  static final ZoneService instance = ZoneService._();

  bool _loaded = false;
  bool get isLoaded => _loaded;

  // Fallback coarse polygon (identical to assets/hk_island_polygon.json)
  // so zoneOf() works deterministically even before async load() completes.
  List<List<double>> _hkiPolygon = const [
    [22.2865, 114.1220],
    [22.2895, 114.1330],
    [22.2905, 114.1460],
    [22.2885, 114.1585],
    [22.2855, 114.1720],
    [22.2865, 114.1860],
    [22.2950, 114.1980],
    [22.2950, 114.2120],
    [22.2875, 114.2260],
    [22.2840, 114.2390],
    [22.2760, 114.2470],
    [22.2660, 114.2540],
    [22.2550, 114.2560],
    [22.2410, 114.2520],
    [22.2250, 114.2560],
    [22.2060, 114.2430],
    [22.2030, 114.2280],
    [22.1980, 114.2130],
    [22.2080, 114.2050],
    [22.2220, 114.1960],
    [22.2330, 114.1840],
    [22.2380, 114.1700],
    [22.2340, 114.1560],
    [22.2360, 114.1440],
    [22.2440, 114.1440],
    [22.2480, 114.1320],
    [22.2550, 114.1260],
    [22.2660, 114.1190],
    [22.2770, 114.1150],
    [22.2830, 114.1170],
  ];

  _AreaConfig _airportArea = const _AreaConfig([], [], []);
  _AreaConfig _borderArea = const _AreaConfig([], [], []);
  _AreaConfig _islandExempt = const _AreaConfig([], [], []);
  List<RouteFlags?> _routeFlagsList = const [];
  List<({String zh, double radiusM, double unverifiedWalkFactor})>
      _destWideAccess = const [
    (zh: '香港中文大學', radiusM: 1000.0, unverifiedWalkFactor: 2.5),
    (zh: '中文大學', radiusM: 1000.0, unverifiedWalkFactor: 2.5),
  ];

  static const double kCuhkCenterLat = 22.4196;
  static const double kCuhkCenterLng = 114.2068;
  static const double kCuhkCampusRadiusM = 1000.0;

  /// Authoritative CUHK entrance coordinates supplied by the user.
  static const List<TransitPlace> kCuhkEntrances = [
    TransitPlace(
      id: 'cuhk_uni',
      nameZh: '香港中文大學 (大學站)',
      nameEn: 'CUHK (University Station)',
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: 22.413194,
      lng: 114.209925,
    ),
    TransitPlace(
      id: 'cuhk_chungchi',
      nameZh: '香港中文大學 (崇基門)',
      nameEn: 'CUHK (Chung Chi Gate)',
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: 22.413069,
      lng: 114.208729,
    ),
    TransitPlace(
      id: 'cuhk_four_pillars',
      nameZh: '香港中文大學 (四條柱)',
      nameEn: 'CUHK (Four Pillars)',
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: 22.418028,
      lng: 114.202952,
    ),
  ];

  static const double kCuhkCampusBufferM = 30.0;
  List<List<(double lat, double lng)>> _cuhkCampusPolys = const [];
  double _cuhkCampusBufferM = kCuhkCampusBufferM;

  /// Returns true when ([lat], [lng]) falls within any CUHK campus OSM
  /// outer-ring polygon (expanded by a 30 m buffer). Falls back to the legacy
  /// circle ONLY if `assets/cuhk_campus.json` failed to load or is invalid.
  bool isInsideCuhkCampus(double lat, double lng) {
    final polys = _cuhkCampusPolys;
    if (polys.isEmpty) {
      debugPrint(
        '[ZoneService] WARNING: isInsideCuhkCampus called with empty _cuhkCampusPolys; returning false',
      );
      return false;
    }
    final cosLat = cos(lat * pi / 180.0);
    const mPerLat = 111320.0;
    final mPerLng = 111320.0 * cosLat;
    final bufSq = _cuhkCampusBufferM * _cuhkCampusBufferM;

    for (final poly in polys) {
      final n = poly.length;
      if (n < 3) continue;
      // Ray-casting point-in-polygon
      bool inside = false;
      int j = n - 1;
      for (int i = 0; i < n; i++) {
        final yi = poly[i].$1;
        final xi = poly[i].$2;
        final yj = poly[j].$1;
        final xj = poly[j].$2;
        if (((yi > lat) != (yj > lat)) &&
            (lng < (xj - xi) * (lat - yi) / ((yj - yi) == 0 ? 1e-18 : (yj - yi)) + xi)) {
          inside = !inside;
        }
        j = i;
      }
      if (inside) return true;

      // Within buffer distance of any polygon boundary edge
      for (int i = 0; i < n; i++) {
        final a = poly[i];
        final b = poly[(i + 1) % n];
        final ax = (a.$2 - lng) * mPerLng;
        final ay = (a.$1 - lat) * mPerLat;
        final bx = (b.$2 - lng) * mPerLng;
        final by = (b.$1 - lat) * mPerLat;
        final dx = bx - ax;
        final dy = by - ay;
        final len2 = dx * dx + dy * dy;
        final t = len2 == 0.0 ? 0.0 : (-(ax * dx + ay * dy) / len2).clamp(0.0, 1.0);
        final px = ax + t * dx;
        final py = ay + t * dy;
        if (px * px + py * py <= bufSq) return true;
      }
    }
    return false;
  }
  Set<int> _busyCorridorOps = const {0, 1, 5};
  double _busyCorridorPeakMin = 3.0;
  /// Returns true when ([lat], [lng]) is strictly inside a CUHK campus
  /// outer-ring polygon AND at least [insetM] metres from any ring edge.
  bool isStrictlyInsideCuhkCampus(
    double lat,
    double lng, {
    double insetM = 50.0,
  }) {
    final polys = _cuhkCampusPolys;
    if (polys.isEmpty) return false;
    final cosLat = cos(lat * pi / 180.0);
    const mPerLat = 111320.0;
    final mPerLng = 111320.0 * cosLat;
    final insetSq = insetM * insetM;

    bool strictIn = false;
    for (final poly in polys) {
      final n = poly.length;
      if (n < 3) continue;
      bool inside = false;
      int j = n - 1;
      for (int i = 0; i < n; i++) {
        final yi = poly[i].$1;
        final xi = poly[i].$2;
        final yj = poly[j].$1;
        final xj = poly[j].$2;
        if (((yi > lat) != (yj > lat)) &&
            (lng <
                (xj - xi) *
                        (lat - yi) /
                        ((yj - yi) == 0 ? 1e-18 : (yj - yi)) +
                    xi)) {
          inside = !inside;
        }
        j = i;
      }
      if (inside) strictIn = true;
      for (int i = 0; i < n; i++) {
        final a = poly[i];
        final b = poly[(i + 1) % n];
        final ax = (a.$2 - lng) * mPerLng;
        final ay = (a.$1 - lat) * mPerLat;
        final bx = (b.$2 - lng) * mPerLng;
        final by = (b.$1 - lat) * mPerLat;
        final dx = bx - ax;
        final dy = by - ay;
        final len2 = dx * dx + dy * dy;
        final t = len2 == 0.0 ? 0.0 : (-(ax * dx + ay * dy) / len2).clamp(0.0, 1.0);
        final px = ax + t * dx;
        final py = ay + t * dy;
        if (px * px + py * py < insetSq) return false;
      }
    }
    return strictIn;
  }

  double _busyCorridorOffPeakMin = 0.0;
  int _morningStartMin = 7 * 60;
  int _morningEndMin = 9 * 60;
  bool _morningToCityOnly = true;
  int _eveningStartMin = 18 * 60;
  int _eveningEndMin = 20 * 60;
  bool _eveningToCityOnly = false;
  Map<String, List<bool>> _busyCorridorStops = const {};
  Uint8List _stopZone = Uint8List(0);
  Uint8List _stopAreaFlags = Uint8List(0);
  bool _precomputed = false;
  bool get isPrecomputed => _precomputed;
  int precomputeElapsedMs = 0;
  Future<void>? _precomputeFuture;

  void resetPrecomputeForTest() {
    _precomputed = false;
    _precomputeFuture = null;
    _stopZone = Uint8List(0);
    _stopAreaFlags = Uint8List(0);
  }

  Future<void> ensurePrecomputed(TransitDatabase db) async {
    if (!_loaded) {
      await load();
    }
    if (_precomputed || !db.isLoaded) return;
    if (_precomputeFuture != null) {
      await _precomputeFuture!.timeout(
        const Duration(seconds: 3),
        onTimeout: () {},
      );
      return;
    }
    final f = Future<void>(() => precomputeForDatabase(db));
    _precomputeFuture = f;
    await f.timeout(const Duration(seconds: 3), onTimeout: () {});
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _hkiPolygon = [];
    _busyCorridorStops = const {};
  }

  Future<void> load() async {
    if (_loaded) return;
    try {
      final polyStr = await RemoteDataService.instance.loadString(
        'hk_island_polygon.json',
        bundledAssetPath: 'assets/hk_island_polygon.json',
      );
      final polyJson = jsonDecode(polyStr) as Map<String, dynamic>;
      final rawPoly = polyJson['polygon'] as List<dynamic>;
      _hkiPolygon = rawPoly
          .map((pt) => (pt as List<dynamic>)
              .map((v) => (v as num).toDouble())
              .toList())
          .toList();
    } catch (_) {}

    try {
      final zonesStr =
          await rootBundle.loadString('assets/restricted_zones.json');
      final zonesJson = jsonDecode(zonesStr) as Map<String, dynamic>;
      if (zonesJson['airportArea'] != null) {
        _airportArea = _AreaConfig.fromJson(
            zonesJson['airportArea'] as Map<String, dynamic>);
      }
      if (zonesJson['borderArea'] != null) {
        _borderArea = _AreaConfig.fromJson(
            zonesJson['borderArea'] as Map<String, dynamic>);
      }
      if (zonesJson['islandExempt'] != null) {
        _islandExempt = _AreaConfig.fromJson(
            zonesJson['islandExempt'] as Map<String, dynamic>);
      }
    } catch (_) {}

    try {
      final flagsStr = await rootBundle.loadString('assets/route_flags.json');
      final flagsJson = jsonDecode(flagsStr) as Map<String, dynamic>;
      final rawFlags = flagsJson['flags'] as Map<String, dynamic>? ?? const {};
      int maxIdx = -1;
      for (final key in rawFlags.keys) {
        final idx = int.tryParse(key);
        if (idx != null && idx > maxIdx) maxIdx = idx;
      }
      final list = List<RouteFlags?>.filled(maxIdx + 1, null);
      for (final entry in rawFlags.entries) {
        final idx = int.tryParse(entry.key);
        if (idx == null || idx < 0) continue;
        final m = entry.value as Map<String, dynamic>;
        list[idx] = RouteFlags(
          isCrossHarbour: (m['h'] as num? ?? 0) == 1,
          harbourCrossAfterStopPos: (m['ha'] as num? ?? -1).toInt(),
          isAirport: (m['ap'] as num? ?? 0) == 1,
          isBorder: (m['bd'] as num? ?? 0) == 1,
          isHidden: (m['hd'] as num? ?? 0) == 1,
        );
      }
      _routeFlagsList = list;
    } catch (_) {}

    try {
      final wideStr =
          await rootBundle.loadString('assets/dest_wide_access.json');
      final wideJson = jsonDecode(wideStr) as Map<String, dynamic>;
      final rawEntries = wideJson['entries'] as List<dynamic>? ?? const [];
      final parsed =
          <({String zh, double radiusM, double unverifiedWalkFactor})>[];
      for (final e in rawEntries) {
        if (e is! Map<String, dynamic>) continue;
        final zh = (e['zh'] ?? '').toString().trim();
        final radiusM = (e['radiusM'] as num?)?.toDouble();
        final unverifiedWalkFactor =
            (e['unverifiedWalkFactor'] as num?)?.toDouble() ?? 1.0;
        if (zh.isEmpty || radiusM == null || radiusM <= 0) continue;
        parsed.add((
          zh: zh,
          radiusM: radiusM,
          unverifiedWalkFactor:
              unverifiedWalkFactor > 1.0 ? unverifiedWalkFactor : 1.0,
        ));
      }
      if (parsed.isNotEmpty) {
        _destWideAccess = parsed;
      }
    } catch (_) {}

    try {
      final bcStr =
          await rootBundle.loadString('assets/busy_corridors.json');
      final bcJson = jsonDecode(bcStr) as Map<String, dynamic>;
      int parseHhMm(String? hhmm, int fallback) {
        if (hhmm == null) return fallback;
        final parts = hhmm.split(':');
        if (parts.length != 2) return fallback;
        final h = int.tryParse(parts[0]);
        final m = int.tryParse(parts[1]);
        if (h == null || m == null) return fallback;
        return h * 60 + m;
      }

      final ops = (bcJson['operators'] as List<dynamic>? ?? const [])
          .whereType<num>()
          .map((e) => e.toInt())
          .toSet();
      if (ops.isNotEmpty) _busyCorridorOps = ops;
      _busyCorridorPeakMin =
          (bcJson['peakPenaltyMin'] as num?)?.toDouble() ?? 3.0;
      _busyCorridorOffPeakMin =
          (bcJson['offPeakPenaltyMin'] as num?)?.toDouble() ?? 0.0;

      final morning = bcJson['morning'];
      if (morning is Map<String, dynamic>) {
        _morningStartMin = parseHhMm(morning['start']?.toString(), 7 * 60);
        _morningEndMin = parseHhMm(morning['end']?.toString(), 9 * 60);
        _morningToCityOnly =
            (morning['directionRule']?.toString() ?? 'toCity') == 'toCity';
      }
      final evening = bcJson['evening'];
      if (evening is Map<String, dynamic>) {
        _eveningStartMin = parseHhMm(evening['start']?.toString(), 18 * 60);
        _eveningEndMin = parseHhMm(evening['end']?.toString(), 20 * 60);
        _eveningToCityOnly =
            (evening['directionRule']?.toString() ?? 'both') == 'toCity';
      }

      final stopMap = <String, List<bool>>{};
      final rawStops = bcJson['stops'] as List<dynamic>? ?? const [];
      for (final s in rawStops) {
        if (s is! Map<String, dynamic>) continue;
        final id = (s['id'] ?? '').toString().trim();
        if (id.isEmpty) continue;
        final toCity = s['toCity'] == true;
        stopMap.putIfAbsent(id, () => <bool>[]).add(toCity);
      }
      _busyCorridorStops = stopMap;
    } catch (_) {}

    try {
      final campusRaw = await rootBundle.loadString('assets/cuhk_campus.json');
      final campusJson = jsonDecode(campusRaw) as Map<String, dynamic>;
      final rawPolys = campusJson['polygons'] as List<dynamic>? ??
          (campusJson['polygon'] != null ? [campusJson['polygon']] : const []);
      final parsedPolys = <List<(double, double)>>[];
      for (final rawPoly in rawPolys) {
        if (rawPoly is! List) continue;
        final pts = <(double, double)>[];
        for (final pt in rawPoly) {
          if (pt is List && pt.length >= 2) {
            final lat = (pt[0] as num?)?.toDouble();
            final lng = (pt[1] as num?)?.toDouble();
            if (lat != null && lng != null) {
              pts.add((lat, lng));
            }
          }
        }
        if (pts.length >= 3) {
          parsedPolys.add(pts);
        }
      }
      if (parsedPolys.isEmpty) {
        debugPrint('[ZoneService] WARNING: assets/cuhk_campus.json invalid (no valid polygons); falling back to circle');
      } else {
        _cuhkCampusPolys = parsedPolys;
        _cuhkCampusBufferM =
            (campusJson['buffer_m'] as num?)?.toDouble() ?? kCuhkCampusBufferM;
      }
    } catch (e) {
      debugPrint('[ZoneService] ERROR loading assets/cuhk_campus.json ($e); falling back to circle');
    }

    await MtrGuideData.ensureWalkBarriersLoaded();
    await WalkMatrix.instance.ensureLoaded();
    // Same preload slot as WalkMatrix (tests wrap load() in runAsync; never throws).
    await ElevationService.instance.ensureLoaded();

    _loaded = true;
    if (TransitDatabase.instance.isLoaded) {
      precomputeForDatabase(TransitDatabase.instance);
    }
  }

  void precomputeForDatabase(TransitDatabase db) {
    if (_precomputed || !db.isLoaded) return;
    final sw = Stopwatch()..start();
    final n = db.stops.length;
    final zones = Uint8List(n);
    final areaFlags = Uint8List(n);
    for (int i = 0; i < n; i++) {
      final s = db.stops[i];
      if (_pointInPolygon(s.lat, s.lng, _hkiPolygon)) {
        zones[i] = 1;
      }
      int bits = 0;
      if (_inArea(s.lat, s.lng, s.nameZh, s.nameEn, _airportArea)) bits |= 1;
      if (_inArea(s.lat, s.lng, s.nameZh, s.nameEn, _borderArea)) bits |= 2;
      if (_inArea(s.lat, s.lng, s.nameZh, s.nameEn, _islandExempt)) bits |= 4;
      areaFlags[i] = bits;
    }
    _stopZone = zones;
    _stopAreaFlags = areaFlags;
    _precomputed = true;
    sw.stop();
    precomputeElapsedMs = sw.elapsedMilliseconds;
  }

  bool stopIsZoneB(int stopIdx) =>
      stopIdx >= 0 && stopIdx < _stopZone.length && _stopZone[stopIdx] == 1;

  bool stopInAirportArea(int stopIdx) =>
      stopIdx >= 0 &&
      stopIdx < _stopAreaFlags.length &&
      (_stopAreaFlags[stopIdx] & 1) != 0;

  bool stopInBorderArea(int stopIdx) =>
      stopIdx >= 0 &&
      stopIdx < _stopAreaFlags.length &&
      (_stopAreaFlags[stopIdx] & 2) != 0;

  bool stopIsIslandExempt(int stopIdx) =>
      stopIdx >= 0 &&
      stopIdx < _stopAreaFlags.length &&
      (_stopAreaFlags[stopIdx] & 4) != 0;

  /// Returns `'B'` for Hong Kong Island (Central & Western, Wan Chai, Eastern,
  /// Southern, including Ap Lei Chau), or `'A'` for everywhere else.
  String zoneOf(double lat, double lng) {
    return _pointInPolygon(lat, lng, _hkiPolygon) ? 'B' : 'A';
  }

  bool isInAirportArea(
    double lat,
    double lng, {
    String nameZh = '',
    String nameEn = '',
  }) =>
      _inArea(lat, lng, nameZh, nameEn, _airportArea);

  bool isInBorderArea(
    double lat,
    double lng, {
    String nameZh = '',
    String nameEn = '',
  }) =>
      _inArea(lat, lng, nameZh, nameEn, _borderArea);

  bool isIslandExempt(
    double lat,
    double lng, {
    String nameZh = '',
    String nameEn = '',
  }) =>
      _inArea(lat, lng, nameZh, nameEn, _islandExempt);

  RouteFlags? flagsForRoute(int routeIdx) =>
      (routeIdx >= 0 && routeIdx < _routeFlagsList.length)
          ? _routeFlagsList[routeIdx]
          : null;

  bool isRouteHidden(int routeIdx) => flagsForRoute(routeIdx)?.isHidden ?? false;

  /// Returns widened destination MTR search radius for large campuses,
  /// universities, hospitals, or parks listed in `assets/dest_wide_access.json`;
  /// leaves ordinary destinations and origin searches unchanged at [baseRadius].
  double destWideMtrRadius(TransitPlace dest, double baseRadius) {
    if (dest.category != PlaceCategory.landmark) return baseRadius;
    final norm = dest.nameZh.trim();
    if (norm.isEmpty) return baseRadius;
    double radius = baseRadius;
    for (final entry in _destWideAccess) {
      if (norm == entry.zh ||
          norm.startsWith('${entry.zh} ') ||
          norm.startsWith('${entry.zh}(') ||
          norm.startsWith('${entry.zh}（')) {
        if (entry.radiusM > radius) radius = entry.radiusM;
      }
    }
    return radius;
  }

  /// Walk multiplier for bus/GMB stops >600 m from wide-access landmarks
  /// when neither walk_matrix nor walk_barriers has a verified distance.
  double destUnverifiedWalkFactor(TransitPlace dest) {
    if (dest.category != PlaceCategory.landmark) return 1.0;
    final norm = dest.nameZh.trim();
    if (norm.isEmpty) return 1.0;
    double factor = 1.0;
    for (final entry in _destWideAccess) {
      if (norm == entry.zh ||
          norm.startsWith('${entry.zh} ') ||
          norm.startsWith('${entry.zh}(') ||
          norm.startsWith('${entry.zh}（')) {
        if (entry.unverifiedWalkFactor > factor) {
          factor = entry.unverifiedWalkFactor;
        }
      }
    }
    return factor;
  }

  /// Penalty (minutes) for mid-route KMB/CTB boarding at a listed busy corridor
  /// stop. Returns 0 unless [depTime] is an HK working day (`isHkWorkingDay`).
  /// Morning window (07:00<=t<09:00) applies only to `toCity` stops; evening
  /// window (18:00<=t<20:00) applies to all listed stops; returns max across
  /// matching entries for [stopId].
  double busyCorridorPenaltyFor(
    String? stopId,
    int operatorCode,
    DateTime depTime, {
    Set<String>? holidays,
  }) {
    if (stopId == null ||
        stopId.isEmpty ||
        !_busyCorridorOps.contains(operatorCode)) {
      return 0.0;
    }
    final toCityFlags = _busyCorridorStops[stopId];
    if (toCityFlags == null || toCityFlags.isEmpty) return 0.0;
    if (!isHkWorkingDay(depTime, holidays: holidays)) return 0.0;

    final minOfDay = depTime.hour * 60 + depTime.minute;
    final inMorning =
        minOfDay >= _morningStartMin && minOfDay < _morningEndMin;
    final inEvening =
        minOfDay >= _eveningStartMin && minOfDay < _eveningEndMin;
    double maxPenalty = 0.0;
    for (final toCity in toCityFlags) {
      final matchesMorning = inMorning && (!_morningToCityOnly || toCity);
      final matchesEvening = inEvening && (!_eveningToCityOnly || toCity);
      final penalty = (matchesMorning || matchesEvening)
          ? _busyCorridorPeakMin
          : _busyCorridorOffPeakMin;
      if (penalty > maxPenalty) maxPenalty = penalty;
    }
    return maxPenalty;
  }

  static bool _pointInPolygon(
      double lat, double lng, List<List<double>> poly) {
    bool inside = false;
    final n = poly.length;
    int j = n - 1;
    for (int i = 0; i < n; i++) {
      final yi = poly[i][0];
      final xi = poly[i][1];
      final yj = poly[j][0];
      final xj = poly[j][1];
      final denom = (yj - yi) != 0 ? (yj - yi) : 1e-12;
      if (((yi > lat) != (yj > lat)) &&
          (lng < (xj - xi) * (lat - yi) / denom + xi)) {
        inside = !inside;
      }
      j = i;
    }
    return inside;
  }

  static double _distanceMeters(
      double lat1, double lng1, double lat2, double lng2) {
    const r = 6371000.0;
    final p1 = lat1 * pi / 180.0;
    final p2 = lat2 * pi / 180.0;
    final dp = (lat2 - lat1) * pi / 180.0;
    final dl = (lng2 - lng1) * pi / 180.0;
    final a =
        sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2);
    return 2 * r * atan2(sqrt(a), sqrt(1 - a));
  }

  static bool _inArea(
    double lat,
    double lng,
    String nameZh,
    String nameEn,
    _AreaConfig cfg,
  ) {
    for (final c in cfg.circles) {
      if (_distanceMeters(lat, lng, c.lat, c.lng) <= c.radiusMeters) {
        return true;
      }
    }
    final zhL = nameZh.toLowerCase();
    final enL = nameEn.toLowerCase();
    for (int i = 0; i < cfg.keywords.length; i++) {
      final re = cfg.asciiRegexes[i];
      if (re != null) {
        if (re.hasMatch(enL) || re.hasMatch(zhL)) return true;
      } else {
        final kw = cfg.keywords[i];
        if (zhL.contains(kw) || enL.contains(kw)) return true;
      }
    }
    return false;
  }
}
