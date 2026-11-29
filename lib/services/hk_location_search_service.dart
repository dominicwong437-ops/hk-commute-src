import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../models/transit_models.dart';
import 'hk_geo_utils.dart';

class _CachedGeoResults {
  final List<TransitPlace> data;
  final DateTime fetchedAt;
  const _CachedGeoResults(this.data, this.fetchedAt);
}

/// Zero-cost Hong Kong Location Search & Geocoding service powered by
/// Hong Kong Lands Department GeoData Location Search API
/// (`https://geodata.gov.hk/gs/api/v1.0.0/locationSearch`), with automatic
/// HK1980 Grid (EPSG:2326) -> WGS84 (EPSG:4326) coordinate conversion,
/// in-memory TTL caching, and graceful fallback to OGCIO ALS / Nominatim HK.
class HkLocationSearchService {
  HkLocationSearchService._();

  static const String geoDataHost = 'geodata.gov.hk';
  static const String mapGovHost = 'www.map.gov.hk';
  static const String locationSearchPath = '/gs/api/v1.0.0/locationSearch';
  static const Duration defaultDebounce = Duration(milliseconds: 450);
  static const Duration _cacheTtl = Duration(minutes: 10);
  static const Duration _nominatimCacheTtl = Duration(minutes: 20);
  static DateTime? _lastNominatimAt;
  // TODO: Set your contact email here to comply with Nominatim usage policy.
  static const String kNominatimContactEmail = 'TODO_SET_EMAIL';

  static final Map<String, _CachedGeoResults> _cache = {};

  /// Optional custom client factory for unit testing.
  @visibleForTesting
  static http.Client Function()? clientFactoryForTesting;

  static http.Client _createClient() =>
      clientFactoryForTesting != null ? clientFactoryForTesting!() : http.Client();

  static int get cachedEntryCount => _cache.length;

  static int estimateCacheBytes() {
    int bytes = 0;
    for (final e in _cache.entries) {
      bytes += e.key.length * 2 + e.value.data.length * 192 + 64;
    }
    return bytes;
  }

  static void clearCache() {
    _cache.clear();
  }

  /// Pure JSON parser for Hong Kong GeoData Location Search API responses.
  ///
  /// Converts HK1980 Grid coordinates (`x` = easting, `y` = northing) into
  /// WGS84 `(lat, lng)` via [HkGeoUtils.hk1980ToWgs84], and also accepts direct
  /// WGS84 `lat`/`lng` fields if present.
  static List<TransitPlace> parseGeoDataLocationSearchJson(
    String responseBody, {
    int maxResults = 12,
  }) {
    final trimmed = responseBody.trim();
    if (trimmed.isEmpty) return const [];

    final dynamic decoded = jsonDecode(trimmed);
    if (decoded is! List) return const [];

    final results = <TransitPlace>[];
    final seenKeys = <String>{};

    for (final item in decoded) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);

      double? lat;
      double? lng;

      // 1. Direct WGS84 if ever provided
      final rawLat = _toDouble(m['lat'] ?? m['latitude']);
      final rawLng = _toDouble(m['lng'] ?? m['lon'] ?? m['longitude']);
      if (rawLat != null &&
          rawLng != null &&
          HkGeoUtils.isValidHongKongWgs84(rawLat, rawLng)) {
        lat = rawLat;
        lng = rawLng;
      }

      // 2. Standard HK1980 Grid (x = easting, y = northing) from geodata.gov.hk
      if (lat == null || lng == null) {
        final x = _toDouble(m['x']);
        final y = _toDouble(m['y']);
        if (x != null && y != null && HkGeoUtils.isValidHk1980Grid(x, y)) {
          final wgs = HkGeoUtils.hk1980ToWgs84(northing: y, easting: x);
          if (HkGeoUtils.isValidHongKongWgs84(wgs.lat, wgs.lng)) {
            lat = wgs.lat;
            lng = wgs.lng;
          }
        }
      }

      if (lat == null || lng == null) continue;

      final nameZh = (m['nameZH'] ?? m['name_zh'] ?? '').toString().trim();
      final nameEn = (m['nameEN'] ?? m['name_en'] ?? '').toString().trim();
      final addrZh = (m['addressZH'] ?? m['address_zh'] ?? '').toString().trim();
      final addrEn = (m['addressEN'] ?? m['address_en'] ?? '').toString().trim();
      final distZh = (m['districtZH'] ?? m['district_zh'] ?? '').toString().trim();
      final distEn = (m['districtEN'] ?? m['district_en'] ?? '').toString().trim();

      final primaryName = nameZh.isNotEmpty
          ? nameZh
          : (nameEn.isNotEmpty
              ? nameEn
              : (addrZh.isNotEmpty ? addrZh : addrEn));
      if (primaryName.isEmpty) continue;
      if (_isNonNaturalPlaceName(nameZh, nameEn)) continue;

      final dedupKey =
          '${primaryName.toLowerCase()}|${lat.toStringAsFixed(4)}|${lng.toStringAsFixed(4)}';
      if (!seenKeys.add(dedupKey)) continue;

      final addr = addrZh.isNotEmpty ? addrZh : addrEn;
      final dist = distZh.isNotEmpty ? distZh : distEn;
      final subtitle = addr.isNotEmpty ? addr : (dist.isNotEmpty ? dist : '');

      if (primaryName.contains('(別稱)') ||
          primaryName.contains('（別稱）') ||
          nameEn.contains('(Other Name)')) {
        continue;
      }

      results.add(TransitPlace(
        id: 'geo-${lat.toStringAsFixed(5)}-${lng.toStringAsFixed(5)}',
        nameZh: primaryName,
        nameEn: nameEn,
        lat: lat,
        lng: lng,
        category: PlaceCategory.landmark,
        subtitle: subtitle,
      ));

      if (results.length >= maxResults) break;
    }

    return results;
  }

  static const List<String> _nonNaturalZhKeywords = [
    '自動心臟除顫器',
    '心臟除顫器',
    '去顫器',
    '公廁',
    '旱廁',
    '垃圾收集站',
    '垃圾站',
    '回收箱',
    '回收點',
    '郵筒',
    '郵政信箱',
    '飲水機',
    '電話亭',
    '自動櫃員機',
    '燈柱',
    '變電站',
    '抽水站',
    '配水庫',
    '空氣質素監測站',
  ];

  static const List<String> _nonNaturalEnKeywords = [
    'automated external defibrillator',
    'defibrillator',
    'public toilet',
    'refuse collection point',
    'recycling bin',
    'posting box',
    'post box',
    'lamp post',
    'substation',
    'pumping station',
    'service reservoir',
  ];

  static bool _isNonNaturalPlaceName(String nameZh, String nameEn) {
    if (nameZh.isNotEmpty) {
      for (final kw in _nonNaturalZhKeywords) {
        if (nameZh.contains(kw)) return true;
      }
      if (RegExp(r'\bAED\b', caseSensitive: false).hasMatch(nameZh)) {
        return true;
      }
    }
    if (nameEn.isNotEmpty) {
      final lower = nameEn.toLowerCase();
      for (final kw in _nonNaturalEnKeywords) {
        if (lower.contains(kw)) return true;
      }
      if (RegExp(r'\baed\b').hasMatch(lower)) return true;
    }
    return false;
  }

  static double? _toDouble(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim());
    return null;
  }

  /// Merges duplicate [TransitPlace] entries in search results that share the
  /// same normalized name and are within [maxDistanceMeters] (default 350m),
  /// combining distinct route/address hints into a single entry.
  static List<TransitPlace> mergeDuplicatePlaces(
    List<TransitPlace> places, {
    double maxDistanceMeters = 350.0,
    int maxResults = 50,
  }) {
    if (places.length <= 1) return places.take(maxResults).toList();

    String normName(TransitPlace p) {
      final raw = p.nameZh.trim().isNotEmpty ? p.nameZh : p.nameEn;
      return raw
          .toLowerCase()
          .replaceAll(RegExp(r'[\s\-\.\,\(\)\[\]/]'), '');
    }

    final merged = <TransitPlace>[];
    final normNames = <String>[];

    for (final p in places) {
      final key = normName(p);
      int matchIdx = -1;
      for (int i = 0; i < merged.length; i++) {
        if (normNames[i] == key &&
            HkGeoUtils.haversineMeters(
                  merged[i].lat,
                  merged[i].lng,
                  p.lat,
                  p.lng,
                ) <=
                maxDistanceMeters) {
          matchIdx = i;
          break;
        }
      }

      if (matchIdx == -1) {
        merged.add(p);
        normNames.add(key);
        if (merged.length >= maxResults) break;
      } else {
        final existing = merged[matchIdx];
        final mergedEn = existing.nameEn.isNotEmpty ? existing.nameEn : p.nameEn;
        String mergedSub = existing.subtitle;
        if (p.subtitle.isNotEmpty &&
            !existing.subtitle.contains(p.subtitle) &&
            !p.id.startsWith('geo-')) {
          final routePart = p.subtitle.contains('·')
              ? p.subtitle.split('·').skip(1).join('·').trim()
              : p.subtitle;
          if (routePart.isNotEmpty && !mergedSub.contains(routePart)) {
            mergedSub = '$mergedSub · $routePart';
          }
        }
        merged[matchIdx] = TransitPlace(
          id: existing.id,
          nameZh: existing.nameZh,
          nameEn: mergedEn,
          lat: existing.lat,
          lng: existing.lng,
          category: existing.category,
          subtitle: mergedSub,
          dbStopIdx: existing.dbStopIdx ?? p.dbStopIdx,
          isGps: existing.isGps || p.isGps,
        );
      }
    }

    return merged;
  }

  static final RegExp _blockPhaseSuffixRe = RegExp(
    r'(?:第[一二三四五六七八九十百\d]+[座期棟]|[\d一二三四五六七八九十]+[座期棟]|[A-Za-z]\s*座|\bBlock\s*[A-Za-z0-9]+|\bPhase\s*[0-9]+)\s*$',
    caseSensitive: false,
  );

  /// Ranks search results for [query]:
  /// 1. Match quality tier (0 = exact, 1 = prefix, 2 = contains, 3 = weak/fuzzy)
  /// 2. Base estate/village name above block/phase suffix entries
  /// 3. Heavy-rail MTR station > other MTR (LRT/MTR Bus) > rest (only for exact/prefix matches)
  static List<TransitPlace> rankPlaces(
    List<TransitPlace> places,
    String query,
  ) {
    final q = query.trim().toLowerCase();
    if (places.length <= 1 || q.isEmpty) return List<TransitPlace>.from(places);

    int matchTier(TransitPlace p) {
      final zh = p.nameZh.trim().toLowerCase();
      final en = p.nameEn.trim().toLowerCase();
      if (zh == q || en == q) return 0;
      if (zh.startsWith(q) || en.startsWith(q)) return 1;
      if (zh.contains(q) || en.contains(q)) return 2;
      return 3;
    }

    int mtrTier(TransitPlace p, int mTier) {
      if (mTier > 1) return 2; // Do not boost weak/fuzzy or non-prefix matches.
      if (p.category == PlaceCategory.mtr) {
        final isOtherMtr = p.subtitle.contains('輕鐵') ||
            p.subtitle.contains('港鐵巴士') ||
            p.id.toUpperCase().startsWith('LRT');
        return isOtherMtr ? 1 : 0;
      }
      return 2;
    }

    int suffixPenalty(TransitPlace p) {
      if (_blockPhaseSuffixRe.hasMatch(p.nameZh.trim()) ||
          _blockPhaseSuffixRe.hasMatch(p.nameEn.trim())) {
        return 1;
      }
      return 0;
    }

    final indexed = places.asMap().entries.toList();
    indexed.sort((a, b) {
      final ma = matchTier(a.value);
      final mb = matchTier(b.value);
      if (ma != mb) return ma.compareTo(mb);

      final sa = suffixPenalty(a.value);
      final sb = suffixPenalty(b.value);
      if (sa != sb) return sa.compareTo(sb);

      final ta = mtrTier(a.value, ma);
      final tb = mtrTier(b.value, mb);
      if (ta != tb) return ta.compareTo(tb);

      return a.key.compareTo(b.key);
    });

    return indexed.map((e) => e.value).toList();
  }

  /// Searches Hong Kong buildings, estates, malls, streets, and landmarks via
  /// `https://geodata.gov.hk/gs/api/v1.0.0/locationSearch` (with optional
  /// caller-managed [client] so in-flight requests can be aborted via
  /// `client.close()`).
  static bool _meetsMinQueryLength(String trimmed) {
    final isAscii = RegExp(r'^[\x00-\x7F]+$').hasMatch(trimmed);
    return isAscii ? trimmed.length >= 3 : trimmed.length >= 2;
  }

  static Future<List<TransitPlace>> searchLocations(
    String query, {
    http.Client? client,
    int maxResults = 12,
    bool enableFallbacks = true,
    bool landsDepartmentOnly = false,
    bool includeNominatim = false,
  }) async {
    final trimmed = query.trim();
    if (!_meetsMinQueryLength(trimmed)) return const [];

    final cacheKey = '${landsDepartmentOnly ? "landsd|" : ""}${trimmed.toLowerCase()}';
    final cached = _cache[cacheKey];
    if (cached != null &&
        DateTime.now().difference(cached.fetchedAt) < _cacheTtl) {
      return cached.data;
    }

    final ownsClient = client == null;
    final activeClient = client ?? _createClient();

    try {
      // 1. Primary: Hong Kong Lands Department GeoData Location Search API
      final geoDataResults = await _queryLocationSearchHost(
        activeClient,
        host: geoDataHost,
        query: trimmed,
        maxResults: maxResults,
      );
      if (geoDataResults.isNotEmpty) {
        _cache[cacheKey] = _CachedGeoResults(geoDataResults, DateTime.now());
        return geoDataResults;
      }

      if (!enableFallbacks) return const [];

      // 2. Official CSDI mirror (www.map.gov.hk — Lands Department)
      final mapGovResults = await _queryLocationSearchHost(
        activeClient,
        host: mapGovHost,
        query: trimmed,
        maxResults: maxResults,
      );
      if (mapGovResults.isNotEmpty) {
        _cache[cacheKey] = _CachedGeoResults(mapGovResults, DateTime.now());
        return mapGovResults;
      }

      if (landsDepartmentOnly) return const [];

      // 3. Fallback: OGCIO Address Lookup Service (ALS)
      final alsResults = await _queryOgcioAls(activeClient, trimmed);
      if (alsResults.isNotEmpty) {
        _cache[cacheKey] = _CachedGeoResults(alsResults, DateTime.now());
        return alsResults;
      }

      // 4. Fallback: OpenStreetMap Nominatim (HK) — explicit submit only
      if (includeNominatim) {
        final osmResults = await _queryNominatimHk(activeClient, trimmed);
        if (osmResults.isNotEmpty) {
          _cache[cacheKey] = _CachedGeoResults(osmResults, DateTime.now());
          return osmResults;
        }
      }

      return const [];
    } finally {
      if (ownsClient) {
        activeClient.close();
      }
    }
  }

  static Future<List<TransitPlace>> _queryLocationSearchHost(
    http.Client client, {
    required String host,
    required String query,
    required int maxResults,
  }) async {
    try {
      final uri = Uri.https(host, locationSearchPath, {'q': query});
      final resp = await client
          .get(uri, headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 4));
      if (resp.statusCode != 200) return const [];
      return parseGeoDataLocationSearchJson(
        utf8.decode(resp.bodyBytes),
        maxResults: maxResults,
      );
    } catch (_) {
      return const [];
    }
  }

  static Map<String, dynamic>? _asMap(dynamic v) {
    if (v is Map<String, dynamic>) return v;
    if (v is Map) return Map<String, dynamic>.from(v);
    if (v is List && v.isNotEmpty) {
      final first = v.first;
      if (first is Map<String, dynamic>) return first;
      if (first is Map) return Map<String, dynamic>.from(first);
    }
    return null;
  }

  static Future<List<TransitPlace>> _queryOgcioAls(
    http.Client client,
    String query,
  ) async {
    try {
      final uri = Uri.https('www.als.ogcio.gov.hk', '/lookup', {
        'q': query,
        'n': '8',
      });
      final resp = await client
          .get(uri, headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 4));
      if (resp.statusCode != 200) return const [];
      final decoded = _asMap(jsonDecode(utf8.decode(resp.bodyBytes)));
      final rawSuggested = decoded?['SuggestedAddress'];
      final list = rawSuggested is List
          ? rawSuggested
          : (rawSuggested is Map ? [rawSuggested] : const <dynamic>[]);
      final results = <TransitPlace>[];
      for (final item in list) {
        final itemMap = _asMap(item);
        final addr = _asMap(itemMap?['Address']);
        final premises = _asMap(addr?['PremisesAddress']);
        final geo = _asMap(premises?['GeospatialInformation']);
        final chi = _asMap(premises?['ChiPremisesAddress']);
        final eng = _asMap(premises?['EngPremisesAddress']);
        final lat = double.tryParse((geo?['Latitude'] ?? '').toString());
        final lng = double.tryParse((geo?['Longitude'] ?? '').toString());
        if (lat == null || lng == null) continue;
        final chiName = (chi?['BuildingName'] ??
                _asMap(chi?['ChiEstate'])?['EstateName'] ??
                _asMap(chi?['ChiStreet'])?['StreetName'] ??
                '')
            .toString()
            .trim();
        final engName = (eng?['BuildingName'] ??
                _asMap(eng?['EngEstate'])?['EstateName'] ??
                _asMap(eng?['EngStreet'])?['StreetName'] ??
                '')
            .toString()
            .trim();
        final nameZh = chiName.isNotEmpty
            ? chiName
            : (engName.isNotEmpty ? engName : query);
        final distZh = (_asMap(chi?['ChiDistrict'])?['DcDistrict'] ??
                _asMap(eng?['EngDistrict'])?['DcDistrict'] ??
                '香港地址')
            .toString();
        results.add(TransitPlace(
          id: 'als-${lat.toStringAsFixed(4)}-${lng.toStringAsFixed(4)}',
          nameZh: nameZh,
          nameEn: engName,
          lat: lat,
          lng: lng,
          category: PlaceCategory.landmark,
          subtitle: engName.isNotEmpty && engName != nameZh
              ? '香港政府地址查詢 · $distZh · $engName'
              : '香港政府地址查詢 · $distZh',
        ));
      }
      return results;
    } catch (_) {
      return const [];
    }
  }

  static Future<List<TransitPlace>> _queryNominatimHk(
    http.Client client,
    String query,
  ) async {
    final cacheKey = 'nominatim|${query.trim().toLowerCase()}';
    final cached = _cache[cacheKey];
    if (cached != null &&
        DateTime.now().difference(cached.fetchedAt) < _nominatimCacheTtl) {
      return cached.data;
    }

    try {
      final now = DateTime.now();
      if (_lastNominatimAt != null) {
        final elapsed = now.difference(_lastNominatimAt!);
        if (elapsed < const Duration(seconds: 1)) {
          await Future.delayed(const Duration(seconds: 1) - elapsed);
        }
      }
      _lastNominatimAt = DateTime.now();

      final isAscii = RegExp(r'^[\x00-\x7F]+$').hasMatch(query);
      final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
        'q': query,
        'countrycodes': 'hk',
        'format': 'json',
        'accept-language': isAscii ? 'en,zh-HK' : 'zh-HK,en',
        'limit': '8',
      });
      final resp = await client
          .get(uri, headers: {'User-Agent': 'HKCommute/1.0 (contact: $kNominatimContactEmail)'})
          .timeout(const Duration(seconds: 5));
      if (resp.statusCode != 200) return const [];
      final list = jsonDecode(utf8.decode(resp.bodyBytes)) as List<dynamic>? ?? [];
      final results = <TransitPlace>[];
      for (final item in list) {
        final m = item as Map<String, dynamic>;
        final lat = double.tryParse((m['lat'] ?? '').toString());
        final lng = double.tryParse((m['lon'] ?? '').toString());
        if (lat == null || lng == null) continue;
        final display = (m['display_name'] ?? '').toString();
        final shortName = (m['name'] ?? '').toString().isNotEmpty
            ? m['name'].toString()
            : display.split(',').first.trim();
        results.add(TransitPlace(
          id: 'osm-${m['place_id']}',
          nameZh: shortName,
          nameEn: isAscii ? shortName : '',
          lat: lat,
          lng: lng,
          category: PlaceCategory.landmark,
          subtitle: display,
        ));
      }
      return results;
    } catch (_) {
      return const [];
    }
  }
}

/// Manages debounced (300ms) autocomplete queries with true in-flight HTTP
/// request cancellation (AbortController-equivalent via closing the active
/// [http.Client] whenever a newer query arrives or the session is disposed).
class CancellableLocationSearchSession {
  final Duration debounceDuration;
  final http.Client Function()? _clientFactory;

  Timer? _debounceTimer;
  http.Client? _inFlightClient;
  int _seq = 0;
  bool _disposed = false;

  CancellableLocationSearchSession({
    this.debounceDuration = HkLocationSearchService.defaultDebounce,
    http.Client Function()? clientFactory,
  }) : _clientFactory = clientFactory;

  /// Cancels any pending debounce timer and aborts any in-flight HTTP request.
  void cancel() {
    _seq++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _abortInFlight();
  }

  void _abortInFlight() {
    final c = _inFlightClient;
    _inFlightClient = null;
    if (c != null) {
      try {
        c.close();
      } catch (_) {}
    }
  }

  /// Schedules a debounced search. Any previous pending timer or in-flight HTTP
  /// request is immediately cancelled/aborted.
  void search(
    String query, {
    required void Function(bool isLoading) onLoadingChanged,
    required void Function(List<TransitPlace> results) onResults,
    int maxResults = 12,
    bool landsDepartmentOnly = false,
    bool includeNominatim = false,
  }) {
    if (_disposed) return;
    cancel();
    final seq = _seq;
    final trimmed = query.trim();

    if (!HkLocationSearchService._meetsMinQueryLength(trimmed)) {
      onLoadingChanged(false);
      onResults(const []);
      return;
    }

    _debounceTimer = Timer(debounceDuration, () async {
      if (_disposed || seq != _seq) return;
      onLoadingChanged(true);

      final client = _clientFactory != null
          ? _clientFactory()
          : HkLocationSearchService._createClient();
      _inFlightClient = client;

      try {
        final res = await HkLocationSearchService.searchLocations(
          trimmed,
          client: client,
          maxResults: maxResults,
          landsDepartmentOnly: landsDepartmentOnly,
          includeNominatim: includeNominatim,
        );
        if (_disposed || seq != _seq) return;
        onLoadingChanged(false);
        onResults(res);
      } catch (_) {
        if (_disposed || seq != _seq) return;
        onLoadingChanged(false);
        onResults(const []);
      } finally {
        if (identical(_inFlightClient, client)) {
          _inFlightClient = null;
        }
        try {
          client.close();
        } catch (_) {}
      }
    });
  }

  void dispose() {
    _disposed = true;
    cancel();
  }
}
