import '../l10n/app_strings.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import '../models/transit_models.dart';
import '../services/app_prefs.dart';
import '../services/error_diagnostics_service.dart';
import '../services/fare_calculator.dart';
import '../services/ferry_fare_service.dart';
import '../services/hk_gov_api.dart';
import '../services/location_service.dart';
import '../services/planner_input_persistence.dart';
import '../services/route_label.dart';
import '../services/route_planner.dart';
import '../services/transit_database.dart';

class PlannerController extends ChangeNotifier {
  bool dbReady = false;
  String? dbError;
  TransitPlace? origin;
  TransitPlace? dest;
  LatLng? userGpsLocation;
  double searchRadiusMeters = 400; // Walking search radius up to 1 km (1000m)

  PassengerType passengerType = PassengerType.adult;
  PaymentMethod paymentMethod = PaymentMethod.octopus;
  DateTime? customDepartureHk;

  final Set<TransportMode> enabledModes =
      Set<TransportMode>.from(kDefaultEnabledTransitModes);

  String sortBy = 'less_walk'; // less_walk, cheapest, fastest, transfers
  bool showAdvancedFilters = false;
  List<RouteOption> routes = [];
  List<DbRoute> nonOperatingDestRoutes = const [];
  List<String> _pinnedRouteOrder = [];
  int _planGeneration = 0;
  bool hasSearched = false;
  bool isPlanning = false;
  bool isLocatingGps = false;
  DateTime? lastUpdated;
  final Set<String> expandedIds = {};
  final Set<String> loadingEtaRouteIds = {};
  final Set<String> etaErrorRouteIds = {};
  final Set<String> etaCheckedRouteIds = {};

  bool _useCurrentLocationFlag = false;
  bool _restoredFromPersistence = false;
  bool _disposed = false;

  bool get useCurrentLocationFlag => _useCurrentLocationFlag;

  double _lastWalkSpeedKmh = AppPrefs.instance.walkSpeedKmh;

  PlannerController() {
    _applyCachedSnapshot();
    AppPrefs.instance.addListener(_onPrefsChanged);
  }

  void _onPrefsChanged() {
    final current = AppPrefs.instance.walkSpeedKmh;
    if ((current - _lastWalkSpeedKmh).abs() > 1e-6) {
      _lastWalkSpeedKmh = current;
      if (dbReady &&
          !isPlanning &&
          origin != null &&
          dest != null &&
          routes.isNotEmpty) {
        planRoutes();
      }
    }
  }

  void _applyCachedSnapshot() {
    final snap = PlannerInputPersistence.instance.cachedSnapshot;
    if (snap == null) return;
    _restoredFromPersistence = true;
    _useCurrentLocationFlag = snap.useCurrentLocation;
    origin = snap.useCurrentLocation ? null : snap.origin;
    dest = snap.dest;
    customDepartureHk = snap.customDepartureHk;
    paymentMethod = snap.paymentMethod;
    passengerType = snap.passengerType;
    searchRadiusMeters = snap.searchRadiusMeters;
    enabledModes
      ..clear()
      ..addAll(snap.enabledModes);
    sortBy = snap.sortBy;
  }

  PlannerInputsSnapshot buildInputsSnapshot() => PlannerInputsSnapshot(
        useCurrentLocation:
            _useCurrentLocationFlag || (origin?.isGps ?? false),
        origin: (_useCurrentLocationFlag || (origin?.isGps ?? false))
            ? null
            : origin,
        dest: dest,
        customDepartureHk: customDepartureHk,
        paymentMethod: paymentMethod,
        passengerType: passengerType,
        searchRadiusMeters: searchRadiusMeters,
        enabledModes: Set<TransportMode>.from(enabledModes),
        sortBy: sortBy,
      );

  void _persistInputs() {
    PlannerInputPersistence.instance.scheduleSave(buildInputsSnapshot());
  }

  Future<void> flushPersistedInputs() async {
    await PlannerInputPersistence.instance.flush();
  }

  Future<void> resetInputsToDefaults() async {
    await PlannerInputPersistence.instance.clear();
    _restoredFromPersistence = false;
    _useCurrentLocationFlag = false;
    final db = TransitDatabase.instance;
    if (db.isLoaded) {
      origin = db.getStopPlaceById('SHT') ??
          TransitPlace.fromDbStop(db.stops.first);
      dest = db.getStopPlaceById('CEN') ??
          TransitPlace.fromDbStop(db.stops.last);
    } else {
      origin = null;
      dest = null;
    }
    customDepartureHk = null;
    paymentMethod = PaymentMethod.octopus;
    passengerType = PassengerType.adult;
    searchRadiusMeters = 400;
    enabledModes
      ..clear()
      ..addAll(kDefaultEnabledTransitModes);
    sortBy = 'less_walk';
    routes = [];
    nonOperatingDestRoutes = const [];
    hasSearched = false;
    expandedIds.clear();
    _safeNotify();
  }

  @override
  void dispose() {
    _disposed = true;
    AppPrefs.instance.removeListener(_onPrefsChanged);
    _initTimeoutTimer?.cancel();
    super.dispose();
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  Timer? _initTimeoutTimer;

  Future<void> initDatabase({
    Future<void> Function()? databaseLoader,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    _initTimeoutTimer?.cancel();
    final timeoutCompleter = Completer<void>();
    _initTimeoutTimer = Timer(timeout, () {
      if (!timeoutCompleter.isCompleted) {
        timeoutCompleter.completeError(
          TimeoutException('initDatabase timed out'),
        );
      }
    });
    try {
      dbError = null;
      _safeNotify();
      await AppPrefs.instance.ensureLoaded();
      if (!PlannerInputPersistence.instance.isPreloaded) {
        await PlannerInputPersistence.instance.preload();
        _applyCachedSnapshot();
      }
      final db = TransitDatabase.instance;
      final loadFuture =
          databaseLoader != null ? databaseLoader() : db.ensureLoaded();
      await Future.any([loadFuture, timeoutCompleter.future]);
      if (_disposed) return;
      dbReady = true;
      dbError = null;

      if (_restoredFromPersistence) {
        if (!_useCurrentLocationFlag) {
          origin = PlannerInputPersistence.resolveAgainstDatabase(origin, db) ??
              db.getStopPlaceById('SHT') ??
              TransitPlace.fromDbStop(db.stops.first);
        }
        dest = PlannerInputPersistence.resolveAgainstDatabase(dest, db) ??
            db.getStopPlaceById('CEN') ??
            TransitPlace.fromDbStop(db.stops.last);
      } else {
        origin = db.getStopPlaceById('SHT') ??
            TransitPlace.fromDbStop(db.stops.first);
        dest = db.getStopPlaceById('CEN') ??
            TransitPlace.fromDbStop(db.stops.last);
      }
      _safeNotify();

      if (_useCurrentLocationFlag && !_disposed) {
        // Re-resolve GPS on launch (do not restore old coordinates, do not auto-search).
        useGpsAsOrigin();
      }
    } catch (e, st) {
      if (_disposed) return;
      ErrorDiagnosticsService.instance.recordError(e, st);
      dbError = '載入車站資料失敗：$e';
      _safeNotify();
    } finally {
      _initTimeoutTimer?.cancel();
    }
  }

  DateTime effectiveDepartureHk() =>
      customDepartureHk ?? TransitDatabase.nowHongKong();

  String formatDepartureLabel() {
    if (customDepartureHk == null) {
      return '現在出發';
    }
    final dt = customDepartureHk!;
    const days = ['日', '一', '二', '三', '四', '五', '六', '日'];
    final dName = days[dt.weekday];
    final now = TransitDatabase.nowHongKong();
    final isToday =
        dt.year == now.year && dt.month == now.month && dt.day == now.day;
    final datePart = isToday
        ? '今日(星期$dName)'
        : '${dt.month}/${dt.day}(星期$dName)';
    return '$datePart ${dt.hour.toString().padLeft(2, "0")}:${dt.minute.toString().padLeft(2, "0")}';
  }

  bool get busModesEnabled => kBusTransportModes.any(enabledModes.contains);

  bool get mtrModesEnabled => kMtrTransportModes.any(enabledModes.contains);

  bool get ferryModesEnabled => kFerryTransportModes.any(enabledModes.contains);

  bool get allModesEnabled =>
      busModesEnabled &&
      mtrModesEnabled &&
      ferryModesEnabled &&
      kNonBusFilterModes.every(enabledModes.contains);

  String advancedFilterSummary() {
    final activeGroups = (busModesEnabled ? 1 : 0) +
        (mtrModesEnabled ? 1 : 0) +
        (ferryModesEnabled ? 1 : 0) +
        kNonBusFilterModes.where(enabledModes.contains).length;
    final totalGroups = 3 + kNonBusFilterModes.length;
    final modeText = activeGroups == 0
        ? '未選交通工具'
        : (activeGroups == totalGroups
            ? '全部交通工具'
            : '已選 $activeGroups 種交通');
    final weatherText = AppPrefs.instance.badWeatherMode
        ? ' · ${AppStrings.autoBadWeatherTag}'
        : '';
    return '${searchRadiusMeters.round()}m · $modeText$weatherText';
  }

  void setCustomDeparture(DateTime? dt) {
    customDepartureHk = dt;
    selectedFerryClasses.clear();
    recomputeRouteOrder();
    _persistInputs();
    _safeNotify();
  }

  void setPaymentMethod(PaymentMethod method) {
    paymentMethod = method;
    recomputeRouteOrder();
    _persistInputs();
    _safeNotify();
  }

  void setPassengerType(PassengerType type) {
    passengerType = type;
    recomputeRouteOrder();
    _persistInputs();
    _safeNotify();
  }

  void toggleAdvancedFilters() {
    showAdvancedFilters = !showAdvancedFilters;
    _safeNotify();
  }

  void setSearchRadius(double meters) {
    searchRadiusMeters = meters;
    _persistInputs();
    _safeNotify();
  }

  void setUserGpsLocation(LatLng pt) {
    userGpsLocation = pt;
    _safeNotify();
  }

  void setOrigin(TransitPlace place) {
    origin = place;
    _useCurrentLocationFlag = place.isGps;
    if (place.isGps) {
      userGpsLocation = LatLng(place.lat, place.lng);
    }
    _persistInputs();
    _safeNotify();
  }

  void setDest(TransitPlace place) {
    dest = place;
    _persistInputs();
    _safeNotify();
  }

  void swapPlaces() {
    if (origin == null || dest == null) return;
    final tmp = origin;
    origin = dest;
    dest = tmp;
    _useCurrentLocationFlag = origin?.isGps ?? false;
    _persistInputs();
    _safeNotify();
  }

  void setSortBy(String key) {
    sortBy = key;
    selectedFerryClasses.clear();
    recomputeRouteOrder();
    _persistInputs();
    _safeNotify();
  }

  void focusHighlightedRoute({
    required String sortKey,
    required RouteOption target,
  }) {
    sortBy = sortKey;
    selectedFerryClasses.clear();
    recomputeRouteOrder();
    expandedIds
      ..clear()
      ..add(target.id);
    _persistInputs();
    _safeNotify();
  }

  void toggleExpanded(String routeId) {
    if (expandedIds.contains(routeId)) {
      expandedIds.remove(routeId);
    } else {
      expandedIds.add(routeId);
    }
    _safeNotify();
  }

  /// Toggles all transport modes: if all are currently selected, clears all;
  /// otherwise selects all.
  bool toggleAllModes() {
    if (allModesEnabled) {
      enabledModes.clear();
    } else {
      enabledModes
        ..clear()
        ..addAll(kDefaultEnabledTransitModes);
    }
    _persistInputs();
    _safeNotify();
    return hasSearched &&
        origin != null &&
        dest != null &&
        getFilteredSortedRoutes().isEmpty;
  }

  bool toggleBusModes(bool selected) {
    if (selected) {
      enabledModes.addAll(kBusTransportModes);
    } else {
      enabledModes.removeAll(kBusTransportModes);
    }
    _persistInputs();
    _safeNotify();
    return hasSearched &&
        origin != null &&
        dest != null &&
        getFilteredSortedRoutes().isEmpty;
  }

  bool toggleMtrModes(bool selected) {
    if (selected) {
      enabledModes.addAll(kMtrTransportModes);
    } else {
      enabledModes.removeAll(kMtrTransportModes);
    }
    _persistInputs();
    _safeNotify();
    return hasSearched &&
        origin != null &&
        dest != null &&
        getFilteredSortedRoutes().isEmpty;
  }

  bool toggleFerryModes(bool selected) {
    if (selected) {
      enabledModes.addAll(kFerryTransportModes);
    } else {
      enabledModes.removeAll(kFerryTransportModes);
    }
    _persistInputs();
    _safeNotify();
    return hasSearched &&
        origin != null &&
        dest != null &&
        getFilteredSortedRoutes().isEmpty;
  }

  bool toggleMode(TransportMode mode, bool selected) {
    if (selected) {
      enabledModes.add(mode);
    } else {
      enabledModes.remove(mode);
    }
    _persistInputs();
    _safeNotify();
    return hasSearched &&
        origin != null &&
        dest != null &&
        getFilteredSortedRoutes().isEmpty;
  }

  void clearEtaChecked() {
    etaCheckedRouteIds.clear();
    _safeNotify();
  }

  Future<GpsLocationResult?> useGpsAsOrigin() async {
    if (isLocatingGps) return null;
    isLocatingGps = true;
    _safeNotify();
    final res = await LocationService.detectCurrentOrigin();
    if (_disposed) return null;
    isLocatingGps = false;
    if (res.place != null) {
      origin = res.place;
      _useCurrentLocationFlag = true;
      userGpsLocation = LatLng(res.place!.lat, res.place!.lng);
      _persistInputs();
    }
    _safeNotify();
    return res;
  }

  /// Returns `true` on success, `false` on error.
  Future<bool> planRoutes({bool explicitRefresh = false}) async {
    if (origin == null || dest == null || isPlanning) return true;
    isPlanning = true;
    hasSearched = true;
    selectedFerryClasses.clear();
    _safeNotify();
    try {
      await AppPrefs.instance.recordRecentTrip(origin!, dest!);
      final isNow = customDepartureHk == null;
      // Even in eco/power-saving mode, pressing "更新路線及班次" (explicitRefresh)
      // always fetches live ETA once.
      final shouldFetchEta =
          isNow && (explicitRefresh || !AppPrefs.instance.ecoDataSaver);
      const kCoreModes = {
        TransportMode.kmb,
        TransportMode.ctb,
        TransportMode.mtr,
        TransportMode.lwb,
        TransportMode.gmb,
        TransportMode.lrt,
        TransportMode.mtrBus,
        TransportMode.nlb,
        TransportMode.starFerry,
        TransportMode.ferry,
        TransportMode.tram,
      };
      final isFilteredModes = !kCoreModes.every(enabledModes.contains);
      final options = await RoutePlanner.planRoutes(
        origin!,
        dest!,
        searchRadiusMeters: searchRadiusMeters.clamp(150.0, 1000.0),
        departureTimeHk: effectiveDepartureHk(),
        paymentMethod: paymentMethod,
        enabledModes: isFilteredModes ? enabledModes : null,
        fetchLiveEta: shouldFetchEta,
        forceRefreshEta: explicitRefresh,
      );
      if (_disposed) return true;
      _planGeneration++;
      final prevExpanded = Set<String>.from(expandedIds);
      routes = options;
      nonOperatingDestRoutes = options.isEmpty
          ? RoutePlanner.findNonOperatingRoutesToDest(
              dest!,
              departureTimeHk: effectiveDepartureHk(),
              searchRadiusMeters: searchRadiusMeters,
              enabledModes: isFilteredModes ? enabledModes : null,
            )
          : const [];
      recomputeRouteOrder();
      lastUpdated = DateTime.now();
      etaCheckedRouteIds.clear();
      if (shouldFetchEta) {
        etaCheckedRouteIds.addAll(options.map((e) => e.id));
      }
      final visible = getFilteredSortedRoutes();
      final visibleIds = visible.map((e) => e.id).toSet();
      final kept = explicitRefresh
          ? prevExpanded.where(visibleIds.contains).toList()
          : <String>[];
      expandedIds
        ..clear()
        ..addAll(kept.isNotEmpty
            ? kept
            : (visible.isNotEmpty ? [visible.first.id] : []));
      return true;
    } catch (_) {
      if (_disposed) return false;
      routes = [];
      nonOperatingDestRoutes = const [];
      _pinnedRouteOrder = [];
      expandedIds.clear();
      etaCheckedRouteIds.clear();
      return false;
    } finally {
      if (!_disposed) {
        isPlanning = false;
        _safeNotify();
      }
    }
  }

  /// Empty-state message explaining why no routes are shown, including
  /// destination routes whose operating day/schedule excludes the chosen day.
  String emptyResultMessage({Set<String>? holidaysOverride}) {
    if (routes.isEmpty && nonOperatingDestRoutes.isNotEmpty) {
      final dep = effectiveDepartureHk();
      final holidays = holidaysOverride ?? TransitDatabase.instance.holidays;
      final dayLabel = DbRoute.weekdayHolidayLabel(dep, holidays);
      final notToday = nonOperatingDestRoutes
          .where((r) => !r.operatesOnDay(dep, holidays))
          .toList();
      if (notToday.isNotEmpty) {
        final lines = notToday.take(3).map((r) {
          final t = RouteLabel.shortRouteTermini(r, compactList: true);
          final note = RouteLabel.routeDayNote(r) ?? r.scheduleSummary;
          return '• ${t.shortOrig} → ${t.shortDest}：$note';
        }).join('\n');
        return '所選日期（$dayLabel）暫無班次前往該目的地。\n以下路線僅於指定日子服務：\n$lines';
      }
      final lines = nonOperatingDestRoutes.take(3).map((r) {
        final t = RouteLabel.shortRouteTermini(r, compactList: true);
        final note = RouteLabel.routeDayNote(r);
        final sched =
            note != null ? '$note（${r.serviceHoursRange}）' : r.serviceHoursRange;
        return '• ${t.shortOrig} → ${t.shortDest}：$sched';
      }).join('\n');
      return '所選時間今日已無剩餘班次前往該目的地。\n以下路線服務時間：\n$lines';
    }
    return '此條件下暫無合適路線，可嘗試放寬步行範圍或調整交通工具篩選。';
  }

  /// Returns `true` if any live ETA was fetched, `false` if none available,
  /// or `null` if superseded by a newer plan generation.
  Future<bool?> fetchLiveEtaForSingleRoute(RouteOption opt) async {
    if (loadingEtaRouteIds.contains(opt.id)) return null;
    final gen = _planGeneration;
    loadingEtaRouteIds.add(opt.id);
    expandedIds.add(opt.id);
    _safeNotify();
    bool anyLive = false;
    bool hadError = false;
    final fetchedByLegIdx = <int, List<EtaEntry>>{};
    etaErrorRouteIds.remove(opt.id);
    try {
      final fetchFutures = <Future<void>>[];
      for (int i = 0; i < opt.legs.length; i++) {
        final leg = opt.legs[i];
        if (leg.mode == TransportMode.walk) {
          continue;
        }
        fetchFutures.add(() async {
          final liveEtas = await HkGovApi.fetchEtaForLeg(
            leg,
            forceRefresh: true,
            timeout: const Duration(seconds: 5),
          );
          if (liveEtas.isNotEmpty) {
            fetchedByLegIdx[i] = liveEtas;
            anyLive = true;
          }
        }());
      }
      await Future.wait(fetchFutures);
    } catch (e) {
      debugPrint('[Planner] fetchLiveEtaForSingleRoute failed: $e');
      hadError = true;
      etaErrorRouteIds.add(opt.id);
    } finally {
      if (!hadError) {
        etaErrorRouteIds.remove(opt.id);
      }
      if (!_disposed) {
        if (gen != _planGeneration) {
          loadingEtaRouteIds.remove(opt.id);
          _safeNotify();
        } else {
          final idx = routes.indexWhere((e) => e.id == opt.id);
          final target = idx != -1 ? routes[idx] : opt;
          final updatedLegs = <RouteLeg>[
            for (int i = 0; i < target.legs.length; i++)
              fetchedByLegIdx.containsKey(i)
                  ? target.legs[i].copyWith(
                      etas: List<EtaEntry>.from(fetchedByLegIdx[i]!),
                    )
                  : target.legs[i],
          ];
          final updatedOpt = RouteOption(
            id: target.id,
            title: target.title,
            legs: updatedLegs,
            totalTimeMin: target.totalTimeMin,
            originalAdultFare: target.originalAdultFare,
            discountedAdultFare: target.discountedAdultFare,
            discountDescription: target.discountDescription,
            hasLiveEta: target.hasLiveEta || anyLive,
          );
          final recalculated = RoutePlanner.recalculateRouteTimeline(
            updatedOpt,
            useLiveEta: customDepartureHk == null,
            departureTimeHk: effectiveDepartureHk(),
          );
          // Do NOT call recomputeRouteOrder() here so the card stays
          // anchored at its exact position without jumping or collapsing!
          if (idx != -1) {
            routes[idx] = recalculated;
          }
          loadingEtaRouteIds.remove(opt.id);
          etaCheckedRouteIds.add(opt.id);
          expandedIds.add(opt.id);
          if (anyLive) {
            lastUpdated = DateTime.now();
          }
          _safeNotify();
        }
      }
    }
    if (gen != _planGeneration || _disposed) return null;
    return anyLive;
  }

  final Map<String, String> selectedFerryClasses = {};

  static String _ferryClassKey(String routeId, RouteLeg leg) =>
      '$routeId:${leg.routeNo}:${leg.bound ?? "O"}';

  int _legTotalTimeForClass(RouteLeg leg, String c) {
    final opCode = leg.mode == TransportMode.starFerry ? 9 : 10;
    final bound = leg.bound ?? 'O';
    final hkTime = effectiveDepartureHk();
    final holidays = TransitDatabase.instance.holidays;
    final svc = FerryFareService.instance;
    final fallback = leg.rideMin ?? leg.durationMin;
    final jm = svc.resolveJourneyMin(
          opCode: opCode,
          routeNo: leg.routeNo,
          bound: bound,
          hkTime: hkTime,
          holidays: holidays,
          className: c,
        ) ??
        fallback;
    if (leg.routeIdx == null ||
        !svc.hasTimetables(
          opCode,
          leg.routeNo,
          bound,
          className: c,
          hkTime: hkTime,
        )) {
      return jm;
    }
    final boardTime = hkTime.add(Duration(minutes: leg.arriveStopMin ?? 0));
    final w = svc.waitMinutesForClass(
      opCode: opCode,
      routeNo: leg.routeNo,
      bound: bound,
      boardTime: boardTime,
      holidays: holidays,
      className: c,
    );
    if (w == null) return 1 << 20;
    return jm + w;
  }

  String? _singleCheapestClassForLeg(RouteLeg leg) {
    final opCode = leg.mode == TransportMode.starFerry ? 9 : 10;
    final hkTime = effectiveDepartureHk();
    final holidays = TransitDatabase.instance.holidays;
    final svc = FerryFareService.instance;
    final all = svc.getAvailableClassNames(
      opCode,
      leg.routeNo,
      leg.bound ?? 'O',
      hkTime: hkTime,
      holidays: holidays,
    );
    if (all.isEmpty) return null;
    String? bestClass;
    double bestFare = double.infinity;
    int bestTime = 1 << 20;
    for (final c in all) {
      final raw = svc.resolveFare(
        opCode: opCode,
        routeNo: leg.routeNo,
        bound: leg.bound ?? 'O',
        passengerType: passengerType,
        className: c,
        hkTime: hkTime,
        holidays: holidays,
      );
      if (raw == null) continue;
      final f = FareCalculator.legFareForPassenger(
        leg,
        passengerType,
        paymentMethod: paymentMethod,
        departureTimeHk: hkTime,
        ferryClass: c,
      );
      final t = _legTotalTimeForClass(leg, c);
      final isLowerFare = f < bestFare - 0.001;
      final isTieShorterTime = (f - bestFare).abs() < 0.001 && t < bestTime;
      if (isLowerFare || isTieShorterTime) {
        bestFare = f;
        bestTime = t;
        bestClass = c;
      }
    }
    return bestClass;
  }

  List<String> availableFerryClassesForLeg(RouteLeg leg) {
    final opCode = leg.mode == TransportMode.starFerry ? 9 : 10;
    final hkTime = effectiveDepartureHk();
    final holidays = TransitDatabase.instance.holidays;
    final svc = FerryFareService.instance;
    final all = svc.getAvailableClassNames(
      opCode,
      leg.routeNo,
      leg.bound ?? 'O',
      hkTime: hkTime,
      holidays: holidays,
    );
    if (all.length <= 1) return all;
    if (sortBy == 'cheapest') {
      final bestClass = _singleCheapestClassForLeg(leg);
      if (bestClass == null) return all;
      return [bestClass];
    }
    if (sortBy == 'fastest') {
      final hasTimeData = opCode == 9 ||
          svc.hasJourneyTimeData(
            opCode,
            leg.routeNo,
            leg.bound ?? 'O',
          );
      if (!hasTimeData) return all;
      int minTime = 1 << 20;
      final times = <String, int>{};
      for (final c in all) {
        final t = _legTotalTimeForClass(leg, c);
        if (t >= (1 << 20)) continue;
        times[c] = t;
        if (t < minTime) minTime = t;
      }
      if (times.isEmpty) return all;
      return [
        for (final c in all)
          if (times[c] == minTime) c,
      ];
    }
    return all;
  }

  String ferryClassForLeg(String routeId, RouteLeg leg) {
    final available = availableFerryClassesForLeg(leg);
    if (available.isEmpty) return 'Ordinary';
    final key = _ferryClassKey(routeId, leg);
    final saved = selectedFerryClasses[key];
    if (saved != null && available.contains(saved)) return saved;
    if (available.length == 1) return available.first;
    final opCode = leg.mode == TransportMode.starFerry ? 9 : 10;
    final hkTime = effectiveDepartureHk();
    final holidays = TransitDatabase.instance.holidays;
    final svc = FerryFareService.instance;
    if (sortBy == 'cheapest') {
      String best = available.first;
      int bestTime = 1 << 20;
      for (final c in available) {
        final t = _legTotalTimeForClass(leg, c);
        if (t < bestTime) {
          bestTime = t;
          best = c;
        }
      }
      return best;
    }
    // Fastest (with ties) or less_walk / transfers: lowest actual fare among available
    String best = available.first;
    double bestFare = double.infinity;
    for (final c in available) {
      final raw = svc.resolveFare(
        opCode: opCode,
        routeNo: leg.routeNo,
        bound: leg.bound ?? 'O',
        passengerType: passengerType,
        className: c,
        hkTime: hkTime,
        holidays: holidays,
      );
      if (raw == null) continue;
      final f = FareCalculator.legFareForPassenger(
        leg,
        passengerType,
        paymentMethod: paymentMethod,
        departureTimeHk: hkTime,
        ferryClass: c,
      );
      if (f < bestFare - 0.001) {
        bestFare = f;
        best = c;
      }
    }
    return best;
  }

  void setFerryClass(String routeId, RouteLeg leg, String className) {
    final available = availableFerryClassesForLeg(leg);
    if (available.isNotEmpty && !available.contains(className)) return;
    selectedFerryClasses[_ferryClassKey(routeId, leg)] = className;
    _safeNotify();
  }

  static String _formatHHmm(int totalMin) {
    final norm = ((totalMin % 1440) + 1440) % 1440;
    final h = (norm ~/ 60).toString().padLeft(2, '0');
    final m = (norm % 60).toString().padLeft(2, '0');
    return '$h:$m';
  }

  /// Resolves per-class boat timetable info (next departure, wait, headway,
  /// vessel type, and whether Ordinary/Deluxe share the vessel) for [leg]
  /// within [opt]. Returns `null` when no per-class timetable exists.
  ({
    int? waitMin,
    int? nextDepartureMin,
    List<int> upcomingDepartures,
    int? headwayMin,
    String? headwayDisplay,
    String boatType,
    bool sharesOrdinaryVessel,
  })? ferryTimetableForLeg(
    RouteOption opt,
    RouteLeg leg, {
    String? className,
  }) {
    if (leg.mode != TransportMode.ferry &&
        leg.mode != TransportMode.starFerry) {
      return null;
    }
    final opCode = leg.mode == TransportMode.starFerry ? 9 : 10;
    final bound = leg.bound ?? 'O';
    final hkTime = effectiveDepartureHk();
    final holidays = TransitDatabase.instance.holidays;
    final svc = FerryFareService.instance;
    final cls = className ?? ferryClassForLeg(opt.id, leg);
    if (!svc.hasTimetables(
      opCode,
      leg.routeNo,
      bound,
      className: cls,
      hkTime: hkTime,
    )) {
      return null;
    }
    int arrivePierMin;
    if (leg.arriveStopMin != null) {
      arrivePierMin = leg.arriveStopMin!;
    } else {
      arrivePierMin = 0;
      for (final l in opt.legs) {
        if (identical(l, leg)) break;
        arrivePierMin += l.durationMin;
      }
    }
    final boardTime = hkTime.add(Duration(minutes: arrivePierMin));
    final nextDep = svc.nextDepartureMinForClass(
      opCode: opCode,
      routeNo: leg.routeNo,
      bound: bound,
      hkTime: boardTime,
      holidays: holidays,
      className: cls,
    );
    final wait = nextDep != null
        ? (nextDep - (boardTime.hour * 60 + boardTime.minute)).clamp(0, 1440)
        : null;
    final hw = svc.headwayMinForClass(
      opCode: opCode,
      routeNo: leg.routeNo,
      bound: bound,
      hkTime: boardTime,
      holidays: holidays,
      className: cls,
    );
    final upcoming = svc.upcomingDeparturesForClass(
      opCode: opCode,
      routeNo: leg.routeNo,
      bound: bound,
      hkTime: boardTime,
      holidays: holidays,
      className: cls,
    );
    final hwDisplay = svc.headwayDisplayForClass(
      opCode: opCode,
      routeNo: leg.routeNo,
      bound: bound,
      hkTime: boardTime,
      holidays: holidays,
      className: cls,
    );
    final avail = svc.getAvailableClassNames(
      opCode,
      leg.routeNo,
      bound,
      hkTime: hkTime,
      holidays: holidays,
    );
    final sharesOrd = (cls == 'Ordinary' || cls == 'Deluxe') &&
        avail.contains('Ordinary') &&
        avail.contains('Deluxe');
    return (
      waitMin: wait,
      nextDepartureMin: nextDep,
      upcomingDepartures: upcoming,
      headwayMin: hw,
      headwayDisplay: hwDisplay,
      boatType: FerryFareService.boatTypeLabelForClass(cls),
      sharesOrdinaryVessel: sharesOrd,
    );
  }

  int _ferryJourneyDeltaMin(
    RouteOption r, {
    String Function(RouteLeg leg)? classOverride,
  }) {
    int delta = 0;
    final hkTime = effectiveDepartureHk();
    final holidays = TransitDatabase.instance.holidays;
    final svc = FerryFareService.instance;
    int cumulativeBefore = 0;
    for (final l in r.legs) {
      if (l.mode == TransportMode.ferry || l.mode == TransportMode.starFerry) {
        final opCode = l.mode == TransportMode.starFerry ? 9 : 10;
        final bound = l.bound ?? 'O';
        final cls = classOverride?.call(l) ?? ferryClassForLeg(r.id, l);
        final classMin = svc.resolveJourneyMin(
          opCode: opCode,
          routeNo: l.routeNo,
          bound: bound,
          hkTime: hkTime,
          holidays: holidays,
          className: cls,
        );
        final baseMin = l.rideMin ?? l.durationMin;
        if (classMin != null) {
          delta += classMin - baseMin;
        }
        if (l.routeIdx != null &&
            (l.liveWaitMin == null || customDepartureHk != null) &&
            svc.hasTimetables(
              opCode,
              l.routeNo,
              bound,
              className: cls,
              hkTime: hkTime,
            )) {
          final arrivePier = l.arriveStopMin ?? cumulativeBefore;
          final boardTime = hkTime.add(Duration(minutes: arrivePier));
          final classWait = svc.waitMinutesForClass(
            opCode: opCode,
            routeNo: l.routeNo,
            bound: bound,
            boardTime: boardTime,
            holidays: holidays,
            className: cls,
          );
          if (classWait != null) {
            final bakedWait = l.rideMin != null
                ? (l.durationMin - l.rideMin!).clamp(0, 1440)
                : 0;
            delta += classWait - bakedWait;
          }
        }
      }
      cumulativeBefore += l.durationMin;
    }
    return delta;
  }

  String _cheapestClassForHighlight(RouteLeg leg) {
    final single = _singleCheapestClassForLeg(leg);
    if (single != null) return single;
    final opCode = leg.mode == TransportMode.starFerry ? 9 : 10;
    return FerryFareService.instance.defaultClassName(
      opCode,
      leg.routeNo,
      leg.bound ?? 'O',
      hkTime: effectiveDepartureHk(),
      holidays: TransitDatabase.instance.holidays,
      preferFastest: false,
    );
  }

  String _fastestClassForRanking(RouteOption r, RouteLeg leg) {
    final opCode = leg.mode == TransportMode.starFerry ? 9 : 10;
    final bound = leg.bound ?? 'O';
    final hkTime = effectiveDepartureHk();
    final holidays = TransitDatabase.instance.holidays;
    final svc = FerryFareService.instance;
    if (leg.routeIdx != null &&
        svc.hasTimetables(opCode, leg.routeNo, bound, hkTime: hkTime)) {
      final classes = svc.getAvailableClassNames(
        opCode,
        leg.routeNo,
        bound,
        hkTime: hkTime,
        holidays: holidays,
      );
      if (classes.length > 1) {
        String bestCls = classes.first;
        int bestLegTotal = 1 << 20;
        double bestFare = double.infinity;
        for (final c in classes) {
          final jm = svc.resolveJourneyMin(
                opCode: opCode,
                routeNo: leg.routeNo,
                bound: bound,
                hkTime: hkTime,
                holidays: holidays,
                className: c,
              ) ??
              (leg.rideMin ?? leg.durationMin);
          final tt = ferryTimetableForLeg(r, leg, className: c);
          if (tt != null && tt.waitMin == null) continue;
          final total = jm + (tt?.waitMin ?? 0);
          final f = svc.resolveFare(
                opCode: opCode,
                routeNo: leg.routeNo,
                bound: bound,
                hkTime: hkTime,
                holidays: holidays,
                passengerType: PassengerType.adult,
                className: c,
              ) ??
              double.infinity;
          if (total < bestLegTotal || (total == bestLegTotal && f < bestFare)) {
            bestLegTotal = total;
            bestFare = f;
            bestCls = c;
          }
        }
        if (bestLegTotal < (1 << 20)) return bestCls;
      }
    }
    return svc.defaultClassName(
      opCode,
      leg.routeNo,
      bound,
      hkTime: hkTime,
      holidays: holidays,
      preferFastest: true,
      fallbackJourneyMin: leg.rideMin ?? leg.durationMin,
    );
  }

  double cheapestFareForRanking(RouteOption opt) {
    if (opt.hasUnknownFare) return double.infinity;
    return FareCalculator.calculateOptionFare(
      opt,
      passengerType,
      applyDiscount: true,
      paymentMethod: paymentMethod,
      departureTimeHk: effectiveDepartureHk(),
      ferryClassForLeg: _cheapestClassForHighlight,
    );
  }

  int cheapestTimeMinForHighlight(RouteOption r) {
    final base = r.effectiveTotalTimeMin(
      includeLiveWait: customDepartureHk == null,
    );
    final delta = _ferryJourneyDeltaMin(
      r,
      classOverride: _cheapestClassForHighlight,
    );
    return (base + delta).clamp(1, 1 << 20);
  }

  int fastestTimeMinForRanking(RouteOption r) {
    final base = r.effectiveTotalTimeMin(
      includeLiveWait: customDepartureHk == null,
    );
    final delta = _ferryJourneyDeltaMin(
      r,
      classOverride: (leg) => _fastestClassForRanking(r, leg),
    );
    return (base + delta).clamp(1, 1 << 20);
  }

  double fastestFareForHighlight(RouteOption opt) {
    return FareCalculator.calculateOptionFare(
      opt,
      passengerType,
      applyDiscount: true,
      paymentMethod: paymentMethod,
      departureTimeHk: effectiveDepartureHk(),
      ferryClassForLeg: (leg) => _fastestClassForRanking(opt, leg),
    );
  }

  double fareFor(RouteOption opt) => FareCalculator.calculateOptionFare(
        opt,
        passengerType,
        applyDiscount: true,
        paymentMethod: paymentMethod,
        departureTimeHk: effectiveDepartureHk(),
        ferryClassForLeg: (leg) => ferryClassForLeg(opt.id, leg),
      );

  double origFareFor(RouteOption opt) => FareCalculator.calculateOptionFare(
        opt,
        passengerType,
        applyDiscount: false,
        paymentMethod: paymentMethod,
        departureTimeHk: effectiveDepartureHk(),
        ferryClassForLeg: (leg) => ferryClassForLeg(opt.id, leg),
      );

  ({int totalWaitMin, bool hasAnyLiveWait}) routeWaitSummary(RouteOption r) {
    int totalWait = 0;
    bool anyLive = false;
    int transitIdx = 0;
    for (final l in r.legs) {
      if (l.mode == TransportMode.walk) continue;
      final tt = l.routeIdx != null &&
              (l.liveWaitMin == null || customDepartureHk != null)
          ? ferryTimetableForLeg(r, l)
          : null;
      if (tt?.waitMin != null) {
        totalWait += tt!.waitMin!;
      } else if (customDepartureHk == null && l.liveWaitMin != null) {
        totalWait += l.liveWaitMin!;
        anyLive = true;
      } else if (l.rideMin != null && l.estimatedWaitMin != null) {
        totalWait += l.estimatedWaitMin!;
      } else if (transitIdx == 0 && customDepartureHk == null) {
        final m = r.firstLegEtaMatch();
        if (m != null) {
          totalWait += m.waitMin;
          anyLive = true;
        }
      }
      transitIdx++;
    }
    return (totalWaitMin: totalWait, hasAnyLiveWait: anyLive);
  }

  int effectiveTimeMin(RouteOption r) {
    final base = r.effectiveTotalTimeMin(
      includeLiveWait: customDepartureHk == null,
    );
    return (base + _ferryJourneyDeltaMin(r)).clamp(1, 1 << 20);
  }

  static String formatTimeHHmm(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  static String formatArrivalTime(DateTime depTime, int effectiveMin) {
    final arr = depTime.add(Duration(minutes: effectiveMin));
    final isNextDay = arr.year != depTime.year ||
        arr.month != depTime.month ||
        arr.day != depTime.day;
    final hhmm = formatTimeHHmm(arr);
    return isNextDay ? '翌日 $hhmm' : hhmm;
  }

  bool modeEnabled(TransportMode mode) {
    if (mode == TransportMode.walk) return true;
    if (mode == TransportMode.kmbCtb) {
      return enabledModes.contains(TransportMode.kmb) ||
          enabledModes.contains(TransportMode.ctb);
    }
    return enabledModes.contains(mode);
  }

  void recomputeRouteOrder() {
    int walkMinFor(RouteOption opt) {
      int total = 0;
      for (final l in opt.legs) {
        if (l.mode == TransportMode.walk) {
          total += l.walkMin ?? l.durationMin;
        }
      }
      return total;
    }

    int walkMetersFor(RouteOption opt) {
      int total = 0;
      for (final l in opt.legs) {
        if (l.mode == TransportMode.walk) {
          total += l.walkMeters ?? ((l.walkMin ?? l.durationMin) * 65);
        }
      }
      return total;
    }

    final sorted = [...routes]..sort((a, b) {
        final fa = cheapestFareForRanking(a);
        final fb = cheapestFareForRanking(b);
        final ta = fastestTimeMinForRanking(a);
        final tb = fastestTimeMinForRanking(b);
        if (sortBy == 'cheapest') {
          return fa != fb ? fa.compareTo(fb) : ta.compareTo(tb);
        }
        if (sortBy == 'fastest') {
          return ta != tb ? ta.compareTo(tb) : fa.compareTo(fb);
        }
        if (sortBy == 'transfers') {
          return a.transfers != b.transfers
              ? a.transfers.compareTo(b.transfers)
              : ta.compareTo(tb);
        }
        final wa = walkMinFor(a);
        final wb = walkMinFor(b);
        if (wa != wb) return wa.compareTo(wb);
        final ma = walkMetersFor(a);
        final mb = walkMetersFor(b);
        if (ma != mb) return ma.compareTo(mb);
        return ta != tb ? ta.compareTo(tb) : fa.compareTo(fb);
      });
    _pinnedRouteOrder = sorted.map((r) => r.id).toList();
  }

  List<RouteOption> getFilteredSortedRoutes() {
    if (enabledModes.isEmpty) return const [];
    final filtered = routes.where((r) {
      return r.legs.every((l) => modeEnabled(l.mode));
    }).toList();

    if (_pinnedRouteOrder.isEmpty && routes.isNotEmpty) {
      recomputeRouteOrder();
    }
    final orderIndex = <String, int>{
      for (int i = 0; i < _pinnedRouteOrder.length; i++) _pinnedRouteOrder[i]: i,
    };
    filtered.sort((a, b) {
      final ia = orderIndex[a.id] ?? (1 << 20);
      final ib = orderIndex[b.id] ?? (1 << 20);
      return ia.compareTo(ib);
    });
    return filtered;
  }

  /// Evaluates `最快` / `最平` badges for the currently displayed card [route]
  /// within [visibleRoutes] purely from each option's currently selected
  /// variant (plus [route]'s own selectable card variants); zero stored state.
  ({bool isFastest, bool isCheapest}) cardTagBadges(
    RouteOption route,
    List<RouteOption> visibleRoutes,
  ) {
    if (visibleRoutes.isEmpty) return (isFastest: false, isCheapest: false);

    int ownBestTime(RouteOption opt) {
      var best = effectiveTimeMin(opt);
      final base = opt.effectiveTotalTimeMin(
        includeLiveWait: customDepartureHk == null,
      );
      for (final leg in opt.legs) {
        final classes = availableFerryClassesForLeg(leg);
        if (classes.length <= 1) continue;
        for (final c in classes) {
          final delta = _ferryJourneyDeltaMin(
            opt,
            classOverride: (l) =>
                identical(l, leg) ? c : ferryClassForLeg(opt.id, l),
          );
          final t = (base + delta).clamp(1, 1 << 20);
          if (t < best) best = t;
        }
      }
      return best;
    }

    double? ownBestFare(RouteOption opt) {
      if (opt.hasUnknownFare) return null;
      var best = fareFor(opt);
      for (final leg in opt.legs) {
        final classes = availableFerryClassesForLeg(leg);
        if (classes.length <= 1) continue;
        for (final c in classes) {
          final f = FareCalculator.calculateOptionFare(
            opt,
            passengerType,
            applyDiscount: true,
            paymentMethod: paymentMethod,
            departureTimeHk: effectiveDepartureHk(),
            ferryClassForLeg: (l) =>
                identical(l, leg) ? c : ferryClassForLeg(opt.id, l),
          );
          if (f.isFinite && f < best) best = f;
        }
      }
      return best.isFinite ? best : null;
    }

    double? selectedMinFare;
    for (final opt in visibleRoutes) {
      if (opt.hasUnknownFare) continue;
      final f = fareFor(opt);
      if (!f.isFinite) continue;
      if (selectedMinFare == null || f < selectedMinFare) {
        selectedMinFare = f;
      }
    }
    final ownMinFare = ownBestFare(route);
    final effectiveMinFare = (selectedMinFare != null && ownMinFare != null)
        ? (ownMinFare < selectedMinFare ? ownMinFare : selectedMinFare)
        : (selectedMinFare ?? ownMinFare);
    final currentFare = fareFor(route);
    final bool isCheapest = effectiveMinFare != null &&
        !route.hasUnknownFare &&
        (currentFare - effectiveMinFare).abs() < 0.05;

    int? selectedMinTime;
    for (final opt in visibleRoutes) {
      final t = effectiveTimeMin(opt);
      if (selectedMinTime == null || t < selectedMinTime) {
        selectedMinTime = t;
      }
    }
    final ownMinTime = ownBestTime(route);
    final effectiveMinTime =
        selectedMinTime != null && ownMinTime < selectedMinTime
            ? ownMinTime
            : (selectedMinTime ?? ownMinTime);
    final currentTime = effectiveTimeMin(route);
    final bool isFastest = currentTime == effectiveMinTime;

    return (isFastest: isFastest, isCheapest: isCheapest);
  }

  /// Backward-compatible wrapper around timetable formatting for callers.
  static String formatFerryDepartureMin(int minuteOfDay) =>
      _formatHHmm(minuteOfDay);

  ({RouteOption? cheapest, RouteOption? fastest}) cheapestAndFastest(
    List<RouteOption> visibleRoutes,
  ) {
    if (visibleRoutes.isEmpty) return (cheapest: null, fastest: null);
    final knownFareRoutes =
        visibleRoutes.where((r) => !r.hasUnknownFare).toList();
    RouteOption? cheapest;
    if (knownFareRoutes.isNotEmpty) {
      knownFareRoutes.sort((a, b) {
        final fa = cheapestFareForRanking(a);
        final fb = cheapestFareForRanking(b);
        return fa != fb
            ? fa.compareTo(fb)
            : fastestTimeMinForRanking(a).compareTo(fastestTimeMinForRanking(b));
      });
      cheapest = knownFareRoutes.first;
    }
    final fastestList = [...visibleRoutes]
      ..sort((a, b) {
        final ta = fastestTimeMinForRanking(a);
        final tb = fastestTimeMinForRanking(b);
        return ta != tb
            ? ta.compareTo(tb)
            : cheapestFareForRanking(a).compareTo(cheapestFareForRanking(b));
      });
    return (cheapest: cheapest, fastest: fastestList.first);
  }
}
