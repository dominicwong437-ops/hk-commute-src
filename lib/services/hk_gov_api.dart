import 'dart:convert';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../models/transit_models.dart';
import 'app_prefs.dart';
import 'hk_location_search_service.dart';
import 'transit_database.dart';

class _CachedEta {
  final List<EtaEntry> data;
  final DateTime fetchedAt;
  const _CachedEta(this.data, this.fetchedAt);
}

/// Official Hong Kong Government Open Data (DATA.GOV.HK) Real-Time API Client
/// with connection reuse, TTL caching, and automatic KMB+CTB Joint-Route ETA merging.
class HkGovApi {
  static const Duration _timeout = Duration(seconds: 5);
  static http.Client _client = http.Client();

  @visibleForTesting
  static void setHttpClientForTesting(http.Client? client) {
    _client = client ?? http.Client();
  }

  static final Map<String, _CachedEta> _etaCache = {};
  static final Map<String, Future<List<EtaEntry>>> _inFlightEta = {};

  /// Session cache of CTB & KMB route-stop IDs for joint KMB+CTB pairing:
  /// key: "ctb|$route|$dirName" or "kmb|$route|$dirName|$serviceType" -> `List<String>` stopIds
  static final Map<String, List<String>> _routeStopsCache = {};

  /// Session cache of resolved paired stop:
  /// key: "$route|$primaryStopId|$bound" -> (pairedStopId, pairedDir)
  static final Map<String, (String stopId, String dir)?> _jointPairCache = {};
  static Map<String, (String stopId, String dir)>? _ctbJointStopMap;
  static Future<Map<String, (String stopId, String dir)>>?
      _ctbJointStopMapFuture;

  static Future<Map<String, (String stopId, String dir)>>
      ensureCtbJointStopMapLoaded() {
    final cached = _ctbJointStopMap;
    if (cached != null) return Future.value(cached);
    return _ctbJointStopMapFuture ??= _loadCtbJointStopMap();
  }

  static Future<void> reloadCtbJointStopMapForTesting() {
    _ctbJointStopMap = null;
    _ctbJointStopMapFuture = null;
    return ensureCtbJointStopMapLoaded();
  }

  static Future<Map<String, (String stopId, String dir)>>
      _loadCtbJointStopMap() async {
    try {
      final raw = await rootBundle.loadString('assets/ctb_joint_stop_map.json');
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final rawMap = decoded['map'];
        if (rawMap is Map<String, dynamic>) {
          final parsed = <String, (String, String)>{};
          rawMap.forEach((k, v) {
            if (v is List && v.length >= 2) {
              final sid = v[0]?.toString() ?? '';
              final dir = v[1]?.toString() ?? '';
              if (sid.isNotEmpty && (dir == 'O' || dir == 'I')) {
                parsed[k] = (sid, dir);
              }
            }
          });
          _ctbJointStopMap = parsed;
          return parsed;
        }
      }
    } catch (_) {}
    const empty = <String, (String, String)>{};
    _ctbJointStopMap = empty;
    return empty;
  }

  static Duration get _etaTtl => AppPrefs.instance.ecoDataSaver
      ? const Duration(seconds: 60)
      : const Duration(seconds: 30);

  /// Total entries currently held across HkGovApi's in-memory caches.
  static int get cachedEntryCount =>
      _etaCache.length +
      _inFlightEta.length +
      HkLocationSearchService.cachedEntryCount +
      _routeStopsCache.length +
      _jointPairCache.length;

  /// Rough byte estimate of in-memory ETA, place search, and route-stop caches.
  static int estimateCacheBytes() {
    int bytes = 0;
    for (final e in _etaCache.entries) {
      bytes += e.key.length * 2 + e.value.data.length * 96 + 64;
    }
    bytes += HkLocationSearchService.estimateCacheBytes();
    for (final e in _routeStopsCache.entries) {
      bytes += e.key.length * 2 + e.value.length * 24 + 48;
    }
    bytes += _jointPairCache.length * 96;
    bytes += _inFlightEta.length * 64;
    return bytes;
  }

  /// Clears all ETA, geocoding address search, in-flight request, and route-stop caches.
  static void clearCache() {
    _etaCache.clear();
    _inFlightEta.clear();
    HkLocationSearchService.clearCache();
    _routeStopsCache.clear();
    _jointPairCache.clear();
  }

  static Future<List<EtaEntry>> _dedupEta(
    String cacheKey,
    bool forceRefresh,
    Future<List<EtaEntry>> Function() fetcher,
  ) {
    if (!forceRefresh) {
      final hit = _etaCache[cacheKey];
      if (hit != null && DateTime.now().difference(hit.fetchedAt) < _etaTtl) {
        return Future.value(hit.data);
      }
    }
    final existing = _inFlightEta[cacheKey];
    if (existing != null) return existing;

    final future = fetcher().whenComplete(() {
      _inFlightEta.remove(cacheKey);
    });
    _inFlightEta[cacheKey] = future;
    return future;
  }

  static DateTime? _parseIsoTimestamp(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().trim();
    if (s.isEmpty) return null;
    return DateTime.tryParse(
      s.contains(' ') && !s.contains('T') ? s.replaceFirst(' ', 'T') : s,
    );
  }

  static DateTime? _extractGeneratedTime(
    Map<String, dynamic> decoded, [
    Map<String, dynamic>? item,
  ]) {
    return _parseIsoTimestamp(decoded['data_generated_timestamp']) ??
        _parseIsoTimestamp(decoded['generated_timestamp']) ??
        (item != null
            ? (_parseIsoTimestamp(item['data_timestamp']) ??
                _parseIsoTimestamp(item['data_generated_timestamp']))
            : null);
  }

  /// Live KMB / LWB / Joint KMB+CTB ETA for exact stop + route + serviceType
  static Future<List<EtaEntry>> fetchKmbRouteStopEta({
    required String stopId,
    required String route,
    required String serviceType,
    String? bound,
    int? stopSeq,
    String? operatorTag,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    final cacheKey =
        'kmb|$stopId|$route|$serviceType|${bound ?? ""}|${stopSeq ?? ""}|${operatorTag ?? ""}';
    final effectiveTimeout = timeout ?? _timeout;
    return _dedupEta(cacheKey, forceRefresh, () async {
      try {
        final uri = Uri.parse(
          'https://data.etabus.gov.hk/v1/transport/kmb/eta/$stopId/$route/$serviceType',
        );
        final resp = await _client.get(uri).timeout(effectiveTimeout);
        if (resp.statusCode != 200) return [];
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final data = decoded['data'] as List<dynamic>? ?? [];
        final topGen = _extractGeneratedTime(decoded);
        final nowFallback = DateTime.now();
        final etas = <EtaEntry>[];
        final seen = <String>{};

        for (final item in data) {
          final m = item as Map<String, dynamic>;
          final stStr = (m['service_type'] ?? '').toString();
          if (stStr.isNotEmpty && stStr != serviceType) {
            continue;
          }
          final dir = (m['dir'] ?? '').toString();
          if (bound != null && bound.isNotEmpty && dir.isNotEmpty && dir != bound) {
            continue;
          }
          if (stopSeq != null) {
            final itemSeq = int.tryParse((m['seq'] ?? '').toString());
            if (itemSeq != null && itemSeq != stopSeq) {
              continue;
            }
          }
          final etaStr = m['eta']?.toString();
          if (etaStr == null || etaStr.isEmpty) continue;
          final dt = _parseIsoTimestamp(etaStr);
          if (dt == null) continue;
          final refNow =
              topGen ?? _extractGeneratedTime(decoded, m) ?? nowFallback;
          final diffMin = dt.difference(refNow).inMinutes;
          if (diffMin >= 0 && diffMin <= 90) {
            final rawSec = dt.difference(refNow).inSeconds;
            final diffSec = rawSec < 0 ? 0 : rawSec;
            final rmk = (m['rmk_tc'] ?? '').toString();
            if (seen.add('$diffMin|$rmk')) {
              etas.add(EtaEntry(
                minutes: diffMin,
                secondsToArrival: diffSec,
                remark: rmk,
                operatorTag: operatorTag,
                isLive: true,
              ));
            }
          }
        }
        etas.sort((a, b) => a.minutes.compareTo(b.minutes));
        final out = etas.take(6).toList();
        _etaCache[cacheKey] = _CachedEta(out, DateTime.now());
        return out;
      } catch (e) {
        debugPrint('[HkGovApi] fetchKmbRouteStopEta failed: $e');
        return [];
      }
    });
  }

  /// Live Citybus ETA from rt.data.gov.hk/v2/transport/citybus/eta/CTB/{stop}/{route}
  static Future<List<EtaEntry>> fetchCitybusEta({
    required String stopId,
    required String route,
    String? bound,
    int? stopSeq,
    String? operatorTag,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    final cacheKey =
        'ctb|$stopId|$route|${bound ?? ""}|${stopSeq ?? ""}|${operatorTag ?? ""}';
    final effectiveTimeout = timeout ?? _timeout;
    return _dedupEta(cacheKey, forceRefresh, () async {
      try {
        final uri = Uri.parse(
          'https://rt.data.gov.hk/v2/transport/citybus/eta/CTB/$stopId/$route',
        );
        final resp = await _client.get(uri).timeout(effectiveTimeout);
        if (resp.statusCode != 200) return [];
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final data = decoded['data'] as List<dynamic>? ?? [];
        final topGen = _extractGeneratedTime(decoded);
        final nowFallback = DateTime.now();
        final etas = <EtaEntry>[];
        final seen = <String>{};

        for (final item in data) {
          final m = item as Map<String, dynamic>;
          final dir = (m['dir'] ?? '').toString();
          if (bound != null && bound.isNotEmpty && dir.isNotEmpty && dir != bound) {
            continue;
          }
          if (stopSeq != null) {
            final itemSeq = int.tryParse((m['seq'] ?? '').toString());
            if (itemSeq != null && itemSeq != stopSeq) {
              continue;
            }
          }
          final etaStr = m['eta']?.toString();
          if (etaStr == null || etaStr.isEmpty) continue;
          final dt = _parseIsoTimestamp(etaStr);
          if (dt == null) continue;
          final refNow =
              topGen ?? _extractGeneratedTime(decoded, m) ?? nowFallback;
          final diffMin = dt.difference(refNow).inMinutes;
          if (diffMin >= 0 && diffMin <= 90) {
            final rawSec = dt.difference(refNow).inSeconds;
            final diffSec = rawSec < 0 ? 0 : rawSec;
            final rmk = (m['rmk_tc'] ?? '').toString();
            if (seen.add('$diffMin|$rmk')) {
              etas.add(EtaEntry(
                minutes: diffMin,
                secondsToArrival: diffSec,
                remark: rmk,
                operatorTag: operatorTag,
                isLive: true,
              ));
            }
          }
        }
        etas.sort((a, b) => a.minutes.compareTo(b.minutes));
        final out = etas.take(6).toList();
        _etaCache[cacheKey] = _CachedEta(out, DateTime.now());
        return out;
      } catch (e) {
        debugPrint('[HkGovApi] fetchCitybusEta failed: $e');
        return [];
      }
    });
  }

  /// Helper: fetch & cache CTB route-stop list for a route + direction ('outbound' or 'inbound')
  static Future<List<String>> _fetchCtbRouteStops(
    String route,
    String dirName, {
    Duration? timeout,
  }) async {
    final k = 'ctb|$route|$dirName';
    final cached = _routeStopsCache[k];
    if (cached != null) return cached;
    try {
      final uri = Uri.parse(
        'https://rt.data.gov.hk/v2/transport/citybus/route-stop/CTB/$route/$dirName',
      );
      final resp = await _client.get(uri).timeout(timeout ?? _timeout);
      if (resp.statusCode != 200) return const [];
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      final data = decoded['data'] as List<dynamic>? ?? [];
      final ids = data
          .map((e) => ((e as Map<String, dynamic>)['stop'] ?? '').toString())
          .where((id) => id.isNotEmpty)
          .toList();
      _routeStopsCache[k] = ids;
      return ids;
    } catch (_) {
      return const [];
    }
  }

  /// Helper: fetch & cache KMB route-stop list for a route + direction ('outbound' or 'inbound')
  static Future<List<String>> _fetchKmbRouteStops(
    String route,
    String dirName,
    String serviceType, {
    Duration? timeout,
  }) async {
    final k = 'kmb|$route|$dirName|$serviceType';
    final cached = _routeStopsCache[k];
    if (cached != null) return cached;
    try {
      final uri = Uri.parse(
        'https://data.etabus.gov.hk/v1/transport/kmb/route-stop/$route/$dirName/$serviceType',
      );
      final resp = await _client.get(uri).timeout(timeout ?? _timeout);
      if (resp.statusCode != 200) return const [];
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      final data = decoded['data'] as List<dynamic>? ?? [];
      final ids = data
          .map((e) => ((e as Map<String, dynamic>)['stop'] ?? '').toString())
          .where((id) => id.isNotEmpty)
          .toList();
      _routeStopsCache[k] = ids;
      return ids;
    } catch (_) {
      return const [];
    }
  }

  /// Resolve the paired operator's stop ID + direction for a joint KMB+CTB route!
  /// Handles HK's common KMB 'I' <-> CTB 'O' direction inversion by comparing
  /// the route's terminus coordinates AND matching the nearest stop within 140m.
  static Future<(String stopId, String dir)?> _resolvePairedJointStop({
    required String route,
    required String primaryStopId,
    required bool primaryIsKmb,
    required String bound,
    int? routeIdx,
    int? stopIdx,
    Duration? timeout,
  }) async {
    final cacheKey = '$route|$primaryStopId|$bound';
    if (_jointPairCache.containsKey(cacheKey)) {
      return _jointPairCache[cacheKey];
    }

    final db = TransitDatabase.instance;
    if (!db.isLoaded) return null;

    final resolvedStopIdx = stopIdx ?? db.stopIdToIdx[primaryStopId];
    if (resolvedStopIdx == null) return null;
    final pStop = db.stops[resolvedStopIdx];

    DbStop? routeDestStop;
    if (routeIdx != null && routeIdx >= 0 && routeIdx < db.routes.length) {
      final r = db.routes[routeIdx];
      if (r.stopIndices.isNotEmpty) {
        routeDestStop = db.stops[r.stopIndices.last];
      }
    }

    final lists = primaryIsKmb
        ? await Future.wait([
            _fetchCtbRouteStops(route, 'outbound', timeout: timeout),
            _fetchCtbRouteStops(route, 'inbound', timeout: timeout),
          ])
        : await Future.wait([
            _fetchKmbRouteStops(route, 'outbound', '1', timeout: timeout),
            _fetchKmbRouteStops(route, 'inbound', '1', timeout: timeout),
          ]);

    final candidates = <(String dirCode, List<String> ids)>[
      ('O', lists[0]),
      ('I', lists[1]),
    ];

    // Pick direction whose terminus best matches our DbRoute's destination stop (if known)
    double bestScore = 1e12;
    (String stopId, String dir)? bestPair;

    for (final cand in candidates) {
      final dirCode = cand.$1;
      final ids = cand.$2;
      if (ids.isEmpty) continue;

      double dirPenalty = 0.0;
      if (routeDestStop != null) {
        final lastIdx = db.stopIdToIdx[ids.last];
        if (lastIdx != null) {
          final lastS = db.stops[lastIdx];
          final termDist = TransitDatabase.distanceMeters(
            lastS.lat,
            lastS.lng,
            routeDestStop.lat,
            routeDestStop.lng,
          );
          // Same direction terminus is usually < 500m; opposite direction is > 2000m
          dirPenalty = termDist * 0.25;
        }
      }

      for (final cid in ids) {
        final cIdx = db.stopIdToIdx[cid];
        if (cIdx == null) continue;
        final cStop = db.stops[cIdx];
        final d = TransitDatabase.distanceMeters(
          pStop.lat,
          pStop.lng,
          cStop.lat,
          cStop.lng,
        );
        if (d <= 140.0) {
          final score = d + dirPenalty;
          if (score < bestScore) {
            bestScore = score;
            bestPair = (cid, dirCode);
          }
        }
      }
    }

    if (bestPair != null || (lists[0].isNotEmpty && lists[1].isNotEmpty)) {
      _jointPairCache[cacheKey] = bestPair;
    }
    return bestPair;
  }

  /// Merge and sort KMB + CTB ETAs chronologically for joint-operated cross-harbour routes
  static List<EtaEntry> mergeAndSortJointEtas(
    List<EtaEntry> kmbEtas,
    List<EtaEntry> ctbEtas, {
    int maxResults = 5,
  }) {
    final merged = <EtaEntry>[...kmbEtas, ...ctbEtas];
    merged.sort((a, b) => a.minutes.compareTo(b.minutes));

    // Deduplicate identical (operatorTag, minutes) entries
    final deduped = <EtaEntry>[];
    final seen = <String>{};
    for (final e in merged) {
      final k = '${e.operatorTag ?? ""}|${e.minutes}';
      if (seen.add(k)) {
        deduped.add(e);
        if (deduped.length >= maxResults) break;
      }
    }
    return deduped;
  }

  /// Live Green Minibus (GMB) ETA from data.etagmb.gov.hk/eta/route-stop/{routeId}/{stopId}
  static Future<List<EtaEntry>> fetchGmbRouteStopEta({
    required String gtfsId,
    required String stopId,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    final cacheKey = 'gmb|$gtfsId|$stopId';
    final effectiveTimeout = timeout ?? _timeout;
    return _dedupEta(cacheKey, forceRefresh, () async {
      try {
        final uri = Uri.parse(
          'https://data.etagmb.gov.hk/eta/route-stop/$gtfsId/$stopId',
        );
        final resp = await _client.get(uri).timeout(effectiveTimeout);
        if (resp.statusCode != 200) return [];
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final data = decoded['data'] as List<dynamic>? ?? [];
        final topGen = _extractGeneratedTime(decoded);
        final etas = <EtaEntry>[];

        for (final seqBlock in data) {
          final sb = seqBlock as Map<String, dynamic>;
          if (sb['enabled'] == false) continue;
          final etaList = sb['eta'] as List<dynamic>? ?? [];
          for (final e in etaList) {
            final em = e as Map<String, dynamic>;
            final diff = int.tryParse((em['diff'] ?? '').toString());
            if (diff != null && diff >= 0 && diff <= 90) {
              final etaDt = _parseIsoTimestamp(em['timestamp']);
              int? diffSec;
              if (etaDt != null) {
                final refNow =
                    topGen ?? _extractGeneratedTime(decoded, em) ?? DateTime.now();
                final rawSec = etaDt.difference(refNow).inSeconds;
                diffSec = rawSec < 0 ? 0 : rawSec;
              }
              etas.add(EtaEntry(
                minutes: diff,
                secondsToArrival: diffSec,
                remark: (em['remarks_tc'] ?? '').toString(),
                isLive: true,
              ));
            }
          }
        }
        etas.sort((a, b) => a.minutes.compareTo(b.minutes));
        final out = etas.take(6).toList();
        _etaCache[cacheKey] = _CachedEta(out, DateTime.now());
        return out;
      } catch (_) {
        return [];
      }
    });
  }

  static String? _resolveMtrStationCodeByName(String? nameZh) {
    if (nameZh == null || nameZh.trim().isEmpty) return null;
    final clean = nameZh.replaceAll('站', '').trim();
    if (clean.isEmpty) return null;
    final db = TransitDatabase.instance;
    if (!db.isLoaded) return null;
    for (final s in db.stops) {
      if (!s.isMtr || s.stopId.isEmpty) continue;
      final stopClean = s.nameZh.replaceAll('站', '').trim();
      if (stopClean == clean) return s.stopId;
    }
    return null;
  }

  /// Live MTR Next Train ETA from rt.data.gov.hk/v1/transport/mtr/getSchedule.php
  static Future<List<EtaEntry>> fetchMtrSchedule({
    required String line,
    required String sta,
    String? bound,
    String? destZh,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    final destCode = _resolveMtrStationCodeByName(destZh);
    final cacheKey = 'mtr|$line|$sta|${bound ?? ""}|${destCode ?? ""}';
    final effectiveTimeout = timeout ?? _timeout;
    return _dedupEta(cacheKey, forceRefresh, () async {
      try {
        final uri = Uri.parse(
          'https://rt.data.gov.hk/v1/transport/mtr/getSchedule.php?line=$line&sta=$sta',
        );
        final resp = await _client.get(uri).timeout(effectiveTimeout);
        if (resp.statusCode != 200) return [];
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final dataMap = decoded['data'] as Map<String, dynamic>?;
        final staData = dataMap?['$line-$sta'] as Map<String, dynamic>?;
        if (staData == null) return [];

        final upList = staData['UP'] as List<dynamic>? ?? const [];
        final downList = staData['DOWN'] as List<dynamic>? ?? const [];
        final trains = <dynamic>[];

        if (destCode != null) {
          final upMatch = upList
              .where((t) => (t as Map<String, dynamic>)['dest']?.toString() == destCode)
              .toList();
          final downMatch = downList
              .where((t) => (t as Map<String, dynamic>)['dest']?.toString() == destCode)
              .toList();
          if (upMatch.isNotEmpty) {
            trains.addAll(upMatch);
          } else if (downMatch.isNotEmpty) {
            trains.addAll(downMatch);
          }
        }
        if (trains.isEmpty) {
          final b = (bound ?? '').toUpperCase();
          if (b.contains('UT') || b == 'UP') {
            trains.addAll(upList);
          } else if (b.contains('DT') || b == 'DOWN') {
            trains.addAll(downList);
          }
          if (trains.isEmpty) {
            trains.addAll(upList);
            trains.addAll(downList);
          }
        }

        final etas = <EtaEntry>[];
        for (final t in trains) {
          final m = t as Map<String, dynamic>;
          final ttnt = int.tryParse((m['ttnt'] ?? '').toString());
          if (ttnt != null && ttnt >= 0) {
            final plat = (m['plat'] ?? '').toString().trim();
            etas.add(EtaEntry(
              minutes: ttnt,
              platform: plat.isNotEmpty ? plat : null,
              isLive: true,
            ));
          }
        }
        etas.sort((a, b) => a.minutes.compareTo(b.minutes));
        final out = etas.take(4).toList();
        _etaCache[cacheKey] = _CachedEta(out, DateTime.now());
        return out;
      } catch (_) {
        return [];
      }
    });
  }

  /// Real-time Light Rail (輕鐵) ETA from official MTR Open Data API.
  static Future<List<EtaEntry>> fetchLrtEta({
    required String stopId,
    required String routeNo,
    String? destZh,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    final numericStr = stopId.replaceAll(RegExp(r'[^0-9]'), '');
    final stationId = int.tryParse(numericStr);
    if (stationId == null) return [];
    final key = 'LRT|$stationId|$routeNo|${destZh ?? ""}';
    return _dedupEta(key, forceRefresh, () async {
      try {
        final uri = Uri.parse(
          'https://rt.data.gov.hk/v1/transport/mtr/lrt/getSchedule?station_id=$stationId',
        );
        final resp =
            await _client.get(uri).timeout(timeout ?? const Duration(seconds: 4));
        if (resp.statusCode != 200) return [];
        final decoded =
            jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true))
                as Map<String, dynamic>;
        final platforms = decoded['platform_list'] as List<dynamic>? ?? const [];
        final out = <EtaEntry>[];
        final normRoute = routeNo.replaceAll('*', '').trim().toUpperCase();
        for (final pObj in platforms) {
          if (pObj is! Map<String, dynamic>) continue;
          final platId = pObj['platform_id']?.toString() ?? '';
          final rList = pObj['route_list'] as List<dynamic>? ?? const [];
          for (final rObj in rList) {
            if (rObj is! Map<String, dynamic>) continue;
            final rNo = (rObj['route_no']?.toString() ?? '')
                .replaceAll('*', '')
                .trim()
                .toUpperCase();
            if (rNo != normRoute) continue;
            final rDest = (rObj['dest_ch']?.toString() ?? '').trim();
            if (destZh != null &&
                destZh.isNotEmpty &&
                rDest.isNotEmpty &&
                !rDest.contains(destZh) &&
                !destZh.contains(rDest)) {
              continue;
            }
            final timeEn = (rObj['time_en']?.toString() ?? '').toLowerCase();
            final timeCh = (rObj['time_ch']?.toString() ?? '').trim();
            int? mins;
            if (timeEn.contains('arriving') ||
                timeEn.contains('departing') ||
                timeCh.contains('即將') ||
                timeCh.contains('正在離開') ||
                timeCh == '-') {
              mins = 0;
            } else {
              final m = RegExp(r'(\d+)').firstMatch(timeEn.isNotEmpty ? timeEn : timeCh);
              if (m != null) mins = int.tryParse(m.group(1)!);
            }
            if (mins == null) continue;
            final remark = platId.isNotEmpty ? '$platId號月台' : '';
            out.add(EtaEntry(
              minutes: mins,
              remark: remark,
              operatorTag: '輕鐵',
            ));
          }
        }
        out.sort((a, b) => a.minutes.compareTo(b.minutes));
        return out.take(3).toList();
      } catch (_) {
        return [];
      }
    });
  }

  /// Real-time MTR Bus (港鐵巴士) ETA from official MTR Bus Open Data API.
  static Future<List<EtaEntry>> fetchMtrBusEta({
    required String stopId,
    required String routeNo,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    final key = 'MTRBUS|$routeNo|$stopId';
    return _dedupEta(key, forceRefresh, () async {
      try {
        final uri = Uri.parse(
          'https://rt.data.gov.hk/v1/transport/mtr/bus/getSchedule',
        );
        final resp = await _client
            .post(
              uri,
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode({'language': 'zh', 'routeName': routeNo}),
            )
            .timeout(timeout ?? const Duration(seconds: 4));
        if (resp.statusCode != 200) return [];
        final decoded =
            jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true))
                as Map<String, dynamic>;
        final busStops = decoded['busStop'] as List<dynamic>? ?? const [];
        final out = <EtaEntry>[];
        for (final bs in busStops) {
          if (bs is! Map<String, dynamic>) continue;
          final bsId = (bs['busStopId']?.toString() ?? '').trim();
          if (bsId != stopId) continue;
          final buses = bs['bus'] as List<dynamic>? ?? const [];
          for (final b in buses) {
            if (b is! Map<String, dynamic>) continue;
            int? sec = int.tryParse(b['arrivalTimeInSecond']?.toString() ?? '');
            if (sec == null || sec >= 100000) {
              sec = int.tryParse(b['departureTimeInSecond']?.toString() ?? '');
            }
            if (sec == null || sec >= 100000) continue;
            final mins = (sec / 60.0).round().clamp(0, 120);
            final isScheduled = b['isScheduled']?.toString() == '1';
            final rmk = (b['busRemark']?.toString() ?? '').trim();
            final finalRmk = rmk.isNotEmpty ? rmk : (isScheduled ? '原定班次' : '');
            out.add(EtaEntry(
              minutes: mins,
              remark: finalRmk,
              operatorTag: '港鐵巴士',
            ));
          }
        }
        out.sort((a, b) => a.minutes.compareTo(b.minutes));
        return out.take(3).toList();
      } catch (_) {
        return [];
      }
    });
  }

  /// Real-time New Lantao Bus (大嶼山巴士 / NLB) ETA from official NLB v2 API.
  static Future<List<EtaEntry>> fetchNlbEta({
    required String nlbRouteId,
    required String stopId,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    final rawStopId = stopId.startsWith('NLB_') ? stopId.substring(4) : stopId;
    if (nlbRouteId.isEmpty || rawStopId.isEmpty) return [];
    final key = 'NLB|$nlbRouteId|$rawStopId';
    return _dedupEta(key, forceRefresh, () async {
      try {
        final uri = Uri.parse(
          'https://rt.data.gov.hk/v2/transport/nlb/stop.php'
          '?action=estimatedArrivals&routeId=$nlbRouteId&stopId=$rawStopId&language=zh',
        );
        final resp =
            await _client.get(uri).timeout(timeout ?? const Duration(seconds: 4));
        if (resp.statusCode != 200) return [];
        final decoded =
            jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true))
                as Map<String, dynamic>;
        final list = decoded['estimatedArrivals'] as List<dynamic>? ?? const [];
        final genDt = _extractGeneratedTime(decoded);
        final nowHk = genDt != null
            ? (genDt.isUtc ? genDt.add(const Duration(hours: 8)) : genDt)
            : DateTime.now().toUtc().add(const Duration(hours: 8));
        final nowWallUtc = DateTime.utc(
          nowHk.year,
          nowHk.month,
          nowHk.day,
          nowHk.hour,
          nowHk.minute,
          nowHk.second,
        );
        final out = <EtaEntry>[];
        for (final item in list) {
          if (item is! Map<String, dynamic>) continue;
          final rawTime = (item['estimatedArrivalTime']?.toString() ?? '').trim();
          if (rawTime.isEmpty) continue;
          final dt = _parseIsoTimestamp(rawTime);
          if (dt == null) continue;
          final dtHk = dt.isUtc ? dt.add(const Duration(hours: 8)) : dt;
          final dtWallUtc = DateTime.utc(
            dtHk.year,
            dtHk.month,
            dtHk.day,
            dtHk.hour,
            dtHk.minute,
            dtHk.second,
          );
          final diffSecRaw = dtWallUtc.difference(nowWallUtc).inSeconds;
          final diffMin = diffSecRaw ~/ 60;
          if (diffMin < -1) continue;
          final rmk = item['departed']?.toString() == '0' ? '原定班次' : '';
          out.add(EtaEntry(
            minutes: diffMin < 0 ? 0 : diffMin,
            secondsToArrival: diffSecRaw < 0 ? 0 : diffSecRaw,
            remark: rmk,
            operatorTag: '嶼巴',
          ));
        }
        out.sort((a, b) => a.minutes.compareTo(b.minutes));
        return out.take(3).toList();
      } catch (_) {
        return [];
      }
    });
  }

  /// Fetch real live ETA for any RouteLeg using its exact DATA.GOV.HK IDs.
  /// For Joint KMB+CTB cross-harbour routes (e.g. 101, 104, 118, 182, 681, 905),
  /// automatically fetches BOTH KMB and CTB ETAs in parallel, merges, and sorts!
  static Future<List<EtaEntry>> fetchEtaForLeg(
    RouteLeg leg, {
    bool forceRefresh = false,
    Duration? timeout,
    int? stopSeq,
  }) async {
    if (leg.mode == TransportMode.walk) {
      return [];
    }
    if (leg.routeIdx != null &&
        TransitDatabase.instance.isRouteHidden(leg.routeIdx!)) {
      return [];
    }

    if (leg.mode == TransportMode.mtr &&
        leg.mtrLine != null &&
        leg.mtrFromSta != null) {
      String? destZh = leg.toName;
      final db = TransitDatabase.instance;
      if (db.isLoaded &&
          leg.routeIdx != null &&
          leg.routeIdx! >= 0 &&
          leg.routeIdx! < db.routes.length) {
        destZh = db.routes[leg.routeIdx!].destZh;
      }
      return fetchMtrSchedule(
        line: leg.mtrLine!,
        sta: leg.mtrFromSta!,
        bound: leg.bound,
        destZh: destZh,
        forceRefresh: forceRefresh,
        timeout: timeout,
      );
    }

    int? resolvedStopSeq = stopSeq;
    final dbForSeq = TransitDatabase.instance;
    if (resolvedStopSeq == null &&
        dbForSeq.isLoaded &&
        leg.routeIdx != null &&
        leg.stopIdx != null &&
        leg.routeIdx! >= 0 &&
        leg.routeIdx! < dbForSeq.routes.length) {
      final pos = dbForSeq.routes[leg.routeIdx!].stopIndices.indexOf(leg.stopIdx!);
      if (pos >= 0) resolvedStopSeq = pos + 1;
    }

    // Joint KMB + CTB cross-harbour route: fetch BOTH operators and merge chronologically!
    if (leg.mode == TransportMode.kmbCtb && leg.stopId != null) {
      final isKmbPrimary = leg.stopId!.length == 16;
      (String stopId, String dir)? paired;
      if (isKmbPrimary) {
        paired = _ctbJointStopMap?['${leg.routeNo}|${leg.bound ?? ''}|${leg.stopId!}'];
      }
      paired ??= await _resolvePairedJointStop(
        route: leg.routeNo,
        primaryStopId: leg.stopId!,
        primaryIsKmb: isKmbPrimary,
        bound: leg.bound ?? '',
        routeIdx: leg.routeIdx,
        stopIdx: leg.stopIdx,
        timeout: timeout,
      );

      final kmbFuture = isKmbPrimary
          ? fetchKmbRouteStopEta(
              stopId: leg.stopId!,
              route: leg.routeNo,
              serviceType: leg.serviceType ?? '1',
              bound: leg.bound,
              stopSeq: resolvedStopSeq,
              operatorTag: '九巴',
              forceRefresh: forceRefresh,
              timeout: timeout,
            )
          : (paired != null
              ? fetchKmbRouteStopEta(
                  stopId: paired.$1,
                  route: leg.routeNo,
                  serviceType: leg.serviceType ?? '1',
                  bound: paired.$2,
                  operatorTag: '九巴',
                  forceRefresh: forceRefresh,
                  timeout: timeout,
                )
              : Future.value(const <EtaEntry>[]));

      final ctbFuture = !isKmbPrimary
          ? fetchCitybusEta(
              stopId: leg.stopId!,
              route: leg.routeNo,
              bound: leg.bound,
              stopSeq: resolvedStopSeq,
              operatorTag: '城巴',
              forceRefresh: forceRefresh,
              timeout: timeout,
            )
          : (paired != null
              ? fetchCitybusEta(
                  stopId: paired.$1,
                  route: leg.routeNo,
                  bound: paired.$2,
                  operatorTag: '城巴',
                  forceRefresh: forceRefresh,
                  timeout: timeout,
                )
              : Future.value(const <EtaEntry>[]));

      final both = await Future.wait([kmbFuture, ctbFuture]);
      return mergeAndSortJointEtas(both[0], both[1], maxResults: 5);
    }

    if ((leg.mode == TransportMode.kmb || leg.mode == TransportMode.lwb) &&
        leg.stopId != null &&
        leg.stopId!.length == 16) {
      return fetchKmbRouteStopEta(
        stopId: leg.stopId!,
        route: leg.routeNo,
        serviceType: leg.serviceType ?? '1',
        bound: leg.bound,
        stopSeq: resolvedStopSeq,
        forceRefresh: forceRefresh,
        timeout: timeout,
      );
    }

    if (leg.mode == TransportMode.ctb &&
        leg.stopId != null &&
        leg.stopId!.length <= 8) {
      return fetchCitybusEta(
        stopId: leg.stopId!,
        route: leg.routeNo,
        bound: leg.bound,
        stopSeq: resolvedStopSeq,
        forceRefresh: forceRefresh,
        timeout: timeout,
      );
    }

    if (leg.mode == TransportMode.gmb &&
        leg.gtfsId != null &&
        leg.gtfsId!.isNotEmpty &&
        leg.stopId != null) {
      return fetchGmbRouteStopEta(
        gtfsId: leg.gtfsId!,
        stopId: leg.stopId!,
        forceRefresh: forceRefresh,
        timeout: timeout,
      );
    }

    if (leg.mode == TransportMode.lrt && leg.stopId != null) {
      String? destZh;
      final db = TransitDatabase.instance;
      if (db.isLoaded &&
          leg.routeIdx != null &&
          leg.routeIdx! >= 0 &&
          leg.routeIdx! < db.routes.length) {
        destZh = db.routes[leg.routeIdx!].destZh;
      }
      return fetchLrtEta(
        stopId: leg.stopId!,
        routeNo: leg.routeNo,
        destZh: destZh,
        forceRefresh: forceRefresh,
        timeout: timeout,
      );
    }

    if (leg.mode == TransportMode.mtrBus && leg.stopId != null) {
      return fetchMtrBusEta(
        stopId: leg.stopId!,
        routeNo: leg.routeNo,
        forceRefresh: forceRefresh,
        timeout: timeout,
      );
    }

    if (leg.mode == TransportMode.nlb &&
        leg.gtfsId != null &&
        leg.gtfsId!.isNotEmpty &&
        leg.stopId != null) {
      return fetchNlbEta(
        nlbRouteId: leg.gtfsId!,
        stopId: leg.stopId!,
        forceRefresh: forceRefresh,
        timeout: timeout,
      );
    }

    return [];
  }

  /// Fetches live ETAs for ALL [stops] along [route] in a single explicit
  /// refresh operation.
  ///
  /// Uses KMB's route-level `/route-eta/{route}/{serviceType}` endpoint (1 HTTP
  /// call for the whole route) for KMB/LWB routes when available, falling back
  /// to batched concurrent per-stop `fetchEtaForLeg` calls across all stops for
  /// other operators (CTB, GMB, MTR, LRT, NLB, joint KMB+CTB).
  static Future<({Map<int, List<EtaEntry>> etas, Set<int> errorPositions})>
      fetchRouteAllStopsEtas({
    required DbRoute route,
    required List<({int rawPos, DbStop stop})> stops,
    String? routeDisplayName,
    bool forceRefresh = true,
    Duration? timeout,
    DateTime? nowOverride,
  }) async {
    if (stops.isEmpty ||
        route.mode == TransportMode.walk ||
        TransitDatabase.instance.isRouteHidden(route.idx)) {
      return (etas: <int, List<EtaEntry>>{}, errorPositions: <int>{});
    }

    if (route.mode == TransportMode.kmb || route.mode == TransportMode.lwb) {
      final routeEtaResult = await _fetchKmbRouteLevelEtas(
        route: route,
        stops: stops,
        timeout: timeout,
        nowOverride: nowOverride,
      );
      if (routeEtaResult != null) {
        return (etas: routeEtaResult, errorPositions: <int>{});
      }
    }

    final result = <int, List<EtaEntry>>{};
    final errors = <int>{};
    final display = routeDisplayName ?? route.routeNo;
    const batchSize = 6;

    for (var start = 0; start < stops.length; start += batchSize) {
      final chunk = stops.sublist(
        start,
        (start + batchSize).clamp(0, stops.length),
      );
      await Future.wait(
        chunk.map((entry) async {
          final s = entry.stop;
          final rawPos = entry.rawPos;
          final leg = RouteLeg(
            mode: route.mode,
            routeIdx: route.idx,
            stopIdx: s.idx,
            routeNo: route.routeNo,
            routeDisplay: display,
            fromName: s.nameZh,
            toName: route.destZh,
            stopsCount: 1,
            durationMin: 1,
            adultFare: route.fareAtPosition(rawPos),
            note: '',
            stopId: s.stopId,
            bound: route.bound,
            serviceType: route.serviceType,
            gtfsId: route.gtfsId,
            mtrLine: route.mode == TransportMode.mtr ? route.routeNo : null,
            mtrFromSta: route.mode == TransportMode.mtr ? s.stopId : null,
          );
          try {
            final etas = await fetchEtaForLeg(
              leg,
              forceRefresh: forceRefresh,
              timeout: timeout,
              stopSeq: rawPos + 1,
            );
            result[rawPos] = etas;
          } catch (_) {
            errors.add(rawPos);
          }
        }),
      );
    }

    return (etas: result, errorPositions: errors);
  }

  static Future<Map<int, List<EtaEntry>>?> _fetchKmbRouteLevelEtas({
    required DbRoute route,
    required List<({int rawPos, DbStop stop})> stops,
    Duration? timeout,
    DateTime? nowOverride,
  }) async {
    try {
      final svcType = route.serviceType.isNotEmpty ? route.serviceType : '1';
      final uri = Uri.parse(
        'https://data.etabus.gov.hk/v1/transport/kmb/route-eta/${route.routeNo}/$svcType',
      );
      final resp = await _client.get(uri).timeout(timeout ?? _timeout);
      if (resp.statusCode != 200) return null;
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      final data = decoded['data'];
      if (data is! List) return null;

      final topGen = _extractGeneratedTime(decoded);
      final nowFallback = nowOverride ?? topGen ?? DateTime.now();
      final bySeq = <int, List<EtaEntry>>{};
      final seenBySeq = <int, Set<String>>{};

      for (final item in data) {
        if (item is! Map<String, dynamic>) continue;
        final stStr = (item['service_type'] ?? '').toString();
        if (stStr.isNotEmpty && stStr != svcType) continue;
        final dir = (item['dir'] ?? '').toString();
        if (route.bound.isNotEmpty && dir.isNotEmpty && dir != route.bound) {
          continue;
        }
        final seq = int.tryParse((item['seq'] ?? '').toString());
        if (seq == null || seq < 1) continue;

        final etaStr = item['eta']?.toString();
        if (etaStr == null || etaStr.isEmpty) continue;
        final dt = _parseIsoTimestamp(etaStr);
        if (dt == null) continue;
        final refNow = nowOverride ??
            topGen ??
            _extractGeneratedTime(decoded, item) ??
            nowFallback;
        final diffMin = dt.difference(refNow).inMinutes;
        if (diffMin < 0 || diffMin > 90) continue;
        final rawSec = dt.difference(refNow).inSeconds;
        final diffSec = rawSec < 0 ? 0 : rawSec;

        final rmk = (item['rmk_tc'] ?? '').toString();
        final seen = seenBySeq.putIfAbsent(seq, () => <String>{});
        if (seen.add('$diffMin|$rmk')) {
          bySeq.putIfAbsent(seq, () => <EtaEntry>[]).add(
            EtaEntry(
              minutes: diffMin,
              secondsToArrival: diffSec,
              remark: rmk,
              isLive: true,
            ),
          );
        }
      }

      final fetchedAt = DateTime.now();
      final out = <int, List<EtaEntry>>{};
      for (final entry in stops) {
        final rawPos = entry.rawPos;
        final seq = rawPos + 1;
        final list = bySeq[seq];
        if (list != null) {
          list.sort((a, b) => a.minutes.compareTo(b.minutes));
          final trimmed = list.take(6).toList();
          out[rawPos] = trimmed;
          final cacheKey =
              'kmb|${entry.stop.stopId}|${route.routeNo}|$svcType|${route.bound}|$seq|';
          _etaCache[cacheKey] = _CachedEta(trimmed, fetchedAt);
        } else {
          out[rawPos] = const [];
        }
      }
      return out;
    } catch (e) {
      debugPrint('[HkGovApi] _fetchKmbRouteLevelEtas failed: $e');
      return null;
    }
  }

  /// Search any Hong Kong street/building/estate/landmark via Lands Department
  /// GeoData Location Search API (`geodata.gov.hk/gs/api/v1.0.0/locationSearch`)
  /// with HK1980 -> WGS84 conversion and fallback to OGCIO ALS.
  static Future<List<TransitPlace>> searchHkAddress(String query) async {
    return HkLocationSearchService.searchLocations(query);
  }
}
