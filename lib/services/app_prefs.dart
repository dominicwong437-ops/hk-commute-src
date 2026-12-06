import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/transit_models.dart';

enum AppFontSize { small, medium, large, extraLarge }

extension AppFontSizeX on AppFontSize {
  String get label {
    switch (this) {
      case AppFontSize.small:
        return '小';
      case AppFontSize.medium:
        return '標準';
      case AppFontSize.large:
        return '大';
      case AppFontSize.extraLarge:
        return '特大';
    }
  }

  double get scaleFactor {
    switch (this) {
      case AppFontSize.small:
        return 0.88;
      case AppFontSize.medium:
        return 1.0;
      case AppFontSize.large:
        return 1.16;
      case AppFontSize.extraLarge:
        return 1.34;
    }
  }
}

class FavoriteRouteEntry {
  final int opCode;
  final String routeNo;
  final String bound;
  final String serviceType;
  final String origZh;
  final String destZh;

  const FavoriteRouteEntry({
    required this.opCode,
    required this.routeNo,
    required this.bound,
    required this.serviceType,
    required this.origZh,
    required this.destZh,
  });

  String get key => '$opCode|$routeNo|$bound|$serviceType';

  factory FavoriteRouteEntry.fromDbRoute(DbRoute r) => FavoriteRouteEntry(
        opCode: r.opCode,
        routeNo: r.routeNo,
        bound: r.bound,
        serviceType: r.serviceType,
        origZh: r.origZh,
        destZh: r.destZh,
      );

  Map<String, dynamic> toJson() => {
        'op': opCode,
        'no': routeNo,
        'b': bound,
        'st': serviceType,
        'o': origZh,
        'd': destZh,
      };

  factory FavoriteRouteEntry.fromJson(Map<String, dynamic> m) =>
      FavoriteRouteEntry(
        opCode: (m['op'] as num?)?.toInt() ?? 0,
        routeNo: (m['no'] ?? '').toString(),
        bound: (m['b'] ?? '').toString(),
        serviceType: (m['st'] ?? '1').toString(),
        origZh: (m['o'] ?? '').toString(),
        destZh: (m['d'] ?? '').toString(),
      );
}

class RecentTripRecord {
  final TransitPlace origin;
  final TransitPlace dest;
  final int timestampMs;

  const RecentTripRecord({
    required this.origin,
    required this.dest,
    required this.timestampMs,
  });

  String get key => '${origin.id}=>${dest.id}';

  Map<String, dynamic> toJson() => {
        'o': AppPrefs.placeToJson(origin),
        'd': AppPrefs.placeToJson(dest),
        'ts': timestampMs,
      };

  factory RecentTripRecord.fromJson(Map<String, dynamic> m) => RecentTripRecord(
        origin: AppPrefs.placeFromJson(m['o'] as Map<String, dynamic>),
        dest: AppPrefs.placeFromJson(m['d'] as Map<String, dynamic>),
        timestampMs: (m['ts'] as num?)?.toInt() ?? 0,
      );
}

/// Persistent user preferences backed by [SharedPreferences] with a one-time
/// automatic migration from the legacy custom Android `MethodChannel('getPref')`.
class AppPrefs extends ChangeNotifier {
  AppPrefs._();
  static final AppPrefs instance = AppPrefs._();

  static const MethodChannel _legacyChannel =
      MethodChannel('com.hktransit.hk_transit_app/location');
  static const String _storageKey = 'hk_transit_app_state_v1';
  static const String _migratedLegacyKey = 'hk_transit_migrated_legacy_prefs_v1';
  static const List<String> _otaKeys = [
    'ota_landmarks_json',
    'ota_landmarks_ver',
    'ota_exits_json',
    'ota_exits_ver',
    'ota_hubs_json',
    'ota_hubs_ver',
  ];
  static const int maxRecentTrips = 10;

  SharedPreferences? _prefs;
  bool _loaded = false;
  AppFontSize _fontSize = AppFontSize.medium;
  ThemeMode _themeMode = ThemeMode.light;
  bool _ecoDataSaver = false;
  bool _avoidHighFareRoutes = true;
  final List<TransitPlace> _favoritePlaces = [];
  final List<FavoriteRouteEntry> _favoriteRoutes = [];
  final List<RecentTripRecord> _recentTrips = [];

  AppFontSize get fontSize => _fontSize;
  ThemeMode get themeMode => _themeMode;
  bool get ecoDataSaver => _ecoDataSaver;
  bool get avoidHighFareRoutes => _avoidHighFareRoutes;
  List<TransitPlace> get favoritePlaces => List.unmodifiable(_favoritePlaces);
  List<FavoriteRouteEntry> get favoriteRoutes =>
      List.unmodifiable(_favoriteRoutes);
  List<RecentTripRecord> get recentTrips => List.unmodifiable(_recentTrips);

  static Map<String, dynamic> placeToJson(TransitPlace p) => {
        'id': p.id,
        'zh': p.nameZh,
        'en': p.nameEn,
        'lat': p.lat,
        'lng': p.lng,
        'cat': p.category.index,
        'sub': p.subtitle,
        'idx': p.dbStopIdx,
      };

  static TransitPlace placeFromJson(Map<String, dynamic> m) {
    final catIdx = (m['cat'] as num?)?.toInt() ?? 0;
    final safeCat =
        (catIdx >= 0 && catIdx < PlaceCategory.values.length) ? catIdx : 0;
    return TransitPlace(
      id: (m['id'] ?? '').toString(),
      nameZh: (m['zh'] ?? '').toString(),
      nameEn: (m['en'] ?? '').toString(),
      lat: (m['lat'] as num?)?.toDouble() ?? 22.3193,
      lng: (m['lng'] as num?)?.toDouble() ?? 114.1694,
      category: PlaceCategory.values[safeCat],
      subtitle: (m['sub'] ?? '').toString(),
      dbStopIdx: (m['idx'] as num?)?.toInt(),
    );
  }

  Future<void>? _loadingFuture;

  @visibleForTesting
  void resetForTesting() {
    _prefs = null;
    _loaded = false;
    _loadingFuture = null;
    _fontSize = AppFontSize.medium;
    _themeMode = ThemeMode.light;
    _ecoDataSaver = false;
    _avoidHighFareRoutes = true;
    _badWeatherMode = false;
    _walkSpeedKmh = kDefaultWalkSpeedKmh;
    _homePlace = null;
    _workPlace = null;
    _favoritePlaces.clear();
    _favoriteRoutes.clear();
    _recentTrips.clear();
    _otaCache.clear();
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

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    if (_loadingFuture != null) return _loadingFuture!;
    _loadingFuture = _doLoad().catchError((Object _) {
      _loadingFuture = null;
    });
    return _loadingFuture!;
  }

  Future<void> _migrateLegacyPrefsIfNeeded(SharedPreferences sp) async {
    if (sp.getBool(_migratedLegacyKey) == true) return;
    try {
      final legacyMain = await _legacyChannel.invokeMethod<String>(
        'getPref',
        {'key': _storageKey},
      );
      if (legacyMain != null &&
          legacyMain.isNotEmpty &&
          (sp.getString(_storageKey)?.isEmpty ?? true)) {
        await sp.setString(_storageKey, legacyMain);
      }
      for (final k in _otaKeys) {
        final legacyVal = await _legacyChannel.invokeMethod<String>(
          'getPref',
          {'key': k},
        );
        if (legacyVal != null &&
            legacyVal.isNotEmpty &&
            (sp.getString(k)?.isEmpty ?? true)) {
          await sp.setString(k, legacyVal);
        }
      }
    } catch (_) {
      // Legacy Android MethodChannel unavailable (e.g. fresh non-Android host or tests)
    }
    await sp.setBool(_migratedLegacyKey, true);
  }

  Future<void> _doLoad() async {
    final sp = await _getPrefs();
    if (sp != null) {
      await _migrateLegacyPrefsIfNeeded(sp);

      try {
        final raw = sp.getString(_storageKey);
        if (raw != null && raw.isNotEmpty) {
          final map = jsonDecode(raw) as Map<String, dynamic>;

          final fsIdx = (map['fontSize'] as num?)?.toInt() ?? 1;
          if (fsIdx >= 0 && fsIdx < AppFontSize.values.length) {
            _fontSize = AppFontSize.values[fsIdx];
          }
          final tmIdx =
              (map['themeMode'] as num?)?.toInt() ?? ThemeMode.light.index;
          if (tmIdx >= 0 && tmIdx < ThemeMode.values.length) {
            final loaded = ThemeMode.values[tmIdx];
            _themeMode = loaded == ThemeMode.system ? ThemeMode.light : loaded;
          }
          _ecoDataSaver = (map['ecoDataSaver'] as bool?) ?? false;
          _avoidHighFareRoutes = (map['avoidHighFareRoutes'] as bool?) ?? true;
          _badWeatherMode = map['badWeatherMode'] == true;
          final rawWalk = (map['walkSpeedKmh'] as num?)?.toDouble();
          if (rawWalk != null) {
            _walkSpeedKmh = rawWalk.clamp(kMinWalkSpeedKmh, kMaxWalkSpeedKmh);
          }

          final homeRaw = map['homePlace'];
          if (homeRaw is Map<String, dynamic>) {
            _homePlace = placeFromJson(homeRaw);
          } else {
            _homePlace = null;
          }

          final workRaw = map['workPlace'];
          if (workRaw is Map<String, dynamic>) {
            _workPlace = placeFromJson(workRaw);
          } else {
            _workPlace = null;
          }

          _favoritePlaces.clear();
          for (final item in (map['favPlaces'] as List<dynamic>? ?? const [])) {
            _favoritePlaces.add(placeFromJson(item as Map<String, dynamic>));
          }

          _favoriteRoutes.clear();
          for (final item in (map['favRoutes'] as List<dynamic>? ?? const [])) {
            _favoriteRoutes
                .add(FavoriteRouteEntry.fromJson(item as Map<String, dynamic>));
          }

          _recentTrips.clear();
          for (final item in (map['recentTrips'] as List<dynamic>? ?? const [])) {
            _recentTrips
                .add(RecentTripRecord.fromJson(item as Map<String, dynamic>));
          }
          if (_recentTrips.length > maxRecentTrips) {
            _recentTrips.removeRange(maxRecentTrips, _recentTrips.length);
          }
        }
      } catch (_) {
        // Safe fallback on corrupted main JSON
      }

      // Restore OTA hot-update cache keys independently
      for (final k in _otaKeys) {
        final val = sp.getString(k);
        if (val != null && val.isNotEmpty) {
          _otaCache[k] = val;
        }
      }
    }

    _loaded = true;
    notifyListeners();
  }


  bool _badWeatherMode = false;
  bool get badWeatherMode => _badWeatherMode;

  static const double kDefaultWalkSpeedKmh = 4.1;
  static const double kMinWalkSpeedKmh = 3.0;
  static const double kMaxWalkSpeedKmh = 6.0;
  double _walkSpeedKmh = kDefaultWalkSpeedKmh;
  double get walkSpeedKmh => _walkSpeedKmh;
  double get walkSpeedMultiplier => _walkSpeedKmh / kDefaultWalkSpeedKmh;

  /// Scales a base walking duration (minutes, calibrated at [kDefaultWalkSpeedKmh])
  /// by the user's walking speed multiplier. Returns 0 if [baseMinutes] <= 0;
  /// otherwise clamps to at least 1 minute. Wait times must NOT use this helper.
  static int scaleWalkMinutes(int baseMinutes, {double? multiplier}) {
    if (baseMinutes <= 0) return 0;
    final m = multiplier ?? instance.walkSpeedMultiplier;
    if ((m - 1.0).abs() < 1e-6) return baseMinutes;
    return (baseMinutes / m).round().clamp(1, 999);
  }

  TransitPlace? _homePlace;
  TransitPlace? get homePlace => _homePlace;

  TransitPlace? _workPlace;
  TransitPlace? get workPlace => _workPlace;

  final Map<String, String> _otaCache = {};

  String? getString(String key) => _otaCache[key];
  Future<void> setString(String key, String value) async {
    _otaCache[key] = value;
    final sp = await _getPrefs();
    if (sp != null) {
      await sp.setString(key, value);
    }
  }

  Future<void> removeKey(String key) async {
    _otaCache.remove(key);
    final sp = await _getPrefs();
    if (sp != null) {
      await sp.remove(key);
    }
  }

  int? getInt(String key) => int.tryParse(_otaCache[key] ?? '');
  Future<void> setInt(String key, int value) async {
    await setString(key, value.toString());
  }

  Future<void> _persist() async {
    final sp = await _getPrefs();
    if (sp == null) return;
    try {
      final payload = jsonEncode({
        'fontSize': _fontSize.index,
        'themeMode': _themeMode.index,
        'ecoDataSaver': _ecoDataSaver,
        'avoidHighFareRoutes': _avoidHighFareRoutes,
        'badWeatherMode': _badWeatherMode,
        'walkSpeedKmh': _walkSpeedKmh,
        if (_homePlace != null) 'homePlace': placeToJson(_homePlace!),
        if (_workPlace != null) 'workPlace': placeToJson(_workPlace!),
        'favPlaces': _favoritePlaces.map(placeToJson).toList(),
        'favRoutes': _favoriteRoutes.map((e) => e.toJson()).toList(),
        'recentTrips': _recentTrips.map((e) => e.toJson()).toList(),
      });
      await sp.setString(_storageKey, payload);
    } catch (_) {
      // Ignore serialization errors in tests
    }
  }

  Future<void> setFontSize(AppFontSize size) async {
    if (_fontSize == size) return;
    _fontSize = size;
    notifyListeners();
    await _persist();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    notifyListeners();
    await _persist();
  }

  Future<void> setEcoDataSaver(bool enabled) async {
    if (_ecoDataSaver == enabled) return;
    _ecoDataSaver = enabled;
    notifyListeners();
    await _persist();
  }

  Future<void> setAvoidHighFareRoutes(bool enabled) async {
    if (_avoidHighFareRoutes == enabled) return;
    _avoidHighFareRoutes = enabled;
    notifyListeners();
    await _persist();
  }

  Future<void> setBadWeatherMode(bool enabled) async {
    if (_badWeatherMode == enabled) return;
    _badWeatherMode = enabled;
    notifyListeners();
    await _persist();
  }

  Future<void> setWalkSpeedKmh(double kmh) async {
    final clamped = (kmh.clamp(kMinWalkSpeedKmh, kMaxWalkSpeedKmh) * 10).round() / 10.0;
    if (_walkSpeedKmh == clamped) return;
    _walkSpeedKmh = clamped;
    notifyListeners();
    await _persist();
  }

  Future<void> setHomePlace(TransitPlace? place) async {
    _homePlace = place;
    notifyListeners();
    await _persist();
  }

  Future<void> setWorkPlace(TransitPlace? place) async {
    _workPlace = place;
    notifyListeners();
    await _persist();
  }

  bool isPlaceFavorite(String placeId) =>
      _favoritePlaces.any((p) => p.id == placeId);

  Future<bool> toggleFavoritePlace(TransitPlace place) async {
    final idx = _favoritePlaces.indexWhere((p) => p.id == place.id);
    bool added;
    if (idx >= 0) {
      _favoritePlaces.removeAt(idx);
      added = false;
    } else {
      _favoritePlaces.insert(0, place);
      if (_favoritePlaces.length > 30) {
        _favoritePlaces.removeLast();
      }
      added = true;
    }
    notifyListeners();
    await _persist();
    return added;
  }

  Future<void> renameFavoritePlace(String placeId, String newNameZh) async {
    final trimmed = newNameZh.trim();
    if (trimmed.isEmpty) return;
    final idx = _favoritePlaces.indexWhere((p) => p.id == placeId);
    if (idx < 0) return;
    final old = _favoritePlaces[idx];
    _favoritePlaces[idx] = TransitPlace(
      id: old.id,
      nameZh: trimmed,
      nameEn: old.nameEn,
      lat: old.lat,
      lng: old.lng,
      category: old.category,
      subtitle: old.subtitle,
      dbStopIdx: old.dbStopIdx,
      isGps: old.isGps,
    );
    notifyListeners();
    await _persist();
  }

  Future<void> removeFavoritePlace(String placeId) async {
    final before = _favoritePlaces.length;
    _favoritePlaces.removeWhere((p) => p.id == placeId);
    if (_favoritePlaces.length == before) return;
    notifyListeners();
    await _persist();
  }

  bool isRouteFavorite(DbRoute route) {
    final k = '${route.opCode}|${route.routeNo}|${route.bound}|${route.serviceType}';
    return _favoriteRoutes.any((r) => r.key == k);
  }

  Future<bool> toggleFavoriteRoute(DbRoute route) async {
    final entry = FavoriteRouteEntry.fromDbRoute(route);
    final idx = _favoriteRoutes.indexWhere((r) => r.key == entry.key);
    bool added;
    if (idx >= 0) {
      _favoriteRoutes.removeAt(idx);
      added = false;
    } else {
      _favoriteRoutes.insert(0, entry);
      if (_favoriteRoutes.length > 30) {
        _favoriteRoutes.removeLast();
      }
      added = true;
    }
    notifyListeners();
    await _persist();
    return added;
  }

  Future<void> recordRecentTrip(TransitPlace origin, TransitPlace dest) async {
    // Do not save ephemeral raw GPS IDs without stable names if identical
    final rec = RecentTripRecord(
      origin: origin,
      dest: dest,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    );
    _recentTrips.removeWhere(
      (r) =>
          r.key == rec.key ||
          (r.origin.nameZh == origin.nameZh && r.dest.nameZh == dest.nameZh),
    );
    _recentTrips.insert(0, rec);
    if (_recentTrips.length > maxRecentTrips) {
      _recentTrips.removeRange(maxRecentTrips, _recentTrips.length);
    }
    notifyListeners();
    await _persist();
  }

  Future<void> clearRecentTrips() async {
    _recentTrips.clear();
    notifyListeners();
    await _persist();
  }
}
