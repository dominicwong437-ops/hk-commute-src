import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models/transit_models.dart';
import 'error_diagnostics_service.dart';
import 'place_names.dart';
import 'remote_data_service.dart';
import 'transit_database.dart';

/// Coarse result kind used for runtime duplicate collapsing.
enum PlaceResultKind {
  station,
  busStop,
  poi,
  naturalArea,
}

/// Detailed search hit used by both UI suggestion merging and diagnostics.
class PlaceSearchHit {
  const PlaceSearchHit({
    required this.place,
    required this.type,
    required this.source,
    required this.tier,
    required this.score,
    this.collapsedCount = 1,
  });

  final TransitPlace place;
  final String type;
  final String source; // 'local' or 'online'
  final String tier; // 'exact', 'alias-exact', 'prefix', 'substring', 'token', 'online'
  final int score;
  final int collapsedCount;

  String toDiagnosticLine() {
    final countSuffix = collapsedCount > 1 ? ' | x$collapsedCount' : '';
    final subSuffix = place.subtitle.isNotEmpty ? ' | ${place.subtitle}' : '';
    return '${place.nameZh} (${place.nameEn}) | type=$type | src=$source | tier=$tier | score=$score$countSuffix$subSuffix';
  }
}

class _IndexedPlace {
  const _IndexedPlace({
    required this.place,
    required this.placeType,
    required this.normZh,
    required this.normEn,
    required this.normAliases,
    required this.tokens,
    required this.typePriority,
  });

  final TransitPlace place;
  final String placeType;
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
    String placeType = 'landmark',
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
      placeType: placeType,
      normZh: normZh,
      normEn: normEn,
      normAliases: normAliases,
      tokens: tokenSet.toList(growable: false),
      typePriority: typePriority,
    ));
  }

  const islandAliases = <String, List<String>>{
    '東龍洲': ['東龍島'],
    '蒲台': ['蒲台島'],
    '東平洲': ['平洲'],
  };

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
    final rawAliases = (item['aliases'] as List<dynamic>?)
            ?.map((e) => e.toString())
            .toList() ??
        <String>[];
    final extraAliases = islandAliases[zh];
    if (extraAliases != null) {
      rawAliases.addAll(extraAliases);
    }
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
      placeType: type,
      aliases: rawAliases,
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
    final isFerry = s['isFerry'] == true;
    final displayZh = isFerry ? PlaceNames.cleanFerryDisplay(zh) : zh;
    final displayEn = isFerry ? PlaceNames.cleanFerryDisplay(en) : en;
    final stopAliases = <String>[];
    if (zh.contains('|')) {
      stopAliases.add(zh);
      stopAliases.addAll(zh.split('|').map((e) => e.trim()).where((e) => e.isNotEmpty));
    }
    if (en.contains('|')) {
      stopAliases.add(en);
      stopAliases.addAll(en.split('|').map((e) => e.trim()).where((e) => e.isNotEmpty));
    }
    addPlace(
      TransitPlace(
        id: 'stop_$id',
        nameZh: displayZh.isNotEmpty ? displayZh : zh,
        nameEn: displayEn.isNotEmpty ? displayEn : en,
        lat: lat,
        lng: lng,
        category: isMtr ? PlaceCategory.mtr : PlaceCategory.busStop,
        subtitle: isMtr ? '港鐵站' : (isFerry ? '渡輪碼頭' : '巴士/渡輪站'),
      ),
      placeType: isMtr ? 'mtr' : (isFerry ? 'ferry' : 'bus_stop'),
      aliases: stopAliases,
      typePriority: (isMtr || isFerry) ? 60 : 30,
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
    case 'bank':
    case 'post_office':
    case 'police':
    case 'cinema':
    case 'theatre':
      return 20;
    case 'village':
    case 'poi':
      return 10;
    case 'estate':
    case 'area':
    case 'restaurant':
    case 'cafe':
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

  Map<String, int> _bigramDf = const {};

  bool get isLoaded => _loaded;
  int get length => _entries.length;

  void _rebuildBigramDf() {
    final df = <String, int>{};
    for (final e in _entries) {
      if (e.normZh.isEmpty) continue;
      final seen = extractBigrams(e.normZh).toSet();
      for (final bg in seen) {
        df[bg] = (df[bg] ?? 0) + 1;
      }
    }
    _bigramDf = df;
  }

  /// Extracts character bigrams from a normalized string (spaces removed).
  static List<String> extractBigrams(String norm) {
    final compact = norm.replaceAll(' ', '');
    if (compact.isEmpty) return const [];
    if (compact.length < 2) return [compact];
    final out = <String>[];
    for (var i = 0; i < compact.length - 1; i++) {
      out.add(compact.substring(i, i + 2));
    }
    return out;
  }

  /// IDF weight for a character bigram based on local index document frequency.
  double idfForBigram(String bigram) {
    final n = math.max(_entries.length, 1);
    final df = _bigramDf[bigram] ?? 0;
    return math.log((n + 1) / (df + 1)) + 1.0;
  }

  /// Computes IDF-weighted bigram coverage of [query] in [candidateText] and
  /// whether the highest-IDF bigram of [query] is matched.
  ({double coverage, bool matchesTopBigram}) scoreBigramIdf(
    String query,
    String candidateText,
  ) {
    final qNorm = normalize(query);
    final cCompact = normalize(candidateText).replaceAll(' ', '');
    final rawBigrams = extractBigrams(qNorm);
    final leadingBigram = rawBigrams.isNotEmpty ? rawBigrams.first : '';
    final qBigrams = rawBigrams.toSet().toList(growable: false);
    if (qBigrams.isEmpty || cCompact.isEmpty) {
      return (coverage: 0.0, matchesTopBigram: false);
    }
    var totalIdf = 0.0;
    var matchedIdf = 0.0;
    var maxIdf = 0.0;
    final weights = <String, double>{};
    for (final bg in qBigrams) {
      final base = idfForBigram(bg);
      final w = bg == leadingBigram ? base * 2.0 : base;
      weights[bg] = w;
      totalIdf += w;
      if (w > maxIdf) maxIdf = w;
    }
    var matchesTop = false;
    for (final bg in qBigrams) {
      if (cCompact.contains(bg)) {
        final w = weights[bg]!;
        matchedIdf += w;
        if (w >= maxIdf - 1e-6) {
          matchesTop = true;
        }
      }
    }
    final cov = totalIdf > 0 ? matchedIdf / totalIdf : 0.0;
    return (coverage: cov, matchesTopBigram: matchesTop);
  }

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
      final db = TransitDatabase.instance;
      for (final s in db.stops) {
        final routeIndices = db.stopToRoutes[s.idx];
        if (routeIndices != null &&
            routeIndices.isNotEmpty &&
            routeIndices.every(db.isRouteHidden)) {
          continue;
        }
        stops.add({
          'id': s.stopId,
          'zh': s.nameZh,
          'en': s.nameEn,
          'lat': s.lat,
          'lng': s.lng,
          'isMtr': s.stopId.startsWith('MTR'),
          'isFerry': (s.mask & (256 | 512)) != 0,
        });
      }
    }
    final sw = Stopwatch()..start();
    _entries = await compute(
      _buildIndexIsolate,
      _BuildIndexInput(rawJson: raw, transitStops: stops),
    );
    _rebuildBigramDf();
    sw.stop();
    ErrorDiagnosticsService.instance.lastIndexBuildMs = sw.elapsedMilliseconds;
    RemoteDataService.instance.registerValidator(
      'search_denylist.json',
      validateDenylistPayload,
    );
    try {
      final denyRaw = await RemoteDataService.instance.loadString(
        'search_denylist.json',
        bundledAssetPath: 'assets/search_denylist.json',
      );
      loadDenylistFromRaw(denyRaw);
    } catch (_) {}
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
    _rebuildBigramDf();
    _loaded = true;
  }

  @visibleForTesting
  void resetForTest() {
    _entries = const [];
    _bigramDf = const {};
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
    // HK Traditional & common orthographic variants
    '匯': '滙',
    '汇': '滙',
    '臺': '台',
    '裏': '裡',
    '着': '著',
    '綫': '線',
    '线': '線',
    '峯': '峰',
    '衞': '衛',
    '卫': '衛',
    '体': '體',
    '啓': '啟',
    '衆': '眾',
  };

  @visibleForTesting
  static Map<String, String> get scToTcForTest => _scToTc;

  static final Map<int, int> _scToTcCodeUnits = {
    for (final e in _scToTc.entries) e.key.codeUnitAt(0): e.value.codeUnitAt(0),
  };

  /// Normalizes text: trims, lowercases, converts full-width ASCII/digits/space
  /// to half-width, and maps common Simplified Chinese characters to Traditional.
  static String normalize(String input) {
    final len = input.length;
    if (len == 0) return '';

    // Fast path: all ASCII, no uppercase, no non-space whitespace,
    // no leading/trailing/double space.
    var prevSpace = true;
    var fast = true;
    for (var i = 0; i < len; i++) {
      final cu = input.codeUnitAt(i);
      if (cu >= 0x80 || (cu >= 0x41 && cu <= 0x5A) || cu < 0x20 || cu == 0x7F) {
        fast = false;
        break;
      }
      if (cu == 0x20) {
        if (prevSpace) {
          fast = false;
          break;
        }
        prevSpace = true;
      } else {
        prevSpace = false;
      }
    }
    if (fast && !prevSpace) return input;

    final sb = StringBuffer();
    var inSpace = true;
    for (var i = 0; i < len; i++) {
      var cu = input.codeUnitAt(i);
      if (cu == 0x20 || cu == 0x3000 || (cu >= 0x09 && cu <= 0x0D)) {
        if (!inSpace) {
          sb.writeCharCode(0x20);
          inSpace = true;
        }
        continue;
      }
      inSpace = false;
      if (cu >= 0x41 && cu <= 0x5A) {
        sb.writeCharCode(cu + 32);
      } else if (cu >= 0xFF01 && cu <= 0xFF5E) {
        cu -= 0xFEE0;
        if (cu >= 0x41 && cu <= 0x5A) cu += 32;
        sb.writeCharCode(cu);
      } else if (cu >= 0x4E00) {
        sb.writeCharCode(_scToTcCodeUnits[cu] ?? cu);
      } else {
        sb.writeCharCode(cu);
      }
    }
    if (sb.isEmpty) return '';
    final out = sb.toString();
    return inSpace ? out.substring(0, out.length - 1) : out;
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

  /// Coarse match-tier bucket for distance tie-breaking: exact > prefix > other.
  static int matchTierRank(String tier) {
    switch (tier) {
      case 'exact':
      case 'alias-exact':
      case 'online-exact':
        return 3;
      case 'prefix':
      case 'alias-prefix':
      case 'online-prefix':
        return 2;
      default:
        return 1;
    }
  }

  /// Formats distance in meters as 「N 米」 (<1000 m) or 「N.N 公里」 (>=1000 m).
  static String formatResultDistance(double meters) {
    final m = meters.round();
    if (m >= 1000) {
      return '${(m / 1000.0).toStringAsFixed(1)} 公里';
    }
    return '$m 米';
  }

  /// Searches the in-memory index synchronously and returns detailed hits
  /// including type, source, match tier, and final score.
  List<PlaceSearchHit> searchWithDetails(
    String query, {
    int maxResults = 12,
    double? refLat,
    double? refLng,
  }) {
    final q = normalize(query);
    if (q.isEmpty || _entries.isEmpty) {
      _lastScannedCount = 0;
      return const [];
    }
    final qTokens = q.split(' ').where((t) => t.isNotEmpty).toList();

    var scanned = 0;
    final scored = <PlaceSearchHit>[];
    for (final entry in _entries) {
      scanned++;
      final (:score, :tier) = _scoreEntryWithTier(entry, q, qTokens);
      if (score > 0) {
        scored.add(PlaceSearchHit(
          place: entry.place,
          type: entry.placeType,
          source: 'local',
          tier: tier,
          score: score,
        ));
      }
    }
    _lastScannedCount = scanned;

    if (refLat != null && refLng != null) {
      scored.sort((a, b) {
        final tierCmp = matchTierRank(b.tier).compareTo(matchTierRank(a.tier));
        if (tierCmp != 0) return tierCmp;
        final da = _haversineMeters(refLat, refLng, a.place.lat, a.place.lng);
        final db = _haversineMeters(refLat, refLng, b.place.lat, b.place.lng);
        final distCmp = da.compareTo(db);
        if (distCmp != 0) return distCmp;
        return b.score.compareTo(a.score);
      });
    } else {
      scored.sort((a, b) => b.score.compareTo(a.score));
    }
    if (scored.length > maxResults) {
      return scored.take(maxResults).toList(growable: false);
    }
    return scored;
  }

  /// Searches the in-memory index synchronously.
  List<TransitPlace> search(String query, {int maxResults = 12}) {
    return searchWithDetails(query, maxResults: maxResults)
        .map((h) => h.place)
        .toList(growable: false);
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

  static ({int score, String tier}) _scoreEntryWithTier(
    _IndexedPlace entry,
    String q,
    List<String> qTokens,
  ) {
    int best = 0;
    String tier = 'none';

    void checkCandidate(String c, {required bool isAlias}) {
      if (c.isEmpty) return;
      if (c == q) {
        if (1000 > best) {
          best = 1000;
          tier = isAlias ? 'alias-exact' : 'exact';
        }
      } else if (c.startsWith(q)) {
        if (700 > best) {
          best = 700;
          tier = isAlias ? 'alias-prefix' : 'prefix';
        }
      } else if (c.contains(q)) {
        if (400 > best) {
          best = 400;
          tier = isAlias ? 'alias-substring' : 'substring';
        }
      }
    }

    checkCandidate(entry.normZh, isAlias: false);
    checkCandidate(entry.normEn, isAlias: false);
    for (final a in entry.normAliases) {
      checkCandidate(a, isAlias: true);
    }

    if (best == 0 && qTokens.length > 1) {
      final allTokensMatch = qTokens.every(
        (qt) => entry.tokens.any((et) => et.startsWith(qt) || et.contains(qt)),
      );
      if (allTokensMatch) {
        best = 250;
        tier = 'token';
      }
    }

    if (best == 0) return (score: 0, tier: 'none');
    return (score: best + entry.typePriority, tier: tier);
  }

  /// Returns a short Traditional Chinese chip label for [type].
  static String labelForType(String type, PlaceCategory fallback) {
    switch (type) {
      case 'hospital':
        return '醫院';
      case 'school':
        return '學校';
      case 'mall':
        return '商場';
      case 'peak':
      case 'hill':
        return '山峰';
      case 'park':
        return '公園';
      case 'attraction':
      case 'viewpoint':
      case 'historic':
        return '景點';
      case 'beach':
        return '沙灘';
      case 'island':
        return '島嶼';
      case 'area':
      case 'village':
        return '地區';
      case 'estate':
        return '屋苑';
      case 'library':
        return '圖書館';
      case 'sports':
        return '運動場';
      case 'market':
        return '街市';
      case 'community':
      case 'worship':
        return '社區';
      case 'bank':
        return '銀行';
      case 'post_office':
        return '郵局';
      case 'police':
        return '警署';
      case 'cinema':
        return '戲院';
      case 'theatre':
        return '劇院';
      case 'restaurant':
        return '餐廳';
      case 'cafe':
        return '咖啡店';
      case 'poi':
        return '地點';
      case 'mtr':
      case 'station':
        return '港鐵站';
      case 'ferry':
        return '渡輪';
      case 'bus_stop':
        return '巴士站';
      case 'mtr_exit':
        return '港鐵出口';
      case 'landmark':
        return '地標';
      case 'online':
        return '地政總署';
      default:
        return fallback.label;
    }
  }

  /// Classifies a hit into one of the 4 coarse kinds used for deduplication.
  static PlaceResultKind kindForHit(PlaceSearchHit hit) {
    switch (hit.type) {
      case 'mtr':
      case 'ferry':
      case 'lrt':
      case 'station':
        return PlaceResultKind.station;
      case 'bus_stop':
        return PlaceResultKind.busStop;
      case 'peak':
      case 'hill':
      case 'beach':
      case 'island':
      case 'village':
      case 'area':
        return PlaceResultKind.naturalArea;
      default:
        if (hit.place.category == PlaceCategory.busStop ||
            hit.place.category == PlaceCategory.minibusStop) {
          return PlaceResultKind.busStop;
        }
        if (hit.place.category == PlaceCategory.mtr) {
          return PlaceResultKind.station;
        }
        return PlaceResultKind.poi;
    }
  }

  static double _collapseRadiusMeters(PlaceResultKind kind) {
    switch (kind) {
      case PlaceResultKind.poi:
        return 500.0;
      case PlaceResultKind.busStop:
        return 400.0;
      case PlaceResultKind.naturalArea:
        return 2000.0;
      case PlaceResultKind.station:
        return 300.0;
    }
  }

  /// Finds the nearest MTR/station or area name in the local index for runtime
  /// disambiguation of same-name chain branches (e.g. "近 中環").
  String? nearestAnchorName(double lat, double lng) {
    String? bestName;
    var bestDist = 5000.0; // cap at 5 km
    for (final e in _entries) {
      final isAnchor = e.placeType == 'mtr' ||
          e.placeType == 'station' ||
          e.placeType == 'area';
      if (!isAnchor || e.place.nameZh.isEmpty) continue;
      final d = _haversineMeters(lat, lng, e.place.lat, e.place.lng);
      if (d < bestDist) {
        bestDist = d;
        bestName = e.place.nameZh;
      }
    }
    return bestName;
  }

  static String _formatApproxDistance(double meters) {
    if (meters < 1000) {
      final rounded = ((meters / 50).round() * 50).clamp(50, 950);
      return '約 $rounded 米';
    }
    return '約 ${(meters / 1000).toStringAsFixed(1)} 公里';
  }

  /// Merges [local] (already ranked by [searchWithDetails]) and [online]
  /// results, preserving local exact/alias-exact matches above online
  /// non-exact results, collapsing same-name + same-kind duplicates within
  /// each kind's radius (POI 500m, bus stop 400m, natural/area 2km, station 300m),
  /// capping same-name chain branches at [maxPerNameKind] (default 3), and
  /// adding a runtime disambiguating subtitle ("近 <station/area> · 約 X.X 公里").
  ///
  /// Bus stop note: `RoutePlanner.planRoutes` searches nearby stops by `(lat, lng)`
  /// within `searchRadiusMeters` rather than by `stopId`, so picking the bus stop
  /// nearest to the cluster centroid safely covers all bays in the cluster.
  static const List<String> _defaultNoisePatterns = [
    '已登記的wifi',
    'wifi 熱點',
    'wi-fi 熱點',
    'wifi熱點',
    'wi-fi.hk',
    'registered wifi',
    'wifi access point',
    'wi-fi access point',
  ];

  static List<String> _denylistPatterns = _defaultNoisePatterns;
  static List<String> _denylistPrefixPatterns = const ['已登記的', 'registered'];

  /// Validates `search_denylist.json`: must be a JSON object with `patterns`
  /// as a non-empty list of non-empty strings (max 500 entries).
  static bool validateDenylistPayload(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return false;
      final pats = decoded['patterns'];
      if (pats is! List || pats.isEmpty || pats.length > 500) return false;
      for (final p in pats) {
        if (p is! String || p.trim().isEmpty) return false;
      }
      final prefs = decoded['prefixPatterns'];
      if (prefs != null) {
        if (prefs is! List || prefs.length > 500) return false;
        for (final p in prefs) {
          if (p is! String || p.trim().isEmpty) return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Parses and applies a validated `search_denylist.json` payload.
  static void loadDenylistFromRaw(String raw) {
    if (!validateDenylistPayload(raw)) return;
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    _denylistPatterns = (decoded['patterns'] as List<dynamic>)
        .map((e) => e.toString().trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final prefs = decoded['prefixPatterns'] as List<dynamic>?;
    _denylistPrefixPatterns = prefs == null
        ? const []
        : prefs
            .map((e) => e.toString().trim().toLowerCase())
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
  }

  /// Drops non-place online results matching `search_denylist.json` unless
  /// [query] itself contains the matched pattern.
  static List<TransitPlace> filterOnlinePlaces(
    List<TransitPlace> online,
    String? query,
  ) {
    if (query != null) {
      ErrorDiagnosticsService.instance.beginFilteredOnlineSearch(query);
    }
    final qLower = (query ?? '').trim().toLowerCase();
    final qNoHyphen = qLower.replaceAll('-', '');
    return online.where((o) {
      final zh = o.nameZh.toLowerCase();
      final en = o.nameEn.toLowerCase();
      final zhPrefix = _beforeColon(zh);
      final enPrefix = _beforeColon(en);

      final matchedPatterns = <String>[];
      for (final pat in _denylistPatterns) {
        if (zh.contains(pat) || en.contains(pat)) {
          matchedPatterns.add(pat);
        }
      }
      for (final pat in _denylistPrefixPatterns) {
        if ((zhPrefix.isNotEmpty && zhPrefix.contains(pat)) ||
            (enPrefix.isNotEmpty && enPrefix.contains(pat))) {
          matchedPatterns.add(pat);
        }
      }
      if (matchedPatterns.isEmpty) return true;
      if (qLower.isNotEmpty) {
        for (final pat in matchedPatterns) {
          if (qLower.contains(pat) ||
              qNoHyphen.contains(pat.replaceAll('-', ''))) {
            return true;
          }
        }
      }
      ErrorDiagnosticsService.instance.recordFilteredOnline(
        o.nameZh.isNotEmpty ? o.nameZh : o.nameEn,
        matchedPatterns.first,
        query: query,
      );
      return false;
    }).toList(growable: false);
  }

  static String _beforeColon(String text) {
    final idxHalf = text.indexOf(':');
    final idxFull = text.indexOf('：');
    int idx = -1;
    if (idxHalf >= 0 && idxFull >= 0) {
      idx = idxHalf < idxFull ? idxHalf : idxFull;
    } else {
      idx = idxHalf >= 0 ? idxHalf : idxFull;
    }
    return idx > 0 ? text.substring(0, idx) : '';
  }

  static List<PlaceSearchHit> mergeAndRankHits(
    List<PlaceSearchHit> local,
    List<TransitPlace> online, {
    String? query,
    double? refLat,
    double? refLng,
    int maxResults = 10,
    int maxPerNameKind = 3,
  }) {
    final filteredOnline = filterOnlinePlaces(online, query);
    final qNorm = query != null ? normalize(query) : '';
    final scoredOnline = <PlaceSearchHit>[];
    for (final o in filteredOnline) {
      int score = 0;
      String tier = 'online';
      if (qNorm.isNotEmpty) {
        final oZh = normalize(o.nameZh);
        final oEn = normalize(o.nameEn);
        if (oZh == qNorm || oEn == qNorm) {
          score = 1000;
          tier = 'online-exact';
        } else if (oZh.startsWith(qNorm) || oEn.startsWith(qNorm)) {
          score = 700;
          tier = 'online-prefix';
        } else if (oZh.contains(qNorm) || oEn.contains(qNorm)) {
          score = 400;
          tier = 'online-substring';
        } else {
          final idf = instance.scoreBigramIdf(qNorm, '${o.nameZh} ${o.nameEn}');
          if (idf.coverage >= 0.5 && idf.matchesTopBigram) {
            score = 200 + (idf.coverage * 180).round();
            tier = 'online-idf';
          } else if (idf.matchesTopBigram) {
            score = 120 + (idf.coverage * 80).round();
            tier = 'online-top-bigram';
          } else {
            score = 10 + (idf.coverage * 50).round();
            tier = 'online-weak';
          }
        }
      }
      scoredOnline.add(PlaceSearchHit(
        place: o,
        type: 'online',
        source: 'online',
        tier: tier,
        score: score,
      ));
    }

    final all = <PlaceSearchHit>[...local, ...scoredOnline];
    all.sort((a, b) {
      if (refLat != null && refLng != null) {
        final tierCmp = matchTierRank(b.tier).compareTo(matchTierRank(a.tier));
        if (tierCmp != 0) return tierCmp;
        final da = _haversineMeters(refLat, refLng, a.place.lat, a.place.lng);
        final db = _haversineMeters(refLat, refLng, b.place.lat, b.place.lng);
        final distCmp = da.compareTo(db);
        if (distCmp != 0) return distCmp;
      }
      final cmp = b.score.compareTo(a.score);
      if (cmp != 0) return cmp;
      if (a.source == 'local' && b.source != 'local') return -1;
      if (b.source == 'local' && a.source != 'local') return 1;
      return 0;
    });

    final groups = <({
      String keyName,
      PlaceResultKind kind,
      List<PlaceSearchHit> members,
    })>[];

    for (final hit in all) {
      final normZh = normalize(hit.place.nameZh);
      final keyName = normZh.isNotEmpty ? normZh : normalize(hit.place.nameEn);
      final kind = kindForHit(hit);
      final radius = _collapseRadiusMeters(kind);

      var matched = false;
      for (final g in groups) {
        if (g.kind != kind || g.keyName != keyName || keyName.isEmpty) {
          continue;
        }
        final within = g.members.any(
          (m) =>
              _haversineMeters(
                m.place.lat,
                m.place.lng,
                hit.place.lat,
                hit.place.lng,
              ) <=
              radius,
        );
        if (within) {
          g.members.add(hit);
          matched = true;
          break;
        }
      }
      if (!matched) {
        groups.add((keyName: keyName, kind: kind, members: [hit]));
      }
    }

    final collapsed = <PlaceSearchHit>[];
    final countByNameKind = <String, int>{};
    for (final g in groups) {
      final nkKey = '${g.keyName}|${g.kind.name}';
      final existingCount = countByNameKind[nkKey] ?? 0;
      if (g.keyName.isNotEmpty && existingCount >= maxPerNameKind) {
        continue;
      }
      countByNameKind[nkKey] = existingCount + 1;

      final members = g.members;
      PlaceSearchHit rep = members.first;

      if (g.kind == PlaceResultKind.busStop && members.length > 1) {
        var sumLat = 0.0;
        var sumLng = 0.0;
        for (final m in members) {
          sumLat += m.place.lat;
          sumLng += m.place.lng;
        }
        final cLat = sumLat / members.length;
        final cLng = sumLng / members.length;
        var bestDist = double.infinity;
        for (final m in members) {
          final d = _haversineMeters(m.place.lat, m.place.lng, cLat, cLng);
          if (d < bestDist) {
            bestDist = d;
            rep = m;
          }
        }
      }

      // Preserve highest score/tier from members.first and carry non-empty nameEn if needed.
      final bestHead = members.first;
      var repPlace = rep.place;
      if (repPlace.nameEn.isEmpty) {
        for (final m in members) {
          if (m.place.nameEn.isNotEmpty) {
            repPlace = TransitPlace(
              id: repPlace.id,
              nameZh: repPlace.nameZh,
              nameEn: m.place.nameEn,
              lat: repPlace.lat,
              lng: repPlace.lng,
              category: repPlace.category,
              subtitle: repPlace.subtitle,
            );
            break;
          }
        }
      }

      collapsed.add(PlaceSearchHit(
        place: repPlace,
        type: bestHead.type,
        source: bestHead.source,
        tier: bestHead.tier,
        score: bestHead.score,
        collapsedCount: members.length,
      ));
      if (collapsed.length >= maxResults) break;
    }

    // Disambiguate same-name chain branches (count > 1 for same (name, kind))
    // with "近 <nearest MTR/area>" and optional distance from refLat/refLng.
    final result = <PlaceSearchHit>[];
    for (final h in collapsed) {
      final normZh = normalize(h.place.nameZh);
      final keyName = normZh.isNotEmpty ? normZh : normalize(h.place.nameEn);
      final nkKey = '$keyName|${kindForHit(h).name}';
      if ((countByNameKind[nkKey] ?? 0) > 1) {
        final parts = <String>[];
        final anchor = instance.nearestAnchorName(h.place.lat, h.place.lng);
        if (anchor != null && anchor.isNotEmpty) {
          parts.add('近 $anchor');
        }
        if (refLat != null && refLng != null) {
          final dist = _haversineMeters(refLat, refLng, h.place.lat, h.place.lng);
          parts.add(_formatApproxDistance(dist));
        }
        if (parts.isNotEmpty) {
          final disambig = parts.join(' · ');
          final newSub = h.place.subtitle.isNotEmpty &&
                  !h.place.subtitle.contains(disambig)
              ? '${h.place.subtitle} · $disambig'
              : disambig;
          result.add(PlaceSearchHit(
            place: TransitPlace(
              id: h.place.id,
              nameZh: h.place.nameZh,
              nameEn: h.place.nameEn,
              lat: h.place.lat,
              lng: h.place.lng,
              category: h.place.category,
              subtitle: newSub,
            ),
            type: h.type,
            source: h.source,
            tier: h.tier,
            score: h.score,
            collapsedCount: h.collapsedCount,
          ));
          continue;
        }
      }
      result.add(h);
    }

    if (refLat != null && refLng != null) {
      result.sort((a, b) {
        final tierCmp = matchTierRank(b.tier).compareTo(matchTierRank(a.tier));
        if (tierCmp != 0) return tierCmp;
        final da = _haversineMeters(refLat, refLng, a.place.lat, a.place.lng);
        final db = _haversineMeters(refLat, refLng, b.place.lat, b.place.lng);
        final distCmp = da.compareTo(db);
        if (distCmp != 0) return distCmp;
        final cmp = b.score.compareTo(a.score);
        if (cmp != 0) return cmp;
        if (a.source == 'local' && b.source != 'local') return -1;
        if (b.source == 'local' && a.source != 'local') return 1;
        return 0;
      });
    }

    return result;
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

  static double distanceMeters(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) =>
      _haversineMeters(lat1, lng1, lat2, lng2);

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
