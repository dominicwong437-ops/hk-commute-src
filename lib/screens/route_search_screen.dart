import '../services/place_names.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter/material.dart';
import '../l10n/app_strings.dart';
import '../models/transit_models.dart';
import '../services/app_prefs.dart';
import '../services/transit_database.dart';
import '../theme/app_tokens.dart';
import '../widgets/transport_mode_pattern.dart';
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
  final GlobalKey _lastTappedKey = GlobalKey();
  DbRoute? _lastTappedRoute;
  DbRoute? _selectedRoute;
  late RouteOperatorFilter _operatorFilter;
  List<DbRoute> _results = [];

  @override
  void initState() {
    super.initState();
    _operatorFilter = widget.initialOperatorFilter;
    if (widget.initialQuery != null) {
      _ctrl.text = widget.initialQuery!;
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
      _search();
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

    setState(() {
      _results = nextResults;
      if (_selectedRoute == null ||
          !nextResults.any((r) => r.idx == _selectedRoute!.idx)) {
        _selectedRoute = nextResults.isNotEmpty ? nextResults.first : null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final db = TransitDatabase.instance;
    final nowHk = TransitDatabase.nowHongKong();
    final t = AppTokens.of(context);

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
                            border: InputBorder.none,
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
                        final selected = _selectedRoute?.idx == r.idx;
                        final sep = r.isCircular ? '⟳' : '→';
                        final shortLabel =
                            '${_shortRouteTerminus(r.origZh)} $sep ${_shortRouteTerminus(r.destZh)}';
                        return InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () => setState(() => _selectedRoute = r),
                          child: Container(
                            height: 44,
                            padding:
                                const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              color: t.surface,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: selected ? t.ink : t.border,
                                width: selected ? 2 : 1,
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
                                Text(
                                  shortLabel,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: selected ? t.ink : t.muted,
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
          Expanded(
            child: _results.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            AppStrings.emptySearchRoutes,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: t.muted),
                          ),
                        ),
                      )
                    : ListView.separated(
                        controller: _scrollCtrl,
                        padding: EdgeInsets.only(
                          bottom: MediaQuery.paddingOf(context).bottom + 12,
                        ),
                        itemCount: _results.length,
                        separatorBuilder: (_, _) =>
                            Divider(height: 1, color: t.divider),
                        itemBuilder: (context, idx) {
                        final r = _results[idx];
                        final fullFare = r.fares.isNotEmpty ? r.fares.first : 0.0;
                        final running = db.isRouteOperating(r, nowHk);
                        final isFav = AppPrefs.instance.isRouteFavorite(r);

                        return ListTile(
                          key: r == _lastTappedRoute ? _lastTappedKey : null,
                          dense: true,
                          leading: TransportModeBadge(
                            mode: r.mode,
                            backgroundColor: r.badgeColor,
                            textColor: r.badgeTextColor,
                            width: 66,
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                            borderRadius: 7,
                            fontSize: 12,
                            text: shortBadgeLabel(r),
                          ),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  AppStrings.routeToDest(PlaceNames.instance.display(r.destZh)),
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (r.hasSectionFares)
                                Container(
                                  margin: const EdgeInsets.only(left: 4),
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF0284C7).withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: const Text(
                                    AppStrings.sectionFareBadge,
                                    style: TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF0369A1),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          subtitle: Row(
                            children: [
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  color: running ? const Color(0xFF059669) : Colors.grey,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  AppStrings.routeOriginSummary(
                                      PlaceNames.instance.display(r.origZh), r.serviceHoursRange, r.stopIndices.length),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ),
                            ],
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  if (fullFare > 0)
                                    Text(
                                      '\$${fullFare.toStringAsFixed(1)}',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13,
                                      ),
                                    )
                                  else
                                    Text(
                                      r.mode.label,
                                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                                    ),
                                  Text(
                                    AppStrings.approxMinutes(r.jtMin),
                                    style: const TextStyle(fontSize: 10, color: Colors.grey),
                                  ),
                                ],
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                tooltip: isFav
                                    ? AppStrings.removeFavorite
                                    : AppStrings.favoriteRoute,
                                icon: Icon(
                                  isFav ? Icons.star : Icons.star_border,
                                  size: 19,
                                  color: isFav ? Colors.amber.shade700 : Colors.grey,
                                ),
                                onPressed: () => AppPrefs.instance.toggleFavoriteRoute(r),
                              ),
                            ],
                          ),
                          onTap: () async {
                            final targetRoute = r;
                            final originalIdx = idx;
                            final savedOffset =
                                _scrollCtrl.hasClients ? _scrollCtrl.offset : 0.0;
                            setState(() => _lastTappedRoute = targetRoute);
                            await Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => RouteDetailScreen(
                                  route: r,
                                  userGpsLocation: widget.userGpsLocation,
                                  onPickPlaceForPlanner: widget.onPickPlaceForPlanner,
                                ),
                              ),
                            );
                            if (!mounted) return;
                            final targetIdx =
                                _results.indexWhere((e) => e == targetRoute);
                            if (targetIdx < 0 || !_scrollCtrl.hasClients) return;

                            void ensureTargetVisible() {
                              if (!mounted) return;
                              final ctx = _lastTappedKey.currentContext;
                              if (ctx != null) {
                                Scrollable.ensureVisible(
                                  ctx,
                                  alignment: 0.3,
                                  duration: const Duration(milliseconds: 220),
                                  curve: Curves.easeOut,
                                );
                              }
                            }

                            if (targetIdx == originalIdx) {
                              final maxExtent =
                                  _scrollCtrl.position.maxScrollExtent;
                              final clamped = savedOffset.clamp(0.0, maxExtent);
                              if ((_scrollCtrl.offset - clamped).abs() > 1.0) {
                                _scrollCtrl.jumpTo(clamped);
                              }
                              WidgetsBinding.instance
                                  .addPostFrameCallback((_) => ensureTargetVisible());
                            } else if (_lastTappedKey.currentContext != null) {
                              ensureTargetVisible();
                            } else {
                              final estItemHeight =
                                  (originalIdx > 0 && savedOffset > 0)
                                      ? (savedOffset / originalIdx).clamp(48.0, 96.0)
                                      : 60.0;
                              final maxExtent =
                                  _scrollCtrl.position.maxScrollExtent;
                              final roughOffset =
                                  (targetIdx * estItemHeight).clamp(0.0, maxExtent);
                              _scrollCtrl.jumpTo(roughOffset);
                              WidgetsBinding.instance
                                  .addPostFrameCallback((_) => ensureTargetVisible());
                            }
                          },
                        );
                      },
                    ),
          ),
        ],
      ),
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
