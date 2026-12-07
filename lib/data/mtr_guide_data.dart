import 'dart:convert';
import 'dart:math';
import 'package:flutter/services.dart';
import '../models/transit_models.dart';
import '../services/app_prefs.dart';
import '../services/hot_update_service.dart';
import '../services/elevation_service.dart';
import '../services/transit_database.dart';
import '../services/walk_matrix.dart';
import '../services/zone_service.dart';

class WalkBarrierEntry {
  final String zhStop;
  final double lat;
  final double lng;
  final double radiusM;
  final double destLat;
  final double destLng;
  final double destRadiusM;
  final double factor;
  final int minMeters;
  final String note;

  const WalkBarrierEntry({
    required this.zhStop,
    required this.lat,
    required this.lng,
    required this.radiusM,
    required this.destLat,
    required this.destLng,
    required this.destRadiusM,
    required this.factor,
    this.minMeters = 0,
    this.note = '',
  });
}

class MtrExitInfo {
  final String code;
  final double lat;
  final double lng;

  const MtrExitInfo({
    required this.code,
    required this.lat,
    required this.lng,
  });
}

class MtrInterchangeGuide {
  final int walkMinutes;
  final bool isCrossPlatform;

  const MtrInterchangeGuide({
    required this.walkMinutes,
    this.isCrossPlatform = false,
  });
}

class RealisticWalkEstimate {
  final int walkMeters; // Realistic street-path distance in meters
  final int minutes; // Realistic HK walking duration (crowds, lights, slopes)
  final bool hasSlope;
  final bool isCrowdedArea;
  final String detailNote;
  final String tagSummary;

  /// Ranking-only terrain penalty (convex climb / linear descent). Never part
  /// of [minutes] / displayed time.
  final double climbPenaltyMin;

  /// Signed elevation change (m), to - from; null when elevation unknown.
  final int? dhMeters;

  /// dh / straight-line metres (positive = uphill); 0 when unknown.
  final double gradient;

  /// Ascent with gradient >= [MtrGuideData.kHardSlopeGradient]: candidate is
  /// invalid (planner falls back to the lowest-gradient one if all are).
  final bool hardSlope;

  const RealisticWalkEstimate({
    required this.walkMeters,
    required this.minutes,
    required this.hasSlope,
    required this.isCrowdedArea,
    required this.detailNote,
    this.tagSummary = '',
    this.climbPenaltyMin = 0.0,
    this.dhMeters,
    this.gradient = 0.0,
    this.hardSlope = false,
  });
}

/// Realistic Hong Kong walking estimator & official LandsD MTR exit + interchange durations.
class MtrGuideData {
  /// Deep / multi-level MTR stations where platform <-> exit access takes extra time (minutes)
  static const Map<String, double> deepStationExtraMin = {
    'ADM': 2.5, // 金鐘超級轉車站
    'HKU': 3.0, // 香港大學站（深層高速升降機）
    'SYP': 3.0, // 西營盤站（長通道及升降機）
    'HOM': 2.5, // 何文田站（多層扶手電梯）
    'EXC': 2.5, // 會展站
    'HOK': 2.0, // 香港站
    'CEN': 2.0, // 中環站
    'KOW': 2.0, // 九龍站
    'QUB': 2.5, // 鰂魚涌站
    'ETS': 2.0, // 尖東站
  };

  /// Ground / elevated stations with quick concourse-to-platform access (~1 min)
  static const Set<String> surfaceOrElevatedStations = {
    'SHT', 'FOT', 'UNI', 'TAP', 'TWO', 'FAN', 'SHS', 'LOW', 'TAW',
    'KOB', 'NTK', 'KWT', 'KOT', 'HFC', 'CHW', 'TIS', 'YUL', 'LOP',
    'TUM', 'SIH', 'KSR', 'TWW', 'TSW', 'TSY', 'SUN', 'TUC', 'DIS',
    'KWF', 'KWH', 'LAK', 'MKK', 'CTW', 'STW', 'CIO', 'SHM',
    'TSH', 'HEO', 'MOS', 'WKS', 'HIK', 'OCP', 'WCH',
  };

  /// Real station-specific MTR interchange walking times.
  static MtrInterchangeGuide lookupInterchange(
    String stationCode,
    String fromLine,
    String toLine,
  ) {
    final pair = [fromLine, toLine]..sort();
    final key = '$stationCode|${pair[0]}-${pair[1]}';
    final specific = _interchanges[key];
    if (specific != null) return specific;

    if ((stationCode == 'CEN' && (toLine == 'TCL' || toLine == 'AEL')) ||
        (stationCode == 'HOK' && (toLine == 'ISL' || toLine == 'TWL'))) {
      return const MtrInterchangeGuide(walkMinutes: 7);
    }
    if ((stationCode == 'TST' && toLine == 'TML') ||
        (stationCode == 'ETS' && toLine == 'TWL')) {
      return const MtrInterchangeGuide(walkMinutes: 7);
    }
    return const MtrInterchangeGuide(walkMinutes: 4);
  }

  static const Map<String, MtrInterchangeGuide> _interchanges = {
    'ADM|EAL-ISL': MtrInterchangeGuide(walkMinutes: 5),
    'ADM|EAL-SIL': MtrInterchangeGuide(walkMinutes: 4),
    'ADM|EAL-TWL': MtrInterchangeGuide(walkMinutes: 5),
    'ADM|ISL-SIL': MtrInterchangeGuide(walkMinutes: 5),
    'ADM|ISL-TWL': MtrInterchangeGuide(walkMinutes: 2, isCrossPlatform: true),
    'ADM|SIL-TWL': MtrInterchangeGuide(walkMinutes: 5),
    'CEN|ISL-TWL': MtrInterchangeGuide(walkMinutes: 4),
    'DIH|KTL-TML': MtrInterchangeGuide(walkMinutes: 7),
    'HOK|AEL-TCL': MtrInterchangeGuide(walkMinutes: 4),
    'HOM|KTL-TML': MtrInterchangeGuide(walkMinutes: 5),
    'HUH|EAL-TML': MtrInterchangeGuide(walkMinutes: 5),
    'KOT|EAL-KTL': MtrInterchangeGuide(walkMinutes: 5),
    'KOW|AEL-TCL': MtrInterchangeGuide(walkMinutes: 4),
    'LAK|TCL-TWL': MtrInterchangeGuide(walkMinutes: 1, isCrossPlatform: true),
    'MEF|TML-TWL': MtrInterchangeGuide(walkMinutes: 10),
    'MOK|KTL-TWL': MtrInterchangeGuide(walkMinutes: 2, isCrossPlatform: true),
    'NAC|TCL-TML': MtrInterchangeGuide(walkMinutes: 4),
    'NOP|ISL-TKL': MtrInterchangeGuide(walkMinutes: 4, isCrossPlatform: true),
    'PRE|KTL-TWL': MtrInterchangeGuide(walkMinutes: 1, isCrossPlatform: true),
    'QUB|ISL-TKL': MtrInterchangeGuide(walkMinutes: 5),
    'SUN|DRL-TCL': MtrInterchangeGuide(walkMinutes: 2),
    'TAW|EAL-TML': MtrInterchangeGuide(walkMinutes: 4),
    'TIK|KTL-TKL': MtrInterchangeGuide(walkMinutes: 1, isCrossPlatform: true),
    'TSY|AEL-TCL': MtrInterchangeGuide(walkMinutes: 4),
    'YAT|KTL-TKL': MtrInterchangeGuide(walkMinutes: 1, isCrossPlatform: true),
    'YMT|KTL-TWL': MtrInterchangeGuide(walkMinutes: 3),
  };

  /// Find the genuinely closest official Hong Kong Lands Department MTR exit
  /// across ALL 96 MTR stations (593 surveyed street-level exits!).
  static (MtrExitInfo exit, double distM)? nearestExitTo(
    String stationCode,
    double targetLat,
    double targetLng,
  ) {
    final exits = HotUpdateService.instance.activeMtrExits[stationCode];
    if (exits == null || exits.isEmpty) return null;
    OfficialMtrExit best = exits.first;
    double bestD = TransitDatabase.distanceMeters(
      targetLat,
      targetLng,
      best.lat,
      best.lng,
    );
    for (int i = 1; i < exits.length; i++) {
      final ex = exits[i];
      final d = TransitDatabase.distanceMeters(
        targetLat,
        targetLng,
        ex.lat,
        ex.lng,
      );
      if (d < bestD) {
        bestD = d;
        best = ex;
      }
    }
    return (
      MtrExitInfo(code: best.code, lat: best.lat, lng: best.lng),
      bestD,
    );
  }

  /// Distance from a point to an MTR station using the closest official exit
  static double distanceToMtrExitOrStop(
    DbStop mtrStop,
    double lat,
    double lng,
  ) {
    final nearest = nearestExitTo(mtrStop.stopId, lat, lng);
    if (nearest != null) return nearest.$2;
    return TransitDatabase.distanceMeters(lat, lng, mtrStop.lat, mtrStop.lng);
  }

  /// Detect whether a Hong Kong coordinate is in a known hillside / slope area
  static bool _isHillsideArea(double lat, double lng) {
    if (lat >= 22.260 && lat <= 22.283 && lng >= 114.128 && lng <= 114.162) {
      if (lat < 22.279) return true;
    }
    if (lat >= 22.266 && lat <= 22.285 && lng >= 114.175 && lng <= 114.208) {
      if (lat < 22.277 || (lng > 114.195 && lat < 22.286)) return true;
    }
    if (lat >= 22.262 && lat <= 22.272 && lng >= 114.230 && lng <= 114.245) {
      return true;
    }
    if (lat >= 22.306 && lat <= 22.321 && lng >= 114.173 && lng <= 114.186) {
      return true;
    }
    if (lat >= 22.316 && lat <= 22.328 && lng >= 114.222 && lng <= 114.240) {
      return true;
    }
    if (lat >= 22.345 && lat <= 22.356 && lng >= 114.196 && lng <= 114.208) {
      return true;
    }
    if (lat >= 22.332 && lat <= 22.342 && lng >= 114.260 && lng <= 114.270) {
      return true;
    }
    return false;
  }

  /// Detect busy crowded Hong Kong urban pavement cores
  static bool _isCrowdedUrbanCore(double lat, double lng) {
    if (lat >= 22.294 && lat <= 22.325 && lng >= 114.166 && lng <= 114.177) {
      return true;
    }
    if (lat >= 22.276 && lat <= 22.286 && lng >= 114.152 && lng <= 114.188) {
      return true;
    }
    if (lat >= 22.328 && lat <= 22.335 && lng >= 114.158 && lng <= 114.166) {
      return true;
    }
    if (lat >= 22.309 && lat <= 22.316 && lng >= 114.222 && lng <= 114.230) {
      return true;
    }
    return false;
  }

  static List<WalkBarrierEntry> _walkBarriers = const [
    WalkBarrierEntry(
      zhStop: '麗坪路/配水庫小巴總站',
      lat: 22.4162,
      lng: 114.19966,
      radiusM: 150,
      destLat: 22.4196,
      destLng: 114.2068,
      destRadiusM: 800,
      factor: 4.4,
      note: 'manual observation 2026-12-02',
    ),
    WalkBarrierEntry(
      zhStop: '麗坪路/九肚山峰-澐灃',
      lat: 22.4143,
      lng: 114.2013,
      radiusM: 120,
      destLat: 22.4196,
      destLng: 114.2068,
      destRadiusM: 800,
      factor: 4.4,
      note: 'manual observation 2026-12-02',
    ),
  ];
  static bool _walkBarriersLoaded = false;

  static Future<void> ensureWalkBarriersLoaded() async {
    if (_walkBarriersLoaded) return;
    try {
      final raw = await rootBundle.loadString('assets/walk_barriers.json');
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final rawEntries = json['entries'] as List<dynamic>? ?? const [];
      final parsed = <WalkBarrierEntry>[];
      for (final e in rawEntries) {
        if (e is! Map<String, dynamic>) continue;
        final lat = (e['lat'] as num?)?.toDouble();
        final lng = (e['lng'] as num?)?.toDouble();
        final radiusM = (e['radiusM'] as num?)?.toDouble();
        final destLat = (e['destLat'] as num?)?.toDouble();
        final destLng = (e['destLng'] as num?)?.toDouble();
        final destRadiusM = (e['destRadiusM'] as num?)?.toDouble();
        final factor = (e['factor'] as num?)?.toDouble() ?? 1.0;
        final minMeters = ((e['min_m'] ?? e['minMeters']) as num?)?.round() ?? 0;
        if (lat == null ||
            lng == null ||
            radiusM == null ||
            destLat == null ||
            destLng == null ||
            destRadiusM == null ||
            (factor <= 1.0 && minMeters <= 0)) {
          continue;
        }
        parsed.add(WalkBarrierEntry(
          zhStop: (e['zhStop'] ?? '').toString(),
          lat: lat,
          lng: lng,
          radiusM: radiusM,
          destLat: destLat,
          destLng: destLng,
          destRadiusM: destRadiusM,
          factor: factor,
          minMeters: minMeters,
          note: (e['note'] ?? '').toString(),
        ));
      }
      if (parsed.isNotEmpty) {
        _walkBarriers = parsed;
      }
    } catch (_) {}
    _walkBarriersLoaded = true;
  }

  /// Returns curated walk barrier multiplier (`> 1.0`) when [fromLat],[fromLng]
  /// and [toLat],[toLng] straddle a known hill/valley/highway barrier in
  /// `assets/walk_barriers.json`; returns `1.0` otherwise.
  static double walkBarrierFactor(
    double fromLat,
    double fromLng,
    double toLat,
    double toLng,
  ) {
    double best = 1.0;
    for (final b in _walkBarriers) {
      final fStop = TransitDatabase.distanceMeters(fromLat, fromLng, b.lat, b.lng);
      final tDest = TransitDatabase.distanceMeters(toLat, toLng, b.destLat, b.destLng);
      final forward = fStop <= b.radiusM && tDest <= b.destRadiusM;
      final reverse = !forward &&
          TransitDatabase.distanceMeters(toLat, toLng, b.lat, b.lng) <= b.radiusM &&
          TransitDatabase.distanceMeters(fromLat, fromLng, b.destLat, b.destLng) <=
              b.destRadiusM;
      if ((forward || reverse) && b.factor > best) {
        best = b.factor;
      }
    }
    return best;
  }

  /// Returns curated walk barrier minimum distance (`min_m`) when [fromLat],[fromLng]
  /// and [toLat],[toLng] match a barrier entry; returns `0` otherwise.
  static int walkBarrierMinMeters(
    double fromLat,
    double fromLng,
    double toLat,
    double toLng,
  ) {
    int best = 0;
    for (final b in _walkBarriers) {
      if (b.minMeters <= 0) continue;
      final fStop = TransitDatabase.distanceMeters(fromLat, fromLng, b.lat, b.lng);
      final tDest = TransitDatabase.distanceMeters(toLat, toLng, b.destLat, b.destLng);
      final forward = fStop <= b.radiusM && tDest <= b.destRadiusM;
      final reverse = !forward &&
          TransitDatabase.distanceMeters(toLat, toLng, b.lat, b.lng) <= b.radiusM &&
          TransitDatabase.distanceMeters(fromLat, fromLng, b.destLat, b.destLng) <=
              b.destRadiusM;
      if ((forward || reverse) && b.minMeters > best) {
        best = b.minMeters;
      }
    }
    return best;
  }

  /// Calibrated realistic Hong Kong pedestrian walking estimator:
  /// - Uses exact surveyed exit coordinates when walking to/from MTR
  /// - Realistic street detour & crowded urban walking speed (60-68 m/min)
  /// - Curated terrain/barrier detour factors (assets/walk_barriers.json)
  /// - Traffic light wait only when distance >= 110m (avoids over-inflating short exit walks!)
  /// - Hillside slope effort (+20% + 0.8 min)
  /// - Station platform access time calibrated by station depth (1.0m surface, 1.5m underground, 2.5-3.0m deep)
  /// Detour factor for station/exit -> stop walks inside the 1000 m matrix
  /// coverage radius that have no matrix pair.
  static const double kStationGapDetourFactor = 2.0;

  /// Ascent gradient (dh / straight-line metres) at or above which a walk leg
  /// is treated as impassable for candidate selection.
  static const double kHardSlopeGradient = 0.25;

  /// Walks shorter than this (straight-line m) ignore gradient (DTM snap noise).
  static const double kMinGradientStraightM = 30.0;

  static double _tobler(double g) => 6.0 * exp(-3.5 * (g + 0.05).abs());

  /// Tobler hiking-function speed factor relative to flat, clamped to 0.35..1.10.
  static double toblerSpeedFactor(double g) =>
      (_tobler(g) / _tobler(0.0)).clamp(0.35, 1.10).toDouble();

  static int _directStreetMeters({
    required double fromLat,
    required double fromLng,
    required double toLat,
    required double toLng,
    required double straightM,
    required bool crowded,
    required bool slope,
    required double unverifiedWalkFactor,
  }) {
    final matrixMeters =
        WalkMatrix.instance.realWalkMeters(fromLat, fromLng, toLat, toLng);
    final barrierFactor = walkBarrierFactor(fromLat, fromLng, toLat, toLng);
    final barrierMinM = walkBarrierMinMeters(fromLat, fromLng, toLat, toLng);
    final hasBarrier = barrierFactor > 1.0 || barrierMinM > 0;
    final unverifiedWalk = matrixMeters == null &&
        !hasBarrier &&
        unverifiedWalkFactor > 1.0 &&
        straightM > 600;
    // Station/exit <-> stop within 1000 m with no matrix pair: the build
    // dropped it (unreachable / detour ratio / >3000 m road) => unverified.
    final stationGap = matrixMeters == null &&
        !hasBarrier &&
        WalkMatrix.instance
            .hasStationOriginGap(fromLat, fromLng, toLat, toLng);

    // Curated barrier observations override optimistic OSM tracks; otherwise
    // use real OSM walking meters when available, else street detour factor.
    if (hasBarrier) {
      return max(
        barrierMinM,
        max(
          matrixMeters ?? 0,
          max(15, (straightM * barrierFactor).round()),
        ),
      );
    } else if (matrixMeters != null) {
      return max(15, matrixMeters);
    }
    double detourFactor = stationGap
        ? max(kStationGapDetourFactor, unverifiedWalk ? unverifiedWalkFactor : 0.0)
        : unverifiedWalk
            ? unverifiedWalkFactor
            : (straightM < 50 ? 1.05 : (crowded ? 1.24 : 1.18));
    if (ElevationService.instance.isLoaded) {
      final z0 = ElevationService.instance.elevationAt(fromLat, fromLng);
      final z1 = ElevationService.instance.elevationAt(toLat, toLng);
      if (z0 != null && z1 != null) {
        final dz = (z1 - z0).abs();
        if (dz > 20.0) {
          final hillFactor =
              (dz <= 40.0 ? 1.58 : (dz <= 80.0 ? 1.64 : 2.47)).clamp(1.3, 5.5);
          detourFactor = max(detourFactor, hillFactor);
        }
      }
    }
    return max(15, (straightM * detourFactor).round());
  }

  static final Map<String, RealisticWalkEstimate> _walkEstimateMemo = {};

  static void clearWalkEstimateMemo() => _walkEstimateMemo.clear();

  static RealisticWalkEstimate estimateHkWalk({
    required double fromLat,
    required double fromLng,
    required double toLat,
    required double toLng,
    double? overrideStraightMeters,
    String? mtrStationCode,
    bool badWeatherMode = false,
    double unverifiedWalkFactor = 1.0,
    double? walkSpeedMultiplier,
  }) {
    final multiplier = walkSpeedMultiplier ?? AppPrefs.instance.walkSpeedMultiplier;
    final wm = WalkMatrix.instance;
    final memoKey = '${fromLat.toStringAsFixed(5)},${fromLng.toStringAsFixed(5)}'
        '->${toLat.toStringAsFixed(5)},${toLng.toStringAsFixed(5)}'
        '|ov:${overrideStraightMeters?.toStringAsFixed(1) ?? ''}'
        '|sta:${mtrStationCode ?? ''}'
        '|${badWeatherMode ? 1 : 0}|${unverifiedWalkFactor.toStringAsFixed(2)}'
        '|${multiplier.toStringAsFixed(3)}'
        '|wm:${identityHashCode(wm)}:${wm.generation}';
    final cached = _walkEstimateMemo[memoKey];
    if (cached != null) return cached;
    final straightM = overrideStraightMeters ??
        TransitDatabase.distanceMeters(fromLat, fromLng, toLat, toLng);
    final midLat = (fromLat + toLat) / 2;
    final midLng = (fromLng + toLng) / 2;

    final crowded = _isCrowdedUrbanCore(midLat, midLng);
    final slope = _isHillsideArea(fromLat, fromLng) || _isHillsideArea(toLat, toLng);
    final matrixMeters =
        WalkMatrix.instance.realWalkMeters(fromLat, fromLng, toLat, toLng);
    final barrierFactor = walkBarrierFactor(fromLat, fromLng, toLat, toLng);
    final barrierMinM = walkBarrierMinMeters(fromLat, fromLng, toLat, toLng);
    final hasBarrier = barrierFactor > 1.0 || barrierMinM > 0;
    final unverifiedWalk = matrixMeters == null &&
        !hasBarrier &&
        unverifiedWalkFactor > 1.0 &&
        straightM > 600;
    int streetMeters = _directStreetMeters(
      fromLat: fromLat,
      fromLng: fromLng,
      toLat: toLat,
      toLng: toLng,
      straightM: straightM,
      crowded: crowded,
      slope: slope,
      unverifiedWalkFactor: unverifiedWalkFactor,
    );

    // CUHK gate model: when exactly one endpoint is inside campus bounds,
    // floor the walk via the best of the 3 authoritative CUHK entrances.
    final fromIn = ZoneService.instance.isInsideCuhkCampus(fromLat, fromLng);
    final toIn = ZoneService.instance.isInsideCuhkCampus(toLat, toLng);
    if (fromIn != toIn) {
      final outLat = fromIn ? toLat : fromLat;
      final outLng = fromIn ? toLng : fromLng;
      final inLat = fromIn ? fromLat : toLat;
      final inLng = fromIn ? fromLng : toLng;
      int? bestGateMeters;
      for (final g in ZoneService.kCuhkEntrances) {
        final outToG = _directStreetMeters(
          fromLat: outLat,
          fromLng: outLng,
          toLat: g.lat,
          toLng: g.lng,
          straightM: TransitDatabase.distanceMeters(outLat, outLng, g.lat, g.lng),
          crowded: crowded,
          slope: slope,
          unverifiedWalkFactor: unverifiedWalkFactor,
        );
        final gToIn = (TransitDatabase.distanceMeters(g.lat, g.lng, inLat, inLng) * 1.3).round();
        final total = outToG + gToIn;
        if (bestGateMeters == null || total < bestGateMeters) {
          bestGateMeters = total;
        }
      }
      if (bestGateMeters != null && bestGateMeters > streetMeters) {
        streetMeters = bestGateMeters;
      }
    } else if (ZoneService.instance.isStrictlyInsideCuhkCampus(fromLat, fromLng) &&
        ZoneService.instance.isStrictlyInsideCuhkCampus(toLat, toLng)) {
      final cap = (straightM * 1.3).round();
      if (streetMeters > cap) {
        streetMeters = cap;
      }
    }

    // Realistic HK pedestrian speed in m/min
    final speedMPerMin = (crowded ? 60.0 : 68.0) * multiplier;

    // Terrain: elevation change drives (a) a Tobler speed factor on DISPLAY time
    // and (b) ranking-only climb penalty + hard-slope flag (not in minutes).
    final elevFrom = ElevationService.instance.elevationAt(fromLat, fromLng);
    final elevTo = ElevationService.instance.elevationAt(toLat, toLng);
    int? dh;
    double gradient = 0.0;
    if (elevFrom != null && elevTo != null) {
      dh = elevTo - elevFrom;
      if (straightM >= kMinGradientStraightM) gradient = dh / straightM;
    }
    final speedFactor = toblerSpeedFactor(gradient);
    double rawMin = streetMeters / (speedMPerMin * speedFactor);

    // Traffic lights / pedestrian crossing wait (only when actually crossing blocks)
    final crossingMin = streetMeters >= 350
        ? 1.5
        : (streetMeters >= 130 ? 0.8 : 0.0);
    rawMin += crossingMin;

    // Hillside / slope effort
    if (slope && streetMeters >= 80) {
      rawMin = rawMin * 1.20 + 0.8;
    }

    if (streetMeters > 150 && ElevationService.instance.isLoaded) {
      ElevationService.instance.debugLongWalks++;
      if (dh == null) ElevationService.instance.debugLongWalksNullElev++;
    }
    final inCuhkCampus =
        ZoneService.instance.isInsideCuhkCampus(fromLat, fromLng) &&
            ZoneService.instance.isInsideCuhkCampus(toLat, toLng);
    final climbPenaltyMin = (dh == null || inCuhkCampus)
        ? 0.0
        : ElevationService.terrainPenaltyMinutes(dh);
    final hardSlope = !inCuhkCampus &&
        dh != null &&
        straightM >= kMinGradientStraightM &&
        gradient >= kHardSlopeGradient;

    // Bad weather (heavy rain / extreme heat) outdoor walking penalty (+35%)
    if (badWeatherMode && streetMeters >= 60) {
      rawMin *= 1.35;
    }

    // Calibrated MTR exit <-> platform access time
    double stationExtra = 0.0;
    if (mtrStationCode != null) {
      if (deepStationExtraMin.containsKey(mtrStationCode)) {
        stationExtra = deepStationExtraMin[mtrStationCode]!;
      } else if (surfaceOrElevatedStations.contains(mtrStationCode)) {
        stationExtra = 1.0;
      } else {
        stationExtra = 1.5;
      }
      rawMin += stationExtra;
    }

    final totalMin = max(1, rawMin.round());

    final tags = <String>[];
    if ((slope || hasBarrier || unverifiedWalk) && streetMeters >= 80) {
      tags.add('含斜路');
    }
    if (stationExtra >= 2.5) tags.add('含深層月台上落');
    final tagSummary = tags.join('、');
    final tagStr = tags.isNotEmpty ? '（${tags.join(" · ")}）' : '';

    final result = RealisticWalkEstimate(
      walkMeters: streetMeters,
      minutes: totalMin,
      hasSlope: slope || hasBarrier || unverifiedWalk,
      isCrowdedArea: crowded,
      detailNote: '實際步行約 $streetMeters 米 · 約 $totalMin 分鐘$tagStr',
      tagSummary: tagSummary,
      climbPenaltyMin: climbPenaltyMin,
      dhMeters: dh,
      gradient: gradient,
      hardSlope: hardSlope,
    );
    if (_walkEstimateMemo.length >= 10000) {
      _walkEstimateMemo.clear();
    }
    _walkEstimateMemo[memoKey] = result;
    return result;
  }
}
