import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/transit_models.dart';
import 'app_prefs.dart';
import 'transit_database.dart';

/// Immutable snapshot of persisted planner inputs (schema v1).
class PlannerInputsSnapshot {
  static const int currentSchemaVersion = 1;
  static const Set<String> validSortKeys = {
    'less_walk',
    'cheapest',
    'fastest',
    'transfers',
  };

  final int schemaVersion;
  final bool useCurrentLocation;
  final TransitPlace? origin;
  final TransitPlace? dest;
  final DateTime? customDepartureHk;
  final PaymentMethod paymentMethod;
  final PassengerType passengerType;
  final double searchRadiusMeters;
  final Set<TransportMode> enabledModes;
  final String sortBy;

  const PlannerInputsSnapshot({
    this.schemaVersion = currentSchemaVersion,
    required this.useCurrentLocation,
    required this.origin,
    required this.dest,
    required this.customDepartureHk,
    required this.paymentMethod,
    required this.passengerType,
    required this.searchRadiusMeters,
    required this.enabledModes,
    required this.sortBy,
  });

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'useCurrentLocation': useCurrentLocation,
        // Never persist raw GPS coordinates when origin is current location.
        'origin': (!useCurrentLocation && origin != null)
            ? AppPrefs.placeToJson(origin!)
            : null,
        'dest': dest != null ? AppPrefs.placeToJson(dest!) : null,
        'departureMode': customDepartureHk == null ? 'now' : 'custom',
        'customDepartureIso': customDepartureHk?.toIso8601String(),
        'paymentMethod': paymentMethod.name,
        'passengerType': passengerType.name,
        'searchRadiusMeters': searchRadiusMeters,
        'enabledModes': enabledModes.map((m) => m.name).toList(),
        'sortBy': sortBy,
      };

  static TransitPlace? _parsePlace(dynamic raw) {
    if (raw is! Map) return null;
    try {
      final map = Map<String, dynamic>.from(raw);
      final lat = (map['lat'] as num?)?.toDouble();
      final lng = (map['lng'] as num?)?.toDouble();
      final zh = (map['zh'] ?? '').toString().trim();
      final en = (map['en'] ?? '').toString().trim();
      if (lat == null ||
          lng == null ||
          lat.isNaN ||
          lng.isNaN ||
          (zh.isEmpty && en.isEmpty)) {
        return null;
      }
      return AppPrefs.placeFromJson(map);
    } catch (_) {
      return null;
    }
  }

  /// Parses a JSON map into a [PlannerInputsSnapshot].
  /// Returns `null` if the schema version is missing/unknown or data is corrupt.
  static PlannerInputsSnapshot? fromJson(
    Map<String, dynamic> map, {
    DateTime? nowHk,
  }) {
    try {
      final ver = (map['schemaVersion'] as num?)?.toInt();
      if (ver != currentSchemaVersion) return null;

      final useCurrentLoc = map['useCurrentLocation'] == true;
      final origin = useCurrentLoc ? null : _parsePlace(map['origin']);
      final dest = _parsePlace(map['dest']);

      DateTime? customDep;
      final depMode = (map['departureMode'] ?? 'now').toString();
      if (depMode == 'custom') {
        final iso = map['customDepartureIso']?.toString();
        if (iso != null && iso.isNotEmpty) {
          final parsed = DateTime.tryParse(iso);
          final refNow = nowHk ?? TransitDatabase.nowHongKong();
          if (parsed != null && parsed.isAfter(refNow)) {
            customDep = parsed;
          }
        }
      }

      final payName = map['paymentMethod']?.toString();
      final paymentMethod = PaymentMethod.values.firstWhere(
        (e) => e.name == payName,
        orElse: () => PaymentMethod.octopus,
      );

      final passName = map['passengerType']?.toString();
      final passengerType = PassengerType.values.firstWhere(
        (e) => e.name == passName,
        orElse: () => PassengerType.adult,
      );

      final rawRadius = (map['searchRadiusMeters'] as num?)?.toDouble() ?? 400.0;
      final searchRadiusMeters =
          rawRadius.isNaN ? 400.0 : rawRadius.clamp(150.0, 1000.0).toDouble();

      final Set<TransportMode> enabledModes;
      final rawModes = map['enabledModes'];
      if (rawModes is List) {
        enabledModes = {};
        for (final item in rawModes) {
          final name = item?.toString();
          for (final m in TransportMode.values) {
            if (m.name == name) {
              enabledModes.add(m);
              break;
            }
          }
        }
      } else {
        enabledModes = Set<TransportMode>.from(kDefaultEnabledTransitModes);
      }

      final rawSort = map['sortBy']?.toString() ?? 'less_walk';
      final sortBy = validSortKeys.contains(rawSort) ? rawSort : 'less_walk';

      return PlannerInputsSnapshot(
        schemaVersion: currentSchemaVersion,
        useCurrentLocation: useCurrentLoc,
        origin: origin,
        dest: dest,
        customDepartureHk: customDep,
        paymentMethod: paymentMethod,
        passengerType: passengerType,
        searchRadiusMeters: searchRadiusMeters,
        enabledModes: enabledModes,
        sortBy: sortBy,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Versioned persistence store for planner inputs backed by [SharedPreferences].
class PlannerInputPersistence {
  PlannerInputPersistence._();
  static final PlannerInputPersistence instance = PlannerInputPersistence._();

  static const String keyPrefix = 'hk_commute_planner_inputs_';
  static const String storageKey =
      '${keyPrefix}v${PlannerInputsSnapshot.currentSchemaVersion}';
  static const Duration debounceDuration = Duration(milliseconds: 300);

  SharedPreferences? _prefs;
  PlannerInputsSnapshot? _cached;
  bool _preloaded = false;
  Timer? _debounceTimer;
  PlannerInputsSnapshot? _pendingSave;

  PlannerInputsSnapshot? get cachedSnapshot => _cached;
  bool get isPreloaded => _preloaded;

  @visibleForTesting
  void resetForTesting() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _pendingSave = null;
    _prefs = null;
    _cached = null;
    _preloaded = false;
  }

  Future<SharedPreferences?> _getPrefs() async {
    if (_prefs != null) return _prefs;
    try {
      _prefs = await SharedPreferences.getInstance();
      return _prefs;
    } catch (_) {
      return null;
    }
  }

  /// Loads persisted planner inputs into memory before the first build.
  Future<PlannerInputsSnapshot?> preload({DateTime? nowHk}) async {
    try {
      final sp = await _getPrefs();
      final raw = sp?.getString(storageKey);
      if (raw == null || raw.isEmpty) {
        _cached = null;
      } else {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          _cached = PlannerInputsSnapshot.fromJson(decoded, nowHk: nowHk);
        } else {
          _cached = null;
        }
      }
    } catch (_) {
      _cached = null;
    }
    _preloaded = true;
    return _cached;
  }

  /// Schedules a debounced (300 ms) save of [snapshot].
  void scheduleSave(PlannerInputsSnapshot snapshot) {
    _cached = snapshot;
    _pendingSave = snapshot;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounceDuration, () {
      final toWrite = _pendingSave;
      _pendingSave = null;
      if (toWrite != null) {
        _writeNow(toWrite);
      }
    });
  }

  /// Immediately flushes any pending debounced save (e.g. on app pause).
  Future<void> flush() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final toWrite = _pendingSave ?? _cached;
    _pendingSave = null;
    if (toWrite != null) {
      await _writeNow(toWrite);
    }
  }

  /// Immediately writes [snapshot] to storage.
  Future<void> saveNow(PlannerInputsSnapshot snapshot) async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _pendingSave = null;
    _cached = snapshot;
    await _writeNow(snapshot);
  }

  Future<void> _writeNow(PlannerInputsSnapshot snapshot) async {
    try {
      final sp = await _getPrefs();
      if (sp == null) return;
      await sp.setString(storageKey, jsonEncode(snapshot.toJson()));
    } catch (_) {
      // Ignore storage write errors gracefully.
    }
  }

  /// Clears persisted planner inputs from storage and memory.
  Future<void> clear() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _pendingSave = null;
    _cached = null;
    try {
      final sp = await _getPrefs();
      await sp?.remove(storageKey);
    } catch (_) {
      // Ignore storage clear errors gracefully.
    }
  }

  static double _haversineMeters(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const r = 6371000.0;
    final p1 = lat1 * math.pi / 180.0;
    final p2 = lat2 * math.pi / 180.0;
    final dp = (lat2 - lat1) * math.pi / 180.0;
    final dl = (lng2 - lng1) * math.pi / 180.0;
    final a = math.sin(dp / 2) * math.sin(dp / 2) +
        math.cos(p1) * math.cos(p2) * math.sin(dl / 2) * math.sin(dl / 2);
    return 2 * r * math.asin(math.sqrt(a));
  }

  static const Map<String, String> defaultStopIdAliases = {};

  static TransitPlace _preserveTitle(
    TransitPlace resolved,
    TransitPlace original,
  ) {
    if (original.nameZh.isNotEmpty && original.nameZh != resolved.nameZh) {
      return TransitPlace(
        id: resolved.id,
        nameZh: original.nameZh,
        nameEn: resolved.nameEn,
        lat: resolved.lat,
        lng: resolved.lng,
        category: resolved.category,
        subtitle: resolved.subtitle,
        dbStopIdx: resolved.dbStopIdx,
        isGps: resolved.isGps,
      );
    }
    return resolved;
  }

  /// Validates and resolves a persisted [TransitPlace] against [db].
  /// Never uses the saved `dbStopIdx` to identify a stop.
  static TransitPlace? resolveAgainstDatabase(
    TransitPlace? place,
    TransitDatabase db, {
    Map<String, String> aliasMap = defaultStopIdAliases,
  }) {
    if (place == null) return null;
    if (place.isGps) return null;
    if (!db.isLoaded) return place;

    final isStopCategoryOrId = place.category == PlaceCategory.mtr ||
        place.category == PlaceCategory.busStop ||
        place.category == PlaceCategory.minibusStop ||
        place.id.startsWith('stop-');
    if (!isStopCategoryOrId) {
      if (place.dbStopIdx != null) {
        return TransitPlace(
          id: place.id,
          nameZh: place.nameZh,
          nameEn: place.nameEn,
          lat: place.lat,
          lng: place.lng,
          category: place.category,
          subtitle: place.subtitle,
          dbStopIdx: null,
          isGps: place.isGps,
        );
      }
      return place;
    }

    final hasStopPrefix = place.id.startsWith('stop-');
    final isStopBacked = place.category == PlaceCategory.mtr ||
        place.category == PlaceCategory.busStop ||
        place.category == PlaceCategory.minibusStop ||
        place.dbStopIdx != null;
    final rawId = hasStopPrefix ? place.id.substring(5) : place.id;

    // 1. Alias map (old ID -> new ID, one hop only)
    final aliasedId = aliasMap[rawId];
    if (aliasedId != null) {
      final byAlias = db.getStopPlaceById(aliasedId);
      if (byAlias != null) return _preserveTitle(byAlias, place);
    }

    // 2. Exact ID
    final byId = db.getStopPlaceById(rawId);
    if (byId != null) return _preserveTitle(byId, place);

    // 3. Same nameZh within 50 m (nearest wins), only for stop-backed places
    if (isStopBacked && place.nameZh.isNotEmpty) {
      DbStop? nearest;
      double nearestDist = 50.000001;
      for (final s in db.stops) {
        if (s.nameZh == place.nameZh) {
          final d = _haversineMeters(
            place.lat,
            place.lng,
            s.lat,
            s.lng,
          );
          if (d < nearestDist) {
            nearestDist = d;
            nearest = s;
          }
        }
      }
      if (nearest != null) {
        return _preserveTitle(
          TransitPlace.fromDbStop(
            nearest,
            routePreview: db.routePreviewForStop(nearest.idx),
          ),
          place,
        );
      }
    }

    // 4. Unresolved: keep saved name and coordinates as non-stop landmark
    return TransitPlace(
      id: place.id,
      nameZh: place.nameZh,
      nameEn: place.nameEn,
      lat: place.lat,
      lng: place.lng,
      category: PlaceCategory.landmark,
      subtitle: place.subtitle,
      dbStopIdx: null,
      isGps: place.isGps,
    );
  }
}
