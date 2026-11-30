import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../config/trusted_keys.dart';
import 'error_diagnostics_service.dart';
import 'manifest_verifier.dart';

/// Remote static-JSON data loader (Stage 1+2).
///
/// Fetches `manifest.json` from [baseUrl], downloads updated files when their
/// `version` is newer than the cached version, verifies SHA-256 and schema/parser
/// validity, and atomically replaces the cached file.
///
/// Bundled assets remain the fallback at all times. Any network, hash, schema,
/// or parse failure is silently ignored so offline use and startup are never
/// disrupted.
///
/// **When updates take effect:** Downloaded files are written to the cache in
/// the background after startup and take effect on the **next launch** (cache
/// is read before each service's first load on start).
enum RemoteDataCheckResult { updated, alreadyLatest, failed }

class RemoteDataService {
  RemoteDataService({
    http.Client? httpClient,
    this._cacheDirProvider,
    Future<SharedPreferences> Function()? prefsProvider,
    this._networkSuitableChecker,
    DateTime Function()? clock,
    this.baseUrlOverride,
    List<TrustedPublicKey>? trustedKeys,
    this.allowUnsignedForDebug = false,
    @visibleForTesting this.isReleaseModeOverride,
    Map<String, int>? bundledFileVersions,
  })  : _httpClient = httpClient ?? http.Client(),
        _prefsProvider = prefsProvider ?? SharedPreferences.getInstance,
        _clock = clock ?? DateTime.now,
        _trustedKeys = trustedKeys ?? kTrustedManifestKeys,
        _bundledFileVersions = bundledFileVersions ?? defaultBundledFileVersions;

  static final RemoteDataService instance = RemoteDataService();

  /// Optional override map for tests; production reads top-level `version`
  /// directly from the bundled JSON file so it never drifts out of sync.
  static const Map<String, int> defaultBundledFileVersions = {};

  static int? _extractJsonVersion(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final v = decoded['version'];
        if (v is int) return v;
      }
    } catch (_) {}
    return null;
  }

  /// Placeholder GitHub Pages / raw static JSON base URL.
  static const String baseUrl =
      'https://dominicwong437-ops.github.io/hk_transit_app/';

  /// Current app schema version supported by this build.
  static const int supportedSchemaVersion = 1;

  /// Network request timeout (5 seconds).
  static const Duration requestTimeout = Duration(seconds: 5);

  /// Minimum interval between remote manifest checks (24 hours default, min 5 min).
  static const Duration checkInterval = Duration(hours: 24);
  static const int defaultCheckIntervalMinutes = 1440;
  static const int minCheckIntervalMinutes = 5;

  static const String _lastCheckPrefsKey = 'remote_data_last_check_ms';
  static const String _checkIntervalMinutesPrefsKey =
      'remote_data_check_interval_minutes';
  static const String _highestManifestVersionPrefsKey =
      'remote_data_highest_manifest_version';

  final http.Client _httpClient;
  final Future<Directory> Function()? _cacheDirProvider;
  final Future<SharedPreferences> Function() _prefsProvider;
  final Future<bool> Function()? _networkSuitableChecker;
  final DateTime Function() _clock;
  final String? baseUrlOverride;
  final List<TrustedPublicKey> _trustedKeys;
  final Map<String, int> _bundledFileVersions;
  final bool allowUnsignedForDebug;
  @visibleForTesting
  final bool? isReleaseModeOverride;

  String lastVerificationStatus = 'not_checked';
  int? lastManifestVersion;

  final Map<String, bool Function(String raw)> _validators = {};

  String get effectiveBaseUrl {
    final raw = baseUrlOverride ?? baseUrl;
    return raw.endsWith('/') ? raw : '$raw/';
  }

  /// Registers a parser/schema validator for a remote file [name].
  void registerValidator(String name, bool Function(String raw) validator) {
    _validators[name] = validator;
  }

  @visibleForTesting
  Future<Directory> Function()? cacheDirProviderForTest;

  Future<Directory> _getCacheDir() async {
    final provider = cacheDirProviderForTest ?? _cacheDirProvider;
    if (provider != null) {
      final dir = await provider();
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      return dir;
    }
    final dir = Directory('${Directory.systemTemp.path}/hk_commute_remote_data');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  /// Loads [name] from valid cache first, falling back to [bundledAssetPath].
  ///
  /// If [effectiveDate] is provided and the JSON is an `effectiveFrom` array
  /// (`[{ "effectiveFrom": "YYYY-MM-DD", "data": ... }]`), returns the
  /// JSON-encoded `data` of the latest entry with `effectiveFrom <= effectiveDate`.
  Future<String> loadString(
    String name, {
    required String bundledAssetPath,
    DateTime? effectiveDate,
  }) async {
    String? raw;
    String? bundledRaw;
    try {
      final dir = await _getCacheDir();
      final cachedFile = File('${dir.path}/$name');
      if (cachedFile.existsSync()) {
        var bundledVer = _bundledFileVersions[name];
        if (bundledVer == null) {
          try {
            bundledRaw = await rootBundle.loadString(bundledAssetPath);
            bundledVer = _extractJsonVersion(bundledRaw);
          } catch (_) {}
        }
        final candidate = await cachedFile.readAsString();
        final cachedVer =
            await _readCachedVersion(dir, name) ?? _extractJsonVersion(candidate);
        final cacheIsOlderThanBundled =
            bundledVer != null && cachedVer != null && cachedVer < bundledVer;
        if (!cacheIsOlderThanBundled && _validate(name, candidate)) {
          raw = candidate;
        }
      }
    } catch (_) {
      // Fall back to bundled asset on any cache read error.
    }

    raw ??= bundledRaw ?? await rootBundle.loadString(bundledAssetPath);
    if (effectiveDate != null) {
      return resolveEffectiveData(raw, effectiveDate);
    }
    return raw;
  }

  /// Resolves an `effectiveFrom` array (`[{effectiveFrom, data}, ...]`) for [date].
  /// If [raw] is not an `effectiveFrom` array, returns [raw] unchanged.
  static String resolveEffectiveData(String raw, DateTime date) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List || decoded.isEmpty) return raw;
      final first = decoded.first;
      if (first is! Map || !first.containsKey('effectiveFrom') || !first.containsKey('data')) {
        return raw;
      }

      final targetDay = DateTime(date.year, date.month, date.day);
      Map<String, dynamic>? bestEntry;
      DateTime? bestDate;

      for (final item in decoded) {
        if (item is! Map) continue;
        final effStr = item['effectiveFrom']?.toString();
        if (effStr == null) continue;
        final effDate = DateTime.tryParse(effStr);
        if (effDate == null) continue;
        final effDay = DateTime(effDate.year, effDate.month, effDate.day);
        if (!effDay.isAfter(targetDay)) {
          if (bestDate == null || effDay.isAfter(bestDate)) {
            bestDate = effDay;
            bestEntry = Map<String, dynamic>.from(item);
          }
        }
      }

      bestEntry ??= Map<String, dynamic>.from(decoded.first as Map);
      return jsonEncode(bestEntry['data']);
    } catch (_) {
      return raw;
    }
  }

  bool _validate(String name, String raw) {
    try {
      jsonDecode(raw);
    } catch (_) {
      return false;
    }
    final validator = _validators[name];
    if (validator != null) {
      try {
        return validator(raw);
      } catch (_) {
        return false;
      }
    }
    return true;
  }

  /// Triggers a non-blocking background update check. Never throws.
  void checkForUpdatesInBackground() {
    unawaited(checkForUpdates());
  }

  /// Checks `manifest.json` and updates cached files if newer & valid.
  /// Returns `true` if a network check was performed, `false` if skipped or failed.
  Future<bool> checkForUpdates({bool force = false}) async {
    final result = await _checkForUpdatesInternal(force: force);
    return result != RemoteDataCheckResult.failed;
  }

  /// Manual check that bypasses the interval and reports whether files were updated.
  Future<RemoteDataCheckResult> checkForUpdatesNow() {
    return _checkForUpdatesInternal(force: true);
  }

  Future<RemoteDataCheckResult> _checkForUpdatesInternal({required bool force}) async {
    try {
      if (_networkSuitableChecker != null) {
        final suitable = await _networkSuitableChecker();
        if (!suitable) return RemoteDataCheckResult.failed;
      }

      final prefs = await _prefsProvider();
      final nowMs = _clock().millisecondsSinceEpoch;
      if (!force) {
        final storedMinutes =
            prefs.getInt(_checkIntervalMinutesPrefsKey) ?? defaultCheckIntervalMinutes;
        final intervalMinutes = storedMinutes < minCheckIntervalMinutes
            ? minCheckIntervalMinutes
            : storedMinutes;
        final lastMs = prefs.getInt(_lastCheckPrefsKey);
        if (lastMs != null &&
            (nowMs - lastMs) < Duration(minutes: intervalMinutes).inMilliseconds) {
          return RemoteDataCheckResult.failed;
        }
      }

      final effectiveReleaseMode = isReleaseModeOverride ?? kReleaseMode;
      final effectiveAllowUnsigned = allowUnsignedForDebug && !effectiveReleaseMode;

      if (hasOnlyPlaceholderTrustedKeys(_trustedKeys) && !effectiveAllowUnsigned) {
        lastVerificationStatus = 'disabled (placeholder key)';
        ErrorDiagnosticsService.instance.recordError(
          StateError('Remote data disabled: placeholder signing key'),
          null,
        );
        return RemoteDataCheckResult.failed;
      }

      final manifestUri = Uri.parse('${effectiveBaseUrl}manifest.json');
      final manifestResp = await _httpClient.get(manifestUri).timeout(requestTimeout);
      if (manifestResp.statusCode != 200) return RemoteDataCheckResult.failed;

      if (!effectiveAllowUnsigned) {
        final sigUri = Uri.parse('${effectiveBaseUrl}manifest.json.sig');
        final sigResp = await _httpClient.get(sigUri).timeout(requestTimeout);
        if (sigResp.statusCode != 200) {
          lastVerificationStatus = 'missingSignature';
          ErrorDiagnosticsService.instance.recordError(
            StateError('Remote manifest rejected: missing manifest.json.sig'),
            null,
          );
          return RemoteDataCheckResult.failed;
        }
        final verifyRes = await ManifestVerifier.verify(
          manifestResp.bodyBytes,
          sigResp.body,
          _trustedKeys,
        );
        if (verifyRes != ManifestVerifyResult.ok) {
          final detail = ManifestVerifier.formatFailureDetail(
            verifyRes,
            sigResp.body,
            _trustedKeys,
          );
          lastVerificationStatus = detail;
          ErrorDiagnosticsService.instance.recordError(
            StateError('Remote manifest rejected: $detail'),
            null,
          );
          return RemoteDataCheckResult.failed;
        }
      }

      // Record check time once we actually reached the server.
      await prefs.setInt(_lastCheckPrefsKey, nowMs);

      final manifest = jsonDecode(manifestResp.body);
      if (manifest is! Map<String, dynamic>) {
        lastVerificationStatus = 'malformed';
        return RemoteDataCheckResult.failed;
      }

      final manifestVersion = manifest['dataVersion'] ?? manifest['manifestVersion'];
      final highestVersion = prefs.getInt(_highestManifestVersionPrefsKey) ?? 0;
      if (manifestVersion is int) {
        if (manifestVersion < highestVersion) {
          lastVerificationStatus = 'rollback (v$manifestVersion < v$highestVersion)';
          ErrorDiagnosticsService.instance.recordError(
            StateError('Remote manifest rejected: $lastVerificationStatus'),
            null,
          );
          return RemoteDataCheckResult.failed;
        }
        lastManifestVersion = manifestVersion;
      }

      final expiresAtRaw = manifest['expiresAt'];
      if (expiresAtRaw != null) {
        final expiresAt = DateTime.tryParse(expiresAtRaw.toString());
        if (expiresAt == null || expiresAt.toUtc().isBefore(_clock().toUtc())) {
          lastVerificationStatus = 'expired';
          ErrorDiagnosticsService.instance.recordError(
            StateError('Remote manifest rejected: expired'),
            null,
          );
          return RemoteDataCheckResult.failed;
        }
      }

      if (manifestVersion is int && manifestVersion > highestVersion) {
        await prefs.setInt(_highestManifestVersionPrefsKey, manifestVersion);
      }
      lastVerificationStatus = effectiveAllowUnsigned ? 'unsigned (debug)' : 'ok';

      final minIntervalRaw = manifest['minCheckIntervalMinutes'];
      if (minIntervalRaw is int) {
        final clamped = minIntervalRaw < minCheckIntervalMinutes
            ? minCheckIntervalMinutes
            : minIntervalRaw;
        await prefs.setInt(_checkIntervalMinutesPrefsKey, clamped);
      } else {
        await prefs.setInt(
          _checkIntervalMinutesPrefsKey,
          defaultCheckIntervalMinutes,
        );
      }

      final schemaVersion = manifest['schemaVersion'];
      if (schemaVersion is! int || schemaVersion > supportedSchemaVersion || schemaVersion < 1) {
        return RemoteDataCheckResult.failed;
      }

      final files = manifest['files'];
      if (files is! Map<String, dynamic>) return RemoteDataCheckResult.failed;

      final dir = await _getCacheDir();
      var updatedCount = 0;
      for (final entry in files.entries) {
        final name = entry.key;
        final meta = entry.value;
        if (meta is! Map<String, dynamic>) continue;

        final minAppSchema = meta['minAppSchema'];
        if (minAppSchema is int && minAppSchema > supportedSchemaVersion) {
          continue;
        }

        final remoteVersion = meta['version'];
        final expectedSha256 = meta['sha256']?.toString().toLowerCase();
        final fileUrl = meta['url']?.toString();
        if (remoteVersion is! int || expectedSha256 == null || fileUrl == null) {
          continue;
        }

        final bundledVersion = _bundledFileVersions[name];
        if (bundledVersion != null && remoteVersion < bundledVersion) {
          continue;
        }

        final cachedVersion = await _readCachedVersion(dir, name);
        if (cachedVersion != null && remoteVersion <= cachedVersion) {
          continue;
        }

        final resolvedUri = Uri.parse(effectiveBaseUrl).resolve(fileUrl);
        final fileResp = await _httpClient.get(resolvedUri).timeout(requestTimeout);
        if (fileResp.statusCode != 200) continue;

        final bytes = fileResp.bodyBytes;
        final actualSha256 = sha256Hex(bytes);
        if (actualSha256 != expectedSha256) continue;

        final content = utf8.decode(bytes);
        if (!_validate(name, content)) continue;

        await _atomicWrite(dir, name, bytes, remoteVersion, actualSha256);
        updatedCount++;
      }

      return updatedCount > 0
          ? RemoteDataCheckResult.updated
          : RemoteDataCheckResult.alreadyLatest;
    } catch (e) {
      debugPrint('[RemoteDataService] checkForUpdates failed silently: $e');
      return RemoteDataCheckResult.failed;
    }
  }

  Future<int?> _readCachedVersion(Directory dir, String name) async {
    try {
      final metaFile = File('${dir.path}/$name.meta.json');
      if (!metaFile.existsSync()) return null;
      final decoded = jsonDecode(await metaFile.readAsString());
      if (decoded is Map && decoded['version'] is int) {
        return decoded['version'] as int;
      }
    } catch (_) {}
    return null;
  }

  Future<void> _atomicWrite(
    Directory dir,
    String name,
    Uint8List bytes,
    int version,
    String sha256,
  ) async {
    final targetFile = File('${dir.path}/$name');
    final tmpFile = File('${dir.path}/$name.tmp');
    await tmpFile.writeAsBytes(bytes, flush: true);
    await tmpFile.rename(targetFile.path);

    final metaTarget = File('${dir.path}/$name.meta.json');
    final metaTmp = File('${dir.path}/$name.meta.json.tmp');
    await metaTmp.writeAsString(
      jsonEncode({'version': version, 'sha256': sha256}),
      flush: true,
    );
    await metaTmp.rename(metaTarget.path);
  }

  /// Pure-Dart SHA-256 hex digest (lowercase).
  static String sha256Hex(List<int> data) {
    const k = <int>[
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ];
    final h = <int>[
      0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
      0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ];

    final bitLen = data.length * 8;
    final padded = <int>[...data, 0x80];
    while ((padded.length % 64) != 56) {
      padded.add(0);
    }
    for (var shift = 56; shift >= 0; shift -= 8) {
      padded.add((bitLen >> shift) & 0xff);
    }

    int rotr(int x, int n) => ((x & 0xffffffff) >> n) | ((x << (32 - n)) & 0xffffffff);

    final w = List<int>.filled(64, 0);
    for (var i = 0; i < padded.length; i += 64) {
      for (var t = 0; t < 16; t++) {
        final j = i + t * 4;
        w[t] = (padded[j] << 24) | (padded[j + 1] << 16) | (padded[j + 2] << 8) | padded[j + 3];
      }
      for (var t = 16; t < 64; t++) {
        final s0 = rotr(w[t - 15], 7) ^ rotr(w[t - 15], 18) ^ ((w[t - 15] & 0xffffffff) >> 3);
        final s1 = rotr(w[t - 2], 17) ^ rotr(w[t - 2], 19) ^ ((w[t - 2] & 0xffffffff) >> 10);
        w[t] = (w[t - 16] + s0 + w[t - 7] + s1) & 0xffffffff;
      }

      var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
      for (var t = 0; t < 64; t++) {
        final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        final ch = (e & f) ^ ((~e) & g);
        final temp1 = (hh + s1 + ch + k[t] + w[t]) & 0xffffffff;
        final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xffffffff;

        hh = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xffffffff;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xffffffff;
      }

      h[0] = (h[0] + a) & 0xffffffff;
      h[1] = (h[1] + b) & 0xffffffff;
      h[2] = (h[2] + c) & 0xffffffff;
      h[3] = (h[3] + d) & 0xffffffff;
      h[4] = (h[4] + e) & 0xffffffff;
      h[5] = (h[5] + f) & 0xffffffff;
      h[6] = (h[6] + g) & 0xffffffff;
      h[7] = (h[7] + hh) & 0xffffffff;
    }

    return h.map((v) => v.toRadixString(16).padLeft(8, '0')).join();
  }
}
