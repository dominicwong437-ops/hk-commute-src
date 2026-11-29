import '../models/transit_models.dart';
import '../services/hot_update_service.dart';

class HkLandmark {
  final String id;
  final String nameZh;
  final String nameEn;
  final String district;
  final String districtEn;
  final String tag; // 商場 / 醫院 / 大學 / 景點 / 交通樞紐 / 口岸 / 文娛 / 屋苑 / 商業
  final double lat;
  final double lng;
  final List<String> aliases;

  const HkLandmark({
    required this.id,
    required this.nameZh,
    required this.nameEn,
    required this.district,
    this.districtEn = '',
    required this.tag,
    required this.lat,
    required this.lng,
    this.aliases = const [],
  });

  TransitPlace toTransitPlace() => TransitPlace(
        id: 'lm-$id',
        nameZh: nameZh,
        nameEn: nameEn,
        lat: lat,
        lng: lng,
        category: PlaceCategory.landmark,
        subtitle: '香港地標 ($tag) · $district · $nameEn',
      );
}

/// Normalize text for resilient English & Chinese search (lowercase, strip punctuation)
String normalizeSearchText(String s) {
  return s
      .toLowerCase()
      .replaceAll(RegExp(r"[\-\.\,\'’\(\)\[\]/&+]"), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Common Hong Kong English district/landmark shorthand expansions
const Map<String, String> kHkEnglishShorthands = {
  'tst': 'tsim sha tsui',
  'cwb': 'causeway bay',
  'mk': 'mong kok',
  'ssp': 'sham shui po',
  'tko': 'tseung kwan o',
  'kt': 'kwun tong',
  'tm': 'tuen mun',
  'yl': 'yuen long',
  'tsw': 'tin shui wai',
  'tw': 'tsuen wan',
  'st': 'sha tin',
  'mos': 'ma on shan',
  'klb': 'kowloon bay',
  'klt': 'kowloon tong',
  'wts': 'wong tai sin',
  'ymt': 'yau ma tei',
  'wc': 'wan chai',
  'sw': 'sheung wan',
  'np': 'north point',
  'qb': 'quarry bay',
  'cw': 'chai wan',
  'ss': 'sheung shui',
  'fl': 'fanling',
  'tp': 'tai po',
  'ty': 'tsing yi',
  'tc': 'tung chung',
  'sk': 'sai kung',
};

int _levenshtein(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  final prev = List<int>.generate(b.length + 1, (i) => i);
  final curr = List<int>.filled(b.length + 1, 0);
  for (int i = 0; i < a.length; i++) {
    curr[0] = i + 1;
    for (int j = 0; j < b.length; j++) {
      final cost = a.codeUnitAt(i) == b.codeUnitAt(j) ? 0 : 1;
      final del = prev[j + 1] + 1;
      final ins = curr[j] + 1;
      final sub = prev[j] + cost;
      curr[j + 1] = del < ins ? (del < sub ? del : sub) : (ins < sub ? ins : sub);
    }
    for (int j = 0; j <= b.length; j++) {
      prev[j] = curr[j];
    }
  }
  return prev[b.length];
}

/// Search curated HK landmarks loaded from `assets/hk_landmarks.json` (via [HotUpdateService]).
List<TransitPlace> searchHkLandmarks(String query, {int limit = 30}) {
  final landmarks = HotUpdateService.instance.activeLandmarks;
  final raw = query.trim();
  if (raw.isEmpty) {
    return landmarks.take(limit).map((l) => l.toTransitPlace()).toList();
  }

  final normQ = normalizeSearchText(raw);
  final expandedQ = kHkEnglishShorthands[normQ] ?? normQ;
  final compactQ = expandedQ.replaceAll(' ', '');
  final tokens = expandedQ.split(' ').where((t) => t.isNotEmpty).toList();

  final scored = <(HkLandmark, int)>[];
  for (final l in landmarks) {
    final zh = normalizeSearchText(l.nameZh);
    final en = normalizeSearchText(l.nameEn);
    final dist = normalizeSearchText('${l.district} ${l.districtEn}');
    final tag = normalizeSearchText(l.tag);
    final aliasesNorm = l.aliases.map(normalizeSearchText).toList();
    final combined = '$zh $en $dist $tag ${aliasesNorm.join(" ")}';
    final combinedCompact = combined.replaceAll(' ', '');

    int score = 0;
    if (zh == normQ ||
        en == expandedQ ||
        aliasesNorm.any((a) => a == normQ || a == expandedQ)) {
      score = 260;
    } else if (zh.startsWith(normQ) ||
        en.startsWith(expandedQ) ||
        en.replaceAll(' ', '').startsWith(compactQ)) {
      score = 180;
    } else if (zh.contains(normQ) ||
        en.contains(expandedQ) ||
        aliasesNorm.any((a) => a.contains(normQ) || a.contains(expandedQ))) {
      score = 130;
    } else if (compactQ.length >= 3 && combinedCompact.contains(compactQ)) {
      score = 115;
    } else if (tokens.length > 1 && tokens.every((t) => combined.contains(t))) {
      score = 105;
    } else if (dist.contains(expandedQ) || tag.contains(normQ)) {
      score = 65;
    } else if (compactQ.length >= 2) {
      final candidates = <String>[
        zh.split(' ').first,
        ...aliasesNorm,
      ];
      int bestDist = 99;
      for (final c in candidates) {
        if (c.isEmpty) continue;
        final d = _levenshtein(compactQ, c);
        if (d < bestDist) bestDist = d;
      }
      final maxAllowed = compactQ.length >= 4 ? 2 : 1;
      if (bestDist <= maxAllowed) {
        score = 60 - bestDist * 15;
      }
    }

    if (score > 0) scored.add((l, score));
  }
  scored.sort((a, b) => b.$2.compareTo(a.$2));
  return scored.take(limit).map((e) => e.$1.toTransitPlace()).toList();
}
