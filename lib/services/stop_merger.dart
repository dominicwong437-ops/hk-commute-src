import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart' show rootBundle;

import '../data/hk_landmarks.dart';
import '../models/transit_models.dart';
import 'hot_update_service.dart';
import 'transit_database.dart';

/// A merged group of nearby stops displayed as a single map marker / card.
///
/// Display-layer grouping only: preserves all original [DbStop] members,
/// their `stopId`s, saved favorites, and route bindings.
class StopCluster {
  final double lat;
  final double lng;
  final List<DbStop> stops;
  final double minDistM;

  const StopCluster({
    required this.lat,
    required this.lng,
    required this.stops,
    required this.minDistM,
  });

  /// Representative stop (closest member) used for origin/destination/favorites,
  /// preserving its original `stopId` so existing saved favorites never break.
  DbStop get representativeStop => stops.first;

  /// Combined operator mask across all merged member stops.
  int get combinedMask {
    int m = 0;
    for (final s in stops) {
      m |= s.mask;
    }
    return m;
  }

  /// Human-readable combined operator list across all merged stops.
  String get operatorSummary {
    final m = combinedMask;
    final parts = <String>[];
    if ((m & 4) != 0) parts.add('港鐵');
    if ((m & 32) != 0) parts.add('輕鐵');
    if ((m & 1) != 0) parts.add('九巴');
    if ((m & 2) != 0) parts.add('城巴');
    if ((m & 8) != 0) parts.add('龍運');
    if ((m & 64) != 0) parts.add('港鐵巴士');
    if ((m & 128) != 0) parts.add('大嶼山巴士');
    if ((m & 16) != 0) parts.add('專線小巴');
    if ((m & 256) != 0) parts.add('天星小輪');
    if ((m & 512) != 0) parts.add('渡輪');
    return parts.join(' / ');
  }

  /// Whether any member stop in this cluster is an MTR station.
  bool get hasMtr => stops.any((s) => s.isMtr);

  /// Number of distinct boardable routes across all member stops in this cluster,
  /// excluding arrival-only terminus routes (`boardableAt`) and deduplicating
  /// variants (`TransitDatabase.dedupeRouteItems`).
  int boardableRouteCount(
    TransitDatabase db, {
    Set<TransportMode>? enabledModes,
  }) {
    if (enabledModes != null && enabledModes.isEmpty) return 0;
    final candidates = <(DbRoute, DbStop)>[];
    for (final st in stops) {
      if (st.idx < 0 || st.idx >= db.stopToRoutes.length) continue;
      for (final rIdx in db.stopToRoutes[st.idx]) {
        if (db.isRouteHidden(rIdx)) continue;
        final r = db.routes[rIdx];
        if (enabledModes != null &&
            enabledModes.isNotEmpty &&
            !isTransitModeEnabled(enabledModes, r.mode)) {
          continue;
        }
        if (!r.boardableAt(st.idx)) continue;
        candidates.add((r, st));
      }
    }
    if (candidates.isEmpty) return 0;
    return db
        .groupPostBoardingEntries<(DbRoute, DbStop)>(
          candidates,
          (e) => e.$1,
          (e) => e.$2,
        )
        .length;
  }

  /// Importance score used for zoom-tiered map density filtering and ranking.
  ///
  /// Score = distinct boardable routes + 10 if any member stop is MTR.
  int importance(
    TransitDatabase db, {
    Set<TransportMode>? enabledModes,
  }) {
    final routes = boardableRouteCount(db, enabledModes: enabledModes);
    return routes + (hasMtr ? 10 : 0);
  }
}

/// Result of normalizeStopName() including extracted distinguishing markers.
class NormalizedStopName {
  final String raw;
  final String baseName;
  final Set<String> markers;
  final bool isHubOrTerminus;

  const NormalizedStopName({
    required this.raw,
    required this.baseName,
    required this.markers,
    required this.isHubOrTerminus,
  });
}

enum StopMergeTier {
  /// Tier A: auto-merged (exact normalized name + within distance cap, or override merge).
  tierAAutoMerge,

  /// Tier B: candidate only (NOT auto-merged; emitted to offline candidate report).
  tierBCandidate,

  /// Tier C: not merged.
  tierCNoMerge,
}

class StopPairEvaluation {
  final StopMergeTier tier;
  final double distanceM;
  final String matchedRule;
  final List<String> evidences;

  const StopPairEvaluation({
    required this.tier,
    required this.distanceM,
    required this.matchedRule,
    this.evidences = const [],
  });
}

/// Manual override rules loaded from `assets/stop_merge_overrides.json`.
/// Format: `{"merge": [["idA", "idB"]], "never": [["idA", "idB"]]}`
class StopMergeOverrides {
  final Set<String> _mergePairs;
  final Set<String> _neverPairs;

  const StopMergeOverrides._({
    required Set<String> mergePairs,
    required Set<String> neverPairs,
  })  : _mergePairs = mergePairs,
        _neverPairs = neverPairs;

  static const StopMergeOverrides empty = StopMergeOverrides._(
    mergePairs: <String>{},
    neverPairs: <String>{},
  );

  static String _pairKey(String a, String b) {
    final x = a.trim();
    final y = b.trim();
    return x.compareTo(y) <= 0 ? '$x|$y' : '$y|$x';
  }

  bool isNever(String idA, String idB) =>
      idA.isNotEmpty && idB.isNotEmpty && _neverPairs.contains(_pairKey(idA, idB));

  bool isForceMerge(String idA, String idB) =>
      idA.isNotEmpty &&
      idB.isNotEmpty &&
      !isNever(idA, idB) &&
      _mergePairs.contains(_pairKey(idA, idB));

  /// Parses JSON string safely; returns [StopMergeOverrides.empty] on any error.
  static StopMergeOverrides tryParse(String? rawJson) {
    if (rawJson == null || rawJson.trim().isEmpty) {
      return empty;
    }
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map) return empty;
      final mergeSet = <String>{};
      final neverSet = <String>{};

      void collectPairs(Object? listObj, Set<String> target) {
        if (listObj is! List) return;
        for (final entry in listObj) {
          if (entry is List && entry.length >= 2) {
            final ids = entry
                .map((e) => e?.toString().trim() ?? '')
                .where((s) => s.isNotEmpty)
                .toList();
            for (int i = 0; i < ids.length; i++) {
              for (int j = i + 1; j < ids.length; j++) {
                if (ids[i] != ids[j]) {
                  target.add(_pairKey(ids[i], ids[j]));
                }
              }
            }
          }
        }
      }

      collectPairs(decoded['merge'], mergeSet);
      collectPairs(decoded['never'], neverSet);
      return StopMergeOverrides._(
        mergePairs: mergeSet,
        neverPairs: neverSet,
      );
    } catch (_) {
      return empty;
    }
  }
}

/// Centralized distance & similarity constants for stop merging.
class StopMergeConfig {
  StopMergeConfig._();

  static const String overridesAssetPath = 'assets/stop_merge_overrides.json';

  /// Tier A distance limits (meters).
  static const double tierASameOpRegularMaxM = 60.0;
  static const double tierASameOpHubMaxM = 100.0;
  static const double tierADiffOpRegularMaxM = 40.0;
  static const double tierADiffOpHubMaxM = 70.0;

  /// Tier B candidate distance & similarity thresholds.
  static const double tierBCandidateMaxM = 50.0;
  static const double tierBMinSimilarity = 0.85;

  /// Hard safety gates (all tiers & overrides).
  static const double hardMaxPairDistM = 120.0;
  static const double maxClusterDiameterM = 120.0;

  /// Evidence proximity radii for Tier B candidate verification.
  static const double landmarkProximityMaxM = 100.0;
  static const double mtrExitProximityMaxM = 60.0;

  /// Maximum map markers shown on NearbyMapScreen (applied AFTER merging).
  static const int defaultMaxMapClusters = 26;
}

/// Conservative stop merger and candidate evaluator.
///
/// Principle: Better to leave stops unmerged than to falsely merge distinct stops.
class StopMerger {
  StopMerger._();

  static StopMergeOverrides _loadedOverrides = StopMergeOverrides.empty;
  static bool _overridesInitialized = false;

  static StopMergeOverrides get loadedOverrides => _loadedOverrides;

  /// Loads `assets/stop_merge_overrides.json` once; falls back to empty on error.
  static Future<StopMergeOverrides> ensureOverridesLoaded({
    String assetPath = StopMergeConfig.overridesAssetPath,
  }) async {
    if (_overridesInitialized && assetPath == StopMergeConfig.overridesAssetPath) {
      return _loadedOverrides;
    }
    try {
      final raw = await rootBundle.loadString(assetPath);
      final parsed = StopMergeOverrides.tryParse(raw);
      if (assetPath == StopMergeConfig.overridesAssetPath) {
        _loadedOverrides = parsed;
        _overridesInitialized = true;
      }
      return parsed;
    } catch (_) {
      if (assetPath == StopMergeConfig.overridesAssetPath) {
        _loadedOverrides = StopMergeOverrides.empty;
        _overridesInitialized = true;
      }
      return StopMergeOverrides.empty;
    }
  }

  /// Replaces in-memory overrides (useful for unit tests).
  static void setOverridesForTesting(StopMergeOverrides? overrides) {
    _loadedOverrides = overrides ?? StopMergeOverrides.empty;
    _overridesInitialized = overrides != null;
  }

  /// Common Simplified-to-Traditional character map for HK transit stop names.
  /// Intentionally NEVER maps distinct HK characters like `邨` vs `村` or `涌` vs `冲`.
  static const Map<String, String> _simpToTradChar = {
    '车': '車',
    '站': '站',
    '总': '總',
    '铁': '鐵',
    '线': '綫',
    '線': '綫',
    '东': '東',
    '西': '西',
    '南': '南',
    '北': '北',
    '湾': '灣',
    '龙': '龍',
    '门': '門',
    '马': '馬',
    '场': '場',
    '广': '廣',
    '汇': '匯',
    '处': '處',
    '号': '號',
    '馆': '館',
    '园': '園',
    '医': '醫',
    '院': '院',
    '学': '學',
    '校': '校',
    '庙': '廟',
    '桥': '橋',
    '厦': '廈',
    '楼': '樓',
    '阁': '閣',
    '围': '圍',
    '岭': '嶺',
    '岗': '崗',
    '头': '頭',
    '顶': '頂',
    '运': '運',
    '输': '輸',
    '转': '轉',
    '隧': '隧',
    '道': '道',
    '亚': '亞',
    '弥': '彌',
    '钦': '欽',
    '红': '紅',
    '磡': '磡',
    '蓝': '藍',
    '绿': '綠',
    '黄': '黃',
    '钻': '鑽',
    '观': '觀',
    '将军': '將軍',
    '将': '將',
    '军': '軍',
    '葵': '葵',
    '荃': '荃',
    '铜': '銅',
    '锣': '鑼',
    '鲗': '鰂',
    '鱼': '魚',
    '筲': '筲',
    '箕': '箕',
    '柴': '柴',
    '坚': '堅',
    '尼': '尼',
    '数码': '數碼',
    '数': '數',
    '码': '碼',
    '启': '啟',
    '啟': '啟',
    '啓': '啟',
    '凤': '鳳',
    '慈': '慈',
    '云': '雲',
    '乐': '樂',
    '富': '富',
    '泽': '澤',
    '丽': '麗',
    '荔': '荔',
    '华': '華',
    '兴': '興',
    '庆': '慶',
    '应': '應',
    '宝': '寶',
    '达': '達',
    '顺': '順',
    '宁': '寧',
    '安': '安',
    '康': '康',
    '健': '健',
    '妇': '婦',
    '儿': '兒',
    '童': '童',
  };

  /// Conservative synonym phrases (safe lexical equivalents only).
  /// Never equates `邨` and `村`!
  static const List<(String, String)> _synonymReplacements = [
    ('港鐵站', '站'),
    ('鐵路站', '站'),
    ('巴士總站', '總站'),
    ('小巴總站', '總站'),
    ('公共小巴總站', '總站'),
    ('專綫小巴總站', '總站'),
    ('專線小巴總站', '總站'),
    ('公共交通交匯處', '公共運輸交匯處'),
  ];

  /// Parenthetical operational / platform / direction noise to strip from base name.
  /// (Direction/platform markers inside parentheses are first captured into [NormalizedStopName.markers]
  /// if they represent explicit bound/bay markers like 東行/西行/1號月台.)
  static final RegExp _operationalParenRe = RegExp(
    r'\(\s*(?:往|向|去|方向|只供|上客|落客|上落客|落客站|上客站|總站|巴士總站|月台|站位|stop|platform|to\s)[^()]*\)',
    caseSensitive: false,
  );

  /// Bound markers (e.g. 東行, 西行, 南行, 北行, 東行綫, 西行線).
  static final RegExp _boundMarkerRe = RegExp(
    r'(東行|西行|南行|北行)(?:綫|線)?',
  );

  /// Numbered bay / gate / platform / house markers (e.g. 1號, 2號, 五十六號, 第1月台).
  static final RegExp _numberMarkerRe = RegExp(
    r'(?:門牌\s*)?([0-9一二三四五六七八九十百]+[A-Za-zＡ-Ｚａ-ｚ]?\s*號(?:月台|站位|閘口|停車灣)?)',
  );

  /// Explicit cardinal/direction suffixes in parentheses like `(東)`, `(西)`, `(南)`, `(北)`, `(上)`, `(下)`.
  static final RegExp _cardinalParenMarkerRe = RegExp(
    r'\(\s*([東西南北上下中])\s*\)',
  );

  /// Analyzes and normalizes a raw stop name: converts full-width/simplified
  /// characters, extracts distinguishing markers (`1號`/`2號`, `東行`/`西行`,
  /// `(東)`/`(西)`), strips operational parentheses such as `(往...)`/`(落客)`,
  /// collapses whitespace/punctuation, and applies safe synonym mappings.
  static NormalizedStopName analyzeStopName(String raw) {
    // 1. Half-width ASCII & parentheses + Simplified->Traditional char mapping + lowercase
    final buf = StringBuffer();
    for (int i = 0; i < raw.length; i++) {
      final code = raw.codeUnitAt(i);
      String ch;
      if (code == 0x3000) {
        ch = ' ';
      } else if (code == 0xFF08) {
        ch = '(';
      } else if (code == 0xFF09) {
        ch = ')';
      } else if (code >= 0xFF01 && code <= 0xFF5E) {
        ch = String.fromCharCode(code - 0xFEE0);
      } else {
        ch = raw[i];
      }
      ch = _simpToTradChar[ch] ?? ch;
      buf.write(ch);
    }
    var s = buf.toString().toLowerCase();

    // 2. Detect whether this stop is a Terminus / Transport Interchange / BBI Hub
    final isHubOrTerminus = s.contains('總站') ||
        s.contains('交匯處') ||
        s.contains('轉車站');

    // 3. Extract distinguishing markers (區別標記):
    //    - Bound markers: 東行 / 西行 / 南行 / 北行
    //    - Number markers: 1號 / 2號 / N號...
    //    - Cardinal parenthetical qualifiers: (東) / (西) / (南) / (北) / (上) / (下)
    final markers = <String>{};
    for (final m in _boundMarkerRe.allMatches(s)) {
      final dir = m.group(1);
      if (dir != null && dir.isNotEmpty) {
        markers.add('bound:$dir');
      }
    }
    for (final m in _numberMarkerRe.allMatches(s)) {
      final numToken = m.group(1)?.replaceAll(RegExp(r'\s+'), '');
      if (numToken != null && numToken.isNotEmpty) {
        markers.add('num:$numToken');
      }
    }
    for (final m in _cardinalParenMarkerRe.allMatches(s)) {
      final card = m.group(1);
      if (card != null && card.isNotEmpty) {
        markers.add('card:$card');
      }
    }

    // 4. Strip operational/direction parentheses such as (往...), (上客), (落客), (只供落客)
    s = s.replaceAll(_operationalParenRe, '');
    // Also strip bound parentheses like (東行) / (西行線) after capturing them as markers
    s = s.replaceAll(
      RegExp(r'\(\s*(?:東行|西行|南行|北行)(?:綫|線)?\s*\)'),
      '',
    );

    // 5. Collapse whitespace and punctuation
    s = s.replaceAll(RegExp(r'[\s,，、·\-－/／]+'), '');

    // 6. Apply safe synonym replacements:
    //    Specifically: "沙田市中心巴士總站" and "沙田市中心總站" both normalize to "沙田市中心總站",
    //    while "沙田市中心" remains "沙田市中心" and "沙田市中心公共運輸交匯處" remains "沙田市中心公共運輸交匯處".
    for (final pair in _synonymReplacements) {
      s = s.replaceAll(pair.$1, pair.$2);
    }

    return NormalizedStopName(
      raw: raw,
      baseName: s,
      markers: markers,
      isHubOrTerminus: isHubOrTerminus,
    );
  }

  /// Step 1: Returns the normalized canonical stop name string.
  /// If distinguishing markers exist, they remain represented in the canonical
  /// comparison via [analyzeStopName].
  static String normalizeStopName(String raw) =>
      analyzeStopName(raw).baseName;

  /// Checks whether two stops belong to the same operator (overlapping operator bitmask).
  static bool isSameOperator(DbStop a, DbStop b) => (a.mask & b.mask) != 0;

  /// Checks whether two sets of distinguishing markers conflict.
  /// Any difference in distinguishing markers (`1號` vs `2號`, `東行` vs `西行`,
  /// `(東)` vs `(西)`, or one having a marker while the other has a different or no marker)
  /// blocks merging.
  static bool hasConflictingMarkers(
    NormalizedStopName a,
    NormalizedStopName b,
  ) {
    if (a.markers.isEmpty && b.markers.isEmpty) return false;
    if (a.markers.length != b.markers.length) return true;
    return !a.markers.containsAll(b.markers);
  }

  /// Tier A distance limit based on operator match and hub/terminus classification.
  static double tierAMaxDistanceM({
    required bool sameOp,
    required bool isHubOrTerminus,
  }) {
    if (sameOp) {
      return isHubOrTerminus
          ? StopMergeConfig.tierASameOpHubMaxM
          : StopMergeConfig.tierASameOpRegularMaxM;
    } else {
      return isHubOrTerminus
          ? StopMergeConfig.tierADiffOpHubMaxM
          : StopMergeConfig.tierADiffOpRegularMaxM;
    }
  }

  /// Strips trailing hub/terminus suffixes ONLY for Tier B candidate comparison
  /// (e.g. comparing "沙田市中心" vs "沙田市中心總站" or "沙田市中心公共運輸交匯處").
  static String stripTerminusSuffixForCandidate(String normBase) {
    var s = normBase;
    for (final suffix in const [
      '公共運輸交匯處',
      '公共交通交匯處',
      '運輸交匯處',
      '交通交匯處',
      '巴士總站',
      '小巴總站',
      '總站',
    ]) {
      if (s.endsWith(suffix) && s.length > suffix.length) {
        s = s.substring(0, s.length - suffix.length);
        break;
      }
    }
    return s;
  }

  /// Computes character-level normalized Levenshtein similarity in `[0.0, 1.0]`:
  /// `1.0 - editDistance(a, b) / max(a.length, b.length)`.
  ///
  /// Returns `0.0` if either string is empty, or if the two names differ only
  /// between the easily confused characters `邨` (public estate) and `村` (village).
  static double nameSimilarity(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0.0;
    if (a == b) return 1.0;
    // Hard guard: never fuzzy-match `邨` and `村`
    if ((a.contains('邨') && b.contains('村') && !a.contains('村') && !b.contains('邨')) ||
        (a.contains('村') && b.contains('邨') && !a.contains('邨') && !b.contains('村'))) {
      if (a.replaceAll('邨', '村') == b.replaceAll('邨', '村')) {
        return 0.0;
      }
    }
    final m = a.length;
    final n = b.length;
    final dp = List<int>.generate(n + 1, (j) => j);
    for (int i = 1; i <= m; i++) {
      int prev = dp[0];
      dp[0] = i;
      for (int j = 1; j <= n; j++) {
        final temp = dp[j];
        final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
        dp[j] = min(
          min(dp[j] + 1, dp[j - 1] + 1),
          prev + cost,
        );
        prev = temp;
      }
    }
    final maxLen = max(m, n);
    return (maxLen - dp[n]) / maxLen;
  }

  /// Collects Tier B corroborating evidences (佐證) between two stops.
  static List<String> collectTierBEvidences(
    DbStop a,
    DbStop b, {
    NormalizedStopName? normA,
    NormalizedStopName? normB,
    TransitDatabase? db,
    List<HkLandmark>? landmarks,
    Map<String, List<OfficialMtrExit>>? mtrExits,
  }) {
    final na = normA ?? analyzeStopName(a.nameZh);
    final nb = normB ?? analyzeStopName(b.nameZh);
    final evidences = <String>[];

    // Evidence 1: Shared route number (e.g. joint route or same route served at both stops)
    final transitDb = db ?? (TransitDatabase.instance.isLoaded ? TransitDatabase.instance : null);
    Set<String> routesA = const {};
    Set<String> routesB = const {};
    bool aIsOriginOrDest = false;
    bool bIsOriginOrDest = false;

    if (transitDb != null) {
      if (a.idx >= 0 && a.idx < transitDb.stopToRoutes.length) {
        final setA = <String>{};
        for (final rIdx in transitDb.stopToRoutes[a.idx]) {
          if (transitDb.isRouteHidden(rIdx)) continue;
          final r = transitDb.routes[rIdx];
          setA.add(r.routeNo);
          if (r.stopIndices.isNotEmpty &&
              (r.stopIndices.first == a.idx || r.stopIndices.last == a.idx)) {
            aIsOriginOrDest = true;
          }
        }
        routesA = setA;
      }
      if (b.idx >= 0 && b.idx < transitDb.stopToRoutes.length) {
        final setB = <String>{};
        for (final rIdx in transitDb.stopToRoutes[b.idx]) {
          if (transitDb.isRouteHidden(rIdx)) continue;
          final r = transitDb.routes[rIdx];
          setB.add(r.routeNo);
          if (r.stopIndices.isNotEmpty &&
              (r.stopIndices.first == b.idx || r.stopIndices.last == b.idx)) {
            bIsOriginOrDest = true;
          }
        }
        routesB = setB;
      }
    }

    final sharedRoutes = routesA.intersection(routesB);
    if (sharedRoutes.isNotEmpty) {
      final preview = (sharedRoutes.toList()..sort()).take(3).join('/');
      evidences.add('相同路線($preview)');
    }

    // Evidence 2: Both are terminus / origin-destination stop types, or share the same stripped terminus base
    final strippedA = stripTerminusSuffixForCandidate(na.baseName);
    final strippedB = stripTerminusSuffixForCandidate(nb.baseName);
    if ((na.isHubOrTerminus && nb.isHubOrTerminus) ||
        (aIsOriginOrDest && bIsOriginOrDest) ||
        (strippedA.isNotEmpty &&
            strippedA == strippedB &&
            (na.isHubOrTerminus || nb.isHubOrTerminus))) {
      evidences.add('總站／起迄站類型');
    }

    // Evidence 3: Both fall within the same landmark radius in hk_landmarks.json
    final lmList = landmarks ?? HotUpdateService.instance.activeLandmarks;
    for (final lm in lmList) {
      final da = TransitDatabase.distanceMeters(a.lat, a.lng, lm.lat, lm.lng);
      if (da <= StopMergeConfig.landmarkProximityMaxM) {
        final dbDist = TransitDatabase.distanceMeters(b.lat, b.lng, lm.lat, lm.lng);
        if (dbDist <= StopMergeConfig.landmarkProximityMaxM) {
          evidences.add('同地標(${lm.nameZh})');
          break;
        }
      }
    }

    // Evidence 4: Both close to the same official MTR exit in mtr_exits_official.json
    final exitsMap = mtrExits ?? HotUpdateService.instance.activeMtrExits;
    outerExitLoop:
    for (final entry in exitsMap.entries) {
      for (final ex in entry.value) {
        final da = TransitDatabase.distanceMeters(a.lat, a.lng, ex.lat, ex.lng);
        if (da <= StopMergeConfig.mtrExitProximityMaxM) {
          final dbDist =
              TransitDatabase.distanceMeters(b.lat, b.lng, ex.lat, ex.lng);
          if (dbDist <= StopMergeConfig.mtrExitProximityMaxM) {
            evidences.add('同港鐵出口(${entry.key}-${ex.code})');
            break outerExitLoop;
          }
        }
      }
    }

    return evidences;
  }

  /// Evaluates a pair of stops into Tier A (auto-merge), Tier B (candidate only),
  /// or Tier C (no merge), enforcing all Step 3 safety gates.
  static StopPairEvaluation evaluatePair(
    DbStop a,
    DbStop b, {
    StopMergeOverrides? overrides,
    TransitDatabase? db,
    List<HkLandmark>? landmarks,
    Map<String, List<OfficialMtrExit>>? mtrExits,
    NormalizedStopName? normA,
    NormalizedStopName? normB,
    bool collectEvidence = true,
  }) {
    final activeOverrides = overrides ?? _loadedOverrides;
    final distM = TransitDatabase.distanceMeters(a.lat, a.lng, b.lat, b.lng);

    // Safety Gate 1: overrides.never takes precedence over ALL rules
    if (activeOverrides.isNever(a.stopId, b.stopId)) {
      return StopPairEvaluation(
        tier: StopMergeTier.tierCNoMerge,
        distanceM: distM,
        matchedRule: 'override:never',
      );
    }

    // Safety Gate 2: hard 120m pairwise distance cap (applies to all tiers & overrides)
    if (distM > StopMergeConfig.hardMaxPairDistM) {
      return StopPairEvaluation(
        tier: StopMergeTier.tierCNoMerge,
        distanceM: distM,
        matchedRule: 'gate:distance>120m',
      );
    }

    final na = normA ?? analyzeStopName(a.nameZh);
    final nb = normB ?? analyzeStopName(b.nameZh);

    // Safety Gate 3: conflicting distinguishing markers (1號 vs 2號, 東行 vs 西行, (東) vs (西))
    if (hasConflictingMarkers(na, nb)) {
      return StopPairEvaluation(
        tier: StopMergeTier.tierCNoMerge,
        distanceM: distM,
        matchedRule: 'gate:marker_conflict',
      );
    }

    // Override merge: takes precedence over Tier B (still subject to <= 120m and never gates above)
    if (activeOverrides.isForceMerge(a.stopId, b.stopId)) {
      return StopPairEvaluation(
        tier: StopMergeTier.tierAAutoMerge,
        distanceM: distM,
        matchedRule: 'override:merge',
      );
    }

    if (na.baseName.isEmpty || nb.baseName.isEmpty) {
      return StopPairEvaluation(
        tier: StopMergeTier.tierCNoMerge,
        distanceM: distM,
        matchedRule: 'empty_name',
      );
    }

    // Tier A: Identical normalized baseName + within Tier A distance threshold
    if (na.baseName == nb.baseName) {
      final sameOp = isSameOperator(a, b);
      final isHub = na.isHubOrTerminus || nb.isHubOrTerminus;
      final maxA = tierAMaxDistanceM(sameOp: sameOp, isHubOrTerminus: isHub);
      if (distM <= maxA) {
        final rule =
            'A:${sameOp ? "同公司" : "不同公司"}_${isHub ? "總站交匯處" : "一般"}(<=${maxA.round()}m)';
        return StopPairEvaluation(
          tier: StopMergeTier.tierAAutoMerge,
          distanceM: distM,
          matchedRule: rule,
        );
      }
      return StopPairEvaluation(
        tier: StopMergeTier.tierCNoMerge,
        distanceM: distM,
        matchedRule: 'C:同名超距(>${maxA.round()}m)',
      );
    }

    // Tier B Candidate (only evaluated when collectEvidence is true, e.g. candidate reports):
    // One normalized name contains the other (e.g. "沙田市中心" vs "沙田市中心總站")
    // OR similarity >= 0.85, + distance <= 50m, + >= 1 corroborating evidence.
    if (collectEvidence && distM <= StopMergeConfig.tierBCandidateMaxM) {
      // Never consider `邨` vs `村` as containment/similarity candidate
      final estateVillageConflict =
          (na.baseName.contains('邨') && nb.baseName.contains('村')) ||
              (na.baseName.contains('村') && nb.baseName.contains('邨'));
      if (!estateVillageConflict) {
        final minLen = min(na.baseName.length, nb.baseName.length);
        final isContainment = minLen >= 2 &&
            (na.baseName.contains(nb.baseName) ||
                nb.baseName.contains(na.baseName));
        final sim = nameSimilarity(na.baseName, nb.baseName);
        if (isContainment || sim >= StopMergeConfig.tierBMinSimilarity) {
          final evidences = collectTierBEvidences(
            a,
            b,
            normA: na,
            normB: nb,
            db: db,
            landmarks: landmarks,
            mtrExits: mtrExits,
          );
          if (evidences.isNotEmpty) {
            final reason = isContainment
                ? 'B:包含關係'
                : 'B:相似度(${sim.toStringAsFixed(2)})';
            return StopPairEvaluation(
              tier: StopMergeTier.tierBCandidate,
              distanceM: distM,
              matchedRule: reason,
              evidences: evidences,
            );
          }
        }
      }
    }

    return StopPairEvaluation(
      tier: StopMergeTier.tierCNoMerge,
      distanceM: distM,
      matchedRule: 'C:不合併',
    );
  }

  /// Convenience boolean check for whether two stops auto-merge (Tier A or override merge).
  /// Skips Tier B evidence collection since auto-merge only considers Tier A and overrides.
  static bool canAutoMerge(
    DbStop a,
    DbStop b, {
    StopMergeOverrides? overrides,
    NormalizedStopName? normA,
    NormalizedStopName? normB,
  }) {
    return evaluatePair(
          a,
          b,
          overrides: overrides,
          normA: normA,
          normB: normB,
          collectEvidence: false,
        ).tier ==
        StopMergeTier.tierAAutoMerge;
  }

  /// Builds merged [StopCluster]s from `(DbStop, distanceFromSearchCenterM)` pairs.
  ///
  /// Uses a ~150m spatial hash grid so each seed only inspects stops in its 3×3
  /// neighborhood instead of O(n²) all-pairs scanning, while enforcing pairwise
  /// complete-linkage safety gates (diameter <= 120m).
  static List<StopCluster> buildClusters(
    List<(DbStop, double)> stopsWithDist, {
    int? maxClusters = StopMergeConfig.defaultMaxMapClusters,
    StopMergeOverrides? overrides,
  }) {
    if (stopsWithDist.isEmpty) return const [];

    final activeOverrides = overrides ?? _loadedOverrides;
    final sorted = List<(DbStop, double)>.of(stopsWithDist)
      ..sort((a, b) => a.$2.compareTo(b.$2));
    final norms =
        sorted.map((e) => analyzeStopName(e.$1.nameZh)).toList(growable: false);

    // ~150m spatial grid at Hong Kong latitude (~22.3°N)
    const double cellLatDeg = 0.00135; // ~150m
    const double cellLngDeg = 0.00146; // ~150m
    final grid = <(int, int), List<int>>{};
    final cellOf = List<(int, int)>.generate(sorted.length, (idx) {
      final st = sorted[idx].$1;
      final cell = (
        (st.lat / cellLatDeg).floor(),
        (st.lng / cellLngDeg).floor(),
      );
      (grid[cell] ??= []).add(idx);
      return cell;
    }, growable: false);

    final used = <int>{};
    final clusters = <StopCluster>[];

    for (int i = 0; i < sorted.length; i++) {
      if (used.contains(i)) continue;
      final seed = sorted[i].$1;
      final seedDist = sorted[i].$2;
      final members = <DbStop>[seed];
      final memberIndices = <int>[i];
      double minDist = seedDist;
      used.add(i);

      final (cx, cy) = cellOf[i];
      final neighborIndices = <int>[];
      for (int dx = -1; dx <= 1; dx++) {
        for (int dy = -1; dy <= 1; dy++) {
          final bucket = grid[(cx + dx, cy + dy)];
          if (bucket == null) continue;
          for (final j in bucket) {
            if (j > i && !used.contains(j)) {
              neighborIndices.add(j);
            }
          }
        }
      }
      neighborIndices.sort();

      for (final j in neighborIndices) {
        if (used.contains(j)) continue;
        final cand = sorted[j].$1;

        // Must be eligible to auto-merge with the seed (or any existing member via override)
        bool eligibleWithSeed = canAutoMerge(
          seed,
          cand,
          overrides: activeOverrides,
          normA: norms[i],
          normB: norms[j],
        );
        if (!eligibleWithSeed) {
          for (int k = 0; k < members.length; k++) {
            final m = members[k];
            if (activeOverrides.isForceMerge(m.stopId, cand.stopId) &&
                canAutoMerge(
                  m,
                  cand,
                  overrides: activeOverrides,
                  normA: norms[memberIndices[k]],
                  normB: norms[j],
                )) {
              eligibleWithSeed = true;
              break;
            }
          }
        }
        if (!eligibleWithSeed) continue;

        // Enforce pairwise safety gates against ALL existing members in the cluster:
        // - No never override with any member
        // - No conflicting markers with any member
        // - Pairwise distance between cand and EVERY member <= 120m (diameter cap <= 120m)
        bool violatesClusterGate = false;
        for (int k = 0; k < members.length; k++) {
          final existing = members[k];
          final existingNorm = norms[memberIndices[k]];
          if (activeOverrides.isNever(existing.stopId, cand.stopId)) {
            violatesClusterGate = true;
            break;
          }
          if (hasConflictingMarkers(existingNorm, norms[j])) {
            violatesClusterGate = true;
            break;
          }
          final pairDist = TransitDatabase.distanceMeters(
            existing.lat,
            existing.lng,
            cand.lat,
            cand.lng,
          );
          if (pairDist > StopMergeConfig.maxClusterDiameterM) {
            violatesClusterGate = true;
            break;
          }
          // If merging via Tier A (not force-merge override), require pairwise distance
          // to every member to also satisfy that pair's Tier A threshold so A-B-C chains
          // never drift beyond the pairwise Tier A rule.
          if (!activeOverrides.isForceMerge(existing.stopId, cand.stopId) &&
              !activeOverrides.isForceMerge(seed.stopId, cand.stopId)) {
            final sameOp = isSameOperator(existing, cand);
            final isHub =
                existingNorm.isHubOrTerminus || norms[j].isHubOrTerminus;
            final maxPairA =
                tierAMaxDistanceM(sameOp: sameOp, isHubOrTerminus: isHub);
            if (pairDist > maxPairA) {
              violatesClusterGate = true;
              break;
            }
          }
        }
        if (violatesClusterGate) continue;

        members.add(cand);
        memberIndices.add(j);
        if (sorted[j].$2 < minDist) {
          minDist = sorted[j].$2;
        }
        used.add(j);
      }

      double avgLat = 0;
      double avgLng = 0;
      for (final m in members) {
        avgLat += m.lat;
        avgLng += m.lng;
      }
      clusters.add(
        StopCluster(
          lat: avgLat / members.length,
          lng: avgLng / members.length,
          stops: members,
          minDistM: minDist,
        ),
      );
    }

    clusters.sort((a, b) => a.minDistM.compareTo(b.minDistM));
    if (maxClusters != null && clusters.length > maxClusters) {
      return clusters.sublist(0, maxClusters);
    }
    return clusters;
  }
}
