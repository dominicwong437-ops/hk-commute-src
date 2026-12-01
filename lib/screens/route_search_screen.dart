import '../services/place_names.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter/material.dart';
import '../l10n/app_strings.dart';
import '../models/transit_models.dart';
import '../services/app_prefs.dart';
import '../services/transit_database.dart';
import '../widgets/transport_mode_pattern.dart';
import 'route_detail_screen.dart';

class RouteSearchTab extends StatefulWidget {
  final LatLng? userGpsLocation;
  final void Function(TransitPlace place, bool isOrigin) onPickPlaceForPlanner;

  const RouteSearchTab({
    super.key,
    required this.userGpsLocation,
    required this.onPickPlaceForPlanner,
  });

  @override
  State<RouteSearchTab> createState() => _RouteSearchTabState();
}

class _RouteSearchTabState extends State<RouteSearchTab> {
  final TextEditingController _ctrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final GlobalKey _lastTappedKey = GlobalKey();
  DbRoute? _lastTappedRoute;
  TransportMode? _modeFilter;
  bool _favoritesOnly = false;
  List<DbRoute> _results = [];

  @override
  void initState() {
    super.initState();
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

  void _search() {
    final db = TransitDatabase.instance;
    if (!db.isLoaded) return;
    setState(() {
      if (_favoritesOnly) {
        final favKeys =
            AppPrefs.instance.favoriteRoutes.map((e) => e.key).toSet();
        final q = _ctrl.text.trim().toLowerCase();
        // Legacy favorited MTR routes (opCode == 2) remain visible in Favorites without error.
        final matched = db.routes.where((r) {
          final k = '${r.opCode}|${r.routeNo}|${r.bound}|${r.serviceType}';
          if (!favKeys.contains(k)) return false;
          if (q.isEmpty) return true;
          return r.routeNo.toLowerCase().contains(q) ||
              r.origZh.toLowerCase().contains(q) ||
              r.destZh.toLowerCase().contains(q);
        });
        _results = TransitDatabase.dedupeRoutes(matched)
            .map((e) => e.primary)
            .toList();
      } else {
        final raw = db
            .searchRoutes(
              _ctrl.text,
              modeFilter: _modeFilter,
              limit: 240,
            )
            .where((r) => r.mode != TransportMode.mtr);
        _results = TransitDatabase.dedupeRoutes(raw)
            .map((e) => e.primary)
            .take(120)
            .toList();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final db = TransitDatabase.instance;
    final nowHk = TransitDatabase.nowHongKong();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: TextField(
            controller: _ctrl,
            onChanged: (_) => _search(),
            decoration: InputDecoration(
              hintText: AppStrings.routeSearchHint,
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _ctrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _ctrl.clear();
                        _search();
                      },
                    )
                  : null,
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ),
        ShaderMask(
          shaderCallback: (Rect bounds) {
            return const LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [Colors.white, Colors.white, Colors.transparent],
              stops: [0.0, 0.90, 1.0],
            ).createShader(bounds);
          },
          blendMode: BlendMode.dstIn,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(14, 4, 28, 4),
            child: Row(
              children: [
                FilterChip(
                  avatar: Icon(
                    Icons.star,
                    size: 15,
                    color: _favoritesOnly ? null : Colors.amber.shade700,
                  ),
                  label: Text(
                    AppStrings.favoritesChip(AppPrefs.instance.favoriteRoutes.length),
                    style: const TextStyle(fontSize: 12),
                  ),
                  selected: _favoritesOnly,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) {
                    _favoritesOnly = !_favoritesOnly;
                    if (_favoritesOnly) _modeFilter = null;
                    _search();
                  },
                ),
                const SizedBox(width: 6),
                FilterChip(
                  label: Text(
                    AppStrings.allRoutesChip(
                      TransitDatabase.dedupeRoutes(
                        db.routes.where(
                            (r) => r.mode != TransportMode.mtr),
                      ).length,
                    ),
                    style: const TextStyle(fontSize: 12),
                  ),
                  selected: !_favoritesOnly && _modeFilter == null,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) {
                    _favoritesOnly = false;
                    _modeFilter = null;
                    _search();
                  },
                ),
                const SizedBox(width: 6),
                for (final m in [
                  TransportMode.kmb,
                  TransportMode.ctb,
                  TransportMode.lwb,
                  TransportMode.gmb,
                  TransportMode.lrt,
                  TransportMode.mtrBus,
                  TransportMode.nlb,
                  TransportMode.starFerry,
                  TransportMode.ferry,
                  TransportMode.tram,
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      label: Text(
                        m.label,
                        style: const TextStyle(fontSize: 12),
                      ),
                      selected: !_favoritesOnly && _modeFilter == m,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) {
                        _favoritesOnly = false;
                        _modeFilter = m;
                        _search();
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _results.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          _favoritesOnly
                              ? AppStrings.emptyFavoriteRoutes
                              : AppStrings.emptySearchRoutes,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.grey),
                        ),
                      ),
                    )
                  : ListView.separated(
                      controller: _scrollCtrl,
                      padding: EdgeInsets.only(
                        bottom: MediaQuery.paddingOf(context).bottom + 12,
                      ),
                      itemCount: _results.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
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
    );
  }
}
