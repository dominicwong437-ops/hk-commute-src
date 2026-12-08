import '../services/place_names.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../data/mtr_fare_savers.dart';
import '../l10n/app_strings.dart';
import '../models/transit_models.dart';
import '../services/app_prefs.dart';
import '../services/hk_gov_api.dart';
import '../services/location_service.dart';
import '../services/map_marker_clusterer.dart';
import '../services/route_label.dart';
import '../services/stop_merger.dart';
import '../services/transit_database.dart';
import '../theme/app_tokens.dart';
import '../widgets/hk_map_tiles.dart';
import '../widgets/transport_mode_pattern.dart';
import 'route_detail_screen.dart';

/// Shifts [target] south so it renders at the center of the visible map area
/// above a bottom panel of [panelHeightPx] pixels at [zoom].
@visibleForTesting
LatLng offsetCenterForBottomPanel(
  LatLng target,
  double zoom,
  double panelHeightPx,
) {
  if (panelHeightPx <= 0) return target;
  final degPerPx = 360.0 / (256.0 * math.pow(2.0, zoom));
  final dLat = (panelHeightPx / 2.0) *
      degPerPx *
      math.cos(target.latitude * math.pi / 180.0);
  return LatLng(target.latitude - dLat, target.longitude);
}

class NearbyMapTab extends StatefulWidget {
  final LatLng initialCenter;
  final LatLng? userGpsLocation;
  final double searchRadiusMeters;
  final int initialBottomTab;
  final bool isVisible;
  final Duration etaPollInterval;
  final VoidCallback? onEtaPollTick;
  final ValueChanged<double> onRadiusChanged;
  final ValueChanged<LatLng> onUserGpsUpdated;
  final void Function(TransitPlace place, bool isOrigin) onPickPlaceForPlanner;

  const NearbyMapTab({
    super.key,
    required this.initialCenter,
    required this.userGpsLocation,
    required this.searchRadiusMeters,
    this.initialBottomTab = 0,
    this.isVisible = true,
    this.etaPollInterval = const Duration(seconds: 30),
    this.onEtaPollTick,
    required this.onRadiusChanged,
    required this.onUserGpsUpdated,
    required this.onPickPlaceForPlanner,
  });

  static String formatRoutePreview3Plus(List<String> routeLabels) {
    if (routeLabels.isEmpty) return '';
    if (routeLabels.length <= 3) return routeLabels.join('、');
    return '${routeLabels.take(3).join('、')} +${routeLabels.length - 3}';
  }

  static const int etaBatchSize = 8;

  /// Pure helper for batching cluster routes into chunks of [batchSize] (default 8).
  static List<T> selectEtaBatch<T>(
    List<T> all, {
    int startIndex = 0,
    int batchSize = etaBatchSize,
  }) {
    if (startIndex < 0 || startIndex >= all.length || batchSize <= 0) {
      return const [];
    }
    final end = (startIndex + batchSize).clamp(0, all.length);
    return all.sublist(startIndex, end);
  }

  @override
  State<NearbyMapTab> createState() => _NearbyMapTabState();
}

enum _MapPanelSnap { collapsed, half, full }

class _NearbyMapTabState extends State<NearbyMapTab>
    with WidgetsBindingObserver {
  static const MapMarkerConfig _markerConfig = MapMarkerConfig();

  final MapController _mapController = MapController();
  late LatLng _searchCenter;
  late LatLng _cameraCenter;
  double _currentZoom = 16.0;
  double _lastSearchZoom = 16.0;
  bool _showSearchThisArea = false;
  Timer? _cameraDebounceTimer;
  Timer? _etaPollTimer;
  bool _isAppResumed = true;
  bool _locating = false;
  late int _bottomTab; // 0 = stops, 1 = MTR fare savers
  _MapPanelSnap _panelSnap = _MapPanelSnap.half;
  double? _panelDragHeight;
  double _currentPanelHeightPx = 0.0;

  void _moveMapToVisibleCenter(LatLng target, double zoom) {
    _mapController.move(
      offsetCenterForBottomPanel(target, zoom, _currentPanelHeightPx),
      zoom,
    );
  }
  bool _isDraggingPanel = false;
  bool _majorHubsOnly = true;
  bool _showMapLegend = false;
  StopCluster? _selectedCluster;
  bool _selectedClusterExpanded = false;
  final Set<String> _expandedStopClusterKeys = {};
  final Set<String> _expandedVariantKeys = {};
  final Map<String, List<EtaEntry>> _clusterRouteEtas = {};
  final Set<String> _loadingClusterKeys = {};
  final Set<String> _loadingRouteEtaKeys = {};

  // MTR Fare Saver state
  String _fsSelectedRegion = '全部';
  bool _fsSortByNearest = false;
  List<CircleMarker>? _memoRadiusCircles;
  String? _memoRadiusKey;
  List<Marker>? _memoStopMarkerWidgets;
  String? _memoStopMarkerKey;
  @visibleForTesting
  int debugMarkerBuildCount = 0;
  String? _selectedFareSaverId;
  static const Color _mtrBurgundy = OperatorColors.mtrBrand;

  final Set<TransportMode> _enabledModes =
      Set<TransportMode>.from(kDefaultEnabledTransitModes);

  void _togglePanelCollapsedHalf() {
    setState(() {
      _isDraggingPanel = false;
      _panelDragHeight = null;
      _panelSnap = _panelSnap == _MapPanelSnap.collapsed
          ? _MapPanelSnap.half
          : _MapPanelSnap.collapsed;
    });
  }

  void _snapPanelFromDrag(
    double height,
    double collapsedH,
    double halfH,
    double fullH,
    double velocity,
  ) {
    final snaps = [
      (_MapPanelSnap.collapsed, collapsedH),
      (_MapPanelSnap.half, halfH),
      (_MapPanelSnap.full, fullH),
    ];
    final _MapPanelSnap target;
    if (velocity < -350) {
      target = height < halfH ? _MapPanelSnap.half : _MapPanelSnap.full;
    } else if (velocity > 350) {
      target = height > halfH ? _MapPanelSnap.half : _MapPanelSnap.collapsed;
    } else {
      target = snaps
          .reduce(
            (a, b) => (a.$2 - height).abs() <= (b.$2 - height).abs() ? a : b,
          )
          .$1;
    }
    setState(() {
      _isDraggingPanel = false;
      _panelDragHeight = null;
      _panelSnap = target;
    });
  }

  void _startEtaPolling() {
    _etaPollTimer?.cancel();
    _etaPollTimer = null;
    if (!widget.isVisible || !_isAppResumed || !mounted) return;
    _etaPollTimer = Timer.periodic(widget.etaPollInterval, (_) {
      _onEtaPollTick(forceRefresh: true);
    });
  }

  void _pauseTimers() {
    _etaPollTimer?.cancel();
    _etaPollTimer = null;
    _cameraDebounceTimer?.cancel();
    _cameraDebounceTimer = null;
  }

  void _onEtaPollTick({bool forceRefresh = true}) {
    if (!mounted || !widget.isVisible || !_isAppResumed) return;
    widget.onEtaPollTick?.call();
    final db = TransitDatabase.instance;
    if (!db.isLoaded) return;
    final selected = _selectedCluster;
    if (selected != null &&
        _expandedStopClusterKeys.contains(_clusterKey(selected))) {
      _fetchClusterEtas(selected, db, forceRefresh: forceRefresh);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bottomTab = widget.initialBottomTab.clamp(0, 1);
    _searchCenter = widget.userGpsLocation ?? widget.initialCenter;
    _cameraCenter = _searchCenter;
    if (widget.userGpsLocation != null) {
      _fsSortByNearest = true;
    }
    StopMerger.ensureOverridesLoaded().then((_) {
      if (mounted) setState(() {});
    });
    if (widget.isVisible && _isAppResumed) {
      _startEtaPolling();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed == _isAppResumed) return;
    _isAppResumed = resumed;
    if (!_isAppResumed) {
      _pauseTimers();
    } else if (widget.isVisible) {
      _startEtaPolling();
    }
  }

  @override
  void didUpdateWidget(covariant NearbyMapTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialBottomTab != oldWidget.initialBottomTab) {
      _switchBottomTab(widget.initialBottomTab.clamp(0, 1));
    }
    if (widget.isVisible != oldWidget.isVisible) {
      if (!widget.isVisible) {
        _pauseTimers();
      } else if (_isAppResumed) {
        _startEtaPolling();
      }
    }
  }

  final ScrollController _stopListScrollCtrl = ScrollController();
  final ScrollController _routeListScrollCtrl = ScrollController();
  final Map<String, GlobalKey> _stopClusterItemKeys = {};
  final GlobalKey _lastTappedRouteKey = GlobalKey();
  DbRoute? _lastTappedRoute;

  @override
  void dispose() {
    _pauseTimers();
    WidgetsBinding.instance.removeObserver(this);
    _stopListScrollCtrl.dispose();
    _routeListScrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _openRouteDetail(
    DbRoute route, {
    ScrollController? listCtrl,
    LatLng? focusPoint,
  }) async {
    LatLng? savedCenter;
    double? savedZoom;
    try {
      savedCenter = _mapController.camera.center;
      savedZoom = _mapController.camera.zoom;
    } catch (_) {}
    final savedOffset =
        (listCtrl != null && listCtrl.hasClients) ? listCtrl.offset : null;
    setState(() => _lastTappedRoute = route);

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RouteDetailScreen(
          route: route,
          userGpsLocation: widget.userGpsLocation,
          onPickPlaceForPlanner: widget.onPickPlaceForPlanner,
        ),
      ),
    );
    if (!mounted) return;

    // Restore upper map position to the tapped stop/route area (or saved center).
    if (savedZoom != null && (focusPoint != null || savedCenter != null)) {
      try {
        _moveMapToVisibleCenter(focusPoint ?? savedCenter!, savedZoom);
      } catch (_) {}
    }

    // Restore lower list scroll offset and ensure the tapped route is visible.
    if (listCtrl != null && listCtrl.hasClients && savedOffset != null) {
      final maxExtent = listCtrl.position.maxScrollExtent;
      final clamped = savedOffset.clamp(0.0, maxExtent);
      if ((listCtrl.offset - clamped).abs() > 1.0) {
        listCtrl.jumpTo(clamped);
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _lastTappedRouteKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.3,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _scrollToStopCluster(String cKey, List<StopCluster> clusters) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _stopClusterItemKeys[cKey]?.currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
        alignment: 0.0,
      );
    });
  }

  void _switchBottomTab(int nextTab) {
    if (_bottomTab == nextTab) return;
    final wasFareSaver = _bottomTab == 1;
    setState(() {
      _bottomTab = nextTab;
      if (nextTab == 1) {
        _selectedCluster = null;
        _selectedClusterExpanded = false;
      } else {
        _selectedFareSaverId = null;
      }
    });
    if (nextTab == 1 && !wasFareSaver) {
      final gps = widget.userGpsLocation;
      try {
        _moveMapToVisibleCenter(
          gps ?? const LatLng(22.3260, 114.1700),
          gps != null ? 13.6 : 11.4,
        );
      } catch (_) {}
    } else if (nextTab != 1 && wasFareSaver) {
      try {
        _moveMapToVisibleCenter(_searchCenter, 16.0);
      } catch (_) {}
    }
  }

  double? _fsDistanceMeters(MtrFareSaver fs) {
    final gps = widget.userGpsLocation;
    if (gps == null) return null;
    return TransitDatabase.distanceMeters(
      gps.latitude,
      gps.longitude,
      fs.lat,
      fs.lng,
    );
  }

  String _formatDistance(double meters) {
    if (meters < 1000) return '${meters.round()}m';
    return '${(meters / 1000.0).toStringAsFixed(1)}km';
  }

  List<MtrFareSaver> _filteredFareSavers() {
    final list = kMtrFareSavers.where((fs) {
      return _fsSelectedRegion == '全部' || fs.region == _fsSelectedRegion;
    }).toList();

    if (_fsSortByNearest && widget.userGpsLocation != null) {
      list.sort((a, b) {
        final da = _fsDistanceMeters(a) ?? double.infinity;
        final db = _fsDistanceMeters(b) ?? double.infinity;
        return da.compareTo(db);
      });
    }
    return list;
  }

  void _focusFareSaverOnMap(MtrFareSaver fs) {
    setState(() {
      _selectedFareSaverId = _selectedFareSaverId == fs.id ? null : fs.id;
    });
    try {
      _moveMapToVisibleCenter(LatLng(fs.lat, fs.lng), 15.8);
    } catch (_) {}
  }

  Future<void> _locateMe() async {
    if (_locating) return;
    setState(() => _locating = true);
    final res = await LocationService.detectCurrentOrigin(forceRefresh: true);
    if (!mounted) return;
    setState(() => _locating = false);

    if (res.place != null) {
      final pt = LatLng(res.place!.lat, res.place!.lng);
      setState(() {
        _searchCenter = pt;
        _selectedCluster = null;
        _selectedClusterExpanded = false;
        if (_bottomTab == 1) {
          _fsSortByNearest = true;
          _fsSelectedRegion = '全部';
        }
      });
      widget.onUserGpsUpdated(pt);
      try {
        _moveMapToVisibleCenter(pt, _bottomTab == 1 ? 14.5 : 16.0);
      } catch (_) {}
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已定位至：${res.place!.nameZh}'),
          duration: const Duration(seconds: 2),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res.errorMessage ?? 'GPS 定位失敗')),
      );
    }
  }

  void _zoomBy(double delta) {
    final cam = _mapController.camera;
    final next = (cam.zoom + delta).clamp(10.2, 20.0);
    _mapController.move(cam.center, next);
  }

  TransportMode _modeForStop(DbStop s) {
    if (s.isMtr) return TransportMode.mtr;
    if (s.isLrt) return TransportMode.lrt;
    if (s.isTram && !s.isKmb && !s.isCtb && !s.isMtr) {
      return TransportMode.tram;
    }
    if (s.isStarFerry) return TransportMode.starFerry;
    if (s.isFerry) return TransportMode.ferry;
    if (s.isMtrBus && !s.isKmb && !s.isCtb) return TransportMode.mtrBus;
    if (s.isNlb && !s.isKmb && !s.isCtb) return TransportMode.nlb;
    if (s.isGmb && !s.isKmb && !s.isCtb && !s.isLwb) return TransportMode.gmb;
    if (s.isLwb && !s.isKmb) return TransportMode.lwb;
    if (s.isCtb && !s.isKmb) return TransportMode.ctb;
    return TransportMode.kmb;
  }

  Color _colorForStop(DbStop s) => _modeForStop(s).color;

  Color _onColorForStop(DbStop s) => _modeForStop(s).textColor;

  IconData _iconForStop(DbStop s) {
    switch (_modeForStop(s)) {
      case TransportMode.mtr:
        return Icons.subway;
      case TransportMode.lrt:
      case TransportMode.tram:
        return Icons.tram;
      case TransportMode.starFerry:
      case TransportMode.ferry:
        return Icons.directions_boat;
      case TransportMode.gmb:
        return Icons.airport_shuttle;
      default:
        return Icons.directions_bus;
    }
  }

  String _badgeLabelForStop(DbStop s) {
    final mode = _modeForStop(s);
    switch (mode) {
      case TransportMode.mtr:
        return '港鐵';
      case TransportMode.lrt:
        return '輕鐵';
      case TransportMode.tram:
        return '電車';
      case TransportMode.starFerry:
      case TransportMode.ferry:
        return '渡輪';
      case TransportMode.gmb:
        return '小巴';
      default:
        return '巴士';
    }
  }

  String _clusterKey(StopCluster c) =>
      c.stops.map((s) => s.stopId).join('|');

  String _clusterRouteEtaKey(DbStop stop, DbRoute r) =>
      '${stop.stopId}|${r.opCode}|${r.routeNo}|${r.bound}|${r.serviceType}';

  final Map<String, List<(DbRoute, DbStop)>> _mergedRoutePeers = {};

  /// Collects deduplicated `(DbRoute, DbStop)` entries with special-departure
  /// variants across all member stops in [cluster], sorted by operator then routeNo.
  /// Hides arrival-only terminus routes (`!r.boardableAt(st.idx)`) prior to deduplication.
  List<({(DbRoute, DbStop) primary, List<(DbRoute, DbStop)> variants})>
      _routeEntriesForCluster(
    StopCluster cluster,
    TransitDatabase db,
  ) {
    final candidates = <(DbRoute, DbStop)>[];
    for (final st in cluster.stops) {
      if (st.idx < 0 || st.idx >= db.stopToRoutes.length) continue;
      for (final rIdx in db.stopToRoutes[st.idx]) {
        if (db.isRouteHidden(rIdx)) continue;
        final r = db.routes[rIdx];
        if (!isTransitModeEnabled(_enabledModes, r.mode)) {
          continue;
        }
        if (!r.boardableAt(st.idx)) {
          continue;
        }
        candidates.add((r, st));
      }
    }
    final grouped = db.groupPostBoardingEntries<(DbRoute, DbStop)>(
      candidates,
      (e) => e.$1,
      (e) => e.$2,
    );

    final cleaned = <({(DbRoute, DbStop) primary, List<(DbRoute, DbStop)> variants})>[];
    for (final g in grouped) {
      final peerKey = _clusterRouteEtaKey(g.primary.$2, g.primary.$1);
      if (g.peers.isNotEmpty) {
        _mergedRoutePeers[peerKey] = g.peers;
      } else {
        _mergedRoutePeers.remove(peerKey);
      }
      cleaned.add((primary: g.primary, variants: g.variants));
    }

    cleaned.sort((a, b) {
      final opCmp = a.primary.$1.opCode.compareTo(b.primary.$1.opCode);
      if (opCmp != 0) return opCmp;
      return a.primary.$1.routeNo.compareTo(b.primary.$1.routeNo);
    });
    return cleaned;
  }

  /// Collects unique `(DbRoute, DbStop)` pairs across all member stops in [cluster],
  /// sorted by operator then route number.
  List<(DbRoute, DbStop)> _routesForCluster(
    StopCluster cluster,
    TransitDatabase db,
  ) {
    return _routeEntriesForCluster(cluster, db).map((e) => e.primary).toList();
  }

  List<String> _distinctRouteLabelsForCluster(
    StopCluster cluster,
    TransitDatabase db,
  ) {
    final pairs = _routesForCluster(cluster, db);
    final seenNames = <String>{};
    final names = <String>[];
    for (final p in pairs) {
      final label = p.$1.mode == TransportMode.mtr
          ? db.routeDisplayName(p.$1)
          : p.$1.routeNo;
      if (seenNames.add(label)) {
        names.add(label);
      }
    }
    return names;
  }

  String _routePreview3PlusForCluster(
    StopCluster cluster,
    TransitDatabase db,
  ) {
    return NearbyMapTab.formatRoutePreview3Plus(
      _distinctRouteLabelsForCluster(cluster, db),
    );
  }

  String _routePreviewForCluster(
    StopCluster cluster,
    TransitDatabase db, {
    int maxRoutes = 8,
  }) {
    return _distinctRouteLabelsForCluster(cluster, db)
        .take(maxRoutes)
        .join('、');
  }

  Marker _buildStopMarker(MapMarkerItem item, TransitDatabase db) {
    final rep = item.cluster.representativeStop;
    final isSelected = _selectedCluster?.representativeStop.idx == rep.idx;
    final routeLabels = _distinctRouteLabelsForCluster(item.cluster, db);
    final singleRouteNo = !item.cluster.hasMtr && routeLabels.length == 1
        ? routeLabels.first
        : null;
    final badgeText =
        item.cluster.hasMtr ? 'M' : (singleRouteNo ?? item.routeCountBadge);
    final badgeMaxWidth = (36.0 + badgeText.length * 9.5).clamp(40.0, 120.0);
    final markerWidth =
        item.showLabel ? math.max(116.0, badgeMaxWidth) : badgeMaxWidth;
    final badgeBg = isSelected
        ? Colors.white
        : (item.cluster.hasMtr ? Colors.white : _colorForStop(rep));
    final badgeFg = isSelected
        ? Colors.black87
        : (item.cluster.hasMtr
            ? const Color(0xFFDC2626)
            : _onColorForStop(rep));

    return Marker(
      point: item.point,
      width: markerWidth,
      height: item.showLabel ? 54 : 32,
      alignment: Alignment.center,
      child: GestureDetector(
        onTap: () {
          setState(() {
            _selectedCluster = item.cluster;
            _selectedClusterExpanded = false;
          });
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              height: item.cluster.hasMtr ? 30 : 26,
              constraints: BoxConstraints(
                minWidth: item.cluster.hasMtr ? 34 : 30,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 5),
              decoration: BoxDecoration(
                color: badgeBg,
                borderRadius:
                    BorderRadius.circular(item.cluster.hasMtr ? 7 : 13),
                border: Border.all(
                  color: isSelected
                      ? const Color(0xFF14B8A6)
                      : (item.cluster.hasMtr
                          ? const Color(0xFFDC2626)
                          : Colors.white),
                  width: item.cluster.hasMtr ? 2.5 : 2.2,
                ),
                boxShadow: const [
                  BoxShadow(color: Colors.black54, blurRadius: 5),
                ],
              ),
              alignment: Alignment.center,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _iconForStop(rep),
                    size: item.cluster.hasMtr ? 12 : 11,
                    color: badgeFg,
                  ),
                  const SizedBox(width: 2),
                  Text(
                    badgeText,
                    style: TextStyle(
                      color: badgeFg,
                      fontSize: item.cluster.hasMtr ? 11.5 : 10,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
            if (item.showLabel) ...[
              const SizedBox(height: 2),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 5,
                  vertical: 1.5,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF141820).withValues(alpha: 0.88),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(
                    color: Colors.white24,
                    width: 0.7,
                  ),
                ),
                child: Text(
                  rep.nameZh,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _fetchSingleRouteEta(
    DbStop st,
    DbRoute r,
    TransitDatabase db, {
    bool forceRefresh = false,
  }) async {
    if (!r.boardableAt(st.idx)) return;
    final etaKey = _clusterRouteEtaKey(st, r);
    if (_loadingRouteEtaKeys.contains(etaKey)) return;
    if (!forceRefresh && _clusterRouteEtas.containsKey(etaKey)) return;
    if (mounted) {
      setState(() => _loadingRouteEtaKeys.add(etaKey));
    }
    try {
      RouteLeg buildLeg(DbRoute route, DbStop stop) => RouteLeg(
            mode: route.mode,
            routeIdx: route.idx,
            stopIdx: stop.idx,
            routeNo: route.routeNo,
            routeDisplay: db.routeDisplayName(route),
            fromName: stop.nameZh,
            toName: route.destZh,
            stopsCount: 1,
            durationMin: 1,
            adultFare: route.fares.isNotEmpty ? route.fares.first : 0.0,
            note: '',
            stopId: stop.stopId,
            bound: route.bound,
            serviceType: route.serviceType,
            gtfsId: route.gtfsId,
            mtrLine: route.mode == TransportMode.mtr ? route.routeNo : null,
            mtrFromSta: route.mode == TransportMode.mtr ? stop.stopId : null,
          );

      final peers = _mergedRoutePeers[etaKey];
      if (peers != null && peers.isNotEmpty) {
        final fetchedKeys = <String>{'${st.stopId}|${r.bound}|${r.serviceType}'};
        final futures = <Future<List<EtaEntry>>>[
          HkGovApi.fetchEtaForLeg(
            buildLeg(r, st),
            forceRefresh: forceRefresh,
            timeout: const Duration(seconds: 4),
          ),
        ];
        for (final peer in peers) {
          final pr = peer.$1;
          final pst = peer.$2;
          final pk = '${pst.stopId}|${pr.bound}|${pr.serviceType}';
          if (!fetchedKeys.add(pk)) continue;
          futures.add(
            HkGovApi.fetchEtaForLeg(
              buildLeg(pr, pst),
              forceRefresh: forceRefresh,
              timeout: const Duration(seconds: 4),
            ),
          );
        }
        final results = await Future.wait(futures);
        final combined = <EtaEntry>[for (final list in results) ...list];
        final seenEta = <String>{};
        final dedupedEtas = <EtaEntry>[];
        for (final e in combined) {
          final k = '${e.operatorTag ?? ""}|${e.minutes}|${e.remark}';
          if (seenEta.add(k)) dedupedEtas.add(e);
        }
        dedupedEtas.sort((a, b) => a.minutes.compareTo(b.minutes));
        _clusterRouteEtas[etaKey] = dedupedEtas.take(6).toList();
      } else {
        final etas = await HkGovApi.fetchEtaForLeg(
          buildLeg(r, st),
          forceRefresh: forceRefresh,
          timeout: const Duration(seconds: 4),
        );
        _clusterRouteEtas[etaKey] = etas;
      }
    } catch (_) {
      _clusterRouteEtas[etaKey] = const [];
    } finally {
      if (mounted) {
        setState(() => _loadingRouteEtaKeys.remove(etaKey));
      }
    }
  }

  Future<void> _fetchClusterEtas(
    StopCluster cluster,
    TransitDatabase db, {
    bool forceRefresh = false,
    int? startIndex,
    int batchSize = NearbyMapTab.etaBatchSize,
  }) async {
    final cKey = _clusterKey(cluster);
    if (_loadingClusterKeys.contains(cKey)) return;
    final allPairs = _routesForCluster(cluster, db);
    if (allPairs.isEmpty) return;

    final List<(DbRoute, DbStop)> targetList;
    if (forceRefresh) {
      targetList = startIndex != null
          ? NearbyMapTab.selectEtaBatch(allPairs,
              startIndex: startIndex, batchSize: batchSize)
          : allPairs;
    } else if (startIndex != null) {
      targetList = NearbyMapTab.selectEtaBatch(allPairs,
          startIndex: startIndex, batchSize: batchSize);
    } else {
      targetList = allPairs
          .where((p) =>
              !_clusterRouteEtas.containsKey(_clusterRouteEtaKey(p.$2, p.$1)))
          .toList();
    }
    if (targetList.isEmpty) return;

    setState(() => _loadingClusterKeys.add(cKey));
    try {
      final step = batchSize > 0 ? batchSize : NearbyMapTab.etaBatchSize;
      for (int i = 0; i < targetList.length; i += step) {
        if (!mounted) break;
        final chunk = targetList.sublist(
          i,
          (i + step) > targetList.length ? targetList.length : (i + step),
        );
        await Future.wait(chunk.map((pair) => _fetchSingleRouteEta(
              pair.$2,
              pair.$1,
              db,
              forceRefresh: forceRefresh,
            )));
      }
    } catch (_) {
      // Non-fatal: individual routes fall back to empty ETA list
    } finally {
      if (mounted) {
        setState(() => _loadingClusterKeys.remove(cKey));
      }
    }
  }


  // Memoized nearby query & cluster results (A8 + zoom-tiered screen-space aggregation)
  String? _memoKey;
  String? _markerMemoKey;
  List<(DbStop, double)> _memoNearbyStops = const [];
  List<(DbRoute, DbStop, double)> _memoNearbyRoutesRaw = const [];
  List<StopCluster> _memoAllClusters = const [];
  List<MapMarkerItem> _memoMapMarkers = const [];

  void _onCameraPositionChanged(MapCamera camera, bool hasGesture) {
    final newCenter = camera.center;
    final newZoom = camera.zoom;
    _cameraDebounceTimer?.cancel();
    _cameraDebounceTimer = Timer(
      Duration(milliseconds: _markerConfig.cameraDebounceMs),
      () {
        if (!mounted) return;
        final panDistM = TransitDatabase.distanceMeters(
          _searchCenter.latitude,
          _searchCenter.longitude,
          newCenter.latitude,
          newCenter.longitude,
        );
        final zoomDelta = (newZoom - _lastSearchZoom).abs();
        final shouldShowSearch = hasGesture &&
            (panDistM >= _markerConfig.panThresholdMeters ||
                zoomDelta >= _markerConfig.zoomThresholdDelta);
        setState(() {
          _cameraCenter = newCenter;
          _currentZoom = newZoom;
          if (shouldShowSearch) {
            _showSearchThisArea = true;
          }
        });
      },
    );
  }

  void _recenterSearchTo(LatLng center, {double? zoom}) {
    setState(() {
      _searchCenter = center;
      _cameraCenter = center;
      if (zoom != null) {
        _currentZoom = zoom;
      }
      _lastSearchZoom = _currentZoom;
      _showSearchThisArea = false;
      _selectedCluster = null;
      _selectedClusterExpanded = false;
    });
  }

  void _onBubbleTapped(MapMarkerItem item, TransitDatabase db) {
    // If already zoomed in near maxZoom, fitCamera cannot separate nearby stops
    // further on screen — open a quick picker sheet for the clusters inside the bubble.
    if (_currentZoom >= 17.8) {
      _showBubbleClusterPicker(item, db);
      return;
    }

    final prevZoom = _currentZoom;
    try {
      final b = item.bounds;
      final isTiny = (b.north - b.south).abs() < 0.0001 &&
          (b.east - b.west).abs() < 0.0001;
      if (isTiny) {
        final nextZ = (_currentZoom + 1.5).clamp(10.2, 18.5);
        _moveMapToVisibleCenter(item.point, nextZ);
      } else {
        _mapController.fitCamera(
          CameraFit.bounds(
            bounds: b,
            padding: EdgeInsets.fromLTRB(48, 48, 48, 48 + _currentPanelHeightPx),
            maxZoom: 18.5,
          ),
        );
      }
      // If fitCamera did not meaningfully zoom in (e.g. already at bounds), open picker.
      final afterZoom = _mapController.camera.zoom;
      if ((afterZoom - prevZoom).abs() < 0.15) {
        _showBubbleClusterPicker(item, db);
      }
    } catch (_) {
      _showBubbleClusterPicker(item, db);
    }
  }

  void _showBubbleClusterPicker(MapMarkerItem item, TransitDatabase db) {
    showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        final colorScheme = Theme.of(dialogCtx).colorScheme;
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400, maxHeight: 380),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '此位置共有 ${item.memberClusters.length} 個車站',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close, size: 19),
                        onPressed: () => Navigator.pop(dialogCtx),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: colorScheme.outlineVariant),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: item.memberClusters.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, idx) {
                      final c = item.memberClusters[idx];
                      final rep = c.representativeStop;
                      final routeCnt = c.boardableRouteCount(
                        db,
                        enabledModes: _enabledModes,
                      );
                      return ListTile(
                        dense: true,
                        leading: CircleAvatar(
                          radius: 15,
                          backgroundColor: _colorForStop(rep).withValues(alpha: 0.16),
                          child: Text(
                            c.hasMtr ? 'M' : (routeCnt > 9 ? '9+' : '$routeCnt'),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: _colorForStop(rep),
                            ),
                          ),
                        ),
                        title: Text(
                          rep.nameZh,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          '${c.operatorSummary} · $routeCnt 條路線 · ${c.minDistM.round()}m',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                        trailing: const Icon(Icons.chevron_right, size: 18),
                        onTap: () {
                          Navigator.pop(dialogCtx);
                          final cKey = _clusterKey(c);
                          setState(() {
                            _selectedCluster = c;
                            _selectedClusterExpanded = false;
                            _bottomTab = 0;
                            _expandedStopClusterKeys
                              ..clear()
                              ..add(cKey);
                          });
                          _fetchClusterEtas(c, db);
                          _scrollToStopCluster(cKey, _memoAllClusters);
                          try {
                            _mapController.move(LatLng(c.lat, c.lng), _currentZoom);
                          } catch (_) {}
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _ensureNearbyMemoized(TransitDatabase db, double radius) {
    final modesKey = (_enabledModes.map((m) => m.index).toList()..sort()).join(',');
    final zoomTier = _markerConfig.zoomTierFor(_currentZoom);
    final baseKey =
        '${_searchCenter.latitude.toStringAsFixed(5)},${_searchCenter.longitude.toStringAsFixed(5)}|${radius.round()}|$modesKey|${db.isLoaded}';
    if (_memoKey != baseKey) {
      if (_enabledModes.isEmpty) {
        _memoKey = baseKey;
        _memoNearbyStops = const [];
        _memoNearbyRoutesRaw = const [];
        _memoAllClusters = const [];
        _memoMapMarkers = const [];
        _markerMemoKey = null;
        return;
      }
      final found = db.findStopsAndRoutesInRadius(
        _searchCenter.latitude,
        _searchCenter.longitude,
        radius,
        enabledModes: _enabledModes,
      );
      final allMerged = StopMerger.buildClusters(
        found.nearbyStops,
        maxClusters: null,
      );

      _memoKey = baseKey;
      _memoNearbyStops = found.nearbyStops;
      _memoNearbyRoutesRaw = found.nearbyRoutes;
      _memoAllClusters = allMerged;
      _markerMemoKey = null;
    }

    final markerKey =
        '$baseKey|$_majorHubsOnly|tier=$zoomTier|z=${_currentZoom.toStringAsFixed(2)}';
    if (_markerMemoKey == markerKey) return;

    Offset Function(LatLng)? projectFn;
    try {
      final cam = _mapController.camera;
      projectFn = (pt) => cam.projectAtZoom(pt, _currentZoom);
    } catch (_) {
      projectFn = null;
    }

    _memoMapMarkers = MapMarkerClusterer.aggregate(
      clusters: _memoAllClusters,
      db: db,
      zoom: _currentZoom,
      project: projectFn,
      enabledModes: _enabledModes,
      majorHubsOnly: _majorHubsOnly,
      config: _markerConfig,
    );
    _markerMemoKey = markerKey;
  }

  @override
  Widget build(BuildContext context) {
    final db = TransitDatabase.instance;
    final prefs = AppPrefs.instance;
    final colorScheme = Theme.of(context).colorScheme;
    final t = AppTokens.of(context);
    final radius = widget.searchRadiusMeters.clamp(150.0, 1000.0);
    final nowHk = TransitDatabase.nowHongKong();
    final isFareSaverMode = _bottomTab == 1;
    final gps = widget.userGpsLocation;

    _ensureNearbyMemoized(db, radius);
    final nearbyStops = _memoNearbyStops;
    final nearbyRoutes = _memoNearbyRoutesRaw
        .where((e) => db.isRouteOperating(e.$1, nowHk))
        .toList();

    final mapMarkers =
        isFareSaverMode ? const <MapMarkerItem>[] : _memoMapMarkers;
    final mergedStopClusters =
        isFareSaverMode ? const <StopCluster>[] : _memoAllClusters;
    final fareSavers = isFareSaverMode
        ? _filteredFareSavers()
        : const <MtrFareSaver>[];

    return LayoutBuilder(
      builder: (context, constraints) {
        final availHeight = constraints.maxHeight;
        final bottomNavInset = MediaQuery.paddingOf(context).bottom;
        final double collapsedH =
            (bottomNavInset + 96.0).clamp(80.0, availHeight * 0.45).toDouble();
        final screenHeight = MediaQuery.sizeOf(context).height;
        final double halfH = (screenHeight * 0.50)
            .clamp(
              math.min(availHeight, collapsedH + 40.0),
              availHeight * 0.75,
            )
            .toDouble();
        final double fullH = (availHeight * 0.90)
            .clamp(
              math.min(availHeight, halfH + 40.0),
              availHeight,
            )
            .toDouble();
        final targetPanelH = switch (_panelSnap) {
          _MapPanelSnap.collapsed => collapsedH,
          _MapPanelSnap.half => halfH,
          _MapPanelSnap.full => fullH,
        };
        final currentPanelH = (_isDraggingPanel && _panelDragHeight != null)
            ? _panelDragHeight!.clamp(collapsedH, fullH)
            : targetPanelH;
        _currentPanelHeightPx = currentPanelH;
        final animDuration = _isDraggingPanel
            ? Duration.zero
            : const Duration(milliseconds: 220);
        final showBottomControls = currentPanelH < availHeight - 150;
        final hasPopup = !isFareSaverMode && _selectedCluster != null;
        final actionButtonsBottom =
            currentPanelH + (hasPopup ? 156.0 : 26.0);
        final attributionBottom =
            currentPanelH + (hasPopup ? 132.0 : 4.0);
        final popupBottom = currentPanelH + 8.0;

        return Stack(
          children: [
            // Shared Minimalist Map Area (stays interactive above the collapsible panel)
            Positioned.fill(
              child: Stack(
                children: [
                  FlutterMap(
                mapController: _mapController,
                options: MapOptions(
                  initialCenter: isFareSaverMode
                      ? (gps ?? const LatLng(22.3260, 114.1700))
                      : _searchCenter,
                  initialZoom: isFareSaverMode
                      ? (gps != null ? 13.6 : 11.4)
                      : _currentZoom,
                  minZoom: 10.2,
                  maxZoom: 20.0,
                  backgroundColor: HkMapTiles.lightMapBg,
                  interactionOptions: const InteractionOptions(
                    flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                  ),
                  onPositionChanged: (camera, hasGesture) {
                    if (!isFareSaverMode) {
                      _onCameraPositionChanged(camera, hasGesture);
                    }
                  },
                  onTap: (_, _) {
                    if (isFareSaverMode) {
                      if (_selectedFareSaverId != null) {
                        setState(() => _selectedFareSaverId = null);
                      }
                      return;
                    }
                    if (_selectedCluster != null) {
                      setState(() {
                        _selectedCluster = null;
                        _selectedClusterExpanded = false;
                      });
                    }
                  },
                  onLongPress: (_, latlng) {
                    if (isFareSaverMode) return;
                    _recenterSearchTo(latlng);
                  },
                ),
                children: [
                  ...HkMapTiles.buildTileLayers(
                    isDark: Theme.of(context).brightness == Brightness.dark,
                    ecoDataSaver: prefs.ecoDataSaver,
                  ),
                  if (!isFareSaverMode)
                    CircleLayer(
                      circles: () {
                        final rKey =
                            '${_searchCenter.latitude},${_searchCenter.longitude}|$radius';
                        if (_memoRadiusCircles != null &&
                            _memoRadiusKey == rKey) {
                          return _memoRadiusCircles!;
                        }
                        _memoRadiusKey = rKey;
                        _memoRadiusCircles = [
                          CircleMarker(
                            point: _searchCenter,
                            radius: radius,
                            useRadiusInMeter: true,
                            color: const Color(0xFF14B8A6)
                                .withValues(alpha: 0.14),
                            borderColor: const Color(0xFF2DD4BF)
                                .withValues(alpha: 0.78),
                            borderStrokeWidth: 2,
                          ),
                        ];
                        return _memoRadiusCircles!;
                      }(),
                    ),
                  if (isFareSaverMode)
                    MarkerLayer(
                      markers: [
                        for (final fs in fareSavers)
                          Marker(
                            point: LatLng(fs.lat, fs.lng),
                            width: _selectedFareSaverId == fs.id ? 46 : 38,
                            height: _selectedFareSaverId == fs.id ? 32 : 28,
                            child: GestureDetector(
                              onTap: () => _focusFareSaverOnMap(fs),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 160),
                                padding: const EdgeInsets.symmetric(horizontal: 6),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: _selectedFareSaverId == fs.id
                                      ? t.surface
                                      : OperatorColors.mtrBrand,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: _selectedFareSaverId == fs.id
                                        ? OperatorColors.mtrBrand
                                        : Colors.white,
                                    width: 2,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(alpha: 0.25),
                                      blurRadius: 6,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                                ),
                                child: Text(
                                  '-\$${fs.discountHkd}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w900,
                                    color: _selectedFareSaverId == fs.id
                                        ? OperatorColors.mtrBrand
                                        : OperatorColors.onMtrBrand,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (gps != null)
                          Marker(
                            point: gps,
                            width: 24,
                            height: 24,
                            child: Container(
                              decoration: BoxDecoration(
                                color: t.brand,
                                shape: BoxShape.circle,
                                border: Border.all(color: Colors.white, width: 3),
                                boxShadow: [
                                  BoxShadow(
                                    color: t.brand.withValues(alpha: 0.25),
                                    blurRadius: 6,
                                    spreadRadius: 4,
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    )
                  else
                    MarkerLayer(
                      markers: () {
                        final mKey =
                            '${identityHashCode(mapMarkers)}|${mapMarkers.length}|${_searchCenter.latitude},${_searchCenter.longitude}|${gps?.latitude},${gps?.longitude}';
                        if (_memoStopMarkerWidgets != null &&
                            _memoStopMarkerKey == mKey) {
                          return _memoStopMarkerWidgets!;
                        }
                        _memoStopMarkerKey = mKey;
                        debugMarkerBuildCount++;
                        _memoStopMarkerWidgets = [
                        for (final item in mapMarkers)
                          if (item.isBubble)
                            Marker(
                              point: item.point,
                              width: item.bubbleDiameter,
                              height: item.bubbleDiameter,
                              child: GestureDetector(
                                onTap: () => _onBubbleTapped(item, db),
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF0F766E),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Colors.white,
                                      width: 2.2,
                                    ),
                                    boxShadow: const [
                                      BoxShadow(color: Colors.black54, blurRadius: 6),
                                    ],
                                  ),
                                  alignment: Alignment.center,
                                  child: Text(
                                    '${item.count}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ),
                            )
                          else
                            _buildStopMarker(item, db),
                        if (gps == null ||
                            TransitDatabase.distanceMeters(
                                  _searchCenter.latitude,
                                  _searchCenter.longitude,
                                  gps.latitude,
                                  gps.longitude,
                                ) >
                                25)
                          Marker(
                            point: _searchCenter,
                            width: 32,
                            height: 32,
                            child: const IgnorePointer(
                              child: Icon(
                                Icons.location_pin,
                                color: Color(0xFF2DD4BF),
                                size: 32,
                              ),
                            ),
                          ),
                        if (gps != null)
                          Marker(
                            point: gps,
                            width: 24,
                            height: 24,
                            child: Container(
                              decoration: BoxDecoration(
                                color: Colors.blue,
                                shape: BoxShape.circle,
                                border: Border.all(color: Colors.white, width: 3.5),
                                boxShadow: const [
                                  BoxShadow(color: Colors.blueAccent, blurRadius: 8),
                                ],
                              ),
                            ),
                          ),
                        ];
                        return _memoStopMarkerWidgets!;
                        }(),
                    ),
                ],
              ),

              // Compact top-left status pill (minimal footprint; tap info icon to expand legend)
              Positioned(
                top: 14,
                left: 16,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Material(
                      color: const Color(0xFF141820).withValues(alpha: 0.82),
                      borderRadius: BorderRadius.circular(20),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(20),
                        onTap: () =>
                            setState(() => _showMapLegend = !_showMapLegend),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: Colors.white12),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                isFareSaverMode
                                    ? '特惠站 ${fareSavers.length} 處'
                                    : '${radius.round()}m · ${nearbyStops.length}站 · ${nearbyRoutes.length}線',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Icon(
                                _showMapLegend
                                    ? Icons.expand_less
                                    : Icons.info_outline,
                                size: 13,
                                color: Colors.white70,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (_showMapLegend)
                      Builder(
                        builder: (context) {
                          final legendItems = isFareSaverMode
                              ? const [
                                  (_mtrBurgundy, null, '港鐵特惠站'),
                                  (Color(0xFF2563EB), null, '目前位置'),
                                ]
                              : () {
                                  int presentMask = 0;
                                  for (final s in nearbyStops) {
                                    presentMask |= s.$1.mask;
                                  }
                                  for (final c in mergedStopClusters) {
                                    presentMask |= c.combinedMask;
                                  }
                                  final presentModes = <TransportMode>{
                                    if ((presentMask & 4) != 0) TransportMode.mtr,
                                    if ((presentMask & 1) != 0) TransportMode.kmb,
                                    if ((presentMask & 2) != 0) TransportMode.ctb,
                                    if ((presentMask & 8) != 0) TransportMode.lwb,
                                    if ((presentMask & 16) != 0) TransportMode.gmb,
                                    if ((presentMask & 32) != 0) TransportMode.lrt,
                                    if ((presentMask & 64) != 0) TransportMode.mtrBus,
                                    if ((presentMask & 128) != 0) TransportMode.nlb,
                                    if ((presentMask & 256) != 0) TransportMode.starFerry,
                                    if ((presentMask & 512) != 0) TransportMode.ferry,
                                    if ((presentMask & 1024) != 0) TransportMode.tram,
                                    for (final r in nearbyRoutes)
                                      if (r.$1.mode == TransportMode.kmbCtb) ...[
                                        TransportMode.kmb,
                                        TransportMode.ctb,
                                      ] else
                                        r.$1.mode,
                                  };
                                  const orderedModes = [
                                    (TransportMode.mtr, '港鐵'),
                                    (TransportMode.kmb, '九巴'),
                                    (TransportMode.ctb, '城巴'),
                                    (TransportMode.lwb, '龍運'),
                                    (TransportMode.gmb, '小巴'),
                                    (TransportMode.lrt, '輕鐵'),
                                    (TransportMode.mtrBus, '港鐵巴'),
                                    (TransportMode.nlb, '嶼巴'),
                                    (TransportMode.starFerry, '天星'),
                                    (TransportMode.ferry, '渡輪'),
                                    (TransportMode.tram, '電車'),
                                  ];
                                  Color? borderFor(TransportMode mode) {
                                    switch (mode) {
                                      case TransportMode.mtr:
                                        return const Color(0xFFDC2626);
                                      case TransportMode.ferry:
                                        return const Color(0xFF1D4ED8);
                                      case TransportMode.gmb:
                                        return const Color(0xFF16A34A);
                                      case TransportMode.nlb:
                                        return const Color(0xFF0D9488);
                                      case TransportMode.starFerry:
                                        return const Color(0xFF374151);
                                      default:
                                        return null;
                                    }
                                  }
                                  return [
                                    for (final m in orderedModes)
                                      if (presentModes.contains(m.$1))
                                        (
                                          borderFor(m.$1) != null ? Colors.white : m.$1.color,
                                          borderFor(m.$1),
                                          m.$2,
                                        ),
                                  ];
                                }();
                          if (legendItems.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          return Container(
                            margin: const EdgeInsets.only(top: 6),
                            constraints: BoxConstraints(
                              maxWidth: isFareSaverMode ? 280 : 250,
                            ),
                            padding: EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: isFareSaverMode ? 8 : 6,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF141820).withValues(alpha: 0.88),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: Colors.white12),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 3,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    for (final item in legendItems)
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Container(
                                            width: 14,
                                            height: 10,
                                            decoration: BoxDecoration(
                                              color: item.$1,
                                              borderRadius: BorderRadius.circular(3),
                                              border: item.$2 != null
                                                  ? Border.all(
                                                      color: item.$2!,
                                                      width: 1.5,
                                                    )
                                                  : null,
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            item.$3,
                                            style: const TextStyle(
                                              fontSize: 10,
                                              color: Colors.white70,
                                            ),
                                          ),
                                        ],
                                      ),
                                  ],
                                ),
                                if (isFareSaverMode) ...[
                                  const SizedBox(height: 6),
                                  const Text(
                                    '成人八達通拍卡後，即日於指定港鐵站入閘即減 \$2（福田口岸減 \$3）',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      height: 1.35,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  const Text(
                                    '拍八達通即減車費 · 只適用於指定入閘站\n'
                                    '• 優惠只適用於拍卡當日由指定港鐵站出發的付費車程；若於其他港鐵站入閘，已拍卡的優惠將作廢。\n'
                                    '• 不適用於小童／長者八達通、學生／殘疾人士個人八達通、都會票及機場快綫。\n'
                                    '• 60–64 歲樂悠咭只適用於往來羅湖、落馬洲及馬場站車程（含福田口岸特惠站）。\n'
                                    '• 可與早晨折扣優惠並用；如多於一次拍卡，僅以最後一次為準。',
                                    style: TextStyle(
                                      fontSize: 10,
                                      height: 1.4,
                                      color: Colors.white70,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ),

              // "Search this area" button after user pans or zooms away (moves with panel top)
              if (!isFareSaverMode && _showSearchThisArea && showBottomControls)
                AnimatedPositioned(
                  duration: animDuration,
                  curve: Curves.easeOutCubic,
                  bottom: actionButtonsBottom,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: FilledButton(
                      onPressed: () => _recenterSearchTo(_cameraCenter),
                      style: FilledButton.styleFrom(
                        backgroundColor: t.navBg,
                        foregroundColor: Colors.white,
                        minimumSize: const Size(0, 40),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        shape: const StadiumBorder(),
                        elevation: 4,
                      ),
                      child: const Text(
                        '搜尋此區域',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),

              // Repositioned 44px GPS/locate button (moves with panel top)
              if (showBottomControls)
                AnimatedPositioned(
                  duration: animDuration,
                  curve: Curves.easeOutCubic,
                  bottom: actionButtonsBottom,
                  right: 16,
                  child: Tooltip(
                    message: 'GPS 定位目前位置',
                    child: Material(
                      color: t.surface,
                      borderRadius: BorderRadius.circular(12),
                      elevation: 2,
                      shadowColor: Colors.black.withValues(alpha: 0.16),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: _locating ? null : _locateMe,
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: Center(
                            child: _locating
                                ? SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: t.brand,
                                    ),
                                  )
                                : Icon(
                                    Icons.my_location,
                                    size: 20,
                                    color: t.brand,
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

              // Right-side Map Controls: Compass (North), Zoom +/-
              Positioned(
                top: 14,
                right: 16,
                child: Column(
                  children: [
                    HkMapTiles.northBadge(),
                    const SizedBox(height: 8),
                    Container(
                      decoration: BoxDecoration(
                        color: t.surface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: t.border),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.12),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          InkWell(
                            borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
                            onTap: () => _zoomBy(1.0),
                            child: Padding(
                              padding: const EdgeInsets.all(7),
                              child: Icon(Icons.add, size: 18, color: t.ink),
                            ),
                          ),
                          Divider(height: 1, thickness: 1, color: t.divider),
                          InkWell(
                            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(10)),
                            onTap: () => _zoomBy(-1.0),
                            child: Padding(
                              padding: const EdgeInsets.all(7),
                              child: Icon(Icons.remove, size: 18, color: t.ink),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // Attribution bottom-right (© Map from Lands Department)
              if (showBottomControls)
                AnimatedPositioned(
                  duration: animDuration,
                  curve: Curves.easeOutCubic,
                  right: 10,
                  bottom: attributionBottom,
                  child: HkMapTiles.attributionBadge(),
                ),

              // Selected Stop / Cluster Card
              if (!isFareSaverMode && _selectedCluster != null && showBottomControls)
                Builder(builder: (context) {
                  final t = AppTokens.of(context);
                  final cluster = _selectedCluster!;
                  final rep = cluster.representativeStop;
                  final cKey = _clusterKey(cluster);
                  final isLoadingEta = _loadingClusterKeys.contains(cKey);
                  final clusterRoutes = _routeEntriesForCluster(cluster, db);
                  final routeSummary = _routePreview3PlusForCluster(cluster, db);
                  final place = TransitPlace.fromDbStop(
                    rep,
                    routePreview: _routePreviewForCluster(cluster, db),
                  );
                  final isFav = prefs.isPlaceFavorite(place.id);

                  return AnimatedPositioned(
                    duration: animDuration,
                    curve: Curves.easeOutCubic,
                    left: 10,
                    right: 10,
                    bottom: popupBottom,
                    child: Card(
                      elevation: 4,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    rep.nameZh,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: isFav ? '取消收藏車站' : '收藏此車站',
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(
                                    isFav ? Icons.star : Icons.star_border,
                                    size: 19,
                                    color: isFav ? Colors.amber.shade700 : Colors.grey,
                                  ),
                                  onPressed: () async {
                                    final messenger = ScaffoldMessenger.of(context);
                                    final added = await prefs.toggleFavoritePlace(place);
                                    if (!mounted) return;
                                    setState(() {});
                                    messenger.showSnackBar(
                                      SnackBar(
                                        content: Text(added
                                            ? '已收藏「${rep.nameZh}」'
                                            : '已取消收藏「${rep.nameZh}」'),
                                        duration: const Duration(seconds: 1),
                                      ),
                                    );
                                  },
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.close, size: 18),
                                  onPressed: () => setState(() {
                                    _selectedCluster = null;
                                    _selectedClusterExpanded = false;
                                  }),
                                ),
                              ],
                            ),
                            if (routeSummary.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Text(
                                  routeSummary,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: t.muted,
                                  ),
                                ),
                              ),
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 4,
                              runSpacing: 4,
                              children: [
                                OutlinedButton.icon(
                                  onPressed: () {
                                    widget.onPickPlaceForPlanner(place, true);
                                  },
                                  icon: const Icon(Icons.trip_origin, size: 13),
                                  label: const Text('設為起點', style: TextStyle(fontSize: 11)),
                                  style: OutlinedButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    minimumSize: const Size(0, 28),
                                  ),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () {
                                    widget.onPickPlaceForPlanner(place, false);
                                  },
                                  icon: const Icon(Icons.flag, size: 13),
                                  label: const Text('設為目的地', style: TextStyle(fontSize: 11)),
                                  style: OutlinedButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    minimumSize: const Size(0, 28),
                                  ),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () {
                                    final cKey = _clusterKey(cluster);
                                    setState(() {
                                      _selectedClusterExpanded = false;
                                      _bottomTab = 0;
                                      if (_panelSnap == _MapPanelSnap.collapsed) {
                                        _panelSnap = _MapPanelSnap.half;
                                      }
                                      _expandedStopClusterKeys
                                        ..clear()
                                        ..add(cKey);
                                    });
                                    _fetchClusterEtas(cluster, db);
                                    _scrollToStopCluster(cKey, mergedStopClusters);
                                  },
                                  icon: const Icon(
                                    Icons.directions_bus_outlined,
                                    size: 13,
                                  ),
                                  label: Text(
                                    '路線及到站 (${clusterRoutes.length})',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    minimumSize: const Size(0, 28),
                                  ),
                                ),
                              ],
                            ),
                            if (_selectedClusterExpanded) ...[
                              const Divider(height: 10),
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxHeight: 150),
                                child: _buildClusterRoutesWidget(
                                  cluster,
                                  clusterRoutes,
                                  db,
                                  isLoadingEta: isLoadingEta,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  );
                }),
            ],
          ),
        ),

        // Collapsible Bottom Panel (3 snap points: collapsed, half ~45%, full ~90%)
        AnimatedPositioned(
          key: const Key('nearby_map_bottom_panel'),
          duration: animDuration,
          curve: Curves.easeOutCubic,
          left: 0,
          right: 0,
          bottom: 0,
          height: currentPanelH,
          child: Container(
            decoration: BoxDecoration(
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(16)),
              border: Border(top: BorderSide(color: t.border, width: 1)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.14),
                  blurRadius: 12,
                  offset: const Offset(0, -2),
                ),
              ],
            ),
            child: Material(
              color: t.surface,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(16)),
              clipBehavior: Clip.antiAlias,
              child: Column(
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onVerticalDragStart: (_) {
                    setState(() {
                      _isDraggingPanel = true;
                      _panelDragHeight = currentPanelH;
                    });
                  },
                  onVerticalDragUpdate: (details) {
                    setState(() {
                      final nextH =
                          (_panelDragHeight ?? currentPanelH) - details.delta.dy;
                      _panelDragHeight =
                          nextH.clamp(collapsedH, fullH).toDouble();
                    });
                  },
                  onVerticalDragEnd: (details) {
                    _snapPanelFromDrag(
                      _panelDragHeight ?? currentPanelH,
                      collapsedH,
                      halfH,
                      fullH,
                      details.primaryVelocity ?? 0.0,
                    );
                  },
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GestureDetector(
                          key: const Key('map_panel_handle'),
                          behavior: HitTestBehavior.opaque,
                          onTap: _togglePanelCollapsedHalf,
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.only(top: 10, bottom: 8),
                            alignment: Alignment.center,
                            child: Container(
                              width: 40,
                              height: 4,
                              decoration: BoxDecoration(
                                color: t.border,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: t.segmentBg,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            children: [
                              for (final entry in [
                                (0, '附近車站 (${mergedStopClusters.length})'),
                                (1, '特惠站 (${kMtrFareSavers.length})'),
                              ]) ...[
                                if (entry.$1 > 0) const SizedBox(width: 3),
                                Expanded(
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(8),
                                    onTap: () => _switchBottomTab(entry.$1),
                                    child: Container(
                                      height: 40,
                                      decoration: BoxDecoration(
                                        color: _bottomTab == entry.$1
                                            ? t.surface
                                            : Colors.transparent,
                                        borderRadius: BorderRadius.circular(8),
                                        border: _bottomTab == entry.$1
                                            ? Border.all(
                                                color: t.border,
                                                width: 1,
                                              )
                                            : null,
                                      ),
                                      alignment: Alignment.center,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                      ),
                                      child: Text(
                                        entry.$2,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: _bottomTab == entry.$1
                                              ? FontWeight.w700
                                              : FontWeight.w400,
                                          color: _bottomTab == entry.$1
                                              ? t.ink
                                              : t.muted,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, bodyBox) {
                      if (bodyBox.maxHeight < 1.0) {
                        return const SizedBox.shrink();
                      }
                      final isCollapsed =
                          _panelSnap == _MapPanelSnap.collapsed &&
                              !_isDraggingPanel;
                      final minBodyHeight = isFareSaverMode ? 120.0 : 170.0;
                      final panelBody = Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                            child: Column(
                              children: [
              if (!isFareSaverMode) ...[
                Row(
                  children: [
                    Text(
                      '步行範圍：${radius.round()}m',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    Expanded(
                      child: Slider(
                        value: radius.clamp(150, 1000),
                        min: 150,
                        max: 1000,
                        divisions: 17,
                        label: '${radius.round()}m',
                        onChanged: (v) => widget.onRadiusChanged(v),
                      ),
                    ),
                    FilterChip(
                      label: const Text('精簡顯示', style: TextStyle(fontSize: 11)),
                      selected: _majorHubsOnly,
                      visualDensity: VisualDensity.compact,
                      onSelected: (v) => setState(() => _majorHubsOnly = v),
                    ),
                  ],
                ),
                SizedBox(
                  width: double.infinity,
                  child: Builder(
                    builder: (context) {
                      final busSelected =
                          kBusTransportModes.any(_enabledModes.contains);
                      final mtrSelected =
                          kMtrTransportModes.any(_enabledModes.contains);
                      final ferrySelected =
                          kFerryTransportModes.any(_enabledModes.contains);
                      final allSelected = busSelected &&
                          mtrSelected &&
                          ferrySelected &&
                          kNonBusFilterModes.every(_enabledModes.contains);
                      return Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          FilterChip(
                            label:
                                const Text('全部', style: TextStyle(fontSize: 11)),
                            selected: allSelected,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) {
                              setState(() {
                                if (allSelected) {
                                  _enabledModes.clear();
                                } else {
                                  _enabledModes
                                    ..clear()
                                    ..addAll(kDefaultEnabledTransitModes);
                                }
                              });
                            },
                          ),
                          FilterChip(
                            label:
                                const Text('巴士', style: TextStyle(fontSize: 11)),
                            selected: busSelected,
                            visualDensity: VisualDensity.compact,
                            onSelected: (v) {
                              setState(() {
                                if (v) {
                                  _enabledModes.addAll(kBusTransportModes);
                                } else {
                                  _enabledModes.removeAll(kBusTransportModes);
                                }
                              });
                            },
                          ),
                          FilterChip(
                            label:
                                const Text('港鐵', style: TextStyle(fontSize: 11)),
                            selected: mtrSelected,
                            visualDensity: VisualDensity.compact,
                            onSelected: (v) {
                              setState(() {
                                if (v) {
                                  _enabledModes.addAll(kMtrTransportModes);
                                } else {
                                  _enabledModes.removeAll(kMtrTransportModes);
                                }
                              });
                            },
                          ),
                          for (final m in kNonBusFilterModes)
                            FilterChip(
                              label: Text(m.label,
                                  style: const TextStyle(fontSize: 11)),
                              selected: _enabledModes.contains(m),
                              visualDensity: VisualDensity.compact,
                              onSelected: (v) {
                                setState(() {
                                  if (v) {
                                    _enabledModes.add(m);
                                  } else {
                                    _enabledModes.remove(m);
                                  }
                                });
                              },
                            ),
                          FilterChip(
                            label:
                                const Text('渡輪', style: TextStyle(fontSize: 11)),
                            selected: ferrySelected,
                            visualDensity: VisualDensity.compact,
                            onSelected: (v) {
                              setState(() {
                                if (v) {
                                  _enabledModes.addAll(kFerryTransportModes);
                                } else {
                                  _enabledModes.removeAll(kFerryTransportModes);
                                }
                              });
                            },
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ] else ...[
                const SizedBox(height: 8),
                SizedBox(
                  height: 34,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: FilterChip(
                          avatar: Icon(
                            Icons.near_me_outlined,
                            size: 14,
                            color: _fsSortByNearest && gps != null
                                ? colorScheme.primary
                                : null,
                          ),
                          label: const Text('最近優先', style: TextStyle(fontSize: 12)),
                          selected: _fsSortByNearest && gps != null,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) {
                            if (gps == null) {
                              _locateMe();
                            } else {
                              setState(() => _fsSortByNearest = !_fsSortByNearest);
                            }
                          },
                        ),
                      ),
                      for (final region in kFareSaverRegions) ...[
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(
                              region == '全部'
                                  ? '全部 (${kMtrFareSavers.length})'
                                  : region,
                              style: const TextStyle(fontSize: 12),
                            ),
                            selected: _fsSelectedRegion == region,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) =>
                                setState(() => _fsSelectedRegion = region),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
                              ],
                            ),
                          ),
                          // Bottom List
                          Expanded(
                            child: _bottomTab == 0
              ? (mergedStopClusters.isEmpty
                  ? Center(
                      child: Text(
                        '此範圍內未找到車站，請調大搜尋範圍',
                        style: TextStyle(fontSize: 14, color: AppTokens.of(context).muted),
                      ),
                    )
                  : SingleChildScrollView(
                      key: const PageStorageKey<String>('nearby_map_stop_list'),
                      controller: _stopListScrollCtrl,
                      padding: EdgeInsets.only(
                        bottom: MediaQuery.paddingOf(context).bottom + 108,
                      ),
                      child: Builder(
                        builder: (context) {
                          final t = AppTokens.of(context);
                          return Column(
                            children: [
                              for (int idx = 0; idx < mergedStopClusters.length; idx++) ...[
                                if (idx > 0)
                                  Divider(
                                    height: 1,
                                    thickness: 1,
                                    color: t.divider,
                                  ),
                                Builder(builder: (context) {
                                  final cluster = mergedStopClusters[idx];
                                  final rep = cluster.representativeStop;
                                  final d = cluster.minDistM.round();
                                  final walkMins = (d / 75).clamp(1, 30).round();
                                  final cKey = _clusterKey(cluster);
                                  final isExpanded = _expandedStopClusterKeys.contains(cKey);
                                  final isLoadingEta = _loadingClusterKeys.contains(cKey);
                                  final clusterRoutes = _routeEntriesForCluster(cluster, db);
                                  final distinctLabels = _distinctRouteLabelsForCluster(cluster, db);
                                  final singleRouteNo = !cluster.hasMtr && distinctLabels.length == 1
                                      ? distinctLabels.first
                                      : null;
                                  final routeSummary =
                                      NearbyMapTab.formatRoutePreview3Plus(distinctLabels);

                                  return Column(
                                    children: [
                                      ListTile(
                                        key: _stopClusterItemKeys.putIfAbsent(
                                          cKey,
                                          () => GlobalKey(),
                                        ),
                                        contentPadding: const EdgeInsets.symmetric(
                                          horizontal: 16,
                                          vertical: 4,
                                        ),
                                        leading: Container(
                                          constraints: const BoxConstraints(
                                            minWidth: 40,
                                            minHeight: 38,
                                          ),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: _colorForStop(rep),
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            children: [
                                              Icon(
                                                _iconForStop(rep),
                                                size: 13,
                                                color: _onColorForStop(rep),
                                              ),
                                              const SizedBox(height: 1),
                                              Text(
                                                singleRouteNo ??
                                                    (cluster.stops.length > 1
                                                        ? '${cluster.stops.length}站'
                                                        : _badgeLabelForStop(rep)),
                                                style: TextStyle(
                                                  fontSize: singleRouteNo != null ? 10.5 : 10,
                                                  height: 1.05,
                                                  fontWeight: FontWeight.w900,
                                                  color: _onColorForStop(rep),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        title: Text(
                                          rep.nameZh,
                                          style: TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w700,
                                            color: t.ink,
                                          ),
                                        ),
                                        subtitle: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (routeSummary.isNotEmpty)
                                              Text(
                                                routeSummary,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  color: t.muted,
                                                ),
                                              ),
                                            Text(
                                              cluster.stops.length > 1
                                                  ? '${cluster.operatorSummary} · ${AppStrings.mergedStopSubtitle(cluster.stops.length, clusterRoutes.length)} · $d 米'
                                                  : '${cluster.operatorSummary} · $d 米',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: t.muted,
                                              ),
                                            ),
                                          ],
                                        ),
                                        trailing: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              '$walkMins 分',
                                              style: TextStyle(
                                                fontSize: rep.isMtr ? 16 : 15,
                                                fontWeight: rep.isMtr
                                                    ? FontWeight.w900
                                                    : FontWeight.w700,
                                                color: rep.isMtr ? t.positive : t.ink,
                                                fontFeatures: const [
                                                  FontFeature.tabularFigures()
                                                ],
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            Icon(
                                              isExpanded
                                                  ? Icons.expand_less
                                                  : Icons.expand_more,
                                              size: 18,
                                              color: t.subtle,
                                            ),
                                          ],
                                        ),
                                        onTap: () {
                                          setState(() {
                                            _selectedCluster = cluster;
                                            _selectedClusterExpanded = false;
                                            if (isExpanded) {
                                              _expandedStopClusterKeys.remove(cKey);
                                            } else {
                                              _expandedStopClusterKeys.add(cKey);
                                            }
                                          });
                                          if (!isExpanded) {
                                            _fetchClusterEtas(cluster, db);
                                          }
                                          try {
                                            _mapController.move(LatLng(cluster.lat, cluster.lng), 16.5);
                                          } catch (_) {}
                                        },
                                      ),
                                      if (isExpanded)
                                        Padding(
                                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                                          child: _buildClusterRoutesWidget(
                                            cluster,
                                            clusterRoutes,
                                            db,
                                            isLoadingEta: isLoadingEta,
                                          ),
                                        ),
                                    ],
                                  );
                                }),
                              ],
                            ],
                          );
                        },
                      ),
                    ))
              : _buildFareSaverList(colorScheme, fareSavers),
                          ),
                        ],
                      );
                      final content = IgnorePointer(
                        ignoring: isCollapsed,
                        child: AnimatedOpacity(
                          opacity: isCollapsed ? 0.0 : 1.0,
                          duration: const Duration(milliseconds: 140),
                          child: bodyBox.maxHeight < minBodyHeight
                              ? ClipRect(
                                  child: OverflowBox(
                                    alignment: Alignment.topCenter,
                                    minHeight: minBodyHeight,
                                    maxHeight: minBodyHeight,
                                    child: panelBody,
                                  ),
                                )
                              : panelBody,
                        ),
                      );
                      return content;
                    },
                  ),
                ),
              ],
            ),
          ),
          ),
        ),
          ],
        );
      },
    );
  }

  // ignore: unused_element
  Widget _buildNearbyRoutesList(
    BuildContext context,
    List<(DbRoute, DbStop, double)> nearbyRoutes,
    TransitDatabase db,
  ) {
    if (nearbyRoutes.isEmpty) {
      return const Center(child: Text('此範圍內暫無服務中路線，請調大搜尋範圍'));
    }
    return ListView.separated(
      key: const PageStorageKey<String>('nearby_map_route_list'),
      controller: _routeListScrollCtrl,
      padding: EdgeInsets.only(
        bottom: MediaQuery.paddingOf(context).bottom + 108,
      ),
      itemCount: nearbyRoutes.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, idx) {
        final r = nearbyRoutes[idx].$1;
        final nearStop = nearbyRoutes[idx].$2;
        final distM = nearbyRoutes[idx].$3.round();
        final fullFare = r.fares.isNotEmpty ? r.fares.first : 0.0;
        final badge = RouteLabel.badgeSpec(r);
        final shortDest = RouteLabel.shortStopName(r.destZh, r.mode).short;
        final shortNear = RouteLabel.shortStopName(nearStop.nameZh, r.mode).short;

        return ListTile(
          key: r == _lastTappedRoute ? _lastTappedRouteKey : null,
          dense: true,
          leading: TransportModeBadge(
            mode: r.mode,
            backgroundColor: badge.backgroundColor,
            textColor: badge.foregroundColor,
            width: 62,
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
            borderRadius: 6,
            fontSize: 11,
            text: badge.text,
          ),
          title: Text(
            '往 $shortDest',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
          ),
          subtitle: Text(
            '最近站：$shortNear (${distM}m) · ${r.scheduleSummary}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11),
          ),
          trailing: fullFare > 0
              ? Text('\$${fullFare.toStringAsFixed(1)}',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12))
              : const Icon(Icons.chevron_right, size: 18),
          onTap: () => _openRouteDetail(
            r,
            listCtrl: _routeListScrollCtrl,
            focusPoint: LatLng(nearStop.lat, nearStop.lng),
          ),
        );
      },
    );
  }

  Widget _buildFareSaverList(ColorScheme colorScheme, List<MtrFareSaver> savers) {
    final t = AppTokens.of(context);
    if (savers.isEmpty) {
      return Center(
        child: Text(
          '找不到符合條件的港鐵特惠站',
          style: TextStyle(fontSize: 13, color: t.muted),
        ),
      );
    }
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(
        16,
        6,
        16,
        108 + MediaQuery.paddingOf(context).bottom,
      ),
      itemCount: savers.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final fs = savers[index];
        final isSelected = _selectedFareSaverId == fs.id;
        final distM = _fsDistanceMeters(fs);

        return Container(
          decoration: BoxDecoration(
            color: t.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected ? OperatorColors.mtrBrand : t.border,
              width: isSelected ? 1.5 : 1,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _focusFareSaverOnMap(fs),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          color: OperatorColors.mtrBrand,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                '-\$${fs.discountHkd}',
                                style: const TextStyle(
                                  color: OperatorColors.onMtrBrand,
                                  fontSize: 18,
                                  height: 1.0,
                                  fontWeight: FontWeight.w900,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                              const SizedBox(height: 2),
                              const Text(
                                '特惠',
                                style: TextStyle(
                                  color: OperatorColors.onMtrBrand,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              fs.nameZh,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: t.ink,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              fs.spotDetail,
                              style: TextStyle(
                                fontSize: 13,
                                color: t.muted,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text.rich(
                              TextSpan(
                                text: '適用入閘站：',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: t.muted,
                                ),
                                children: [
                                  TextSpan(
                                    text: fs.stationNamesZh.join(' · '),
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: t.ink,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (fs.note != null) ...[
                              const SizedBox(height: 4),
                              Text(
                                fs.note!,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: t.muted,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        distM != null ? _formatDistance(distM) : fs.region,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight:
                              distM != null ? FontWeight.w700 : FontWeight.w400,
                          color: distM != null ? t.brand : t.muted,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  if (isSelected) ...[
                    Divider(height: 16, color: t.divider),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => widget.onPickPlaceForPlanner(
                              fs.toTransitPlace(),
                              true,
                            ),
                            icon: const Icon(Icons.trip_origin, size: 14),
                            label: const Text(
                              '設為起點',
                              style: TextStyle(fontSize: 12),
                            ),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => widget.onPickPlaceForPlanner(
                              fs.toTransitPlace(),
                              false,
                            ),
                            icon: const Icon(Icons.flag_outlined, size: 14),
                            label: const Text(
                              '設為目的地',
                              style: TextStyle(fontSize: 12),
                            ),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildClusterRoutesWidget(
    StopCluster cluster,
    List<({(DbRoute, DbStop) primary, List<(DbRoute, DbStop)> variants})>
        clusterRoutes,
    TransitDatabase db, {
    required bool isLoadingEta,
  }) {
    if (clusterRoutes.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 6),
        child: Text(
          '此站暫無符合篩選條件的路線',
          style: TextStyle(fontSize: 11, color: Colors.grey),
        ),
      );
    }

    final grouped = <TransportMode,
        List<({(DbRoute, DbStop) primary, List<(DbRoute, DbStop)> variants})>>{};
    for (final entry in clusterRoutes) {
      (grouped[entry.primary.$1.mode] ??= []).add(entry);
    }

    final unloadedCount = clusterRoutes
        .where((e) =>
            !_clusterRouteEtas.containsKey(_clusterRouteEtaKey(e.primary.$2, e.primary.$1)))
        .length;

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (unloadedCount > 0 &&
            !isLoadingEta &&
            notification.metrics.pixels >= notification.metrics.maxScrollExtent - 80) {
          _fetchClusterEtas(cluster, db);
        }
        return false;
      },
      child: SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '各公司路線及到站時間 (${clusterRoutes.length})',
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: isLoadingEta
                    ? null
                    : () => _fetchClusterEtas(cluster, db, forceRefresh: true),
                icon: isLoadingEta
                    ? const SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      )
                    : const Icon(Icons.refresh, size: 13),
                label: Text(
                  isLoadingEta ? '載入中...' : '更新到站',
                  style: const TextStyle(fontSize: 10.5),
                ),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: const Size(0, 26),
                ),
              ),
            ],
          ),
          for (final entry in grouped.entries) ...[
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 2),
              child: Text(
                entry.key.label,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: entry.key.color,
                ),
              ),
            ),
            for (final item in entry.value)
              Builder(builder: (context) {
                final r = item.primary.$1;
                final st = item.primary.$2;
                final variants = item.variants;
                final etaKey = _clusterRouteEtaKey(st, r);
                final etas = _clusterRouteEtas[etaKey];
                final isRowLoading = _loadingRouteEtaKeys.contains(etaKey);
                final etaLabel = etas == null
                    ? (isRowLoading ? '查詢中...' : '點擊載入')
                    : (etas.isEmpty
                        ? '暫無班次'
                        : etas.take(2).map((e) => e.formatShort()).join(' / '));
                final badge = RouteLabel.badgeSpec(r);
                final shortDest = RouteLabel.shortStopName(r.destZh, r.mode).short;
                final vKey = '${_clusterKey(cluster)}|${TransitDatabase.routeDedupeKey(r)}';
                final isVariantsExpanded = _expandedVariantKeys.contains(vKey);

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    InkWell(
                      key: r == _lastTappedRoute ? _lastTappedRouteKey : null,
                      onTap: () => _openRouteDetail(
                        r,
                        listCtrl: _stopListScrollCtrl,
                        focusPoint: LatLng(cluster.lat, cluster.lng),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(
                          children: [
                            TransportModeBadge(
                              mode: r.mode,
                              backgroundColor: badge.backgroundColor,
                              textColor: badge.foregroundColor,
                              width: 48,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 4, vertical: 2),
                              borderRadius: 4,
                              fontSize: 10,
                              text: badge.text,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '往 $shortDest',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            ),
                            const SizedBox(width: 6),
                            GestureDetector(
                              onTap: etas == null && !isRowLoading
                                  ? () => _fetchSingleRouteEta(st, r, db)
                                  : null,
                              child: Text(
                                etaLabel,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: etas != null && etas.isNotEmpty
                                      ? const Color(0xFF059669)
                                      : (etas == null && !isRowLoading
                                          ? Theme.of(context).colorScheme.primary
                                          : Colors.grey),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if ((_mergedRoutePeers[etaKey] ?? const []).isNotEmpty) ...[
                      Builder(builder: (context) {
                        final extraStops = db.extraStopsForPeers(
                          r,
                          st,
                          _mergedRoutePeers[etaKey]!,
                          isEn: false,
                        );
                        if (extraStops.isEmpty) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(left: 54, bottom: 2),
                          child: Text(
                            AppStrings.extraStopsHint(extraStops, isEn: false),
                            maxLines: 2,
                            softWrap: true,
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                          ),
                        );
                      }),
                    ],
                    if (variants.isNotEmpty) ...[
                      InkWell(
                        onTap: () {
                          final willExpand = !isVariantsExpanded;
                          setState(() {
                            if (willExpand) {
                              _expandedVariantKeys.add(vKey);
                            } else {
                              _expandedVariantKeys.remove(vKey);
                            }
                          });
                          if (willExpand) {
                            for (final v in variants) {
                              _fetchSingleRouteEta(v.$2, v.$1, db);
                            }
                          }
                        },
                        child: Padding(
                          padding: const EdgeInsets.only(left: 54, bottom: 3),
                          child: Row(
                            children: [
                              Icon(
                                isVariantsExpanded
                                    ? Icons.expand_less
                                    : Icons.expand_more,
                                size: 14,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                              const SizedBox(width: 2),
                              Expanded(
                                child: Text(
                                  '另有 ${variants.length} 個特別班次（起點：${variants.map((v) => PlaceNames.instance.display(v.$1.origZh)).toSet().take(2).join('、')}）',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: Theme.of(context).colorScheme.primary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (isVariantsExpanded)
                        for (final v in variants)
                          Builder(builder: (context) {
                            final vr = v.$1;
                            final vst = v.$2;
                            final vEtaKey = _clusterRouteEtaKey(vst, vr);
                            final vEtas = _clusterRouteEtas[vEtaKey];
                            final vLoading = _loadingRouteEtaKeys.contains(vEtaKey);
                            final vEtaLabel = vEtas == null
                                ? (vLoading ? '查詢中...' : '點擊載入')
                                : (vEtas.isEmpty
                                    ? '暫無班次'
                                    : vEtas.take(2).map((e) => e.formatShort()).join(' / '));
                            return InkWell(
                              key: vr == _lastTappedRoute ? _lastTappedRouteKey : null,
                              onTap: () => _openRouteDetail(
                                vr,
                                listCtrl: _stopListScrollCtrl,
                                focusPoint: LatLng(cluster.lat, cluster.lng),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(54, 2, 0, 3),
                                child: Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 4, vertical: 1),
                                      decoration: BoxDecoration(
                                        color: Colors.grey.withValues(alpha: 0.18),
                                        borderRadius: BorderRadius.circular(3),
                                      ),
                                      child: Text(
                                        '班次 ${vr.serviceType}',
                                        style: const TextStyle(fontSize: 9.5),
                                      ),
                                    ),
                                    const SizedBox(width: 5),
                                    Expanded(
                                      child: Text(
                                        '${PlaceNames.instance.display(vr.origZh)} → ${PlaceNames.instance.display(vr.destZh)}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          color: Theme.of(context).hintColor,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    GestureDetector(
                                      onTap: vEtas == null && !vLoading
                                          ? () => _fetchSingleRouteEta(vst, vr, db)
                                          : null,
                                      child: Text(
                                        vEtaLabel,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                          color: vEtas != null && vEtas.isNotEmpty
                                              ? const Color(0xFF059669)
                                              : Colors.grey,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }),
                    ],
                  ],
                );
              }),
          ],
          if (unloadedCount > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Center(
                child: TextButton(
                  onPressed: isLoadingEta
                      ? null
                      : () => _fetchClusterEtas(cluster, db),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(0, 26),
                  ),
                  child: Text(
                    isLoadingEta
                        ? '載入下一批中...'
                        : '載入更多到站時間（餘 $unloadedCount 條）',
                    style: const TextStyle(fontSize: 11),
                  ),
                ),
              ),
            ),
        ],
      ),
      ),
    );
  }
}
