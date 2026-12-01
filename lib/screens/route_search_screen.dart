import '../services/place_names.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter/material.dart';
import '../l10n/app_strings.dart';
import '../models/transit_models.dart';
import '../services/app_prefs.dart';
import '../services/bbi_rule_engine.dart';
import '../services/hk_gov_api.dart';
import '../services/location_service.dart';
import '../services/route_bbi_summary.dart';
import '../services/transit_database.dart';
import '../theme/app_tokens.dart';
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

Color _routeOperatorBg(DbRoute r) {
  switch (r.mode) {
    case TransportMode.kmb:
    case TransportMode.kmbCtb:
      return OperatorColors.kmb;
    case TransportMode.ctb:
      return OperatorColors.ctb;
    case TransportMode.lwb:
      return OperatorColors.lwb;
    case TransportMode.nlb:
      return OperatorColors.nlb;
    case TransportMode.gmb:
      return OperatorColors.gmb;
    case TransportMode.mtr:
      return AppTokens.mtrLineColor(r.routeNo);
    case TransportMode.lrt:
      return AppTokens.mtrLineColor('LRT');
    case TransportMode.mtrBus:
      return OperatorColors.mtrBrand;
    case TransportMode.tram:
      return OperatorColors.tram;
    case TransportMode.ferry:
    case TransportMode.starFerry:
      return OperatorColors.ferry;
    case TransportMode.walk:
      return OperatorColors.walkDash;
  }
}

Color _routeOperatorFg(DbRoute r) {
  switch (r.mode) {
    case TransportMode.kmb:
    case TransportMode.kmbCtb:
      return OperatorColors.onKmb;
    case TransportMode.ctb:
      return OperatorColors.onCtb;
    case TransportMode.lwb:
      return OperatorColors.onLwb;
    case TransportMode.nlb:
      return OperatorColors.onNlb;
    case TransportMode.gmb:
      return OperatorColors.onGmb;
    case TransportMode.mtr:
      return AppTokens.mtrLineOnColor(r.routeNo);
    case TransportMode.lrt:
      return AppTokens.mtrLineOnColor('LRT');
    case TransportMode.mtrBus:
      return OperatorColors.onMtrBrand;
    case TransportMode.tram:
      return OperatorColors.onTram;
    case TransportMode.ferry:
    case TransportMode.starFerry:
      return OperatorColors.onFerry;
    case TransportMode.walk:
      return const Color(0xFFFFFFFF);
  }
}

String _shortRouteTerminus(String raw) {
  var s = PlaceNames.instance.display(raw).trim();
  for (final suffix in const ['公共運輸交匯處', '巴士總站', '總站', '碼頭']) {
    if (s.endsWith(suffix) && s.length > suffix.length + 1) {
      s = s.substring(0, s.length - suffix.length);
    }
  }
  return s;
}

class _RouteSearchEntry {
  final String key;
  final DbRoute primary;
  final DbRoute? opposite;
  final String? variantLabel;
  final double? nearestMeters;

  const _RouteSearchEntry({
    required this.key,
    required this.primary,
    this.opposite,
    this.variantLabel,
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

  final Map<int, List<EtaEntry>> _stopEtas = {};
  final Set<int> _loadingEtaPos = {};
  final Set<int> _etaErrorPos = {};
  bool _refreshingEtas = false;
  bool _bbiExpanded = false;
  int _etaRefreshGen = 0;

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
    _search();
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
      _bbiExpanded = false;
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
      _bbiExpanded = false;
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

  static String _entryGroupKey(DbRoute r) {
    final opGroup = switch (r.mode) {
      TransportMode.kmb ||
      TransportMode.ctb ||
      TransportMode.kmbCtb =>
        'BUS',
      TransportMode.lwb => 'BUS_LWB',
      TransportMode.gmb => 'GMB_${r.opCode}',
      _ => 'OP_${r.opCode}',
    };
    final svc = r.serviceType.isEmpty ? '1' : r.serviceType;
    final orig = DbRoute.normalizeTerminusStem(
      PlaceNames.instance.display(r.origZh),
    );
    final dest = DbRoute.normalizeTerminusStem(
      PlaceNames.instance.display(r.destZh),
    );
    if (r.isCircular) {
      return '$opGroup|${r.routeNo.trim().toUpperCase()}|$svc|CIRC|$orig|$dest|${r.bound}';
    }
    final pair = [orig, dest]..sort();
    return '$opGroup|${r.routeNo.trim().toUpperCase()}|$svc|${pair[0]}|${pair[1]}';
  }

  List<_RouteSearchEntry> _mergeDirectionEntries(
    Iterable<DbRoute> raw,
    TransitDatabase db,
  ) {
    final expanded = <DbRoute>[];
    for (final d in TransitDatabase.dedupeRoutes(raw)) {
      expanded.add(d.primary);
      final pOrig = DbRoute.normalizeTerminusStem(
        PlaceNames.instance.display(d.primary.origZh),
      );
      for (final v in d.variants) {
        final vOrig = DbRoute.normalizeTerminusStem(
          PlaceNames.instance.display(v.origZh),
        );
        if (v.serviceType != d.primary.serviceType || vOrig != pOrig) {
          expanded.add(v);
        }
      }
    }

    final order = <String>[];
    final grouped = <String, List<DbRoute>>{};
    for (final r in expanded) {
      final k = _entryGroupKey(r);
      final list = grouped.putIfAbsent(k, () {
        order.add(k);
        return <DbRoute>[];
      });
      if (!list.any((e) => e.idx == r.idx)) {
        list.add(r);
      }
    }

    final entries = <_RouteSearchEntry>[];
    for (final k in order) {
      final group = grouped[k]!;
      DbRoute primary = group.first;
      DbRoute? opposite;
      if (group.length > 1) {
        final outIdx = group.indexWhere((r) => _isOutboundBound(r.bound));
        if (outIdx >= 0) {
          primary = group[outIdx];
          opposite = group.firstWhere(
            (r) => r.idx != primary.idx && r.bound != primary.bound,
            orElse: () => group[outIdx == 0 ? 1 : 0],
          );
        } else {
          opposite = group[1];
        }
      } else if (!primary.isCircular &&
          widget.overrideRoutes == null &&
          db.isLoaded) {
        final opp = db.findOppositeRoute(primary);
        if (opp != null && opp.serviceType == primary.serviceType) {
          if (!_isOutboundBound(primary.bound) && _isOutboundBound(opp.bound)) {
            opposite = primary;
            primary = opp;
          } else {
            opposite = opp;
          }
        }
      }

      final svc = primary.serviceType;
      final variantLabel = (svc.isNotEmpty && svc != '1') ? '特別班' : null;
      entries.add(_RouteSearchEntry(
        key: k,
        primary: primary,
        opposite: opposite,
        variantLabel: variantLabel,
      ));
    }

    final fix = widget.userGpsLocation ?? LocationService.cachedLatLng;
    final allStops = widget.overrideStops ?? db.stops;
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

  void _search() {
    final overrideRoutes = widget.overrideRoutes;
    final db = TransitDatabase.instance;
    if (overrideRoutes == null && !db.isLoaded) return;

    final Iterable<DbRoute> raw;
    if (_selectedOperators.isEmpty) {
      raw = const [];
    } else if (overrideRoutes != null) {
      raw = _filterOverrideRoutes(overrideRoutes, _ctrl.text);
    } else {
      final searchLimit = _allOperatorsSelected
          ? 240
          : (db.routes.isEmpty ? 240 : db.routes.length);
      raw = db
          .searchRoutes(
            _ctrl.text,
            modeFilter: null,
            limit: searchLimit,
          )
          .where((r) => _matchesSelectedOperators(r.mode));
    }

    final nextEntries = _mergeDirectionEntries(raw, db);
    final nextSelected = nextEntries.length == 1
        ? _resolveDirectionForEntry(nextEntries.single)
        : null;

    setState(() {
      _resultEntries = nextEntries;
      if (_selectedRoute?.idx != nextSelected?.idx) {
        _selectedRoute = nextSelected;
        _bbiExpanded = false;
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
    final bbiMap = widget.overrideKmbBbi ?? db.kmbBbi;
    final routes = widget.overrideRoutes ?? db.routes;
    final fromKmbMap = groupKmbBbiTargets(r.idx, bbiMap, routes);
    if (fromKmbMap.isNotEmpty) return fromKmbMap;
    if (widget.overrideKmbBbi != null) return const [];
    final engineItems = BbiRuleEngine.instance.getInterchangeInfoForRoute(r);
    return groupBbiDisplayItems(engineItems);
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
    final walkMin = (bestDist / 75).clamp(1, 30).round();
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
                          onChanged: (_) => _search(),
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
                        if (_allOperatorsSelected) {
                          _selectedOperators.clear();
                        } else {
                          _selectedOperators =
                              Set<RouteOperatorFilter>.from(_modeFilters);
                        }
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
                          if (_selectedOperators.contains(op)) {
                            _selectedOperators.remove(op);
                          } else {
                            _selectedOperators.add(op);
                          }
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
            if (selectedEntry != null && selectedEntry.opposite != null)
              _buildDirectionToggleBar(selectedEntry, selected, t),
            if (bbiGroups.isNotEmpty)
              _buildBbiBar(context, selected, bbiGroups, t),
            _buildEtaSubBar(selected, displayStops, t),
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

  (Color bg, Color fg) _modePlateColors(TransportMode mode, String routeNo) {
    switch (mode) {
      case TransportMode.kmb:
      case TransportMode.kmbCtb:
        return (OperatorColors.kmb, OperatorColors.onKmb);
      case TransportMode.ctb:
        return (OperatorColors.ctb, OperatorColors.onCtb);
      case TransportMode.lwb:
        return (OperatorColors.lwb, OperatorColors.onLwb);
      case TransportMode.nlb:
        return (OperatorColors.nlb, OperatorColors.onNlb);
      case TransportMode.gmb:
        return (OperatorColors.gmb, OperatorColors.onGmb);
      case TransportMode.mtr:
        return (AppTokens.mtrLineColor(routeNo), AppTokens.mtrLineOnColor(routeNo));
      case TransportMode.lrt:
        return (AppTokens.mtrLineColor('LRT'), AppTokens.mtrLineOnColor('LRT'));
      case TransportMode.mtrBus:
        return (OperatorColors.mtrBrand, OperatorColors.onMtrBrand);
      case TransportMode.tram:
        return (OperatorColors.tram, OperatorColors.onTram);
      case TransportMode.ferry:
      case TransportMode.starFerry:
        return (OperatorColors.ferry, OperatorColors.onFerry);
      case TransportMode.walk:
        return (OperatorColors.walkDash, const Color(0xFFFFFFFF));
    }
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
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
                  if (_bbiExpanded)
                    Text(
                      '收起',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: t.positive,
                      ),
                    )
                  else
                    InkWell(
                      borderRadius: BorderRadius.circular(4),
                      onTap: () => _openRouteDetailBbi(context, r),
                      child: Text(
                        '查看',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: t.positive,
                        ),
                      ),
                    ),
                  InkWell(
                    key: const Key('bbi_bar_expand_toggle'),
                    borderRadius: BorderRadius.circular(4),
                    onTap: () => setState(() => _bbiExpanded = !_bbiExpanded),
                    child: Icon(
                      _bbiExpanded ? Icons.expand_less : Icons.expand_more,
                      size: 18,
                      color: t.positive,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_bbiExpanded)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 180),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var gi = 0; gi < groups.length; gi++) ...[
                      if (gi > 0) const SizedBox(height: 10),
                      Text(
                        groups[gi].label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: t.positive,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (final target in groups[gi].targets.take(8))
                            Builder(
                              builder: (_) {
                                final (bg, fg) = _modePlateColors(
                                  target.mode,
                                  target.routeNo,
                                );
                                return Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: bg,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    target.routeNo,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w900,
                                      color: fg,
                                    ),
                                  ),
                                );
                              },
                            ),
                          if (groups[gi].targets.length > 8)
                            InkWell(
                              borderRadius: BorderRadius.circular(4),
                              onTap: () => _openRouteDetailBbi(context, r),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 3,
                                ),
                                child: Text(
                                  '等 ${groups[gi].targets.length - 8} 條',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: t.positive,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 10),
                    Text(
                      '須於指定時間內以同一張八達通轉乘',
                      style: TextStyle(
                        fontSize: 12,
                        color: t.positive,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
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
    final db = TransitDatabase.instance;
    return ListView.separated(
      key: const PageStorageKey<String>('route_search_results_list'),
      controller: _resultsScrollCtrl,
      padding: EdgeInsets.only(bottom: 110 + MediaQuery.paddingOf(context).bottom),
      itemCount: _resultEntries.length,
      separatorBuilder: (_, _) =>
          Divider(height: 1, thickness: 1, color: t.divider),
      itemBuilder: (context, i) {
        final entry = _resultEntries[i];
        final r = entry.primary;
        final routeLabel =
            r.mode == TransportMode.mtr ? db.routeDisplayName(r) : r.routeNo;
        final origDisp = PlaceNames.instance.display(r.origZh);
        final destDisp = PlaceNames.instance.display(r.destZh);
        return Material(
          color: t.surface,
          child: InkWell(
            onTap: () => _openEntry(entry),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Container(
                    constraints: const BoxConstraints(minWidth: 52),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: _routeOperatorBg(r),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      routeLabel,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                        color: _routeOperatorFg(r),
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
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
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    )
                                  : Text(
                                      '$origDisp → $destDisp',
                                      maxLines: 1,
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
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: t.segmentBg,
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(color: t.border, width: 1),
                                ),
                                child: Text(
                                  entry.variantLabel!,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: t.muted,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (entry.nearestMeters != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            _formatNearestStopDistance(entry.nearestMeters!),
                            maxLines: 1,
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
        );
      },
    );
  }

  Widget _buildDirectionToggleBar(
    _RouteSearchEntry entry,
    DbRoute current,
    AppPaletteTokens t,
  ) {
    final other = entry.primary.idx == current.idx
        ? entry.opposite!
        : entry.primary;
    final currDest = _shortRouteTerminus(current.destZh);
    final oppDest = _shortRouteTerminus(other.destZh);
    return Container(
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(bottom: BorderSide(color: t.border, width: 1)),
      ),
      child: InkWell(
        onTap: () => _toggleEntryDirection(entry),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.swap_horiz, size: 18, color: t.brand),
              const SizedBox(width: 8),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '往$currDest',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: t.ink,
                        ),
                      ),
                      TextSpan(
                        text: ' / 往$oppDest',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: t.muted,
                        ),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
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
    final nowHk = DateTime.now().toUtc().add(const Duration(hours: 8));
    final statusBanner = r.statusAndScheduleBanner(nowHk, db.holidays);
    final routeLabel =
        r.mode == TransportMode.mtr ? db.routeDisplayName(r) : r.routeNo;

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
          child: Row(
            children: [
              if (_resultEntries.length > 1) ...[
                IconButton(
                  tooltip: '返回路線列表',
                  icon: Icon(Icons.arrow_back, size: 20, color: opFg),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 36),
                  onPressed: () => setState(() => _selectedRoute = null),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                routeLabel,
                style: TextStyle(
                  fontSize: routeLabel.length > 4 ? 26 : 38,
                  fontWeight: FontWeight.w900,
                  height: 1.0,
                  letterSpacing: -1,
                  color: opFg,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (r.isCircular)
                      Text.rich(
                        TextSpan(
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: opFg,
                          ),
                          children: [
                            TextSpan(text: origDisp),
                            WidgetSpan(
                              alignment: PlaceholderAlignment.middle,
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 5),
                                child: Icon(
                                  Icons.loop,
                                  size: 17,
                                  color: opFg,
                                ),
                              ),
                            ),
                            TextSpan(text: destDisp),
                          ],
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      )
                    else
                      Text(
                        '$origDisp → $destDisp',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: opFg,
                        ),
                      ),
                    const SizedBox(height: 2),
                    Text(
                      '${r.mode.label} · $dirLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: opFg.withValues(alpha: 0.85),
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      statusBanner.isNotEmpty
                          ? '${displayStops.length} 站 · $statusBanner'
                          : '${displayStops.length} 站',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: opFg.withValues(alpha: 0.8),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Semantics(
                button: true,
                label: isFav
                    ? AppStrings.removeFavorite
                    : AppStrings.favoriteRoute,
                child: Tooltip(
                  message: isFav
                      ? AppStrings.removeFavorite
                      : AppStrings.favoriteRoute,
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
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEtaSubBar(
    DbRoute r,
    List<({int rawPos, DbStop stop})> displayStops,
    AppPaletteTokens t,
  ) {
    final subtitle = AppPrefs.instance.ecoDataSaver
        ? '到站時間 · 省流模式（手動更新全線）'
        : '到站時間 · 手動更新全線';
    return Container(
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(
          bottom: BorderSide(color: t.border, width: 1),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              subtitle,
              style: TextStyle(
                fontSize: 13,
                color: t.muted,
              ),
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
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
                              entry.stop.nameZh,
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
