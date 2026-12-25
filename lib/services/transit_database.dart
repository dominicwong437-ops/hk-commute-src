import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../data/hk_landmarks.dart';
import '../models/transit_models.dart';
import 'bbi_rule_engine.dart';
import 'bbi_rules_v2_store.dart';
import 'fare_calculator.dart';
import 'hk_geo_utils.dart';
import 'hot_update_service.dart';
import 'hk_gov_api.dart';
import 'remote_data_service.dart';
import 'stop_merger.dart';
import 'zone_service.dart';

/// A deduplicated route entry holding the canonical [primary] route (preferring
/// regular `serviceType == '1'`) and any special-departure [variants] sharing
/// the same dedupe key.
class DeduplicatedRoute {
  final DbRoute primary;
  final List<DbRoute> variants;

  const DeduplicatedRoute({
    required this.primary,
    this.variants = const [],
  });
}

Map<String, dynamic> _decodeCompressedJson(Uint8List bytes) {
  final decompressed = gzip.decode(bytes);
  return jsonDecode(utf8.decode(decompressed)) as Map<String, dynamic>;
}

/// Singleton in-memory database of 100% REAL Hong Kong public transport data
/// compiled directly from official DATA.GOV.HK (Transport Department GTFS,
/// KMB/LWB, Citybus, Green Minibus, and MTR Open Data).
class TransitDatabase {
  TransitDatabase._();
  static final TransitDatabase instance = TransitDatabase._();

  @visibleForTesting
  TransitDatabase.forTest({
    required this.stops,
    this.routes = const [],
    List<List<int>>? stopToRoutes,
    List<(int, int)> mergeOverrides = const [],
    this.holidays = const {},
  }) : _loaded = true {
    for (final p in mergeOverrides) {
      final a = p.$1 < p.$2 ? p.$1 : p.$2;
      final b = p.$1 < p.$2 ? p.$2 : p.$1;
      _forceMergePairs.add('$a|$b');
    }
    _rebuildTestIndices(stopToRoutes: stopToRoutes);
  }

  @visibleForTesting
  void seedForTest({
    required List<DbStop> stops,
    List<DbRoute> routes = const [],
    Set<String> holidays = const {},
  }) {
    this.stops = stops;
    this.routes = routes;
    this.holidays = holidays;
    _forceMergePairs.clear();
    _loaded = true;
    _rebuildTestIndices();
  }

  void _rebuildTestIndices({List<List<int>>? stopToRoutes}) {
    _indexedRoutes = null;
    _indexedRoutesLen = -1;
    _routesByOpCode.clear();
    _routesByOpAndNo.clear();
    _routesByMode.clear();
    stopIdToIdx.clear();
    routesByNo.clear();
    _spatialGrid.clear();
    TransitDatabaseAccessor.stopsGetter = () => stops;
    for (int i = 0; i < stops.length; i++) {
      final st = stops[i];
      stopIdToIdx[st.stopId] = i;
      final gx = (st.lat / _cellSize).floor();
      final gy = (st.lng / _cellSize).floor();
      (_spatialGrid[_cellKey(gx, gy)] ??= []).add(i);
    }
    this.stopToRoutes =
        stopToRoutes ?? List.generate(stops.length, (_) => <int>[]);
    for (int rIdx = 0; rIdx < routes.length; rIdx++) {
      final r = routes[rIdx];
      (routesByNo[r.routeNo] ??= []).add(rIdx);
      if (stopToRoutes == null) {
        for (final sIdx in r.stopIndices) {
          if (sIdx >= 0 && sIdx < this.stopToRoutes.length) {
            if (!this.stopToRoutes[sIdx].contains(rIdx)) {
              this.stopToRoutes[sIdx].add(rIdx);
            }
          }
        }
      }
    }
  }

  final Set<String> _forceMergePairs = {};

  bool isForceMerged(int routeIdxA, int routeIdxB) {
    if (_forceMergePairs.isEmpty || routeIdxA == routeIdxB) return false;
    final a = routeIdxA < routeIdxB ? routeIdxA : routeIdxB;
    final b = routeIdxA < routeIdxB ? routeIdxB : routeIdxA;
    return _forceMergePairs.contains('$a|$b');
  }

  bool _loaded = false;
  Future<void>? _loadingFuture;
  bool get isLoaded => _loaded;

  List<DbStop> stops = [];
  List<DbRoute> routes = [];
  Map<String, MtrFareTuple> mtrFares = {};
  Set<String> holidays = {};

  /// Official KMB & LWB directional BBI rules: routeIdx1 -> { routeIdx2: code }
  /// code formats: 'F' (free), 'D4.2' (discount $4.2), 'T23.4' (total $23.4), 'P5.0' (pay $5.0)
  Map<int, Map<int, String>> kmbBbi = {};

  /// Inverted index: stopIdx -> list of routeIdx passing through that stop
  List<List<int>> stopToRoutes = [];

  /// Map stopId -> stopIdx for fast lookup
  final Map<String, int> stopIdToIdx = {};

  /// Map routeNo -> list of directional route indices for O(1) lookup
  final Map<String, List<int>> routesByNo = {};

  /// Spatial grid (~0.004 deg ≈ 440m cells) for sub-millisecond nearby stop queries
  static const double _cellSize = 0.004;
  final Map<int, List<int>> _spatialGrid = {};

  static const Map<String, String> mtrLineNames = {
    'EAL': '東鐵綫',
    'ISL': '港島綫',
    'TWL': '荃灣綫',
    'KTL': '觀塘綫',
    'TML': '屯馬綫',
    'TCL': '東涌綫',
    'TKL': '將軍澳綫',
    'SIL': '南港島綫',
    'AEL': '機場快綫',
    'DRL': '迪士尼綫',
  };

  int _cellKey(int gx, int gy) => (gx + 50000) * 100000 + (gy + 50000);

  @visibleForTesting
  static DateTime Function()? clockOverrideForTesting;

  static DateTime nowHongKong() =>
      clockOverrideForTesting?.call() ??
      DateTime.now().toUtc().add(const Duration(hours: 8));

  bool isRouteOperating(DbRoute r, DateTime hkTime) =>
      r.isOperatingAt(hkTime, holidays);

  /// Looks up exact official MTR Light Rail station-to-station Octopus fares
  /// (adult, student, JoyYou/elderly, child) from `mtrFares`.
  MtrFareTuple? lookupLrtFare(String fromStopId, String toStopId) {
    final fDigits = fromStopId.replaceAll(RegExp(r'[^0-9]'), '');
    final tDigits = toStopId.replaceAll(RegExp(r'[^0-9]'), '');
    final fNum = int.tryParse(fDigits);
    final tNum = int.tryParse(tDigits);
    if (fNum == null || tNum == null) return null;
    return mtrFares['LR$fNum|LR$tNum'];
  }

  String? lookupKmbBbi(int? routeIdx1, int? routeIdx2) {
    if (routeIdx1 == null || routeIdx2 == null) return null;
    return kmbBbi[routeIdx1]?[routeIdx2];
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    if (_loadingFuture != null) return _loadingFuture!;
    _loadingFuture = _doLoad().catchError((Object e, StackTrace st) {
      _loadingFuture = null;
      Error.throwWithStackTrace(e, st);
    });
    return _loadingFuture!;
  }

  Future<void> _doLoad() async {
    await HkGovApi.ensureCtbJointStopMapLoaded();
    try {
      final rawOverrides = await rootBundle
          .loadString('assets/post_boarding_merge_overrides.json');
      final list = jsonDecode(rawOverrides) as List<dynamic>;
      for (final item in list) {
        if (item is List && item.length >= 2) {
          final a = (item[0] as num).toInt();
          final b = (item[1] as num).toInt();
          final lo = a < b ? a : b;
          final hi = a < b ? b : a;
          _forceMergePairs.add('$lo|$hi');
        }
      }
    } catch (e) {
      debugPrint('[TransitDatabase] post_boarding_merge_overrides load skipped: $e');
    }
    RemoteDataService.instance.registerBinaryValidator(
      'hk_transit_db.bin',
      validateDbBytes,
    );
    final compressed = await RemoteDataService.instance.loadBytes(
      'hk_transit_db.bin',
      bundledAssetPath: 'assets/hk_transit_db.bin',
      validator: validateDbBytes,
    );
    final decoded = await compute(_decodeCompressedJson, compressed);

    final rawStops = decoded['stops'] as List<dynamic>;
    stops = List<DbStop>.generate(rawStops.length, (i) {
      final s = rawStops[i] as List<dynamic>;
      final st = DbStop(
        idx: i,
        stopId: s[0] as String,
        nameZh: s[1] as String,
        nameEn: s[2] as String,
        lat: (s[3] as num).toDouble(),
        lng: (s[4] as num).toDouble(),
        mask: (s[5] as num).toInt(),
      );
      stopIdToIdx[st.stopId] = i;
      final gx = (st.lat / _cellSize).floor();
      final gy = (st.lng / _cellSize).floor();
      (_spatialGrid[_cellKey(gx, gy)] ??= []).add(i);
      return st;
    });

    TransitDatabaseAccessor.stopsGetter = () => stops;
    stopToRoutes = List<List<int>>.generate(stops.length, (_) => <int>[]);

    final rawRoutes = decoded['routes'] as List<dynamic>;
    routes = List<DbRoute>.generate(rawRoutes.length, (i) {
      final r = rawRoutes[i] as List<dynamic>;
      final opCode = (r[0] as num).toInt();
      final stopIndices = (r[7] as List<dynamic>).map((e) => (e as num).toInt()).toList();
      final fares = (r[8] as List<dynamic>).map((e) => (e as num).toDouble()).toList();
      final holidayFares = r.length > 11 && r[11] is List
          ? (r[11] as List<dynamic>).map((e) => (e as num).toDouble()).toList()
          : const <double>[];
      final rawSched = r.length > 10 ? (r[10] as List<dynamic>? ?? const []) : const [];
      final schedules = rawSched.map((iv) {
        final row = iv as List<dynamic>;
        return <dynamic>[
          for (int k = 0; k < row.length; k++)
            if (k == 4 && row[k] is List)
              (row[k] as List<dynamic>)
                  .whereType<num>()
                  .map((n) => n.toInt())
                  .toList()
            else if (row[k] is num)
              (row[k] as num).toInt()
            else
              row[k],
        ];
      }).toList();

      for (final sIdx in stopIndices.toSet()) {
        stopToRoutes[sIdx].add(i);
      }

      final routeNo = r[1] as String;
      (routesByNo[routeNo] ??= []).add(i);

      return DbRoute(
        idx: i,
        opCode: opCode,
        mode: TransportModeX.fromOpCode(opCode),
        routeNo: routeNo,
        bound: r[2] as String,
        serviceType: r[3] as String,
        origZh: r[4] as String,
        destZh: r[5] as String,
        jtMin: (r[6] as num).toInt(),
        stopIndices: stopIndices,
        fares: fares,
        holidayFares: holidayFares,
        gtfsId: r[9] as String,
        schedules: schedules,
      );
    });

    final rawMtrFares = decoded['mtrFares'] as Map<String, dynamic>;
    mtrFares = rawMtrFares.map((k, v) {
      final arr = v as List<dynamic>;
      return MapEntry(
        k,
        MtrFareTuple(
          (arr[0] as num).toDouble(),
          (arr[1] as num).toDouble(),
          (arr[2] as num).toDouble(),
          (arr[3] as num).toDouble(),
        ),
      );
    });

    final rawBbi = decoded['kmbBbi'] as Map<String, dynamic>? ?? {};
    kmbBbi = rawBbi.map((k1, v1) {
      final inner = v1 as Map<String, dynamic>;
      return MapEntry(
        int.parse(k1),
        inner.map((k2, v2) => MapEntry(int.parse(k2), v2 as String)),
      );
    });

    final rawHolidays = decoded['holidays'] as List<dynamic>? ?? const [];
    holidays = rawHolidays.map((e) => e.toString()).toSet();
    try {
      final remoteHolidaysRaw = await RemoteDataService.instance.loadString(
        'holidays.json',
        bundledAssetPath: '',
      );
      final remoteList = jsonDecode(remoteHolidaysRaw);
      if (remoteList is List && remoteList.isNotEmpty) {
        holidays = remoteList.map((e) => e.toString()).toSet();
      }
    } catch (_) {
      // Keep holidays from hk_transit_db.bin
    }

    await HotUpdateService.instance.init(checkRemote: false);
    await BbiRuleEngine.instance.ensureLoaded();
    await _bbiRulesV2Store.loadIfEnabledSafe();
    await FareCalculator.loadConcessionExclusions();
    _loaded = true;
  }

  BbiRulesV2Store _bbiRulesV2Store = BbiRulesV2Store();

  /// Loaded BBI v2 rules bundle, or `null` when `BBI_ENGINE` is `legacy`,
  /// not yet loaded, or loading failed.
  BbiRulesV2Data? get bbiRulesV2Data => _bbiRulesV2Store.data;

  /// Loads (or retries loading) BBI v2 rules when `BBI_ENGINE=v2`.
  ///
  /// Returns `null` without reading the asset when `BBI_ENGINE` is `legacy`
  /// or if loading fails.
  Future<BbiRulesV2Data?> loadBbiRulesV2IfEnabled() =>
      _bbiRulesV2Store.loadIfEnabledSafe();

  @visibleForTesting
  void setBbiRulesV2StoreForTest(BbiRulesV2Store store) {
    _bbiRulesV2Store = store;
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _loadingFuture = null;
    holidays = const {};
    _bbiRulesV2Store.clear();
  }

  /// Exact great-circle distance in meters using the Haversine formula.
  static double distanceMeters(double lat1, double lng1, double lat2, double lng2) {
    return HkGeoUtils.haversineMeters(lat1, lng1, lat2, lng2);
  }

  /// Whether stop [idx] is referenced by at least one route.
  bool hasRoutes(int idx) =>
      idx >= 0 && idx < stopToRoutes.length && stopToRoutes[idx].isNotEmpty;

  /// Find all real stops within [radiusMeters] of (lat, lng), sorted by distance
  List<(int stopIdx, double distM)> findNearbyStops(
    double lat,
    double lng,
    double radiusMeters,
  ) {
    final cellRadius = (radiusMeters / 400.0).ceil();
    final cx = (lat / _cellSize).floor();
    final cy = (lng / _cellSize).floor();

    final results = <(int, double)>[];
    for (int dx = -cellRadius; dx <= cellRadius; dx++) {
      for (int dy = -cellRadius; dy <= cellRadius; dy++) {
        final bucket = _spatialGrid[_cellKey(cx + dx, cy + dy)];
        if (bucket == null) continue;
        for (final idx in bucket) {
          if (!hasRoutes(idx)) continue;
          final s = stops[idx];
          final d = distanceMeters(lat, lng, s.lat, s.lng);
          if (d <= radiusMeters) {
            results.add((idx, d));
          }
        }
      }
    }
    results.sort((a, b) => a.$2.compareTo(b.$2));
    return results;
  }

  /// Short list of real route numbers serving a stop (e.g. "980X, 81C, 68K...")
  String routePreviewForStop(int stopIdx, {int maxRoutes = 5}) {
    final rIndices = stopToRoutes[stopIdx];
    final seen = <String>{};
    for (final ri in rIndices) {
      if (isRouteHidden(ri)) continue;
      final r = routes[ri];
      if (!r.boardableAt(stopIdx)) continue;
      final label = r.mode == TransportMode.mtr
          ? (mtrLineNames[r.routeNo] ?? r.routeNo)
          : r.routeNo;
      seen.add(label);
      if (seen.length >= maxRoutes) break;
    }
    final suffix = rIndices.length > seen.length && seen.length == maxRoutes ? ' 等' : '';
    return '${seen.join(", ")}$suffix';
  }

  /// Instant search across ALL real HK stops + curated HK landmarks
  /// Supports both Chinese and English (shorthands like TST/CWB/MK, space-insensitive
  /// like "tsimshatsui"/"mongkok", suffix stripping like "Central Station", multi-word tokens).
  List<TransitPlace> searchStops(
    String query, {
    PlaceCategory? categoryFilter,
    int limit = 60,
  }) {
    final qRaw = query.trim();

    // Dedicated landmark filter: search curated HK landmarks directly
    if (categoryFilter == PlaceCategory.landmark) {
      return searchHkLandmarks(qRaw, limit: limit);
    }

    final matched = <(DbStop, int score)>[];

    if (qRaw.isEmpty) {
      final landmarks = categoryFilter == null
          ? searchHkLandmarks('', limit: min(14, limit))
          : const <TransitPlace>[];
      for (final s in stops) {
        if (categoryFilter != null && s.primaryCategory != categoryFilter) {
          continue;
        }
        final routeCount = stopToRoutes[s.idx].length;
        if (s.isMtr || routeCount >= 14) {
          matched.add((s, s.isMtr ? 1000 + routeCount : routeCount));
        }
      }
      matched.sort((a, b) => b.$2.compareTo(a.$2));
      final remaining = max(0, limit - landmarks.length);
      final stopPlaces = matched
          .take(remaining)
          .map((e) => TransitPlace.fromDbStop(
                e.$1,
                routePreview: routePreviewForStop(e.$1.idx),
              ))
          .toList();
      return [...landmarks, ...stopPlaces];
    }

    final normQ = normalizeSearchText(qRaw);
    // Strip common English transit suffixes ("central station" -> "central", "sha tin mtr" -> "sha tin")
    final strippedQ = normQ
        .replaceAll(RegExp(r'\b(mtr|station|bus stop|minibus stop|stop|terminus|interchange)\b'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    // Strip common Chinese MTR prefixes/suffixes ("銅鑼灣站" -> "銅鑼灣", "港鐵旺角站" -> "旺角")
    final zhMtrStripped = normQ
        .replaceFirst(RegExp(r'^(港鐵|地鐵|mtr)\s*'), '')
        .replaceFirst(RegExp(r'(港鐵站|地鐵站|站)$'), '')
        .trim();
    final hasZhMtrHint =
        normQ.startsWith('港鐵') || normQ.startsWith('地鐵') || normQ.endsWith('站');
    final effectiveQ = strippedQ.isNotEmpty ? strippedQ : normQ;
    final expandedQ = kHkEnglishShorthands[effectiveQ] ?? effectiveQ;
    final compactQ = expandedQ.replaceAll(' ', '');
    final tokens = expandedQ.split(' ').where((t) => t.isNotEmpty).toList();
    final qUpper = qRaw.toUpperCase();

    // Include matching landmarks first when no category filter is set
    final landmarkHits = categoryFilter == null
        ? searchHkLandmarks(qRaw, limit: 16)
        : const <TransitPlace>[];

    // 1. Check if user typed a route number (e.g. "68k", "980x", "296d", "a22")
    final routeStopHits = <int>{};
    if (qRaw.length <= 5 && RegExp(r'^[a-zA-Z0-9]+$').hasMatch(qRaw)) {
      for (final r in routes) {
        if (r.routeNo.toUpperCase() == qUpper) {
          for (final sIdx in r.stopIndices) {
            routeStopHits.add(sIdx);
          }
        }
      }
    }

    for (final s in stops) {
      if (categoryFilter != null && s.primaryCategory != categoryFilter) {
        continue;
      }
      final zh = normalizeSearchText(s.nameZh);
      final zhWithSta = s.isMtr ? '$zh站' : zh;
      final en = normalizeSearchText(s.nameEn);
      final enCompact = en.replaceAll(' ', '');
      int score = 0;

      if (s.isMtr && s.stopId == qUpper) {
        score = 600;
      } else if (s.isMtr &&
          zhMtrStripped.isNotEmpty &&
          (zh == zhMtrStripped || zhWithSta == normQ)) {
        score = hasZhMtrHint ? 600 : 540;
      } else if (zh == normQ ||
          zh == effectiveQ ||
          en == expandedQ ||
          (compactQ.length >= 3 && enCompact == compactQ)) {
        score = 520;
      } else if (zh.startsWith(normQ) ||
          zh.startsWith(effectiveQ) ||
          (s.isMtr && zhMtrStripped.length >= 2 && zh.startsWith(zhMtrStripped)) ||
          en.startsWith(expandedQ) ||
          (compactQ.length >= 3 && enCompact.startsWith(compactQ))) {
        score = 320;
      } else if (zh.contains(normQ) ||
          zh.contains(effectiveQ) ||
          (s.isMtr && zhMtrStripped.length >= 2 && zh.contains(zhMtrStripped)) ||
          en.contains(expandedQ) ||
          (compactQ.length >= 3 && enCompact.contains(compactQ))) {
        score = 170;
      } else if (tokens.length > 1 &&
          tokens.every((t) => en.contains(t) || zh.contains(t))) {
        score = 140;
      } else if (routeStopHits.contains(s.idx)) {
        score = 120;
      }

      if (score > 0) {
        if (s.isMtr) score += 70;
        score += min(40, stopToRoutes[s.idx].length);
        matched.add((s, score));
      }
    }

    matched.sort((a, b) => b.$2.compareTo(a.$2));
    // Separate exact MTR station matches (score >= 520) so searching "Mong Kok" or "TST"
    // surfaces the MTR station immediately alongside matching landmarks
    final topExactStops = matched
        .where((e) => e.$2 >= 520)
        .take(4)
        .map((e) => TransitPlace.fromDbStop(
              e.$1,
              routePreview: routePreviewForStop(e.$1.idx),
            ))
        .toList();
    final topExactIds = topExactStops.map((e) => e.id).toSet();
    final restStops = matched
        .where((e) => !topExactIds.contains('stop-${e.$1.stopId}'))
        .take(max(10, limit - landmarkHits.length - topExactStops.length))
        .map((e) => TransitPlace.fromDbStop(
              e.$1,
              routePreview: routePreviewForStop(e.$1.idx),
            ))
        .toList();
    return [...topExactStops, ...landmarkHits, ...restStops];
  }

  /// Helper to find a default MTR station by code (e.g. 'SHT', 'CEN')
  TransitPlace? getStopPlaceById(String stopId) {
    final idx = stopIdToIdx[stopId];
    if (idx == null) return null;
    return TransitPlace.fromDbStop(
      stops[idx],
      routePreview: routePreviewForStop(idx),
    );
  }

  /// Display name for a route (e.g. "東鐵綫" for MTR, "258D" for bus/GMB)
  String routeDisplayName(DbRoute r) {
    if (r.mode == TransportMode.mtr) {
      return mtrLineNames[r.routeNo] ?? r.routeNo;
    }
    return r.routeNo;
  }

  /// Returns true when [routeIdx] is marked hidden (`"hd": 1`) in `route_flags.json`.
  bool isRouteHidden(int routeIdx) =>
      ZoneService.instance.isRouteHidden(routeIdx);

  List<DbRoute>? _indexedRoutes;
  int _indexedRoutesLen = -1;
  final Map<int, List<DbRoute>> _routesByOpCode = {};
  final Map<String, List<DbRoute>> _routesByOpAndNo = {};
  final Map<TransportMode, List<DbRoute>> _routesByMode = {};

  void _ensureRouteIndices() {
    if (identical(_indexedRoutes, routes) && _indexedRoutesLen == routes.length) {
      return;
    }
    _routesByOpCode.clear();
    _routesByOpAndNo.clear();
    _routesByMode.clear();
    for (final r in routes) {
      (_routesByOpCode[r.opCode] ??= <DbRoute>[]).add(r);
      (_routesByOpAndNo['${r.opCode}|${r.routeNo}'] ??= <DbRoute>[]).add(r);
      (_routesByMode[r.mode] ??= <DbRoute>[]).add(r);
    }
    _indexedRoutes = routes;
    _indexedRoutesLen = routes.length;
  }

  /// Search all real HK routes (KMB, CTB, MTR, LWB, GMB, etc.) by route number,
  /// origin/destination, or MTR Chinese line name
  List<DbRoute> searchRoutes(
    String query, {
    TransportMode? modeFilter,
    int limit = 100,
  }) {
    _ensureRouteIndices();
    final q = query.trim().toLowerCase();
    final scored = <(DbRoute, int)>[];

    final Iterable<DbRoute> candidateRoutes;
    if (modeFilter == null) {
      candidateRoutes = routes;
    } else if (modeFilter == TransportMode.kmb ||
        modeFilter == TransportMode.ctb) {
      candidateRoutes = [
        ...?_routesByMode[modeFilter],
        ...?_routesByMode[TransportMode.kmbCtb],
      ];
    } else {
      candidateRoutes = _routesByMode[modeFilter] ?? const [];
    }

    for (final r in candidateRoutes) {
      if (isRouteHidden(r.idx)) continue;
      final rNo = r.routeNo.toLowerCase();
      final disp = routeDisplayName(r).toLowerCase();
      final orig = r.origZh.toLowerCase();
      final dest = r.destZh.toLowerCase();

      if (q.isEmpty) {
        // Prioritize MTR + main serviceType=1 routes
        int base = r.mode == TransportMode.mtr
            ? 500
            : (r.serviceType == '1' ? 100 : 10);
        scored.add((r, base));
        continue;
      }

      int score = 0;
      if (rNo == q || disp == q) {
        score = 1000;
      } else if (rNo.startsWith(q) || disp.startsWith(q)) {
        score = 600;
      } else if (rNo.contains(q) || disp.contains(q)) {
        score = 350;
      } else if (orig.contains(q) || dest.contains(q)) {
        score = 200;
      }

      if (score > 0) {
        if (r.serviceType == '1') score += 40;
        if (r.mode == TransportMode.mtr) score += 30;
        scored.add((r, score));
      }
    }

    scored.sort((a, b) {
      if (b.$2 != a.$2) return b.$2.compareTo(a.$2);
      return a.$1.routeNo.compareTo(b.$1.routeNo);
    });
    return scored.take(limit).map((e) => e.$1).toList();
  }

  /// Unified route deduplication key:
  /// - Operator group: KMB/LWB/CTB/kmbCtb share one franchised-bus group;
  ///   GMB uses `opCode` (falling back to `gtfsId` only if `destZh` is empty)
  ///   so same-route GMB variants with different `gtfsId` merge while
  ///   cross-region same-number routes (different destinations) stay separate;
  ///   all other modes use `opCode`.
  /// - `routeNo` + `bound` (or canonical destination when `normDest` is present) + normalized `destZh`.
  static String routeDedupeKey(DbRoute r) {
    var normDest = StopMerger.normalizeStopName(r.destZh);
    for (final suffix in const ['公共運輸交匯處', '巴士總站', '總站', '港鐵站', '鐵路站', '站']) {
      if (normDest.endsWith(suffix) && normDest.length > suffix.length + 1) {
        normDest = normDest.substring(0, normDest.length - suffix.length);
      }
    }
    final String opGroup;
    switch (r.mode) {
      case TransportMode.kmb:
      case TransportMode.lwb:
      case TransportMode.ctb:
      case TransportMode.kmbCtb:
        opGroup = 'BUS';
        break;
      case TransportMode.gmb:
        opGroup = normDest.isEmpty
            ? 'GMB_${r.opCode}_${r.gtfsId}'
            : 'GMB_${r.opCode}';
        break;
      default:
        opGroup = 'OP_${r.opCode}';
        break;
    }
    final boundKey = normDest.isNotEmpty ? 'DEST' : r.bound.trim().toUpperCase();
    return '$opGroup|${r.routeNo.trim().toUpperCase()}|$boundKey|$normDest';
  }

  /// Maximum number of extra stops allowed when merging a special-departure
  /// variant whose remaining stops form an ordered superset/subsequence.
  static const int kPostBoardingMaxExtraStops = 4;

  /// Maximum fraction of the longer remaining stop list that may be extra stops.
  static const double kPostBoardingMaxExtraRatio = 0.40;

  /// Minimum remaining stop count required before applying the subsequence rule;
  /// shorter remainders merge only when identical.
  static const int kPostBoardingMinRemainderForSubseq = 4;

  static String _postBoardingOpGroup(DbRoute r) {
    return (r.mode == TransportMode.kmb ||
            r.mode == TransportMode.lwb ||
            r.mode == TransportMode.ctb ||
            r.mode == TransportMode.kmbCtb)
        ? 'BUS'
        : 'OP_${r.opCode}';
  }

  /// Post-boarding merge key for a route at a specific boarding stop:
  /// two routes of the same (opGroup, routeNo) that share identical normalized
  /// remaining stops after [stop] (differing only in origin) produce the same key.
  String postBoardingKey(DbRoute r, DbStop stop) {
    final pos = r.stopIndices.indexOf(stop.idx);
    final rem = pos < 0
        ? StopMerger.normalizeStopName(r.destZh)
        : r.stopIndices
            .sublist(pos + 1)
            .map((i) => StopMerger.normalizeStopName(stops[i].nameZh))
            .join('|');
    return '${_postBoardingOpGroup(r)}|${r.routeNo.trim().toUpperCase()}|$rem';
  }

  /// Returns `true` if [a] boarded at [stopA] and [b] boarded at [stopB]
  /// should be merged into a single route entry:
  /// - Same operator group and route number.
  /// - Both boarding stops exist in their respective route's stop list.
  /// - Fare at the boarding stop and at the final stop match.
  /// - Either the normalized remaining stop lists are identical, OR:
  ///   - Neither route is circular (nor has normalized origin == destination).
  ///   - Neither remainder contains duplicate stop names.
  ///   - Both remainders have at least [kPostBoardingMinRemainderForSubseq] stops.
  ///   - Both share the same normalized final destination (last remaining stop).
  ///   - The shorter remainder is an ordered subsequence of the longer one, with
  ///     `extra <= kPostBoardingMaxExtraStops` and
  ///     `extra <= longer.length * kPostBoardingMaxExtraRatio`.
  bool postBoardingCompatible(
    DbRoute a,
    DbStop stopA,
    DbRoute b,
    DbStop stopB,
  ) {
    if (_postBoardingOpGroup(a) != _postBoardingOpGroup(b)) return false;
    if (a.routeNo.trim().toUpperCase() != b.routeNo.trim().toUpperCase()) {
      return false;
    }

    final posA = a.stopIndices.indexOf(stopA.idx);
    final posB = b.stopIndices.indexOf(stopB.idx);
    if (posA < 0 || posB < 0) return false;

    final fareABoard = a.fareAtPosition(posA);
    final fareBBoard = b.fareAtPosition(posB);
    final fareAEnd = a.fareAtPosition(a.stopIndices.length - 1);
    final fareBEnd = b.fareAtPosition(b.stopIndices.length - 1);
    if ((fareABoard - fareBBoard).abs() > 0.001 ||
        (fareAEnd - fareBEnd).abs() > 0.001) {
      return false;
    }

    final remA = a.stopIndices
        .sublist(posA + 1)
        .map((i) => StopMerger.normalizeStopName(stops[i].nameZh))
        .toList();
    final remB = b.stopIndices
        .sublist(posB + 1)
        .map((i) => StopMerger.normalizeStopName(stops[i].nameZh))
        .toList();

    // Identical remainders always merge (old rule).
    if (remA.length == remB.length) {
      var identical = true;
      for (int i = 0; i < remA.length; i++) {
        if (remA[i] != remB[i]) {
          identical = false;
          break;
        }
      }
      if (identical) return true;
    }

    // Subsequence rule guards.
    if (remA.length < kPostBoardingMinRemainderForSubseq ||
        remB.length < kPostBoardingMinRemainderForSubseq) {
      return false;
    }
    if (remA.last != remB.last) return false;

    bool isCircularRoute(DbRoute r) {
      if (r.isCircular) return true;
      final normOrig = StopMerger.normalizeStopName(r.origZh);
      final normDest = StopMerger.normalizeStopName(r.destZh);
      return normOrig.isNotEmpty && normOrig == normDest;
    }

    if (isCircularRoute(a) || isCircularRoute(b)) return false;

    final remIdxA = a.stopIndices.sublist(posA + 1);
    final remIdxB = b.stopIndices.sublist(posB + 1);
    if (remIdxA.toSet().length != remIdxA.length ||
        remIdxB.toSet().length != remIdxB.length) {
      return false;
    }

    final shorter = remA.length <= remB.length ? remA : remB;
    final longer = remA.length <= remB.length ? remB : remA;
    final extra = longer.length - shorter.length;
    if (extra > kPostBoardingMaxExtraStops) return false;
    if (extra > longer.length * kPostBoardingMaxExtraRatio) return false;

    int si = 0;
    for (int li = 0; li < longer.length && si < shorter.length; li++) {
      if (longer[li] == shorter[si]) {
        si++;
      }
    }
    return si == shorter.length;
  }

  static String _shortenExtraStopName(String raw) {
    var s = raw.trim();
    // Strip parenthetical qualifiers like (落客站)
    s = s.replaceAll(RegExp(r'\s*[（(][^()（）]*[）)]'), '').trim();
    // If it contains 轉車站 followed by extra estate/building details, keep up to 轉車站
    final hubIdx = s.indexOf('轉車站');
    if (hubIdx >= 0 && s.length > 8) {
      s = s.substring(0, hubIdx + 3);
    } else if (s.contains('-') && s.length > 8) {
      s = s.split('-').first.trim();
    }
    if (s.length > 8) {
      s = s.substring(0, 8);
    }
    return s;
  }

  /// Returns the display names of extra stops served by [peers] after their
  /// boarding stop that are not in [primary]'s remainder after [primaryStop].
  List<String> extraStopsForPeers(
    DbRoute primary,
    DbStop primaryStop,
    Iterable<(DbRoute, DbStop)> peers, {
    bool isEn = false,
  }) {
    final pPos = primary.stopIndices.indexOf(primaryStop.idx);
    if (pPos < 0) return const [];
    final primaryRem = primary.stopIndices
        .sublist(pPos + 1)
        .map((i) => StopMerger.normalizeStopName(stops[i].nameZh))
        .toSet();

    final seenExtra = <String>{};
    final out = <String>[];
    for (final peer in peers) {
      final pr = peer.$1;
      final pst = peer.$2;
      final pos = pr.stopIndices.indexOf(pst.idx);
      if (pos < 0) continue;
      for (final sIdx in pr.stopIndices.sublist(pos + 1)) {
        final s = stops[sIdx];
        final norm = StopMerger.normalizeStopName(s.nameZh);
        if (!primaryRem.contains(norm) && seenExtra.add(norm)) {
          final rawName = isEn && s.nameEn.isNotEmpty ? s.nameEn : s.nameZh;
          final shortName = isEn ? rawName : _shortenExtraStopName(rawName);
          if (seenExtra.add('disp:$shortName')) {
            out.add(shortName);
          }
        }
      }
    }
    return out;
  }

  /// Shared grouping helper used by nearby map, stop route lookup, and cluster
  /// counts. Prefers `serviceType == '1'` as primary, picks the earliest
  /// boarding stop per route within the candidate set, merges post-boarding
  /// compatible (or force-merged) items into `peers`, and keeps incompatible
  /// ones in `variants`.
  List<({T primary, List<T> variants, List<T> peers})>
      groupPostBoardingEntries<T>(
    Iterable<T> items,
    DbRoute Function(T item) routeOf,
    DbStop Function(T item) stopOf, {
    bool Function(T existing, T candidate)? preferCandidate,
  }) {
    // Pick one canonical boarding stop per route.idx (earliest position in
    // route.stopIndices) so clusters containing adjacent same-name stops
    // (e.g. 269D at 城門隧道轉車站) compare consistent remainders.
    final canonicalByRouteIdx = <int, T>{};
    for (final item in items) {
      final r = routeOf(item);
      final st = stopOf(item);
      final existing = canonicalByRouteIdx[r.idx];
      if (existing == null) {
        canonicalByRouteIdx[r.idx] = item;
      } else {
        final curPos = r.stopIndices.indexOf(stopOf(existing).idx);
        final newPos = r.stopIndices.indexOf(st.idx);
        if (newPos >= 0 && (curPos < 0 || newPos < curPos)) {
          canonicalByRouteIdx[r.idx] = item;
        }
      }
    }

    final deduped = dedupeRouteItems<T>(
      canonicalByRouteIdx.values,
      routeOf,
      preferCandidate: preferCandidate,
    );

    bool areCompatible(DbRoute rA, DbStop sA, DbRoute rB, DbStop sB) {
      if (isForceMerged(rA.idx, rB.idx)) return true;
      return postBoardingCompatible(rA, sA, rB, sB);
    }

    final groups = <({T primary, List<T> variants, List<T> peers})>[];
    for (final entry in deduped) {
      final pRoute = routeOf(entry.primary);
      final pStop = stopOf(entry.primary);

      int? matchIdx;
      for (int i = 0; i < groups.length; i++) {
        if (areCompatible(
          routeOf(groups[i].primary),
          stopOf(groups[i].primary),
          pRoute,
          pStop,
        )) {
          matchIdx = i;
          break;
        }
      }

      if (matchIdx != null) {
        final target = groups[matchIdx];
        final tRoute = routeOf(target.primary);
        final tStop = stopOf(target.primary);
        target.peers.add(entry.primary);
        for (final v in entry.variants) {
          final vr = routeOf(v);
          final vst = stopOf(v);
          if (areCompatible(tRoute, tStop, vr, vst)) {
            target.peers.add(v);
          } else if (!target.variants.any(
            (u) => areCompatible(routeOf(u), stopOf(u), vr, vst),
          )) {
            target.variants.add(v);
          }
        }
        continue;
      }

      final peers = <T>[];
      final uniqueVariants = <T>[];
      for (final v in entry.variants) {
        final vr = routeOf(v);
        final vst = stopOf(v);
        if (areCompatible(pRoute, pStop, vr, vst)) {
          peers.add(v);
        } else if (!uniqueVariants.any(
          (u) => areCompatible(routeOf(u), stopOf(u), vr, vst),
        )) {
          uniqueVariants.add(v);
        }
      }
      groups.add((
        primary: entry.primary,
        variants: uniqueVariants,
        peers: peers,
      ));
    }

    return groups;
  }

  /// Deduplicates [routes] using [routeDedupeKey], preferring `serviceType == '1'`
  /// as [DeduplicatedRoute.primary] and recording all other variants in [DeduplicatedRoute.variants].
  static List<DeduplicatedRoute> dedupeRoutes(Iterable<DbRoute> routes) {
    final items = dedupeRouteItems<DbRoute>(routes, (r) => r);
    return items
        .map((e) => DeduplicatedRoute(primary: e.primary, variants: e.variants))
        .toList();
  }

  /// Generic deduplication helper that preserves associated payloads (e.g. nearest stop/distance).
  static List<({T primary, List<T> variants})> dedupeRouteItems<T>(
    Iterable<T> items,
    DbRoute Function(T item) routeOf, {
    bool Function(T existing, T candidate)? preferCandidate,
  }) {
    final order = <String>[];
    final primaries = <String, T>{};
    final variantsMap = <String, List<T>>{};

    for (final item in items) {
      final r = routeOf(item);
      final k = routeDedupeKey(r);
      final existing = primaries[k];
      if (existing == null) {
        order.add(k);
        primaries[k] = item;
        variantsMap[k] = <T>[];
      } else {
        final existingRoute = routeOf(existing);
        final bool swap;
        if (existingRoute.serviceType != '1' && r.serviceType == '1') {
          swap = true;
        } else if (existingRoute.serviceType == '1' && r.serviceType != '1') {
          swap = false;
        } else if (preferCandidate != null) {
          swap = preferCandidate(existing, item);
        } else {
          swap = false;
        }

        if (swap) {
          if (existingRoute.idx != r.idx) {
            variantsMap[k]!.add(existing);
          }
          primaries[k] = item;
        } else if (existingRoute.idx != r.idx) {
          variantsMap[k]!.add(item);
        }
      }
    }

    return [
      for (final k in order)
        (primary: primaries[k] as T, variants: variantsMap[k]!),
    ];
  }

  /// All real boardable routes passing through a given stop index (deduplicated
  /// including post-boarding merge for compatible routes).
  List<DbRoute> getRoutesForStop(int stopIdx) {
    final st = stops[stopIdx];
    final raw = [
      for (final rIdx in stopToRoutes[stopIdx])
        if (routes[rIdx].boardableAt(stopIdx)) routes[rIdx],
    ];
    return groupPostBoardingEntries<DbRoute>(
      raw,
      (r) => r,
      (_) => st,
    ).map((e) => e.primary).toList();
  }

  /// Find all stops and deduplicated routes within [radiusMeters] of (lat, lng)
  ({List<(DbStop stop, double distM)> nearbyStops, List<(DbRoute route, DbStop nearestStop, double distM)> nearbyRoutes})
      findStopsAndRoutesInRadius(
    double lat,
    double lng,
    double radiusMeters, {
    Set<TransportMode>? enabledModes,
  }) {
    final raw = findNearbyStops(lat, lng, radiusMeters);
    final stopsRes = <(DbStop, double)>[];
    final candidateRoutes = <(DbRoute, DbStop, double)>[];

    bool modeOk(TransportMode m) {
      if (enabledModes == null) return true;
      if (enabledModes.isEmpty) return false;
      if (m == TransportMode.kmbCtb) {
        return enabledModes.contains(TransportMode.kmb) ||
            enabledModes.contains(TransportMode.ctb);
      }
      return enabledModes.contains(m);
    }

    for (final item in raw) {
      final s = stops[item.$1];
      final d = item.$2;
      bool stopHasAllowedMode = false;
      for (final rIdx in stopToRoutes[s.idx]) {
        final r = routes[rIdx];
        if (!modeOk(r.mode)) continue;
        if (!r.boardableAt(s.idx)) continue;
        stopHasAllowedMode = true;
        candidateRoutes.add((r, s, d));
      }
      if (stopHasAllowedMode) {
        stopsRes.add((s, d));
      }
    }

    final grouped = groupPostBoardingEntries<(DbRoute, DbStop, double)>(
      candidateRoutes,
      (e) => e.$1,
      (e) => e.$2,
      preferCandidate: (existing, cand) => cand.$3 < existing.$3,
    );
    final routesRes = grouped.map((e) => e.primary).toList()
      ..sort((a, b) => a.$3.compareTo(b.$3));

    return (nearbyStops: stopsRes, nearbyRoutes: routesRes);
  }

  /// Official KMB/LWB BBI partners for a given directional routeIdx
  List<(DbRoute targetRoute, String ruleCode)> getBbiPartners(
    int routeIdx, {
    int limit = 40,
  }) {
    final map = kmbBbi[routeIdx];
    if (map == null || map.isEmpty) return [];
    final seen = <String>{};
    final out = <(DbRoute, String)>[];
    for (final entry in map.entries) {
      if (entry.key < 0 || entry.key >= routes.length) continue;
      final r2 = routes[entry.key];
      final key = '${r2.routeNo}|${r2.destZh}';
      if (seen.add(key)) {
        out.add((r2, entry.value));
      }
      if (out.length >= limit) break;
    }
    return out;
  }

  static bool _isSameDirectionTermini(DbRoute a, DbRoute b) {
    final aOrig = DbRoute.normalizeTerminusStem(a.origZh);
    final aDest = DbRoute.normalizeTerminusStem(a.destZh);
    if (aOrig.isEmpty || aDest.isEmpty || aOrig == aDest) return false;
    return aOrig == DbRoute.normalizeTerminusStem(b.origZh) &&
        aDest == DbRoute.normalizeTerminusStem(b.destZh);
  }

  /// Find the opposite-direction counterpart of [r] (e.g. KMB 1 O <-> I, MTR EAL 金鐘<->羅湖).
  /// Returns null for circular routes or unidirectional special departures.
  DbRoute? findOppositeRoute(DbRoute r) {
    if (r.isCircular) return null;
    _ensureRouteIndices();
    final List<DbRoute> bucket;
    if (r.mode == TransportMode.ferry || r.mode == TransportMode.starFerry) {
      bucket = _routesByOpCode[r.opCode] ?? const [];
    } else {
      bucket = _routesByOpAndNo['${r.opCode}|${r.routeNo}'] ?? const [];
    }
    return findOppositeRouteIn(r, bucket);
  }

  /// Same as [findOppositeRoute] over an explicit [candidates] collection.
  static DbRoute? findOppositeRouteIn(DbRoute r, Iterable<DbRoute> candidates) {
    if (r.isCircular) return null;

    // 1. Exact GTFS route group match with opposite bound (works accurately for KMB/CTB/LWB/GMB/joint)
    if (r.gtfsId.isNotEmpty) {
      DbRoute? fallback;
      for (final cand in candidates) {
        if (cand.idx == r.idx || cand.isCircular) continue;
        if (cand.opCode == r.opCode &&
            cand.routeNo == r.routeNo &&
            cand.gtfsId == r.gtfsId &&
            cand.bound != r.bound &&
            !_isSameDirectionTermini(r, cand)) {
          if (cand.serviceType == r.serviceType) return cand;
          fallback ??= cand;
        }
      }
      if (fallback != null) return fallback;
    }

    // 2. Exact swapped origin <-> destination (ideal for MTR branches like 金鐘<->落馬洲, 調景嶺<->康城)
    for (final cand in candidates) {
      if (cand.idx == r.idx || cand.isCircular) continue;
      if (cand.opCode == r.opCode &&
          cand.routeNo == r.routeNo &&
          cand.origZh == r.destZh &&
          cand.destZh == r.origZh) {
        if (cand.serviceType == r.serviceType) return cand;
      }
    }
    for (final cand in candidates) {
      if (cand.idx == r.idx || cand.isCircular) continue;
      if (cand.opCode == r.opCode &&
          cand.routeNo == r.routeNo &&
          cand.origZh == r.destZh &&
          cand.destZh == r.origZh) {
        return cand;
      }
    }

    // 2b. Ferries: match by swapped origZh <-> destZh even when routeNo differs (A-B vs B-A)
    if (r.mode == TransportMode.ferry || r.mode == TransportMode.starFerry) {
      DbRoute? sameServiceFallback;
      DbRoute? anyFallback;
      for (final cand in candidates) {
        if (cand.idx == r.idx || cand.isCircular) continue;
        if (cand.opCode == r.opCode &&
            cand.mode == r.mode &&
            cand.origZh == r.destZh &&
            cand.destZh == r.origZh) {
          if (cand.serviceType == r.serviceType &&
              cand.stopIndices.length == r.stopIndices.length) {
            return cand;
          }
          if (cand.serviceType == r.serviceType) {
            sameServiceFallback ??= cand;
          }
          anyFallback ??= cand;
        }
      }
      if (sameServiceFallback != null) return sameServiceFallback;
      if (anyFallback != null) return anyFallback;
    }

    // 3. Unique opposite bound within same opCode + routeNo + serviceType
    final boundMatches = candidates
        .where((cand) =>
            cand.idx != r.idx &&
            !cand.isCircular &&
            cand.opCode == r.opCode &&
            cand.routeNo == r.routeNo &&
            cand.serviceType == r.serviceType &&
            cand.bound != r.bound &&
            !_isSameDirectionTermini(r, cand))
        .toList();
    if (boundMatches.length == 1) return boundMatches.first;

    // 4. Fallback: same routeNo + operator, opposite bound, when gtfsId differs (only if unique)
    final crossGtfsMatches = candidates
        .where((cand) =>
            cand.idx != r.idx &&
            !cand.isCircular &&
            cand.opCode == r.opCode &&
            cand.routeNo == r.routeNo &&
            cand.bound != r.bound &&
            !_isSameDirectionTermini(r, cand))
        .toList();
    if (crossGtfsMatches.length == 1) return crossGtfsMatches.first;

    return null;
  }

  /// Validates a compressed `hk_transit_db.bin` payload before use.
  /// Returns `null` if valid, or a descriptive failure reason string.
  static String? validateDbBytes(
    Uint8List bytes, {
    int baselineStops = 14885,
    int baselineRoutes = 3591,
    int baselineMtrFares = 13482,
  }) {
    try {
      final decoded = _decodeCompressedJson(bytes);
      final rawStops = decoded['stops'];
      final rawRoutes = decoded['routes'];
      final rawMtrFares = decoded['mtrFares'];
      if (rawStops is! List || rawRoutes is! List || rawMtrFares is! Map) {
        return 'missing_required_sections';
      }
      if (rawStops.isEmpty || rawRoutes.isEmpty || rawMtrFares.isEmpty) {
        return 'empty_section';
      }
      if (rawStops.length < (baselineStops * 0.5).floor() ||
          rawStops.length > (baselineStops * 1.5).ceil()) {
        return 'stops_count_out_of_range (${rawStops.length} vs $baselineStops)';
      }
      if (rawRoutes.length < (baselineRoutes * 0.5).floor() ||
          rawRoutes.length > (baselineRoutes * 1.5).ceil()) {
        return 'routes_count_out_of_range (${rawRoutes.length} vs $baselineRoutes)';
      }
      if (rawMtrFares.length < (baselineMtrFares * 0.5).floor() ||
          rawMtrFares.length > (baselineMtrFares * 1.5).ceil()) {
        return 'mtr_fares_count_out_of_range (${rawMtrFares.length} vs $baselineMtrFares)';
      }

      final ops = <int>{};
      for (final r in rawRoutes) {
        if (r is! List || r.length < 10) return 'malformed_route_row';
        final opCode = (r[0] as num).toInt();
        ops.add(opCode);
        final fares = r[8];
        if (fares is! List) return 'malformed_route_fares';
        for (final f in fares) {
          final v = (f as num).toDouble();
          if (v.isNaN || v.isInfinite || v < 0) {
            return 'invalid_route_fare';
          }
        }
      }
      // Core operators: KMB (0), CTB (1), MTR (2)
      for (final reqOp in const [0, 1, 2]) {
        if (!ops.contains(reqOp)) {
          return 'missing_required_operator ($reqOp)';
        }
      }

      for (final entry in rawMtrFares.values) {
        if (entry is! List || entry.length < 4) return 'malformed_mtr_fare';
        for (var i = 0; i < 4; i++) {
          final v = (entry[i] as num).toDouble();
          if (v.isNaN || v.isInfinite || v < 0) {
            return 'invalid_mtr_fare';
          }
        }
      }
      return null;
    } catch (e) {
      return 'decode_error: $e';
    }
  }
}

/// Returns true if [hkTime] (Asia/Hong_Kong local time) is a working day:
/// Monday–Friday and not a public holiday in [holidays].
bool isHkWorkingDay(DateTime hkTime, {Set<String>? holidays}) {
  if (hkTime.weekday < DateTime.monday || hkTime.weekday > DateTime.friday) {
    return false;
  }
  final hols = holidays ?? TransitDatabase.instance.holidays;
  final yyyymmdd =
      '${hkTime.year}${hkTime.month.toString().padLeft(2, "0")}${hkTime.day.toString().padLeft(2, "0")}';
  return !hols.contains(yyyymmdd);
}
