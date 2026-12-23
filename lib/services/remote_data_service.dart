import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../config/trusted_keys.dart';
import 'app_prefs.dart';
import 'error_diagnostics_service.dart';
import 'manifest_verifier.dart';
import 'route_geometry_service.dart';

/// Per-file diagnostics snapshot shown in Settings > 診斷.
class RemoteFileStatus {
  const RemoteFileStatus({
    required this.name,
    required this.source,
    this.version,
    this.sha256Prefix,
    this.lastCheckAt,
    this.lastRejection,
  });

  final String name;
  final String source; // 'bundled', 'cache', 'lkg', 'remote'
  final int? version;
  final String? sha256Prefix;
  final DateTime? lastCheckAt;
  final String? lastRejection;

  String toDiagnosticLine() {
    final ver = version != null ? 'v$version' : 'v?';
    final sha = sha256Prefix != null ? ' sha=$sha256Prefix' : '';
    final chk = lastCheckAt != null
        ? ' chk=${lastCheckAt!.toIso8601String().substring(0, 19)}'
        : '';
    final rej = lastRejection != null ? ' rej=$lastRejection' : '';
    return '$name: $source ($ver)$sha$chk$rej';
  }
}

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
    bool Function()? ecoDataSaverProvider,
    this.currentAppVersion = kAppVersion,
  })  : _httpClient = httpClient ?? http.Client(),
        _prefsProvider = prefsProvider ?? SharedPreferences.getInstance,
        _clock = clock ?? DateTime.now,
        _trustedKeys = trustedKeys ?? kTrustedManifestKeys,
        _bundledFileVersions = bundledFileVersions ?? defaultBundledFileVersions,
        _ecoDataSaverProvider =
            ecoDataSaverProvider ?? (() => AppPrefs.instance.ecoDataSaver) {
    _binaryValidators['route_geometries.bin'] =
        RouteGeometryService.validateGeometryBytes;
  }

  static final RemoteDataService instance = RemoteDataService();

  /// Optional override map for tests; production reads top-level `version`
  /// directly from bundled JSON files or `assets/bundled_data_versions.json`
  /// for `.bin` files so it never drifts out of sync.
  static const Map<String, int> defaultBundledFileVersions = {};

  static const int kDataSchemaVersion = 4;
  static const String kAppVersion = '1.0.0';
  static const int maxBinarySizeBytes = 20 * 1024 * 1024; // 20 MB
  static const int ecoSkipBinaryThresholdBytes = 500 * 1024; // 500 KB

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

  static int _compareSemver(String a, String b) {
    final pa = a.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final pb = b.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    for (var i = 0; i < 3; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }

  /// Placeholder GitHub Pages / raw static JSON base URL.
  static const String baseUrl =
      'https://dominicwong437-ops.github.io/hk_transit_app/';

  /// Current app schema version supported by this build.
  static const int supportedSchemaVersion = kDataSchemaVersion;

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
  static const String _badShaPrefsPrefix = 'remote_data_bad_sha_';

  final http.Client _httpClient;
  final Future<Directory> Function()? _cacheDirProvider;
  final Future<SharedPreferences> Function() _prefsProvider;
  final Future<bool> Function()? _networkSuitableChecker;
  final DateTime Function() _clock;
  final String? baseUrlOverride;
  final List<TrustedPublicKey> _trustedKeys;
  final Map<String, int> _bundledFileVersions;
  final bool Function() _ecoDataSaverProvider;
  final String currentAppVersion;
  final bool allowUnsignedForDebug;
  @visibleForTesting
  final bool? isReleaseModeOverride;

  String lastVerificationStatus = 'not_checked';
  int? lastManifestVersion;
  int lastDownloadedBytes = 0;
  bool lastUpdateIncludedBinary = false;
  DateTime? lastCheckAt;
  final Map<String, RemoteFileStatus> fileStatuses = {};

  final Map<String, bool Function(String raw)> _validators = {};
  final Map<String, String? Function(Uint8List bytes)> _binaryValidators = {};
  Map<String, int>? _bundledVersionsAssetCache;
  Future<RemoteDataCheckResult>? _inFlightCheck;

  String get effectiveBaseUrl {
    final raw = baseUrlOverride ?? baseUrl;
    return raw.endsWith('/') ? raw : '$raw/';
  }

  /// Registers a parser/schema validator for a remote file [name].
  void registerValidator(String name, bool Function(String raw) validator) {
    _validators[name] = validator;
  }

  /// Registers a binary validator for a remote `.bin` file [name].
  /// Returns `null` if valid, or a non-empty failure reason string.
  void registerBinaryValidator(
    String name,
    String? Function(Uint8List bytes) validator,
  ) {
    _binaryValidators[name] = validator;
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

  Future<int?> _bundledVersionForBinary(String name) async {
    final override = _bundledFileVersions[name];
    if (override != null) return override;
    if (_bundledVersionsAssetCache == null) {
      final parsed = <String, int>{};
      try {
        final raw = await rootBundle.loadString('assets/bundled_data_versions.json');
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          for (final e in decoded.entries) {
            if (e.value is int) parsed[e.key] = e.value as int;
          }
        }
      } catch (_) {}
      _bundledVersionsAssetCache = parsed;
    }
    return _bundledVersionsAssetCache![name];
  }

  /// Persists a rejected SHA-256 for [name] so the same bad payload is not
  /// re-downloaded until the manifest changes.
  Future<void> markBadSha(String name, String sha256) async {
    try {
      final prefs = await _prefsProvider();
      await prefs.setString('$_badShaPrefsPrefix$name', sha256.toLowerCase());
    } catch (_) {}
  }

  /// Loads a binary asset [name] from valid cache first, falling back to
  /// last-known-good (`<name>.lkg`), then [bundledAssetPath].
  ///
  /// If a cached binary fails [validator] (or the registered binary validator),
  /// it is deleted, its SHA-256 is remembered so it is not re-downloaded, the
  /// failure is logged to [ErrorDiagnosticsService], and fallback proceeds to
  /// `.lkg` then bundled.
  Future<Uint8List> loadBytes(
    String name, {
    required String bundledAssetPath,
    String? Function(Uint8List bytes)? validator,
  }) async {
    final effectiveValidator = validator ?? _binaryValidators[name];
    final bundledVer = await _bundledVersionForBinary(name);
    String? lastRej;

    try {
      final dir = await _getCacheDir();
      final cachedFile = File('${dir.path}/$name');
      if (cachedFile.existsSync()) {
        final cachedVer = await _readCachedVersion(dir, name);
        final cacheIsOlderThanBundled =
            bundledVer != null && (cachedVer == null || cachedVer < bundledVer);
        if (!cacheIsOlderThanBundled) {
          final bytes = await cachedFile.readAsBytes();
          final sha = sha256Hex(bytes);
          if (bytes.length > maxBinarySizeBytes) {
            lastRej = 'size_exceeded (${bytes.length} bytes)';
          } else {
            lastRej = effectiveValidator?.call(bytes);
          }
          if (lastRej == null) {
            fileStatuses[name] = RemoteFileStatus(
              name: name,
              source: 'cache',
              version: cachedVer,
              sha256Prefix: sha.substring(0, 8),
              lastCheckAt: lastCheckAt,
            );
            return bytes;
          }
          // Bad cached binary: delete, remember bad sha, log, fall through to LKG
          ErrorDiagnosticsService.instance.recordError(
            StateError('Cached binary $name rejected: $lastRej'),
            null,
          );
          await markBadSha(name, sha);
          try {
            cachedFile.deleteSync();
          } catch (_) {}
          try {
            final metaFile = File('${dir.path}/$name.meta.json');
            if (metaFile.existsSync()) metaFile.deleteSync();
          } catch (_) {}
        }
      }

      // Try last-known-good (.lkg) backup before bundled
      final lkgFile = File('${dir.path}/$name.lkg');
      if (lkgFile.existsSync()) {
        final lkgVer = await _readCachedVersion(dir, '$name.lkg');
        final lkgOlderThanBundled =
            bundledVer != null && lkgVer != null && lkgVer < bundledVer;
        if (!lkgOlderThanBundled) {
          final lkgBytes = await lkgFile.readAsBytes();
          final lkgErr = lkgBytes.length > maxBinarySizeBytes
              ? 'size_exceeded'
              : effectiveValidator?.call(lkgBytes);
          if (lkgErr == null) {
            fileStatuses[name] = RemoteFileStatus(
              name: name,
              source: 'lkg',
              version: lkgVer,
              sha256Prefix: sha256Hex(lkgBytes).substring(0, 8),
              lastCheckAt: lastCheckAt,
              lastRejection: lastRej,
            );
            return lkgBytes;
          }
        }
      }
    } catch (e) {
      lastRej ??= 'cache_read_error: $e';
    }

    final byteData = await rootBundle.load(bundledAssetPath);
    final bundledBytes = byteData.buffer.asUint8List(
      byteData.offsetInBytes,
      byteData.lengthInBytes,
    );
    fileStatuses[name] = RemoteFileStatus(
      name: name,
      source: 'bundled',
      version: bundledVer,
      sha256Prefix: sha256Hex(bundledBytes).substring(0, 8),
      lastCheckAt: lastCheckAt,
      lastRejection: lastRej,
    );
    return bundledBytes;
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
    final result = await _runCoalescedCheck(force: force);
    return result != RemoteDataCheckResult.failed;
  }

  /// Manual check that bypasses the interval and reports whether files were updated.
  Future<RemoteDataCheckResult> checkForUpdatesNow() {
    return _runCoalescedCheck(force: true);
  }

  Future<RemoteDataCheckResult> _runCoalescedCheck({required bool force}) {
    final existing = _inFlightCheck;
    if (existing != null) return existing;
    late final Future<RemoteDataCheckResult> wrapped;
    wrapped = _checkForUpdatesInternal(force: force).whenComplete(() {
      if (identical(_inFlightCheck, wrapped)) {
        _inFlightCheck = null;
      }
    });
    _inFlightCheck = wrapped;
    return wrapped;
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

      lastCheckAt = _clock();
      lastDownloadedBytes = 0;
      lastUpdateIncludedBinary = false;

      final dir = await _getCacheDir();
      var updatedCount = 0;
      for (final entry in files.entries) {
        final name = entry.key;
        final meta = entry.value;
        if (meta is! Map<String, dynamic>) continue;
        final isBin = name.endsWith('.bin');

        final minAppSchema = meta['minAppSchema'];
        if (minAppSchema is int && minAppSchema > supportedSchemaVersion) {
          final reason = 'minAppSchema=$minAppSchema > $supportedSchemaVersion';
          fileStatuses[name] = RemoteFileStatus(
            name: name,
            source: fileStatuses[name]?.source ?? 'bundled',
            version: fileStatuses[name]?.version,
            lastCheckAt: lastCheckAt,
            lastRejection: reason,
          );
          ErrorDiagnosticsService.instance.recordError(
            StateError('Remote file $name skipped: $reason'),
            null,
          );
          continue;
        }
        final maxAppSchema = meta['maxAppSchema'];
        if (maxAppSchema is int && maxAppSchema < supportedSchemaVersion) {
          final reason = 'maxAppSchema=$maxAppSchema < $supportedSchemaVersion';
          fileStatuses[name] = RemoteFileStatus(
            name: name,
            source: fileStatuses[name]?.source ?? 'bundled',
            version: fileStatuses[name]?.version,
            lastCheckAt: lastCheckAt,
            lastRejection: reason,
          );
          ErrorDiagnosticsService.instance.recordError(
            StateError('Remote file $name skipped: $reason'),
            null,
          );
          continue;
        }
        final minAppVersion = meta['minAppVersion']?.toString();
        if (minAppVersion != null &&
            minAppVersion.isNotEmpty &&
            _compareSemver(currentAppVersion, minAppVersion) < 0) {
          final reason = 'minAppVersion=$minAppVersion > $currentAppVersion';
          fileStatuses[name] = RemoteFileStatus(
            name: name,
            source: fileStatuses[name]?.source ?? 'bundled',
            version: fileStatuses[name]?.version,
            lastCheckAt: lastCheckAt,
            lastRejection: reason,
          );
          ErrorDiagnosticsService.instance.recordError(
            StateError('Remote file $name skipped: $reason'),
            null,
          );
          continue;
        }

        final remoteVersion = meta['version'];
        final expectedSha256 = meta['sha256']?.toString().toLowerCase();
        final fileUrl = meta['url']?.toString();
        if (remoteVersion is! int || expectedSha256 == null || fileUrl == null) {
          continue;
        }

        // Skip previously rejected bad SHA-256 until manifest changes.
        final badSha = prefs.getString('$_badShaPrefsPrefix$name');
        if (badSha != null && badSha == expectedSha256) {
          fileStatuses[name] = RemoteFileStatus(
            name: name,
            source: fileStatuses[name]?.source ?? 'bundled',
            version: fileStatuses[name]?.version,
            lastCheckAt: lastCheckAt,
            lastRejection: 'bad_sha_remembered',
          );
          continue;
        }

        final bundledVersion = isBin
            ? await _bundledVersionForBinary(name)
            : _bundledFileVersions[name];
        if (bundledVersion != null && remoteVersion <= bundledVersion) {
          continue;
        }

        final cachedVersion = await _readCachedVersion(dir, name);
        if (cachedVersion != null && remoteVersion <= cachedVersion) {
          continue;
        }

        // Respect eco/data-saver mode: skip automatic background downloads of .bin (> 500 KB).
        if (isBin && !force && _ecoDataSaverProvider()) {
          final declaredSize = meta['size'];
          if (declaredSize is! int || declaredSize > ecoSkipBinaryThresholdBytes) {
            fileStatuses[name] = RemoteFileStatus(
              name: name,
              source: fileStatuses[name]?.source ?? 'bundled',
              version: fileStatuses[name]?.version,
              lastCheckAt: lastCheckAt,
              lastRejection: 'eco_mode_skipped',
            );
            continue;
          }
        }

        final resolvedUri = Uri.parse(effectiveBaseUrl).resolve(fileUrl);
        final fileResp = await _httpClient.get(resolvedUri).timeout(requestTimeout);
        if (fileResp.statusCode != 200) continue;

        final bytes = fileResp.bodyBytes;
        if (bytes.length > maxBinarySizeBytes) {
          const reason = 'size_cap_exceeded';
          fileStatuses[name] = RemoteFileStatus(
            name: name,
            source: fileStatuses[name]?.source ?? 'bundled',
            version: fileStatuses[name]?.version,
            lastCheckAt: lastCheckAt,
            lastRejection: reason,
          );
          ErrorDiagnosticsService.instance.recordError(
            StateError('Remote file $name rejected: $reason (${bytes.length} bytes)'),
            null,
          );
          continue;
        }

        final actualSha256 = sha256Hex(bytes);
        if (actualSha256 != expectedSha256) {
          const reason = 'sha256_mismatch';
          fileStatuses[name] = RemoteFileStatus(
            name: name,
            source: fileStatuses[name]?.source ?? 'bundled',
            version: fileStatuses[name]?.version,
            lastCheckAt: lastCheckAt,
            lastRejection: reason,
          );
          continue;
        }

        if (isBin) {
          final binValidator = _binaryValidators[name];
          if (binValidator == null) {
            continue;
          }
          final err = binValidator(bytes);
          if (err != null) {
            await markBadSha(name, actualSha256);
            fileStatuses[name] = RemoteFileStatus(
              name: name,
              source: fileStatuses[name]?.source ?? 'bundled',
              version: fileStatuses[name]?.version,
              lastCheckAt: lastCheckAt,
              lastRejection: err,
            );
            ErrorDiagnosticsService.instance.recordError(
              StateError('Remote binary $name rejected: $err'),
              null,
            );
            continue;
          }
        } else {
          final content = utf8.decode(bytes);
          if (!_validate(name, content)) continue;
        }

        await _atomicWrite(
          dir,
          name,
          bytes,
          remoteVersion,
          actualSha256,
          keepLkg: isBin,
        );
        lastDownloadedBytes += bytes.length;
        if (isBin) lastUpdateIncludedBinary = true;
        fileStatuses[name] = RemoteFileStatus(
          name: name,
          source: 'remote',
          version: remoteVersion,
          sha256Prefix: actualSha256.substring(0, 8),
          lastCheckAt: lastCheckAt,
        );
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
    String sha256, {
    bool keepLkg = false,
  }) async {
    final targetFile = File('${dir.path}/$name');
    final tmpFile = File('${dir.path}/$name.tmp');
    final metaTarget = File('${dir.path}/$name.meta.json');
    final metaTmp = File('${dir.path}/$name.meta.json.tmp');
    try {
      await tmpFile.writeAsBytes(bytes, flush: true);
      if (keepLkg && targetFile.existsSync()) {
        final lkgFile = File('${dir.path}/$name.lkg');
        await targetFile.copy(lkgFile.path);
        if (metaTarget.existsSync()) {
          await metaTarget.copy('${dir.path}/$name.lkg.meta.json');
        }
      }
      await tmpFile.rename(targetFile.path);

      await metaTmp.writeAsString(
        jsonEncode({'version': version, 'sha256': sha256}),
        flush: true,
      );
      await metaTmp.rename(metaTarget.path);
    } finally {
      if (tmpFile.existsSync()) {
        try {
          tmpFile.deleteSync();
        } catch (_) {}
      }
      if (metaTmp.existsSync()) {
        try {
          metaTmp.deleteSync();
        } catch (_) {}
      }
    }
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
