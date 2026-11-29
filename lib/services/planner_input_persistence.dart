import 'dart:async';
import 'dart:convert';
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

  /// Validates a restored [TransitPlace] against the loaded [TransitDatabase].
  /// Returns `null` if a stop-backed place no longer resolves in the database.
  static TransitPlace? resolveAgainstDatabase(
    TransitPlace? place,
    TransitDatabase db,
  ) {
    if (place == null) return null;
    if (place.isGps) return null;
    if (!db.isLoaded) return place;

    // Stop-backed places (station/stop) must still exist in the database.
    if (place.category == PlaceCategory.mtr ||
        place.category == PlaceCategory.busStop ||
        place.category == PlaceCategory.minibusStop ||
        place.dbStopIdx != null) {
      final byId = db.getStopPlaceById(place.id);
      if (byId != null) return byId;
      final idx = place.dbStopIdx;
      if (idx != null && idx >= 0 && idx < db.stops.length) {
        final s = db.stops[idx];
        if (s.nameZh == place.nameZh) {
          return TransitPlace.fromDbStop(s);
        }
      }
      return null;
    }
    return place;
  }
}
