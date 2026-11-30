import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models/transit_models.dart';
import 'error_diagnostics_service.dart';
import 'remote_data_service.dart';
import 'transit_database.dart';

class _IndexedPlace {
  const _IndexedPlace({
    required this.place,
    required this.normZh,
    required this.normEn,
    required this.normAliases,
    required this.tokens,
    required this.typePriority,
  });

  final TransitPlace place;
  final String normZh;
  final String normEn;
  final List<String> normAliases;
  final List<String> tokens;
  final int typePriority;
}

class _BuildIndexInput {
  const _BuildIndexInput({
    required this.rawJson,
    required this.transitStops,
  });

  final String rawJson;
  final List<Map<String, dynamic>> transitStops;
}

List<_IndexedPlace> _buildIndexIsolate(_BuildIndexInput input) {
  final decoded = jsonDecode(input.rawJson);
  final List<dynamic> rawPlaces =
      decoded is Map<String, dynamic> && decoded['places'] is List
          ? decoded['places'] as List<dynamic>
          : const [];

  final seenIds = <String>{};
  final out = <_IndexedPlace>[];

  void addPlace(
    TransitPlace place, {
    List<String> aliases = const [],
    int typePriority = 0,
  }) {
    if (!seenIds.add(place.id)) return;
    final normZh = LocalPlaceIndex.normalize(place.nameZh);
    final normEn = LocalPlaceIndex.normalize(place.nameEn);
    final normAliases = aliases
        .map(LocalPlaceIndex.normalize)
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final tokenSet = <String>{};
    for (final s in [normZh, normEn, ...normAliases]) {
      if (s.isEmpty) continue;
      for (final tok in s.split(RegExp(r'\s+'))) {
        if (tok.isNotEmpty) tokenSet.add(tok);
      }
    }
    out.add(_IndexedPlace(
      place: place,
      normZh: normZh,
      normEn: normEn,
      normAliases: normAliases,
      tokens: tokenSet.toList(growable: false),
      typePriority: typePriority,
    ));
  }

  for (final item in rawPlaces) {
    if (item is! Map<String, dynamic>) continue;
    final id = (item['id'] ?? '').toString();
    final zh = (item['zh'] ?? '').toString();
    final en = (item['en'] ?? '').toString();
    final lat = (item['lat'] as num?)?.toDouble();
    final lng = (item['lng'] as num?)?.toDouble();
    if (id.isEmpty || (zh.isEmpty && en.isEmpty) || lat == null || lng == null) {
      continue;
    }
    final type = (item['type'] ?? 'landmark').toString();
    final category = _categoryFromType(type);
    final aliases = (item['aliases'] as List<dynamic>?)
            ?.map((e) => e.toString())
            .toList(growable: false) ??
        const <String>[];
    addPlace(
      TransitPlace(
        id: id,
        nameZh: zh,
        nameEn: en,
        lat: lat,
        lng: lng,
        category: category,
        subtitle: type == 'mtr_exit' ? '港鐵出口' : '',
      ),
      aliases: aliases,
      typePriority: _priorityForType(type),
    );
  }

  for (final s in input.transitStops) {
    final id = (s['id'] ?? '').toString();
    final zh = (s['zh'] ?? '').toString();
    final en = (s['en'] ?? '').toString();
    final lat = (s['lat'] as num?)?.toDouble();
    final lng = (s['lng'] as num?)?.toDouble();
    if (id.isEmpty || (zh.isEmpty && en.isEmpty) || lat == null || lng == null) {
      continue;
    }
    final isMtr = s['isMtr'] == true;
    addPlace(
      TransitPlace(
        id: 'stop_$id',
        nameZh: zh,
        nameEn: en,
        lat: lat,
        lng: lng,
        category: isMtr ? PlaceCategory.mtr : PlaceCategory.busStop,
        subtitle: isMtr ? '港鐵站' : '巴士/渡輪站',
      ),
      typePriority: isMtr ? 60 : 30,
    );
  }

  return out;
}

/// Tie-break priority bonus added to the match-tier score (exact/alias-exact=1000,
/// prefix=700, substring=400, multi-token=250):
/// 1. 60: Transit hubs & major landmarks (`mtr`, `station`, `ferry`, `landmark`)
/// 2. 50: Natural/geographic features (`peak`, `hill`, `island`, `beach`)
/// 3. 40: Major POIs (`mall`, `hospital`, `attraction`, `library`, `sports`, `viewpoint`, `school`)
/// 4. 20: Local venues (`market`, `community`, `park`, `historic`, `worship`)
/// 5. 10: Villages (`village`)
/// 6.  0: Residential estates & broad areas (`estate`, `area`, default)
int _priorityForType(String type) {
  switch (type) {
    case 'mtr':
    case 'station':
    case 'ferry':
    case 'landmark':
      return 60;
    case 'peak':
    case 'hill':
    case 'beach':
    case 'island':
      return 50;
    case 'mall':
    case 'hospital':
    case 'school':
    case 'attraction':
    case 'library':
    case 'sports':
    case 'viewpoint':
      return 40;
    case 'market':
    case 'community':
    case 'park':
    case 'historic':
    case 'worship':
      return 20;
    case 'village':
      return 10;
    case 'estate':
    case 'area':
    default:
      return 0;
  }
}

PlaceCategory _categoryFromType(String type) {
  switch (type) {
    case 'mtr':
    case 'mtr_exit':
      return PlaceCategory.mtr;
    case 'ferry':
    case 'station':
    case 'bus_stop':
      return PlaceCategory.busStop;
    default:
      return PlaceCategory.landmark;
  }
}

/// Offline-first local place search index loaded from `assets/hk_places.json`
/// (via [RemoteDataService]) merged with [TransitDatabase] stops.
class LocalPlaceIndex {
  LocalPlaceIndex._();

  static final LocalPlaceIndex instance = LocalPlaceIndex._();

  static const int supportedSchemaVersion = 1;
  static const String appVersion = '1.0.0';

  List<_IndexedPlace> _entries = const [];
  bool _loaded = false;
  Future<void>? _loading;

  bool get isLoaded => _loaded;
  int get length => _entries.length;

  /// Validates `schemaVersion` and `minAppVersion` of `hk_places.json`.
  static bool validatePayload(
    String raw, {
    String currentAppVersion = appVersion,
  }) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return false;
      final schema = decoded['schemaVersion'];
      if (schema != supportedSchemaVersion) return false;
      final minApp = decoded['minAppVersion']?.toString() ?? '0.0.0';
      if (_compareSemver(currentAppVersion, minApp) < 0) return false;
      return decoded['places'] is List;
    } catch (_) {
      return false;
    }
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

  /// Ensures the local place index is loaded and built in a background isolate.
  Future<void> ensureLoaded({String currentAppVersion = appVersion}) {
    if (_loaded) return Future.value();
    if (_loading != null) return _loading!;
    final future = _doLoad(currentAppVersion: currentAppVersion);
    _loading = future.whenComplete(() {
      if (identical(_loading, future)) {
        _loading = null;
      }
    });
    return _loading!;
  }

  Future<void> _doLoad({String currentAppVersion = appVersion}) async {
    RemoteDataService.instance.registerValidator(
      'hk_places.json',
      (raw) => validatePayload(raw, currentAppVersion: currentAppVersion),
    );
    final raw = await RemoteDataService.instance.loadString(
      'hk_places.json',
      bundledAssetPath: 'assets/hk_places.json',
    );
    final stops = <Map<String, dynamic>>[];
    if (TransitDatabase.instance.isLoaded) {
      for (final s in TransitDatabase.instance.stops) {
        stops.add({
          'id': s.stopId,
          'zh': s.nameZh,
          'en': s.nameEn,
          'lat': s.lat,
          'lng': s.lng,
          'isMtr': s.stopId.startsWith('MTR'),
        });
      }
    }
    final sw = Stopwatch()..start();
    _entries = await compute(
      _buildIndexIsolate,
      _BuildIndexInput(rawJson: raw, transitStops: stops),
    );
    sw.stop();
    ErrorDiagnosticsService.instance.lastIndexBuildMs = sw.elapsedMilliseconds;
    _loaded = true;
  }

  @visibleForTesting
  Future<void> loadFromRawForTest(
    String raw, {
    List<Map<String, dynamic>> transitStops = const [],
  }) async {
    _entries = await compute(
      _buildIndexIsolate,
      _BuildIndexInput(rawJson: raw, transitStops: transitStops),
    );
    _loaded = true;
  }

  @visibleForTesting
  void resetForTest() {
    _entries = const [];
    _loaded = false;
    _loading = null;
  }

  static const Map<String, String> _scToTc = {
    '湾': '灣',
    '铁': '鐵',
    '东': '東',
    '门': '門',
    '区': '區',
    '广': '廣',
    '场': '場',
    '医': '醫',
    '学': '學',
    '机': '機',
    '码': '碼',
    '头': '頭',
    '楼': '樓',
    '馆': '館',
    '园': '園',
    '桥': '橋',
    '龙': '龍',
    '凤': '鳳',
    '黄': '黃',
    '观': '觀',
    '铜': '銅',
    '锣': '鑼',
    '环': '環',
    '坚': '堅',
    '离': '離',
    '岛': '島',
    '长': '長',
    '红': '紅',
    '乐': '樂',
    '云': '雲',
    '钻': '鑽',
    '启': '啟',
    '蓝': '藍',
    '鲤': '鯉',
    '鱼': '魚',
    '华': '華',
    '宝': '寶',
    '调': '調',
    '乌': '烏',
    '马': '馬',
    '恒': '恆',
    '颂': '頌',
    '显': '顯',
    '径': '徑',
    '车': '車',
    '庙': '廟',
    '罗': '羅',
    '联': '聯',
    '祥': '祥',
    '丽': '麗',
    '悦': '悅',
    '丰': '豐',
    '轻': '輕',
    '村': '邨',
  };

  /// Normalizes text: trims, lowercases, converts full-width ASCII/digits/space
  /// to half-width, and maps common Simplified Chinese characters to Traditional.
  static String normalize(String input) {
    final trimmed = input.trim().toLowerCase();
    if (trimmed.isEmpty) return '';
    final sb = StringBuffer();
    for (final rune in trimmed.runes) {
      if (rune == 0x3000) {
        sb.writeCharCode(0x20);
      } else if (rune >= 0xFF01 && rune <= 0xFF5E) {
        sb.writeCharCode(rune - 0xFEE0);
      } else {
        final ch = String.fromCharCode(rune);
        sb.write(_scToTc[ch] ?? ch);
      }
    }
    return sb.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  int _lastScannedCount = 0;

  /// Number of entries scanned during the most recent [search] call.
  int get lastScannedCount => _lastScannedCount;

  /// Estimates in-memory footprint of the index in bytes (UTF-16 string bytes +
  /// ~240 bytes per-entry Dart object & list overhead).
  int estimateMemoryBytes() {
    var bytes = 0;
    for (final e in _entries) {
      bytes += 240;
      bytes += (e.place.id.length +
              e.place.nameZh.length +
              e.place.nameEn.length +
              e.place.subtitle.length +
              e.normZh.length +
              e.normEn.length) *
          2;
      for (final a in e.normAliases) {
        bytes += a.length * 2 + 16;
      }
      for (final t in e.tokens) {
        bytes += t.length * 2 + 16;
      }
    }
    return bytes;
  }

  /// Searches the in-memory index synchronously.
  List<TransitPlace> search(String query, {int maxResults = 12}) {
    final q = normalize(query);
    if (q.isEmpty || _entries.isEmpty) {
      _lastScannedCount = 0;
      return const [];
    }
    final qTokens = q.split(' ').where((t) => t.isNotEmpty).toList();

    var scanned = 0;
    final scored = <({TransitPlace place, int score})>[];
    for (final entry in _entries) {
      scanned++;
      final score = _scoreEntry(entry, q, qTokens);
      if (score > 0) {
        scored.add((place: entry.place, score: score));
      }
    }
    _lastScannedCount = scanned;

    scored.sort((a, b) => b.score.compareTo(a.score));
    if (scored.length > maxResults) {
      return scored.take(maxResults).map((e) => e.place).toList(growable: false);
    }
    return scored.map((e) => e.place).toList(growable: false);
  }

  /// Returns true if [query] has an exact or prefix match in the local index.
  bool hasExactOrPrefixMatch(String query) {
    final q = normalize(query);
    if (q.isEmpty || _entries.isEmpty) return false;
    for (final entry in _entries) {
      for (final c in [entry.normZh, entry.normEn, ...entry.normAliases]) {
        if (c.isNotEmpty && (c == q || c.startsWith(q))) {
          return true;
        }
      }
    }
    return false;
  }

  /// Online search is triggered when local results < 5 OR best local match is
  /// not an exact/prefix match.
  bool shouldQueryOnline(String query, List<TransitPlace> localResults) {
    return localResults.length < 5 || !hasExactOrPrefixMatch(query);
  }

  static int _scoreEntry(_IndexedPlace entry, String q, List<String> qTokens) {
    int best = 0;
    final candidates = [entry.normZh, entry.normEn, ...entry.normAliases];
    for (final c in candidates) {
      if (c.isEmpty) continue;
      if (c == q) {
        best = math.max(best, 1000);
      } else if (c.startsWith(q)) {
        best = math.max(best, 700);
      } else if (c.contains(q)) {
        best = math.max(best, 400);
      }
    }

    if (best == 0 && qTokens.length > 1) {
      final allTokensMatch = qTokens.every(
        (qt) => entry.tokens.any((et) => et.startsWith(qt) || et.contains(qt)),
      );
      if (allTokensMatch) {
        best = 250;
      }
    }

    if (best == 0) return 0;
    return best + entry.typePriority;
  }

  /// Merges [local] and [online] results, deduping online entries that match a
  /// local entry by normalized name within ~50m.
  static List<TransitPlace> mergeResults(
    List<TransitPlace> local,
    List<TransitPlace> online, {
    int maxResults = 12,
  }) {
    final merged = <TransitPlace>[...local];
    for (final o in online) {
      final oZh = normalize(o.nameZh);
      final oEn = normalize(o.nameEn);
      final isDup = merged.any((l) {
        final sameName = (oZh.isNotEmpty && normalize(l.nameZh) == oZh) ||
            (oEn.isNotEmpty && normalize(l.nameEn) == oEn);
        if (!sameName) return false;
        return _haversineMeters(l.lat, l.lng, o.lat, o.lng) <= 50.0;
      });
      if (!isDup) {
        merged.add(o);
      }
      if (merged.length >= maxResults) break;
    }
    return merged;
  }

  static double _haversineMeters(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * math.pi / 180.0;
    final dLng = (lng2 - lng1) * math.pi / 180.0;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180.0) *
            math.cos(lat2 * math.pi / 180.0) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return 2 * r * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }
}
