import '../services/place_names.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../l10n/app_strings.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../models/transit_models.dart';
import '../services/app_prefs.dart';
import '../services/local_pmtiles_provider.dart';
import '../services/map_pmtiles_installer.dart';
import '../services/bbi_rule_engine.dart';
import '../services/ferry_fare_service.dart';
import '../services/hk_gov_api.dart';
import '../services/location_service.dart';
import '../services/route_bbi_summary.dart';
import '../services/route_geometry_service.dart';
import '../services/route_label.dart';
import '../services/transit_database.dart';
import '../theme/app_tokens.dart';
import '../widgets/ferry_timetable_section.dart';
import '../widgets/hk_map_tiles.dart';

class RouteDetailScreen extends StatefulWidget {
  final DbRoute route;
  final LatLng? userGpsLocation;
  final void Function(TransitPlace place, bool isOrigin)? onPickPlaceForPlanner;
  final int? boardingStopIdx;
  final String? boardingStopId;
  final String? alightingStopId;
  final String? boardingStopName;
  final String? alightingStopName;
  final bool initialExpandBbi;
  final String? initialStopId;
  final DateTime Function()? nowHkProvider;

  const RouteDetailScreen({
    super.key,
    required this.route,
    this.userGpsLocation,
    this.onPickPlaceForPlanner,
    this.boardingStopIdx,
    this.boardingStopId,
    this.alightingStopId,
    this.boardingStopName,
    this.alightingStopName,
    this.initialExpandBbi = false,
    this.initialStopId,
    this.nowHkProvider,
  });

  static ({LatLng center, double zoom}) resolveInitialMapView(
    List<LatLng> points,
    int? boardingDisplayIdx,
  ) {
    if (points.isEmpty) {
      return (center: const LatLng(22.3193, 114.1694), zoom: 12.8);
    }
    if (boardingDisplayIdx != null &&
        boardingDisplayIdx >= 0 &&
        boardingDisplayIdx < points.length) {
      return (center: points[boardingDisplayIdx], zoom: 15.8);
    }
    return (center: points.first, zoom: 15.0);
  }

  /// Collapses consecutive duplicate stops in a route's stop sequence for cleaner
  /// display (e.g. KMB interchange alighting+boarding bays like 屯門公路轉車站 /
  /// 大欖隧道轉車站 / 城門隧道轉車站 / 青沙公路轉車站, and twin terminus bays like
  /// 屯門站總站 / 沙田站巴士總站 / 藍田站 (落客站) + 藍田站).
  ///
  /// Keeps the boarding bay (later entry) for mid-route interchanges so ETA/fare
  /// lookups target the boarding platform, and prefers non-`(落客站)` naming.
  static List<({int rawPos, DbStop stop})> collapseConsecutiveStops(
    DbRoute r,
    List<DbStop> allStops,
  ) {
    final result = <({int rawPos, DbStop stop})>[];
    final total = r.stopIndices.length;
    for (int pos = 0; pos < total; pos++) {
      final sIdx = r.stopIndices[pos];
      if (sIdx < 0 || sIdx >= allStops.length) continue;
      final st = allStops[sIdx];

      if (result.isNotEmpty) {
        final prev = result.last;
        final prevName = prev.stop.nameZh.trim();
        final curName = st.nameZh.trim();
        final isSameExact = prev.stop.idx == st.idx || prevName == curName;
        final isTerminusPair = pos == total - 1 &&
            DbRoute.normalizeTerminusStem(prevName).isNotEmpty &&
            DbRoute.normalizeTerminusStem(prevName) ==
                DbRoute.normalizeTerminusStem(curName);

        if (isSameExact || isTerminusPair) {
          // Prefer non-alighting stop name; for mid-route interchange pairs
          // (alighting bay followed by boarding bay), prefer the later (boarding) bay.
          final prevIsAlighting = prevName.contains('落客');
          final curIsAlighting = curName.contains('落客');
          if (curIsAlighting && !prevIsAlighting) {
            // Keep prev
          } else {
            result[result.length - 1] = (rawPos: pos, stop: st);
          }
          continue;
        }
      }
      result.add((rawPos: pos, stop: st));
    }
    return result;
  }

  @override
  State<RouteDetailScreen> createState() => _RouteDetailScreenState();
}

class _RouteDetailScreenState extends State<RouteDetailScreen>
    with WidgetsBindingObserver {
  final MapController _mapController = MapController();
  final TextEditingController _bbiSearchController = TextEditingController();
  late DbRoute _currentRoute;
  late List<RouteBbiDisplayItem> _cachedBbiItems;
  String _bbiSearchQuery = '';
  bool _showAllBbi = false;
  int? _selectedStopPos;
  final Map<int, List<EtaEntry>> _stopEtas = {};
  final Set<int> _loadingEtaPos = {};
  final Set<int> _etaErrorPos = {};
  final bool _showMap = true;
  Timer? _etaPollTimer;
  bool _isForeground = true;
  DbRoute? _oppositeRoute;
  LatLng? _currentGpsLocation;
  bool _locating = false;
  List<LatLng>? _routeGeometry;
  int _mapZoomBucket = 1;
  List<Polyline>? _memoPolylines;
  String? _memoPolylinesKey;
  List<Marker>? _memoArrowMarkers;
  String? _memoArrowKey;
  List<Marker>? _memoStopMarkers;
  String? _memoStopKey;
  @visibleForTesting
  int debugStopMarkerBuildCount = 0;
  final GlobalKey _boardingStopKey = GlobalKey();
  final GlobalKey _bbiSectionKey = GlobalKey();

  void _loadRouteGeometry() {
    RouteGeometryService.instance.ensureLoaded().then((_) {
      if (!mounted) return;
      final geom = RouteGeometryService.instance.getSimplifiedGeometry(
        _currentRoute,
        zoom: _mapZoomBucket == 0 ? 11.5 : (_mapZoomBucket == 1 ? 13.5 : 15.5),
      );
      if (!identical(geom, _routeGeometry)) {
        setState(() => _routeGeometry = geom);
      }
    });
  }

  List<Marker> _buildDirectionArrowMarkers(List<LatLng> path) {
    if (path.length < 2) return const [];
    const dist = Distance();
    const stepMeters = 220.0;
    const maxArrows = 60;
    final markers = <Marker>[];
    double accum = 0.0;

    for (int i = 0; i < path.length - 1; i++) {
      final a = path[i];
      final b = path[i + 1];
      final seg = dist.as(LengthUnit.Meter, a, b);
      if (seg < 1.0) continue;
      accum += seg;
      if (accum >= stepMeters) {
        accum = 0.0;
        final mid = LatLng(
          (a.latitude + b.latitude) / 2,
          (a.longitude + b.longitude) / 2,
        );
        final dLat = b.latitude - a.latitude;
        final dLng = (b.longitude - a.longitude) *
            math.cos(mid.latitude * math.pi / 180.0);
        // Icons.navigation points up (North = 0 rad); atan2(dLng, dLat) is clockwise from North.
        final angle = math.atan2(dLng, dLat);
        markers.add(
          Marker(
            point: mid,
            width: 14,
            height: 14,
            child: IgnorePointer(
              child: Transform.rotate(
                angle: angle,
                child: const Icon(
                  Icons.navigation,
                  size: 11,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        );
        if (markers.length >= maxArrows) break;
      }
    }
    return markers;
  }

  LocalPmTilesVectorTileProvider? _vectorProvider;
  Widget? _vectorLayer;

  @override
  void initState() {
    super.initState();
    _currentRoute = widget.route;
    if (HkMapTiles.useVectorMap) {
      _initVectorMap();
    }
    if (!FerryFareService.instance.isLoaded) {
      FerryFareService.instance.ensureLoaded().then((_) {
        if (mounted) setState(() {});
      });
    }
    _loadRouteGeometry();
    _currentGpsLocation = widget.userGpsLocation;
    final db = TransitDatabase.instance;
    _oppositeRoute = db.findOppositeRoute(_currentRoute);
    _cachedBbiItems = resolveRouteBbiDetailItems(
      _currentRoute,
      kmbBbi: db.kmbBbi,
      routes: db.routes,
    );
    if (widget.initialStopId != null && widget.boardingStopIdx == null) {
      final db = TransitDatabase.instance;
      for (final entry in RouteDetailScreen.collapseConsecutiveStops(_currentRoute, db.stops)) {
        if (entry.stop.stopId == widget.initialStopId) {
          _selectedStopPos = entry.rawPos;
          break;
        }
      }
    }
    WidgetsBinding.instance.addObserver(this);
    AppPrefs.instance.addListener(_onPrefsChanged);
    _startForegroundPolling();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.initialExpandBbi) {
        final bbiCtx = _bbiSectionKey.currentContext;
        if (bbiCtx != null) {
          Scrollable.ensureVisible(
            bbiCtx,
            alignment: 0.0,
            duration: Duration.zero,
          );
          return;
        }
      }
      final ctx = _boardingStopKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx, alignment: 0.0, duration: Duration.zero);
      }
    });
  }

  void _zoomBy(double delta) {
    try {
      final cam = _mapController.camera;
      final next = (cam.zoom + delta).clamp(10.5, 20.0);
      _mapController.move(cam.center, next);
    } catch (_) {}
  }

  void _fitWholeRoute(List<LatLng> points) {
    if (points.length < 2) return;
    try {
      final bounds = LatLngBounds.fromPoints(points);
      _mapController.fitCamera(
        CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(24)),
      );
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
      setState(() => _currentGpsLocation = pt);
      try {
        _mapController.move(pt, 15.5);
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

  Future<void> _initVectorMap() async {
    try {
      final result = HkMapTiles.pmtilesInstallerOverrideForTesting != null
          ? await HkMapTiles.pmtilesInstallerOverrideForTesting!()
          : await const MapPmTilesInstaller().ensureInstalled();
      if (!result.ok || result.filePath == null) return;
      if (HkMapTiles.vectorLayerFactoryOverrideForTesting != null) {
        final layer = await HkMapTiles.vectorLayerFactoryOverrideForTesting!(
          result.filePath!,
        );
        if (!mounted) return;
        setState(() => _vectorLayer = layer);
        return;
      }
      final provider = await LocalPmTilesVectorTileProvider.open(result.filePath!);
      final layer = await HkMapTiles.buildVectorLayer(
        provider: provider,
        labelLang: 'tc',
      );
      if (!mounted) {
        provider.dispose();
        return;
      }
      setState(() {
        _vectorProvider = provider;
        _vectorLayer = layer;
      });
    } catch (_) {
      // Automatic fallback to LandsD raster layers.
    }
  }

  @override
  void dispose() {
    _vectorProvider?.dispose();
    _etaPollTimer?.cancel();
    _bbiSearchController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    AppPrefs.instance.removeListener(_onPrefsChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isForeground = state == AppLifecycleState.resumed;
    if (_isForeground) {
      _startForegroundPolling();
    } else {
      _etaPollTimer?.cancel();
      _etaPollTimer = null;
    }
  }

  DateTime _lastInteractionAt = DateTime.now();
  bool _isPollingPausedForIdle = false;

  void _onUserInteraction() {
    _lastInteractionAt = DateTime.now();
    if (_isPollingPausedForIdle && mounted && _isForeground && !AppPrefs.instance.ecoDataSaver) {
      _isPollingPausedForIdle = false;
      final pos = _selectedStopPos;
      if (pos != null) {
        _fetchEtaForPosition(pos);
      } else {
        _startForegroundPolling();
      }
    }
  }

  void _startForegroundPolling() {
    _etaPollTimer?.cancel();
    _etaPollTimer = null;
    if (!mounted || !_isForeground || AppPrefs.instance.ecoDataSaver) return;
    if (DateTime.now().difference(_lastInteractionAt) >= const Duration(minutes: 2)) {
      _isPollingPausedForIdle = true;
      return;
    }

    int delaySec = 60;
    final pos = _selectedStopPos;
    if (pos != null) {
      final etas = _stopEtas[pos];
      if (etas != null && etas.isNotEmpty && etas.first.minutes <= 3) {
        delaySec = 45;
      }
    }

    _etaPollTimer = Timer(Duration(seconds: delaySec), () async {
      if (!mounted || !_isForeground || AppPrefs.instance.ecoDataSaver) return;
      if (DateTime.now().difference(_lastInteractionAt) >= const Duration(minutes: 2)) {
        _isPollingPausedForIdle = true;
        return;
      }
      final currentPos = _selectedStopPos;
      if (currentPos != null) {
        await _fetchEtaForPosition(currentPos);
      }
      if (mounted && _isForeground && !AppPrefs.instance.ecoDataSaver) {
        _startForegroundPolling();
      }
    });
  }

  void _onPrefsChanged() {
    if (mounted) setState(() {});
  }

  void _switchDirection(DbRoute opposite) {
    final db = TransitDatabase.instance;
    setState(() {
      _currentRoute = opposite;
      _routeGeometry = null;
      _loadRouteGeometry();
      _oppositeRoute = db.findOppositeRoute(opposite);
      _cachedBbiItems = resolveRouteBbiDetailItems(
        opposite,
        kmbBbi: db.kmbBbi,
        routes: db.routes,
      );
      _bbiSearchController.clear();
      _bbiSearchQuery = '';
      _showAllBbi = false;
      _selectedStopPos = null;
      _stopEtas.clear();
      _loadingEtaPos.clear();
    });
    _startForegroundPolling();
    if (_showMap && opposite.stopIndices.isNotEmpty) {
      final firstStop = db.stops[opposite.stopIndices.first];
      try {
        _mapController.move(LatLng(firstStop.lat, firstStop.lng), 15.0);
      } catch (_) {}
    }
  }

  Future<void> _fetchEtaForPosition(int pos) async {
    if (_loadingEtaPos.contains(pos)) return;
    final db = TransitDatabase.instance;
    final r = _currentRoute;
    if (pos < 0 || pos >= r.stopIndices.length) return;
    final s = db.stops[r.stopIndices[pos]];

    setState(() => _loadingEtaPos.add(pos));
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
      adultFare: r.fareAtPosition(
        pos,
        hkTime: widget.nowHkProvider?.call() ?? TransitDatabase.nowHongKong(),
        holidays: db.holidays,
      ),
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
      if (!mounted || _currentRoute.idx != r.idx) return;
      setState(() {
        _loadingEtaPos.remove(pos);
        _etaErrorPos.remove(pos);
        _stopEtas[pos] = etas;
      });
      if (_selectedStopPos == pos) {
        _startForegroundPolling();
      }
    } catch (e) {
      debugPrint('[RouteDetail] ETA fetch failed: $e');
      if (!mounted || _currentRoute.idx != r.idx) return;
      setState(() {
        _loadingEtaPos.remove(pos);
        _etaErrorPos.add(pos);
      });
    }
  }

  List<(int displayIdx, String stopName, double fare)> _extractSectionFares(
    DbRoute r,
    List<({int rawPos, DbStop stop})> displayStops, {
    DateTime? hkTime,
    Set<String>? holidays,
  }) {
    final active = r.activeFaresAt(hkTime: hkTime, holidays: holidays);
    if (r.mode == TransportMode.mtr || active.length <= 1) return [];
    if (displayStops.isEmpty) return [];
    final out = <(int, String, double)>[];
    double prev = r.fareAtPosition(
      displayStops.first.rawPos,
      hkTime: hkTime,
      holidays: holidays,
    );
    for (int i = 1; i < displayStops.length; i++) {
      final f = r.fareAtPosition(
        displayStops[i].rawPos,
        hkTime: hkTime,
        holidays: holidays,
      );
      if (f > 0 && f < prev - 0.05) {
        out.add((i, displayStops[i].stop.nameZh, f));
        prev = f;
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final db = TransitDatabase.instance;
    final prefs = AppPrefs.instance;
    final r = _currentRoute;
    final opposite = _oppositeRoute;
    final isFav = prefs.isRouteFavorite(r);
    final displayStops = RouteDetailScreen.collapseConsecutiveStops(r, db.stops);
    final stops = displayStops.map((e) => e.stop).toList();
    final points = stops.map((s) => LatLng(s.lat, s.lng)).toList();

    int? boardingDisplayIdx;
    int? alightingDisplayIdx;
    if (r.idx == widget.route.idx && stops.isNotEmpty) {
      String normStop(String s) => s
          .trim()
          .replaceAll('（', '(')
          .replaceAll('）', ')')
          .replaceAll(RegExp(r'\s+'), '')
          .replaceAll(RegExp(r'站$'), '');

      bool nameMatches(DbStop st, String? target) {
        if (target == null || target.trim().isEmpty) return false;
        final a = st.nameZh.trim();
        final b = target.trim();
        if (a == b) return true;
        final na = normStop(a);
        final nb = normStop(b);
        if (na.isNotEmpty && na == nb) return true;
        final sa = DbRoute.normalizeTerminusStem(a);
        final sb = DbRoute.normalizeTerminusStem(b);
        return sa.isNotEmpty && sa == sb;
      }

      if (widget.boardingStopIdx != null) {
        for (int i = 0; i < stops.length; i++) {
          if (stops[i].idx == widget.boardingStopIdx) {
            boardingDisplayIdx = i;
            break;
          }
        }
      }
      if (boardingDisplayIdx == null && widget.boardingStopId != null) {
        for (int i = 0; i < stops.length; i++) {
          if (stops[i].stopId == widget.boardingStopId) {
            boardingDisplayIdx = i;
            break;
          }
        }
      }
      if (boardingDisplayIdx == null && widget.boardingStopName != null) {
        for (int i = 0; i < stops.length; i++) {
          if (nameMatches(stops[i], widget.boardingStopName)) {
            boardingDisplayIdx = i;
            break;
          }
        }
      }

      final startSearch = boardingDisplayIdx != null ? boardingDisplayIdx + 1 : 0;
      if (widget.alightingStopId != null) {
        for (int i = startSearch; i < stops.length; i++) {
          if (stops[i].stopId == widget.alightingStopId) {
            alightingDisplayIdx = i;
            break;
          }
        }
      }
      if (alightingDisplayIdx == null && widget.alightingStopName != null) {
        for (int i = startSearch; i < stops.length; i++) {
          if (nameMatches(stops[i], widget.alightingStopName)) {
            alightingDisplayIdx = i;
            break;
          }
        }
      }
    }

    int? focusDisplayIdx;
    if (boardingDisplayIdx == null &&
        widget.initialStopId != null &&
        r.idx == widget.route.idx) {
      for (int i = 0; i < stops.length; i++) {
        if (stops[i].stopId == widget.initialStopId) {
          focusDisplayIdx = i;
          break;
        }
      }
    }

    final bbiItems = _cachedBbiItems;
    final nowHk = widget.nowHkProvider?.call() ?? TransitDatabase.nowHongKong();
    final sectionTiers = _extractSectionFares(
      r,
      displayStops,
      hkTime: nowHk,
      holidays: db.holidays,
    );
    final sectionStartPositions = {for (final t in sectionTiers) t.$1: t.$3};
    final colorScheme = Theme.of(context).colorScheme;
    final fullFare = r.fullFareAt(hkTime: nowHk, holidays: db.holidays);
    final isHolidayFareActive = r.usesHolidayFareAt(nowHk, db.holidays);
    final isNowRunning = db.isRouteOperating(r, nowHk);
    final hasSplitFerryTimetables = FerryFareService.instance.isLoaded &&
        FerryFareService.instance.hasMultipleVesselTimetables(
          r.opCode,
          r.routeNo,
          r.bound,
          hkTime: nowHk,
        );
    final statusBanner = hasSplitFerryTimetables
        ? (isNowRunning ? '服務中 · ${r.serviceHoursRange}' : '現已收車 · ${r.serviceHoursRange}')
        : r.statusAndScheduleBanner(nowHk, db.holidays);
    final dayNote = RouteLabel.routeDayNote(r);
    final fareDayNote = isHolidayFareActive ? '星期日及公眾假期車費' : null;
    final headerParts = <String>[
      if (!r.operatesOnDay(nowHk, db.holidays) && dayNote != null)
        '今日無服務 · ${r.serviceHoursRange}'
      else
        statusBanner,
      if (fareDayNote != null) fareDayNote,
    ].where((s) => s.isNotEmpty).toList();
    final headerStatus = headerParts.join(' · ');
    final hasDayNote = dayNote != null && dayNote.isNotEmpty;

    final initialView = RouteDetailScreen.resolveInitialMapView(
      points,
      boardingDisplayIdx ?? focusDisplayIdx,
    );

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _onUserInteraction(),
      child: Scaffold(
      appBar: AppBar(
        toolbarHeight: hasDayNote ? 84 : 64,
        titleSpacing: 0,
        title: Builder(builder: (context) {
          final tokens = AppTokens.of(context);
          final termini = RouteLabel.shortRouteTermini(r, compactList: true);
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Builder(builder: (_) {
                    final badge = RouteLabel.badgeSpec(r);
                    final pillText = badge.hasUsableNumber
                        ? '${r.mode.label} ${badge.text}'
                        : (r.mode == TransportMode.mtr
                            ? db.routeDisplayName(r)
                            : badge.text);
                    return ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 120),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: badge.backgroundColor,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (badge.icon != null) ...[
                              Icon(
                                badge.icon,
                                size: 12,
                                color: badge.foregroundColor,
                              ),
                              const SizedBox(width: 3),
                            ],
                            Flexible(
                              child: Text(
                                pillText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: badge.foregroundColor,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                  if (RouteLabel.boatTypeLabel(r) case final boatType?
                      when boatType != RouteLabel.badgeSpec(r).text) ...[
                    const SizedBox(width: 5),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.segmentBg,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: tokens.border),
                      ),
                      child: Text(
                        boatType,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: tokens.muted,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  Expanded(
                    child: r.isCircular
                        ? Text.rich(
                            key: const ValueKey('route_detail_header_title'),
                            TextSpan(
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                              ),
                              children: [
                                TextSpan(text: termini.shortOrig),
                                const WidgetSpan(
                                  alignment: PlaceholderAlignment.middle,
                                  child: Padding(
                                    padding: EdgeInsets.symmetric(horizontal: 4),
                                    child: Icon(Icons.loop, size: 15),
                                  ),
                                ),
                                TextSpan(text: termini.shortDest),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          )
                        : Text(
                            '往 ${termini.shortDest}',
                            key: const ValueKey('route_detail_header_title'),
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: isNowRunning ? tokens.positive : tokens.muted,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          headerStatus,
                          key: const ValueKey('route_detail_header_status'),
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.25,
                            color: colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 3,
                          softWrap: true,
                        ),
                        if (hasDayNote) ...[
                          const SizedBox(height: 1),
                          Text(
                            dayNote,
                            key: const ValueKey('route_detail_header_day_note'),
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.25,
                              color: colorScheme.onSurfaceVariant,
                            ),
                            maxLines: 2,
                            softWrap: true,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ],
          );
        }),
        actions: [
          IconButton(
            tooltip: isFav ? '取消收藏路線' : '收藏此路線',
            icon: Icon(
              isFav ? Icons.star : Icons.star_border,
              color: isFav ? Colors.amber.shade700 : null,
            ),
            onPressed: () async {
              final added = await prefs.toggleFavoriteRoute(r);
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(added
                      ? '已收藏 ${db.routeDisplayName(r)}（往${PlaceNames.instance.display(r.destZh)}）'
                      : '已取消收藏路線'),
                  duration: const Duration(seconds: 1),
                ),
              );
            },
          ),
        ],
      ),
      body: Column(
        children: [
          if (_showMap && points.isNotEmpty)
            SizedBox(
              height: 225,
              child: Stack(
                children: [
                  FlutterMap(
                    mapController: _mapController,
                    options: MapOptions(
                      initialCenter: initialView.center,
                      initialZoom: initialView.zoom,
                      minZoom: 10.5,
                      maxZoom: 20.0,
                      backgroundColor: HkMapTiles.lightMapBg,
                      interactionOptions: const InteractionOptions(
                        flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                      ),
                      onPositionChanged: (camera, _) {
                        final nextBucket =
                            RouteGeometryService.zoomBucketFor(camera.zoom);
                        if (nextBucket != _mapZoomBucket) {
                          _mapZoomBucket = nextBucket;
                          final geom = RouteGeometryService.instance
                              .getSimplifiedGeometry(
                            _currentRoute,
                            zoom: camera.zoom,
                          );
                          if (mounted && !identical(geom, _routeGeometry)) {
                            setState(() => _routeGeometry = geom);
                          }
                        }
                      },
                    ),
                    children: [
                      if (_vectorLayer != null)
                        _vectorLayer!
                      else
                        ...HkMapTiles.buildTileLayers(
                          isDark: Theme.of(context).brightness == Brightness.dark,
                          ecoDataSaver: prefs.ecoDataSaver,
                        ),
                      PolylineLayer(
                        polylines: () {
                          final polyKey =
                              '${r.idx}|${identityHashCode(_routeGeometry)}|${points.length}';
                          if (_memoPolylines != null &&
                              _memoPolylinesKey == polyKey) {
                            return _memoPolylines!;
                          }
                          var polyPts = _routeGeometry ?? points;
                          if (_routeGeometry != null &&
                              _routeGeometry!.isNotEmpty &&
                              points.isNotEmpty) {
                            final adj = List<LatLng>.from(_routeGeometry!);
                            if (TransitDatabase.distanceMeters(
                                  adj.first.latitude,
                                  adj.first.longitude,
                                  points.first.latitude,
                                  points.first.longitude,
                                ) >
                                80) {
                              adj.insert(0, points.first);
                            }
                            if (TransitDatabase.distanceMeters(
                                  adj.last.latitude,
                                  adj.last.longitude,
                                  points.last.latitude,
                                  points.last.longitude,
                                ) >
                                80) {
                              adj.add(points.last);
                            }
                            polyPts = adj;
                          }
                          _memoPolylinesKey = polyKey;
                          _memoPolylines = [
                            Polyline(
                              points: polyPts,
                              color: Colors.black87,
                              strokeWidth: 7.0,
                            ),
                            Polyline(
                              points: polyPts,
                              color: r.badgeColor,
                              strokeWidth: 4.5,
                            ),
                          ];
                          return _memoPolylines!;
                        }(),
                      ),
                      MarkerLayer(
                        markers: () {
                          final arrowKey =
                              '${r.idx}|${identityHashCode(_routeGeometry)}|${points.length}';
                          if (_memoArrowMarkers != null &&
                              _memoArrowKey == arrowKey) {
                            return _memoArrowMarkers!;
                          }
                          _memoArrowKey = arrowKey;
                          _memoArrowMarkers = _buildDirectionArrowMarkers(
                            _routeGeometry ?? points,
                          );
                          return _memoArrowMarkers!;
                        }(),
                      ),
                      MarkerLayer(
                        markers: () {
                          final stopKey =
                              '${r.idx}|$_selectedStopPos|$boardingDisplayIdx|$alightingDisplayIdx|${stops.length}';
                          if (_memoStopMarkers != null &&
                              _memoStopKey == stopKey) {
                            return _memoStopMarkers!;
                          }
                          _memoStopKey = stopKey;
                          debugStopMarkerBuildCount++;
                          _memoStopMarkers = [
                          for (int i = 0; i < stops.length; i++)
                            () {
                              final rawPos = displayStops[i].rawPos;
                              final isSelected = _selectedStopPos == rawPos;
                              final isBoarding = boardingDisplayIdx == i;
                              final isAlighting = alightingDisplayIdx == i;
                              final fare = r.fareAtPosition(
                                rawPos,
                                hkTime: nowHk,
                                holidays: db.holidays,
                              );
                              final isSection = r.mode != TransportMode.mtr &&
                                  fullFare > fare + 0.05 &&
                                  fare > 0;
                              const boardColor = Color(0xFF0D9488);
                              const alightColor = Color(0xFF9333EA);
                              final markerBg = isSelected
                                  ? Colors.white
                                  : (isBoarding
                                      ? boardColor
                                      : (isAlighting
                                          ? alightColor
                                          : (isSection
                                              ? const Color(0xFF0284C7)
                                              : r.badgeColor)));
                              final markerTextColor = isSelected
                                  ? Colors.black87
                                  : ((isBoarding || isAlighting || isSection)
                                      ? Colors.white
                                      : r.badgeTextColor);
                              final markerBorder = isSelected
                                  ? const Color(0xFF14B8A6)
                                  : Colors.white;
                              final isEndpoint = isBoarding || isAlighting;
                              final markerWidth = isEndpoint
                                  ? 40.0
                                  : (isSelected ? 28.0 : 20.0);
                              final markerHeight = isEndpoint
                                  ? 24.0
                                  : (isSelected ? 28.0 : 20.0);
                              final labelText = isBoarding
                                  ? '上 ${i + 1}'
                                  : (isAlighting ? '落 ${i + 1}' : '${i + 1}');
                              return Marker(
                                point: points[i],
                                width: markerWidth,
                                height: markerHeight,
                                child: GestureDetector(
                                  onTap: () {
                                    setState(() => _selectedStopPos = rawPos);
                                    _startForegroundPolling();
                                    _fetchEtaForPosition(rawPos);
                                  },
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: markerBg,
                                      shape: isEndpoint
                                          ? BoxShape.rectangle
                                          : BoxShape.circle,
                                      borderRadius: isEndpoint
                                          ? BorderRadius.circular(12)
                                          : null,
                                      border: Border.all(
                                        color: markerBorder,
                                        width: isEndpoint ? 2.5 : 2,
                                      ),
                                      boxShadow: isEndpoint
                                          ? [
                                              BoxShadow(
                                                color: (isBoarding
                                                        ? boardColor
                                                        : alightColor)
                                                    .withValues(alpha: 0.55),
                                                blurRadius: 6,
                                              ),
                                            ]
                                          : null,
                                    ),
                                    alignment: Alignment.center,
                                    child: Text(
                                      labelText,
                                      style: TextStyle(
                                        fontSize: isEndpoint ? 10 : 9,
                                        fontWeight: FontWeight.bold,
                                        color: markerTextColor,
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }(),
                          if (_currentGpsLocation != null)
                            Marker(
                              point: _currentGpsLocation!,
                              width: 22,
                              height: 22,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: Colors.blue,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white, width: 3),
                                  boxShadow: const [
                                    BoxShadow(color: Colors.blueAccent, blurRadius: 6),
                                  ],
                                ),
                              ),
                            ),
                        ];
                        return _memoStopMarkers!;
                        }(),
                      ),
                    ],
                  ),
                  if (boardingDisplayIdx != null || alightingDisplayIdx != null)
                    Positioned(
                      top: 10,
                      left: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF141820).withValues(alpha: 0.88),
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (boardingDisplayIdx != null) ...[
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF0D9488),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white,
                                    width: 1.2,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              const Text(
                                '上車站',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                            if (boardingDisplayIdx != null &&
                                alightingDisplayIdx != null)
                              const SizedBox(width: 10),
                            if (alightingDisplayIdx != null) ...[
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF9333EA),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white,
                                    width: 1.2,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              const Text(
                                '落車站',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  Positioned(
                    top: 10,
                    right: 10,
                    child: Column(
                      children: [
                        HkMapTiles.northBadge(),
                        const SizedBox(height: 8),
                        Material(
                          color: const Color(0xFF181C24).withValues(alpha: 0.92),
                          borderRadius: BorderRadius.circular(9),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(9),
                            onTap: _locating ? null : _locateMe,
                            child: Container(
                              padding: const EdgeInsets.all(7),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(9),
                                border: Border.all(color: Colors.white24),
                              ),
                              child: _locating
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Color(0xFF2DD4BF),
                                      ),
                                    )
                                  : const Icon(
                                      Icons.my_location,
                                      size: 16,
                                      color: Color(0xFF2DD4BF),
                                    ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Container(
                          decoration: BoxDecoration(
                            color: const Color(0xFF181C24).withValues(alpha: 0.92),
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(color: Colors.white24),
                            boxShadow: const [
                              BoxShadow(color: Colors.black45, blurRadius: 6),
                            ],
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              InkWell(
                                borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(9),
                                ),
                                onTap: () => _zoomBy(1.0),
                                child: const Padding(
                                  padding: EdgeInsets.all(6),
                                  child: Icon(Icons.add, size: 17, color: Colors.white),
                                ),
                              ),
                              const Divider(
                                height: 1,
                                thickness: 1,
                                color: Colors.white12,
                              ),
                              InkWell(
                                borderRadius: const BorderRadius.vertical(
                                  bottom: Radius.circular(9),
                                ),
                                onTap: () => _zoomBy(-1.0),
                                child: const Padding(
                                  padding: EdgeInsets.all(6),
                                  child: Icon(Icons.remove, size: 17, color: Colors.white),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (points.length >= 2) ...[
                          const SizedBox(height: 8),
                          Material(
                            color: const Color(0xFF181C24).withValues(alpha: 0.92),
                            borderRadius: BorderRadius.circular(9),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(9),
                              onTap: () => _fitWholeRoute(points),
                              child: Tooltip(
                                message: '顯示全線',
                                child: Container(
                                  padding: const EdgeInsets.all(7),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(9),
                                    border: Border.all(color: Colors.white24),
                                  ),
                                  child: const Icon(
                                    Icons.fit_screen_outlined,
                                    size: 16,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Positioned(
                    right: 10,
                    bottom: 8,
                    child: HkMapTiles.attributionBadge(
                      useVector: _vectorLayer != null,
                    ),
                  ),
                ],
              ),
            ),

          // Compact stop-count + ⇄ 往返切換 bar (header already shows operator, termini, fare, status/headway)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
            child: Row(
              children: [
                Text(
                  '共 ${stops.length} 站',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                if (isHolidayFareActive) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppTokens.of(context).infoBg,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      '星期日及公眾假期車費',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AppTokens.of(context).infoInk,
                      ),
                    ),
                  ),
                ],
                const Spacer(),
                if (opposite != null)
                  FilledButton.tonalIcon(
                    onPressed: () => _switchDirection(opposite),
                    icon: const Icon(Icons.swap_horiz, size: 16),
                    label: const Text(
                      '往返切換',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      shape: const StadiumBorder(),
                    ),
                  )
                else
                  OutlinedButton(
                    onPressed: null,
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      shape: const StadiumBorder(),
                    ),
                    child: Text(
                      r.isCircular ? '循環線' : '單向線',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),

          const Divider(height: 1),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FerryTimetableSection(
                    route: r,
                    nowHk: nowHk,
                    holidays: db.holidays,
                  ),
                  if (bbiItems.isNotEmpty)
                    _buildBbiExpansionSection(context, db, bbiItems),
                  for (int i = 0; i < stops.length; i++) ...[
                    if (sectionStartPositions.containsKey(i))
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                        color: const Color(0xFF0284C7).withValues(alpha: 0.14),
                        child: Text(
                          '▼ 分段收費起點：此站起登車收 \$${sectionStartPositions[i]!.toStringAsFixed(1)}（原全程 \$${fullFare.toStringAsFixed(1)}）',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF0369A1),
                          ),
                        ),
                      ),
                    _buildStopRow(
                      i,
                      displayStops[i].rawPos,
                      stops[i],
                      points[i],
                      r,
                      fullFare,
                      hkTime: nowHk,
                      isBoarding: boardingDisplayIdx == i,
                      isAlighting: alightingDisplayIdx == i,
                      isInitialFocus: focusDisplayIdx == i,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    ),
    );
  }

  Widget _buildBbiExpansionSection(
    BuildContext context,
    TransitDatabase db,
    List<RouteBbiDisplayItem> bbiItems,
  ) {
    final t = AppTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final query = _bbiSearchQuery.trim().toLowerCase();
    final filtered = query.isEmpty
        ? bbiItems
        : bbiItems.where((it) {
            return it.partnerRouteNo.toLowerCase().contains(query) ||
                it.partnerDest.toLowerCase().contains(query) ||
                it.interchangeLocation.toLowerCase().contains(query) ||
                it.leg2FareLabel.toLowerCase().contains(query);
          }).toList();

    final displayCap = _showAllBbi ? filtered.length : 40;
    final shown = filtered.take(displayCap).toList();

    // Summarize up to 3 top named interchange stations in the collapsed subtitle
    final topHubs = <String>[];
    for (final it in bbiItems) {
      if (!it.interchangeLocation.startsWith('任何') &&
          !topHubs.contains(it.interchangeLocation)) {
        topHubs.add(it.interchangeLocation);
        if (topHubs.length >= 2) break;
      }
    }
    final subtitleText = topHubs.isNotEmpty
        ? '轉車站：${topHubs.join("、")}${bbiItems.length > 2 ? " 等" : ""}'
        : '點擊展開查閱可轉乘路線、第二程車資及轉車站';

    return Container(
      key: _bbiSectionKey,
      margin: const EdgeInsets.all(12),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: t.infoBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.infoBorder, width: 1),
      ),
      child: Container(
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: t.infoInk, width: 4),
          ),
        ),
        child: ExpansionTile(
          key: const Key('route_detail_bbi_tile'),
          initiallyExpanded: widget.initialExpandBbi,
          dense: true,
          shape: const Border(),
          collapsedShape: const Border(),
          iconColor: t.infoInk,
          collapsedIconColor: t.infoInk,
          leading: Icon(
            Icons.swap_horizontal_circle,
            color: t.infoInk,
            size: 22,
          ),
          title: Text(
            '轉乘優惠（可轉乘路線 · 第二程車資 · 轉車站）：${bbiItems.length} 項',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: t.infoInk,
            ),
          ),
          subtitle: Text(
            subtitleText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: t.muted),
          ),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: TextField(
                controller: _bbiSearchController,
                onChanged: (val) => setState(() {
                  _bbiSearchQuery = val;
                  _showAllBbi = false;
                }),
                style: const TextStyle(fontSize: 12.5),
                decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: t.surface,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  hintText: '搜尋可轉乘路線或轉車站（如 296A、隧道、港鐵）',
                  hintStyle: const TextStyle(fontSize: 12),
                  prefixIcon: const Icon(Icons.search, size: 17),
                  suffixIcon: _bbiSearchQuery.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear, size: 16),
                          onPressed: () {
                            _bbiSearchController.clear();
                            setState(() {
                              _bbiSearchQuery = '';
                              _showAllBbi = false;
                            });
                          },
                        )
                      : null,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ),
            if (shown.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
                child: Text(
                  '找不到符合條件的轉乘優惠路線',
                  style: TextStyle(fontSize: 12, color: t.muted),
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                  child: Column(
                    children: [
                      for (final item in shown)
                        _buildBbiItemCard(context, db, colorScheme, item),
                      if (filtered.length > shown.length)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: TextButton.icon(
                            onPressed: () => setState(() => _showAllBbi = true),
                            icon: const Icon(Icons.expand_more, size: 16),
                            label: Text(
                              '顯示全部 ${filtered.length} 項轉乘優惠',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildBbiItemCard(
    BuildContext context,
    TransitDatabase db,
    ColorScheme colorScheme,
    RouteBbiDisplayItem item,
  ) {
    final isTram = item.partnerMode == TransportMode.tram ||
        item.partnerRouteNo == '香港電車';
    final badgeBg = isTram
        ? TransportMode.tram.color
        : (item.partnerMode?.color ?? const Color(0xFF475569));
    final badgeFg = isTram
        ? Colors.white
        : (item.partnerMode?.textColor ?? Colors.white);
    final badgeLabel = isTram
        ? '電車'
        : (item.partnerMode == TransportMode.mtr
            ? '港鐵'
            : '${item.partnerMode?.label ?? ""} ${item.partnerRouteNo}'.trim());

    final isFreeOrRebate = item.leg2FareLabel.contains('免費') ||
        item.leg2FareLabel.contains('回贈');
    final pillColor =
        isFreeOrRebate ? const Color(0xFF059669) : const Color(0xFFD97706);

    final targetRoute = (item.partnerRouteIdx != null &&
            item.partnerRouteIdx! >= 0 &&
            item.partnerRouteIdx! < db.routes.length)
        ? db.routes[item.partnerRouteIdx!]
        : null;

    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      elevation: 0,
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: targetRoute == null
            ? null
            : () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => RouteDetailScreen(
                      route: targetRoute,
                      userGpsLocation: widget.userGpsLocation,
                      onPickPlaceForPlanner: widget.onPickPlaceForPlanner,
                    ),
                  ),
                );
              },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  badgeLabel,
                  style: TextStyle(
                    color: badgeFg,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (item.partnerDest.isNotEmpty)
                      Text(
                        '往 ${item.partnerDest}',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    const SizedBox(height: 2),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1.5),
                          child: Icon(
                            Icons.place_outlined,
                            size: 12,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 3),
                        Expanded(
                          child: Text(
                            '轉車站：${item.interchangeLocation}',
                            style: TextStyle(
                              fontSize: 12,
                              color: colorScheme.onSurfaceVariant,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Icon(
                          Icons.schedule,
                          size: 11,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 3),
                        Expanded(
                          child: Text(
                            '${item.timeLimitMinutes} 分鐘內 · ${item.sourceLabel}',
                            style: TextStyle(
                              fontSize: 12,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: pillColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: pillColor.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Text(
                      item.leg2FareLabel,
                      style: TextStyle(
                        color: pillColor,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  if (targetRoute != null)
                    const Padding(
                      padding: EdgeInsets.only(top: 4),
                      child: Icon(Icons.chevron_right, size: 15, color: Colors.grey),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStopRow(
    int displayIdx,
    int rawPos,
    DbStop s,
    LatLng point,
    DbRoute r,
    double fullFare, {
    DateTime? hkTime,
    bool isBoarding = false,
    bool isAlighting = false,
    bool isInitialFocus = false,
  }) {
    final db = TransitDatabase.instance;
    final isSelected = _selectedStopPos == rawPos || isInitialFocus;
    final fare = r.fareAtPosition(
      rawPos,
      hkTime: hkTime,
      holidays: db.holidays,
    );
    final isSection = r.mode != TransportMode.mtr && fullFare > fare + 0.05 && fare > 0;
    final etas = _stopEtas[rawPos];
    final loadingEta = _loadingEtaPos.contains(rawPos);

    const boardColor = Color(0xFF0D9488);
    const alightColor = Color(0xFF9333EA);
    final avatarBg = isBoarding
        ? boardColor
        : (isAlighting
            ? alightColor
            : (isSection ? const Color(0xFF0284C7) : r.badgeColor));
    final avatarFg = (isBoarding || isAlighting || isSection)
        ? Colors.white
        : r.badgeTextColor;
    final rowBg = isSelected
        ? Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.35)
        : (isBoarding
            ? boardColor.withValues(alpha: 0.12)
            : (isAlighting ? alightColor.withValues(alpha: 0.12) : null));

    return Material(
      key: (isBoarding || isInitialFocus) ? _boardingStopKey : null,
      color: rowBg ?? Colors.transparent,
      child: Column(
        children: [
          ListTile(
            dense: true,
            leading: CircleAvatar(
              radius: 13,
              backgroundColor: avatarBg,
              child: Text(
                '${displayIdx + 1}',
                style: TextStyle(
                  color: avatarFg,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            title: Row(
              children: [
                Expanded(
                  child: Text(
                    s.nameZh,
                    style: TextStyle(
                      fontWeight:
                          (isBoarding || isAlighting) ? FontWeight.w700 : FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                ),
                if (isBoarding) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: boardColor,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Text(
                      '上車',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
                if (isAlighting) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: alightColor,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Text(
                      '落車',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (s.nameEn.isNotEmpty)
                  Text(
                    s.nameEn,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                if (loadingEta)
                  const Padding(
                    padding: EdgeInsets.only(top: 3),
                    child: Text('查詢即時到站時間中...',
                        style: TextStyle(fontSize: 12, color: Colors.blue)),
                  )
                else if (etas != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Row(
                      children: [
                        if (etas.isNotEmpty) ...[
                          Container(
                            width: 6,
                            height: 6,
                            decoration: const BoxDecoration(
                              color: Color(0xFF059669),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                        ],
                        Expanded(
                          child: _etaErrorPos.contains(rawPos)
                              ? Text(
                                  AppStrings.etaUnavailable,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                )
                              : (etas.isEmpty
                                  ? Text(
                                      '暫無即時班次資料（可能非服務時間）',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                                      ),
                                    )
                                  : Wrap(
                                      crossAxisAlignment: WrapCrossAlignment.center,
                                      spacing: 6,
                                      children: [
                                        if (etas.first.minutes < 2)
                                          const Icon(Icons.directions_bus, size: 14, color: Color(0xFF059669)),
                                        Text(
                                          etas.first.minutes < 2
                                              ? '即將抵達 (${etas.first.formatShort()})'
                                              : etas.first.formatShort(),
                                          style: const TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w800,
                                            color: Color(0xFF059669),
                                          ),
                                        ),
                                        if (etas.length > 1)
                                          Text(
                                            etas.skip(1).take(2).map((e) => e.formatShort()).join(' / '),
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w500,
                                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                                            ),
                                          ),
                                      ],
                                    )),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            trailing: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (r.mode != TransportMode.mtr && fare > 0)
                  Text(
                    '\$${fare.toStringAsFixed(1)}',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                      color: isSection ? const Color(0xFF0369A1) : null,
                    ),
                  )
                else if (r.mode == TransportMode.mtr)
                  const Text('港鐵站', style: TextStyle(fontSize: 12, color: Colors.grey)),
                if (isSection)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0284C7).withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Text(
                      '分段收費',
                      style: TextStyle(
                        fontSize: 9,
                        color: Color(0xFF0369A1),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
              ],
            ),
            onTap: () {
              setState(() => _selectedStopPos = rawPos);
              if (_showMap) {
                _mapController.move(point, 16.0);
              }
              _fetchEtaForPosition(rawPos);
            },
          ),
          if (isSelected && widget.onPickPlaceForPlanner != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(56, 0, 14, 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  OutlinedButton.icon(
                    onPressed: () {
                      final place = TransitPlace.fromDbStop(
                        s,
                        routePreview: db.routePreviewForStop(s.idx),
                      );
                      widget.onPickPlaceForPlanner!(place, true);
                      Navigator.pop(context);
                    },
                    icon: const Icon(Icons.trip_origin, size: 14),
                    label: const Text('設為起點', style: TextStyle(fontSize: 12)),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      final place = TransitPlace.fromDbStop(
                        s,
                        routePreview: db.routePreviewForStop(s.idx),
                      );
                      widget.onPickPlaceForPlanner!(place, false);
                      Navigator.pop(context);
                    },
                    icon: const Icon(Icons.flag, size: 14),
                    label: const Text('設為目的地', style: TextStyle(fontSize: 12)),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                  Builder(builder: (ctx) {
                    final place = TransitPlace.fromDbStop(
                      s,
                      routePreview: db.routePreviewForStop(s.idx),
                    );
                    final isFav = AppPrefs.instance.isPlaceFavorite(place.id);
                    return OutlinedButton.icon(
                      onPressed: () async {
                        final added =
                            await AppPrefs.instance.toggleFavoritePlace(place);
                        if (!ctx.mounted) return;
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          SnackBar(
                            content: Text(added
                                ? '已收藏車站「${s.nameZh}」'
                                : '已取消收藏車站「${s.nameZh}」'),
                            duration: const Duration(seconds: 1),
                          ),
                        );
                      },
                      icon: Icon(
                        isFav ? Icons.star : Icons.star_border,
                        size: 14,
                        color: isFav ? Colors.amber.shade700 : null,
                      ),
                      label: Text(
                        isFav ? '已收藏' : '收藏車站',
                        style: const TextStyle(fontSize: 12),
                      ),
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                    );
                  }),
                ],
              ),
            ),
          const Divider(height: 1),
        ],
      ),
    );
  }
}
