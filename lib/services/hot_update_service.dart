import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import '../data/hk_landmarks.dart';
import 'app_prefs.dart';

/// Official Hong Kong Government Lands Department (地政總署) 3D Indoor MTR Station Exit.
/// Source: `assets/mtr_exits_official.json` (loaded & hot-updated via [HotUpdateService]).
class OfficialMtrExit {
  final String code;
  final double lat;
  final double lng;
  const OfficialMtrExit(this.code, this.lat, this.lng);
}

/// Lightweight OTA hot-update service for static transit datasets
/// (landmarks, MTR exits & KMB interchange hubs). Falls back to bundled `assets/*.json`
/// and compiled-in constants so the app works 100% offline.
class HotUpdateService {
  HotUpdateService._();
  static final HotUpdateService instance = HotUpdateService._();

  /// Remote manifest URL (GitHub Pages / Cloudflare R2 / Firebase Hosting).
  /// Leave empty until remote endpoint is deployed to avoid unnecessary network requests.
  /// Expected JSON: {"landmarks_version": 1, "landmarks_url": "...", "exits_version": 1, "exits_url": "...",
  ///                 "hubs_version": 1, "hubs_url": "..."}
  static const String defaultManifestUrl = '';

  static const String _prefLandmarksJson = 'ota_landmarks_json';
  static const String _prefLandmarksVer = 'ota_landmarks_ver';
  static const String _prefExitsJson = 'ota_exits_json';
  static const String _prefExitsVer = 'ota_exits_ver';
  static const String _prefHubsJson = 'ota_hubs_json';
  static const String _prefHubsVer = 'ota_hubs_ver';

  /// Bundled KMB interchange hub matrix (year-agnostic filename; OTA-updatable).
  static const String hubsAssetPath = 'assets/kmb_interchange_hubs.json';

  bool _initialized = false;
  int landmarksVersion = 1;
  int exitsVersion = 1;
  int hubsVersion = 1;

  List<HkLandmark>? _overrideLandmarks;
  Map<String, List<OfficialMtrExit>>? _overrideExits;
  String? _activeHubsJson;
  final List<VoidCallback> _hubsListeners = [];

  /// Raw JSON of the currently active hub matrix (OTA cache or bundled asset).
  String? get activeHubsJson => _activeHubsJson;

  /// Registers a callback fired when the active hub matrix changes
  /// (OTA download applied or cache cleared back to bundled asset).
  void addHubsListener(VoidCallback cb) {
    if (!_hubsListeners.contains(cb)) _hubsListeners.add(cb);
  }

  void _notifyHubsChanged() {
    for (final cb in List<VoidCallback>.of(_hubsListeners)) {
      try {
        cb();
      } catch (e) {
        debugPrint('HotUpdate hubs listener error: $e');
      }
    }
  }

  List<HkLandmark> get activeLandmarks => _overrideLandmarks ?? const [];
  Map<String, List<OfficialMtrExit>> get activeMtrExits =>
      _overrideExits ?? const {};

  /// Estimates bytes occupied by persisted OTA hot-update payloads in AppPrefs.
  int estimateCacheBytes() {
    final prefs = AppPrefs.instance;
    int bytes = 0;
    for (final k in const [
      _prefLandmarksJson,
      _prefLandmarksVer,
      _prefExitsJson,
      _prefExitsVer,
      _prefHubsJson,
      _prefHubsVer,
    ]) {
      final v = prefs.getString(k);
      if (v != null && v.isNotEmpty) {
        bytes += utf8.encode(v).length;
      }
    }
    return bytes;
  }

  /// Clears downloaded OTA landmarks & MTR exits updates, falls back to bundled
  /// `assets/` versions, and resets initialization so future checks can run again.
  Future<void> clearCache() async {
    final prefs = AppPrefs.instance;
    await prefs.removeKey(_prefLandmarksJson);
    await prefs.removeKey(_prefLandmarksVer);
    await prefs.removeKey(_prefExitsJson);
    await prefs.removeKey(_prefExitsVer);
    await prefs.removeKey(_prefHubsJson);
    await prefs.removeKey(_prefHubsVer);
    _overrideLandmarks = null;
    _overrideExits = null;
    _activeHubsJson = null;
    landmarksVersion = 1;
    exitsVersion = 1;
    hubsVersion = 1;
    _initialized = false;
    await init(checkRemote: false);
    _notifyHubsChanged();
  }

  /// Re-runs initialization against current prefs (used by tests to simulate
  /// an app restart after an OTA payload has been persisted).
  @visibleForTesting
  Future<void> reloadForTesting() async {
    _initialized = false;
    _activeHubsJson = null;
    await init(checkRemote: false);
    _notifyHubsChanged();
  }

  /// Returns the active hub matrix JSON, picking the newer of OTA cache vs
  /// bundled asset. Safe to call before [init].
  Future<String> resolveHubsJson() async {
    final active = _activeHubsJson;
    if (active != null) return active;
    await _resolveHubs();
    return _activeHubsJson ?? await rootBundle.loadString(hubsAssetPath);
  }

  Future<void> _resolveHubs() async {
    try {
      String? assetHubs;
      int assetVer = 0;
      try {
        assetHubs = await rootBundle.loadString(hubsAssetPath);
        assetVer = _peekVersion(assetHubs);
      } catch (_) {}

      final prefs = AppPrefs.instance;
      final cached = prefs.getString(_prefHubsJson);
      final cachedVer = (cached != null && cached.isNotEmpty)
          ? (prefs.getInt(_prefHubsVer) ?? _peekVersion(cached))
          : 0;

      if (cached != null &&
          cached.isNotEmpty &&
          cachedVer >= assetVer &&
          _isValidHubsJson(cached)) {
        _activeHubsJson = cached;
        hubsVersion = cachedVer;
        return;
      }
      if (assetHubs != null && _isValidHubsJson(assetHubs)) {
        _activeHubsJson = assetHubs;
        hubsVersion = assetVer;
      }
    } catch (e) {
      debugPrint('HotUpdate hubs fallback to bundled asset: $e');
    }
  }

  bool _isValidHubsJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return false;
      final list = decoded['interchanges'];
      return list is List && list.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<void> init({bool checkRemote = true}) async {
    if (_initialized) return;
    _initialized = true;

    final prefs = AppPrefs.instance;

    // 1. Compare bundled assets/hk_landmarks.json vs cached OTA landmarks; pick newer version
    try {
      String? assetLm;
      int assetVer = 0;
      try {
        assetLm = await rootBundle.loadString('assets/hk_landmarks.json');
        assetVer = _peekVersion(assetLm);
      } catch (_) {}

      final cachedLm = prefs.getString(_prefLandmarksJson);
      final cachedVer = (cachedLm != null && cachedLm.isNotEmpty)
          ? (prefs.getInt(_prefLandmarksVer) ?? _peekVersion(cachedLm))
          : 0;

      bool applied = false;
      if (cachedLm != null && cachedLm.isNotEmpty && cachedVer >= assetVer) {
        applied = _applyLandmarksJson(cachedLm);
        if (applied && cachedVer > landmarksVersion) {
          landmarksVersion = cachedVer;
        }
      }
      if (!applied && assetLm != null && assetLm.isNotEmpty) {
        _applyLandmarksJson(assetLm);
      }
    } catch (e) {
      debugPrint('HotUpdate landmarks fallback to built-in: $e');
    }

    // 2. Compare bundled assets/mtr_exits_official.json vs cached OTA MTR exits; pick newer version
    try {
      String? assetEx;
      int assetVer = 0;
      try {
        assetEx = await rootBundle.loadString('assets/mtr_exits_official.json');
        assetVer = _peekVersion(assetEx);
      } catch (_) {}

      final cachedEx = prefs.getString(_prefExitsJson);
      final cachedVer = (cachedEx != null && cachedEx.isNotEmpty)
          ? (prefs.getInt(_prefExitsVer) ?? _peekVersion(cachedEx))
          : 0;

      bool applied = false;
      if (cachedEx != null && cachedEx.isNotEmpty && cachedVer >= assetVer) {
        applied = _applyExitsJson(cachedEx);
        if (applied && cachedVer > exitsVersion) {
          exitsVersion = cachedVer;
        }
      }
      if (!applied && assetEx != null && assetEx.isNotEmpty) {
        _applyExitsJson(assetEx);
      }
    } catch (e) {
      debugPrint('HotUpdate MTR exits fallback to built-in: $e');
    }

    // 3. KMB interchange hub matrix (OTA cache vs bundled asset)
    await _resolveHubs();

    // 4. Silent background version check (skipped in Eco/Data Saver mode)
    if (checkRemote && !prefs.ecoDataSaver) {
      _checkRemoteUpdates();
    }
  }

  int _peekVersion(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return (decoded['version'] as num?)?.toInt() ?? 1;
      }
    } catch (_) {}
    return 0;
  }

  bool _applyLandmarksJson(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) return false;
    final ver = (decoded['version'] as num?)?.toInt() ?? 1;
    final list = decoded['landmarks'] as List<dynamic>?;
    if (list == null || list.isEmpty) return false;
    final parsed = list.map((e) {
      final m = e as Map<String, dynamic>;
      return HkLandmark(
        id: m['id'] as String,
        nameZh: m['nameZh'] as String,
        nameEn: m['nameEn'] as String,
        district: m['district'] as String,
        districtEn: (m['districtEn'] as String?) ?? '',
        tag: m['tag'] as String,
        lat: (m['lat'] as num).toDouble(),
        lng: (m['lng'] as num).toDouble(),
        aliases: ((m['aliases'] as List<dynamic>?) ?? const [])
            .map((a) => a.toString())
            .toList(),
      );
    }).toList();
    if (parsed.isEmpty) return false;
    _overrideLandmarks = parsed;
    landmarksVersion = ver;
    return true;
  }

  bool _applyExitsJson(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) return false;
    final ver = (decoded['version'] as num?)?.toInt() ?? 1;
    final exitsObj = decoded['exits'] as Map<String, dynamic>?;
    if (exitsObj == null || exitsObj.isEmpty) return false;
    final parsed = <String, List<OfficialMtrExit>>{};
    for (final entry in exitsObj.entries) {
      final arr = entry.value as List<dynamic>;
      parsed[entry.key] = arr.map((e) {
        final m = e as Map<String, dynamic>;
        return OfficialMtrExit(
          m['code'] as String,
          (m['lat'] as num).toDouble(),
          (m['lng'] as num).toDouble(),
        );
      }).toList();
    }
    if (parsed.isEmpty) return false;
    _overrideExits = parsed;
    exitsVersion = ver;
    return true;
  }

  Future<void> _checkRemoteUpdates({
    String manifestUrl = defaultManifestUrl,
  }) async {
    final trimmedUrl = manifestUrl.trim();
    if (trimmedUrl.isEmpty) return;
    try {
      final resp = await http
          .get(Uri.parse(trimmedUrl))
          .timeout(const Duration(seconds: 4));
      if (resp.statusCode != 200) return;
      final manifest = jsonDecode(resp.body) as Map<String, dynamic>;
      final prefs = AppPrefs.instance;

      final remoteLmVer = (manifest['landmarks_version'] as num?)?.toInt() ?? 0;
      final remoteLmUrl = manifest['landmarks_url'] as String?;
      final currentLmVer = prefs.getInt(_prefLandmarksVer) ?? landmarksVersion;
      if (remoteLmVer > currentLmVer &&
          remoteLmUrl != null &&
          remoteLmUrl.isNotEmpty) {
        final lmResp = await http
            .get(Uri.parse(remoteLmUrl))
            .timeout(const Duration(seconds: 8));
        if (lmResp.statusCode == 200 && _applyLandmarksJson(lmResp.body)) {
          await prefs.setString(_prefLandmarksJson, lmResp.body);
          await prefs.setInt(_prefLandmarksVer, remoteLmVer);
        }
      }

      final remoteExVer = (manifest['exits_version'] as num?)?.toInt() ?? 0;
      final remoteExUrl = manifest['exits_url'] as String?;
      final currentExVer = prefs.getInt(_prefExitsVer) ?? exitsVersion;
      if (remoteExVer > currentExVer &&
          remoteExUrl != null &&
          remoteExUrl.isNotEmpty) {
        final exResp = await http
            .get(Uri.parse(remoteExUrl))
            .timeout(const Duration(seconds: 8));
        if (exResp.statusCode == 200 && _applyExitsJson(exResp.body)) {
          await prefs.setString(_prefExitsJson, exResp.body);
          await prefs.setInt(_prefExitsVer, remoteExVer);
        }
      }

      final remoteHubsVer = (manifest['hubs_version'] as num?)?.toInt() ?? 0;
      final remoteHubsUrl = manifest['hubs_url'] as String?;
      final currentHubsVer = prefs.getInt(_prefHubsVer) ?? hubsVersion;
      if (remoteHubsVer > currentHubsVer &&
          remoteHubsUrl != null &&
          remoteHubsUrl.isNotEmpty) {
        final hubsResp = await http
            .get(Uri.parse(remoteHubsUrl))
            .timeout(const Duration(seconds: 8));
        if (hubsResp.statusCode == 200 && _isValidHubsJson(hubsResp.body)) {
          await prefs.setString(_prefHubsJson, hubsResp.body);
          await prefs.setInt(_prefHubsVer, remoteHubsVer);
          _activeHubsJson = hubsResp.body;
          hubsVersion = remoteHubsVer;
          _notifyHubsChanged();
        }
      }
    } catch (_) {
      // Silent failure: offline / unreachable manifest simply keeps cached/bundled data.
    }
  }
}
