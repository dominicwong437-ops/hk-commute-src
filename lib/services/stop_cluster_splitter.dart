import 'dart:math';

import '../models/transit_models.dart';
import 'stop_merger.dart';
import 'transit_database.dart';

/// Configuration parameters for [StopClusterSplitter] (Rule R8).
class StopClusterSplitConfig {
  /// Minimum angular difference (degrees) between two sub-clusters' circular-mean
  /// bearings required to allow a split.
  final double dbearMinDeg;

  /// Minimum member-to-member distance (meters) between two sub-clusters
  /// required to allow a split.
  final double gapMinM;

  /// Minimum number of distinct `(opCode, routeNo, bound)` route endpoints
  /// within a cluster that protects it from being split (termini/interchanges).
  final int routeEndsProtect;

  /// Complete-linkage bearing threshold (degrees) for grouping stops into the
  /// same directional sub-cluster.
  final double groupLinkageDeg;

  /// Member `nameZh` pattern that protects a cluster from being split.
  RegExp get protectedNamePattern =>
      protectedNamePatternOverride ?? _defaultProtectedPattern;
  final RegExp? protectedNamePatternOverride;

  const StopClusterSplitConfig({
    this.dbearMinDeg = 120.0,
    this.gapMinM = 10.0,
    this.routeEndsProtect = 2,
    this.groupLinkageDeg = 90.0,
    this.protectedNamePatternOverride,
  });

  static final RegExp _defaultProtectedPattern = RegExp(
    r'總站|交匯處|轉車站|轉乘站|口岸|碼頭(?![東南西北]?[路道街])',
  );
}

class _StopRouteIndex {
  final List<DbStop> stopsRef;
  final List<DbRoute> routesRef;
  final int stopsLen;
  final int routesLen;
  final List<double?> bearings;
  final List<Set<String>?> routeEnds;

  const _StopRouteIndex({
    required this.stopsRef,
    required this.routesRef,
    required this.stopsLen,
    required this.routesLen,
    required this.bearings,
    required this.routeEnds,
  });

  bool matches(List<DbStop> stops, List<DbRoute> routes) =>
      identical(stopsRef, stops) &&
      identical(routesRef, routes) &&
      stopsLen == stops.length &&
      routesLen == routes.length;
}

/// Splits [StopCluster]s produced by [StopMerger.buildClusters] into directional
/// sub-clusters when members serve opposite/divergent directions across a road
/// (Rule R8), while keeping termini, interchanges, and narrow/ambiguous pairs whole.
class StopClusterSplitter {
  final StopClusterSplitConfig config;
  _StopRouteIndex? _cachedIndex;

  StopClusterSplitter({this.config = const StopClusterSplitConfig()});

  /// Clears the cached route-derived bearing and terminus index.
  void clearCache() {
    _cachedIndex = null;
  }

  /// Splits each eligible [StopCluster] in [clusters] using route-derived
  /// bearings and terminus counts from [db].
  ///
  /// Preserves input cluster ordering when [stopDistancesM] is omitted; when
  /// [stopDistancesM] is provided, each split sub-cluster gets the minimum
  /// member distance and the returned list is stably re-sorted by `minDistM`
  /// ascending.
  List<StopCluster> split(
    List<StopCluster> clusters, {
    required TransitDatabase db,
    Map<int, double>? stopDistancesM,
  }) {
    return splitWithData(
      clusters,
      stops: db.stops,
      routes: db.routes,
      stopDistancesM: stopDistancesM,
    );
  }

  /// Pure-data variant of [split] operating directly on [stops] and [routes].
  List<StopCluster> splitWithData(
    List<StopCluster> clusters, {
    required List<DbStop> stops,
    required List<DbRoute> routes,
    Map<int, double>? stopDistancesM,
  }) {
    if (clusters.isEmpty) return const [];
    final index = _getOrBuildIndex(stops, routes);
    final result = <StopCluster>[];
    bool anySplit = false;
    for (final cluster in clusters) {
      final pieces = _splitSingleCluster(
        cluster,
        index,
        stopDistancesM: stopDistancesM,
      );
      if (pieces.length > 1) anySplit = true;
      result.addAll(pieces);
    }
    if (anySplit && stopDistancesM != null) {
      final indexed = <(int, StopCluster)>[
        for (int i = 0; i < result.length; i++) (i, result[i]),
      ];
      indexed.sort((a, b) {
        final cmp = a.$2.minDistM.compareTo(b.$2.minDistM);
        return cmp != 0 ? cmp : a.$1.compareTo(b.$1);
      });
      return [for (final e in indexed) e.$2];
    }
    return result;
  }

  _StopRouteIndex _getOrBuildIndex(List<DbStop> stops, List<DbRoute> routes) {
    final cached = _cachedIndex;
    if (cached != null && cached.matches(stops, routes)) {
      return cached;
    }
    final built = _buildIndex(stops, routes);
    _cachedIndex = built;
    return built;
  }

  static _StopRouteIndex _buildIndex(List<DbStop> stops, List<DbRoute> routes) {
    final n = stops.length;
    final sinSums = List<double>.filled(n, 0.0);
    final cosSums = List<double>.filled(n, 0.0);
    final firstBearings = List<double?>.filled(n, null);
    final counts = List<int>.filled(n, 0);
    final routeEnds = List<Set<String>?>.filled(n, null);

    for (final r in routes) {
      final slist = r.stopIndices;
      if (slist.isEmpty) continue;

      final routeKey = '${r.opCode}|${r.routeNo}|${r.bound}';
      final firstIdx = slist.first;
      if (firstIdx >= 0 && firstIdx < n) {
        (routeEnds[firstIdx] ??= <String>{}).add(routeKey);
      }
      final lastIdx = slist.last;
      if (lastIdx >= 0 && lastIdx < n) {
        (routeEnds[lastIdx] ??= <String>{}).add(routeKey);
      }

      if (slist.length < 2) continue;
      for (int pos = 0; pos < slist.length; pos++) {
        final idx = slist[pos];
        if (idx < 0 || idx >= n) continue;

        final aIdx = pos < slist.length - 1 ? idx : slist[pos - 1];
        final bIdx = pos < slist.length - 1 ? slist[pos + 1] : idx;
        if (aIdx < 0 || aIdx >= n || bIdx < 0 || bIdx >= n) continue;

        final sA = stops[aIdx];
        final sB = stops[bIdx];
        if (sA.lat == sB.lat && sA.lng == sB.lng) continue;

        final bDeg = _forwardBearingDeg(sA.lat, sA.lng, sB.lat, sB.lng);
        final bRad = bDeg * pi / 180.0;
        sinSums[idx] += sin(bRad);
        cosSums[idx] += cos(bRad);
        firstBearings[idx] ??= bDeg;
        counts[idx]++;
      }
    }

    final bearings = List<double?>.filled(n, null);
    for (int i = 0; i < n; i++) {
      if (counts[i] == 0) continue;
      final sx = cosSums[i];
      final sy = sinSums[i];
      if (sx.abs() < 1e-12 && sy.abs() < 1e-12) {
        bearings[i] = firstBearings[i];
      } else {
        var deg = atan2(sy, sx) * 180.0 / pi;
        if (deg < 0) deg += 360.0;
        bearings[i] = deg;
      }
    }

    return _StopRouteIndex(
      stopsRef: stops,
      routesRef: routes,
      stopsLen: n,
      routesLen: routes.length,
      bearings: bearings,
      routeEnds: routeEnds,
    );
  }

  List<StopCluster> _splitSingleCluster(
    StopCluster cluster,
    _StopRouteIndex index, {
    Map<int, double>? stopDistancesM,
  }) {
    final members = cluster.stops;
    if (members.length <= 1) return [cluster];

    // Keyword protection
    for (final s in members) {
      if (config.protectedNamePattern.hasMatch(s.nameZh)) {
        return [cluster];
      }
    }

    // route_ends protection
    final unionEnds = <String>{};
    for (final s in members) {
      if (s.idx >= 0 && s.idx < index.routeEnds.length) {
        final ends = index.routeEnds[s.idx];
        if (ends != null) {
          unionEnds.addAll(ends);
          if (unionEnds.length >= config.routeEndsProtect) {
            return [cluster];
          }
        }
      }
    }

    // Partition into bearing-known and null-bearing stops
    final nonNull = <({int origPos, DbStop stop, double bearing})>[];
    final nulls = <({int origPos, DbStop stop})>[];
    for (int i = 0; i < members.length; i++) {
      final s = members[i];
      final b = (s.idx >= 0 && s.idx < index.bearings.length)
          ? index.bearings[s.idx]
          : null;
      if (b != null) {
        nonNull.add((origPos: i, stop: s, bearing: b));
      } else {
        nulls.add((origPos: i, stop: s));
      }
    }

    if (nonNull.isEmpty) return [cluster];

    // Complete-linkage grouping by bearing
    final groups = <List<({int origPos, DbStop stop, double? bearing})>>[];
    for (final item in nonNull) {
      bool placed = false;
      for (final g in groups) {
        final fitsAll = g.every(
          (m) => _bearingDiffDeg(item.bearing, m.bearing!) <= config.groupLinkageDeg,
        );
        if (fitsAll) {
          g.add((origPos: item.origPos, stop: item.stop, bearing: item.bearing));
          placed = true;
          break;
        }
      }
      if (!placed) {
        groups.add([
          (origPos: item.origPos, stop: item.stop, bearing: item.bearing),
        ]);
      }
    }

    if (groups.length <= 1) return [cluster];
    // Analytically, 3+ angles on a circle can only all be >= 120 deg apart at
    // exact 120/120/120 deg, so any 3+-group cluster is kept whole.
    if (groups.length >= 3) return [cluster];

    // Attach null-bearing stops to the nearest group by member distance
    for (final item in nulls) {
      int bestGi = 0;
      double bestDist = double.infinity;
      for (int gi = 0; gi < groups.length; gi++) {
        double minD = double.infinity;
        for (final m in groups[gi]) {
          final d = _haversineM(
            item.stop.lat,
            item.stop.lng,
            m.stop.lat,
            m.stop.lng,
          );
          if (d < minD) minD = d;
        }
        if (minD < bestDist) {
          bestDist = minD;
          bestGi = gi;
        }
      }
      groups[bestGi].add((origPos: item.origPos, stop: item.stop, bearing: null));
    }

    // Check every pair of groups for gap >= gapMinM and dbear >= dbearMinDeg
    final groupMeans = <double>[];
    for (final g in groups) {
      final bs = <double>[];
      for (final m in g) {
        if (m.bearing != null) bs.add(m.bearing!);
      }
      groupMeans.add(_circMeanDeg(bs) ?? 0.0);
    }

    for (int gi = 0; gi < groups.length; gi++) {
      for (int gj = gi + 1; gj < groups.length; gj++) {
        final dbear = _bearingDiffDeg(groupMeans[gi], groupMeans[gj]);
        if (dbear < config.dbearMinDeg) return [cluster];

        double minGap = double.infinity;
        for (final a in groups[gi]) {
          for (final b in groups[gj]) {
            final d = _haversineM(a.stop.lat, a.stop.lng, b.stop.lat, b.stop.lng);
            if (d < minGap) minGap = d;
          }
        }
        if (minGap < config.gapMinM) return [cluster];
      }
    }

    // Preserve original member order within each group and order groups by first member
    for (final g in groups) {
      g.sort((a, b) => a.origPos.compareTo(b.origPos));
    }
    groups.sort((a, b) => a.first.origPos.compareTo(b.first.origPos));

    return groups.map((g) {
      double avgLat = 0.0;
      double avgLng = 0.0;
      double? subMinDist;
      final subStops = <DbStop>[];
      for (final m in g) {
        avgLat += m.stop.lat;
        avgLng += m.stop.lng;
        subStops.add(m.stop);
        if (stopDistancesM != null) {
          final d = stopDistancesM[m.stop.idx];
          if (d != null && (subMinDist == null || d < subMinDist)) {
            subMinDist = d;
          }
        }
      }
      return StopCluster(
        lat: avgLat / subStops.length,
        lng: avgLng / subStops.length,
        stops: subStops,
        minDistM: subMinDist ?? cluster.minDistM,
      );
    }).toList();
  }

  static double _forwardBearingDeg(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    final p1 = lat1 * pi / 180.0;
    final p2 = lat2 * pi / 180.0;
    final dl = (lng2 - lng1) * pi / 180.0;
    final y = sin(dl) * cos(p2);
    final x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl);
    var deg = atan2(y, x) * 180.0 / pi;
    if (deg < 0) deg += 360.0;
    return deg;
  }

  static double _bearingDiffDeg(double b1, double b2) {
    final d = (b1 - b2).abs() % 360.0;
    return d > 180.0 ? 360.0 - d : d;
  }

  static double? _circMeanDeg(List<double> bearings) {
    if (bearings.isEmpty) return null;
    double sx = 0.0;
    double sy = 0.0;
    for (final b in bearings) {
      final rad = b * pi / 180.0;
      sx += cos(rad);
      sy += sin(rad);
    }
    if (sx.abs() < 1e-12 && sy.abs() < 1e-12) {
      return bearings.first;
    }
    var deg = atan2(sy, sx) * 180.0 / pi;
    if (deg < 0) deg += 360.0;
    return deg;
  }

  static double _haversineM(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const r = 6371000.0;
    final p1 = lat1 * pi / 180.0;
    final p2 = lat2 * pi / 180.0;
    final dp = (lat2 - lat1) * pi / 180.0;
    final dl = (lng2 - lng1) * pi / 180.0;
    final a = sin(dp / 2) * sin(dp / 2) +
        cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2);
    return 2.0 * r * atan2(sqrt(a), sqrt(1.0 - a));
  }
}
