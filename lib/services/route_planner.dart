import 'package:flutter/foundation.dart' show visibleForTesting;
import 'dart:collection';
import 'dart:math';
import '../data/mtr_guide_data.dart';
import '../models/transit_models.dart';
import 'app_prefs.dart';
import 'bbi_rule_engine.dart';
import 'elevation_service.dart';
import 'fare_calculator.dart';
import 'hk_gov_api.dart';
import 'ferry_fare_service.dart';
import 'mtr_status_service.dart';
import 'transit_database.dart';
import 'zone_service.dart';

class _MtrEdge {
  final int toIdx;
  final String line;
  final String bound;
  final int costMin;
  final bool isWalkTransfer;

  const _MtrEdge({
    required this.toIdx,
    required this.line,
    required this.bound,
    required this.costMin,
    this.isWalkTransfer = false,
  });
}

class _MtrPathResult {
  final List<RouteLeg> legs;
  final int totalRideMin;
  final MtrFareTuple? fareTuple;

  const _MtrPathResult({
    required this.legs,
    required this.totalRideMin,
    required this.fareTuple,
  });
}

/// In-station (paid-area) walking interchanges between separately-coded MTR
/// stops: (stopA, stopB, minutes). Also defines MTR station groups.
const List<(String, String, int)> _kPaidWalkInterchanges = [
  ('CEN', 'HOK', 8),
  ('TST', 'ETS', 10),
];

class RoutePlanner {
  static Map<int, List<_MtrEdge>>? _mtrGraph;

  /// Realistic Hong Kong walking minutes (crowded sidewalks + crossings + detour)
  static int _quickWalkMinutes(double straightMeters) {
    final streetM = straightMeters * 1.28;
    final base = max(1, (streetM / 55.0 + (streetM >= 120 ? 1.0 : 0.4)).ceil());
    return AppPrefs.scaleWalkMinutes(base);
  }

  static int _segmentRideMinutes(
    TransitDatabase db,
    DbRoute r,
    int fromPos,
    int toPos,
  ) {
    final totalSegs = max(1, r.stopIndices.length - 1);
    final segs = max(1, toPos - fromPos);

    double totalPathM = 0.0;
    double segPathM = 0.0;
    double highwayDistKm = 0.0;
    double urbanDistKm = 0.0;

    for (int k = 0; k < totalSegs; k++) {
      final a = db.stops[r.stopIndices[k]];
      final b = db.stops[r.stopIndices[k + 1]];
      final hopM = TransitDatabase.distanceMeters(a.lat, a.lng, b.lat, b.lng);
      totalPathM += hopM;
      if (k >= fromPos && k < toPos) {
        segPathM += hopM;
        if (hopM >= 1800.0) {
          highwayDistKm += hopM / 1000.0;
        } else {
          urbanDistKm += hopM / 1000.0;
        }
      }
    }

    final distRatio = totalPathM > 100.0 ? (segPathM / totalPathM) : (segs / totalSegs);
    final stopRatio = segs / totalSegs;
    final weightedRatio = 0.65 * distRatio + 0.35 * stopRatio;
    final jtEst = r.jtMin > 0 ? (r.jtMin * weightedRatio) : 0.0;

    final urbanKmh = r.mode == TransportMode.gmb
        ? 25.0
        : (r.routeNo.startsWith('A') || r.routeNo.startsWith('9') ? 28.0 : 24.0);
    final distEst = (highwayDistKm / 55.0 + urbanDistKm / urbanKmh) * 60.0 + segs * 0.35;

    final blended = jtEst > 0 ? ((jtEst + distEst) / 2.0).round() : distEst.round();
    final upper = r.jtMin > 0 ? max(3, r.jtMin) : 120;
    return blended.clamp(3, upper);
  }

  static String _busModeDedupKey(TransitDatabase db, DbRoute r) =>
      _isJointKmbCtbRoute(db, r) ? 'KMB_CTB' : r.mode.name;

  static bool _isJointKmbCtbRoute(TransitDatabase db, DbRoute r) {
    if (r.mode == TransportMode.kmbCtb) return true;
    if (r.mode != TransportMode.kmb && r.mode != TransportMode.ctb) {
      return false;
    }
    final list = db.routesByNo[r.routeNo];
    if (list == null || list.length < 2) return false;
    bool hasKmb = false, hasCtb = false;
    for (final idx in list) {
      final cand = db.routes[idx];
      if (cand.mode == TransportMode.kmbCtb) return true;
      if (cand.destZh == r.destZh || cand.origZh == r.origZh) {
        if (cand.mode == TransportMode.kmb) hasKmb = true;
        if (cand.mode == TransportMode.ctb) hasCtb = true;
      }
    }
    return hasKmb && hasCtb;
  }

  /// Estimates realistic waiting time (3..12 min) for a second-leg bus/GMB transfer
  /// based on half of the route's current time-of-day [DbRoute.estimatedHeadway].
  /// Resolves exact fare (and optional [MtrFareTuple] for Light Rail OD pairs)
  /// for a non-heavy-rail [DbRoute] leg from [boardPos] to [alightPos].
  static (double fare, double fullFare, MtrFareTuple? lrtTuple) _resolveDbLegFare(
    TransitDatabase db,
    DbRoute r,
    int boardPos,
    int alightPos, {
    DateTime? boardTime,
  }) {
    if (r.mode == TransportMode.lrt &&
        boardPos >= 0 &&
        boardPos < r.stopIndices.length &&
        alightPos >= 0 &&
        alightPos < r.stopIndices.length) {
      final sFrom = db.stops[r.stopIndices[boardPos]];
      final sTo = db.stops[r.stopIndices[alightPos]];
      final tuple = db.lookupLrtFare(sFrom.stopId, sTo.stopId);
      if (tuple != null) {
        return (tuple.adult, tuple.adult, tuple);
      }
    }
    final fare = r.fareAtPosition(
      boardPos,
      hkTime: boardTime,
      holidays: db.holidays,
    );
    final full = r.hasHolidayFares
        ? r.fullFareAt(hkTime: boardTime, holidays: db.holidays)
        : (r.fares.isNotEmpty ? r.fares.first : fare);
    return (fare, full, null);
  }

  /// Actual wait minutes to `nextDepartureMin` (`>= boardTime`), returning
  /// `null` when [r] has explicit `iv[4]` departures today and none remain.
  static int? _explicitDepartureWaitMinutes(
    DbRoute r,
    DateTime boardTime,
    Set<String> holidays,
  ) {
    if (!r.hasExplicitDeparturesAt(boardTime, holidays)) return null;
    final nextDep = r.nextDepartureMin(boardTime, holidays);
    if (nextDep == null) return null;
    final curMin = boardTime.hour * 60 + boardTime.minute;
    return (nextDep - curMin).clamp(0, 1440);
  }

  static const int kExplicitBusMaxWaitMin = 180;

  static bool _isRouteInServiceForBoard(
    DbRoute r,
    DateTime boardTime,
    Set<String> holidays, {
    int leadGraceMin = 10,
    int boardGraceMin = 10,
  }) {
    if (r.schedules.isEmpty) return true;
    if (r.hasExplicitDeparturesAt(boardTime, holidays)) {
      final nextDep = r.nextDepartureMin(boardTime, holidays);
      if (nextDep == null) return false;
      if (_isBusOrGmbMode(r.mode)) {
        final curMin = boardTime.hour * 60 + boardTime.minute;
        if (nextDep - curMin > kExplicitBusMaxWaitMin) return false;
      }
      return true;
    }
    return r.isOperatingAt(
      boardTime,
      holidays,
      leadGraceMin: leadGraceMin,
      boardGraceMin: boardGraceMin,
    );
  }

  /// Wait minutes at [boardTime] for boarding [r]; returns `null` if [r] is
  /// outside active schedule hours (10-min lead/tail grace) or has explicit
  /// `iv[4]` departures today with none left so callers skip the route.
  static int? _boardingWaitMinutes(
    DbRoute r,
    DateTime boardTime,
    Set<String> holidays,
  ) {
    if (!_isRouteInServiceForBoard(r, boardTime, holidays)) return null;
    if (r.hasExplicitDeparturesAt(boardTime, holidays)) {
      return _explicitDepartureWaitMinutes(r, boardTime, holidays);
    }
    return _estimateTransferWaitMinutes(r, boardTime, holidays: holidays);
  }

  static String _legHeadwayHint(
    DbRoute r,
    DateTime boardTime,
    Set<String> holidays,
  ) {
    return r.headwayOrEstimatedDisplay(
      boardTime,
      holidays,
      tagEstimated: false,
    );
  }

  static int _estimateTransferWaitMinutes(
    DbRoute r,
    DateTime hkTime, {
    Set<String>? holidays,
  }) {
    final hols = holidays ?? TransitDatabase.instance.holidays;
    if (r.hasExplicitDeparturesAt(hkTime, hols)) {
      final actualWait = _explicitDepartureWaitMinutes(r, hkTime, hols);
      if (actualWait != null) return actualWait;
    }
    final realInterval = r.realHeadwayInterval(hkTime, hols);
    if (realInterval != null) {
      if (realInterval.isActiveNow) {
        return (realInterval.headwayMin ~/ 2).clamp(3, 20);
      }
      final curMin = hkTime.hour * 60 + hkTime.minute;
      final waitToStart = realInterval.startMin - curMin;
      if (waitToStart >= 0 && waitToStart <= 10) {
        return waitToStart.clamp(3, 10);
      }
    }
    final headwayStr = r.estimatedHeadway(hkTime);
    final nums = RegExp(r'\d+')
        .allMatches(headwayStr)
        .map((m) => int.tryParse(m.group(0)!) ?? 12)
        .toList();
    if (nums.isEmpty) return 5;
    final int halfHeadway = nums.first >= 20
        ? (nums.first ~/ 2)
        : ((nums.first + nums.last) ~/ 4);
    return halfHeadway.clamp(3, 12);
  }

  /// A3: Minimum transfer buffer `clamp(0.15 * nextHeadway, 2, 5)` minutes.
  static int minTransferBufferMin(int? nextHeadwayMin) {
    final hw = nextHeadwayMin ?? 10;
    return (0.15 * hw).round().clamp(2, 5);
  }

  /// A3: Transfer is feasible only if `slackMin >= walkMin + minTransferBufferMin(nextHeadwayMin)`.
  static bool isTransferSlackFeasible({
    required int slackMin,
    required int walkMin,
    int? nextHeadwayMin,
  }) {
    return slackMin >= walkMin + minTransferBufferMin(nextHeadwayMin);
  }

  static int? _nextHeadwayMinutes(
    DbRoute r,
    DateTime hkTime,
    Set<String> holidays,
  ) {
    final realInterval = r.realHeadwayInterval(hkTime, holidays);
    if (realInterval != null) return realInterval.headwayMin;
    final headwayStr = r.estimatedHeadway(hkTime);
    final m = RegExp(r'\d+').firstMatch(headwayStr);
    return m != null ? int.tryParse(m.group(0)!) : null;
  }

  /// Realistic MTR platform waiting time (line- and time-of-day-aware).
  static int _estimateMtrWaitMinutes(DateTime hkTime, {String? line}) {
    final code = line?.toUpperCase();
    if (code == 'AEL') return 5;
    if (code == 'DRL') return 7;
    final h = hkTime.hour;
    final isWeekday = hkTime.weekday >= 1 && hkTime.weekday <= 5;
    final isPeak = isWeekday && ((h >= 7 && h <= 9) || (h >= 17 && h <= 19));
    final isLate = h >= 23 || h < 6;
    if (isPeak) return 2;
    if (isLate) return 4;
    return 3;
  }

  /// Estimates fallback waiting minutes for any transit [RouteLeg] based on its
  /// mode, route headway, and Hong Kong time-of-day.
  static int estimateWaitMinutesForLeg(RouteLeg leg, DateTime hkTime) {
    if (leg.mode == TransportMode.walk) return 0;
    if (leg.mode == TransportMode.mtr) {
      return _estimateMtrWaitMinutes(hkTime, line: leg.mtrLine ?? leg.routeNo);
    }
    final h = hkTime.hour;
    final isWeekday = hkTime.weekday >= 1 && hkTime.weekday <= 5;
    final isPeak = isWeekday && ((h >= 7 && h <= 9) || (h >= 17 && h <= 19));
    final isLate = h >= 23 || h < 6;
    final db = TransitDatabase.instance;
    if (db.isLoaded &&
        leg.routeIdx != null &&
        leg.routeIdx! >= 0 &&
        leg.routeIdx! < db.routes.length) {
      return _estimateTransferWaitMinutes(db.routes[leg.routeIdx!], hkTime);
    }
    if (leg.mode == TransportMode.gmb) {
      if (isPeak) return 4;
      if (isLate) return 8;
      return 6;
    }
    if (isPeak) return 5;
    if (isLate) return 10;
    return 7;
  }

  /// Display-only headway wait estimate (in minutes) when route frequency/headway
  /// data is available at [hkTime], or `null` when unavailable. Never mixed into
  /// real ETAs (`etas`, `liveWaitMin`, `matchedEtaMin`) or route sorting.
  static int? headwayEstimateWaitMinutes(RouteLeg leg, DateTime hkTime) {
    if (leg.mode == TransportMode.walk) return null;
    final db = TransitDatabase.instance;
    if (db.isLoaded &&
        leg.routeIdx != null &&
        leg.routeIdx! >= 0 &&
        leg.routeIdx! < db.routes.length) {
      final dbRoute = db.routes[leg.routeIdx!];
      if (dbRoute.hasExplicitDeparturesAt(hkTime, db.holidays)) {
        return _explicitDepartureWaitMinutes(dbRoute, hkTime, db.holidays);
      }
      if (dbRoute.isOperatingAt(hkTime, db.holidays)) {
        return _estimateTransferWaitMinutes(dbRoute, hkTime);
      }
    }
    final hint = leg.headwayHint?.trim();
    if (hint != null &&
        hint.isNotEmpty &&
        !hint.startsWith('下一班') &&
        !hint.startsWith('今日已無')) {
      final nums = RegExp(r'\d+')
          .allMatches(hint)
          .map((m) => int.tryParse(m.group(0)!))
          .whereType<int>()
          .toList();
      if (nums.isNotEmpty) {
        final halfHeadway = nums.first >= 20
            ? (nums.first ~/ 2)
            : ((nums.first + nums.last) ~/ 4);
        return halfHeadway.clamp(3, 12);
      }
      if (leg.mode == TransportMode.mtr || hint.contains('港鐵')) {
        return _estimateMtrWaitMinutes(
          hkTime,
          line: leg.mtrLine ?? leg.routeNo,
        );
      }
    }
    return null;
  }

  /// Retains concourse/platform escalator access time even when origin/dest is <= 45m from an exit
  /// of a deep underground station ([MtrGuideData.deepStationExtraMin]) or general underground station.
  static bool _needsMtrAccessWalk(double distM, String stationCode) {
    if (distM > 45) return true;
    if (MtrGuideData.deepStationExtraMin.containsKey(stationCode)) return true;
    return !MtrGuideData.surfaceOrElevatedStations.contains(stationCode);
  }

  /// Returns true unless [dest] IS the alighting [alightStop]: same DB stop
  /// index, same non-empty stopId, or coincident coordinates (< 1e-6 deg)
  /// regardless of [dest.id].
  static bool _shouldAddEgressWalkLeg(DbStop alightStop, TransitPlace dest) {
    if (dest.dbStopIdx != null && dest.dbStopIdx == alightStop.idx) return false;
    if (dest.id.isNotEmpty && dest.id == alightStop.stopId) return false;
    if ((dest.lat - alightStop.lat).abs() < 1e-6 &&
        (dest.lng - alightStop.lng).abs() < 1e-6) {
      return false;
    }
    return true;
  }

  /// Checks whether two MTR stations share a direct single-line MTR ride without in-station transfer.
  static bool _sharesDirectMtrLine(
    TransitDatabase db,
    int mtrStopIdxA,
    int mtrStopIdxB,
  ) {
    if (mtrStopIdxA == mtrStopIdxB) return false;
    final graph = _getMtrGraph(db);
    final edgesA = graph[mtrStopIdxA];
    final edgesB = graph[mtrStopIdxB];
    if (edgesA == null || edgesB == null) return false;
    final linesA = <String>{
      for (final e in edgesA)
        if (!e.isWalkTransfer && e.line != 'AEL') e.line,
    };
    for (final e in edgesB) {
      if (!e.isWalkTransfer && e.line != 'AEL' && linesA.contains(e.line)) {
        return true;
      }
    }
    return false;
  }

  static bool _isBusOrGmbMode(TransportMode mode) =>
      mode == TransportMode.kmb ||
      mode == TransportMode.ctb ||
      mode == TransportMode.lwb ||
      mode == TransportMode.gmb ||
      mode == TransportMode.kmbCtb ||
      mode == TransportMode.mtrBus ||
      mode == TransportMode.nlb;

  static RouteLeg _makeRealisticWalkLeg({
    required String fromName,
    required String toName,
    required double fromLat,
    required double fromLng,
    required double toLat,
    required double toLng,
    double? overrideStraightMeters,
    String? mtrStationCode,
    String? prefix,
    double unverifiedWalkFactor = 1.0,
  }) {
    final est = MtrGuideData.estimateHkWalk(
      fromLat: fromLat,
      fromLng: fromLng,
      toLat: toLat,
      toLng: toLng,
      overrideStraightMeters: overrideStraightMeters,
      mtrStationCode: mtrStationCode,
      badWeatherMode: AppPrefs.instance.badWeatherMode,
      unverifiedWalkFactor: unverifiedWalkFactor,
    );
    final note = prefix != null && prefix.isNotEmpty
        ? '$prefix · ${est.detailNote}'
        : est.detailNote;
    return RouteLeg(
      mode: TransportMode.walk,
      routeNo: '步行',
      routeDisplay: '步行',
      fromName: fromName,
      toName: toName,
      stopsCount: 0,
      durationMin: est.minutes,
      adultFare: 0,
      note: note,
      walkMin: est.minutes,
      walkMeters: est.walkMeters,
      walkDetailExtra: est.tagSummary,
      climbPenaltyMin: est.climbPenaltyMin,
      walkGradient: est.gradient,
      hardSlope: est.hardSlope,
      fromLat: fromLat,
      fromLng: fromLng,
      toLat: toLat,
      toLng: toLng,
    );
  }

  /// Formats transfer walking leg description (walking distance, duration, and tags).
  /// Waiting time is displayed on the corresponding transit leg.
  static String formatTransferNote({
    required int walkMin,
    int? walkMeters,
    String? walkDetailExtra,
    int? estimatedWaitMin,
    String? headwayHint,
    int? liveWaitMin,
    int? matchedEtaMin,
    bool isTightConnection = false,
  }) {
    final extra = walkDetailExtra?.trim() ?? '';
    if (walkMin > 0 && walkMeters != null && walkMeters > 0) {
      final extraSuffix = extra.isNotEmpty ? '，$extra' : '';
      return '實際步行：約 $walkMeters 米（$walkMin 分鐘$extraSuffix）';
    } else if (walkMin > 0) {
      final extraSuffix = extra.isNotEmpty ? '（$extra）' : '';
      return '實際步行：$walkMin 分鐘$extraSuffix';
    }
    return '同站轉乘（0 分鐘）';
  }

  /// Unified cumulative timeline recalculation for a [RouteOption].
  ///
  /// Applies identical wait-time accounting to **every** transit leg regardless
  /// of transport mode (MTR, KMB, CTB, LWB, GMB, KMB/CTB, Red Van) or position
  /// (first leg, in-station MTR interchange, cross-mode transfer, bus transfer):
  ///
  /// 1. First transit leg: T_arrive_stop = W1 (initial walk before first transit).
  ///    Matches earliest live ETA T_valid >= W1 -> Actual_Wait = T_valid - W1,
  ///    otherwise falls back to headway-based [estimatedWaitMin].
  ///    Stores rideMin, arriveStopMin, wait metadata, and durationMin = rideMin + waitMin.
  /// 2. Each transfer walking leg (including MTR 站內轉線 / 站內長隧道):
  ///    Keeps only W_xfer (`durationMin = W_xfer`), never includes wait time.
  /// 3. Each subsequent transit leg (2nd, 3rd, ...):
  ///    T_arrive_stop = cumulativeMin (sum of all preceding walks, waits, and rides).
  ///    Applies +1 min boarding/alighting buffer: matches earliest live ETA
  ///    T_valid >= T_arrive_stop + 1 -> Actual_Wait = T_valid - T_arrive_stop,
  ///    otherwise falls back to headway-based [estimatedWaitMin].
  ///    Stores rideMin, arriveStopMin, wait metadata, and durationMin = rideMin + waitMin.
  /// 4. Recomputes totalTimeMin = sum(leg.durationMin) so the leg-sum invariant
  ///    always holds and matches the displayed total & arrival time exactly.
  static RouteOption recalculateRouteTimeline(
    RouteOption opt, {
    bool useLiveEta = true,
    DateTime? departureTimeHk,
  }) {
    final refTime = departureTimeHk ?? TransitDatabase.nowHongKong();
    final updatedLegs = <RouteLeg>[];
    int cumulativeMin = 0;
    bool seenFirstTransit = false;

    int? pendingEstWaitMin;
    String? pendingHeadwayHint;
    bool pendingHasWalk = false;

    for (int i = 0; i < opt.legs.length; i++) {
      final leg = opt.legs[i];

      if (!seenFirstTransit) {
        if (leg.mode == TransportMode.walk) {
          updatedLegs.add(leg);
          cumulativeMin += leg.durationMin;
        } else {
          seenFirstTransit = true;
          final w1 = cumulativeMin;
          final baseRide = leg.rideMin ?? leg.durationMin;
          final estWait =
              leg.estimatedWaitMin ?? estimateWaitMinutesForLeg(leg, refTime);

          EtaEntry? bestEta;
          if (useLiveEta && leg.etas.isNotEmpty) {
            for (final eta in leg.etas) {
              if (eta.isCatchableAfter(w1)) {
                if (bestEta == null ||
                    eta.catchSortSeconds < bestEta.catchSortSeconds) {
                  bestEta = eta;
                }
              }
            }
          }
          final int? tValid = bestEta?.minutes.clamp(0, 90);

          final RouteLeg updatedFirstLeg;
          if (tValid != null) {
            final actualWait = (tValid - w1).clamp(0, 90);
            updatedFirstLeg = leg.copyWith(
              rideMin: baseRide,
              durationMin: baseRide + actualWait,
              arriveStopMin: w1,
              estimatedWaitMin: estWait,
              liveWaitMin: actualWait,
              matchedEtaMin: tValid,
              isTightConnection: (tValid == w1) && w1 > 0,
            );
          } else {
            updatedFirstLeg = leg.copyWith(
              rideMin: baseRide,
              durationMin: baseRide + estWait,
              arriveStopMin: w1,
              estimatedWaitMin: estWait,
              clearLiveWait: true,
              clearMatchedEta: true,
              isTightConnection: false,
            );
          }

          updatedLegs.add(updatedFirstLeg);
          cumulativeMin += updatedFirstLeg.durationMin;
        }
        continue;
      }

      if (leg.isTransferLeg) {
        final wXfer = leg.walkMin ?? leg.durationMin;
        final estWait = leg.estimatedWaitMin ?? max(0, leg.durationMin - wXfer);
        final walkNote = formatTransferNote(
          walkMin: wXfer,
          walkMeters: leg.walkMeters,
          walkDetailExtra: leg.walkDetailExtra,
        );
        final updatedWalkLeg = leg.copyWith(
          durationMin: wXfer,
          walkMin: wXfer,
          estimatedWaitMin: estWait,
          note: walkNote,
          clearLiveWait: true,
          clearMatchedEta: true,
          isTightConnection: false,
        );

        pendingEstWaitMin = estWait;
        pendingHeadwayHint = leg.headwayHint;
        pendingHasWalk = wXfer > 0;

        updatedLegs.add(updatedWalkLeg);
        cumulativeMin += updatedWalkLeg.durationMin;
      } else if (leg.mode == TransportMode.walk) {
        updatedLegs.add(leg);
        cumulativeMin += leg.durationMin;
        if (leg.durationMin > 0) {
          pendingHasWalk = true;
        }
      } else {
        // Any 2nd / 3rd / Nth transit leg (MTR interchange, Bus->MTR, MTR->Bus, Bus->Bus, etc.)
        final tArriveStop = cumulativeMin;
        final minCatchableEta = tArriveStop + 1; // fallback +1 min integer buffer
        final baseRide = leg.rideMin ?? leg.durationMin;
        final estWait = pendingEstWaitMin ??
            leg.estimatedWaitMin ??
            estimateWaitMinutesForLeg(leg, refTime);

        EtaEntry? bestEta;
        if (useLiveEta && leg.etas.isNotEmpty) {
          for (final eta in leg.etas) {
            if (eta.isCatchableAfter(tArriveStop, fallbackBufferMin: 1)) {
              if (bestEta == null ||
                  eta.catchSortSeconds < bestEta.catchSortSeconds) {
                bestEta = eta;
              }
            }
          }
        }
        final int? tValid = bestEta?.minutes.clamp(0, 90);

        final RouteLeg updatedTransitLeg;
        if (tValid != null) {
          final actualWait = (tValid - tArriveStop).clamp(0, 90);
          updatedTransitLeg = leg.copyWith(
            rideMin: baseRide,
            durationMin: baseRide + actualWait,
            arriveStopMin: tArriveStop,
            estimatedWaitMin: estWait,
            headwayHint: pendingHeadwayHint ?? leg.headwayHint,
            liveWaitMin: actualWait,
            matchedEtaMin: tValid,
            isTightConnection: (tValid <= minCatchableEta) && pendingHasWalk,
          );
        } else {
          updatedTransitLeg = leg.copyWith(
            rideMin: baseRide,
            durationMin: baseRide + estWait,
            arriveStopMin: tArriveStop,
            estimatedWaitMin: estWait,
            headwayHint: pendingHeadwayHint ?? leg.headwayHint,
            clearLiveWait: true,
            clearMatchedEta: true,
            isTightConnection: false,
          );
        }

        pendingEstWaitMin = null;
        pendingHeadwayHint = null;
        pendingHasWalk = false;

        updatedLegs.add(updatedTransitLeg);
        cumulativeMin += updatedTransitLeg.durationMin;
      }
    }

    final newTotalMin = updatedLegs.fold<int>(0, (s, l) => s + l.durationMin);
    final anyLive = useLiveEta &&
        updatedLegs.any((l) => l.mode != TransportMode.walk && l.etas.isNotEmpty);

    return RouteOption(
      id: opt.id,
      title: opt.title,
      legs: updatedLegs,
      totalTimeMin: newTotalMin,
      originalAdultFare: opt.originalAdultFare,
      discountedAdultFare: opt.discountedAdultFare,
      discountDescription: opt.discountDescription,
      hasLiveEta: anyLive,
      isHigherFareFallback: opt.isHigherFareFallback,
      isWalkRadiusFallback: opt.isWalkRadiusFallback,
      backtrackPenaltyMin: opt.backtrackPenaltyMin,
    );
  }

  /// Find MTR stations within [maxRadiusM] using nearest actual exit coordinates
  /// (+550m rough pre-filter ensures sprawling stations like HKU / Sai Ying Pun never miss exits)
  static List<(int stopIdx, double exitDistM, MtrExitInfo? exit)> _findNearbyMtrByExit(
    TransitDatabase db,
    double lat,
    double lng,
    double maxRadiusM,
  ) {
    final rough = db.findNearbyStops(lat, lng, maxRadiusM + 550);
    final out = <(int, double, MtrExitInfo?)>[];
    for (final entry in rough) {
      final s = db.stops[entry.$1];
      if (!s.isMtr) continue;
      final nearest = MtrGuideData.nearestExitTo(s.stopId, lat, lng);
      final actualDist = nearest != null ? min(entry.$2, nearest.$2) : entry.$2;
      if (actualDist <= maxRadiusM) {
        out.add((entry.$1, actualDist, nearest?.$1));
      }
    }
    out.sort((a, b) => a.$2.compareTo(b.$2));
    return out;
  }

  static double _mtrLineSpeedKmh(String line) {
    switch (line) {
      case 'AEL':
        return 85.0;
      case 'TCL':
        return 72.0;
      case 'TML':
        return 64.0;
      case 'EAL':
        return 62.0;
      case 'DRL':
        return 55.0;
      case 'SIL':
        return 52.0;
      case 'TKL':
        return 50.0;
      default:
        return 42.0; // TWL, KTL, ISL urban lines
    }
  }

  static Map<int, List<_MtrEdge>> _getMtrGraph(TransitDatabase db) {
    if (_mtrGraph != null) return _mtrGraph!;
    final g = <int, List<_MtrEdge>>{};

    for (final r in db.routes) {
      if (r.mode != TransportMode.mtr) continue;
      final speedKmh = _mtrLineSpeedKmh(r.routeNo);
      for (int i = 0; i < r.stopIndices.length - 1; i++) {
        final u = r.stopIndices[i];
        final v = r.stopIndices[i + 1];
        final su = db.stops[u];
        final sv = db.stops[v];
        final distKm =
            TransitDatabase.distanceMeters(su.lat, su.lng, sv.lat, sv.lng) / 1000.0;
        final segMin = max(2, (distKm / speedKmh * 60.0 + 0.65).round());
        (g[u] ??= []).add(_MtrEdge(
          toIdx: v,
          line: r.routeNo,
          bound: r.bound,
          costMin: segMin,
        ));
      }
    }

    void addPaidWalk(String aCode, String bCode, int mins) {
      final a = db.stopIdToIdx[aCode];
      final b = db.stopIdToIdx[bCode];
      if (a != null && b != null) {
        (g[a] ??= []).add(_MtrEdge(
          toIdx: b,
          line: 'WALK',
          bound: '',
          costMin: mins,
          isWalkTransfer: true,
        ));
        (g[b] ??= []).add(_MtrEdge(
          toIdx: a,
          line: 'WALK',
          bound: '',
          costMin: mins,
          isWalkTransfer: true,
        ));
      }
    }

    // Realistic underground interchange tunnels (ONLY usable as part of an actual MTR ride!)
    for (final p in _kPaidWalkInterchanges) {
      addPaidWalk(p.$1, p.$2, p.$3);
    }

    _mtrGraph = g;
    return g;
  }

  static _MtrPathResult? _findMtrPath(
    TransitDatabase db,
    int startStopIdx,
    int endStopIdx, {
    DateTime? depTime,
  }) {
    if (startStopIdx == endStopIdx) return null;
    final graph = _getMtrGraph(db);
    if (!graph.containsKey(startStopIdx) || !graph.containsKey(endStopIdx)) {
      return null;
    }

    final refTime = depTime ?? TransitDatabase.nowHongKong();
    final startCode = db.stops[startStopIdx].stopId;
    final endCode = db.stops[endStopIdx].stopId;
    final allowAel = startCode == 'AIR' ||
        startCode == 'AWE' ||
        endCode == 'AIR' ||
        endCode == 'AWE';

    final bestCost = <String, int>{};
    final prevState = <String, (String? prevKey, int fromIdx, _MtrEdge edge)>{};
    final queue = Queue<(int cost, int stopIdx, String line)>();

    const startKey = 'START';
    queue.add((0, startStopIdx, ''));
    bestCost['$startStopIdx|'] = 0;

    String? goalKey;
    int goalBest = 1 << 30;

    while (queue.isNotEmpty) {
      final cur = queue.removeFirst();
      final cost = cur.$1;
      final u = cur.$2;
      final curLine = cur.$3;
      final curKey = '$u|$curLine';
      if (cost > (bestCost[curKey] ?? (1 << 30))) continue;
      if (cost >= goalBest) continue;

      if (u == endStopIdx) {
        goalBest = cost;
        goalKey = curKey;
        continue;
      }

      final stationCode = db.stops[u].stopId;
      for (final edge in (graph[u] ?? const <_MtrEdge>[])) {
        // Domestic MTR journeys never board the separate-fare Airport Express (AEL)
        if (edge.line == 'AEL' && !allowAel) continue;
        // Avoid redundant back-to-back tunnel walk edges
        if (edge.isWalkTransfer && curLine == 'WALK') continue;

        final nextLine = edge.isWalkTransfer ? 'WALK' : edge.line;
        int transferPenalty = 0;
        if (curLine == 'WALK' && !edge.isWalkTransfer) {
          // Boarding wait for next train after walking through interchange tunnel
          transferPenalty = 3;
        } else if (curLine.isNotEmpty &&
            curLine != 'WALK' &&
            !edge.isWalkTransfer &&
            curLine != edge.line) {
          // Walk time between platforms + realistic ~3 min train wait penalty
          transferPenalty = AppPrefs.scaleWalkMinutes(
                MtrGuideData.lookupInterchange(stationCode, curLine, edge.line)
                    .walkMinutes,
              ) +
              3;
        }
        final edgeCost = edge.isWalkTransfer
            ? AppPrefs.scaleWalkMinutes(edge.costMin)
            : edge.costMin;
        final nextCost = cost + edgeCost + transferPenalty;
        final nextKey = '${edge.toIdx}|$nextLine';

        if (nextCost < (bestCost[nextKey] ?? (1 << 30)) && nextCost < goalBest) {
          bestCost[nextKey] = nextCost;
          prevState[nextKey] =
              (curKey == '$startStopIdx|' ? startKey : curKey, u, edge);
          queue.add((nextCost, edge.toIdx, nextLine));
        }
      }
    }

    if (goalKey == null) return null;

    final edges = <(int fromIdx, _MtrEdge edge)>[];
    String? cursor = goalKey;
    while (cursor != null && cursor != startKey) {
      final rec = prevState[cursor];
      if (rec == null) break;
      edges.add((rec.$2, rec.$3));
      cursor = rec.$1;
    }
    final ordered = edges.reversed.toList();
    if (ordered.isEmpty) return null;

    // Group edges into continuous line segments or tunnel walks
    final rawSegments = <({
      bool isWalk,
      int fromIdx,
      int toIdx,
      String line,
      String bound,
      int stopsCnt,
      int durMin,
    })>[];

    int i = 0;
    while (i < ordered.length) {
      final first = ordered[i];
      if (first.$2.isWalkTransfer) {
        rawSegments.add((
          isWalk: true,
          fromIdx: first.$1,
          toIdx: first.$2.toIdx,
          line: 'WALK',
          bound: '',
          stopsCnt: 0,
          durMin: first.$2.costMin,
        ));
        i++;
        continue;
      }

      final line = first.$2.line;
      final bound = first.$2.bound;
      final legStartIdx = first.$1;
      int legEndIdx = first.$2.toIdx;
      int stopsCnt = 1;
      int dur = first.$2.costMin;
      int j = i + 1;
      while (j < ordered.length &&
          !ordered[j].$2.isWalkTransfer &&
          ordered[j].$2.line == line) {
        legEndIdx = ordered[j].$2.toIdx;
        stopsCnt++;
        dur += ordered[j].$2.costMin;
        j++;
      }
      rawSegments.add((
        isWalk: false,
        fromIdx: legStartIdx,
        toIdx: legEndIdx,
        line: line,
        bound: bound,
        stopsCnt: stopsCnt,
        durMin: max(3, dur),
      ));
      i = j;
    }

    // CRITICAL VALIDATION:
    // Never return an MTR path that has NO actual MTR train ride (e.g. HOK <-> CEN
    // or TST <-> ETS walk-only!), while ALLOWING genuine train journeys that begin/end
    // via an interchange tunnel (e.g. TUM -> TCL -> HOK-CEN -> CEN, or HOK-CEN -> ISL -> CAB).
    if (rawSegments.every((s) => s.isWalk)) return null;

    final legs = <RouteLeg>[];
    final exactFare = db.mtrFares['$startCode|$endCode'];
    final hasAel = ordered.any((e) => e.$2.line == 'AEL');

    MtrFareTuple aelFareTuple(String a, String b) {
      final pair = {a, b};
      double adult;
      if (pair.contains('HOK') || pair.contains('CEN')) {
        adult = 120.0;
      } else if (pair.contains('KOW')) {
        adult = 105.0;
      } else if (pair.contains('TSY')) {
        adult = 73.0;
      } else if (pair.contains('AIR') && pair.contains('AWE')) {
        adult = 6.5;
      } else {
        adult = 73.0;
      }
      final half = double.parse((adult * 0.5).toStringAsFixed(1));
      return MtrFareTuple(adult, half, adult, half);
    }

    final domesticTrainSegs =
        rawSegments.where((s) => !s.isWalk && s.line != 'AEL').toList();
    MtrFareTuple? domesticExactFare;
    double domesticFallbackFare = 0.0;
    if (hasAel && domesticTrainSegs.isNotEmpty) {
      final domStart = db.stops[domesticTrainSegs.first.fromIdx].stopId;
      final domEnd = db.stops[domesticTrainSegs.last.toIdx].stopId;
      domesticExactFare = db.mtrFares['$domStart|$domEnd'];
      final totalDomStops =
          domesticTrainSegs.fold<int>(0, (s, seg) => s + seg.stopsCnt);
      domesticFallbackFare = double.parse(
        (4.9 + totalDomStops * 1.1).clamp(4.9, 25.0).toStringAsFixed(1),
      );
    }
    bool assignedDomesticFare = false;

    for (int sIdx = 0; sIdx < rawSegments.length; sIdx++) {
      final seg = rawSegments[sIdx];
      final fromS = db.stops[seg.fromIdx];
      final toS = db.stops[seg.toIdx];

      if (seg.isWalk) {
        final isBetweenTrains =
            sIdx > 0 && sIdx + 1 < rawSegments.length && !rawSegments[sIdx + 1].isWalk;
        final nextWaitMin = isBetweenTrains
            ? _estimateMtrWaitMinutes(refTime, line: rawSegments[sIdx + 1].line)
            : 0;
        final walkMin = AppPrefs.scaleWalkMinutes(seg.durMin);
        const tunnelExtra = '港鐵站內長行人隧道，不另收費';
        legs.add(RouteLeg(
          mode: TransportMode.walk,
          routeNo: '站內轉線',
          routeDisplay: '站內長隧道',
          fromName: '${fromS.nameZh}站',
          toName: '${toS.nameZh}站',
          stopsCount: 0,
          durationMin: walkMin + nextWaitMin,
          adultFare: 0.0,
          note: isBetweenTrains
              ? formatTransferNote(
                  walkMin: walkMin,
                  walkDetailExtra: tunnelExtra,
                )
              : '港鐵站內長行人隧道（步行約 $walkMin 分鐘，不另收費）',
          isTransferLeg: isBetweenTrains,
          walkMin: walkMin,
          walkDetailExtra: tunnelExtra,
          estimatedWaitMin: isBetweenTrains ? nextWaitMin : null,
          headwayHint: isBetweenTrains ? '港鐵班次' : null,
          fromStopId: fromS.stopId,
          toStopId: toS.stopId,
        ));
        continue;
      }

      final lineZh = TransitDatabase.mtrLineNames[seg.line] ?? seg.line;
      final lineEstWait = _estimateMtrWaitMinutes(refTime, line: seg.line);
      double legAdultFare = 0.0;
      MtrFareTuple? legTuple;
      if (hasAel) {
        if (seg.line == 'AEL') {
          legTuple = aelFareTuple(fromS.stopId, toS.stopId);
          legAdultFare = legTuple.adult;
        } else if (!assignedDomesticFare) {
          assignedDomesticFare = true;
          if (domesticExactFare != null) {
            legAdultFare = domesticExactFare.adult;
            legTuple = domesticExactFare;
          } else {
            legAdultFare = domesticFallbackFare;
          }
        }
      } else if (legs.where((l) => l.mode == TransportMode.mtr).isEmpty) {
        if (exactFare != null) {
          legAdultFare = exactFare.adult;
          legTuple = exactFare;
        } else {
          legAdultFare = double.parse(
            (4.9 + seg.stopsCnt * 1.1).clamp(4.9, 25.0).toStringAsFixed(1),
          );
        }
      }

      legs.add(RouteLeg(
        mode: TransportMode.mtr,
        routeNo: seg.line,
        routeDisplay: lineZh,
        fromName: '${fromS.nameZh}站',
        toName: '${toS.nameZh}站',
        stopsCount: seg.stopsCnt,
        durationMin: seg.durMin,
        adultFare: legAdultFare,
        mtrLine: seg.line,
        mtrFromSta: fromS.stopId,
        mtrToSta: toS.stopId,
        bound: seg.bound,
        exactMtrFare: legTuple,
        note: '$lineZh（共 ${seg.stopsCnt} 個站）',
        estimatedWaitMin: lineEstWait,
        headwayHint: '港鐵班次',
      ));

      // Always add an explicit in-station transfer leg so leg durations ALWAYS equal totalTimeMin!
      final hasNextSeg = sIdx + 1 < rawSegments.length;
      if (hasNextSeg && !rawSegments[sIdx + 1].isWalk) {
        final nextLine = rawSegments[sIdx + 1].line;
        final guide =
            MtrGuideData.lookupInterchange(toS.stopId, seg.line, nextLine);
        final walkMin = AppPrefs.scaleWalkMinutes(guide.walkMinutes);
        final nextWaitMin = _estimateMtrWaitMinutes(refTime, line: nextLine);
        final xferExtra = guide.isCrossPlatform ? '同層對面月台' : '港鐵站內轉乘';
        legs.add(RouteLeg(
          mode: TransportMode.walk,
          routeNo: '站內轉線',
          routeDisplay: '站內轉線',
          fromName: '${toS.nameZh}站（$lineZh）',
          toName:
              '${toS.nameZh}站（${TransitDatabase.mtrLineNames[nextLine] ?? nextLine}）',
          stopsCount: 0,
          durationMin: walkMin + nextWaitMin,
          adultFare: 0.0,
          note: formatTransferNote(
            walkMin: walkMin,
            walkDetailExtra: xferExtra,
          ),
          isTransferLeg: true,
          walkMin: walkMin,
          walkDetailExtra: xferExtra,
          estimatedWaitMin: nextWaitMin,
          headwayHint: '港鐵班次',
          fromStopId: toS.stopId,
          toStopId: toS.stopId,
        ));
      }
    }

    final totalRide = legs.fold<int>(0, (s, l) => s + l.durationMin);

    return _MtrPathResult(
      legs: legs,
      totalRideMin: totalRide,
      fareTuple: exactFare,
    );
  }


  static bool isLegRestricted({
    required RouteLeg leg,
    required TransitPlace origin,
    required TransitPlace dest,
    required TransitDatabase db,
    PassengerType passengerType = PassengerType.adult,
    PaymentMethod paymentMethod = PaymentMethod.octopus,
  }) {
    if (leg.mode == TransportMode.walk) return false;

    final zs = ZoneService.instance;
    final oz = zs.zoneOf(origin.lat, origin.lng);
    final dz = zs.zoneOf(dest.lat, dest.lng);

    // R7: Flat concession fare (elderly Octopus on non-excluded routes) -> no restriction
    if (passengerType == PassengerType.elderly &&
        paymentMethod == PaymentMethod.octopus) {
      if (leg.mode == TransportMode.mtr) {
        if (leg.mtrLine != 'AEL') return false;
      } else if (!FareCalculator.isElderlyConcessionExcluded(leg)) {
        return false;
      }
    }

    // R5: Exempt ordinary MTR lines (only AEL is restricted by R3)
    if (leg.mode == TransportMode.mtr) {
      if (leg.mtrLine == 'AEL') {
        final destInAp = zs.isInAirportArea(
          dest.lat,
          dest.lng,
          nameZh: dest.nameZh,
          nameEn: dest.nameEn,
        );
        return !destInAp;
      }
      return false;
    }

    final rIdx = leg.routeIdx;
    if (rIdx == null || rIdx < 0 || rIdx >= db.routes.length) return false;
    final r = db.routes[rIdx];
    final flags = zs.flagsForRoute(rIdx);

    // R3: Airport bus restriction (applies even for mixed zones R8)
    final destInAp = zs.isInAirportArea(
      dest.lat,
      dest.lng,
      nameZh: dest.nameZh,
      nameEn: dest.nameEn,
    );
    if (!destInAp && (flags?.isAirport ?? false)) {
      final lastStop =
          r.stopIndices.isNotEmpty ? db.stops[r.stopIndices.last] : null;
      final routeDestInAp = lastStop != null &&
          zs.isInAirportArea(
            lastStop.lat,
            lastStop.lng,
            nameZh: r.destZh,
          );
      if (routeDestInAp) return true;
    }

    // R4: Border bus restriction (applies even for mixed zones R8)
    final destInBd = zs.isInBorderArea(
      dest.lat,
      dest.lng,
      nameZh: dest.nameZh,
      nameEn: dest.nameEn,
    );
    if (!destInBd && (flags?.isBorder ?? false)) {
      final lastStop =
          r.stopIndices.isNotEmpty ? db.stops[r.stopIndices.last] : null;
      final routeDestInBd = lastStop != null &&
          zs.isInBorderArea(
            lastStop.lat,
            lastStop.lng,
            nameZh: r.destZh,
          );
      if (routeDestInBd) return true;
    }

    // R6: Island-exempt endpoints skip R1 & R2
    final exempt = zs.isIslandExempt(
          origin.lat,
          origin.lng,
          nameZh: origin.nameZh,
          nameEn: origin.nameEn,
        ) ||
        zs.isIslandExempt(
          dest.lat,
          dest.lng,
          nameZh: dest.nameZh,
          nameEn: dest.nameEn,
        );
    if (exempt) return false;

    // R8: Mixed zones have no hard harbour restriction
    if (oz != dz) return false;

    // R1 (oz == A && dz == A) & R2 (oz == B && dz == B)
    final isCrossHarbour = flags?.isCrossHarbour ?? false;
    if (!isCrossHarbour) {
      // Also check if any stop in this leg enters the opposite zone
      final sIdx = leg.stopIdx;
      if (sIdx != null) {
        final bPos = r.stopIndices.indexOf(sIdx);
        if (bPos != -1) {
          final aPos = min(r.stopIndices.length - 1, bPos + leg.stopsCount);
          for (int k = bPos; k <= aPos; k++) {
            final s = db.stops[r.stopIndices[k]];
            if (zs.zoneOf(s.lat, s.lng) != oz) return true;
          }
        }
      }
      return false;
    }

    // Cross-harbour bus: check direction using route destination zone & ha
    final lastStop =
        r.stopIndices.isNotEmpty ? db.stops[r.stopIndices.last] : null;
    final routeDestZone =
        lastStop != null ? zs.zoneOf(lastStop.lat, lastStop.lng) : oz;
    // If route's destination is in the opposite zone, it's heading toward
    // the tunnel (high full-fare pre-crossing section) -> exclude!
    if (routeDestZone != oz) return true;

    // If route's destination is in the same zone (post-crossing), check whether
    // the boarding stop is before or after the harbour crossing (ha).
    final ha = flags?.harbourCrossAfterStopPos ?? -1;
    final sIdx = leg.stopIdx;
    if (ha > 0 && sIdx != null) {
      final bPos = r.stopIndices.indexOf(sIdx);
      if (bPos != -1 && bPos < ha) return true;
    }
    return false;
  }

  static bool _isLegRestrictedFast({
    required RouteLeg leg,
    required TransitDatabase db,
    required ZoneService zs,
    required bool ozIsB,
    required bool dzIsB,
    required bool destInAp,
    required bool destInBd,
    required bool isExempt,
    required PassengerType passengerType,
    required PaymentMethod paymentMethod,
  }) {
    if (leg.mode == TransportMode.walk) return false;

    // R7: Flat concession fare (elderly Octopus on non-excluded routes) -> no restriction
    if (passengerType == PassengerType.elderly &&
        paymentMethod == PaymentMethod.octopus) {
      if (leg.mode == TransportMode.mtr) {
        if (leg.mtrLine != 'AEL') return false;
      } else if (!FareCalculator.isElderlyConcessionExcluded(leg)) {
        return false;
      }
    }

    // R5: Exempt ordinary MTR lines (only AEL is restricted by R3)
    if (leg.mode == TransportMode.mtr) {
      return leg.mtrLine == 'AEL' && !destInAp;
    }

    final rIdx = leg.routeIdx;
    if (rIdx == null || rIdx < 0 || rIdx >= db.routes.length) return false;
    final r = db.routes[rIdx];
    final flags = zs.flagsForRoute(rIdx);

    // R3: Airport bus restriction (applies even for mixed zones R8)
    if (!destInAp && (flags?.isAirport ?? false)) {
      if (r.stopIndices.isNotEmpty &&
          zs.stopInAirportArea(r.stopIndices.last)) {
        return true;
      }
    }

    // R4: Border bus restriction (applies even for mixed zones R8)
    if (!destInBd && (flags?.isBorder ?? false)) {
      if (r.stopIndices.isNotEmpty &&
          zs.stopInBorderArea(r.stopIndices.last)) {
        return true;
      }
    }

    // R6: Island-exempt endpoints skip R1 & R2
    if (isExempt) return false;

    // R8: Mixed zones have no hard harbour restriction
    if (ozIsB != dzIsB) return false;

    // R1 (oz == A && dz == A) & R2 (oz == B && dz == B)
    final isCrossHarbour = flags?.isCrossHarbour ?? false;
    if (!isCrossHarbour) {
      final sIdx = leg.stopIdx;
      if (sIdx != null) {
        final bPos = r.stopIndices.indexOf(sIdx);
        if (bPos != -1) {
          final aPos = min(r.stopIndices.length - 1, bPos + leg.stopsCount);
          for (int k = bPos; k <= aPos; k++) {
            if (zs.stopIsZoneB(r.stopIndices[k]) != ozIsB) return true;
          }
        }
      }
      return false;
    }

    // Cross-harbour bus: check direction using route destination zone & ha
    final routeDestIsB = r.stopIndices.isNotEmpty
        ? zs.stopIsZoneB(r.stopIndices.last)
        : ozIsB;
    if (routeDestIsB != ozIsB) return true;

    final ha = flags?.harbourCrossAfterStopPos ?? -1;
    final sIdx = leg.stopIdx;
    if (ha > 0 && sIdx != null) {
      final bPos = r.stopIndices.indexOf(sIdx);
      if (bPos != -1 && bPos < ha) return true;
    }
    return false;
  }

  static const int _ferryStopMask = 256 | 512; // starFerry (op 9) | ferry (op 10)

  static String? _islandKeywordForPlace(TransitPlace place) {
    final zh = '${place.nameZh} ${place.subtitle}';
    const zhMap = <(String, String)>[
      ('蒲台', '蒲台'),
      ('東龍洲', '東龍'),
      ('東龍島', '東龍'),
      ('東龍', '東龍'),
      ('吉澳', '吉澳'),
      ('鴨洲', '鴨洲'),
      ('塔門', '塔門'),
      ('東平洲', '東平洲'),
      ('平洲', '東平洲'),
      ('坪洲', '坪洲'),
      ('南丫', '南丫'),
      ('榕樹灣', '榕樹灣'),
      ('索罟灣', '索罟灣'),
      ('長洲', '長洲'),
      ('梅窩', '梅窩'),
      ('大澳', '大澳'),
      ('愉景灣', '愉景灣'),
      ('喜靈洲', '喜靈洲'),
      ('馬灣', '馬灣'),
    ];
    for (final (pat, kw) in zhMap) {
      if (zh.contains(pat)) return kw;
    }
    final en = place.nameEn.toLowerCase();
    const enMap = <(String, String)>[
      ('po toi', '蒲台'),
      ('tung lung', '東龍'),
      ('kat o', '吉澳'),
      ('ap chau', '鴨洲'),
      ('tap mun', '塔門'),
      ('tung ping chau', '東平洲'),
      ('peng chau', '坪洲'),
      ('lamma', '南丫'),
      ('cheung chau', '長洲'),
    ];
    for (final (pat, kw) in enMap) {
      if (en.contains(pat)) return kw;
    }
    return null;
  }

  static List<(int, double)> _findWidenedFerryStops(
    TransitDatabase db,
    TransitPlace place,
    double baseRadius,
  ) {
    final islandKw = _islandKeywordForPlace(place);
    for (final w in const [1000.0, 1500.0, 2000.0, 3000.0]) {
      if (w <= baseRadius) continue;
      if (w > 1500.0 && islandKw == null) break;
      final hits = [
        for (final e in db.findNearbyStops(place.lat, place.lng, w))
          if ((db.stops[e.$1].mask & _ferryStopMask) != 0 &&
              db.stopToRoutes[e.$1].any((rIdx) =>
                  !ZoneService.instance.isRouteHidden(rIdx) &&
                  (db.routes[rIdx].mode == TransportMode.ferry ||
                      db.routes[rIdx].mode == TransportMode.starFerry)) &&
              (e.$2 <= 1500.0 ||
                  (islandKw != null &&
                      db.stops[e.$1].nameZh.contains(islandKw))))
            e,
      ];
      if (hits.isNotEmpty) return hits;
    }
    return const [];
  }

  /// Finds routes serving [dest] (subject to [enabledModes] and outlying-island
  /// ferry widening) that exist in the loaded DB but cannot be boarded at
  /// [departureTimeHk] (either non-operating on that day/holiday or all daily
  /// departures have already left).
  static List<DbRoute> findNonOperatingRoutesToDest(
    TransitPlace dest, {
    required DateTime departureTimeHk,
    double searchRadiusMeters = 500,
    Set<TransportMode>? enabledModes,
  }) {
    final db = TransitDatabase.instance;
    if (!db.isLoaded) return const [];
    if (enabledModes != null && enabledModes.isEmpty) return const [];

    final radius = searchRadiusMeters.clamp(150.0, 1000.0);
    final ferryEnabled = enabledModes == null ||
        enabledModes.isEmpty ||
        enabledModes.contains(TransportMode.ferry) ||
        enabledModes.contains(TransportMode.starFerry);

    final destStopIds = <int>{};
    final destIdx = dest.dbStopIdx;
    if (destIdx != null && destIdx >= 0 && destIdx < db.stops.length) {
      destStopIds.add(destIdx);
    } else {
      final nearby = db.findNearbyStops(dest.lat, dest.lng, radius);
      if (nearby.isNotEmpty) {
        destStopIds.addAll(nearby.map((e) => e.$1));
      } else if (ferryEnabled) {
        destStopIds.addAll(
          _findWidenedFerryStops(db, dest, radius).map((e) => e.$1),
        );
      }
    }
    if (destStopIds.isEmpty) return const [];

    bool modeAllowed(DbRoute r) {
      if (enabledModes == null || enabledModes.isEmpty) return true;
      if (r.mode == TransportMode.kmbCtb || _isJointKmbCtbRoute(db, r)) {
        return enabledModes.contains(TransportMode.kmb) ||
            enabledModes.contains(TransportMode.ctb);
      }
      return enabledModes.contains(r.mode);
    }

    final seenKeys = <String>{};
    final out = <DbRoute>[];
    for (final sIdx in destStopIds) {
      for (final rIdx in db.stopToRoutes[sIdx]) {
        if (ZoneService.instance.isRouteHidden(rIdx)) continue;
        final r = db.routes[rIdx];
        if (r.mode == TransportMode.mtr || !modeAllowed(r)) continue;
        final pos = r.stopIndices.indexOf(sIdx);
        if (pos <= 0) continue;
        final canSail = db.isRouteOperating(r, departureTimeHk) ||
            r.nextDepartureMin(departureTimeHk, db.holidays) != null;
        if (canSail) continue;
        final key = '${r.mode.name}|${r.routeNo}';
        if (!seenKeys.add(key)) continue;
        out.add(r);
      }
    }

    out.sort((a, b) {
      final aNotToday = !a.operatesOnDay(departureTimeHk, db.holidays);
      final bNotToday = !b.operatesOnDay(departureTimeHk, db.holidays);
      if (aNotToday != bNotToday) return aNotToday ? -1 : 1;
      final aFerry = a.mode == TransportMode.ferry || a.mode == TransportMode.starFerry;
      final bFerry = b.mode == TransportMode.ferry || b.mode == TransportMode.starFerry;
      if (aFerry != bFerry) return aFerry ? -1 : 1;
      final aRestricted = a.combinedDayMask != 0 && a.combinedDayMask != 127;
      final bRestricted = b.combinedDayMask != 0 && b.combinedDayMask != 127;
      if (aRestricted != bRestricted) return aRestricted ? -1 : 1;
      return a.routeNo.compareTo(b.routeNo);
    });
    return out;
  }

  static const double kCuhkAltBeatMarginMin = 5.0;

  static Future<List<RouteOption>> planRoutes(
    TransitPlace origin,
    TransitPlace dest, {
    double searchRadiusMeters = 400,
    DateTime? departureTimeHk,
    PaymentMethod paymentMethod = PaymentMethod.octopus,
    PassengerType passengerType = PassengerType.adult,
    bool? avoidHighFareRoutesOverride,
    Set<TransportMode>? enabledModes,
    bool fetchLiveEta = true,
    bool forceRefreshEta = false,
    Future<List<EtaEntry>> Function(RouteLeg leg)? liveEtaFetcherOverride,
    bool expandCuhk = true,
  }) async {
    if (enabledModes != null && enabledModes.isEmpty) {
      return [];
    }
    if (expandCuhk && dest.id == 'cuhk') {
      final nowHk = departureTimeHk ?? DateTime.now();
      Future<List<RouteOption>> runEntrance(TransitPlace e) => planRoutes(
            origin,
            e,
            searchRadiusMeters: searchRadiusMeters,
            departureTimeHk: departureTimeHk,
            paymentMethod: paymentMethod,
            passengerType: passengerType,
            avoidHighFareRoutesOverride: avoidHighFareRoutesOverride,
            enabledModes: enabledModes,
            fetchLiveEta: fetchLiveEta,
            forceRefreshEta: forceRefreshEta,
            liveEtaFetcherOverride: liveEtaFetcherOverride,
            expandCuhk: false,
          );
      final uniOpts = await runEntrance(ZoneService.kCuhkEntrances[0]);
      final ccOpts = await runEntrance(ZoneService.kCuhkEntrances[1]);
      final fpOpts = await runEntrance(ZoneService.kCuhkEntrances[2]);

      double cost(RouteOption o) =>
          perceivedCost(o, departureTimeHk: nowHk);
      final bestUniCost = uniOpts.isEmpty
          ? double.infinity
          : uniOpts.map(cost).reduce(min);

      final combined = <RouteOption>[...uniOpts];
      for (final o in [...ccOpts, ...fpOpts]) {
        if (uniOpts.isEmpty || cost(o) <= bestUniCost - kCuhkAltBeatMarginMin) {
          combined.add(o);
        }
      }
      final seenIds = <String>{};
      final deduped = <RouteOption>[];
      for (final o in combined) {
        if (seenIds.add('${o.title}|${o.legs.map((l) => l.routeNo).join(',')}')) {
          deduped.add(o);
        }
      }
      deduped.sort((a, b) => cost(a).compareTo(cost(b)));
      return deduped;
    }
    final db = TransitDatabase.instance;
    await db.ensureLoaded();
    await ZoneService.instance.load();
    await ElevationService.instance.ensureLoaded();
    await MtrStatusService.ensureLoaded();
    await FerryFareService.instance.ensureLoaded();

    bool isMtrLegInServiceHours(RouteLeg leg, DateTime boardTimeHk) {
      if (leg.mode != TransportMode.mtr) return true;
      final code = (leg.mtrLine ?? leg.routeNo).toUpperCase();
      for (final line in MtrStatusService.lines) {
        if (line.code.toUpperCase() == code) {
          final b = (leg.bound ?? '').toUpperCase();
          if (b == 'UT' || b == 'O' || b.endsWith('-UT')) {
            return line.upWindow.isOpenAt(boardTimeHk);
          }
          if (b == 'DT' || b == 'I' || b.endsWith('-DT')) {
            return line.downWindow.isOpenAt(boardTimeHk);
          }
          return MtrStatusService.isWithinServiceHours(line, boardTimeHk);
        }
      }
      return true;
    }

    final depTime = departureTimeHk ?? TransitDatabase.nowHongKong();
    final isNowQuery =
        TransitDatabase.nowHongKong().difference(depTime).inMinutes.abs() <= 20;

    final straightDist =
        TransitDatabase.distanceMeters(origin.lat, origin.lng, dest.lat, dest.lng);
    if (straightDist < 80) {
      return [];
    }

    // Walking search radius supported up to 1 km (1000m)
    final radius = searchRadiusMeters.clamp(150.0, 1000.0);
    final isMtrOnly = enabledModes != null &&
        enabledModes.length == 1 &&
        enabledModes.contains(TransportMode.mtr);
    final mtrRadius = isMtrOnly ? max(radius, 800.0) : radius;
    final destMtrRadius = ZoneService.instance.destWideMtrRadius(dest, mtrRadius);
    final destUnverifiedWalkFactor =
        ZoneService.instance.destUnverifiedWalkFactor(dest);
    final origNearby = db.findNearbyStops(origin.lat, origin.lng, radius);
    final destNearby = db.findNearbyStops(dest.lat, dest.lng, radius);

    // Outlying islands often place landmark coordinates >1 km from the single
    // pier; progressively widen (1000 -> 1500 -> 2000 -> 3000 m) for ferry stops
    // only when no regular stop exists within `radius` and ferry mode is enabled.
    // Beyond 1500 m, require the pier name to match the place's island keyword
    // so coastal points never snap across water to another island's pier.
    const ferryStopMask = 256 | 512; // starFerry (op 9) | ferry (op 10)
    final ferryEnabled = enabledModes == null ||
        enabledModes.isEmpty ||
        enabledModes.contains(TransportMode.ferry) ||
        enabledModes.contains(TransportMode.starFerry);

    final origIdx = (origin.dbStopIdx != null &&
            origin.dbStopIdx! >= 0 &&
            origin.dbStopIdx! < db.stops.length)
        ? origin.dbStopIdx
        : null;
    final destIdx = (dest.dbStopIdx != null &&
            dest.dbStopIdx! >= 0 &&
            dest.dbStopIdx! < db.stops.length)
        ? dest.dbStopIdx
        : null;

    final origFerryFallback =
        (origNearby.isEmpty && origIdx == null && ferryEnabled)
            ? _findWidenedFerryStops(db, origin, radius)
            : const <(int, double)>[];
    final destFerryFallback =
        (destNearby.isEmpty && destIdx == null && ferryEnabled)
            ? _findWidenedFerryStops(db, dest, radius)
            : const <(int, double)>[];

    final origDistMap = <int, double>{
      for (final e in origNearby) e.$1: e.$2,
      for (final e in origFerryFallback) e.$1: e.$2,
    };
    final destDistMap = <int, double>{
      for (final e in destNearby) e.$1: e.$2,
      for (final e in destFerryFallback) e.$1: e.$2,
    };
    if (origIdx != null) origDistMap[origIdx] = 0.0;
    if (destIdx != null) destDistMap[destIdx] = 0.0;

    final candidates = <RouteOption>[];
    final seenSignatures = <String, RouteOption>{};
    final fallbackSignatures = <String, RouteOption>{};
    final applyHighFareRules =
        avoidHighFareRoutesOverride ?? AppPrefs.instance.avoidHighFareRoutes;
    final zs = ZoneService.instance;
    bool ozIsB = false;
    bool dzIsB = false;
    bool destInAp = false;
    bool destInBd = false;
    bool isExempt = false;
    if (applyHighFareRules) {
      zs.precomputeForDatabase(db);
      ozIsB = zs.zoneOf(origin.lat, origin.lng) == 'B';
      dzIsB = zs.zoneOf(dest.lat, dest.lng) == 'B';
      destInAp = zs.isInAirportArea(
        dest.lat,
        dest.lng,
        nameZh: dest.nameZh,
        nameEn: dest.nameEn,
      );
      destInBd = zs.isInBorderArea(
        dest.lat,
        dest.lng,
        nameZh: dest.nameZh,
        nameEn: dest.nameEn,
      );
      isExempt = zs.isIslandExempt(
            origin.lat,
            origin.lng,
            nameZh: origin.nameZh,
            nameEn: origin.nameEn,
          ) ||
          zs.isIslandExempt(
            dest.lat,
            dest.lng,
            nameZh: dest.nameZh,
            nameEn: dest.nameEn,
          );
    }

    void addCandidate(String sig, RouteOption opt) {
      var legBoardTime = depTime;
      var addedFirstTransitWait = false;
      for (final leg in opt.legs) {
        if (leg.mode == TransportMode.mtr) {
          if (!isMtrLegInServiceHours(leg, legBoardTime)) {
            return;
          }
        } else if (leg.mode != TransportMode.walk && leg.routeIdx != null) {
          final rIdx = leg.routeIdx!;
          if (rIdx >= 0 &&
              rIdx < db.routes.length &&
              !_isRouteInServiceForBoard(
                  db.routes[rIdx], legBoardTime, db.holidays)) {
            return;
          }
        }
        final extraWait =
            (leg.mode != TransportMode.walk && !addedFirstTransitWait)
                ? (leg.estimatedWaitMin ?? 0)
                : 0;
        if (leg.mode != TransportMode.walk) {
          addedFirstTransitWait = true;
        }
        legBoardTime = legBoardTime.add(
          Duration(minutes: leg.durationMin + extraWait),
        );
      }
      bool hasRestricted = false;
      if (applyHighFareRules) {
        for (final leg in opt.legs) {
          final restricted = zs.isPrecomputed
              ? _isLegRestrictedFast(
                  leg: leg,
                  db: db,
                  zs: zs,
                  ozIsB: ozIsB,
                  dzIsB: dzIsB,
                  destInAp: destInAp,
                  destInBd: destInBd,
                  isExempt: isExempt,
                  passengerType: passengerType,
                  paymentMethod: paymentMethod,
                )
              : isLegRestricted(
                  leg: leg,
                  origin: origin,
                  dest: dest,
                  db: db,
                  passengerType: passengerType,
                  paymentMethod: paymentMethod,
                );
          if (restricted) {
            hasRestricted = true;
            break;
          }
        }
      }
      if (hasRestricted) {
        final tagged = RouteOption(
          id: opt.id,
          title: opt.title,
          legs: opt.legs,
          totalTimeMin: opt.totalTimeMin,
          originalAdultFare: opt.originalAdultFare,
          discountedAdultFare: opt.discountedAdultFare,
          discountDescription: opt.discountDescription,
          hasLiveEta: opt.hasLiveEta,
          isHigherFareFallback: true,
        );
        final exFb = fallbackSignatures[sig];
        if (exFb == null || tagged.totalTimeMin < exFb.totalTimeMin) {
          fallbackSignatures[sig] = tagged;
        }
        return;
      }
      final existing = seenSignatures[sig];
      if (existing == null) {
        seenSignatures[sig] = opt;
        return;
      }
      final newScore = opt.totalTimeMin + opt.discountedAdultFare * 1.25;
      final oldScore = existing.totalTimeMin + existing.discountedAdultFare * 1.25;
      if (newScore < oldScore - 0.05 ||
          ((newScore - oldScore).abs() <= 0.05 &&
              opt.discountedAdultFare < existing.discountedAdultFare)) {
        seenSignatures[sig] = opt;
      }
    }

    // 0. DIRECT PUBLIC-STREET WALKING OPTION when destination is within 1 km
    // (e.g. IFC -> Central Station is ~410m via public footbridge/streets, NOT paid MTR tunnel!)
    if (straightDist <= 1000) {
      final walkLeg = _makeRealisticWalkLeg(
        fromName: origin.nameZh,
        toName: dest.nameZh,
        fromLat: origin.lat,
        fromLng: origin.lng,
        toLat: dest.lat,
        toLng: dest.lng,
        overrideStraightMeters: straightDist,
        prefix: '經公眾街道／行人天橋直達',
      );
      addCandidate(
        'WALK_DIRECT',
        RouteOption(
          id: 'walk-direct',
          title: '直接步行前往（免費）',
          legs: [walkLeg],
          totalTimeMin: walkLeg.durationMin,
          originalAdultFare: 0.0,
          discountedAdultFare: 0.0,
        ),
      );
    }

    final depMin = depTime.hour * 60 + depTime.minute;
    final mtrOperating = depMin >= 345 || depMin <= 65;

    // A. MTR ROUTING (requires at least 1 actual MTR train ride; never paid-area walk only!)
    final origMtrs = mtrOperating
        ? _findNearbyMtrByExit(db, origin.lat, origin.lng, mtrRadius).take(3).toList()
        : <(int, double, MtrExitInfo?)>[];
    final destMtrs = mtrOperating
        ? _findNearbyMtrByExit(db, dest.lat, dest.lng, destMtrRadius).take(3).toList()
        : <(int, double, MtrExitInfo?)>[];

    if (mtrOperating && origIdx != null && db.stops[origIdx].isMtr) {
      if (!origMtrs.any((e) => e.$1 == origIdx)) {
        origMtrs.insert(0, (origIdx, 0.0, null));
      }
    }
    if (mtrOperating && destIdx != null && db.stops[destIdx].isMtr) {
      if (!destMtrs.any((e) => e.$1 == destIdx)) {
        destMtrs.insert(0, (destIdx, 0.0, null));
      }
    }

    for (final om in origMtrs) {
      for (final dm in destMtrs) {
        if (om.$1 == dm.$1) continue;
        final mtrPath = _findMtrPath(db, om.$1, dm.$1, depTime: depTime);
        if (mtrPath == null) continue;

        final origMtrStop = db.stops[om.$1];
        final destMtrStop = db.stops[dm.$1];
        final legs = <RouteLeg>[];
        if (_needsMtrAccessWalk(om.$2, origMtrStop.stopId)) {
          final exitLabel = '';
          legs.add(_makeRealisticWalkLeg(
            fromName: origin.nameZh,
            toName: '${origMtrStop.nameZh}站$exitLabel',
            fromLat: origin.lat,
            fromLng: origin.lng,
            toLat: om.$3?.lat ?? origMtrStop.lat,
            toLng: om.$3?.lng ?? origMtrStop.lng,
            overrideStraightMeters: om.$2,
            mtrStationCode: origMtrStop.stopId,
            prefix: '往港鐵${origMtrStop.nameZh}站$exitLabel',
          ));
        }
        legs.addAll(mtrPath.legs);
        if (_needsMtrAccessWalk(dm.$2, destMtrStop.stopId)) {
          final exitLabel = '';
          legs.add(_makeRealisticWalkLeg(
            fromName: '${destMtrStop.nameZh}站$exitLabel',
            toName: dest.nameZh,
            fromLat: dm.$3?.lat ?? destMtrStop.lat,
            fromLng: dm.$3?.lng ?? destMtrStop.lng,
            toLat: dest.lat,
            toLng: dest.lng,
            overrideStraightMeters: dm.$2,
            mtrStationCode: destMtrStop.stopId,
            prefix: '出站步行往目的地',
          ));
        }

        final bbi = FareCalculator.calculateAdultWithBbi(
          legs,
          paymentMethod: paymentMethod,
          travelDate: depTime,
        );
        // Exact sum of all leg durations — zero hidden mystery minutes!
        final totalMin = legs.fold<int>(0, (s, l) => s + l.durationMin);
        final lineSeq = mtrPath.legs
            .where((l) => l.mode == TransportMode.mtr)
            .map((l) => l.routeDisplay)
            .join(' → ');
        if (lineSeq.isEmpty) continue;

        addCandidate(
          'MTR|$lineSeq',
          RouteOption(
            id: 'mtr-${om.$1}-${dm.$1}',
            title: '港鐵 $lineSeq',
            legs: legs,
            totalTimeMin: totalMin,
            originalAdultFare: bbi.originalFare,
            discountedAdultFare: bbi.discountedFare,
            discountDescription: bbi.description,
          ),
        );
      }
    }

    bool routeModeAllowed(DbRoute r) {
      if (enabledModes == null || enabledModes.isEmpty) return true;
      if (r.mode == TransportMode.kmbCtb || _isJointKmbCtbRoute(db, r)) {
        return enabledModes.contains(TransportMode.kmb) ||
            enabledModes.contains(TransportMode.ctb);
      }
      return enabledModes.contains(r.mode);
    }

    bool origRouteCanStart(DbRoute r) =>
        _isRouteInServiceForBoard(r, depTime, db.holidays, leadGraceMin: 25);

    bool destRouteCanTransfer(DbRoute r) =>
        _isRouteInServiceForBoard(r, depTime, db.holidays, leadGraceMin: 90);

    // Filter to ONLY routes operating around depTime (verified strictly at actual
    // boarding time per leg), allowed by enabledModes, and boardable at sIdx
    final origRouteIndices = <int>{};
    for (final sIdx in origDistMap.keys) {
      for (final rIdx in db.stopToRoutes[sIdx]) {
        if (ZoneService.instance.isRouteHidden(rIdx)) continue;
        final r = db.routes[rIdx];
        if (r.mode != TransportMode.mtr &&
            routeModeAllowed(r) &&
            r.boardableAt(sIdx) &&
            origRouteCanStart(r)) {
          origRouteIndices.add(rIdx);
        }
      }
    }
    final destRouteIndices = <int>{};
    for (final sIdx in destDistMap.keys) {
      for (final rIdx in db.stopToRoutes[sIdx]) {
        if (ZoneService.instance.isRouteHidden(rIdx)) continue;
        final r = db.routes[rIdx];
        if (r.mode != TransportMode.mtr &&
            routeModeAllowed(r) &&
            destRouteCanTransfer(r)) {
          destRouteIndices.add(rIdx);
        }
      }
    }

    // B. DIRECT OPERATING BUS / GMB ROUTES
    final maxEndpointRealWalk = radius * 1.3;
    final origRealWalkCache = <int, double>{};
    double? getOrigRealWalk(int sIdx) {
      final cached = origRealWalkCache[sIdx];
      if (cached != null) return cached;
      final d = origDistMap[sIdx];
      if (d == null) return null;
      final w = d <= 45
          ? d
          : MtrGuideData.estimateHkWalk(
              fromLat: origin.lat,
              fromLng: origin.lng,
              toLat: db.stops[sIdx].lat,
              toLng: db.stops[sIdx].lng,
              overrideStraightMeters: d,
            ).walkMeters.toDouble();
      origRealWalkCache[sIdx] = w;
      return w;
    }

    final destRealWalkPlainCache = <int, double>{};
    final destRealWalkBusCache = <int, double>{};
    double? getDestRealWalk(int sIdx, {required bool isBusOrGmb}) {
      final useBus = isBusOrGmb && destUnverifiedWalkFactor != 1.0;
      final cache = useBus ? destRealWalkBusCache : destRealWalkPlainCache;
      final cached = cache[sIdx];
      if (cached != null) return cached;
      final d = destDistMap[sIdx];
      if (d == null) return null;
      final w = d <= 45
          ? d
          : MtrGuideData.estimateHkWalk(
              fromLat: db.stops[sIdx].lat,
              fromLng: db.stops[sIdx].lng,
              toLat: dest.lat,
              toLng: dest.lng,
              overrideStraightMeters: d,
              unverifiedWalkFactor: useBus && (db.stops[sIdx].mask & 4) == 0
                  ? destUnverifiedWalkFactor
                  : 1.0,
            ).walkMeters.toDouble();
      cache[sIdx] = w;
      return w;
    }

    final directRouteIndices = origRouteIndices.intersection(destRouteIndices);
    for (final rIdx in directRouteIndices) {
      final r = db.routes[rIdx];
      final isBusOrGmb = _isBusOrGmbMode(r.mode);

      int bestI = -1;
      int bestJ = -1;
      double bestScore = 1e18;

      for (int i = 0; i < r.stopIndices.length; i++) {
        final sIdx = r.stopIndices[i];
        if (db.stops[sIdx].nameZh.contains('落客站')) continue;
        final wOrig = getOrigRealWalk(sIdx);
        if (wOrig == null) continue;
        for (int j = i + 1; j < r.stopIndices.length; j++) {
          final wDest = getDestRealWalk(r.stopIndices[j], isBusOrGmb: isBusOrGmb);
          if (wDest == null) continue;
          final ride = _segmentRideMinutes(db, r, i, j);
          final outOfRadiusPenalty =
              (wOrig > maxEndpointRealWalk || wDest > maxEndpointRealWalk)
                  ? 1e6
                  : 0.0;
          final score = (wOrig + wDest) * 4.5 / 55.0 + ride + outOfRadiusPenalty;
          if (score < bestScore) {
            bestScore = score;
            bestI = i;
            bestJ = j;
          }
        }
      }

      if (bestI == -1 || bestJ == -1) continue;

      final sFrom = db.stops[r.stopIndices[bestI]];
      final sTo = db.stops[r.stopIndices[bestJ]];
      final dOrig = origDistMap[sFrom.idx]!;
      final dDest = destDistMap[sTo.idx]!;

      // Skip absurd bus rides where walking to/from stops is already as far as walking straight there!
      if (straightDist < 900 && (dOrig + dDest) >= straightDist * 0.95) {
        continue;
      }

      final rideMin = _segmentRideMinutes(db, r, bestI, bestJ);
      final (fare, fullFare, lrtTuple) = _resolveDbLegFare(
        db,
        r,
        bestI,
        bestJ,
        boardTime: depTime,
      );
      if (fare <= 0 &&
          r.mode != TransportMode.ferry &&
          r.mode != TransportMode.starFerry) {
        continue;
      }

      final legs = <RouteLeg>[];
      int walk1Min = 0;
      if (dOrig > 45) {
        final walk1Leg = _makeRealisticWalkLeg(
          fromName: origin.nameZh,
          toName: sFrom.nameZh,
          fromLat: origin.lat,
          fromLng: origin.lng,
          toLat: sFrom.lat,
          toLng: sFrom.lng,
          overrideStraightMeters: dOrig,
          prefix: '往車站',
        );
        walk1Min = walk1Leg.durationMin;
        legs.add(walk1Leg);
      }

      final boardTime = depTime.add(Duration(minutes: walk1Min));
      if (!_isRouteInServiceForBoard(r, boardTime, db.holidays)) continue;
      final explicitFirst = r.hasExplicitDeparturesAt(boardTime, db.holidays);
      final int? wait1Min = explicitFirst
          ? _explicitDepartureWaitMinutes(r, boardTime, db.holidays)
          : null;
      if (explicitFirst && wait1Min == null) continue;

      final isJoint = _isJointKmbCtbRoute(db, r);
      final modeLabel = isJoint ? '九巴/城巴' : r.mode.label;
      final modeKey = _busModeDedupKey(db, r);

      legs.add(RouteLeg(
        mode: isJoint ? TransportMode.kmbCtb : r.mode,
        routeIdx: r.idx,
        stopIdx: sFrom.idx,
        routeNo: r.routeNo,
        routeDisplay: '$modeLabel ${r.routeNo}',
        fromName: sFrom.nameZh,
        toName: sTo.nameZh,
        stopsCount: bestJ - bestI,
        durationMin: rideMin,
        adultFare: fare,
        fullAdultFare: fullFare,
        stopId: sFrom.stopId,
        bound: r.bound,
        serviceType: r.serviceType,
        gtfsId: r.gtfsId,
        note: explicitFirst
            ? '往 ${r.destZh}（${_legHeadwayHint(r, boardTime, db.holidays)} · 途經 ${bestJ - bestI} 個站）'
            : '往 ${r.destZh}（途經 ${bestJ - bestI} 個站 · ${_legHeadwayHint(r, boardTime, db.holidays)}）',
        estimatedWaitMin: wait1Min,
        headwayHint: _legHeadwayHint(r, boardTime, db.holidays),
        usesHolidayFare: r.usesHolidayFareAt(depTime, db.holidays),
        boardStopSeq: bestI + 1,
      ));

      if (_shouldAddEgressWalkLeg(sTo, dest)) {
        legs.add(_makeRealisticWalkLeg(
          fromName: sTo.nameZh,
          toName: dest.nameZh,
          fromLat: sTo.lat,
          fromLng: sTo.lng,
          toLat: dest.lat,
          toLng: dest.lng,
          overrideStraightMeters: dDest,
          prefix: '落車往目的地',
          unverifiedWalkFactor:
              _isBusOrGmbMode(r.mode) ? destUnverifiedWalkFactor : 1.0,
        ));
      }

      final totalMin = legs.fold<int>(0, (s, l) => s + l.durationMin);
      addCandidate(
        'DIRECT|$modeKey|${r.routeNo}|${r.destZh}',
        RouteOption(
          id: 'dir-$rIdx-$bestI-$bestJ',
          title: '$modeLabel ${r.routeNo}（往${r.destZh}）直達',
          legs: legs,
          totalTimeMin: totalMin,
          originalAdultFare: fare,
          discountedAdultFare: fare,
        ),
      );
    }

    // C & D: 1-TRANSFER ROUTES (only for trips >= 650m; never suggest 2-vehicle transfers for short walks!)
    final maxDetourDist = straightDist * 1.45 + 2200.0;
    final ferryMaxDetourDist = max(maxDetourDist, straightDist * 2.2 + 5000.0);

    bool isCircularRoute(DbRoute r) =>
        r.destZh.contains('循環') ||
        (r.stopIndices.length >= 2 && r.stopIndices.first == r.stopIndices.last);

    /// Returns valid boarding positions (never the final terminus).
    /// For circular routes, returns best stop in BOTH outbound half and return half
    /// so boarding near the terminus never traps a passenger at the end of the loop.
    List<(int pos, double walkM)> findBoardPositions(
      DbRoute r, {
      required bool scoreWithFare,
    }) {
      final n = r.stopIndices.length;
      if (n < 2) return const [];
      if (!isCircularRoute(r)) {
        int bestPos = -1;
        double bestScore = 1e9;
        double bestWalk = 1e9;
        for (int i = 0; i < n - 1; i++) {
          final sIdx = r.stopIndices[i];
          if (db.stops[sIdx].nameZh.contains('落客站')) continue;
          final d = origDistMap[sIdx];
          if (d == null) continue;
          final sc = scoreWithFare
              ? d / 55.0 + r.fareAtPosition(i, hkTime: depTime, holidays: db.holidays) * 1.1
              : d;
          if (sc < bestScore) {
            bestScore = sc;
            bestPos = i;
            bestWalk = d;
          }
        }
        return bestPos == -1 ? const [] : [(bestPos, bestWalk)];
      }

      final mid = n ~/ 2;
      final out = <(int, double)>[];
      for (final (start, end) in [(0, mid), (mid, n - 1)]) {
        int bestPos = -1;
        double bestScore = 1e9;
        double bestWalk = 1e9;
        for (int i = start; i < end; i++) {
          final sIdx = r.stopIndices[i];
          if (db.stops[sIdx].nameZh.contains('落客站')) continue;
          final d = origDistMap[sIdx];
          if (d == null) continue;
          final sc = scoreWithFare
              ? d / 55.0 + r.fareAtPosition(i, hkTime: depTime, holidays: db.holidays) * 1.1
              : d;
          if (sc < bestScore) {
            bestScore = sc;
            bestPos = i;
            bestWalk = d;
          }
        }
        if (bestPos != -1) out.add((bestPos, bestWalk));
      }
      return out;
    }

    final destWalkMinMap = <int, int>{};
    for (final entry in destDistMap.entries) {
      final s = db.stops[entry.key];
      destWalkMinMap[entry.key] = MtrGuideData.estimateHkWalk(
        fromLat: s.lat,
        fromLng: s.lng,
        toLat: dest.lat,
        toLng: dest.lng,
        overrideStraightMeters: entry.value,
        unverifiedWalkFactor:
            (s.mask & 4) == 0 ? destUnverifiedWalkFactor : 1.0,
      ).minutes;
    }

    /// Returns valid alighting positions (NEVER index 0!).
    /// For circular routes (166 HK routes like 296A/98/98A where stop[0] == stop.last),
    /// returns best alighting stop in BOTH outbound half (1..mid) and return half (mid+1..n-1)
    /// so returning to the terminus is never discarded!
    List<(int pos, double walkM)> findAlightPositions(DbRoute r) {
      final n = r.stopIndices.length;
      if (n < 2) return const [];
      if (!isCircularRoute(r)) {
        int bestPos = -1;
        double bestScore = 1e12;
        double bestWalk = 1e9;
        for (int j = 1; j < n; j++) {
          final sIdx = r.stopIndices[j];
          final d = destDistMap[sIdx];
          if (d == null) continue;
          final sc = (destWalkMinMap[sIdx] ?? 999) * 10000.0 + d;
          if (sc < bestScore) {
            bestScore = sc;
            bestWalk = d;
            bestPos = j;
          }
        }
        return bestPos == -1 ? const [] : [(bestPos, bestWalk)];
      }

      final mid = n ~/ 2;
      final out = <(int, double)>[];
      for (final (start, end) in [(1, mid + 1), (mid + 1, n)]) {
        int bestPos = -1;
        double bestScore = 1e12;
        double bestWalk = 1e9;
        for (int j = start; j < end; j++) {
          final sIdx = r.stopIndices[j];
          final d = destDistMap[sIdx];
          if (d == null) continue;
          final sc = (destWalkMinMap[sIdx] ?? 999) * 10000.0 + d;
          if (sc < bestScore) {
            bestScore = sc;
            bestWalk = d;
            bestPos = j;
          }
        }
        if (bestPos != -1) out.add((bestPos, bestWalk));
      }
      return out;
    }

    bool isNearWalkableMtr(
      List<(int, double, MtrExitInfo?)> mtrs,
      double endpointLat,
      double endpointLng, {
      required bool fromEndpointToMtr,
    }) {
      if (mtrs.isEmpty || mtrs.first.$2 > 450) return false;
      final st = db.stops[mtrs.first.$1];
      final est = MtrGuideData.estimateHkWalk(
        fromLat: fromEndpointToMtr ? endpointLat : st.lat,
        fromLng: fromEndpointToMtr ? endpointLng : st.lng,
        toLat: fromEndpointToMtr ? st.lat : endpointLat,
        toLng: fromEndpointToMtr ? st.lng : endpointLng,
        overrideStraightMeters: mtrs.first.$2,
      );
      return est.walkMeters <= 450 && !est.hardSlope;
    }

    if (straightDist >= 650 &&
        destMtrs.isNotEmpty &&
        !isNearWalkableMtr(
          origMtrs,
          origin.lat,
          origin.lng,
          fromEndpointToMtr: true,
        )) {
      final mtrWaitMin = _estimateMtrWaitMinutes(depTime);
      for (final dm in destMtrs.take(2)) {
        final destMtrStop = db.stops[dm.$1];
        for (final rIdx in origRouteIndices) {
          final r = db.routes[rIdx];
          final modeKey = _busModeDedupKey(db, r);
          for (final (boardPos, boardWalk) in findBoardPositions(r, scoreWithFare: false)) {
            final sFrom = db.stops[r.stopIndices[boardPos]];
            final (fare1, fullFare1, lrtTuple1) = _resolveDbLegFare(
              db,
              r,
              boardPos,
              r.stopIndices.length - 1,
              boardTime: depTime,
            );
            if (fare1 <= 0 &&
                r.mode != TransportMode.ferry &&
                r.mode != TransportMode.starFerry) {
              continue;
            }

            // Track 4 candidate categories:
            // 1) quickest-boarding MTR station
            // 2) station closest to destination (cheapest MTR fare)
            // 3) station with direct single-line MTR ride to dm.$1 (no in-station transfer)
            // 4) station with official Bus<->MTR BBI discount
            int fastAlightPos = -1, fastMtrIdx = -1, fastScore = 1 << 30;
            double fastDist = 1e9;
            MtrExitInfo? fastExit;

            int cheapAlightPos = -1, cheapMtrIdx = -1;
            double cheapDistToDest = 1e9, cheapWalkDist = 1e9;
            MtrExitInfo? cheapExit;

            int directAlightPos = -1, directMtrIdx = -1, directScore = 1 << 30;
            double directDist = 1e9;
            MtrExitInfo? directExit;

            int bbiAlightPos = -1, bbiMtrIdx = -1, bbiScore = 1 << 30;
            double bbiDist = 1e9;
            MtrExitInfo? bbiExit;

            for (int k = boardPos + 1; k < r.stopIndices.length; k++) {
              final s = db.stops[r.stopIndices[k]];
              final busSegmentDist = TransitDatabase.distanceMeters(
                sFrom.lat,
                sFrom.lng,
                s.lat,
                s.lng,
              );
              if (busSegmentDist < 400) continue;
              final distToDest = TransitDatabase.distanceMeters(s.lat, s.lng, dest.lat, dest.lng);
              final viaDist =
                  TransitDatabase.distanceMeters(origin.lat, origin.lng, s.lat, s.lng) + distToDest;
              if (viaDist > maxDetourDist) continue;
              final nearMtr = _findNearbyMtrByExit(db, s.lat, s.lng, 300);
              if (nearMtr.isEmpty) continue;
              final ride1 = _segmentRideMinutes(db, r, boardPos, k);
              if (ride1 > 48) continue;

              for (final nearEntry in nearMtr.take(2)) {
                final mIdx = nearEntry.$1;
                if (mIdx == dm.$1) continue;
                final walkD = nearEntry.$2;
                final exitInfo = nearEntry.$3;
                final mtrStop = db.stops[mIdx];
                final origToMtrStation = TransitDatabase.distanceMeters(
                  origin.lat,
                  origin.lng,
                  mtrStop.lat,
                  mtrStop.lng,
                );
                final origToMtrExit = exitInfo != null
                    ? TransitDatabase.distanceMeters(
                        origin.lat,
                        origin.lng,
                        exitInfo.lat,
                        exitInfo.lng,
                      )
                    : origToMtrStation;
                final origToMtrDist = min(origToMtrStation, origToMtrExit);
                if (origToMtrDist <= 600 || origToMtrDist <= boardWalk + 200) {
                  continue;
                }
                final score = ride1 + _quickWalkMinutes(walkD) + mtrWaitMin;

                if (score < fastScore) {
                  fastScore = score;
                  fastAlightPos = k;
                  fastMtrIdx = mIdx;
                  fastDist = walkD;
                  fastExit = exitInfo;
                }
                if (distToDest < cheapDistToDest) {
                  cheapDistToDest = distToDest;
                  cheapAlightPos = k;
                  cheapMtrIdx = mIdx;
                  cheapWalkDist = walkD;
                  cheapExit = exitInfo;
                }
                if (score < directScore &&
                    _sharesDirectMtrLine(db, mIdx, dm.$1)) {
                  directScore = score;
                  directAlightPos = k;
                  directMtrIdx = mIdx;
                  directDist = walkD;
                  directExit = exitInfo;
                }
                if (score < bbiScore &&
                    (r.mode == TransportMode.gmb ||
                        BbiRuleEngine.instance.hasMtrBbiAtStation(
                          r.routeNo,
                          r.mode,
                          db.stops[mIdx].nameZh,
                        ))) {
                  bbiScore = score;
                  bbiAlightPos = k;
                  bbiMtrIdx = mIdx;
                  bbiDist = walkD;
                  bbiExit = exitInfo;
                }
              }
            }

            final picks = <(int alightPos, int mtrIdx, double walkM, MtrExitInfo? exit)>[];
            final seenMtrPicks = <int>{};
            void addPick(int pos, int mIdx, double wM, MtrExitInfo? ex) {
              if (pos != -1 && mIdx != -1 && seenMtrPicks.add(mIdx)) {
                picks.add((pos, mIdx, wM, ex));
              }
            }

            addPick(fastAlightPos, fastMtrIdx, fastDist, fastExit);
            addPick(cheapAlightPos, cheapMtrIdx, cheapWalkDist, cheapExit);
            addPick(directAlightPos, directMtrIdx, directDist, directExit);
            addPick(bbiAlightPos, bbiMtrIdx, bbiDist, bbiExit);

            for (final pick in picks) {
              final bestAlightPos = pick.$1;
              final bestMtrIdx = pick.$2;
              final bestBusToMtrDist = pick.$3;
              final bestTransferExit = pick.$4;
              final mtrPath = _findMtrPath(db, bestMtrIdx, dm.$1, depTime: depTime);
              if (mtrPath == null) continue;

              final sAlight = db.stops[r.stopIndices[bestAlightPos]];
              final mtrBoardStop = db.stops[bestMtrIdx];
              final ride1 = _segmentRideMinutes(db, r, boardPos, bestAlightPos);

              final isJoint1 = _isJointKmbCtbRoute(db, r);
              final mode1 = isJoint1 ? TransportMode.kmbCtb : r.mode;
              final label1 = isJoint1 ? '九巴/城巴' : r.mode.label;

              final legs = <RouteLeg>[];
              int walk1Min = 0;
              if (boardWalk > 45) {
                final walk1Leg = _makeRealisticWalkLeg(
                  fromName: origin.nameZh,
                  toName: sFrom.nameZh,
                  fromLat: origin.lat,
                  fromLng: origin.lng,
                  toLat: sFrom.lat,
                  toLng: sFrom.lng,
                  overrideStraightMeters: boardWalk,
                  prefix: '往車站',
                );
                walk1Min = walk1Leg.durationMin;
                legs.add(walk1Leg);
              }
              final board1Time = depTime.add(Duration(minutes: walk1Min));
              final wait1Min = _boardingWaitMinutes(r, board1Time, db.holidays);
              if (wait1Min == null) continue;
              legs.add(RouteLeg(
                mode: mode1,
                routeIdx: r.idx,
                stopIdx: sFrom.idx,
                routeNo: r.routeNo,
                routeDisplay: '$label1 ${r.routeNo}',
                fromName: sFrom.nameZh,
                toName: sAlight.nameZh,
                stopsCount: bestAlightPos - boardPos,
                durationMin: ride1,
                adultFare: fare1,
                fullAdultFare: fullFare1,
                stopId: sFrom.stopId,
                bound: r.bound,
                serviceType: r.serviceType,
                gtfsId: r.gtfsId,
                note: '往 ${r.destZh}，於 ${sAlight.nameZh} 落車轉港鐵',
                estimatedWaitMin: wait1Min,
                headwayHint: _legHeadwayHint(r, board1Time, db.holidays),
                usesHolidayFare: r.usesHolidayFareAt(depTime, db.holidays),
                boardStopSeq: boardPos + 1,
              ));
              final exitSuffix =
                  bestTransferExit != null ? '（${bestTransferExit.code} 出口）' : '';
              final xferWalkLeg = _makeRealisticWalkLeg(
                fromName: sAlight.nameZh,
                toName: '${mtrBoardStop.nameZh}站$exitSuffix',
                fromLat: sAlight.lat,
                fromLng: sAlight.lng,
                toLat: bestTransferExit?.lat ?? mtrBoardStop.lat,
                toLng: bestTransferExit?.lng ?? mtrBoardStop.lng,
                overrideStraightMeters: bestBusToMtrDist,
                mtrStationCode: mtrBoardStop.stopId,
                prefix: '巴士站往港鐵入閘',
              );
              final xferWalkMin = xferWalkLeg.walkMin ?? xferWalkLeg.durationMin;
              legs.add(RouteLeg(
                mode: TransportMode.walk,
                routeNo: '步行',
                routeDisplay: '步行',
                fromName: xferWalkLeg.fromName,
                toName: xferWalkLeg.toName,
                stopsCount: 0,
                durationMin: xferWalkMin + mtrWaitMin,
                adultFare: 0.0,
                note: formatTransferNote(
                  walkMin: xferWalkMin,
                  walkMeters: xferWalkLeg.walkMeters,
                  walkDetailExtra: xferWalkLeg.walkDetailExtra,
                  estimatedWaitMin: mtrWaitMin,
                  headwayHint: '港鐵班次',
                ),
                isTransferLeg: true,
                walkMin: xferWalkMin,
                walkMeters: xferWalkLeg.walkMeters,
                walkDetailExtra: xferWalkLeg.walkDetailExtra,
                estimatedWaitMin: mtrWaitMin,
                headwayHint: '港鐵班次',
                climbPenaltyMin: xferWalkLeg.climbPenaltyMin,
                walkGradient: xferWalkLeg.walkGradient,
                hardSlope: xferWalkLeg.hardSlope,
                fromLat: xferWalkLeg.fromLat,
                fromLng: xferWalkLeg.fromLng,
                toLat: xferWalkLeg.toLat,
                toLng: xferWalkLeg.toLng,
                fromStopId: sAlight.stopId,
                toStopId: mtrBoardStop.stopId,
              ));
              int mtrSegElapsed =
                  legs.fold<int>(0, (s, l) => s + l.durationMin) + wait1Min;
              bool mtrStillOperating = true;
              for (final ml in mtrPath.legs) {
                if (ml.mode == TransportMode.mtr) {
                  final segBoardTime =
                      depTime.add(Duration(minutes: mtrSegElapsed));
                  final segBoardMin =
                      segBoardTime.hour * 60 + segBoardTime.minute;
                  if (!(segBoardMin >= 345 || segBoardMin <= 65)) {
                    mtrStillOperating = false;
                    break;
                  }
                  if (ml.routeIdx != null) {
                    if (!_isRouteInServiceForBoard(
                        db.routes[ml.routeIdx!], segBoardTime, db.holidays)) {
                      mtrStillOperating = false;
                      break;
                    }
                  } else {
                    final lineCode = ml.mtrLine ?? ml.routeNo;
                    final lineRoutes = db.routes.where(
                      (rt) =>
                          rt.mode == TransportMode.mtr &&
                          rt.routeNo == lineCode,
                    );
                    if (lineRoutes.isNotEmpty &&
                        !lineRoutes.any((rt) => _isRouteInServiceForBoard(
                            rt, segBoardTime, db.holidays))) {
                      mtrStillOperating = false;
                      break;
                    }
                  }
                }
                mtrSegElapsed += ml.durationMin;
              }
              if (!mtrStillOperating) continue;

              legs.addAll(mtrPath.legs);
              if (_needsMtrAccessWalk(dm.$2, destMtrStop.stopId)) {
                final exitLabel = '';
                legs.add(_makeRealisticWalkLeg(
                  fromName: '${destMtrStop.nameZh}站$exitLabel',
                  toName: dest.nameZh,
                  fromLat: dm.$3?.lat ?? destMtrStop.lat,
                  fromLng: dm.$3?.lng ?? destMtrStop.lng,
                  toLat: dest.lat,
                  toLng: dest.lng,
                  overrideStraightMeters: dm.$2,
                  mtrStationCode: destMtrStop.stopId,
                  prefix: '出站往目的地',
                ));
              }

              final bbi = FareCalculator.calculateAdultWithBbi(
                legs,
                paymentMethod: paymentMethod,
                travelDate: depTime,
              );
              final totalMin = legs.fold<int>(0, (s, l) => s + l.durationMin);
              addCandidate(
                'FEEDER_MTR|$modeKey|${r.routeNo}|${r.destZh}|$bestMtrIdx',
                RouteOption(
                  id: 'fm-$rIdx-$bestMtrIdx-${dm.$1}',
                  title: '$label1 ${r.routeNo} → 港鐵（${mtrBoardStop.nameZh}站）',
                  legs: legs,
                  totalTimeMin: totalMin,
                  originalAdultFare: bbi.originalFare,
                  discountedAdultFare: bbi.discountedFare,
                  discountDescription: bbi.description,
                ),
              );
            }
          }
        }
      }
    }

    if (straightDist >= 650 &&
        origMtrs.isNotEmpty &&
        !isNearWalkableMtr(
          destMtrs,
          dest.lat,
          dest.lng,
          fromEndpointToMtr: false,
        )) {
      for (final om in origMtrs.take(2)) {
        final origMtrStop = db.stops[om.$1];
        for (final rIdx in destRouteIndices) {
          final r = db.routes[rIdx];
          final modeKey = _busModeDedupKey(db, r);
          for (final (alightPos, alightWalk) in findAlightPositions(r)) {
            // Track 4 candidate categories:
            // 1) shortest bus leg + walk
            // 2) closest-to-origin MTR alight (cheapest MTR fare)
            // 3) station with direct single-line MTR ride from om.$1 (no in-station transfer)
            // 4) station with official MTR<->Bus/GMB BBI discount
            int fastBoardPos = -1, fastMtrIdx = -1, fastRide2 = 1 << 30, fastScore = 1 << 30;
            double fastDist = 1e9;
            MtrExitInfo? fastExit;

            int cheapBoardPos = -1, cheapMtrIdx = -1, cheapRide2 = 1 << 30;
            double cheapDistFromOrig = 1e9, cheapWalkDist = 1e9;
            MtrExitInfo? cheapExit;

            int directBoardPos = -1, directMtrIdx = -1, directRide2 = 1 << 30, directScore = 1 << 30;
            double directDist = 1e9;
            MtrExitInfo? directExit;

            int bbiBoardPos = -1, bbiMtrIdx = -1, bbiRide2 = 1 << 30, bbiScore = 1 << 30;
            double bbiDist = 1e9;
            MtrExitInfo? bbiExit;

            final sAlightStop = db.stops[r.stopIndices[alightPos]];
            for (int k = 0; k < alightPos; k++) {
              final s = db.stops[r.stopIndices[k]];
              if (s.nameZh.contains('落客站')) continue;
              final busSegmentDist = TransitDatabase.distanceMeters(
                s.lat,
                s.lng,
                sAlightStop.lat,
                sAlightStop.lng,
              );
              if (busSegmentDist < 400) continue;
              final isFerryLeg2 = r.mode == TransportMode.ferry ||
                  r.mode == TransportMode.starFerry;
              final distFromOrig = TransitDatabase.distanceMeters(origin.lat, origin.lng, s.lat, s.lng);
              final viaDist =
                  distFromOrig + TransitDatabase.distanceMeters(s.lat, s.lng, dest.lat, dest.lng);
              if (viaDist > (isFerryLeg2 ? ferryMaxDetourDist : maxDetourDist)) continue;
              final nearMtr = _findNearbyMtrByExit(db, s.lat, s.lng, isFerryLeg2 ? 700 : 300);
              if (nearMtr.isEmpty) continue;
              final ride2 = _segmentRideMinutes(db, r, k, alightPos);
              if (!isFerryLeg2 && ride2 > 48) continue;

              for (final nearEntry in nearMtr.take(2)) {
                final mIdx = nearEntry.$1;
                if (mIdx == om.$1) continue;
                final walkD = nearEntry.$2;
                final exitInfo = nearEntry.$3;
                final mtrStop = db.stops[mIdx];
                final mtrToDestStation = TransitDatabase.distanceMeters(
                  mtrStop.lat,
                  mtrStop.lng,
                  dest.lat,
                  dest.lng,
                );
                final mtrToDestExit = exitInfo != null
                    ? TransitDatabase.distanceMeters(
                        exitInfo.lat,
                        exitInfo.lng,
                        dest.lat,
                        dest.lng,
                      )
                    : mtrToDestStation;
                final mtrToDestDist = min(mtrToDestStation, mtrToDestExit);
                if (mtrToDestDist <= 600 || mtrToDestDist <= alightWalk + 200) {
                  continue;
                }
                final score = ride2 + _quickWalkMinutes(walkD);

                if (score < fastScore) {
                  fastScore = score;
                  fastRide2 = ride2;
                  fastBoardPos = k;
                  fastMtrIdx = mIdx;
                  fastDist = walkD;
                  fastExit = exitInfo;
                }
                if (distFromOrig < cheapDistFromOrig) {
                  cheapDistFromOrig = distFromOrig;
                  cheapRide2 = ride2;
                  cheapBoardPos = k;
                  cheapMtrIdx = mIdx;
                  cheapWalkDist = walkD;
                  cheapExit = exitInfo;
                }
                if (score < directScore &&
                    _sharesDirectMtrLine(db, om.$1, mIdx)) {
                  directScore = score;
                  directRide2 = ride2;
                  directBoardPos = k;
                  directMtrIdx = mIdx;
                  directDist = walkD;
                  directExit = exitInfo;
                }
                if (score < bbiScore &&
                    (r.mode == TransportMode.gmb ||
                        BbiRuleEngine.instance.hasMtrBbiAtStation(
                          r.routeNo,
                          r.mode,
                          db.stops[mIdx].nameZh,
                        ))) {
                  bbiScore = score;
                  bbiRide2 = ride2;
                  bbiBoardPos = k;
                  bbiMtrIdx = mIdx;
                  bbiDist = walkD;
                  bbiExit = exitInfo;
                }
              }
            }

            final picks = <(int boardPos, int mtrIdx, int ride2, double walkM, MtrExitInfo? exit)>[];
            final seenMtrPicks = <int>{};
            void addPick(int pos, int mIdx, int r2Min, double wM, MtrExitInfo? ex) {
              if (pos != -1 && mIdx != -1 && seenMtrPicks.add(mIdx)) {
                picks.add((pos, mIdx, r2Min, wM, ex));
              }
            }

            addPick(fastBoardPos, fastMtrIdx, fastRide2, fastDist, fastExit);
            addPick(cheapBoardPos, cheapMtrIdx, cheapRide2, cheapWalkDist, cheapExit);
            addPick(directBoardPos, directMtrIdx, directRide2, directDist, directExit);
            addPick(bbiBoardPos, bbiMtrIdx, bbiRide2, bbiDist, bbiExit);

            final sAlight = db.stops[r.stopIndices[alightPos]];
            for (final pick in picks) {
              final bestBoardPos = pick.$1;
              final bestMtrIdx = pick.$2;
              final bestRide2 = pick.$3;
              final bestMtrToBusDist = pick.$4;
              final bestTransferExit = pick.$5;

              final mtrPath = _findMtrPath(db, om.$1, bestMtrIdx, depTime: depTime);
              if (mtrPath == null) continue;

              final sBoard = db.stops[r.stopIndices[bestBoardPos]];
              final mtrAlightStop = db.stops[bestMtrIdx];
              final (fare2, fullFare2, lrtTuple2) = _resolveDbLegFare(
                db,
                r,
                bestBoardPos,
                alightPos,
                boardTime: depTime,
              );
              if (fare2 <= 0 &&
                  r.mode != TransportMode.ferry &&
                  r.mode != TransportMode.starFerry) {
                continue;
              }

              final isJoint2 = _isJointKmbCtbRoute(db, r);
              final mode2 = isJoint2 ? TransportMode.kmbCtb : r.mode;
              final label2 = isJoint2 ? '九巴/城巴' : r.mode.label;

              final legs = <RouteLeg>[];
              if (_needsMtrAccessWalk(om.$2, origMtrStop.stopId)) {
                final exitLabel = '';
                legs.add(_makeRealisticWalkLeg(
                  fromName: origin.nameZh,
                  toName: '${origMtrStop.nameZh}站$exitLabel',
                  fromLat: origin.lat,
                  fromLng: origin.lng,
                  toLat: om.$3?.lat ?? origMtrStop.lat,
                  toLng: om.$3?.lng ?? origMtrStop.lng,
                  overrideStraightMeters: om.$2,
                  mtrStationCode: origMtrStop.stopId,
                  prefix: '往港鐵入閘',
                ));
              }
              legs.addAll(mtrPath.legs);
              final exitSuffix =
                  bestTransferExit != null ? '（${bestTransferExit.code} 出口）' : '';
              final xferWalkLeg = _makeRealisticWalkLeg(
                fromName: '${mtrAlightStop.nameZh}站$exitSuffix',
                toName: sBoard.nameZh,
                fromLat: bestTransferExit?.lat ?? mtrAlightStop.lat,
                fromLng: bestTransferExit?.lng ?? mtrAlightStop.lng,
                toLat: sBoard.lat,
                toLng: sBoard.lng,
                overrideStraightMeters: bestMtrToBusDist,
                mtrStationCode: mtrAlightStop.stopId,
                prefix: '出閘往巴士／小巴站',
              );
              final xferWalkMin = xferWalkLeg.walkMin ?? xferWalkLeg.durationMin;
              final firstMtrWait = mtrPath.legs
                      .firstWhere(
                        (l) => l.mode == TransportMode.mtr,
                        orElse: () => mtrPath.legs.first,
                      )
                      .estimatedWaitMin ??
                  _estimateMtrWaitMinutes(depTime);
              final arriveBus2Elapsed =
                  legs.fold<int>(0, (s, l) => s + l.durationMin) +
                      firstMtrWait +
                      xferWalkMin;
              final arriveBus2Time =
                  depTime.add(Duration(minutes: arriveBus2Elapsed));
              final explicitSecond =
                  r.hasExplicitDeparturesAt(arriveBus2Time, db.holidays);
              int? wait2Min;
              if (explicitSecond) {
                final buf = minTransferBufferMin(
                  _nextHeadwayMinutes(r, arriveBus2Time, db.holidays),
                );
                final minCatchTime =
                    arriveBus2Time.add(Duration(minutes: buf));
                final w = _explicitDepartureWaitMinutes(
                    r, minCatchTime, db.holidays);
                if (w != null) wait2Min = w + buf;
              } else {
                wait2Min = _estimateTransferWaitMinutes(
                  r,
                  arriveBus2Time,
                  holidays: db.holidays,
                );
              }
              if (wait2Min == null) continue;
              final headwayHint = _legHeadwayHint(r, arriveBus2Time, db.holidays);
              final bus2BoardTime =
                  arriveBus2Time.add(Duration(minutes: wait2Min));
              if (!_isRouteInServiceForBoard(r, bus2BoardTime, db.holidays)) {
                continue;
              }

              legs.add(RouteLeg(
                mode: TransportMode.walk,
                routeNo: '步行',
                routeDisplay: '步行',
                fromName: xferWalkLeg.fromName,
                toName: xferWalkLeg.toName,
                stopsCount: 0,
                durationMin: xferWalkMin + wait2Min,
                adultFare: 0.0,
                note: formatTransferNote(
                  walkMin: xferWalkMin,
                  walkMeters: xferWalkLeg.walkMeters,
                  walkDetailExtra: xferWalkLeg.walkDetailExtra,
                  estimatedWaitMin: wait2Min,
                  headwayHint: headwayHint,
                ),
                isTransferLeg: true,
                walkMin: xferWalkMin,
                walkMeters: xferWalkLeg.walkMeters,
                walkDetailExtra: xferWalkLeg.walkDetailExtra,
                estimatedWaitMin: wait2Min,
                headwayHint: headwayHint,
                climbPenaltyMin: xferWalkLeg.climbPenaltyMin,
                walkGradient: xferWalkLeg.walkGradient,
                hardSlope: xferWalkLeg.hardSlope,
                fromLat: xferWalkLeg.fromLat,
                fromLng: xferWalkLeg.fromLng,
                toLat: xferWalkLeg.toLat,
                toLng: xferWalkLeg.toLng,
                fromStopId: mtrAlightStop.stopId,
                toStopId: sBoard.stopId,
              ));

              legs.add(RouteLeg(
                mode: mode2,
                routeIdx: r.idx,
                stopIdx: sBoard.idx,
                routeNo: r.routeNo,
                routeDisplay: '$label2 ${r.routeNo}',
                fromName: sBoard.nameZh,
                toName: sAlight.nameZh,
                stopsCount: alightPos - bestBoardPos,
                durationMin: bestRide2,
                adultFare: fare2,
                fullAdultFare: fullFare2,
                stopId: sBoard.stopId,
                bound: r.bound,
                serviceType: r.serviceType,
                gtfsId: r.gtfsId,
                note: '於 ${sBoard.nameZh} 轉乘往 ${r.destZh}',
                usesHolidayFare: r.usesHolidayFareAt(depTime, db.holidays),
                boardStopSeq: bestBoardPos + 1,
              ));
              if (_shouldAddEgressWalkLeg(sAlight, dest)) {
                legs.add(_makeRealisticWalkLeg(
                  fromName: sAlight.nameZh,
                  toName: dest.nameZh,
                  fromLat: sAlight.lat,
                  fromLng: sAlight.lng,
                  toLat: dest.lat,
                  toLng: dest.lng,
                  overrideStraightMeters: alightWalk,
                  prefix: '落車往目的地',
                  unverifiedWalkFactor:
                      _isBusOrGmbMode(mode2) ? destUnverifiedWalkFactor : 1.0,
                ));
              }

              final bbi = FareCalculator.calculateAdultWithBbi(
                legs,
                paymentMethod: paymentMethod,
                travelDate: depTime,
              );
              final totalMin = legs.fold<int>(0, (s, l) => s + l.durationMin);
              addCandidate(
                'MTR_FEEDER|$bestMtrIdx|$modeKey|${r.routeNo}|${r.destZh}',
                RouteOption(
                  id: 'mf-${om.$1}-$bestMtrIdx-$rIdx',
                  title: '港鐵 → $label2 ${r.routeNo}（${mtrAlightStop.nameZh}站）',
                  legs: legs,
                  totalTimeMin: totalMin,
                  originalAdultFare: bbi.originalFare,
                  discountedAdultFare: bbi.discountedFare,
                  discountDescription: bbi.description,
                ),
              );
            }
          }
        }
      }
    }

    // D. 1-TRANSFER OPERATING BUS / GMB -> BUS / GMB (complete cross-bay interchange & BBI-aware)
    if (straightDist >= 650) {
      final destReachableStops = <int, List<(int rIdx, int boardPos, int alightPos)>>{};
      for (final rIdx in destRouteIndices) {
        final r = db.routes[rIdx];
        final alightList = findAlightPositions(r);
        if (alightList.isEmpty) continue;
        // Register each boarding stop k against the earliest valid alightPos > k
        // (crucial for circular routes like 296A where stop[0] == stop[10]!).
        final maxAlight = alightList.last.$1;
        for (int k = 0; k < maxAlight; k++) {
          final sIdx = r.stopIndices[k];
          if (db.stops[sIdx].nameZh.contains('落客站')) continue;
          int chosenAlight = -1;
          for (final a in alightList) {
            if (a.$1 > k) {
              chosenAlight = a.$1;
              break;
            }
          }
          if (chosenAlight == -1) continue;
          (destReachableStops[sIdx] ??= []).add((rIdx, k, chosenAlight));
        }
      }

      // Cache nearby stops (320m for bus-to-bus interchanges; up to 500m when
      // transferring to/from a ferry pier such as Stanley Plaza/Police Station -> Blake Pier)
      final nearbyHubCache = <int, List<(int stopIdx, double distM)>>{};
      List<(int stopIdx, double distM)> getNearbyForTransfer(int stopIdx) {
        return nearbyHubCache.putIfAbsent(stopIdx, () {
          final st = db.stops[stopIdx];
          return db.findNearbyStops(st.lat, st.lng, 500);
        });
      }

      for (final r1Idx in origRouteIndices) {
        final r1 = db.routes[r1Idx];

        for (final (board1, walk1) in findBoardPositions(r1, scoreWithFare: true)) {
          final (fare1, fullFare1, lrtTuple1) = _resolveDbLegFare(
            db,
            r1,
            board1,
            r1.stopIndices.length - 1,
            boardTime: depTime,
          );
          if (fare1 <= 0 &&
              r1.mode != TransportMode.ferry &&
              r1.mode != TransportMode.starFerry) {
            continue;
          }

          for (int k = board1 + 1; k < r1.stopIndices.length; k++) {
          final midIdx = r1.stopIndices[k];
          final midStop = db.stops[midIdx];
          final viaDist =
              TransitDatabase.distanceMeters(origin.lat, origin.lng, midStop.lat, midStop.lng) +
                  TransitDatabase.distanceMeters(midStop.lat, midStop.lng, dest.lat, dest.lng);
          if (viaDist > ferryMaxDetourDist) continue;

          // Collect ALL reachable r2 routes across the exact stop AND adjacent interchange hubs
          final bestPerR2 = <int, (int rIdx, int boardPos, int alightPos, double xferWalkM)>{};

          void registerBay(List<(int rIdx, int boardPos, int alightPos)>? list, double bayDistM) {
            if (list == null) return;
            for (final item in list) {
              final r2Idx = item.$1;
              final existing = bestPerR2[r2Idx];
              if (existing == null || bayDistM < existing.$4) {
                bestPerR2[r2Idx] = (r2Idx, item.$2, item.$3, bayDistM);
              }
            }
          }

          registerBay(destReachableStops[midIdx], 0.0);
          final isMidFerry = (midStop.mask & ferryStopMask) != 0;
          for (final nb in getNearbyForTransfer(midIdx)) {
            if (nb.$1 == midIdx) continue;
            final isNbFerry = (db.stops[nb.$1].mask & ferryStopMask) != 0;
            if (nb.$2 > 320 && !isMidFerry && !isNbFerry) continue;
            registerBay(destReachableStops[nb.$1], nb.$2);
          }

          if (bestPerR2.isEmpty) continue;

          final isShingMunStop = midStop.nameZh.contains('城門隧道');
          final ride1 = _segmentRideMinutes(db, r1, board1, k);

          // Evaluate ALL BBI-eligible connections PLUS top cheapest & fewest-stops non-BBI connections
          // so cheap cross-operator transfers (e.g. KMB 263 -> CTB 580) are never truncated!
          final bbiMatches = <(int rIdx, int boardPos, int alightPos, double xferWalkM)>[];
          final nonBbiMatches = <(int rIdx, int boardPos, int alightPos, double xferWalkM)>[];
          for (final m in bestPerR2.values) {
            final r2 = db.routes[m.$1];
            final isFerry2 = r2.mode == TransportMode.ferry ||
                r2.mode == TransportMode.starFerry;
            if (viaDist > maxDetourDist && !isFerry2) continue;
            if (r2.routeNo == r1.routeNo) continue;

            // Skip redundant Bus->Bus when r2 already passes near origin (before the transfer stop)
            // or r1 already passes near destination (after board1), e.g. 37/30 -> 40 when 40 already
            // stops at Kwai Fong Estate near Metroplaza.
            bool r2AlreadyNearOrigin = false;
            for (int j = 0; j < m.$2; j++) {
              final sIdx = r2.stopIndices[j];
              final d = origDistMap[sIdx];
              if (d != null) {
                final st = db.stops[sIdx];
                final realM = MtrGuideData.estimateHkWalk(
                  fromLat: origin.lat,
                  fromLng: origin.lng,
                  toLat: st.lat,
                  toLng: st.lng,
                  overrideStraightMeters: d,
                ).walkMeters;
                if (realM <= radius * 1.3) {
                  r2AlreadyNearOrigin = true;
                  break;
                }
              }
            }
            if (r2AlreadyNearOrigin) continue;

            bool r1AlreadyNearDest = false;
            for (int j = board1 + 1; j < r1.stopIndices.length; j++) {
              final sIdx = r1.stopIndices[j];
              final d = destDistMap[sIdx];
              if (d != null) {
                final st = db.stops[sIdx];
                final est = MtrGuideData.estimateHkWalk(
                  fromLat: st.lat,
                  fromLng: st.lng,
                  toLat: dest.lat,
                  toLng: dest.lng,
                  overrideStraightMeters: d,
                  unverifiedWalkFactor:
                      (st.mask & 4) == 0 ? destUnverifiedWalkFactor : 1.0,
                );
                if (est.walkMeters <= radius * 1.3 &&
                    !est.hardSlope &&
                    est.climbPenaltyMin < kSteepEndClimbPenaltyMin) {
                  r1AlreadyNearDest = true;
                  break;
                }
              }
            }
            if (r1AlreadyNearDest) continue;

            final isBbi = (isShingMunStop &&
                    r1.mode == TransportMode.kmb &&
                    r2.mode == TransportMode.kmb) ||
                BbiRuleEngine.instance.hasKmbRuleForPair(r1.routeNo, r2.routeNo);
            if (isBbi) {
              bbiMatches.add(m);
            } else {
              nonBbiMatches.add(m);
            }
          }

          final selectedNonBbi = <(int rIdx, int boardPos, int alightPos, double xferWalkM)>[];
          if (nonBbiMatches.length <= 24) {
            selectedNonBbi.addAll(nonBbiMatches);
          } else {
            final pickedR2 = <int>{};
            final byCheapestR2 = [...nonBbiMatches]
              ..sort((a, b) {
                final fa = db.routes[a.$1].fareAtPosition(
                  a.$2,
                  hkTime: depTime,
                  holidays: db.holidays,
                );
                final fb = db.routes[b.$1].fareAtPosition(
                  b.$2,
                  hkTime: depTime,
                  holidays: db.holidays,
                );
                final cmp = fa.compareTo(fb);
                return cmp != 0 ? cmp : (a.$3 - a.$2).compareTo(b.$3 - b.$2);
              });
            for (final m in byCheapestR2.take(14)) {
              if (pickedR2.add(m.$1)) selectedNonBbi.add(m);
            }
            final byFastestR2 = [...nonBbiMatches]
              ..sort((a, b) => (a.$3 - a.$2).compareTo(b.$3 - b.$2));
            for (final m in byFastestR2.take(14)) {
              if (pickedR2.add(m.$1)) selectedNonBbi.add(m);
            }
          }

          final matchesToEval = [...bbiMatches, ...selectedNonBbi];
          for (final m in matchesToEval) {
            final r2 = db.routes[m.$1];

            final ride2 = _segmentRideMinutes(db, r2, m.$2, m.$3);
            final (fare2, fullFare2, lrtTuple2) = _resolveDbLegFare(
              db,
              r2,
              m.$2,
              m.$3,
              boardTime: depTime,
            );
            if (fare2 <= 0 &&
                r2.mode != TransportMode.ferry &&
                r2.mode != TransportMode.starFerry) {
              continue;
            }
            final sFrom1 = db.stops[r1.stopIndices[board1]];
            final sBoard2 = db.stops[r2.stopIndices[m.$2]];
            final sTo2 = db.stops[r2.stopIndices[m.$3]];
            final walk2 = destDistMap[sTo2.idx] ?? 180.0;
            final xferWalkM = m.$4;

            final bus1Dist = TransitDatabase.distanceMeters(
              sFrom1.lat, sFrom1.lng, midStop.lat, midStop.lng,
            );
            final bus2Dist = TransitDatabase.distanceMeters(
              sBoard2.lat, sBoard2.lng, sTo2.lat, sTo2.lng,
            );
            if (bus1Dist < 400 || bus2Dist < 400) continue;

            final origToBoard2 = TransitDatabase.distanceMeters(
              origin.lat, origin.lng, sBoard2.lat, sBoard2.lng,
            );
            if (origToBoard2 <= 500 || origToBoard2 <= walk1 + 150) continue;

            final midToDest = TransitDatabase.distanceMeters(
              midStop.lat, midStop.lng, dest.lat, dest.lng,
            );
            if (midToDest <= 500 || midToDest <= walk2 + 150) continue;

            final isJoint1 = _isJointKmbCtbRoute(db, r1);
            final mode1 = isJoint1 ? TransportMode.kmbCtb : r1.mode;
            final label1 = isJoint1 ? '九巴/城巴' : r1.mode.label;
            final isJoint2 = _isJointKmbCtbRoute(db, r2);
            final mode2 = isJoint2 ? TransportMode.kmbCtb : r2.mode;
            final label2 = isJoint2 ? '九巴/城巴' : r2.mode.label;

            final legs = <RouteLeg>[];
            int walk1Min = 0;
            if (walk1 > 45) {
              final walk1Leg = _makeRealisticWalkLeg(
                fromName: origin.nameZh,
                toName: sFrom1.nameZh,
                fromLat: origin.lat,
                fromLng: origin.lng,
                toLat: sFrom1.lat,
                toLng: sFrom1.lng,
                overrideStraightMeters: walk1,
                prefix: '往車站',
              );
              walk1Min = walk1Leg.durationMin;
              legs.add(walk1Leg);
            }
            final board1Time = depTime.add(Duration(minutes: walk1Min));
            final wait1Min = _boardingWaitMinutes(r1, board1Time, db.holidays);
            if (wait1Min == null) continue;
            legs.add(RouteLeg(
              mode: mode1,
              routeIdx: r1.idx,
              stopIdx: sFrom1.idx,
              routeNo: r1.routeNo,
              routeDisplay: '$label1 ${r1.routeNo}',
              fromName: sFrom1.nameZh,
              toName: midStop.nameZh,
              stopsCount: k - board1,
              durationMin: ride1,
              adultFare: fare1,
              fullAdultFare: fullFare1,
              stopId: sFrom1.stopId,
              bound: r1.bound,
              serviceType: r1.serviceType,
              gtfsId: r1.gtfsId,
              note: '往 ${r1.destZh}（${k - board1} 站）',
              estimatedWaitMin: wait1Min,
              headwayHint: _legHeadwayHint(r1, board1Time, db.holidays),
              usesHolidayFare: r1.usesHolidayFareAt(depTime, db.holidays),
              boardStopSeq: board1 + 1,
            ));
            // Explicit transparent transfer / waiting leg so sum(legs) == totalTimeMin!
            final xferEst = xferWalkM > 35
                ? MtrGuideData.estimateHkWalk(
                    fromLat: midStop.lat,
                    fromLng: midStop.lng,
                    toLat: sBoard2.lat,
                    toLng: sBoard2.lng,
                    overrideStraightMeters: xferWalkM,
                    badWeatherMode: AppPrefs.instance.badWeatherMode,
                  )
                : null;
            final xferWalkMin = xferEst?.minutes ?? 0;
            final arriveBus2Elapsed =
                legs.fold<int>(0, (s, l) => s + l.durationMin) +
                    wait1Min +
                    xferWalkMin;
            final arriveBus2Time =
                depTime.add(Duration(minutes: arriveBus2Elapsed));
            final explicitSecond =
                r2.hasExplicitDeparturesAt(arriveBus2Time, db.holidays);
            int? wait2Min;
            if (explicitSecond) {
              final buf = minTransferBufferMin(
                _nextHeadwayMinutes(r2, arriveBus2Time, db.holidays),
              );
              final minCatchTime =
                  arriveBus2Time.add(Duration(minutes: buf));
              final w = _explicitDepartureWaitMinutes(
                  r2, minCatchTime, db.holidays);
              if (w != null) wait2Min = w + buf;
            } else {
              wait2Min = _estimateTransferWaitMinutes(
                r2,
                arriveBus2Time,
                holidays: db.holidays,
              );
            }
            if (wait2Min == null) continue;
            final headwayHint2 = _legHeadwayHint(r2, arriveBus2Time, db.holidays);
            final bus2BoardTime =
                arriveBus2Time.add(Duration(minutes: wait2Min));
            if (!_isRouteInServiceForBoard(r2, bus2BoardTime, db.holidays)) {
              continue;
            }

            if (xferEst != null) {
              legs.add(RouteLeg(
                mode: TransportMode.walk,
                routeNo: '轉車',
                routeDisplay: '轉車候車',
                fromName: midStop.nameZh,
                toName: sBoard2.nameZh,
                stopsCount: 0,
                durationMin: xferEst.minutes + wait2Min,
                adultFare: 0.0,
                note: formatTransferNote(
                  walkMin: xferEst.minutes,
                  walkMeters: xferEst.walkMeters,
                  walkDetailExtra: xferEst.tagSummary,
                  estimatedWaitMin: wait2Min,
                  headwayHint: headwayHint2,
                ),
                isTransferLeg: true,
                walkMin: xferEst.minutes,
                walkMeters: xferEst.walkMeters,
                walkDetailExtra: xferEst.tagSummary,
                estimatedWaitMin: wait2Min,
                headwayHint: headwayHint2,
                climbPenaltyMin: xferEst.climbPenaltyMin,
                walkGradient: xferEst.gradient,
                hardSlope: xferEst.hardSlope,
                fromLat: midStop.lat,
                fromLng: midStop.lng,
                toLat: sBoard2.lat,
                toLng: sBoard2.lng,
                fromStopId: midStop.stopId,
                toStopId: sBoard2.stopId,
              ));
            } else {
              legs.add(RouteLeg(
                mode: TransportMode.walk,
                routeNo: '轉車',
                routeDisplay: '同站候車',
                fromName: midStop.nameZh,
                toName: sBoard2.nameZh,
                stopsCount: 0,
                durationMin: wait2Min,
                adultFare: 0.0,
                note: formatTransferNote(
                  walkMin: 0,
                  walkMeters: 0,
                  estimatedWaitMin: wait2Min,
                  headwayHint: headwayHint2,
                ),
                isTransferLeg: true,
                walkMin: 0,
                walkMeters: 0,
                estimatedWaitMin: wait2Min,
                headwayHint: headwayHint2,
                fromStopId: midStop.stopId,
                toStopId: sBoard2.stopId,
              ));
            }

            legs.add(RouteLeg(
              mode: mode2,
              routeIdx: r2.idx,
              stopIdx: sBoard2.idx,
              routeNo: r2.routeNo,
              routeDisplay: '$label2 ${r2.routeNo}',
              fromName: sBoard2.nameZh,
              toName: sTo2.nameZh,
              stopsCount: m.$3 - m.$2,
              durationMin: ride2,
              adultFare: fare2,
              fullAdultFare: fullFare2,
              stopId: sBoard2.stopId,
              bound: r2.bound,
              serviceType: r2.serviceType,
              gtfsId: r2.gtfsId,
              note: '於 ${sBoard2.nameZh} 轉乘往 ${r2.destZh}（${m.$3 - m.$2} 站）',
              usesHolidayFare: r2.usesHolidayFareAt(depTime, db.holidays),
              boardStopSeq: m.$2 + 1,
            ));
            if (_shouldAddEgressWalkLeg(sTo2, dest)) {
              legs.add(_makeRealisticWalkLeg(
                fromName: sTo2.nameZh,
                toName: dest.nameZh,
                fromLat: sTo2.lat,
                fromLng: sTo2.lng,
                toLat: dest.lat,
                toLng: dest.lng,
                overrideStraightMeters: walk2,
                prefix: '落車往目的地',
                unverifiedWalkFactor:
                    _isBusOrGmbMode(mode2) ? destUnverifiedWalkFactor : 1.0,
              ));
            }

            final bbi = FareCalculator.calculateAdultWithBbi(
              legs,
              paymentMethod: paymentMethod,
              travelDate: depTime,
            );
            final totalMin = legs.fold<int>(0, (s, l) => s + l.durationMin);
            final modeKey1 = _busModeDedupKey(db, r1);
            final modeKey2 = _busModeDedupKey(db, r2);
            final bbiTag =
                bbi.discountedFare < bbi.originalFare - 0.05 ? 'BBI' : 'STD';
            addCandidate(
              'XFER|$modeKey1|${r1.routeNo}|${r1.destZh}|$modeKey2|${r2.routeNo}|${r2.destZh}|$bbiTag',
              RouteOption(
                id: 'xf-$r1Idx-${m.$1}-$k',
                title: '$label1 ${r1.routeNo} → $label2 ${r2.routeNo}',
                legs: legs,
                totalTimeMin: totalMin,
                originalAdultFare: bbi.originalFare,
                discountedAdultFare: bbi.discountedFare,
                discountDescription: bbi.description,
              ),
            );
          }
        }
        }
      }
    }

    bool modeAllowed(TransportMode m) {
      if (enabledModes == null || enabledModes.isEmpty) return true;
      if (m == TransportMode.walk) return true;
      if (m == TransportMode.kmbCtb) {
        return enabledModes.contains(TransportMode.kmb) ||
            enabledModes.contains(TransportMode.ctb);
      }
      return enabledModes.contains(m);
    }

    // Keep both BBI and STD transfer variants when STD is strictly faster than BBI;
    // prune STD when BBI is both cheaper AND at least as fast (Pareto dominance).
    final dominatedStdKeys = <String>[];
    for (final entry in seenSignatures.entries) {
      if (entry.key.startsWith('XFER|') && entry.key.endsWith('|STD')) {
        final bbiKey = '${entry.key.substring(0, entry.key.length - 4)}|BBI';
        final bbiOpt = seenSignatures[bbiKey];
        if (bbiOpt != null &&
            bbiOpt.discountedAdultFare <= entry.value.discountedAdultFare &&
            entry.value.totalTimeMin >= bbiOpt.totalTimeMin) {
          dominatedStdKeys.add(entry.key);
        }
      }
    }
    for (final k in dominatedStdKeys) {
      seenSignatures.remove(k);
    }

    final rawCandidates = (seenSignatures.isNotEmpty
            ? seenSignatures.values
            : fallbackSignatures.values)
        .where((opt) => opt.legs.every((l) => modeAllowed(l.mode)))
        .map((opt) {
      final bt = computeBacktrackPenaltyMin(opt, db: db, dest: dest);
      return bt > 0 ? opt.copyWith(backtrackPenaltyMin: bt) : opt;
    }).toList();

    final radiusFiltered = filterByRealWalkRadius(
      rawCandidates,
      radiusMeters: radius,
      departureTimeHk: depTime,
      holidays: db.holidays,
    );

    final filteredCandidates = filterShortTripTransitOptions(
      filterPassThroughAndDominated(
        pruneRedundantTransfers(
          excludeSteepWalkCandidates(radiusFiltered),
          db: db,
          dest: dest,
        ),
        db: db,
        dest: dest,
      ),
    );
    int finalWalkMinutes(RouteOption r) {
      if (r.legs.isEmpty || r.legs.last.mode != TransportMode.walk) return 0;
      return r.legs.last.walkMin ?? r.legs.last.durationMin;
    }

    final modesWithShortFinalWalk = <TransportMode>{};
    for (final c in filteredCandidates) {
      if (finalWalkMinutes(c) <= 25) {
        for (final l in c.legs) {
          if (l.mode != TransportMode.walk) {
            modesWithShortFinalWalk.add(l.mode);
          }
        }
      }
    }
    candidates.addAll(
      filteredCandidates.where((c) {
        if (finalWalkMinutes(c) <= 25) return true;
        final transitModes = c.legs
            .where((l) => l.mode != TransportMode.walk)
            .map((l) => l.mode)
            .toList();
        if (transitModes.isEmpty) return true;
        return transitModes.any((m) => !modesWithShortFinalWalk.contains(m));
      }),
    );
    if (candidates.isEmpty) {
      candidates.addAll(filteredCandidates);
    }
    if (candidates.isEmpty) return [];

    // Filter out options with an excessive (>90 min) first-service / transfer wait
    // when at least one alternative without >90 min wait exists.
    final timelyCandidates = filterExcessiveWaitCandidates(candidates);
    candidates
      ..clear()
      ..addAll(timelyCandidates);

    // E. SELECT DIVERSE TOP ROUTES (pool of 15 when fetching live ETAs, else 10)
    const int etaCandidatePoolSize = 15;
    const int maxUiResults = 10;
    final int poolLimit =
        (isNowQuery && fetchLiveEta) ? etaCandidatePoolSize : maxUiResults;
    final selected = <RouteOption>[];
    final pickedIds = <String>{};

    void pickTop(List<RouteOption> list, int count, {bool ignoreCap = false}) {
      for (final opt in list) {
        if (!ignoreCap && selected.length >= poolLimit) return;
        if (pickedIds.add(opt.id)) {
          selected.add(opt);
          count--;
          if (count <= 0) return;
        }
      }
    }

    int effectiveTotalMin(RouteOption r) => r.effectiveTotalTimeMin();

    final byBalanced = [...candidates]
      ..sort((a, b) => perceivedCost(
            a,
            departureTimeHk: depTime,
            holidays: db.holidays,
          ).compareTo(perceivedCost(
            b,
            departureTimeHk: depTime,
            holidays: db.holidays,
          )));

    final byFastest = [...candidates]
      ..sort((a, b) {
        final ta = effectiveTotalMin(a);
        final tb = effectiveTotalMin(b);
        return ta != tb
            ? ta.compareTo(tb)
            : perceivedCost(
                a,
                departureTimeHk: depTime,
                holidays: db.holidays,
              ).compareTo(perceivedCost(
                b,
                departureTimeHk: depTime,
                holidays: db.holidays,
              ));
      });

    final byCheapest = [...candidates]
      ..sort((a, b) => a.discountedAdultFare != b.discountedAdultFare
          ? a.discountedAdultFare.compareTo(b.discountedAdultFare)
          : perceivedCost(
              a,
              departureTimeHk: depTime,
              holidays: db.holidays,
            ).compareTo(perceivedCost(
              b,
              departureTimeHk: depTime,
              holidays: db.holidays,
            )));

    pickTop(byBalanced, 4);
    // ALWAYS preserve the best pure-MTR route(s) across ALL 10 MTR lines so cross-line
    // MTR journeys (e.g. 屯門 -> 旺角/中環/銅鑼灣/觀塘/沙田/將軍澳) are NEVER crowded out by buses!
    final pureMtr = byFastest
        .where((r) =>
            r.legs.any((l) => l.mode == TransportMode.mtr) &&
            r.legs.every(
              (l) => l.mode == TransportMode.mtr || l.mode == TransportMode.walk,
            ))
        .toList();
    pickTop(pureMtr, 2, ignoreCap: true);
    pickTop(byCheapest, 3);
    pickTop(byFastest, 3);
    pickTop(byFastest.where((r) => r.transfers == 0).toList(), 3);
    pickTop(byCheapest.where((r) => r.discountDescription != null).toList(), 3);

    for (final mode in [
      TransportMode.mtr,
      TransportMode.kmb,
      TransportMode.ctb,
      TransportMode.kmbCtb,
      TransportMode.lwb,
      TransportMode.lrt,
      TransportMode.mtrBus,
      TransportMode.nlb,
      TransportMode.gmb,
      TransportMode.starFerry,
      TransportMode.ferry,
    ]) {
      final pureModeRoutes = byFastest
          .where((r) =>
              r.legs.any((l) => l.mode == mode) &&
              r.legs.every((l) => l.mode == mode || l.mode == TransportMode.walk))
          .toList();
      pickTop(pureModeRoutes, 1, ignoreCap: true);
      final modeRoutes = byFastest
          .where((r) => r.legs.any((l) => l.mode == mode))
          .toList();
      pickTop(modeRoutes, 1, ignoreCap: true);
    }

    // F. ENRICH WITH LIVE DATA.GOV.HK ETAs (including merged KMB+CTB joint ETAs!)
    if (!isNowQuery || !fetchLiveEta) {
      final offline = selected
          .map(
            (opt) => recalculateRouteTimeline(
              opt,
              useLiveEta: false,
              departureTimeHk: depTime,
            ),
          )
          .toList();
      return pruneSlowTransferRoutes(
        filterExcessiveWaitCandidates(offline),
        enabledModes: enabledModes,
        isExempt: isExempt,
      );
    }

    String legEtaKey(RouteLeg leg) =>
        '${leg.mode.name}|${leg.stopId ?? ""}|${leg.routeNo}|${leg.serviceType ?? ""}|${leg.bound ?? ""}|${leg.mtrLine ?? ""}|${leg.mtrFromSta ?? ""}|${leg.gtfsId ?? ""}';

    final uniqueLegsByKey = <String, RouteLeg>{};
    for (final opt in selected) {
      for (final leg in opt.legs) {
        if (leg.mode == TransportMode.walk) {
          continue;
        }
        uniqueLegsByKey.putIfAbsent(legEtaKey(leg), () => leg);
      }
    }

    final fetchedByKey = <String, List<EtaEntry>>{};
    final entries = uniqueLegsByKey.entries.toList();
    if (entries.isNotEmpty) {
      const int maxConcurrentEta = 12;
      const Duration perLegTimeout = Duration(seconds: 4);
      const Duration overallDeadline = Duration(seconds: 5);
      int nextIdx = 0;

      Future<void> worker() async {
        while (true) {
          if (nextIdx >= entries.length) return;
          final entry = entries[nextIdx++];
          try {
            final liveEtas = liveEtaFetcherOverride != null
                ? await liveEtaFetcherOverride(entry.value)
                : await HkGovApi.fetchEtaForLeg(
                    entry.value,
                    forceRefresh: forceRefreshEta,
                    timeout: perLegTimeout,
                  );
            fetchedByKey[entry.key] = liveEtas;
          } catch (_) {
            fetchedByKey[entry.key] = const <EtaEntry>[];
          }
        }
      }

      final workerCount = min(maxConcurrentEta, entries.length);
      await Future.wait(
        List.generate(workerCount, (_) => worker()),
      ).timeout(overallDeadline, onTimeout: () => const <void>[]);
    }

    final enriched = selected.map((opt) {
      for (final leg in opt.legs) {
        if (leg.mode == TransportMode.walk) {
          continue;
        }
        final liveEtas = fetchedByKey[legEtaKey(leg)] ?? const <EtaEntry>[];
        if (liveEtas.isNotEmpty) {
          leg.etas = List<EtaEntry>.from(liveEtas);
        }
      }
      return recalculateRouteTimeline(
        opt,
        useLiveEta: true,
        departureTimeHk: depTime,
      );
    }).toList();

    // Re-sort enriched candidates AFTER live ETAs and transfer waits are populated
    // so routes with long real-time wait times are ranked accurately behind soon-arriving routes.
    enriched.sort((a, b) {
      final sa = perceivedCost(a, departureTimeHk: depTime, holidays: db.holidays);
      final sb = perceivedCost(b, departureTimeHk: depTime, holidays: db.holidays);
      if ((sa - sb).abs() > 0.05) return sa.compareTo(sb);
      return effectiveTotalMin(a).compareTo(effectiveTotalMin(b));
    });

    final deduped = mergeDuplicateRouteOptions(
      filterExcessiveWaitCandidates(enriched),
    );
    return pruneSlowTransferRoutes(
      deduped,
      enabledModes: enabledModes,
      isExempt: isExempt,
    ).take(maxUiResults).toList();
  }

  /// Drops options where any non-ferry transit leg has `estimatedWaitMin > 90`
  /// when at least one timely (`<= 90 min`) alternative exists.
  @visibleForTesting
  static List<RouteOption> filterExcessiveWaitCandidates(
    List<RouteOption> options,
  ) {
    if (options.isEmpty) return options;
    bool hasExcessiveWait(RouteOption r) => r.legs.any(
          (l) =>
              l.mode != TransportMode.walk &&
              l.mode != TransportMode.ferry &&
              l.mode != TransportMode.starFerry &&
              (l.estimatedWaitMin ?? 0) > 90,
        );
    final timely = options.where((c) => !hasExcessiveWait(c)).toList();
    return timely.isNotEmpty ? timely : options;
  }

  static const int kWalkThresholdMin = 10;
  static const double kWalkEarlyWeight = 1.5;
  static const double kWalkLateWeight = 2.5;
  static const double kWaitWeightStandard = 1.5;
  static const double kWaitWeightGmbNoEta = 2.0;
  static const double kGmbNoEtaFixedPenaltyMin = 2.0;
  static const double kGmbMidRouteBoardPeakPenaltyMin = 5.0;
  static const double kGmbMidRouteBoardOffPeakPenaltyMin = 2.0;
  static const double kSameSystemTransferPenaltyMin = 5.0;
  static const double kCrossModeTransferPenaltyMin = 8.0;
  static const double kFareCostWeight = 1.3;
  static const int kDominatedTransferMinSavings = 8;

  /// Drops transfer routes (`transfers >= 1`) when a non-ferry direct route
  /// (`transfers == 0`) exists and the transfer route is not at least
  /// [kDominatedTransferMinSavings] minutes faster in total time.
  /// Preserves ferry/island-exempt routes and never drops the sole option for
  /// any user-selected mode in [enabledModes].
  /// Terrain candidate exclusion (hard slope + steep first/last walk).
  /// - Any walk leg with ascent gradient >= 0.25 (straight-line basis) removes
  ///   the candidate; if every candidate is removed, keeps the one with the
  ///   lowest maximum walk gradient.
  /// - A first/last walk leg with climbPenaltyMin >= [kSteepEndClimbPenaltyMin]
  ///   removes the candidate unless it is the only candidate of its mode.
  static const double kSteepEndClimbPenaltyMin = 25.0;

  static TransportMode? _firstTransitMode(RouteOption r) {
    for (final l in r.legs) {
      if (l.mode != TransportMode.walk) return l.mode;
    }
    return null;
  }

  static double _maxWalkGradient(RouteOption r) {
    double g = -1.0;
    for (final l in r.legs) {
      if (l.mode == TransportMode.walk && l.walkGradient > g) g = l.walkGradient;
    }
    return g;
  }

  @visibleForTesting
  static List<RouteOption> excludeSteepWalkCandidates(
    List<RouteOption> options,
  ) {
    if (options.length <= 1) return options;
    bool hard(RouteOption r) =>
        r.legs.any((l) => l.mode == TransportMode.walk && l.hardSlope);
    var survivors = options.where((o) => !hard(o)).toList();
    if (survivors.isEmpty) {
      final best = options.reduce(
        (a, b) => _maxWalkGradient(a) <= _maxWalkGradient(b) ? a : b,
      );
      return [best];
    }
    bool steepEnd(RouteOption r) {
      final walks = r.legs.where((l) => l.mode == TransportMode.walk).toList();
      if (walks.isEmpty) return false;
      bool endSteep(RouteLeg l) => l.climbPenaltyMin >= kSteepEndClimbPenaltyMin;
      final first = r.legs.first.mode == TransportMode.walk ? r.legs.first : null;
      final last = r.legs.last.mode == TransportMode.walk ? r.legs.last : null;
      return (first != null && endSteep(first)) || (last != null && endSteep(last));
    }
    final perMode = <TransportMode?, int>{};
    for (final o in survivors) {
      final m = _firstTransitMode(o);
      perMode[m] = (perMode[m] ?? 0) + 1;
    }
    survivors = survivors
        .where((o) => !steepEnd(o) || (perMode[_firstTransitMode(o)] ?? 0) <= 1)
        .toList();
    return survivors;
  }

  static List<RouteOption> pruneSlowTransferRoutes(
    List<RouteOption> options, {
    Set<TransportMode>? enabledModes,
    bool isExempt = false,
  }) {
    if (isExempt || options.length <= 1) return options;
    bool isFerryRoute(RouteOption o) => o.legs.any(
          (l) =>
              l.mode == TransportMode.ferry ||
              l.mode == TransportMode.starFerry,
        );
    final directNonFerry =
        options.where((o) => o.transfers == 0 && !isFerryRoute(o)).toList();
    if (directNonFerry.isEmpty) return options;

    final bestDirectMin =
        directNonFerry.map((d) => d.effectiveTotalTimeMin()).reduce(min);
    final bestDirectPc = directNonFerry
        .map((d) => perceivedCost(d))
        .reduce(min);

    final activeFilterModes =
        (enabledModes != null && enabledModes.isNotEmpty)
            ? enabledModes
            : const <TransportMode>{};
    final modeCounts = <TransportMode, int>{};
    if (activeFilterModes.isNotEmpty) {
      for (final o in options) {
        final seenModes = <TransportMode>{};
        for (final l in o.legs) {
          if (activeFilterModes.contains(l.mode) && seenModes.add(l.mode)) {
            modeCounts[l.mode] = (modeCounts[l.mode] ?? 0) + 1;
          }
        }
      }
    }

    bool isPureMtr(RouteOption r) =>
        r.legs.any((l) => l.mode == TransportMode.mtr) &&
        r.legs.every(
          (l) => l.mode == TransportMode.mtr || l.mode == TransportMode.walk,
        );

    int walkM(RouteOption o) => o.legs
        .where((l) => l.mode == TransportMode.walk)
        .fold<int>(0, (s, l) => s + (l.walkMeters ?? 0));

    final kept = <RouteOption>[];
    for (final opt in options) {
      if (opt.transfers == 0 ||
          isFerryRoute(opt) ||
          isPureMtr(opt) ||
          opt.effectiveTotalTimeMin() <=
              bestDirectMin - kDominatedTransferMinSavings ||
          perceivedCost(opt) <= bestDirectPc) {
        kept.add(opt);
        continue;
      }
      final optFare = opt.discountedAdultFare;
      final optWalk = walkM(opt);
      final optEff = opt.effectiveTotalTimeMin();
      final optPc = perceivedCost(opt);
      final hasSuperiorDirect = directNonFerry.any((d) =>
          d.discountedAdultFare <= optFare + 0.001 &&
          walkM(d) <= optWalk &&
          optEff > d.effectiveTotalTimeMin() - kDominatedTransferMinSavings &&
          optPc > perceivedCost(d));
      if (!hasSuperiorDirect) {
        kept.add(opt);
        continue;
      }
      bool isSoleOptionForSelectedMode = false;
      if (activeFilterModes.isNotEmpty) {
        final optModes = opt.legs
            .map((l) => l.mode)
            .where(activeFilterModes.contains)
            .toSet();
        for (final m in optModes) {
          if ((modeCounts[m] ?? 0) <= 1) {
            isSoleOptionForSelectedMode = true;
            break;
          }
        }
        if (!isSoleOptionForSelectedMode) {
          for (final m in optModes) {
            modeCounts[m] = (modeCounts[m] ?? 1) - 1;
          }
        }
      }
      if (isSoleOptionForSelectedMode) {
        kept.add(opt);
      }
    }
    return kept;
  }

  /// MTR station-group codes for [code]: the stop itself plus any stop joined
  /// to it by an in-station paid-walk interchange ([_kPaidWalkInterchanges]).
  static Set<String> _mtrStationGroupCodes(String code) {
    final out = <String>{code};
    for (final p in _kPaidWalkInterchanges) {
      if (p.$1 == code) out.add(p.$2);
      if (p.$2 == code) out.add(p.$1);
    }
    return out;
  }

  /// Final-candidate filter applied once after candidates are collected.
  /// R1: drops candidates whose ride legs board/alight inside the destination
  /// MTR station group before the final ride's alighting (pass-through).
  /// R2: Pareto dominance (time, transfers, fare, walk metres); never drops
  /// ferry routes or the only candidate of any mode.
  static List<RouteOption> filterPassThroughAndDominated(
    List<RouteOption> options, {
    required TransitDatabase db,
    required TransitPlace dest,
  }) {
    if (options.length <= 1) return options;
    var list = options;
    final di = dest.dbStopIdx;
    if (di != null && di >= 0 && di < db.stops.length && db.stops[di].isMtr) {
      final group = _mtrStationGroupCodes(db.stops[di].stopId);
      bool passesThrough(RouteOption o) {
        final rides = o.legs.where((l) => l.mode != TransportMode.walk).toList();
        for (int i = 0; i < rides.length; i++) {
          final l = rides[i];
          if (l.mode != TransportMode.mtr) continue;
          if (l.mtrFromSta != null && group.contains(l.mtrFromSta)) return true;
          if (i < rides.length - 1 &&
              l.mtrToSta != null &&
              group.contains(l.mtrToSta)) {
            return true;
          }
        }
        return false;
      }

      final kept = list.where((o) => !passesThrough(o)).toList();
      if (kept.isNotEmpty) list = kept;
    }

    bool isFerry(RouteOption o) => o.legs.any(
          (l) =>
              l.mode == TransportMode.ferry ||
              l.mode == TransportMode.starFerry,
        );
    int walkM(RouteOption o) => o.legs
        .where((l) => l.mode == TransportMode.walk)
        .fold<int>(0, (s, l) => s + (l.walkMeters ?? 0));
    Set<TransportMode> modesOf(RouteOption o) => o.legs
        .where((l) => l.mode != TransportMode.walk)
        .map((l) => l.mode)
        .toSet();
    final modeCount = <TransportMode, int>{};
    final bestPerMode = <TransportMode, RouteOption>{};
    final bestPcPerMode = <TransportMode, double>{};
    RouteOption? bestPureMtr;
    double bestPureMtrPc = double.infinity;
    for (final o in list) {
      final pc = perceivedCost(o);
      final ms = modesOf(o);
      if (ms.length == 1 && ms.first == TransportMode.mtr && pc < bestPureMtrPc) {
        bestPureMtrPc = pc;
        bestPureMtr = o;
      }
      for (final m in ms) {
        modeCount[m] = (modeCount[m] ?? 0) + 1;
        if (!bestPcPerMode.containsKey(m) || pc < bestPcPerMode[m]!) {
          bestPcPerMode[m] = pc;
          bestPerMode[m] = o;
        }
      }
    }
    bool dominates(RouteOption y, RouteOption x) {
      final ty = y.effectiveTotalTimeMin(), tx = x.effectiveTotalTimeMin();
      final fy = y.discountedAdultFare, fx = x.discountedAdultFare;
      final wy = walkM(y), wx = walkM(x);
      if (ty > tx || y.transfers > x.transfers || fy > fx + 0.001 || wy > wx) {
        return false;
      }
      return ty < tx ||
          y.transfers < x.transfers ||
          fy < fx - 0.001 ||
          wy < wx;
    }

    final out = <RouteOption>[];
    final similarDirectDropped = <RouteOption>[];
    for (final x in list) {
      final protectedMode = isFerry(x) ||
          identical(bestPureMtr, x) ||
          modesOf(x).any((m) =>
              (modeCount[m] ?? 0) <= 1 || identical(bestPerMode[m], x));
      final dominators = protectedMode
          ? const <RouteOption>[]
          : list.where((y) => !identical(y, x) && dominates(y, x)).toList();
      if (dominators.isNotEmpty) {
        if (x.transfers == 0) {
          final xMin = x.effectiveTotalTimeMin();
          final xPc = perceivedCost(x);
          final withinThreshold = dominators.every((y) =>
              y.transfers == 0 &&
              xMin <= y.effectiveTotalTimeMin() + 5 &&
              xPc <= perceivedCost(y) * 1.2);
          if (withinThreshold) {
            similarDirectDropped.add(x);
          }
        }
        continue;
      }
      out.add(x);
    }
    if (similarDirectDropped.isNotEmpty) {
      similarDirectDropped
          .sort((a, b) => perceivedCost(a).compareTo(perceivedCost(b)));
      out.addAll(similarDirectDropped.take(2));
    }
    return out;
  }

  static String _transitSystemGroup(TransportMode mode) {
    switch (mode) {
      case TransportMode.mtr:
        return 'MTR';
      case TransportMode.kmb:
      case TransportMode.ctb:
      case TransportMode.lwb:
      case TransportMode.kmbCtb:
      case TransportMode.mtrBus:
      case TransportMode.nlb:
        return 'BUS';
      case TransportMode.gmb:
        return 'GMB';
      case TransportMode.lrt:
        return 'LRT';
      case TransportMode.ferry:
      case TransportMode.starFerry:
        return 'FERRY';
      case TransportMode.tram:
        return 'TRAM';
      case TransportMode.walk:
        return 'WALK';
    }
  }

  /// Perceived-cost score used across all route ranking sorts:
  /// - base time (`effectiveTotalTimeMin`, already 1x walk + 1x wait + ride)
  /// - walk leg extra weight: first 10 min x1.5 (+0.5x), beyond 10 min x2.5 (+1.5x)
  /// - wait extra weight: x1.5 (+0.5x) standard, x2.0 (+1.0x) + 2 min fixed for GMB without live ETA
  /// - GMB mid-route boarding penalty (1-based stop > 1): +5 min peak (working day 07:00-09:00/18:00-20:00), +2 min otherwise
  /// - transfer penalty: 5 min same-system (MTR↔MTR, bus↔bus), 8 min cross-mode
  /// - fare: 1.3 per HKD
  static double perceivedCost(
    RouteOption r, {
    DateTime? departureTimeHk,
    Set<String>? holidays,
  }) {
    final refTime = departureTimeHk ?? TransitDatabase.nowHongKong();
    final hols = holidays ?? TransitDatabase.instance.holidays;
    final db = TransitDatabase.instance;
    final baseMin = r.effectiveTotalTimeMin().toDouble();
    double walkExtra = 0.0;
    double waitExtra = 0.0;
    double midRouteGmbPenalty = 0.0;
    int? pendingTransferWait;
    int cumulativeMin = 0;
    bool seenFirstTransit = false;
    final transitLegs = <RouteLeg>[];

    for (final leg in r.legs) {
      if (leg.mode == TransportMode.walk) {
        final w = max(0, leg.walkMin ?? leg.durationMin);
        final early = min(w, kWalkThresholdMin);
        final late = max(0, w - kWalkThresholdMin);
        walkExtra += early * (kWalkEarlyWeight - 1.0) +
            late * (kWalkLateWeight - 1.0);
        // Ranking-only terrain penalty (never shown / never in ETA or fares).
        walkExtra += leg.climbPenaltyMin;
        cumulativeMin += max(0, leg.durationMin);
        if (leg.isTransferLeg && leg.estimatedWaitMin != null) {
          pendingTransferWait = leg.estimatedWaitMin;
        }
      } else {
        transitLegs.add(leg);
        final waitMin = max(
          0,
          leg.liveWaitMin ?? leg.estimatedWaitMin ?? pendingTransferWait ?? 0,
        );
        final int boardOffsetMin;
        if (leg.arriveStopMin != null) {
          boardOffsetMin = leg.arriveStopMin! + waitMin;
          cumulativeMin = leg.arriveStopMin! + max(0, leg.durationMin);
        } else if (!seenFirstTransit || pendingTransferWait == null) {
          boardOffsetMin = cumulativeMin + waitMin;
          cumulativeMin += max(0, leg.durationMin) + waitMin;
        } else {
          boardOffsetMin = cumulativeMin;
          cumulativeMin += max(0, leg.durationMin);
        }
        seenFirstTransit = true;
        pendingTransferWait = null;

        if (leg.mode == TransportMode.gmb && leg.liveWaitMin == null) {
          waitExtra += waitMin * (kWaitWeightGmbNoEta - 1.0) +
              kGmbNoEtaFixedPenaltyMin;
        } else {
          waitExtra += waitMin * (kWaitWeightStandard - 1.0);
        }

        if (leg.mode == TransportMode.gmb) {
          int? stopSeq = leg.boardStopSeq;
          if (stopSeq == null &&
              db.isLoaded &&
              leg.routeIdx != null &&
              leg.stopIdx != null &&
              leg.routeIdx! >= 0 &&
              leg.routeIdx! < db.routes.length) {
            final pos =
                db.routes[leg.routeIdx!].stopIndices.indexOf(leg.stopIdx!);
            if (pos >= 0) stopSeq = pos + 1;
          }
          if (stopSeq != null && stopSeq > 1) {
            final boardHk = refTime.add(Duration(minutes: boardOffsetMin));
            final minOfDay = boardHk.hour * 60 + boardHk.minute;
            final isPeakHour = (minOfDay >= 7 * 60 && minOfDay < 9 * 60) ||
                (minOfDay >= 18 * 60 && minOfDay < 20 * 60);
            midRouteGmbPenalty +=
                (isHkWorkingDay(boardHk, holidays: hols) && isPeakHour)
                    ? kGmbMidRouteBoardPeakPenaltyMin
                    : kGmbMidRouteBoardOffPeakPenaltyMin;
          }
        } else if (leg.mode == TransportMode.kmb ||
            leg.mode == TransportMode.ctb ||
            leg.mode == TransportMode.kmbCtb) {
          int? stopSeq = leg.boardStopSeq;
          if (stopSeq == null &&
              db.isLoaded &&
              leg.routeIdx != null &&
              leg.stopIdx != null &&
              leg.routeIdx! >= 0 &&
              leg.routeIdx! < db.routes.length) {
            final pos =
                db.routes[leg.routeIdx!].stopIndices.indexOf(leg.stopIdx!);
            if (pos >= 0) stopSeq = pos + 1;
          }
          if (stopSeq != null && stopSeq > 1) {
            final stopId = leg.stopId ??
                ((db.isLoaded &&
                        leg.stopIdx != null &&
                        leg.stopIdx! >= 0 &&
                        leg.stopIdx! < db.stops.length)
                    ? db.stops[leg.stopIdx!].stopId
                    : null);
            final int opCode;
            if (db.isLoaded &&
                leg.routeIdx != null &&
                leg.routeIdx! >= 0 &&
                leg.routeIdx! < db.routes.length) {
              opCode = db.routes[leg.routeIdx!].opCode;
            } else if (leg.mode == TransportMode.kmb) {
              opCode = 0;
            } else if (leg.mode == TransportMode.ctb) {
              opCode = 1;
            } else {
              opCode = 5;
            }
            if (stopId != null && stopId.isNotEmpty) {
              final boardHk = refTime.add(Duration(minutes: boardOffsetMin));
              midRouteGmbPenalty += ZoneService.instance.busyCorridorPenaltyFor(
                stopId,
                opCode,
                boardHk,
                holidays: hols,
              );
            }
          }
        }
      }
    }

    double transferPenalty = 0.0;
    for (int i = 0; i < transitLegs.length - 1; i++) {
      final g1 = _transitSystemGroup(transitLegs[i].mode);
      final g2 = _transitSystemGroup(transitLegs[i + 1].mode);
      transferPenalty += g1 == g2
          ? kSameSystemTransferPenaltyMin
          : kCrossModeTransferPenaltyMin;
    }

    return baseMin +
        (r.backtrackPenaltyMin - r.backtrackPenaltyMin.round()) +
        walkExtra +
        waitExtra +
        midRouteGmbPenalty +
        transferPenalty +
        r.discountedAdultFare * kFareCostWeight;
  }

  /// A1: Computes backtracking and over-ride-then-walk-back penalty (in minutes).
  /// - For each transit leg (A -> B) with target D (next transit boarding point
  ///   for earlier legs, final [dest] for the last transit leg): if straight
  ///   d(B, D) > d(A, D) + 150 m, adds (300 + 0.5 * extraM) / 60.0 min.
  /// - Over-ride-then-walk-back: if the last transit leg vector (A -> B) and
  ///   trailing walk vector (B -> D) have cos < -0.5 and trailing walk > 250 m,
  ///   adds AppPrefs.scaleWalkMinutes(3) min.
  static double computeBacktrackPenaltyMin(
    RouteOption r, {
    required TransitDatabase db,
    required TransitPlace dest,
  }) {
    final transitIndices = <int>[];
    for (int i = 0; i < r.legs.length; i++) {
      if (r.legs[i].mode != TransportMode.walk) transitIndices.add(i);
    }
    if (transitIndices.isEmpty) return 0.0;

    (double lat, double lng)? boardCoords(int legIdx) {
      final leg = r.legs[legIdx];
      if (leg.fromLat != null && leg.fromLng != null) {
        return (leg.fromLat!, leg.fromLng!);
      }
      if (leg.stopIdx != null &&
          leg.stopIdx! >= 0 &&
          leg.stopIdx! < db.stops.length) {
        final s = db.stops[leg.stopIdx!];
        return (s.lat, s.lng);
      }
      if (leg.mtrFromSta != null) {
        final idx = db.stopIdToIdx[leg.mtrFromSta!];
        if (idx != null) return (db.stops[idx].lat, db.stops[idx].lng);
      }
      if (legIdx > 0) {
        final prev = r.legs[legIdx - 1];
        if (prev.toLat != null && prev.toLng != null) {
          return (prev.toLat!, prev.toLng!);
        }
      }
      return null;
    }

    (double lat, double lng)? alightCoords(int legIdx) {
      final leg = r.legs[legIdx];
      if (leg.toLat != null && leg.toLng != null) {
        return (leg.toLat!, leg.toLng!);
      }
      if (leg.mtrToSta != null) {
        final idx = db.stopIdToIdx[leg.mtrToSta!];
        if (idx != null) return (db.stops[idx].lat, db.stops[idx].lng);
      }
      if (legIdx + 1 < r.legs.length) {
        final next = r.legs[legIdx + 1];
        if (next.fromLat != null && next.fromLng != null) {
          return (next.fromLat!, next.fromLng!);
        }
      }
      return null;
    }

    double penaltyMin = 0.0;
    for (int t = 0; t < transitIndices.length; t++) {
      final idx = transitIndices[t];
      final a = boardCoords(idx);
      final b = alightCoords(idx);
      if (a == null || b == null) continue;

      final (double dLat, double dLng) target;
      if (t + 1 < transitIndices.length) {
        final nextBoard = boardCoords(transitIndices[t + 1]);
        target = nextBoard ?? (dest.lat, dest.lng);
      } else {
        target = (dest.lat, dest.lng);
      }

      final dAD = TransitDatabase.distanceMeters(
          a.$1, a.$2, target.$1, target.$2);
      final dBD = TransitDatabase.distanceMeters(
          b.$1, b.$2, target.$1, target.$2);
      final extra = dBD - dAD - 150.0;
      if (extra > 0) {
        penaltyMin += (300.0 + 0.5 * extra) / 60.0;
      }
    }

    // Reversal transfer: first transit leg <= 2 stops and second leg returns
    // past first boarding point.
    if (transitIndices.length >= 2) {
      final leg1 = r.legs[transitIndices[0]];
      if (leg1.stopsCount <= 2) {
        final a1 = boardCoords(transitIndices[0]);
        final b1 = alightCoords(transitIndices[0]);
        final b2 = alightCoords(transitIndices[1]);
        if (a1 != null && b1 != null && b2 != null) {
          final cosLat = cos(a1.$1 * pi / 180.0);
          final v1x = (b1.$2 - a1.$2) * cosLat;
          final v1y = b1.$1 - a1.$1;
          final v2x = (b2.$2 - b1.$2) * cosLat;
          final v2y = b2.$1 - b1.$1;
          final dot = v1x * v2x + v1y * v2y;
          final d1Sq = v1x * v1x + v1y * v1y;
          final d2Sq = v2x * v2x + v2y * v2y;
          if (d1Sq > 1e-12 &&
              d2Sq > 1e-12 &&
              dot < -0.5 * sqrt(d1Sq * d2Sq)) {
            penaltyMin += 10.0;
          }
        }
      }
    }

    // Over-ride-then-walk-back on last transit leg + trailing walk leg.
    final lastTransitIdx = transitIndices.last;
    if (lastTransitIdx + 1 < r.legs.length &&
        r.legs.last.mode == TransportMode.walk) {
      final trailWalk = r.legs.last;
      final walkM = trailWalk.walkMeters ?? 0;
      if (walkM > 250) {
        final a = boardCoords(lastTransitIdx);
        final b = alightCoords(lastTransitIdx);
        if (a != null && b != null) {
          final dLat = trailWalk.toLat ?? dest.lat;
          final dLng = trailWalk.toLng ?? dest.lng;
          final cosLat = cos(b.$1 * pi / 180.0);
          final v1x = (b.$2 - a.$2) * cosLat;
          final v1y = b.$1 - a.$1;
          final v2x = (dLng - b.$2) * cosLat;
          final v2y = dLat - b.$1;
          final n1 = sqrt(v1x * v1x + v1y * v1y);
          final n2 = sqrt(v2x * v2x + v2y * v2y);
          if (n1 > 1e-9 && n2 > 1e-9) {
            final cosAngle = (v1x * v2x + v1y * v2y) / (n1 * n2);
            if (cosAngle < -0.5) {
              penaltyMin += AppPrefs.scaleWalkMinutes(3).toDouble();
            }
          }
        }
      }
    }

    return penaltyMin;
  }

  /// A2: Short-trip filter. When a pure-walk option (`id == 'walk-direct'`)
  /// exists with duration <= 10 min (already scaled by walk speed), drops
  /// transit options unless `transitTotal <= pureWalkMin - 4` AND
  /// `transitWalkMeters <= 0.6 * pureWalkMeters`. Keeps `walk-direct` present.
  static List<RouteOption> filterShortTripTransitOptions(
    List<RouteOption> options,
  ) {
    RouteOption? pureWalk;
    for (final o in options) {
      if (o.id == 'walk-direct' ||
          o.legs.every((l) => l.mode == TransportMode.walk)) {
        pureWalk = o;
        break;
      }
    }
    if (pureWalk == null) return options;
    final pureMin = pureWalk.effectiveTotalTimeMin();
    if (pureMin > 10) return options;
    final pureWalkM = pureWalk.legs
        .where((l) => l.mode == TransportMode.walk)
        .fold<int>(0, (s, l) => s + (l.walkMeters ?? 0));

    return options.where((o) {
      if (identical(o, pureWalk) ||
          o.id == 'walk-direct' ||
          o.legs.every((l) => l.mode == TransportMode.walk)) {
        return true;
      }
      final transitMin = o.effectiveTotalTimeMin();
      final transitWalkM = o.legs
          .where((l) => l.mode == TransportMode.walk)
          .fold<int>(0, (s, l) => s + (l.walkMeters ?? 0));
      return transitMin <= pureMin - 4 && transitWalkM <= pureWalkM * 0.6;
    }).toList();
  }

  /// Drops transit options whose origin-walk, destination-walk, or transfer-walk
  /// real distance ([RouteLeg.walkMeters]) exceeds `radiusMeters * 1.3` (or
  /// `transferMaxMeters` for transfer walk legs). If no transit option survives,
  /// falls back to keeping up to the best 3 sorted by [perceivedCost] with
  /// [RouteOption.isWalkRadiusFallback] = `true`.
  @visibleForTesting
  static List<RouteOption> filterByRealWalkRadius(
    List<RouteOption> options, {
    required double radiusMeters,
    double transferMaxMeters = 650.0,
    DateTime? departureTimeHk,
    Set<String>? holidays,
  }) {
    if (options.isEmpty) return options;
    final maxEndpointM = radiusMeters * 1.3;
    final pureWalks = <RouteOption>[];
    final transitOpts = <RouteOption>[];
    for (final o in options) {
      if (o.id == 'walk-direct' ||
          o.legs.every((l) => l.mode == TransportMode.walk)) {
        pureWalks.add(o);
      } else {
        transitOpts.add(o);
      }
    }
    if (transitOpts.isEmpty) return options;

    bool exceedsWalkLimit(RouteOption o) {
      for (int i = 0; i < o.legs.length; i++) {
        final l = o.legs[i];
        if (l.mode != TransportMode.walk) continue;
        final m = l.walkMeters ?? 0;
        if (m <= 0) continue;
        if (l.isTransferLeg) {
          if (m > transferMaxMeters) return true;
        } else if (i == 0 || i == o.legs.length - 1) {
          if (m > maxEndpointM) return true;
        }
      }
      return false;
    }

    final keptTransit = transitOpts.where((o) => !exceedsWalkLimit(o)).toList();
    if (keptTransit.isNotEmpty) {
      return [...pureWalks, ...keptTransit];
    }

    // Fallback: no transit option within real walk radius -> keep best 3 and flag.
    final ranked = [...transitOpts]..sort((a, b) => perceivedCost(
          a,
          departureTimeHk: departureTimeHk,
          holidays: holidays,
        ).compareTo(perceivedCost(
          b,
          departureTimeHk: departureTimeHk,
          holidays: holidays,
        )));
    return [
      ...pureWalks,
      for (final o in ranked.take(3)) o.copyWith(isWalkRadiusFallback: true),
    ];
  }

  /// Merges/deduplicates planned [RouteOption]s that share the same transit leg
  /// sequence (e.g. identical bus/MTR route numbers in the same order), keeping
  /// the highest-ranked (fastest / cheapest) representative.
  static List<RouteOption> mergeDuplicateRouteOptions(
    List<RouteOption> options,
  ) {
    if (options.length <= 1) return options;
    final seen = <String>{};
    final out = <RouteOption>[];
    for (final opt in options) {
      final transitLegs =
          opt.legs.where((l) => l.mode != TransportMode.walk).toList();
      final key = transitLegs.isEmpty
          ? 'WALK_DIRECT'
          : transitLegs.map(_transferLegRouteKey).join('->');
      if (seen.add(key)) {
        out.add(opt);
      }
    }
    return out;
  }

  static String _transferLegRouteKey(RouteLeg leg) {
    final no = leg.routeNo.trim().toUpperCase();
    switch (leg.mode) {
      case TransportMode.kmb:
      case TransportMode.lwb:
      case TransportMode.ctb:
      case TransportMode.kmbCtb:
        return 'BUS|$no';
      default:
        return '${leg.mode.name}|$no';
    }
  }

  /// Removes pointless transfer options that offer no real benefit over direct
  /// (0-transfer) routes:
  /// 1. Same-route transfers (e.g. 49X -> 49X).
  /// 2. Transfers where a leg is already a direct route (e.g. 49X -> 48X or
  ///    49X -> 47X when 49X already goes direct), unless strictly cheaper
  ///    (> $0.10) or meaningfully faster (>= 5 min).
  /// 3. Non-MTR transfers strictly Pareto-dominated by an existing direct
  ///    non-MTR route (not cheaper, not faster, and not saving >= 100m walk).
  static List<RouteOption> pruneRedundantTransfers(
    List<RouteOption> candidates, {
    TransitDatabase? db,
    TransitPlace? dest,
  }) {
    if (candidates.isEmpty) return candidates;

    final directOptions = <RouteOption>[];
    final directByRouteKey = <String, RouteOption>{};

    for (final opt in candidates) {
      if (opt.transfers != 0) continue;
      directOptions.add(opt);
      final transitLegs =
          opt.legs.where((l) => l.mode != TransportMode.walk).toList();
      if (transitLegs.length == 1) {
        final key = _transferLegRouteKey(transitLegs.first);
        final prev = directByRouteKey[key];
        if (prev == null ||
            opt.discountedAdultFare < prev.discountedAdultFare - 0.01 ||
            ((opt.discountedAdultFare - prev.discountedAdultFare).abs() <= 0.01 &&
                opt.totalTimeMin < prev.totalTimeMin)) {
          directByRouteKey[key] = opt;
        }
      }
    }

    final directNonMtr = directOptions
        .where(
          (d) => d.legs.every(
            (l) => l.mode != TransportMode.mtr,
          ),
        )
        .toList();

    final kept = <RouteOption>[];
    for (final opt in candidates) {
      if (opt.transfers == 0) {
        kept.add(opt);
        continue;
      }

      final transitLegs =
          opt.legs.where((l) => l.mode != TransportMode.walk).toList();

      // 1. Prune same-route transfers (consecutive legs with identical route).
      bool hasSameRouteTransfer = false;
      for (int i = 0; i < transitLegs.length - 1; i++) {
        if (_transferLegRouteKey(transitLegs[i]) ==
            _transferLegRouteKey(transitLegs[i + 1])) {
          hasSameRouteTransfer = true;
          break;
        }
      }
      if (hasSameRouteTransfer) continue;

      // Preserve pure-MTR multi-line journeys (e.g. TWL -> TML) so users always
      // see the rail alternative alongside direct buses.
      final isPureMtr = transitLegs.isNotEmpty &&
          transitLegs.every((l) => l.mode == TransportMode.mtr);
      if (isPureMtr) {
        kept.add(opt);
        continue;
      }

      // 2. Prune transfers whose leg is already a direct route unless cheaper, faster, or less walking.
      bool dominatedByOwnDirectLeg = false;
      int optWalkM(RouteOption o) => o.legs
          .where((l) => l.mode == TransportMode.walk)
          .fold<int>(0, (s, l) => s + (l.walkMeters ?? 0));
      for (final leg in transitLegs) {
        final direct = directByRouteKey[_transferLegRouteKey(leg)];
        if (direct != null) {
          final isStrictlyCheaper =
              opt.discountedAdultFare < direct.discountedAdultFare - 0.10;
          final isMeaningfullyFaster =
              opt.totalTimeMin <= direct.totalTimeMin - 5;
          final savesWalk = optWalkM(opt) < optWalkM(direct);
          if (!isStrictlyCheaper && !isMeaningfullyFaster && !savesWalk) {
            dominatedByOwnDirectLeg = true;
            break;
          }
        }
      }
      if (dominatedByOwnDirectLeg) continue;

      // 2b. If a 1-transfer route's first leg R1 continues to a later stop B
      // whose real walk to dest (or R2's alight stop) <= 300 m and total time
      // with R1 only (+walk) <= transfer route time + 3 min, drop it.
      if (db != null &&
          dest != null &&
          opt.transfers == 1 &&
          transitLegs.length == 2) {
        final r1 = transitLegs[0];
        final r2 = transitLegs[1];
        if (r1.gtfsId != null && r1.toLat != null && r1.toLng != null) {
          final route = db.routes
              .where((rt) => rt.gtfsId == r1.gtfsId)
              .firstOrNull;
          if (route != null && route.stopIndices.isNotEmpty) {
            final stops = route.stopIndices;
            int? alightPos;
            for (int i = 0; i < stops.length; i++) {
              final s = db.stops[stops[i]];
              if ((s.lat - r1.toLat!).abs() < 1e-4 &&
                  (s.lng - r1.toLng!).abs() < 1e-4) {
                alightPos = i;
                break;
              }
            }
            if (alightPos != null) {
              final optEff = opt.effectiveTotalTimeMin();
              final transferWalkMin = opt.legs
                  .where((l) => l.mode == TransportMode.walk && l.isTransferLeg)
                  .fold<int>(0, (s, l) => s + l.durationMin);
              final finalWalkMin = opt.legs.last.mode == TransportMode.walk
                  ? opt.legs.last.durationMin
                  : 0;
              bool r1ReachesNearDest = false;
              for (int j = alightPos + 1; j < stops.length; j++) {
                final b = db.stops[stops[j]];
                if (TransitDatabase.distanceMeters(
                        b.lat, b.lng, dest.lat, dest.lng) >
                    350) {
                  continue;
                }
                final est = MtrGuideData.estimateHkWalk(
                  fromLat: b.lat,
                  fromLng: b.lng,
                  toLat: dest.lat,
                  toLng: dest.lng,
                );
                if (est.walkMeters <= 300) {
                  final extraStops = j - alightPos;
                  final extraRideMin = (extraStops * 1.5).round();
                  final r1OnlyMin = optEff -
                      r2.durationMin -
                      (r2.estimatedWaitMin ?? 0) -
                      transferWalkMin -
                      finalWalkMin +
                      extraRideMin +
                      est.minutes;
                  if (r1OnlyMin <= optEff + 3) {
                    r1ReachesNearDest = true;
                    break;
                  }
                }
              }
              if (r1ReachesNearDest) continue;
            }
          }
        }
      }

      // 3. Prune non-MTR transfers strictly Pareto-dominated by any direct non-MTR route.
      final isNonMtrTransfer =
          transitLegs.every((l) => l.mode != TransportMode.mtr);
      if (isNonMtrTransfer && directNonMtr.isNotEmpty) {
        final optWalk = opt.legs.fold<int>(0, (s, l) => s + (l.walkMeters ?? 0));
        bool dominatedByDirect = false;
        for (final d in directNonMtr) {
          final dWalk = d.legs.fold<int>(0, (s, l) => s + (l.walkMeters ?? 0));
          final notCheaper =
              opt.discountedAdultFare >= d.discountedAdultFare - 0.05;
          final notFaster = opt.totalTimeMin >= d.totalTimeMin;
          final notLessWalk = optWalk >= dWalk - 100;
          if (notCheaper && notFaster && notLessWalk) {
            dominatedByDirect = true;
            break;
          }
        }
        if (dominatedByDirect) continue;
      }

      kept.add(opt);
    }
    return kept;
  }
}
