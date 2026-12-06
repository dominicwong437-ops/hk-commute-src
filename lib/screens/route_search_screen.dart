import '../services/place_names.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter/material.dart';
import '../l10n/app_strings.dart';
import '../models/transit_models.dart';
import '../services/app_prefs.dart';
import '../services/ferry_fare_service.dart';
import '../services/hk_gov_api.dart';
import '../services/location_service.dart';
import '../services/route_bbi_summary.dart';
import '../services/route_label.dart';
import '../services/transit_database.dart';
import '../theme/app_tokens.dart';
import '../widgets/ferry_timetable_section.dart';
import 'route_detail_screen.dart';

/// Single-select operator filter for [RouteSearchTab].
/// 龍運 (`TransportMode.lwb`) is included only under [all].
enum RouteOperatorFilter {
  all,
  kmb,
  ctb,
  nlb,
  gmb,
  mtr,
  tram,
  ferry,
}

extension RouteOperatorFilterX on RouteOperatorFilter {
  String get label {
    switch (this) {
      case RouteOperatorFilter.all:
        return '全部';
      case RouteOperatorFilter.kmb:
        return '九巴';
      case RouteOperatorFilter.ctb:
        return '城巴';
      case RouteOperatorFilter.nlb:
        return '嶼巴';
      case RouteOperatorFilter.gmb:
        return '專線小巴';
      case RouteOperatorFilter.mtr:
        return '港鐵';
      case RouteOperatorFilter.tram:
        return '電車';
      case RouteOperatorFilter.ferry:
        return '渡輪';
    }
  }

  Color? get swatchColor {
    switch (this) {
      case RouteOperatorFilter.all:
        return null;
      case RouteOperatorFilter.kmb:
        return OperatorColors.kmb;
      case RouteOperatorFilter.ctb:
        return OperatorColors.ctb;
      case RouteOperatorFilter.nlb:
        return OperatorColors.nlb;
      case RouteOperatorFilter.gmb:
        return OperatorColors.gmb;
      case RouteOperatorFilter.mtr:
        return OperatorColors.mtrBrand;
      case RouteOperatorFilter.tram:
        return OperatorColors.tram;
      case RouteOperatorFilter.ferry:
        return OperatorColors.ferry;
    }
  }

  bool matches(TransportMode mode) {
    switch (this) {
      case RouteOperatorFilter.all:
        return mode != TransportMode.walk;
      case RouteOperatorFilter.kmb:
        return mode == TransportMode.kmb || mode == TransportMode.kmbCtb;
      case RouteOperatorFilter.ctb:
        return mode == TransportMode.ctb || mode == TransportMode.kmbCtb;
      case RouteOperatorFilter.nlb:
        return mode == TransportMode.nlb;
      case RouteOperatorFilter.gmb:
        return mode == TransportMode.gmb;
      case RouteOperatorFilter.mtr:
        return mode == TransportMode.mtr ||
            mode == TransportMode.lrt ||
            mode == TransportMode.mtrBus;
      case RouteOperatorFilter.tram:
        return mode == TransportMode.tram;
      case RouteOperatorFilter.ferry:
        return mode == TransportMode.ferry || mode == TransportMode.starFerry;
    }
  }
}

Color _routeOperatorBg(DbRoute r) => RouteLabel.badgeSpec(r).backgroundColor;

Color _routeOperatorFg(DbRoute r) => RouteLabel.badgeSpec(r).foregroundColor;

class _RouteSearchEntry {
  final String key;
  final DbRoute primary;
  final DbRoute? opposite;
  final String? variantLabel;
  final String? natureTag;
  final double? nearestMeters;

  const _RouteSearchEntry({
    required this.key,
    required this.primary,
    this.opposite,
    this.variantLabel,
    this.natureTag,
    this.nearestMeters,
  });

  bool containsIdx(int idx) =>
      primary.idx == idx || opposite?.idx == idx;
}

class RouteSearchTab extends StatefulWidget {
  final LatLng? userGpsLocation;
  final void Function(TransitPlace place, bool isOrigin) onPickPlaceForPlanner;
  final String? initialQuery;
  final RouteOperatorFilter initialOperatorFilter;
  final List<DbRoute>? overrideRoutes;
  final List<DbStop>? overrideStops;
  final Map<int, Map<int, String>>? overrideKmbBbi;
  final Map<int, List<EtaEntry>>? overrideStopEtas;
  final int? overrideNearestStopPos;
  final int? overrideNearestWalkMin;
  final DateTime Function()? nowHkProvider;
  @visibleForTesting
  final List<DbRoute> Function(String query)? searchRoutesOverride;

  const RouteSearchTab({
    super.key,
    required this.userGpsLocation,
    required this.onPickPlaceForPlanner,
    this.initialQuery,
    this.initialOperatorFilter = RouteOperatorFilter.all,
    this.overrideRoutes,
    this.overrideStops,
    this.overrideKmbBbi,
    this.overrideStopEtas,
    this.overrideNearestStopPos,
    this.overrideNearestWalkMin,
    this.nowHkProvider,
    this.searchRoutesOverride,
  });

  @override
  State<RouteSearchTab> createState() => _RouteSearchTabState();
}

class _RouteSearchTabState extends State<RouteSearchTab> {
  final TextEditingController _ctrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _scrollCtrl = ScrollController();
  final ScrollController _resultsScrollCtrl = ScrollController();
  DbRoute? _selectedRoute;
  static const List<RouteOperatorFilter> _modeFilters = [
    RouteOperatorFilter.kmb,
    RouteOperatorFilter.ctb,
    RouteOperatorFilter.nlb,
    RouteOperatorFilter.gmb,
    RouteOperatorFilter.mtr,
    RouteOperatorFilter.tram,
    RouteOperatorFilter.ferry,
  ];
  late Set<RouteOperatorFilter> _selectedOperators;

  bool get _allOperatorsSelected =>
      _selectedOperators.length == _modeFilters.length;

  bool _matchesSelectedOperators(TransportMode mode) {
    if (_selectedOperators.isEmpty) return false;
    if (_allOperatorsSelected) return RouteOperatorFilter.all.matches(mode);
    return _selectedOperators.any((op) => op.matches(mode));
  }
  List<_RouteSearchEntry> _resultEntries = [];
  final Map<String, String> _preferredBoundByKey = {};

  Object? _cachedSourceRef;
  int _cachedSourceLen = -1;
  String? _cachedQueryText;
  List<DbRoute> _cachedAllQueryMatches = const [];
  final Map<int, List<DbRoute>> _cachedByOpMask = {};
  final Map<String, ({List<_RouteSearchEntry> entries, bool hiddenAll})>
      _cachedMergedResults = {};

  int _operatorMask() {
    if (_allOperatorsSelected) return -1;
    var mask = 0;
    for (final op in _selectedOperators) {
      mask |= 1 << op.index;
    }
    return mask;
  }

  void _invalidateSearchCaches() {
    _cachedSourceRef = null;
    _cachedSourceLen = -1;
    _cachedQueryText = null;
    _cachedAllQueryMatches = const [];
    _cachedByOpMask.clear();
    _cachedMergedResults.clear();
  }

  final Map<int, List<EtaEntry>> _stopEtas = {};
  final Set<int> _loadingEtaPos = {};
  final Set<int> _etaErrorPos = {};
  bool _refreshingEtas = false;
  int _etaRefreshGen = 0;
  bool _prewarmCancelled = false;
  int _prewarmGen = 0;

  @override
  void initState() {
    super.initState();
    _selectedOperators = widget.initialOperatorFilter == RouteOperatorFilter.all
        ? Set<RouteOperatorFilter>.from(_modeFilters)
        : {widget.initialOperatorFilter};
    if (widget.initialQuery != null) {
      _ctrl.text = widget.initialQuery!;
    }
    if (widget.overrideStopEtas != null) {
      _stopEtas.addAll(widget.overrideStopEtas!);
    }
    AppPrefs.instance.addListener(_onPrefsChanged);
    if (!FerryFareService.instance.isLoaded) {
      FerryFareService.instance.ensureLoaded().then((_) {
        if (mounted) _search();
      });
    }
    _search();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _prewarmOperators();
    });
  }

  @override
  void didUpdateWidget(covariant RouteSearchTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userGpsLocation != widget.userGpsLocation) {
      _search();
    }
  }

  @override
  void dispose() {
    _prewarmCancelled = true;
    _prewarmGen++;
    AppPrefs.instance.removeListener(_onPrefsChanged);
    _ctrl.dispose();
    _searchFocus.dispose();
    _scrollCtrl.dispose();
    _resultsScrollCtrl.dispose();
    super.dispose();
  }

  void _clearSearch() {
    _ctrl.clear();
    _searchFocus.requestFocus();
    setState(() {
      _resultEntries = [];
      _selectedRoute = null;
      _etaRefreshGen++;
      _refreshingEtas = false;
      _stopEtas.clear();
      _loadingEtaPos.clear();
      _etaErrorPos.clear();
    });
  }

  void _onPrefsChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  static bool _isOutboundBound(String bound) {
    final b = bound.trim().toUpperCase();
    return b == 'O' || b == 'UT' || b == 'UP';
  }

  DbRoute _resolveDirectionForEntry(_RouteSearchEntry entry) {
    final saved = _preferredBoundByKey[entry.key];
    if (saved != null) {
      if (entry.opposite != null &&
          entry.opposite!.bound.trim().toUpperCase() == saved) {
        return entry.opposite!;
      }
      if (entry.primary.bound.trim().toUpperCase() == saved) {
        return entry.primary;
      }
    }
    return entry.primary;
  }

  void _openEntry(_RouteSearchEntry entry) {
    _selectRoute(_resolveDirectionForEntry(entry));
  }

  void _toggleEntryDirection(_RouteSearchEntry entry) {
    final cur = _selectedRoute;
    if (cur == null) return;
    final DbRoute? target;
    if (entry.primary.idx == cur.idx) {
      target = entry.opposite;
    } else if (entry.opposite?.idx == cur.idx) {
      target = entry.primary;
    } else {
      target = null;
    }
    if (target == null) return;
    _preferredBoundByKey[entry.key] = target.bound.trim().toUpperCase();
    _selectRoute(target);
  }

  _RouteSearchEntry? _entryForRoute(DbRoute? r) {
    if (r == null) return null;
    for (final e in _resultEntries) {
      if (e.containsIdx(r.idx)) return e;
    }
    return null;
  }

  void _selectRoute(DbRoute r) {
    if (_selectedRoute?.idx == r.idx) return;
    setState(() {
      _selectedRoute = r;
      _etaRefreshGen++;
      _refreshingEtas = false;
      _stopEtas.clear();
      _loadingEtaPos.clear();
      _etaErrorPos.clear();
      if (widget.overrideStopEtas != null) {
        _stopEtas.addAll(widget.overrideStopEtas!);
      }
    });
  }

  Future<void> _refreshSelectedRouteEtas(
    DbRoute r,
    List<({int rawPos, DbStop stop})> displayStops,
  ) async {
    if (_refreshingEtas || displayStops.isEmpty) return;
    final gen = ++_etaRefreshGen;
    final db = TransitDatabase.instance;
    setState(() {
      _refreshingEtas = true;
      _etaErrorPos.clear();
      _loadingEtaPos
        ..clear()
        ..addAll(displayStops.map((e) => e.rawPos));
    });
    try {
      final res = await HkGovApi.fetchRouteAllStopsEtas(
        route: r,
        stops: displayStops,
        routeDisplayName: db.routeDisplayName(r),
        forceRefresh: true,
      );
      if (!mounted || gen != _etaRefreshGen || _selectedRoute?.idx != r.idx) {
        return;
      }
      setState(() {
        _stopEtas.addAll(res.etas);
        _etaErrorPos.addAll(res.errorPositions);
        _loadingEtaPos.clear();
        _refreshingEtas = false;
      });
    } catch (_) {
      if (!mounted || gen != _etaRefreshGen || _selectedRoute?.idx != r.idx) {
        return;
      }
      setState(() {
        for (final e in displayStops) {
          _etaErrorPos.add(e.rawPos);
        }
        _loadingEtaPos.clear();
        _refreshingEtas = false;
      });
    }
  }

  List<DbRoute> _filterOverrideRoutes(List<DbRoute> source, String query) {
    final q = query.trim().toLowerCase();
    final scored = <(DbRoute, int)>[];
    for (final r in source) {
      if (!_matchesSelectedOperators(r.mode)) continue;
      final rNo = r.routeNo.toLowerCase();
      final orig = r.origZh.toLowerCase();
      final dest = r.destZh.toLowerCase();
      if (q.isEmpty) {
        scored.add((r, r.serviceType == '1' ? 100 : 10));
        continue;
      }
      int score = 0;
      if (rNo == q) {
        score = 1000;
      } else if (rNo.startsWith(q)) {
        score = 600;
      } else if (rNo.contains(q)) {
        score = 350;
      } else if (orig.contains(q) || dest.contains(q)) {
        score = 200;
      }
      if (score > 0) {
        if (r.serviceType == '1') score += 40;
        scored.add((r, score));
      }
    }
    scored.sort((a, b) {
      if (b.$2 != a.$2) return b.$2.compareTo(a.$2);
      return a.$1.routeNo.compareTo(b.$1.routeNo);
    });
    return scored.map((e) => e.$1).toList();
  }

  static String _normStopOverlapKey(
    int opCode,
    int stopIdx,
    List<DbStop> allStops,
  ) {
    if (stopIdx < 0 || stopIdx >= allStops.length) return '#$stopIdx';
    var sid = allStops[stopIdx].stopId;
    if (sid.isEmpty) return '#$stopIdx';
    if (opCode == 8 && sid.startsWith('NLB_')) {
      sid = sid.substring(4);
    } else if (opCode == 6 && sid.startsWith('LR')) {
      final numPart = sid.substring(2);
      final parsed = int.tryParse(numPart);
      if (parsed != null) sid = 'LR$parsed';
    }
    return sid;
  }

  static Set<String> _routeStopSet(DbRoute r, List<DbStop> allStops) => {
        for (final sIdx in r.stopIndices)
          _normStopOverlapKey(r.opCode, sIdx, allStops),
      };

  static bool _sameTermini(DbRoute a, DbRoute b) {
    final aOrig = DbRoute.normalizeTerminusStem(
      PlaceNames.instance.display(a.origZh),
    );
    final aDest = DbRoute.normalizeTerminusStem(
      PlaceNames.instance.display(a.destZh),
    );
    final bOrig = DbRoute.normalizeTerminusStem(
      PlaceNames.instance.display(b.origZh),
    );
    final bDest = DbRoute.normalizeTerminusStem(
      PlaceNames.instance.display(b.destZh),
    );
    return aOrig == bOrig && aDest == bDest;
  }

  List<_RouteSearchEntry> _mergeDirectionEntries(
    Iterable<DbRoute> raw,
    TransitDatabase db,
  ) {
    final rawList = <DbRoute>[];
    final seenIdx = <int>{};
    for (final r in raw) {
      if (seenIdx.add(r.idx)) rawList.add(r);
    }
    if (rawList.isEmpty) return const [];

    final allStops = widget.overrideStops ?? db.stops;

    // 1. Merge same-direction near-identical variants:
    //    same (opCode, routeNo, bound, origStem, destStem) and >=90% stop overlap.
    final n = rawList.length;
    final parent = List<int>.generate(n, (i) => i);
    int find(int x) {
      while (parent[x] != x) {
        parent[x] = parent[parent[x]];
        x = parent[x];
      }
      return x;
    }

    final groupBuckets = <String, List<int>>{};
    for (var i = 0; i < n; i++) {
      final r = rawList[i];
      final gk = '${r.opCode}|${r.routeNo.trim().toUpperCase()}';
      (groupBuckets[gk] ??= <int>[]).add(i);
    }

    final dirKeys = List<String?>.filled(n, null);
    final stopSets = List<Set<String>?>.filled(n, null);
    String dirKeyFor(int idx) => dirKeys[idx] ??= () {
          final r = rawList[idx];
          return '${r.opCode}|${r.routeNo.trim().toUpperCase()}|${r.bound.trim().toUpperCase()}|'
              '${DbRoute.normalizeTerminusStem(PlaceNames.instance.display(r.origZh))}|'
              '${DbRoute.normalizeTerminusStem(PlaceNames.instance.display(r.destZh))}';
        }();
    Set<String> stopSetFor(int idx) =>
        stopSets[idx] ??= _routeStopSet(rawList[idx], allStops);

    for (final bucket in groupBuckets.values) {
      if (bucket.length < 2) continue;
      for (var bi = 0; bi < bucket.length; bi++) {
        final i = bucket[bi];
        final ri = rawList[i];
        final ki = dirKeyFor(i);
        final isFerry = ri.opCode == 9 || ri.opCode == 10;
        for (var bj = bi + 1; bj < bucket.length; bj++) {
          final j = bucket[bj];
          final rj = rawList[j];
          final kj = dirKeyFor(j);
          final bool sameStops;
          if (ki == kj) {
            final si = stopSetFor(i);
            final sj = stopSetFor(j);
            if (si.isEmpty && sj.isEmpty) {
              sameStops = true;
            } else if (si.isEmpty || sj.isEmpty) {
              sameStops = false;
            } else {
              final smaller = si.length <= sj.length ? si : sj;
              final larger = si.length <= sj.length ? sj : si;
              var inter = 0;
              for (final id in smaller) {
                if (larger.contains(id)) inter++;
              }
              sameStops = inter / larger.length >= 0.90 ||
                  (isFerry && smaller.length >= 2 && inter == smaller.length);
            }
          } else if (ri.isCircular &&
              rj.isCircular &&
              rj.opCode == ri.opCode &&
              ri.routeNo.trim().toUpperCase() ==
                  rj.routeNo.trim().toUpperCase()) {
            final si = stopSetFor(i);
            final sj = stopSetFor(j);
            sameStops = si.isNotEmpty &&
                si.length == sj.length &&
                si.containsAll(sj);
          } else if (isFerry &&
              rj.opCode == ri.opCode &&
              ri.routeNo.trim().toUpperCase() ==
                  rj.routeNo.trim().toUpperCase() &&
              ri.bound.trim().toUpperCase() == rj.bound.trim().toUpperCase()) {
            final si = stopSetFor(i);
            final sj = stopSetFor(j);
            if (si.isNotEmpty && sj.isNotEmpty) {
              final smaller = si.length <= sj.length ? si : sj;
              final larger = si.length <= sj.length ? sj : si;
              var inter = 0;
              for (final id in smaller) {
                if (larger.contains(id)) inter++;
              }
              sameStops = smaller.length >= 2 && inter == smaller.length;
            } else {
              sameStops = false;
            }
          } else {
            sameStops = false;
          }
          if (sameStops) {
            final pi = find(i);
            final pj = find(j);
            if (pi != pj) parent[pj] = pi;
          }
        }
      }
    }

    final clusterOrder = <int>[];
    final clusterMap = <int, List<int>>{};
    for (var i = 0; i < n; i++) {
      final root = find(i);
      final list = clusterMap.putIfAbsent(root, () {
        clusterOrder.add(root);
        return <int>[];
      });
      list.add(i);
    }

    final clusters = <List<DbRoute>>[];
    for (final root in clusterOrder) {
      final posList = clusterMap[root]!;
      posList.sort((a, b) {
        final ra = rawList[a];
        final rb = rawList[b];
        final sa = ra.serviceType == '1' ? 0 : 1;
        final sb = rb.serviceType == '1' ? 0 : 1;
        if (sa != sb) return sa.compareTo(sb);
        if (ra.opCode == 9 || ra.opCode == 10) {
          final aStale = ra.gtfsId.length >= 7 && ra.gtfsId.startsWith('70000')
              ? 1
              : 0;
          final bStale = rb.gtfsId.length >= 7 && rb.gtfsId.startsWith('70000')
              ? 1
              : 0;
          if (aStale != bStale) return aStale.compareTo(bStale);
        }
        return a.compareTo(b);
      });
      clusters.add([for (final pos in posList) rawList[pos]]);
    }

    final idxToCluster = <int, int>{};
    for (var ci = 0; ci < clusters.length; ci++) {
      for (final r in clusters[ci]) {
        idxToCluster[r.idx] = ci;
      }
    }

    // 2. Collapse O/I pairs using findOppositeRoute logic.
    final bool useDbOpposite = widget.overrideRoutes == null && db.isLoaded;
    Map<int, List<DbRoute>>? oppByOpCode;
    Map<String, List<DbRoute>>? oppByOpAndNo;
    if (!useDbOpposite) {
      oppByOpCode = <int, List<DbRoute>>{};
      oppByOpAndNo = <String, List<DbRoute>>{};
      for (final cand in rawList) {
        (oppByOpCode[cand.opCode] ??= <DbRoute>[]).add(cand);
        (oppByOpAndNo['${cand.opCode}|${cand.routeNo}'] ??= <DbRoute>[])
            .add(cand);
      }
    }
    DbRoute? resolveOpposite(DbRoute r) {
      if (r.isCircular) return null;
      if (useDbOpposite) {
        return db.findOppositeRoute(r);
      }
      final bucket = (r.mode == TransportMode.ferry ||
              r.mode == TransportMode.starFerry)
          ? (oppByOpCode![r.opCode] ?? const <DbRoute>[])
          : (oppByOpAndNo!['${r.opCode}|${r.routeNo}'] ?? const <DbRoute>[]);
      return TransitDatabase.findOppositeRouteIn(r, bucket);
    }

    final processed = List<bool>.filled(clusters.length, false);
    final owner = List<int>.generate(clusters.length, (i) => i);
    final resolvedPairs = <int, ({DbRoute primary, DbRoute? opposite})>{};
    final entryOrder = <int>[];

    for (var ci = 0; ci < clusters.length; ci++) {
      if (processed[ci]) continue;
      final mem = clusters[ci];
      final p = mem.first;
      DbRoute? matchedOpp;
      int? oppCi;
      var absorbed = false;

      for (final m in mem) {
        final opp = resolveOpposite(m);
        if (opp == null) continue;
        final candCi = idxToCluster[opp.idx];
        if (candCi == null || candCi == ci) continue;
        if (!processed[candCi]) {
          matchedOpp = opp;
          oppCi = candCi;
          break;
        } else {
          final ej = owner[candCi];
          final existing = resolvedPairs[ej];
          if (existing != null &&
              (_sameTermini(m, existing.primary) ||
                  (existing.opposite != null &&
                      _sameTermini(m, existing.opposite!)))) {
            processed[ci] = true;
            owner[ci] = ej;
            absorbed = true;
            break;
          }
        }
      }
      if (absorbed) continue;

      processed[ci] = true;
      if (oppCi != null && matchedOpp != null) {
        processed[oppCi] = true;
        owner[oppCi] = ci;
        if (!_isOutboundBound(p.bound) && _isOutboundBound(matchedOpp.bound)) {
          resolvedPairs[ci] = (primary: matchedOpp, opposite: p);
        } else {
          resolvedPairs[ci] = (primary: p, opposite: matchedOpp);
        }
      } else {
        final externalOpp = resolveOpposite(p);
        if (externalOpp != null &&
            !_isOutboundBound(p.bound) &&
            _isOutboundBound(externalOpp.bound) &&
            _matchesSelectedOperators(externalOpp.mode)) {
          resolvedPairs[ci] = (primary: externalOpp, opposite: p);
        } else {
          resolvedPairs[ci] = (primary: p, opposite: externalOpp);
        }
      }
      entryOrder.add(ci);
    }

    final opGroupCounts = <String, int>{};
    for (final ci in entryOrder) {
      final primary = resolvedPairs[ci]!.primary;
      final opGroup = '${primary.opCode}|${primary.routeNo.trim().toUpperCase()}';
      opGroupCounts[opGroup] = (opGroupCounts[opGroup] ?? 0) + 1;
    }

    final entries = <_RouteSearchEntry>[];
    for (final ci in entryOrder) {
      final pair = resolvedPairs[ci]!;
      final primary = pair.primary;
      final svc = primary.serviceType;
      final opGroup = '${primary.opCode}|${primary.routeNo.trim().toUpperCase()}';
      final hasVariants = (opGroupCounts[opGroup] ?? 0) > 1;
      final String? variantLabel;
      if (svc.isNotEmpty && svc != '1') {
        variantLabel = '特別班';
      } else if (hasVariants) {
        variantLabel = '${primary.stopIndices.length} 站';
      } else {
        variantLabel = null;
      }
      entries.add(_RouteSearchEntry(
        key: '$opGroup|${primary.idx}|${pair.opposite?.idx ?? -1}',
        primary: primary,
        opposite: pair.opposite,
        variantLabel: variantLabel,
        natureTag: RouteLabel.natureTag(primary),
      ));
    }

    final fix = widget.userGpsLocation ?? LocationService.cachedLatLng;
    if (fix != null && allStops.isNotEmpty) {
      double? nearestFor(DbRoute pr, DbRoute? opp) {
        double? best;
        void scan(DbRoute rt) {
          for (final sIdx in rt.stopIndices) {
            if (sIdx < 0 || sIdx >= allStops.length) continue;
            final st = allStops[sIdx];
            final d = TransitDatabase.distanceMeters(
              fix.latitude,
              fix.longitude,
              st.lat,
              st.lng,
            );
            if (best == null || d < best!) best = d;
          }
        }
        scan(pr);
        if (opp != null) scan(opp);
        return best;
      }

      final withDist = [
        for (var i = 0; i < entries.length; i++)
          (
            order: i,
            entry: _RouteSearchEntry(
              key: entries[i].key,
              primary: entries[i].primary,
              opposite: entries[i].opposite,
              variantLabel: entries[i].variantLabel,
              natureTag: entries[i].natureTag,
              nearestMeters: nearestFor(entries[i].primary, entries[i].opposite),
            ),
          ),
      ];
      withDist.sort((a, b) {
        final da = a.entry.nearestMeters ?? double.infinity;
        final dbDist = b.entry.nearestMeters ?? double.infinity;
        final cmp = da.compareTo(dbDist);
        return cmp != 0 ? cmp : a.order.compareTo(b.order);
      });
      return withDist.take(120).map((e) => e.entry).toList();
    }

    return entries.take(120).toList();
  }

  Future<void> _prewarmOperators() async {
    if (!mounted || _prewarmCancelled || _ctrl.text.isNotEmpty) return;
    final overrideRoutes = widget.overrideRoutes;
    final db = TransitDatabase.instance;
    if (overrideRoutes == null && !db.isLoaded) return;
    final gen = ++_prewarmGen;

    final fix = widget.userGpsLocation ?? LocationService.cachedLatLng;
    final gpsKey = fix == null
        ? 'nogps'
        : '${fix.latitude.toStringAsFixed(4)},${fix.longitude.toStringAsFixed(4)}';

    const order = [
      RouteOperatorFilter.kmb,
      RouteOperatorFilter.ctb,
      RouteOperatorFilter.gmb,
      RouteOperatorFilter.nlb,
      RouteOperatorFilter.mtr,
      RouteOperatorFilter.tram,
      RouteOperatorFilter.ferry,
    ];

    for (final op in order) {
      await Future<void>.microtask(() {});
      if (!mounted ||
          _prewarmCancelled ||
          gen != _prewarmGen ||
          _ctrl.text.isNotEmpty) {
        return;
      }
      if (_cachedQueryText != '') return;
      final opMask = 1 << op.index;
      final mergeCacheKey = '$opMask|$gpsKey';
      if (_cachedMergedResults.containsKey(mergeCacheKey)) continue;
      final matched = _cachedByOpMask.putIfAbsent(
        opMask,
        () => _cachedAllQueryMatches
            .where((r) => op.matches(r.mode))
            .toList(),
      );
      final merged = _mergeDirectionEntries(matched, db);
      _cachedMergedResults[mergeCacheKey] = (
        entries: merged,
        hiddenAll: false,
      );
    }
  }

  void _search() {
    final overrideRoutes = widget.overrideRoutes;
    final db = TransitDatabase.instance;
    if (overrideRoutes == null && !db.isLoaded) return;

    final sourceRef = overrideRoutes ?? db.routes;
    final sourceLen = sourceRef.length;
    if (!identical(_cachedSourceRef, sourceRef) || _cachedSourceLen != sourceLen) {
      _invalidateSearchCaches();
      _cachedSourceRef = sourceRef;
      _cachedSourceLen = sourceLen;
    }

    final q = _ctrl.text;
    if (_cachedQueryText != q) {
      _cachedQueryText = q;
      _cachedByOpMask.clear();
      _cachedMergedResults.clear();
      if (overrideRoutes != null) {
        _cachedAllQueryMatches = _filterOverrideRoutes(overrideRoutes, q);
      } else if (widget.searchRoutesOverride != null) {
        _cachedAllQueryMatches = widget.searchRoutesOverride!(q);
      } else {
        final searchLimit = db.routes.isEmpty ? 240 : db.routes.length;
        _cachedAllQueryMatches = db.searchRoutes(
          q,
          modeFilter: null,
          limit: searchLimit,
        );
      }
    }

    final opMask = _operatorMask();
    final fix = widget.userGpsLocation ?? LocationService.cachedLatLng;
    final gpsKey = fix == null
        ? 'nogps'
        : '${fix.latitude.toStringAsFixed(4)},${fix.longitude.toStringAsFixed(4)}';
    final mergeCacheKey = '$opMask|$gpsKey';

    final cachedMerged = _cachedMergedResults[mergeCacheKey];
    final List<_RouteSearchEntry> nextEntries;
    if (cachedMerged != null) {
      nextEntries = cachedMerged.entries;
    } else if (_selectedOperators.isEmpty) {
      nextEntries = const [];
      _cachedMergedResults[mergeCacheKey] = (
        entries: nextEntries,
        hiddenAll: false,
      );
    } else {
      final matchedBeforeService = _cachedByOpMask.putIfAbsent(opMask, () {
        if (_allOperatorsSelected) {
          return _cachedAllQueryMatches
              .where((r) => RouteOperatorFilter.all.matches(r.mode))
              .toList();
        }
        return _cachedAllQueryMatches
            .where((r) => _matchesSelectedOperators(r.mode))
            .toList();
      });

      nextEntries = _mergeDirectionEntries(matchedBeforeService, db);
      _cachedMergedResults[mergeCacheKey] = (
        entries: nextEntries,
        hiddenAll: false,
      );
    }

    final nextSelected = nextEntries.length == 1
        ? _resolveDirectionForEntry(nextEntries.single)
        : null;

    setState(() {
      _resultEntries = nextEntries;
      if (_selectedRoute?.idx != nextSelected?.idx) {
        _selectedRoute = nextSelected;
        _etaRefreshGen++;
        _refreshingEtas = false;
        _stopEtas.clear();
        _loadingEtaPos.clear();
        _etaErrorPos.clear();
        if (widget.overrideStopEtas != null) {
          _stopEtas.addAll(widget.overrideStopEtas!);
        }
      }
    });
  }

  List<RouteBbiGroup> _resolveBbiGroups(DbRoute r) {
    final db = TransitDatabase.instance;
    return resolveRouteBbiGroups(
      r,
      kmbBbi: widget.overrideKmbBbi ?? db.kmbBbi,
      routes: widget.overrideRoutes ?? db.routes,
      allowEngineFallback: widget.overrideKmbBbi == null,
    );
  }

  (int? displayIdx, int? walkMin) _findNearestStop(
    List<({int rawPos, DbStop stop})> displayStops,
  ) {
    if (widget.overrideNearestStopPos != null) {
      final idx = widget.overrideNearestStopPos!;
      if (idx >= 0 && idx < displayStops.length) {
        return (idx, widget.overrideNearestWalkMin ?? 3);
      }
    }
    final gps = widget.userGpsLocation;
    if (gps == null || displayStops.isEmpty) return (null, null);
    int? bestIdx;
    double bestDist = double.infinity;
    for (int i = 0; i < displayStops.length; i++) {
      final s = displayStops[i].stop;
      final d = TransitDatabase.distanceMeters(
        gps.latitude,
        gps.longitude,
        s.lat,
        s.lng,
      );
      if (d < bestDist) {
        bestDist = d;
        bestIdx = i;
      }
    }
    if (bestIdx == null || bestDist > 2000) return (null, null);
    final walkMin =
        (bestDist / (75 * AppPrefs.instance.walkSpeedMultiplier))
            .clamp(1, 30)
            .round();
    return (bestIdx, walkMin);
  }

  @override
  Widget build(BuildContext context) {
    final db = TransitDatabase.instance;
    final t = AppTokens.of(context);
    final selected = _selectedRoute;
    final selectedEntry = _entryForRoute(selected);
    final allStops = widget.overrideStops ?? db.stops;
    final displayStops = selected != null
        ? RouteDetailScreen.collapseConsecutiveStops(selected, allStops)
        : const <({int rawPos, DbStop stop})>[];
    final (nearestDisplayIdx, nearestWalkMin) = _findNearestStop(displayStops);
    final bbiGroups =
        selected != null ? _resolveBbiGroups(selected) : const <RouteBbiGroup>[];

    return Material(
      color: t.canvas,
      child: Column(
        children: [
          Container(
            decoration: BoxDecoration(
              color: t.surface,
              border: Border(
                bottom: BorderSide(color: t.border, width: 1),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  height: 48,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: t.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: t.ink, width: 1.5),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.search, size: 20, color: t.ink),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _ctrl,
                          focusNode: _searchFocus,
                          onChanged: (_) {
                            _prewarmCancelled = true;
                            _prewarmGen++;
                            _search();
                          },
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                            color: t.ink,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            contentPadding: EdgeInsets.zero,
                            hintText: AppStrings.routeSearchHint,
                            hintStyle: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w400,
                              color: t.muted,
                            ),
                          ),
                        ),
                      ),
                      if (_ctrl.text.isNotEmpty) ...[
                        const SizedBox(width: 4),
                        IconButton(
                          tooltip: '清除搜尋',
                          icon: Icon(Icons.close, size: 18, color: t.muted),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                          onPressed: _clearSearch,
                        ),
                      ],
                      const SizedBox(width: 8),
                      Text(
                        '${_resultEntries.length} 條結果',
                        style: TextStyle(
                          fontSize: 13,
                          color: t.muted,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _OperatorFilterChip(
                      label: RouteOperatorFilter.all.label,
                      swatchColor: RouteOperatorFilter.all.swatchColor,
                      selected: _allOperatorsSelected,
                      tokens: t,
                      onTap: () {
                        _prewarmCancelled = true;
                        _prewarmGen++;
                        setState(() {
                          if (_allOperatorsSelected) {
                            _selectedOperators.clear();
                          } else {
                            _selectedOperators =
                                Set<RouteOperatorFilter>.from(_modeFilters);
                          }
                        });
                        _search();
                      },
                    ),
                    for (final op in _modeFilters)
                      _OperatorFilterChip(
                        label: op.label,
                        swatchColor: op.swatchColor,
                        selected: _selectedOperators.contains(op),
                        tokens: t,
                        onTap: () {
                          _prewarmCancelled = true;
                          _prewarmGen++;
                          setState(() {
                            if (_selectedOperators.contains(op)) {
                              _selectedOperators.remove(op);
                            } else {
                              _selectedOperators.add(op);
                            }
                          });
                          _search();
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (selected == null && _resultEntries.isEmpty)
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    AppStrings.emptySearchRoutes,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: t.muted),
                  ),
                ),
              ),
            )
          else if (selected == null)
            Expanded(
              child: _buildVerticalResultsList(t),
            )
          else ...[
            _buildSelectedRouteHeader(context, selected, displayStops, t),
            FerryTimetableSection(
              route: selected,
              nowHk: widget.nowHkProvider?.call() ??
                  TransitDatabase.nowHongKong(),
              holidays: TransitDatabase.instance.holidays,
            ),
            if (bbiGroups.isNotEmpty)
              _buildBbiBar(context, selected, bbiGroups, t),
            _buildEtaSubBar(selectedEntry, selected, displayStops, t),
            Expanded(
              child: _buildStopList(
                context,
                selected,
                displayStops,
                nearestDisplayIdx,
                nearestWalkMin,
                t,
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _openRouteDetailBbi(BuildContext context, DbRoute r) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RouteDetailScreen(
          route: r,
          userGpsLocation: widget.userGpsLocation,
          onPickPlaceForPlanner: widget.onPickPlaceForPlanner,
          initialExpandBbi: true,
        ),
      ),
    );
  }

  Widget _buildBbiBar(
    BuildContext context,
    DbRoute r,
    List<RouteBbiGroup> groups,
    AppPaletteTokens t,
  ) {
    final totalCount = countDistinctBbiRoutes(groups);
    return Container(
      decoration: BoxDecoration(
        color: t.positiveBg,
        border: Border(
          bottom: BorderSide(
            color: t.positive.withValues(alpha: 0.28),
            width: 1,
          ),
        ),
      ),
      child: InkWell(
        onTap: () => _openRouteDetailBbi(context, r),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.swap_horiz, size: 18, color: t.positive),
              const SizedBox(width: 10),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    text: '轉乘優惠',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: t.positive,
                    ),
                    children: [
                      TextSpan(
                        text: ' · 乘此線後轉 $totalCount 條路線有折扣',
                        style: const TextStyle(fontWeight: FontWeight.w400),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '查看',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: t.positive,
                ),
              ),
              Icon(
                Icons.chevron_right,
                size: 18,
                color: t.positive,
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _formatNearestStopDistance(double meters) {
    final m = meters.round();
    if (m >= 1000) {
      return '最近站 ${(m / 1000).toStringAsFixed(1)} 公里';
    }
    return '最近站 $m 米';
  }

  Widget _buildVerticalResultsList(AppPaletteTokens t) {
    return ListView.builder(
      key: const PageStorageKey<String>('route_search_results_list'),
      controller: _resultsScrollCtrl,
      padding: EdgeInsets.only(bottom: 110 + MediaQuery.paddingOf(context).bottom),
      itemCount: _resultEntries.length,
      itemBuilder: (context, i) {
        final entry = _resultEntries[i];
        final isLast = i == _resultEntries.length - 1;
        final r = entry.primary;
        final isFerry =
            r.mode == TransportMode.ferry || r.mode == TransportMode.starFerry;
        final badge = RouteLabel.badgeSpec(r);
        final termini = RouteLabel.shortRouteTermini(r, compactList: true);
        final origDisp = termini.shortOrig;
        final destDisp = termini.shortDest;
        final ferryDayNote = isFerry ? RouteLabel.routeDayNote(r) : null;
        final subtitleParts = <String>[
          if (entry.nearestMeters != null)
            _formatNearestStopDistance(entry.nearestMeters!),
          if (ferryDayNote != null) ferryDayNote,
        ];
        Widget buildTagChip(String label) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: t.segmentBg,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: t.border, width: 1),
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: t.muted,
                ),
              ),
            );
        return DecoratedBox(
          key: ValueKey<String>(entry.key),
          decoration: BoxDecoration(
            border: isLast
                ? null
                : Border(bottom: BorderSide(color: t.divider, width: 1)),
          ),
          child: Material(
            color: t.surface,
            child: InkWell(
              onTap: () => _openEntry(entry),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(
                  children: [
                    Container(
                      key: ValueKey('route_badge_${r.idx}'),
                    width: 68,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: badge.backgroundColor,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    alignment: Alignment.center,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: badge.icon != null
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  badge.icon,
                                  size: 13,
                                  color: badge.foregroundColor,
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  badge.text,
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                    color: badge.foregroundColor,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            )
                          : Text(
                              badge.text,
                              maxLines: 1,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w900,
                                color: badge.foregroundColor,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!badge.hasUsableNumber && !r.isCircular) ...[
                          Row(
                            children: [
                              Container(
                                width: 5,
                                height: 5,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: t.subtle,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  origDisp,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: t.muted,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 1),
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  '往 $destDisp',
                                  maxLines: isFerry ? 2 : 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    color: t.ink,
                                  ),
                                ),
                              ),
                              if (entry.variantLabel != null) ...[
                                const SizedBox(width: 6),
                                buildTagChip(entry.variantLabel!),
                              ],
                              if (entry.natureTag != null) ...[
                                const SizedBox(width: 6),
                                buildTagChip(entry.natureTag!),
                              ],
                            ],
                          ),
                        ] else
                          Row(
                            children: [
                              Flexible(
                                child: r.isCircular
                                    ? Text.rich(
                                        TextSpan(
                                          style: TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w600,
                                            color: t.ink,
                                          ),
                                          children: [
                                            TextSpan(text: origDisp),
                                            WidgetSpan(
                                              alignment:
                                                  PlaceholderAlignment.middle,
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 4,
                                                ),
                                                child: Icon(
                                                  Icons.loop,
                                                  size: 15,
                                                  color: t.ink,
                                                ),
                                              ),
                                            ),
                                            TextSpan(text: destDisp),
                                          ],
                                        ),
                                        maxLines: isFerry ? 2 : 1,
                                        overflow: TextOverflow.ellipsis,
                                      )
                                    : Text(
                                        '$origDisp → $destDisp',
                                        maxLines: isFerry ? 2 : 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                          color: t.ink,
                                        ),
                                      ),
                              ),
                              if (entry.variantLabel != null) ...[
                                const SizedBox(width: 6),
                                buildTagChip(entry.variantLabel!),
                              ],
                              if (entry.natureTag != null) ...[
                                const SizedBox(width: 6),
                                buildTagChip(entry.natureTag!),
                              ],
                            ],
                          ),
                        if (subtitleParts.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitleParts.join(' · '),
                            maxLines: isFerry ? 2 : 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: t.muted,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    r.mode.label,
                    style: TextStyle(fontSize: 13, color: t.muted),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right, size: 18, color: t.muted),
                ],
              ),
            ),
          ),
          ),
        );
      },
    );
  }

  String _compactHeaderStatus(
    DbRoute r,
    DateTime nowHk,
    Set<String> holidays,
  ) {
    String fmtMin(int min) {
      final m = ((min % 1440) + 1440) % 1440;
      final hh = (m ~/ 60).toString().padLeft(2, '0');
      final mm = (m % 60).toString().padLeft(2, '0');
      return '$hh:$mm';
    }

    if (!r.operatesOnDay(nowHk, holidays)) {
      return '今日無服務 · ${r.serviceHoursRange}';
    }
    if (FerryFareService.instance.isLoaded &&
        FerryFareService.instance.hasMultipleVesselTimetables(
          r.opCode,
          r.routeNo,
          r.bound,
          hkTime: nowHk,
        )) {
      return r.isOperatingAt(nowHk, holidays)
          ? '服務中 · ${r.serviceHoursRange}'
          : '現已收車 · ${r.serviceHoursRange}';
    }
    if (r.isOperatingAt(nowHk, holidays)) {
      if (r.hasExplicitDeparturesAt(nowHk, holidays)) {
        if (r.mode == TransportMode.ferry || r.mode == TransportMode.starFerry) {
          return '服務中 · ${r.explicitDeparturesSummary(nowHk, holidays)}';
        }
        final nextDep = r.nextDepartureMin(nowHk, holidays);
        return nextDep != null
            ? '服務中 · 下一班 ${fmtMin(nextDep)}'
            : '服務中 · 今日已無班次';
      }
      final hwText = r.headwayOrEstimatedDisplay(nowHk, holidays);
      return hwText.isNotEmpty
          ? '服務中 · $hwText'
          : '服務中 · ${r.serviceHoursRange}';
    }
    final curMin = nowHk.hour * 60 + nowHk.minute;
    final yyyymmdd =
        '${nowHk.year}${nowHk.month.toString().padLeft(2, "0")}${nowHk.day.toString().padLeft(2, "0")}';
    final dayBit = holidays.contains(yyyymmdd)
        ? 0
        : (nowHk.weekday == 7 ? 0 : nowHk.weekday);
    final hadEarlierToday = r.schedules.any((iv) =>
        iv.length >= 3 &&
        ((iv[0] as num).toInt() & (1 << dayBit)) != 0 &&
        (iv[1] as num).toInt() < curMin);
    if (hadEarlierToday) {
      final nextIv = r.realHeadwayInterval(nowHk, holidays);
      if (nextIv != null && !nextIv.isActiveNow) {
        return '暫停服務 · 下時段 ${fmtMin(nextIv.startMin)}–${fmtMin(nextIv.endMin)} 約 ${nextIv.headwayMin} 分鐘一班';
      }
    }
    return '現已收車 · ${r.serviceHoursRange}';
  }

  Widget _buildSelectedRouteHeader(
    BuildContext context,
    DbRoute r,
    List<({int rawPos, DbStop stop})> displayStops,
    AppPaletteTokens t,
  ) {
    final db = TransitDatabase.instance;
    final opBg = _routeOperatorBg(r);
    final opFg = _routeOperatorFg(r);
    final isFav = AppPrefs.instance.isRouteFavorite(r);
    final origDisp = PlaceNames.instance.display(r.origZh);
    final destDisp = PlaceNames.instance.display(r.destZh);
    final dirLabel = r.isCircular ? '循環線' : '往 $destDisp';
    final nowHk = widget.nowHkProvider?.call() ?? TransitDatabase.nowHongKong();
    final compactStatus = _compactHeaderStatus(r, nowHk, db.holidays);
    final dayNote = RouteLabel.routeDayNote(r);
    final badge = RouteLabel.badgeSpec(r);
    final routeLabel = badge.hasUsableNumber
        ? r.routeNo
        : (r.mode == TransportMode.mtr ? db.routeDisplayName(r) : badge.text);
    final isLongLabel = !badge.hasUsableNumber || routeLabel.length > 6;

    Widget buildTitleBlock() {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (r.isCircular)
            Text.rich(
              key: const ValueKey('route_search_header_title'),
              TextSpan(
                style: TextStyle(
                  fontSize: 15,
                  height: 1.25,
                  fontWeight: FontWeight.w700,
                  color: opFg,
                ),
                children: [
                  TextSpan(text: origDisp),
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: Icon(
                        Icons.loop,
                        size: 16,
                        color: opFg,
                      ),
                    ),
                  ),
                  TextSpan(text: destDisp),
                ],
              ),
              softWrap: true,
              maxLines: 2,
            )
          else
            Text(
              '$origDisp → $destDisp',
              key: const ValueKey('route_search_header_title'),
              softWrap: true,
              maxLines: 2,
              style: TextStyle(
                fontSize: 15,
                height: 1.25,
                fontWeight: FontWeight.w700,
                color: opFg,
              ),
            ),
          const SizedBox(height: 2),
          Text(
            '${RouteLabel.boatTypeLabel(r) ?? r.mode.label} · $dirLabel',
            softWrap: true,
            maxLines: 2,
            style: TextStyle(
              fontSize: 13,
              height: 1.25,
              color: opFg.withValues(alpha: 0.85),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            compactStatus,
            key: const ValueKey('route_search_header_status'),
            softWrap: true,
            maxLines: 3,
            style: TextStyle(
              fontSize: 12,
              height: 1.25,
              color: opFg.withValues(alpha: 0.8),
            ),
          ),
          if (dayNote != null && dayNote.isNotEmpty) ...[
            const SizedBox(height: 1),
            Text(
              dayNote,
              key: const ValueKey('route_search_header_day_note'),
              softWrap: true,
              maxLines: 2,
              style: TextStyle(
                fontSize: 12,
                height: 1.25,
                color: opFg.withValues(alpha: 0.8),
              ),
            ),
          ],
        ],
      );
    }

    Widget buildFavButton() {
      return Semantics(
        button: true,
        label: isFav ? AppStrings.removeFavorite : AppStrings.favoriteRoute,
        child: Tooltip(
          message: isFav ? AppStrings.removeFavorite : AppStrings.favoriteRoute,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => AppPrefs.instance.toggleFavoriteRoute(r),
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: opFg.withValues(alpha: 0.5),
                  width: 1,
                ),
              ),
              alignment: Alignment.center,
              child: Icon(
                isFav ? Icons.star : Icons.star_border,
                size: 20,
                color: opFg,
              ),
            ),
          ),
        ),
      );
    }

    return Material(
      color: opBg,
      child: InkWell(
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => RouteDetailScreen(
                route: r,
                userGpsLocation: widget.userGpsLocation,
                onPickPlaceForPlanner: widget.onPickPlaceForPlanner,
              ),
            ),
          );
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: isLongLabel
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (_resultEntries.length > 1) ...[
                          IconButton(
                            tooltip: '返回路線列表',
                            icon: Icon(Icons.arrow_back, size: 20, color: opFg),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 28,
                              minHeight: 36,
                            ),
                            onPressed: () =>
                                setState(() => _selectedRoute = null),
                          ),
                          const SizedBox(width: 4),
                        ],
                        Expanded(
                          child: Text(
                            routeLabel,
                            key: const ValueKey('route_search_header_badge'),
                            maxLines: 2,
                            softWrap: true,
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w900,
                              height: 1.15,
                              letterSpacing: -0.5,
                              color: opFg,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        buildFavButton(),
                      ],
                    ),
                    const SizedBox(height: 8),
                    buildTitleBlock(),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    if (_resultEntries.length > 1) ...[
                      IconButton(
                        tooltip: '返回路線列表',
                        icon: Icon(Icons.arrow_back, size: 20, color: opFg),
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 28, minHeight: 36),
                        onPressed: () => setState(() => _selectedRoute = null),
                      ),
                      const SizedBox(width: 4),
                    ],
                    ConstrainedBox(
                      key: const ValueKey('route_search_header_badge'),
                      constraints: const BoxConstraints(maxWidth: 88),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          routeLabel,
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: routeLabel.length > 4 ? 22 : 28,
                            fontWeight: FontWeight.w900,
                            height: 1.05,
                            letterSpacing: -0.5,
                            color: opFg,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: buildTitleBlock()),
                    const SizedBox(width: 10),
                    buildFavButton(),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildEtaSubBar(
    _RouteSearchEntry? selectedEntry,
    DbRoute r,
    List<({int rawPos, DbStop stop})> displayStops,
    AppPaletteTokens t,
  ) {
    final hasOpposite =
        selectedEntry != null && selectedEntry.opposite != null;
    return Container(
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(
          bottom: BorderSide(color: t.border, width: 1),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        children: [
          if (hasOpposite)
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    key: const ValueKey('route_search_direction_toggle'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _toggleEntryDirection(selectedEntry),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 44),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 8,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.swap_horiz, size: 18, color: t.brand),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                '切換方向',
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: t.ink,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            )
          else
            const Spacer(),
          const SizedBox(width: 8),
          Tooltip(
            message: '更新到站時間',
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _refreshingEtas
                  ? null
                  : () => _refreshSelectedRouteEtas(r, displayStops),
              child: Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: t.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: t.borderStrong, width: 1),
                ),
                alignment: Alignment.center,
                child: _refreshingEtas
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: t.ink,
                        ),
                      )
                    : Text(
                        '更新到站時間',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: t.ink,
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStopList(
    BuildContext context,
    DbRoute r,
    List<({int rawPos, DbStop stop})> displayStops,
    int? nearestDisplayIdx,
    int? nearestWalkMin,
    AppPaletteTokens t,
  ) {
    final opColor = _routeOperatorBg(r);
    return ListView.builder(
      key: const PageStorageKey<String>('route_search_stop_list'),
      controller: _scrollCtrl,
      padding: EdgeInsets.fromLTRB(
        16,
        4,
        16,
        110 + MediaQuery.paddingOf(context).bottom,
      ),
      itemCount: displayStops.length,
      itemBuilder: (context, i) {
        final entry = displayStops[i];
        final isFirst = i == 0;
        final isLast = i == displayStops.length - 1;
        final isNear = nearestDisplayIdx == i;
        final etas = _stopEtas[entry.rawPos];
        final isLoading = _loadingEtaPos.contains(entry.rawPos);
        final isError = _etaErrorPos.contains(entry.rawPos);

        return InkWell(
          onTap: () {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => RouteDetailScreen(
                  route: r,
                  userGpsLocation: widget.userGpsLocation,
                  onPickPlaceForPlanner: widget.onPickPlaceForPlanner,
                  initialStopId: entry.stop.stopId,
                ),
              ),
            );
          },
          child: Container(
            color: Colors.transparent,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 24,
                      child: Column(
                        children: [
                          Expanded(
                            child: Container(
                              width: 4,
                              color: isFirst ? Colors.transparent : opColor,
                            ),
                          ),
                          Container(
                            width: isNear ? 16 : 12,
                            height: isNear ? 16 : 12,
                            decoration: BoxDecoration(
                              color: t.surface,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: isNear ? t.brand : opColor,
                                width: isNear ? 4 : 3,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Container(
                              width: 4,
                              color: isLast ? Colors.transparent : opColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              PlaceNames.cleanFerryDisplay(entry.stop.nameZh),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: isNear ? 16 : 15,
                                fontWeight:
                                    isNear ? FontWeight.w900 : FontWeight.w500,
                                color: t.ink,
                              ),
                            ),
                            if (isNear && nearestWalkMin != null)
                              Text(
                                '最近你 · 步行 $nearestWalkMin 分',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: t.brand,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _buildStopEtaColumn(
                      isFirst: isFirst,
                      isNear: isNear,
                      isLoading: isLoading,
                      isError: isError,
                      etas: etas,
                      t: t,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildStopEtaColumn({
    required bool isFirst,
    required bool isNear,
    required bool isLoading,
    required bool isError,
    required List<EtaEntry>? etas,
    required AppPaletteTokens t,
  }) {
    if (isLoading) {
      return Center(
        child: Text(
          '載入中',
          style: TextStyle(fontSize: 13, color: t.muted),
        ),
      );
    }
    if (isError || (etas != null && etas.isEmpty)) {
      return Center(
        child: Text(
          '暫無班次',
          style: TextStyle(fontSize: 13, color: t.muted),
        ),
      );
    }
    if (etas == null) {
      return Center(
        child: Text(
          isFirst ? '總站' : '—',
          style: TextStyle(fontSize: 13, color: t.muted),
        ),
      );
    }

    final first = etas.first;
    final firstText = first.minutes <= 0 ? '即將到站' : '${first.minutes} 分';
    final nextTwo = etas.skip(1).take(2).map((e) => '${e.minutes}').join('・');

    final Widget firstBadge;
    if (isNear) {
      firstBadge = Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: t.brand,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          firstText,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w900,
            color: t.onBrand,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      );
    } else if (first.minutes <= 3) {
      firstBadge = Text(
        firstText,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w900,
          color: t.positive,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
    } else {
      firstBadge = Text(
        firstText,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: t.ink,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        firstBadge,
        if (nextTwo.isNotEmpty) ...[
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 52),
            child: Text(
              nextTwo,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 13,
                color: t.muted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _OperatorFilterChip extends StatelessWidget {
  const _OperatorFilterChip({
    required this.label,
    required this.swatchColor,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final String label;
  final Color? swatchColor;
  final bool selected;
  final AppPaletteTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(17),
      onTap: onTap,
      child: Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: selected ? tokens.ink : tokens.surface,
          borderRadius: BorderRadius.circular(17),
          border: Border.all(
            color: selected ? tokens.ink : tokens.borderStrong,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (swatchColor != null) ...[
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: swatchColor,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 6),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                color: selected ? tokens.surface : tokens.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
