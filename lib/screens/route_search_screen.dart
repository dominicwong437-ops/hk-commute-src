import '../services/place_names.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter/material.dart';
import '../l10n/app_strings.dart';
import '../models/transit_models.dart';
import '../services/app_prefs.dart';
import '../services/bbi_rule_engine.dart';
import '../services/hk_gov_api.dart';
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
  final ScrollController _scrollCtrl = ScrollController();
  DbRoute? _selectedRoute;
  late RouteOperatorFilter _operatorFilter;
  List<DbRoute> _results = [];

  final Map<int, List<EtaEntry>> _stopEtas = {};
  final Set<int> _loadingEtaPos = {};
  final Set<int> _etaErrorPos = {};
  bool _refreshingEtas = false;
  bool _bbiExpanded = false;

  @override
  void initState() {
    super.initState();
    _operatorFilter = widget.initialOperatorFilter;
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
  void dispose() {
    AppPrefs.instance.removeListener(_onPrefsChanged);
    _ctrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onPrefsChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _selectRoute(DbRoute r) {
    if (_selectedRoute?.idx == r.idx) return;
    setState(() {
      _selectedRoute = r;
      _bbiExpanded = false;
      _stopEtas.clear();
      _loadingEtaPos.clear();
      _etaErrorPos.clear();
      if (widget.overrideStopEtas != null) {
        _stopEtas.addAll(widget.overrideStopEtas!);
      }
    });
  }

  Future<void> _fetchEtaForPosition(DbRoute r, int rawPos) async {
    if (_loadingEtaPos.contains(rawPos)) return;
    final allStops = widget.overrideStops ?? TransitDatabase.instance.stops;
    if (rawPos < 0 || rawPos >= r.stopIndices.length) return;
    final sIdx = r.stopIndices[rawPos];
    if (sIdx < 0 || sIdx >= allStops.length) return;
    final s = allStops[sIdx];
    final db = TransitDatabase.instance;

    setState(() {
      _loadingEtaPos.add(rawPos);
      _etaErrorPos.remove(rawPos);
    });
    final leg = RouteLeg(
      mode: r.mode,
      routeIdx: r.idx,
      stopIdx: s.idx,
      routeNo: r.routeNo,
      routeDisplay: db.routeDisplayName(r),
      fromName: s.nameZh,
      toName: r.destZh,
      stopsCount: 1,
      durationMin: 1,
      adultFare: r.fareAtPosition(rawPos),
      note: '',
      stopId: s.stopId,
      bound: r.bound,
      serviceType: r.serviceType,
      gtfsId: r.gtfsId,
      mtrLine: r.mode == TransportMode.mtr ? r.routeNo : null,
      mtrFromSta: r.mode == TransportMode.mtr ? s.stopId : null,
    );
    try {
      final etas = await HkGovApi.fetchEtaForLeg(leg, forceRefresh: true);
      if (!mounted || _selectedRoute?.idx != r.idx) return;
      setState(() {
        _loadingEtaPos.remove(rawPos);
        _etaErrorPos.remove(rawPos);
        _stopEtas[rawPos] = etas;
      });
    } catch (_) {
      if (!mounted || _selectedRoute?.idx != r.idx) return;
      setState(() {
        _loadingEtaPos.remove(rawPos);
        _etaErrorPos.add(rawPos);
      });
    }
  }

  Future<void> _refreshSelectedRouteEtas(
    DbRoute r,
    List<({int rawPos, DbStop stop})> displayStops,
    int? nearestDisplayIdx,
  ) async {
    if (_refreshingEtas || displayStops.isEmpty) return;
    setState(() => _refreshingEtas = true);
    try {
      final targets = <int>{
        if (nearestDisplayIdx != null &&
            nearestDisplayIdx >= 0 &&
            nearestDisplayIdx < displayStops.length)
          displayStops[nearestDisplayIdx].rawPos,
        ..._stopEtas.keys,
      };
      if (targets.isEmpty) {
        for (final entry in displayStops.take(5)) {
          targets.add(entry.rawPos);
        }
      }
      await Future.wait(
        targets.take(8).map((pos) => _fetchEtaForPosition(r, pos)),
      );
    } finally {
      if (mounted) setState(() => _refreshingEtas = false);
    }
  }

  List<DbRoute> _filterOverrideRoutes(List<DbRoute> source, String query) {
    final q = query.trim().toLowerCase();
    final scored = <(DbRoute, int)>[];
    for (final r in source) {
      if (!_operatorFilter.matches(r.mode)) continue;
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

  void _search() {
    final overrideRoutes = widget.overrideRoutes;
    final db = TransitDatabase.instance;
    if (overrideRoutes == null && !db.isLoaded) return;

    final Iterable<DbRoute> raw;
    if (overrideRoutes != null) {
      raw = _filterOverrideRoutes(overrideRoutes, _ctrl.text);
    } else {
      final searchLimit = _operatorFilter == RouteOperatorFilter.all
          ? 240
          : (db.routes.isEmpty ? 240 : db.routes.length);
      raw = db
          .searchRoutes(
            _ctrl.text,
            modeFilter: null,
            limit: searchLimit,
          )
          .where((r) => _operatorFilter.matches(r.mode));
    }

    final nextResults = TransitDatabase.dedupeRoutes(raw)
        .map((e) => e.primary)
        .take(120)
        .toList();

    final prevSelectedIdx = _selectedRoute?.idx;
    final nextSelected = (prevSelectedIdx != null &&
            nextResults.any((r) => r.idx == prevSelectedIdx))
        ? nextResults.firstWhere((r) => r.idx == prevSelectedIdx)
        : (nextResults.isNotEmpty ? nextResults.first : null);

    setState(() {
      _results = nextResults;
      if (_selectedRoute?.idx != nextSelected?.idx) {
        _selectedRoute = nextSelected;
        _bbiExpanded = false;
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
                      const SizedBox(width: 8),
                      Text(
                        '${_results.length} 條結果',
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
                    for (final op in RouteOperatorFilter.values)
                      _OperatorFilterChip(
                        label: op.label,
                        swatchColor: op.swatchColor,
                        selected: _operatorFilter == op,
                        tokens: t,
                        onTap: () {
                          if (_operatorFilter == op) return;
                          _operatorFilter = op;
                          _search();
                        },
                      ),
                  ],
                ),
                if (_results.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 44,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _results.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, i) {
                        final r = _results[i];
                        final isSelected = selected?.idx == r.idx;
                        final origShort = _shortRouteTerminus(r.origZh);
                        final destShort = _shortRouteTerminus(r.destZh);
                        final textColor = isSelected ? t.ink : t.muted;
                        return InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () => _selectRoute(r),
                          child: Container(
                            height: 44,
                            padding:
                                const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              color: t.surface,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: isSelected ? t.ink : t.border,
                                width: isSelected ? 2 : 1,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _routeOperatorBg(r),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    r.mode == TransportMode.mtr
                                        ? db.routeDisplayName(r)
                                        : r.routeNo,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w900,
                                      color: _routeOperatorFg(r),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                if (r.isCircular) ...[
                                  Text(
                                    origShort,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: textColor,
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                    ),
                                    child: Icon(
                                      Icons.loop,
                                      size: 14,
                                      color: textColor,
                                    ),
                                  ),
                                  Text(
                                    destShort,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: textColor,
                                    ),
                                  ),
                                ] else
                                  Text(
                                    '$origShort → $destShort',
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: textColor,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (selected == null)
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
          else ...[
            _buildSelectedRouteHeader(context, selected, displayStops, t),
            if (bbiGroups.isNotEmpty) _buildBbiBar(bbiGroups, t),
            _buildEtaSubBar(selected, displayStops, nearestDisplayIdx, t),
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

  Widget _buildBbiBar(List<RouteBbiGroup> groups, AppPaletteTokens t) {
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
            onTap: () => setState(() => _bbiExpanded = !_bbiExpanded),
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
                    _bbiExpanded ? '收起' : '查看',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: t.positive,
                    ),
                  ),
                  Icon(
                    _bbiExpanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: t.positive,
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
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 3,
                              ),
                              child: Text(
                                '等 ${groups[gi].targets.length - 8} 條',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: t.positive,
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
    final fullFare = r.fares.isNotEmpty ? r.fares.first : 0.0;
    final origDisp = PlaceNames.instance.display(r.origZh);
    final destDisp = PlaceNames.instance.display(r.destZh);
    final dirLabel = r.isCircular ? '循環線' : '往 $destDisp';
    final farePart =
        fullFare > 0 ? ' · 全程 \$${fullFare.toStringAsFixed(1)}' : '';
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
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      )
                    else
                      Text(
                        '$origDisp → $destDisp',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: opFg,
                        ),
                      ),
                    const SizedBox(height: 2),
                    Text(
                      '${r.mode.label} · $dirLabel · ${displayStops.length} 站$farePart',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: opFg.withValues(alpha: 0.85),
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
    int? nearestDisplayIdx,
    AppPaletteTokens t,
  ) {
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
              '到站時間 · 每 60 秒更新',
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
                : () =>
                    _refreshSelectedRouteEtas(r, displayStops, nearestDisplayIdx),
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
                      '更新到站',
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
          onTap: () => _fetchEtaForPosition(r, entry.rawPos),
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
          isFirst ? '總站' : '查閱到站',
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
