import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../models/transit_models.dart';
import 'hot_update_service.dart';
import 'remote_data_service.dart';
import 'transit_database.dart';

Map<String, dynamic> _decodeCompressedBbi(Uint8List bytes) {
  final decompressed = gzip.decode(bytes);
  return jsonDecode(utf8.decode(decompressed)) as Map<String, dynamic>;
}

enum BbiDiscountMode {
  fixedDiscount,   // 0: 減 $X
  freeLeg2,        // 1: 免費
  combinedFareCap, // 2: 兩程合共 $T
  payHigherLeg,    // 3: 搭兩程俾一程 / 較平一程免費
  fixedLeg2Fare,   // 4: 付 $Y
  rebate,          // 5: 回贈 $R (正數為港鐵出閘扣減；大欖隧道回贈會將金額直接回贈至卡內)
  minOfHigherOrFixedDiscount, // 6: 大老山隧道「兩程較高者」與「總和減 $4.2」取較低者
}

enum BbiStackingProvider {
  kmbLwb, // 先扣轉乘優惠，再套用「兩蚊兩折」
  mtr,    // 先計「兩蚊兩折」，再扣轉乘優惠
}

class OfficialBbiRule {
  final String leg1DestNorm;
  final String leg2Route;
  final String leg2DestNorm;
  final BbiDiscountMode mode;
  final double amount;
  final int timeLimitMinutes;
  final int maxInterchangeCount;
  final String xchangeLocation; // Empty = any connecting stop
  final String rawRemarkTc;

  const OfficialBbiRule({
    required this.leg1DestNorm,
    required this.leg2Route,
    required this.leg2DestNorm,
    required this.mode,
    required this.amount,
    required this.timeLimitMinutes,
    required this.maxInterchangeCount,
    required this.xchangeLocation,
    required this.rawRemarkTc,
  });
}

class _HubConfig {
  final String id;
  final String nameTc;
  final bool closedInterchangeArea;
  final bool sameRouteAllowedOverride;
  final Set<String> excludedRoutes;
  /// groupId -> set of individual route numbers
  final Map<String, Set<String>> groups;
  /// routeNo -> set of groupIds containing it
  final Map<String, Set<String>> routeToGroups;
  /// routeNo -> canonical slash-family token (only for slash-joined families like "69M/69P")
  final Map<String, String> routeToSlashFamily;
  /// directionKey -> raw list of rule maps from JSON
  final Map<String, List<Map<String, dynamic>>> directionRules;

  _HubConfig({
    required this.id,
    required this.nameTc,
    required this.closedInterchangeArea,
    required this.sameRouteAllowedOverride,
    required this.excludedRoutes,
    required this.groups,
    required this.routeToGroups,
    required this.routeToSlashFamily,
    required this.directionRules,
  });

  bool isSameSlashFamily(String r1, String r2) {
    final f1 = routeToSlashFamily[r1];
    if (f1 == null) return false;
    return f1 == routeToSlashFamily[r2];
  }

  bool routeInGroups(String routeNo, List<dynamic>? groupList) {
    if (groupList == null) return false;
    final rg = routeToGroups[routeNo];
    if (rg == null) return false;
    for (final g in groupList) {
      if (rg.contains(g.toString())) return true;
    }
    return false;
  }

  bool routeInList(String routeNo, List<dynamic>? routes) {
    if (routes == null) return false;
    for (final r in routes) {
      if (r.toString() == routeNo) return true;
    }
    return false;
  }

  bool containsRoute(String routeNo) => routeToGroups.containsKey(routeNo);
}

enum BbiRuleSource {
  none,
  kmbHubMatrix,
  officialKmb,
  hkBusWiki,
  mtrCrossOperator,
}

class BbiEvaluationResult {
  final double originalAdultFare;
  final double discountedAdultFare;
  final BbiDiscountMode? appliedMode;
  final double appliedValue;
  final BbiStackingProvider provider;
  final BbiRuleSource source;
  final bool adultOnly;
  final String? description;
  final int? timeLimitMinutes;
  final int? maxInterchangeCount;
  /// Exact child leg-2 net amount (can be negative for cashback rebate, e.g. -0.5 / -1.9)
  final double? exactChildLeg2Amount;
  /// True when leg-2 credits cashback onto card (total can be lower than leg 1 alone)
  final bool isCashbackRebate;
  /// Optional non-adult Octopus discount amount when adult rate differs (e.g. specified MTR<->GMB routes)
  final double? concessionAppliedValue;

  const BbiEvaluationResult({
    required this.originalAdultFare,
    required this.discountedAdultFare,
    this.appliedMode,
    this.appliedValue = 0.0,
    this.provider = BbiStackingProvider.kmbLwb,
    this.source = BbiRuleSource.none,
    this.adultOnly = false,
    this.description,
    this.timeLimitMinutes,
    this.maxInterchangeCount,
    this.exactChildLeg2Amount,
    this.isCashbackRebate = false,
    this.concessionAppliedValue,
  });

  double get originalFare => originalAdultFare;
  double get discountedFare => discountedAdultFare;
  double get discountAmount => double.parse(
        (originalAdultFare - discountedAdultFare)
            .clamp(0.0, originalAdultFare)
            .toStringAsFixed(1),
      );
  bool get hasDiscount => discountedAdultFare < originalAdultFare - 0.05;
}

/// Structured Hong Kong Bus Wiki (hkbus.fandom.com) BBI rule covering Citybus,
/// Cross-Harbour Tunnels, Tseung Kwan O / Aberdeen / Queen Mary / Lantau Link /
/// TMCLKL hubs, Long Win Bus, KMB<->Tram, KMB<->AMS GMB, and Citybus<->MTR.
class WikiBbiRule {
  /// 0=ANY_BUS, 1=KMB, 2=CTB, 3=LWB, 4=TRAM, 5=GMB, 6=MTR
  final int leg1Op;
  final String leg1DestNorm;
  final int leg2Op;
  final String leg2Route;
  final String leg2DestNorm;
  final BbiDiscountMode mode;
  final double amount;
  final int timeLimitMinutes;
  final String xchangeLocation;
  final String dirHint;

  const WikiBbiRule({
    required this.leg1Op,
    required this.leg1DestNorm,
    required this.leg2Op,
    required this.leg2Route,
    required this.leg2DestNorm,
    required this.mode,
    required this.amount,
    required this.timeLimitMinutes,
    required this.xchangeLocation,
    required this.dirHint,
  });
}

/// User-facing BBI transfer record for RouteDetailScreen (可轉乘路線 · 第二程車資 · 轉車站)
class RouteBbiDisplayItem {
  final String partnerRouteNo;
  final TransportMode? partnerMode;
  final String partnerDest;
  final String leg2FareLabel;
  final String interchangeLocation;
  final int timeLimitMinutes;
  final String sourceLabel;
  final int? partnerRouteIdx;
  final int sortRank; // 0=free, 1=pay-higher/rebate, 2=fixed/discount

  const RouteBbiDisplayItem({
    required this.partnerRouteNo,
    required this.partnerMode,
    required this.partnerDest,
    required this.leg2FareLabel,
    required this.interchangeLocation,
    required this.timeLimitMinutes,
    required this.sourceLabel,
    this.partnerRouteIdx,
    this.sortRank = 2,
  });
}

/// Official Hong Kong Public Transport BBI Rule Engine powered by:
/// 1. Schema 2026.1 Major KMB Interchange Hub Matrices (Tai Lam Tunnel, Tuen Mun Road,
///    Shing Mun Tunnels, Tsing Sha Highway, Tate's Cairn Tunnel)
/// 2. Official KMB BBI_routeF1.js + BBI_routeB1.js (106,777 rules across 760 routes)
/// 3. Hong Kong Bus Wiki (hkbus.fandom.com) BBI database (15,780 rules across 538 routes:
///    Citybus, Cross-Harbour Tunnels, TKO/Aberdeen/Queen Mary/Lantau Link/TMCLKL hubs,
///    KMB<->Tram, KMB<->AMS GMB, Citybus<->MTR)
/// 4. Cross-operator Octopus schemes & Official April 3, 2026 「兩蚊兩折」 stacking calculator
class BbiRuleEngine {
  BbiRuleEngine._();
  static final BbiRuleEngine instance = BbiRuleEngine._();

  static double _lrtMtrFreeCap = 5.4;
  static Set<String> _nlbTcFeeders = const {'37M', '38', '38X', '39M', '37H', '37'};
  static Set<String> _nlbSouthLantau = const {'1', '2', '3M', '4', '11', '11A', '21', '23', '34', '36', 'B6', 'A35'};
  static double _nlbDiscount = 1.0;
  static int _mtrBusTimeLimit = 60;
  static int _lrtTimeLimit = 30;
  static int _nlbTimeLimit = 90;
  static int _hubsTimeLimit = 150;
  static int _leg2WaitMtr = 3;
  static int _leg2WaitGmb = 5;
  static int _leg2WaitBusLrt = 6;

  static double get lrtMtrFreeCap => _lrtMtrFreeCap;
  static int get mtrBusTimeLimit => _mtrBusTimeLimit;
  static int get lrtTimeLimit => _lrtTimeLimit;
  static int get nlbTimeLimit => _nlbTimeLimit;
  static int get hubsTimeLimit => _hubsTimeLimit;
  static int get leg2WaitMtr => _leg2WaitMtr;
  static int get leg2WaitGmb => _leg2WaitGmb;
  static int get leg2WaitBusLrt => _leg2WaitBusLrt;

  bool _loaded = false;
  bool get isLoaded => _loaded;

  /// leg1RouteNo -> list of official KMB/LWB BBI rules
  final Map<String, List<OfficialBbiRule>> _rulesByLeg1 = {};
  /// leg1RouteNo -> list of Hong Kong Bus Wiki BBI rules (Citybus, Hubs, Cross-op)
  final Map<String, List<WikiBbiRule>> _wikiRulesByLeg1 = {};
  /// interchange_id -> parsed Schema 2026.1 hub matrix
  final Map<String, _HubConfig> _hubs = {};
  int totalLoadedRules = 0;
  int totalLoadedWikiRules = 0;
  int get totalLoadedHubs => _hubs.length;

  static double _round1(double v) => double.parse(v.toStringAsFixed(1));

  static String normDest(String s) =>
      s.replaceAll(RegExp(r'[\s\(\)（）\-－/／]'), '').trim();

  Future<void>? _loadingFuture;

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    if (_loadingFuture != null) return _loadingFuture!;
    _loadingFuture = _doLoad().catchError((Object e) {
      debugPrint('BbiRuleEngine failed to load assets: $e');
      _loadingFuture = null;
    });
    return _loadingFuture!;
  }

  Future<void> _doLoad() async {
    await Future.wait([
      _loadBbiRulesConfig(),
      _loadOfficialKmbBin(),
      _loadHubs(),
      _loadHkBusWikiBin(),
    ]);
    HotUpdateService.instance.addHubsListener(_onHubsChanged);
    _loaded = true;
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _loadingFuture = null;
    _lrtMtrFreeCap = 5.4;
  }

  Future<void> _loadBbiRulesConfig() async {
    try {
      final raw = await RemoteDataService.instance.loadString(
        'bbi_rules_config.json',
        bundledAssetPath: 'assets/bbi_rules_config.json',
      );
      loadConfigFromJsonString(raw);
    } catch (_) {
      // Fallback to compile-time defaults if asset is missing.
    }
  }

  static void loadConfigFromJsonString(String raw) {
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final rules = json['rules'] as Map<String, dynamic>? ?? const {};
    final lrtCap = rules['lrtMtrFreeCap'] as Map<String, dynamic>?;
    if (lrtCap != null && lrtCap['value'] is num) {
      _lrtMtrFreeCap = (lrtCap['value'] as num).toDouble();
    }
    final nlb = rules['nlbFeeder'] as Map<String, dynamic>?;
    if (nlb != null) {
      if (nlb['tcFeeders'] is List) {
        _nlbTcFeeders = (nlb['tcFeeders'] as List).map((e) => e.toString()).toSet();
      }
      if (nlb['southLantau'] is List) {
        _nlbSouthLantau = (nlb['southLantau'] as List).map((e) => e.toString()).toSet();
      }
      if (nlb['discount'] is num) {
        _nlbDiscount = (nlb['discount'] as num).toDouble();
      }
    }
    final tl = rules['timeLimitsMinutes'] as Map<String, dynamic>?;
    if (tl != null) {
      if (tl['mtrBus'] is num) _mtrBusTimeLimit = (tl['mtrBus'] as num).toInt();
      if (tl['lrt'] is num) _lrtTimeLimit = (tl['lrt'] as num).toInt();
      if (tl['nlb'] is num) _nlbTimeLimit = (tl['nlb'] as num).toInt();
      if (tl['hubs'] is num) _hubsTimeLimit = (tl['hubs'] as num).toInt();
    }
    final lw = rules['leg2WaitMinutes'] as Map<String, dynamic>?;
    if (lw != null) {
      if (lw['mtr'] is num) _leg2WaitMtr = (lw['mtr'] as num).toInt();
      if (lw['gmb'] is num) _leg2WaitGmb = (lw['gmb'] as num).toInt();
      if (lw['busLrt'] is num) _leg2WaitBusLrt = (lw['busLrt'] as num).toInt();
    }
  }

  void _onHubsChanged() {
    if (!_loaded) return;
    _loadHubs().catchError((Object e) {
      debugPrint('BbiRuleEngine hub reload failed: $e');
    });
  }

  int kmbBbiVersion = 0;
  int wikiBbiVersion = 0;

  String get dataSourceVersionSummary {
    final parts = <String>[];
    if (kmbBbiVersion > 0) parts.add('KMB規則 v$kmbBbiVersion');
    if (wikiBbiVersion > 0) parts.add('社群規則 v$wikiBbiVersion');
    return parts.isEmpty ? '' : '（${parts.join(" · ")}）';
  }

  Future<void> _loadHkBusWikiBin() async {
    try {
      final byteData = await rootBundle.load('assets/hkbus_wiki_bbi.bin');
      final compressed = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
      final decoded = await compute(_decodeCompressedBbi, compressed);
      wikiBbiVersion = (decoded['v'] as num?)?.toInt() ?? 0;
      final dests = (decoded['dests'] as List<dynamic>).map((e) => e.toString()).toList();
      final xchanges = (decoded['xchanges'] as List<dynamic>).map((e) => e.toString()).toList();
      final dirs = (decoded['dirs'] as List<dynamic>).map((e) => e.toString()).toList();
      final rulesMap = decoded['rules'] as Map<String, dynamic>;

      int count = 0;
      for (final entry in rulesMap.entries) {
        final rawList = entry.value as List<dynamic>;
        final parsed = <WikiBbiRule>[];
        for (final item in rawList) {
          final arr = item as List<dynamic>;
          final modeIdx = (arr[5] as num).toInt();
          if (modeIdx < 0 || modeIdx >= BbiDiscountMode.values.length) continue;
          parsed.add(WikiBbiRule(
            leg1Op: (arr[0] as num).toInt(),
            leg1DestNorm: dests[(arr[1] as num).toInt()],
            leg2Op: (arr[2] as num).toInt(),
            leg2Route: arr[3] as String,
            leg2DestNorm: dests[(arr[4] as num).toInt()],
            mode: BbiDiscountMode.values[modeIdx],
            amount: (arr[6] as num).toDouble(),
            timeLimitMinutes: (arr[7] as num).toInt(),
            xchangeLocation: xchanges[(arr[8] as num).toInt()],
            dirHint: dirs[(arr[9] as num).toInt()],
          ));
          count++;
        }
        _wikiRulesByLeg1[entry.key] = parsed;
      }
      totalLoadedWikiRules = count;
    } catch (e) {
      debugPrint('BbiRuleEngine failed to load hkbus_wiki_bbi.bin: $e');
    }
  }

  Future<void> _loadOfficialKmbBin() async {
    final byteData = await rootBundle.load('assets/kmb_bbi_rules.bin');
    final compressed = byteData.buffer.asUint8List(
      byteData.offsetInBytes,
      byteData.lengthInBytes,
    );
    final decoded = await compute(_decodeCompressedBbi, compressed);
    kmbBbiVersion = (decoded['v'] as num?)?.toInt() ?? 0;
    final dests = (decoded['dests'] as List<dynamic>).map((e) => e.toString()).toList();
    final xchanges = (decoded['xchanges'] as List<dynamic>).map((e) => e.toString()).toList();
    final remarks = (decoded['remarks'] as List<dynamic>).map((e) => e.toString()).toList();
    final rulesMap = decoded['rules'] as Map<String, dynamic>;

    int count = 0;
    for (final entry in rulesMap.entries) {
      final rawList = entry.value as List<dynamic>;
      final parsed = <OfficialBbiRule>[];
      for (final item in rawList) {
        final arr = item as List<dynamic>;
        final modeIdx = (arr[3] as num).toInt();
        if (modeIdx < 0 || modeIdx >= BbiDiscountMode.values.length) continue;
        parsed.add(OfficialBbiRule(
          leg1DestNorm: dests[(arr[0] as num).toInt()],
          leg2Route: arr[1] as String,
          leg2DestNorm: dests[(arr[2] as num).toInt()],
          mode: BbiDiscountMode.values[modeIdx],
          amount: (arr[4] as num).toDouble(),
          timeLimitMinutes: (arr[5] as num).toInt(),
          maxInterchangeCount: (arr[6] as num).toInt(),
          xchangeLocation: xchanges[(arr[7] as num).toInt()],
          rawRemarkTc: remarks[(arr[8] as num).toInt()],
        ));
        count++;
      }
      _rulesByLeg1[entry.key] = parsed;
    }
    totalLoadedRules = count;
  }

  /// Loads the KMB interchange hub matrix from [HotUpdateService] (OTA cache
  /// when newer, otherwise bundled `assets/kmb_interchange_hubs.json`).
  Future<void> _loadHubs() async {
    final rawStr = await HotUpdateService.instance.resolveHubsJson();
    final root = jsonDecode(rawStr) as Map<String, dynamic>;
    _hubs.clear();
    final interchanges = root['interchanges'] as List<dynamic>? ?? const [];
    for (final item in interchanges) {
      final map = item as Map<String, dynamic>;
      final id = map['interchange_id'] as String;
      final nameTc = map['name_tc'] as String;
      final special = map['special_station_constraints'] as Map<String, dynamic>? ?? const {};
      final closedArea = special['closed_interchange_area'] == true;
      final sameRouteOverride = special['same_route_interchange_allowed_override'] == true;
      final excluded = ((special['excluded_routes'] as List<dynamic>?) ?? const [])
          .map((e) => e.toString())
          .toSet();

      final groups = <String, Set<String>>{};
      final routeToGroups = <String, Set<String>>{};
      final routeToSlashFamily = <String, String>{};

      final rawGroups = map['route_groups'] as Map<String, dynamic>? ?? const {};
      for (final gEntry in rawGroups.entries) {
        final gId = gEntry.key;
        final gObj = gEntry.value as Map<String, dynamic>;
        final rawRoutes = gObj['routes'] as List<dynamic>? ?? const [];
        final expanded = <String>{};
        for (final rawToken in rawRoutes) {
          final token = rawToken.toString().trim();
          if (token.contains('/')) {
            final parts = token.split('/').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
            for (final p in parts) {
              expanded.add(p);
              routeToSlashFamily[p] = token;
            }
          } else if (token.isNotEmpty) {
            expanded.add(token);
          }
        }
        groups[gId] = expanded;
        for (final r in expanded) {
          routeToGroups.putIfAbsent(r, () => <String>{}).add(gId);
        }
      }

      final dirRules = <String, List<Map<String, dynamic>>>{};
      final rawDirs = map['directions'] as Map<String, dynamic>? ?? const {};
      for (final dEntry in rawDirs.entries) {
        final dObj = dEntry.value as Map<String, dynamic>;
        final rules = (dObj['rules'] as List<dynamic>? ?? const [])
            .map((e) => e as Map<String, dynamic>)
            .toList();
        dirRules[dEntry.key] = rules;
      }

      _hubs[id] = _HubConfig(
        id: id,
        nameTc: nameTc,
        closedInterchangeArea: closedArea,
        sameRouteAllowedOverride: sameRouteOverride,
        excludedRoutes: excluded,
        groups: groups,
        routeToGroups: routeToGroups,
        routeToSlashFamily: routeToSlashFamily,
        directionRules: dirRules,
      );
    }
  }

  /// Official April 3, 2026 「兩蚊兩折」 formula ($2 for <=$10, 20% rounded to $0.1 for >$10)
  static double applyTwoDollarTwentyPct(double fare) {
    if (fare <= 0) return 0.0;
    if (fare <= 2.0) return _round1(fare);
    if (fare <= 10.0) return 2.0;
    return _round1(fare * 0.2);
  }

  /// Exact second-leg payable calculation + 2026 「兩蚊兩折」 stacking order:
  /// - KMB / LWB: deduct BBI first, then apply 「兩蚊兩折」
  /// - MTR: apply 「兩蚊兩折」 first, then deduct MTR BBI rebate
  static double calculateLeg2Payable({
    required double leg1Paid,
    required double leg2BaseFare,
    required BbiDiscountMode discountMode,
    required double discountValue,
    bool isJoyYouOrDisabled = false,
    BbiStackingProvider provider = BbiStackingProvider.kmbLwb,
    double? leg2FullFare,
    double? leg2JoyYouBaseFare,
    bool isCashbackRebate = false,
  }) {
    double discountedLeg2;
    switch (discountMode) {
      case BbiDiscountMode.fixedDiscount:
        discountedLeg2 = max(0.0, leg2BaseFare - discountValue);
      case BbiDiscountMode.freeLeg2:
        discountedLeg2 = 0.0;
      case BbiDiscountMode.combinedFareCap:
        discountedLeg2 = max(0.0, discountValue - leg1Paid);
      case BbiDiscountMode.payHigherLeg:
        final refLeg2 = leg2FullFare ?? leg2BaseFare;
        discountedLeg2 = max(0.0, refLeg2 - leg1Paid);
      case BbiDiscountMode.fixedLeg2Fare:
        discountedLeg2 = min(leg2BaseFare, discountValue);
      case BbiDiscountMode.rebate:
        discountedLeg2 = isCashbackRebate
            ? 0.0
            : max(0.0, leg2BaseFare - discountValue);
      case BbiDiscountMode.minOfHigherOrFixedDiscount:
        final refLeg2 = leg2FullFare ?? leg2BaseFare;
        final optHigher = max(leg1Paid, refLeg2);
        final optDiscount = max(0.0, leg1Paid + leg2BaseFare - discountValue);
        final bestTotal = min(optHigher, optDiscount);
        discountedLeg2 = max(0.0, bestTotal - leg1Paid);
    }

    if (!isJoyYouOrDisabled) {
      return _round1(discountedLeg2);
    }

    if (provider == BbiStackingProvider.mtr) {
      final baseAfterScheme =
          leg2JoyYouBaseFare ?? applyTwoDollarTwentyPct(leg2BaseFare);
      if (discountMode == BbiDiscountMode.freeLeg2) return 0.0;
      return _round1(max(0.0, baseAfterScheme - discountValue));
    }
    return applyTwoDollarTwentyPct(discountedLeg2);
  }

  /// Fast check whether two route numbers have ANY BBI rule (Schema 2026.1 hubs,
  /// official KMB/LWB bin, OR HK Bus Wiki Citybus/Tunnel/Cross-Harbour bin).
  bool hasKmbRuleForPair(String route1No, String route2No) =>
      hasAnyBbiRuleForPair(route1No, route2No);

  bool hasAnyBbiRuleForPair(String route1No, String route2No) {
    for (final hub in _hubs.values) {
      if (hub.containsRoute(route1No) && hub.containsRoute(route2No)) {
        if (!hub.sameRouteAllowedOverride &&
            (route1No == route2No || hub.isSameSlashFamily(route1No, route2No))) {
          continue;
        }
        return true;
      }
    }
    final list = _rulesByLeg1[route1No];
    if (list != null) {
      for (final r in list) {
        if (r.leg2Route == route2No) return true;
      }
    }
    final wikiList = _wikiRulesByLeg1[route1No];
    if (wikiList != null) {
      for (final r in wikiList) {
        if (r.leg2Route == route2No) return true;
      }
    }
    return false;
  }

  /// Checks whether [busRouteNo] has a designated official Bus<->MTR BBI scheme at [stationNameZh].
  bool hasMtrBbiAtStation(
    String busRouteNo,
    TransportMode busMode,
    String stationNameZh,
  ) {
    final cleanSta = stationNameZh.replaceAll('站', '').trim();
    if (cleanSta.isEmpty) return false;
    if (busMode == TransportMode.kmb) {
      if (busRouteNo == '19' && cleanSta.contains('鑽石山')) return true;
      if (busRouteNo == '72K' && cleanSta.contains('太和')) return true;
    }
    if (busMode == TransportMode.ctb) {
      if ((busRouteNo == '22' || busRouteNo == '22M') &&
          (cleanSta.contains('啟德') || cleanSta.contains('宋皇臺'))) {
        return true;
      }
      if (busRouteNo == '581' &&
          (cleanSta.contains('馬鞍山') || cleanSta.contains('烏溪沙'))) {
        return true;
      }
      if (busRouteNo == '792M' &&
          (cleanSta.contains('將軍澳') || cleanSta.contains('調景嶺'))) {
        return true;
      }
    }
    final wikiFromBus = _wikiRulesByLeg1[busRouteNo];
    if (wikiFromBus != null) {
      for (final r in wikiFromBus) {
        if (r.leg2Route == 'MTR' &&
            (r.xchangeLocation.isEmpty || r.xchangeLocation.contains(cleanSta))) {
          return true;
        }
      }
    }
    final wikiFromMtr = _wikiRulesByLeg1['MTR'];
    if (wikiFromMtr != null) {
      for (final r in wikiFromMtr) {
        if (r.leg2Route == busRouteNo &&
            (r.xchangeLocation.isEmpty || r.xchangeLocation.contains(cleanSta))) {
          return true;
        }
      }
    }
    return false;
  }

  /// Major HK designated interchange hubs whose BBI rules REQUIRE transferring at that hub.
  /// Ordered from most specific to generic so 西區海底隧道 / 東區海底隧道 match before 海底隧道!
  static const List<String> _strictInterchangeHubs = [
    '屯門公路轉車站',
    '大欖隧道轉車站',
    '青沙公路轉車站',
    '大老山隧道',
    '城門隧道轉車站',
    '將軍澳隧道',
    '將藍隧道',
    '青嶼幹線',
    '屯門赤鱲角隧道',
    '香港仔隧道',
    '瑪麗醫院',
    '西區海底隧道',
    '西隧轉車站',
    '東區海底隧道',
    '東隧轉車站',
    '海底隧道',
    '香園圍',
  ];

  static bool _matchesDest(String routeDestZh, String ruleDestNorm) {
    if (ruleDestNorm.isEmpty) return true;
    final norm = normDest(routeDestZh);
    if (norm == ruleDestNorm) return true;
    return norm.contains(ruleDestNorm) || ruleDestNorm.contains(norm);
  }

  static bool _isCircularDbRoute(DbRoute r) =>
      r.destZh.contains('循環') ||
      (r.stopIndices.length >= 2 && r.stopIndices.first == r.stopIndices.last);

  /// Circular routes in hk_transit_db.bin are stored as one loop (origZh -> destZh(循環線)),
  /// while KMB BBI_routeF1/B1.js lists the outbound half under destZh and return half under origZh.
  static bool _matchesRouteDest(DbRoute r, String ruleDestNorm) {
    if (_matchesDest(r.destZh, ruleDestNorm)) return true;
    if (_isCircularDbRoute(r) && _matchesDest(r.origZh, ruleDestNorm)) {
      return true;
    }
    return false;
  }

  static bool _isGenericInterchange(String ruleXchange) {
    final trimmed = ruleXchange.trim();
    if (trimmed.isEmpty) return true;
    const genericSubstrings = [
      '任何',
      '各站',
      '各巴士站',
      '各電車站',
      '沿途',
      '全線',
      '同一巴士站',
      '相關巴士站',
      '指定巴士站',
    ];
    if (genericSubstrings.any(trimmed.contains)) return true;
    const genericRegions = {'港島區', '九龍區', '新界區'};
    return genericRegions.contains(trimmed);
  }

  static String _coreStopToken(String raw) {
    var t = raw
        .replaceAll(RegExp(r'\([A-Za-z0-9\s\-]+\)?'), '')
        .replaceAll(RegExp(r'[\s\(\)（）,、‧·\-－]'), '')
        .trim();
    for (final suf in const [
      '巴士轉乘站',
      '巴士總站',
      '鐵路站',
      '轉車站',
      '巴士站',
      '總站',
      '站',
      '邨',
    ]) {
      if (t.endsWith(suf) && t.length - suf.length >= 2) {
        t = t.substring(0, t.length - suf.length);
        break;
      }
    }
    return t;
  }

  static bool _stopMatchesSingleAlt(String actualStop, String altSpec) {
    final spec = altSpec
        .replaceAll(RegExp(r'\([A-Za-z]+\d+[^)]*\)?'), '')
        .trim();
    if (spec.isEmpty) return false;
    if (_isGenericInterchange(spec)) return true;

    // 1. Designated '轉車站' with optional sub-stop (e.g. '觀塘轉車站 - 創紀之城', '廣福道轉車站')
    final hubIdx = spec.indexOf('轉車站');
    if (hubIdx > 0) {
      final rawPrefix =
          spec.substring(0, hubIdx).replaceAll(RegExp(r'[\s\-－]'), '');
      final core = rawPrefix.length >= 3 &&
              (rawPrefix.endsWith('道') ||
                  rawPrefix.endsWith('街') ||
                  rawPrefix.endsWith('路'))
          ? rawPrefix.substring(0, rawPrefix.length - 1)
          : rawPrefix;
      final subStop = spec.contains('-')
          ? spec
              .substring(spec.indexOf('-') + 1)
              .replaceAll(RegExp(r'[\s\(\)（）]'), '')
          : '';
      if (core.isNotEmpty && actualStop.contains(core)) return true;
      if (subStop.length >= 2 && actualStop.contains(subStop)) return true;
      return false;
    }

    // 2. Parenthetical or hyphenated sub-stop (e.g. '金鐘（添馬街）', '金鐘－太古廣場', '中環（交易廣場）')
    final parenMatch = RegExp(r'^([^（(\-－]+)[（(\-－]([^）)]+)[）)]?$').firstMatch(spec);
    if (parenMatch != null) {
      final outerCore = _coreStopToken(parenMatch.group(1)!);
      final innerCore = _coreStopToken(parenMatch.group(2)!);
      final actualCore = _coreStopToken(actualStop);
      if (innerCore.length >= 2 && actualCore.contains(innerCore)) return true;
      if (outerCore.length >= 2 && actualCore == outerCore) return true;
    }

    // 3. Core keyword matching (e.g. '美孚巴士總站' -> '美孚', '淘大花園', '香港中央圖書館', '永星里')
    final specCore = _coreStopToken(spec);
    final actualCore = _coreStopToken(actualStop);
    if (specCore.isEmpty || actualCore.isEmpty) return false;
    if (actualCore.contains(specCore) || specCore.contains(actualCore)) {
      if (min(specCore.length, actualCore.length) >= 2) return true;
    }
    if (specCore.length >= 3 &&
        (specCore.endsWith('道') ||
            specCore.endsWith('街') ||
            specCore.endsWith('路'))) {
      final stem = specCore.substring(0, specCore.length - 1);
      if (stem.length >= 2 && actualCore.contains(stem)) return true;
    }
    return false;
  }

  static bool _stopMatchesLocationSpec(String actualStop, String spec) {
    if (_isGenericInterchange(spec)) return true;
    final cleanSpec = spec
        .replaceAll('（西行→東行）', '')
        .replaceAll('（東行→西行）', '')
        .replaceAll('（南行→北行）', '')
        .replaceAll('（北行→南行）', '')
        .trim();
    final alts = cleanSpec
        .split(RegExp(r'[／/,、或]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty);
    for (final alt in alts) {
      if (_stopMatchesSingleAlt(actualStop, alt)) return true;
    }
    return false;
  }

  static bool _matchesInterchangeLocation(
    String ruleXchange,
    String leg1AlightStop,
    String leg2BoardStop,
  ) {
    if (_isGenericInterchange(ruleXchange)) return true;

    for (final hub in _strictInterchangeHubs) {
      if (ruleXchange.contains(hub)) {
        if (hub == '海底隧道') {
          bool isChtStop(String s) =>
              (s.contains('海底隧道') || s.contains('紅隧')) &&
              !s.contains('東區海底隧道') &&
              !s.contains('西區海底隧道') &&
              !s.contains('東隧') &&
              !s.contains('西隧');
          return isChtStop(leg1AlightStop) || isChtStop(leg2BoardStop);
        }
        final shortHub = hub
            .replaceAll('轉車站', '')
            .replaceAll('西區海底隧道', '西隧')
            .replaceAll('東區海底隧道', '東隧');
        final matches1 = leg1AlightStop.contains(hub) ||
            leg1AlightStop.contains(shortHub);
        final matches2 = leg2BoardStop.contains(hub) ||
            leg2BoardStop.contains(shortHub);
        return matches1 || matches2;
      }
    }

    // Strip direction annotation like '（西行→東行）' before checking for station-to-station arrow 'A站→B站'
    final cleanedArrowSpec = ruleXchange
        .replaceAll(RegExp(r'[（(][^）)]*→[^）)]*[）)]'), '')
        .trim();
    if (cleanedArrowSpec.contains('→') || cleanedArrowSpec.contains('->')) {
      final parts = cleanedArrowSpec.split(RegExp(r'→|->'));
      if (parts.length >= 2) {
        final leftSpec = parts.first.trim();
        final rightSpec = parts.last.trim();
        return _stopMatchesLocationSpec(leg1AlightStop, leftSpec) &&
            _stopMatchesLocationSpec(leg2BoardStop, rightSpec);
      }
    }

    return _stopMatchesLocationSpec(leg1AlightStop, cleanedArrowSpec) ||
        _stopMatchesLocationSpec(leg2BoardStop, cleanedArrowSpec);
  }

  // ==================== HUB DIRECTION HELPERS ====================

  static DbRoute? _getDbRoute(RouteLeg leg) {
    final db = TransitDatabase.instance;
    if (leg.routeIdx != null &&
        leg.routeIdx! >= 0 &&
        leg.routeIdx! < db.routes.length) {
      return db.routes[leg.routeIdx!];
    }
    return null;
  }

  static String _legDestHint(RouteLeg leg, DbRoute? r) {
    if (r != null && r.destZh.isNotEmpty) return r.destZh;
    final m = RegExp(r'（往([^）]+)）').firstMatch(leg.routeDisplay);
    if (m != null) return m.group(1)!;
    return leg.routeDisplay;
  }

  static bool _isShingMunEastbound(RouteLeg leg, DbRoute? r) {
    if (r != null) {
      final db = TransitDatabase.instance;
      int smtPos = -1;
      for (int i = 0; i < r.stopIndices.length; i++) {
        if (db.stops[r.stopIndices[i]].nameZh.contains('城門隧道')) {
          smtPos = i;
        }
      }
      if (smtPos != -1) {
        final nxt = smtPos + 1 < r.stopIndices.length
            ? db.stops[r.stopIndices[smtPos + 1]]
            : db.stops[r.stopIndices.last];
        return nxt.lng > 114.150 || (nxt.lat > 22.45 && nxt.lng > 114.12);
      }
    }
    final d = _legDestHint(leg, r);
    const eastKeys = ['沙田', '大圍', '馬鞍山', '烏溪沙', '大埔', '上水', '粉嶺', '顯徑', '水泉澳', '廣源', '禾輋', '沙角', '博康', '西貢', '北潭涌', '火炭', '穗禾'];
    return eastKeys.any(d.contains);
  }

  static bool _isTaiLamEastbound(RouteLeg leg, DbRoute? r) {
    if (r != null) {
      final db = TransitDatabase.instance;
      int pos = -1;
      for (int i = 0; i < r.stopIndices.length; i++) {
        final nm = db.stops[r.stopIndices[i]].nameZh;
        if (nm.contains('大欖隧道') || nm.contains('八鄉路')) {
          pos = i;
        }
      }
      if (pos != -1 && pos + 1 < r.stopIndices.length) {
        final nxt = db.stops[r.stopIndices[pos + 1]];
        final last = db.stops[r.stopIndices.last];
        // Eastbound toward Tsuen Wan / Kowloon / Shatin / HK Island heads South-East
        return (nxt.lat < 22.415 && nxt.lng > 114.075) || last.lat < 22.415;
      }
      if (r.stopIndices.isNotEmpty) {
        final last = db.stops[r.stopIndices.last];
        return last.lat < 22.418;
      }
    }
    final d = _legDestHint(leg, r);
    const westKeys = ['元朗', '天水圍', '天恩', '天恆', '天瑞', '天慈', '天耀', '天逸', '朗屏', '形點', '八鄉', '錦上路', '錦田', '上水', '粉嶺', '聯和墟', '華明', '清河', '洪水橋', '流浮山', '落馬洲'];
    if (westKeys.any(d.contains)) return false;
    return true;
  }

  static bool _isTuenMunRoadKowloonBound(RouteLeg leg, DbRoute? r) {
    if (r != null) {
      final db = TransitDatabase.instance;
      int pos = -1;
      for (int i = 0; i < r.stopIndices.length; i++) {
        final nm = db.stops[r.stopIndices[i]].nameZh;
        if (nm.contains('屯門公路轉車站') || nm.contains('愉景新城') || nm.contains('荃景圍天橋')) {
          pos = i;
        }
      }
      if (pos != -1 && pos + 1 < r.stopIndices.length) {
        final nxt = db.stops[r.stopIndices[pos + 1]];
        final last = db.stops[r.stopIndices.last];
        return nxt.lng > 114.045 || last.lng > 114.055;
      }
      if (r.stopIndices.isNotEmpty) {
        final last = db.stops[r.stopIndices.last];
        return last.lng > 114.055;
      }
    }
    final d = _legDestHint(leg, r);
    const tmKeys = ['屯門', '大興', '良景', '寶田', '建生', '兆康', '友愛', '安定', '蝴蝶', '龍門', '悅湖', '富泰', '虎地', '三聖', '掃管笏', '黃金海岸', '山景', '田景', '菁田', '和田', '元朗', '朗屏', '天水圍', '洪水橋', '置樂'];
    if (tmKeys.any(d.contains)) return false;
    return true;
  }

  static bool _isTsingShaSouthbound(RouteLeg leg, DbRoute? r) {
    if (r != null) {
      final db = TransitDatabase.instance;
      int pos = -1;
      for (int i = 0; i < r.stopIndices.length; i++) {
        if (db.stops[r.stopIndices[i]].nameZh.contains('青沙公路')) {
          pos = i;
        }
      }
      if (pos != -1 && pos + 1 < r.stopIndices.length) {
        final nxt = db.stops[r.stopIndices[pos + 1]];
        final last = db.stops[r.stopIndices.last];
        return nxt.lat < 22.350 || last.lat < 22.350;
      }
      if (r.stopIndices.isNotEmpty) {
        final last = db.stops[r.stopIndices.last];
        return last.lat < 22.355;
      }
    }
    final d = _legDestHint(leg, r);
    const northKeys = ['沙田', '大圍', '馬鞍山', '烏溪沙', '碩門', '水泉澳', '顯徑', '大埔', '白石角', '科學園', '上水', '粉嶺', '聯和墟', '華明', '富蝶', '運頭塘', '太和'];
    if (northKeys.any(d.contains)) return false;
    return true;
  }

  static bool _isTatesCairnSouthbound(RouteLeg leg, DbRoute? r) {
    if (r != null) {
      final db = TransitDatabase.instance;
      int pos = -1;
      for (int i = 0; i < r.stopIndices.length; i++) {
        if (db.stops[r.stopIndices[i]].nameZh.contains('大老山隧道')) {
          pos = i;
        }
      }
      if (pos != -1 && pos + 1 < r.stopIndices.length) {
        final nxt = db.stops[r.stopIndices[pos + 1]];
        final last = db.stops[r.stopIndices.last];
        return nxt.lat < 22.365 || last.lat < 22.365;
      }
      if (r.stopIndices.isNotEmpty) {
        final last = db.stops[r.stopIndices.last];
        return last.lat < 22.370;
      }
    }
    final d = _legDestHint(leg, r);
    const northKeys = ['沙田', '大圍', '馬鞍山', '烏溪沙', '大埔', '富亨', '富善', '太和', '粉嶺', '上水', '聯和墟', '華明', '清河', '廣源', '水泉澳', '碩門', '第一城', '耀安', '頌安', '錦英', '利安', '愉翠', '濱景', '小瀝源'];
    if (northKeys.any(d.contains)) return false;
    return true;
  }

  /// Shing Mun Tunnel official 2026 station top-up amounts (matching DATA.GOV.HK)
  static double _shingMunTopUpFare({
    required String route2No,
    required double fare2,
    required bool isEastbound,
  }) {
    if (isEastbound) {
      const eastTopUp = <String, double>{
        '40X': 1.2,
        '43X': 1.2,
        '43P': 1.2,
        '43S': 1.2,
        '40E': 5.2,
        '73X': 2.6,
        '73D': 2.6,
        '73P': 7.7,
        '73F': 7.7,
        '278X': 5.6,
        '278A': 5.6,
        '278P': 5.6,
        '33R': 16.2,
      };
      return eastTopUp[route2No] ?? _round1(max(0.0, fare2 - 9.3));
    } else {
      const westTopUp = <String, double>{
        '48P': 5.8,
        '263': 7.7,
        '263A': 7.7,
        '263B': 7.7,
        '263C': 7.7,
        '269D': 9.6,
      };
      return westTopUp[route2No] ?? _round1(max(0.0, fare2 - 9.3));
    }
  }

  static bool _matchesCastlePeakTsuenWanSection(String stopName) {
    const keywords = [
      '青山公路',
      '荃景圍',
      '愉景新城',
      '眾安街',
      '大涌道',
      '福來邨',
      '南豐中心',
      '建明街',
      '荃灣站',
      '荃灣鐵路站',
    ];
    return keywords.any(stopName.contains);
  }

  static bool _isBoardedBeforeFuTaiOrFuTei(RouteLeg first, DbRoute? r1) {
    // Routes 53/68A: stops before 富泰/虎地 are in Yuen Long / Ping Shan / Hung Shui Kiu / Lam Tei
    if (!first.isSectionFare) return true;
    const beforeKeys = ['元朗', '朗屏', '形點', '屏山', '水邊圍', '洪水橋', '藍地', '泥圍', '鍾屋村', '富泰', '虎地', '嶺南大學'];
    if (beforeKeys.any(first.fromName.contains)) return true;
    if (r1 != null && first.stopIdx != null) {
      final db = TransitDatabase.instance;
      if (first.stopIdx! >= 0 && first.stopIdx! < db.stops.length) {
        return db.stops[first.stopIdx!].lat > 22.412;
      }
    }
    return false;
  }

  static int _findStopPos(DbRoute r, int? stopIdx, String stopName) {
    if (stopIdx != null) {
      final idx = r.stopIndices.indexOf(stopIdx);
      if (idx != -1) return idx;
    }
    if (stopName.isEmpty) return -1;
    final db = TransitDatabase.instance;
    for (int i = 0; i < r.stopIndices.length; i++) {
      final sName = db.stops[r.stopIndices[i]].nameZh;
      if (_stopMatchesLocationSpec(sName, stopName)) return i;
    }
    return -1;
  }

  static int _findStopKeywordPos(DbRoute r, String kw, {String? altKw}) {
    final db = TransitDatabase.instance;
    final cleanKw = kw.replaceAll('轉車站', '').replaceAll('轉車', '').trim();
    for (int i = 0; i < r.stopIndices.length; i++) {
      final sName = db.stops[r.stopIndices[i]].nameZh;
      if (_stopMatchesLocationSpec(sName, cleanKw)) return i;
      if (altKw != null && altKw.isNotEmpty && sName.contains(altKw)) return i;
    }
    return -1;
  }

  static int _kmbRuleSpecificity(OfficialBbiRule r) {
    int s = 0;
    if (r.xchangeLocation.isNotEmpty && !_isGenericInterchange(r.xchangeLocation)) {
      s += 4;
      if (r.xchangeLocation.contains('→') || r.xchangeLocation.contains('-')) {
        s += 2;
      }
    }
    if (r.leg1DestNorm.isNotEmpty) s += 2;
    if (r.leg2DestNorm.isNotEmpty) s += 2;
    if (r.rawRemarkTc.isNotEmpty) s += 1;
    return s;
  }

  static int _wikiRuleSpecificity(WikiBbiRule r) {
    int s = 0;
    if (r.xchangeLocation.isNotEmpty && !_isGenericInterchange(r.xchangeLocation)) {
      s += 4;
      if (r.xchangeLocation.contains('→')) s += 2;
    }
    if (r.leg1DestNorm.isNotEmpty) s += 2;
    if (r.leg2DestNorm.isNotEmpty) s += 2;
    if (r.dirHint.isNotEmpty) s += 2;
    return s;
  }

  static bool _matchesKmbRemark(
    String rmk,
    RouteLeg first,
    RouteLeg second,
    DbRoute? r1Db,
    DbRoute? r2Db,
  ) {
    if (rmk.isEmpty || rmk == '八鄉路特別班次') return true;

    // 1. Full fare / minimum fare / two-way section fare remarks
    if ((rmk.contains('繳付全費') ||
            rmk.contains('繳付全程車費') ||
            rmk.contains('雙向分段收費不適用')) &&
        first.isSectionFare) {
      return false;
    }
    if (rmk.contains('繳付全費或\$10.0') &&
        first.isSectionFare &&
        first.adultFare < 9.95) {
      return false;
    }
    if (rmk.contains('繳付\$10.5或以上') && first.adultFare < 10.45) {
      return false;
    }

    // 2. Second-leg boarding location remarks
    if (rmk.contains('第二程於屯門公路轉車站登車')) {
      if (!second.fromName.contains('屯門公路') &&
          !first.toName.contains('屯門公路')) {
        return false;
      }
    }
    if (rmk.contains('第二程於青衣登車')) {
      const tyKeys = [
        '青衣', '長安', '長亨', '長宏', '長康', '長青', '翠怡', '灝景', '青華', '青逸',
      ];
      bool inTy = tyKeys.any(second.fromName.contains);
      if (!inTy && r2Db != null) {
        final pos2 = _findStopPos(r2Db, second.stopIdx, second.fromName);
        if (pos2 != -1) {
          final st = TransitDatabase.instance.stops[r2Db.stopIndices[pos2]];
          inTy = st.lat >= 22.335 &&
              st.lat <= 22.370 &&
              st.lng >= 114.085 &&
              st.lng <= 114.118;
        }
      }
      if (!inTy) return false;
    }
    if (rmk.contains('第二程於九龍登車')) {
      bool inKln = true;
      if (r2Db != null) {
        final pos2 = _findStopPos(r2Db, second.stopIdx, second.fromName);
        if (pos2 != -1) {
          final st = TransitDatabase.instance.stops[r2Db.stopIndices[pos2]];
          inKln = st.lat >= 22.295 &&
              st.lat <= 22.348 &&
              st.lng >= 114.148 &&
              st.lng <= 114.245;
        }
      } else {
        const nonKlnKeys = [
          '屯門', '元朗', '天水圍', '大欖', '沙田', '大埔', '上水', '粉嶺', '馬鞍山',
          '荃灣', '葵涌', '青衣', '東涌', '機場', '中環', '金鐘', '灣仔', '銅鑼灣',
          '北角', '柴灣',
        ];
        if (nonKlnKeys.any(second.fromName.contains)) inKln = false;
      }
      if (!inKln) return false;
    }
    if (rmk.contains('第二程於荃灣前登車')) {
      if (r2Db != null) {
        final pos2 = _findStopPos(r2Db, second.stopIdx, second.fromName);
        final twPos = _findStopKeywordPos(r2Db, '荃灣');
        if (pos2 != -1 && twPos != -1 && pos2 >= twPos) return false;
      }
    }

    // 3. Transfer stop position remarks
    if (rmk.contains('大老山隧道後轉車') && r1Db != null) {
      final tPos = _findStopKeywordPos(r1Db, '大老山隧道');
      final aPos = _findStopPos(r1Db, null, first.toName);
      if (tPos != -1 && aPos != -1 && aPos < tPos) return false;
    }
    if (rmk.contains('西區海底隧道或之前轉車') && r1Db != null) {
      final tPos = _findStopKeywordPos(r1Db, '西區海底隧道', altKw: '西隧');
      final aPos = _findStopPos(r1Db, null, first.toName);
      if (tPos != -1 && aPos != -1 && aPos > tPos) return false;
    }

    // 4. First-leg exact region/stop boarding remarks
    final isShortSection = first.isSectionFare &&
        first.fullAdultFare > 0.05 &&
        first.adultFare < first.fullAdultFare * 0.75;
    if (rmk.contains('香港島登車')) {
      if (isShortSection) return false;
      if (r1Db != null) {
        final bPos = _findStopPos(r1Db, first.stopIdx, first.fromName);
        if (bPos != -1 &&
            TransitDatabase.instance.stops[r1Db.stopIndices[bPos]].lat >= 22.295) {
          return false;
        }
      }
    }
    if (rmk.contains('於屯門登車') && isShortSection) {
      return false;
    }
    if (rmk.contains('水邊圍邨') && !first.fromName.contains('水邊圍')) {
      return false;
    }
    if (rmk.contains('皇崗口岸') &&
        !first.fromName.contains('皇崗') &&
        !first.fromName.contains('落馬洲')) {
      return false;
    }

    // 5. First-leg before/after stop boundary remarks (e.g. 元點、形點、藍地、濱景花園、三渡坑、富泰邨)
    final boundMatch = RegExp(
      r'(?:於|在)([^之]+?)(或之前|之前|前|或之後|之後|或以後|後)(?:登車|乘搭)',
    ).firstMatch(rmk);
    if (boundMatch != null) {
      final rawLoc = boundMatch.group(1)!.trim();
      final op = boundMatch.group(2)!.trim();
      final isBefore = op.contains('前');
      final isInclusive = op.contains('或') || !isBefore;

      if (r1Db != null) {
        final boardPos = _findStopPos(r1Db, first.stopIdx, first.fromName);
        final boundPos = _findStopKeywordPos(r1Db, rawLoc);
        if (boardPos != -1 && boundPos != -1) {
          if (isBefore) {
            if (isInclusive ? (boardPos > boundPos) : (boardPos >= boundPos)) {
              return false;
            }
          } else {
            if (boardPos < boundPos) return false;
          }
        }
      }
      if (isBefore && !isInclusive && _stopMatchesLocationSpec(first.fromName, rawLoc)) {
        return false;
      }
      if (isBefore && isShortSection) {
        return false;
      }
      if (!isBefore &&
          (rawLoc.contains('隧道') ||
              rawLoc.contains('青沙公路') ||
              rawLoc.contains('屯門公路')) &&
          !first.isSectionFare &&
          !_stopMatchesLocationSpec(first.fromName, rawLoc)) {
        if (r1Db == null || _findStopPos(r1Db, first.stopIdx, first.fromName) <= 0) {
          return false;
        }
      }
    }

    return true;
  }

  // ==================== SCHEMA 2026.1 5-HUB EVALUATOR ====================

  /// Returns a [BbiEvaluationResult] if the transfer matches one of the 5 major KMB
  /// Schema 2026.1 interchange hubs (including explicit rejections like slash-group or
  /// excluded route 893), or `null` if the transfer is NOT at one of these 5 hubs.
  BbiEvaluationResult? _evaluateSchema2026Hub({
    required RouteLeg first,
    required RouteLeg second,
    required double orig,
    required PaymentMethod paymentMethod,
    required DbRoute? r1Db,
    required DbRoute? r2Db,
    int elapsedToLeg2BoardMin = 25,
  }) {
    if (elapsedToLeg2BoardMin > 150) {
      return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
    }
    final s1 = first.toName;
    final s2 = second.fromName;
    final r1 = first.routeNo;
    final r2 = second.routeNo;
    final isJoint =
        first.mode == TransportMode.kmbCtb || second.mode == TransportMode.kmbCtb;
    final jointHint = isJoint
        ? (paymentMethod == PaymentMethod.ePayment
            ? '（限九巴班次 · 電子支付須兩程均搭同一巴士公司班次）'
            : '（限九巴班次）')
        : '';

    // 1. KMB_SHING_MUN_TUNNELS (城門隧道轉車站)
    final smtHub = _hubs['KMB_SHING_MUN_TUNNELS'];
    if (smtHub != null && s1.contains('城門隧道') && s2.contains('城門隧道')) {
      if (first.mode == TransportMode.kmb && second.mode == TransportMode.kmb) {
        final east1 = _isShingMunEastbound(first, r1Db);
        final east2 = _isShingMunEastbound(second, r2Db);
        if (east1 == east2) {
          final dirKey = east2 ? 'TO_NT_EAST_SHA_TIN' : 'TO_TSUEN_WAN_NT_WEST';
          final res = _applyHubDirectionRules(
            hub: smtHub,
            dirKey: dirKey,
            first: first,
            second: second,
            orig: orig,
            paymentMethod: paymentMethod,
            jointHint: jointHint,
            r1Db: r1Db,
            isShingMunEastbound: east2,
          );
          if (res != null) return res;
        }
      }
      return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
    }

    // 2. KMB_TAI_LAM_TUNNEL (大欖隧道轉車站 + 八鄉路 + 青山公路荃灣段限定線)
    final tltHub = _hubs['KMB_TAI_LAM_TUNNEL'];
    if (tltHub != null && tltHub.containsRoute(r1) && tltHub.containsRoute(r2)) {
      final atTaiLam = s1.contains('大欖隧道') && s2.contains('大欖隧道');
      final patHeungOut = s1.contains('八鄉路') && s2.contains('大欖隧道') &&
          tltHub.routeInGroups(r1, const ['G_PAT_HEUNG_FEEDER']);
      final patHeungIn = s1.contains('大欖隧道') && s2.contains('八鄉路') &&
          tltHub.routeInGroups(r2, const ['G_PAT_HEUNG_FEEDER']);
      final atCastlePeakTw = _matchesCastlePeakTsuenWanSection(s1) &&
          _matchesCastlePeakTsuenWanSection(s2);

      if (atTaiLam || patHeungOut || patHeungIn || atCastlePeakTw) {
        final east1 = _isTaiLamEastbound(first, r1Db);
        final east2 = _isTaiLamEastbound(second, r2Db);

        bool locationValid = atTaiLam || patHeungOut || patHeungIn;
        if (!locationValid && atCastlePeakTw && east1 == east2) {
          // Passengers boarding on a cheap Tsuen Wan local section fare (< 75% full fare)
          // did NOT come through Tai Lam Tunnel and must NEVER get Tai Lam FREE_LEG2!
          final paidTrunkFare = first.fullAdultFare <= 0.05 ||
              first.adultFare >= first.fullAdultFare * 0.75;
          if (paidTrunkFare) {
            if (east2) {
              locationValid = tltHub.routeInGroups(r1, const ['G_TSUEN_KWAI']) &&
                  tltHub.routeInGroups(r2, const ['G_TSUEN_KWAI']);
            } else {
              const westTwAllowed = {'68M', '69M', '265M', '269M', '269P'};
              locationValid = westTwAllowed.contains(r1) && westTwAllowed.contains(r2);
            }
          }
        }

        if (locationValid) {
          // Strict same-route & slash-group exclusion
          if (r1 == r2 || tltHub.isSameSlashFamily(r1, r2)) {
            return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
          }
          String? dirKey;
          if (patHeungOut) {
            if (east2) dirKey = 'EASTBOUND_TO_URBAN';
          } else if (patHeungIn) {
            if (!east1) dirKey = 'WESTBOUND_TO_NT_WEST_NORTH';
          } else if (east1 == east2) {
            dirKey = east2 ? 'EASTBOUND_TO_URBAN' : 'WESTBOUND_TO_NT_WEST_NORTH';
          }
          if (dirKey != null) {
            final res = _applyHubDirectionRules(
              hub: tltHub,
              dirKey: dirKey,
              first: first,
              second: second,
              orig: orig,
              paymentMethod: paymentMethod,
              jointHint: jointHint,
              r1Db: r1Db,
            );
            if (res != null) return res;
          }
          if (atTaiLam || patHeungOut || patHeungIn) {
            return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
          }
        }
      }
    }

    // 3. KMB_TUEN_MUN_ROAD (屯門公路轉車站 + 愉景新城 + 荃景圍天橋)
    final tmrHub = _hubs['KMB_TUEN_MUN_ROAD'];
    if (tmrHub != null) {
      final atTmr = s1.contains('屯門公路轉車站') && s2.contains('屯門公路轉車站');
      final atDPark = s1.contains('愉景新城') && s2.contains('愉景新城');
      final atTkwBridge = s1.contains('荃景圍天橋') && s2.contains('荃景圍天橋');

      if (atTmr || atDPark || atTkwBridge) {
        // Strict same-route & slash-group exclusion
        if (r1 == r2 || tmrHub.isSameSlashFamily(r1, r2)) {
          return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
        }

        // Check BOTH_DIRECTIONS_AIRPORT (KMB <-> LWB A33) at 屯門公路轉車站
        if (atTmr && (r1 == 'A33' || r2 == 'A33')) {
          final lwbLeg = r1 == 'A33' ? first : second;
          // LWB local section-fare guard
          if (lwbLeg.fullAdultFare > 0.05 &&
              lwbLeg.adultFare < lwbLeg.fullAdultFare * 0.75) {
            return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
          }
          final res = _applyHubDirectionRules(
            hub: tmrHub,
            dirKey: 'BOTH_DIRECTIONS_AIRPORT',
            first: first,
            second: second,
            orig: orig,
            paymentMethod: paymentMethod,
            jointHint: jointHint,
            r1Db: r1Db,
          );
          if (res != null) return res;
        }

        if (tmrHub.containsRoute(r1) && tmrHub.containsRoute(r2)) {
          final kln1 = _isTuenMunRoadKowloonBound(first, r1Db);
          final kln2 = _isTuenMunRoadKowloonBound(second, r2Db);

          bool locationValid = atTmr;
          final paidTmrTrunk = r1 == '53' ||
              first.fullAdultFare <= 0.05 ||
              first.adultFare >= first.fullAdultFare * 0.75;
          if (!locationValid && atDPark && kln1 && kln2 && paidTmrTrunk) {
            final allowed =
                (r1 == '53' && tmrHub.routeInGroups(r2, const ['G_M_LINES'])) ||
                (r2 == '53' && tmrHub.routeInGroups(r1, const ['G_M_LINES']));
            locationValid = allowed;
          }
          if (!locationValid && atTkwBridge && !kln1 && !kln2 && paidTmrTrunk) {
            final allowed =
                tmrHub.routeInGroups(r1, const ['G_M_LINES', 'G_CASTLE_PEAK_RD']) &&
                tmrHub.routeInGroups(r2, const ['G_M_LINES', 'G_CASTLE_PEAK_RD']);
            locationValid = allowed;
          }

          if (locationValid && kln1 == kln2) {
            final dirKey = kln2 ? 'KOWLOON_HK_BOUND' : 'TUEN_MUN_BOUND';
            final res = _applyHubDirectionRules(
              hub: tmrHub,
              dirKey: dirKey,
              first: first,
              second: second,
              orig: orig,
              paymentMethod: paymentMethod,
              jointHint: jointHint,
              r1Db: r1Db,
            );
            if (res != null) return res;
          }
          if (atTmr) {
            return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
          }
        }
      }
    }

    // 4. KMB_TSING_SHA_HIGHWAY (青沙公路轉車站)
    final tshHub = _hubs['KMB_TSING_SHA_HIGHWAY'];
    if (tshHub != null && s1.contains('青沙公路') && s2.contains('青沙公路')) {
      if (r1 == r2 || tshHub.isSameSlashFamily(r1, r2)) {
        return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
      }
      if (tshHub.containsRoute(r1) && tshHub.containsRoute(r2)) {
        // LWB airport section-fare guard
        if (first.mode == TransportMode.lwb || second.mode == TransportMode.lwb) {
          final lwbLeg = first.mode == TransportMode.lwb ? first : second;
          if (lwbLeg.fullAdultFare > 0.05 &&
              lwbLeg.adultFare < lwbLeg.fullAdultFare * 0.75) {
            return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
          }
        }
        final sb1 = _isTsingShaSouthbound(first, r1Db);
        final sb2 = _isTsingShaSouthbound(second, r2Db);
        if (sb1 == sb2) {
          final dirKey = sb2 ? 'SOUTHBOUND_TO_URBAN' : 'NORTHBOUND_TO_NT_EAST';
          final res = _applyHubDirectionRules(
            hub: tshHub,
            dirKey: dirKey,
            first: first,
            second: second,
            orig: orig,
            paymentMethod: paymentMethod,
            jointHint: jointHint,
            r1Db: r1Db,
          );
          if (res != null) return res;
        }
        return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
      }
    }

    // 5. KMB_TATES_CAIRN_TUNNEL (大老山隧道轉車站)
    final tctHub = _hubs['KMB_TATES_CAIRN_TUNNEL'];
    if (tctHub != null && s1.contains('大老山隧道') && s2.contains('大老山隧道')) {
      // Excluded routes (e.g. 893) and same-route never get Tate's Cairn BBI
      if (tctHub.excludedRoutes.contains(r1) ||
          tctHub.excludedRoutes.contains(r2) ||
          r1 == r2 ||
          tctHub.isSameSlashFamily(r1, r2)) {
        return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
      }
      if (tctHub.containsRoute(r1) && tctHub.containsRoute(r2)) {
        final sb1 = _isTatesCairnSouthbound(first, r1Db);
        final sb2 = _isTatesCairnSouthbound(second, r2Db);
        if (sb1 == sb2) {
          final dirKey = sb2 ? 'SOUTHBOUND_TO_KOWLOON_HK' : 'NORTHBOUND_TO_NT_EAST';
          final res = _applyHubDirectionRules(
            hub: tctHub,
            dirKey: dirKey,
            first: first,
            second: second,
            orig: orig,
            paymentMethod: paymentMethod,
            jointHint: jointHint,
            r1Db: r1Db,
          );
          if (res != null) return res;
        }
        return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
      }
    }

    return null;
  }

  OfficialBbiRule? _findOfficialKmbRule(
    RouteLeg first,
    RouteLeg second,
    DbRoute? r1Db,
    DbRoute? r2Db, {
    int elapsedToLeg2BoardMin = 25,
  }) {
    final candidates = _rulesByLeg1[first.routeNo];
    if (candidates == null) return null;
    OfficialBbiRule? bestRule;
    int bestSpec = -1;
    for (final rule in candidates) {
      if (rule.leg2Route != second.routeNo) continue;
      if (rule.timeLimitMinutes > 0 && elapsedToLeg2BoardMin > rule.timeLimitMinutes) {
        continue;
      }
      if (r1Db != null) {
        if (!_matchesRouteDest(r1Db, rule.leg1DestNorm)) continue;
      } else if (rule.leg1DestNorm.isNotEmpty) {
        if (!_matchesDest(_legDestHint(first, null), rule.leg1DestNorm)) continue;
      }
      if (r2Db != null) {
        if (!_matchesRouteDest(r2Db, rule.leg2DestNorm)) continue;
      } else if (rule.leg2DestNorm.isNotEmpty) {
        if (!_matchesDest(_legDestHint(second, null), rule.leg2DestNorm)) continue;
      }
      if (!_matchesInterchangeLocation(
          rule.xchangeLocation, first.toName, second.fromName)) {
        continue;
      }
      if (!_matchesKmbRemark(rule.rawRemarkTc, first, second, r1Db, r2Db)) {
        continue;
      }
      final spec = _kmbRuleSpecificity(rule);
      if (spec > bestSpec) {
        bestSpec = spec;
        bestRule = rule;
      }
    }
    return bestRule;
  }

  BbiEvaluationResult? _applyHubDirectionRules({
    required _HubConfig hub,
    required String dirKey,
    required RouteLeg first,
    required RouteLeg second,
    required double orig,
    required PaymentMethod paymentMethod,
    required String jointHint,
    required DbRoute? r1Db,
    bool isShingMunEastbound = false,
  }) {
    final rules = hub.directionRules[dirKey];
    if (rules == null) return null;

    final r1 = first.routeNo;
    final r2 = second.routeNo;
    final r2Db = _getDbRoute(second);

    for (final rule in rules) {
      // Check leg 1 match
      bool leg1Ok = false;
      if (rule.containsKey('leg1_routes')) {
        leg1Ok = hub.routeInList(r1, rule['leg1_routes'] as List<dynamic>?);
      } else if (rule.containsKey('leg1_groups')) {
        leg1Ok = hub.routeInGroups(r1, rule['leg1_groups'] as List<dynamic>?);
      } else if (rule['leg1_operator'] == 'KMB') {
        leg1Ok = first.mode == TransportMode.kmb || first.mode == TransportMode.kmbCtb;
      }
      if (!leg1Ok) continue;

      // Check leg 2 match
      bool leg2Ok = false;
      if (rule.containsKey('leg2_routes')) {
        leg2Ok = hub.routeInList(r2, rule['leg2_routes'] as List<dynamic>?);
      } else if (rule.containsKey('leg2_groups')) {
        leg2Ok = hub.routeInGroups(r2, rule['leg2_groups'] as List<dynamic>?);
      } else if (rule['leg2_operator'] == 'KMB') {
        leg2Ok = second.mode == TransportMode.kmb || second.mode == TransportMode.kmbCtb;
      }
      if (!leg2Ok) continue;

      // Check exclude_leg2_groups
      if (rule.containsKey('exclude_leg2_groups') &&
          hub.routeInGroups(r2, rule['exclude_leg2_groups'] as List<dynamic>?)) {
        continue;
      }

      // Matched rule! Compute exact adult & child leg-2 amounts.
      final modeStr = rule['mode'] as String;
      final payLabel = hub.closedInterchangeArea
          ? ''
          : (paymentMethod == PaymentMethod.octopus
              ? '八達通／電子支付'
              : '電子支付 (e度嘟/信用卡)');

      double? leg2AdultPay;
      double? leg2ChildPay;
      BbiDiscountMode appliedMode = BbiDiscountMode.fixedLeg2Fare;
      double appliedValue = 0.0;
      bool isCashback = false;
      String? customDetail;

      switch (modeStr) {
        case 'FREE_LEG2_NO_TAP':
          // Guard: at Shing Mun Tunnel, DATA.GOV.HK already stores the station top-up fare
          // (e.g. 48P westbound $5.8 vs full $14.9). Never wipe out an official top-up to $0!
          if (second.isSectionFare && second.adultFare < second.fullAdultFare - 1.5) {
            return BbiEvaluationResult(
              originalAdultFare: orig,
              discountedAdultFare: orig,
              appliedMode: BbiDiscountMode.fixedLeg2Fare,
              appliedValue: second.adultFare,
              provider: BbiStackingProvider.kmbLwb,
              source: BbiRuleSource.kmbHubMatrix,
              exactChildLeg2Amount: _round1(second.adultFare * 0.5),
              description:
                  '${hub.nameTc}轉乘補付：次程上車補付 \$${second.adultFare.toStringAsFixed(1)}（原價 \$${second.fullAdultFare.toStringAsFixed(1)}，可用現金或電子支付）',
              timeLimitMinutes: 150,
              maxInterchangeCount: 1,
            );
          }
          leg2AdultPay = 0.0;
          leg2ChildPay = 0.0;
          appliedMode = BbiDiscountMode.freeLeg2;
          appliedValue = 0.0;
          final saved = _round1(second.adultFare);
          return BbiEvaluationResult(
            originalAdultFare: orig,
            discountedAdultFare: _round1(first.adultFare),
            appliedMode: BbiDiscountMode.freeLeg2,
            appliedValue: 0.0,
            provider: BbiStackingProvider.kmbLwb,
            source: BbiRuleSource.kmbHubMatrix,
            exactChildLeg2Amount: 0.0,
            description: '${hub.nameTc}免費轉乘：次程免費（慳 \$${saved.toStringAsFixed(1)}，無須拍卡）',
            timeLimitMinutes: 150,
            maxInterchangeCount: 1,
          );

        case 'FIXED_LEG2_TOPUP_CASH_OR_CARD':
          // In DATA.GOV.HK, Shing Mun Tunnel top-up routes (e.g. 40X $1.2, 43X $1.2, 73X $2.6,
          // 278X $5.6, 263 $7.7, 269D $9.6) ALREADY store the exact station top-up fare in
          // second.adultFare (< fullAdultFare). Never deduct again from an already-discounted top-up!
          if (second.isSectionFare && second.adultFare < second.fullAdultFare - 1.5) {
            return BbiEvaluationResult(
              originalAdultFare: orig,
              discountedAdultFare: orig,
              appliedMode: BbiDiscountMode.fixedLeg2Fare,
              appliedValue: second.adultFare,
              provider: BbiStackingProvider.kmbLwb,
              source: BbiRuleSource.kmbHubMatrix,
              exactChildLeg2Amount: _round1(second.adultFare * 0.5),
              description:
                  '${hub.nameTc}轉乘補付：次程上車補付 \$${second.adultFare.toStringAsFixed(1)}（原價 \$${second.fullAdultFare.toStringAsFixed(1)}，可用現金或電子支付）',
              timeLimitMinutes: 150,
              maxInterchangeCount: 1,
            );
          }
          final topUp = _shingMunTopUpFare(
            route2No: r2,
            fare2: second.adultFare,
            isEastbound: isShingMunEastbound,
          );
          if (topUp < second.adultFare - 0.05) {
            final saved = _round1(second.adultFare - topUp);
            return BbiEvaluationResult(
              originalAdultFare: orig,
              discountedAdultFare: _round1(first.adultFare + topUp),
              appliedMode: BbiDiscountMode.fixedLeg2Fare,
              appliedValue: topUp,
              provider: BbiStackingProvider.kmbLwb,
              source: BbiRuleSource.kmbHubMatrix,
              exactChildLeg2Amount: _round1(topUp * 0.5),
              description:
                  '${hub.nameTc}轉乘優惠：次程補付 \$${topUp.toStringAsFixed(1)}（慳 \$${saved.toStringAsFixed(1)}，可用現金或電子支付）',
              timeLimitMinutes: 150,
              maxInterchangeCount: 1,
            );
          }
          return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);

        case 'FREE_LEG2':
          // Check structured exception (e.g. Tuen Mun Road westbound 59M/60M/66M -> $0.7)
          final exc = rule['exception'];
          if (exc is Map<String, dynamic>) {
            final ifLeg1In = exc['if_leg1_in'] as List<dynamic>?;
            if (ifLeg1In != null && ifLeg1In.map((e) => e.toString()).contains(r1)) {
              leg2AdultPay = (exc['leg2_adult_amount'] as num).toDouble();
              leg2ChildPay = (exc['leg2_child_amount'] as num?)?.toDouble();
              appliedMode = BbiDiscountMode.fixedLeg2Fare;
              appliedValue = leg2AdultPay;
              break;
            }
          }
          leg2AdultPay = 0.0;
          leg2ChildPay = 0.0;
          appliedMode = BbiDiscountMode.freeLeg2;
          appliedValue = 0.0;

        case 'REBATE':
          // Cashback rebate onto Octopus/e-Payment card (leg2_adult_amount is negative, e.g. -1.0, -1.1, -3.9)
          final rawAdult = (rule['leg2_adult_amount'] as num).toDouble();
          final rawChild = (rule['leg2_child_amount'] as num?)?.toDouble();
          leg2AdultPay = rawAdult; // Negative = refund!
          leg2ChildPay = rawChild;
          appliedMode = BbiDiscountMode.rebate;
          appliedValue = rawAdult.abs();
          isCashback = true;
          final netTotal = _round1(max(0.0, first.adultFare + rawAdult));
          final totalSaved = _round1(orig - netTotal);
          return BbiEvaluationResult(
            originalAdultFare: orig,
            discountedAdultFare: netTotal,
            appliedMode: BbiDiscountMode.rebate,
            appliedValue: rawAdult.abs(),
            provider: BbiStackingProvider.kmbLwb,
            source: BbiRuleSource.kmbHubMatrix,
            exactChildLeg2Amount: rawChild,
            isCashbackRebate: true,
            description:
                '$payLabel 轉乘優惠$jointHint（${hub.nameTc} · 150分鐘內）：次程免費並回贈 \$${rawAdult.abs().toStringAsFixed(1)}（共慳 \$${totalSaved.toStringAsFixed(1)}）',
            timeLimitMinutes: 150,
            maxInterchangeCount: 1,
          );

        case 'FIXED_LEG2_FARE':
          final amt = (rule['leg2_adult_amount'] as num).toDouble();
          leg2AdultPay = min(second.adultFare, amt);
          leg2ChildPay = (rule['leg2_child_amount'] as num?)?.toDouble();
          appliedMode = BbiDiscountMode.fixedLeg2Fare;
          appliedValue = leg2AdultPay;

        case 'PAY_FARE_DIFFERENCE':
          final formula = (rule['formula'] as String?) ?? '';
          if (formula.contains('leg2_full_fare - leg1_full_fare')) {
            leg2AdultPay = min(
              second.adultFare,
              max(0.0, second.fullAdultFare - first.fullAdultFare),
            );
          } else if (formula.contains('leg2_tsuen_wan_fare')) {
            leg2AdultPay = max(0.0, second.adultFare - first.adultFare);
          } else {
            // If leg 2 is boarding on a section fare at the hub (e.g. 270B $16.9 -> 900 $16.2/$22.0
            // or 89X $8.6 -> 673 $19.2/$27.9), check official KMB BBI_routeF1/B1.js first;
            // otherwise compute difference against leg2's full fare so leg 2 is NEVER wrongly wiped to $0!
            double? officialSectionLeg2Pay;
            if (second.isSectionFare) {
              final officialRule = _findOfficialKmbRule(first, second, r1Db, r2Db);
              if (officialRule != null &&
                  officialRule.mode == BbiDiscountMode.fixedDiscount &&
                  officialRule.amount < second.adultFare - 0.05) {
                officialSectionLeg2Pay = _round1(second.adultFare - officialRule.amount);
              }
            }
            if (officialSectionLeg2Pay != null) {
              leg2AdultPay = officialSectionLeg2Pay;
            } else {
              final refLeg2 = second.fullAdultFare > 0.05
                  ? second.fullAdultFare
                  : second.adultFare;
              leg2AdultPay = min(second.adultFare, max(0.0, refLeg2 - first.adultFare));
            }
          }
          appliedMode = BbiDiscountMode.payHigherLeg;
          appliedValue = leg2AdultPay;

        case 'PAY_HIGHER_LEG':
          final refLeg2 = second.fullAdultFare > 0.05
              ? second.fullAdultFare
              : second.adultFare;
          leg2AdultPay = min(second.adultFare, max(0.0, refLeg2 - first.adultFare));
          appliedMode = BbiDiscountMode.payHigherLeg;
          appliedValue = leg2AdultPay;

        case 'CONDITIONAL_DIFFERENCE':
          // Route 53 Kowloon-bound: full fare zone -> $0.3 (child $0.1), section fare -> pay difference
          if (!first.isSectionFare) {
            leg2AdultPay = 0.3;
            leg2ChildPay = 0.1;
            appliedMode = BbiDiscountMode.fixedLeg2Fare;
            appliedValue = 0.3;
          } else {
            leg2AdultPay = max(0.0, second.adultFare - first.adultFare);
            appliedMode = BbiDiscountMode.payHigherLeg;
            appliedValue = leg2AdultPay;
          }

        case 'PAY_FARE_DIFFERENCE_WITH_SURCHARGE':
          final baseDiff = max(0.0, second.adultFare - first.adultFare);
          final beforeFuTai = _isBoardedBeforeFuTaiOrFuTei(first, r1Db);
          final adultSur = beforeFuTai
              ? ((rule['adult_surcharge'] as num?)?.toDouble() ?? 0.7)
              : 0.0;
          final childSur = beforeFuTai
              ? ((rule['child_surcharge'] as num?)?.toDouble() ?? 0.3)
              : 0.0;
          leg2AdultPay = min(second.adultFare, _round1(baseDiff + adultSur));
          final childLeg1 = _round1(first.adultFare * 0.5);
          final childLeg2 = _round1(second.adultFare * 0.5);
          leg2ChildPay = min(childLeg2, _round1(max(0.0, childLeg2 - childLeg1) + childSur));
          appliedMode = BbiDiscountMode.fixedLeg2Fare;
          appliedValue = leg2AdultPay;
          if (beforeFuTai) {
            customDetail = '補付差價及富泰／虎地附加費 \$0.7（次程實付 \$${leg2AdultPay.toStringAsFixed(1)}）';
          }

        case 'FIXED_DISCOUNT':
          double discAdult;
          double? discChild;
          if (rule.containsKey('discount_adult')) {
            discAdult = (rule['discount_adult'] as num).toDouble();
            discChild = (rule['discount_child'] as num?)?.toDouble();
          } else {
            final is53 = r1 == '53';
            discAdult = (is53
                    ? (rule['discount_adult_from_53'] as num)
                    : (rule['discount_adult_default'] as num))
                .toDouble();
            discChild = (is53
                    ? (rule['discount_child_from_53'] as num?)
                    : (rule['discount_child_default'] as num?))
                ?.toDouble();
          }
          leg2AdultPay = max(0.0, second.adultFare - discAdult);
          if (discChild != null) {
            leg2ChildPay = max(0.0, _round1(second.adultFare * 0.5) - discChild);
          }
          appliedMode = BbiDiscountMode.fixedDiscount;
          appliedValue = discAdult;

        case 'MAX_DISCOUNT_OR_FREE_LEG1':
          final cap = (rule['discount_adult'] as num).toDouble();
          final disc = min(cap, first.adultFare);
          leg2AdultPay = max(0.0, second.adultFare - disc);
          appliedMode = BbiDiscountMode.fixedDiscount;
          appliedValue = disc;

        case 'MAX_DISCOUNT_OR_FREE_LEG2':
          final cap = (rule['discount_adult'] as num).toDouble();
          final disc = min(cap, second.adultFare);
          leg2AdultPay = max(0.0, second.adultFare - disc);
          appliedMode = BbiDiscountMode.fixedDiscount;
          appliedValue = disc;

        case 'MIN_OF_HIGHER_LEG_OR_FIXED_DISCOUNT':
          final capAdult = (rule['discount_cap_adult'] as num?)?.toDouble() ?? 4.2;
          final capChild = (rule['discount_cap_child'] as num?)?.toDouble() ?? 2.1;
          final refLeg2 = second.fullAdultFare > 0.05
              ? second.fullAdultFare
              : second.adultFare;
          leg2AdultPay = calculateLeg2Payable(
            leg1Paid: first.adultFare,
            leg2BaseFare: second.adultFare,
            leg2FullFare: refLeg2,
            discountMode: BbiDiscountMode.minOfHigherOrFixedDiscount,
            discountValue: capAdult,
          );
          final childLeg1 = _round1(first.adultFare * 0.5);
          final childLeg2 = _round1(second.adultFare * 0.5);
          final childLeg2Full = _round1(refLeg2 * 0.5);
          leg2ChildPay = calculateLeg2Payable(
            leg1Paid: childLeg1,
            leg2BaseFare: childLeg2,
            leg2FullFare: childLeg2Full,
            discountMode: BbiDiscountMode.minOfHigherOrFixedDiscount,
            discountValue: capChild,
          );
          appliedMode = BbiDiscountMode.minOfHigherOrFixedDiscount;
          appliedValue = capAdult;

        default:
          continue;
      }

      leg2AdultPay = _round1(max(0.0, leg2AdultPay));
      final disc = _round1(max(0.0, second.adultFare - leg2AdultPay));
      if (disc > 0.05) {
        final detail = customDetail ??
            (leg2AdultPay <= 0.05
                ? '次程免費（慳 \$${disc.toStringAsFixed(1)}）'
                : '第二程減 \$${disc.toStringAsFixed(1)}（次程補付 \$${leg2AdultPay.toStringAsFixed(1)}）');
        return BbiEvaluationResult(
          originalAdultFare: orig,
          discountedAdultFare: _round1(first.adultFare + leg2AdultPay),
          appliedMode: appliedMode,
          appliedValue: appliedValue,
          provider: BbiStackingProvider.kmbLwb,
          source: BbiRuleSource.kmbHubMatrix,
          exactChildLeg2Amount: leg2ChildPay != null ? _round1(leg2ChildPay) : null,
          isCashbackRebate: isCashback,
          description: '$payLabel 轉乘優惠$jointHint（${hub.nameTc} · 150分鐘內）：$detail',
          timeLimitMinutes: 150,
          maxInterchangeCount: 1,
        );
      }
      return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
    }
    return null;
  }

  /// Evaluate ALL official BBI schemes with all 7 pre-validation checks:
  /// 1. Payment method & cross-operator Octopus-only check
  /// 2. Same-route & same-slash-group exclusion (with Shing Mun closed-area override)
  /// Merges consecutive non-AEL MTR transit legs (separated only by in-station
  /// transfer/tunnel walk legs or directly adjacent) into a single logical
  /// [RouteLeg] for BBI pairing and fare calculation without mutating [legs].
  static List<({RouteLeg leg, int startIdx, int endIdx})> mergeConsecutiveMtrLegs(
    List<RouteLeg> legs,
  ) {
    final result = <({RouteLeg leg, int startIdx, int endIdx})>[];
    for (int i = 0; i < legs.length; i++) {
      final cur = legs[i];
      if (cur.mode == TransportMode.walk) continue;

      if (result.isNotEmpty &&
          result.last.leg.mode == TransportMode.mtr &&
          cur.mode == TransportMode.mtr &&
          result.last.leg.mtrLine != 'AEL' &&
          cur.mtrLine != 'AEL') {
        final prev = result.last;
        final between = legs.sublist(prev.endIdx + 1, i);
        final allWalkBetween =
            between.every((l) => l.mode == TransportMode.walk);
        if (allWalkBetween) {
          final walkMin = between.fold<int>(0, (s, l) => s + l.durationMin);
          final prevLeg = prev.leg;
          final merged = RouteLeg(
            mode: TransportMode.mtr,
            routeIdx: prevLeg.routeIdx,
            stopIdx: prevLeg.stopIdx,
            routeNo: prevLeg.routeNo,
            routeDisplay: prevLeg.routeDisplay,
            fromName: prevLeg.fromName,
            toName: cur.toName,
            stopsCount: prevLeg.stopsCount + cur.stopsCount,
            durationMin: prevLeg.durationMin + walkMin + cur.durationMin,
            adultFare: prevLeg.adultFare,
            fullAdultFare: prevLeg.fullAdultFare,
            note: prevLeg.note,
            stopId: prevLeg.stopId,
            bound: prevLeg.bound,
            serviceType: prevLeg.serviceType,
            gtfsId: prevLeg.gtfsId,
            mtrLine: prevLeg.mtrLine,
            mtrFromSta: prevLeg.mtrFromSta,
            mtrToSta: cur.mtrToSta ?? prevLeg.mtrToSta,
            exactMtrFare: prevLeg.exactMtrFare ?? cur.exactMtrFare,
            etas: prevLeg.etas,
          );
          result[result.length - 1] = (
            leg: merged,
            startIdx: prev.startIdx,
            endIdx: i,
          );
          continue;
        }
      }

      result.add((leg: cur, startIdx: i, endIdx: i));
    }
    return result;
  }

  /// 3. Strict F/B direction matching
  /// 4. Exact interchange hub / stop validation (`xchange` + Schema 2026.1 hubs)
  /// 5. LWB local section-fare & boarding-zone remark guard
  /// 6. Pay-the-difference, Tate's Cairn min-of-higher-or-$4.20, & section-fare invariants
  /// 7. Time limit & consecutive interchange count metadata
  BbiEvaluationResult evaluate({
    required List<RouteLeg> legs,
    required PaymentMethod paymentMethod,
  }) {
    final rawTransit = legs.where((l) => l.mode != TransportMode.walk).toList();
    final orig = _round1(rawTransit.fold<double>(0.0, (sum, l) => sum + l.adultFare));

    final mergedTransit = mergeConsecutiveMtrLegs(legs);
    if (mergedTransit.length < 2) {
      return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
    }

    final first = mergedTransit[0].leg;
    final second = mergedTransit[1].leg;
    final r1Db = _getDbRoute(first);
    final r2Db = _getDbRoute(second);

    // Pre-check 7: Calculate elapsed time from Leg 1 boarding tap to Leg 2 boarding tap
    // Includes leg 1 ride duration + transfer walking duration + expected wait for leg 2.
    final idx1End = mergedTransit[0].endIdx;
    final idx2Start = mergedTransit[1].startIdx;
    final int transferLegDurationMin = (idx2Start > idx1End + 1)
        ? legs
            .sublist(idx1End + 1, idx2Start)
            .fold<int>(0, (s, l) => s + l.durationMin)
        : 5;
    final int leg2WaitMin = second.mode == TransportMode.mtr
        ? _leg2WaitMtr
        : (second.mode == TransportMode.gmb ? _leg2WaitGmb : _leg2WaitBusLrt);
    final int elapsedToLeg2BoardMin =
        first.durationMin + transferLegDurationMin + leg2WaitMin;

    bool isKmbFamily(TransportMode m) =>
        m == TransportMode.kmb ||
        m == TransportMode.lwb ||
        m == TransportMode.kmbCtb;

    // ==================== SCHEME A: SCHEMA 2026.1 5 MAJOR KMB HUB MATRICES ====================
    // Evaluated BEFORE global same-route check because Shing Mun Tunnel closed area allows same-route override.
    if (isKmbFamily(first.mode) && isKmbFamily(second.mode)) {
      final hubRes = _evaluateSchema2026Hub(
        first: first,
        second: second,
        orig: orig,
        paymentMethod: paymentMethod,
        r1Db: r1Db,
        r2Db: r2Db,
        elapsedToLeg2BoardMin: elapsedToLeg2BoardMin,
      );
      if (hubRes != null) return hubRes;
    }

    // Pre-check 2: Same route number never receives KMB/LWB BBI outside closed Shing Mun interchange
    if (first.mode == second.mode &&
        first.mode != TransportMode.mtr &&
        first.routeNo == second.routeNo) {
      return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
    }

    // ==================== SCHEME A2: OFFICIAL LRT / MTR BUS / NLB INTERCHANGE DISCOUNTS ====================
    if (paymentMethod == PaymentMethod.octopus) {
      // 1. MTR Bus <-> MTR or Light Rail: FREE MTR Bus ride within 60 mins on Octopus
      final isMtrBusRail =
          (first.mode == TransportMode.mtrBus &&
              (second.mode == TransportMode.mtr || second.mode == TransportMode.lrt)) ||
          (second.mode == TransportMode.mtrBus &&
              (first.mode == TransportMode.mtr || first.mode == TransportMode.lrt));
      if (isMtrBusRail && elapsedToLeg2BoardMin <= 60) {
        final busLeg = first.mode == TransportMode.mtrBus ? first : second;
        final saved = _round1(busLeg.adultFare);
        if (saved > 0.05) {
          return BbiEvaluationResult(
            originalAdultFare: orig,
            discountedAdultFare: _round1(max(0.0, orig - saved)),
            description:
                '八達通轉乘優惠（港鐵巴士免費轉乘港鐵／輕鐵，慳 \$${saved.toStringAsFixed(1)}）',
            appliedMode: BbiDiscountMode.freeLeg2,
            appliedValue: saved,
            concessionAppliedValue: saved,
            provider: BbiStackingProvider.mtr,
            source: BbiRuleSource.mtrCrossOperator,
            timeLimitMinutes: 60,
          );
        }
      }

      // 2. Light Rail <-> MTR (Tuen Ma Line): Free Light Rail ride (up to $5.4) within 30 mins on Octopus
      final isLrtMtr =
          (first.mode == TransportMode.lrt && second.mode == TransportMode.mtr) ||
          (second.mode == TransportMode.lrt && first.mode == TransportMode.mtr);
      if (isLrtMtr && elapsedToLeg2BoardMin <= 30) {
        final lrtLeg = first.mode == TransportMode.lrt ? first : second;
        final saved = _round1(min(lrtLeg.adultFare, 5.4));
        if (saved > 0.05) {
          return BbiEvaluationResult(
            originalAdultFare: orig,
            discountedAdultFare: _round1(max(0.0, orig - saved)),
            description:
                '八達通轉乘優惠（輕鐵免費轉乘港鐵，慳 \$${saved.toStringAsFixed(1)}）',
            appliedMode: BbiDiscountMode.fixedDiscount,
            appliedValue: saved,
            concessionAppliedValue: saved,
            provider: BbiStackingProvider.mtr,
            source: BbiRuleSource.mtrCrossOperator,
            timeLimitMinutes: 30,
          );
        }
      }

      // 3. Light Rail <-> Light Rail: Free interchange on Octopus within 30 mins
      if (first.mode == TransportMode.lrt &&
          second.mode == TransportMode.lrt &&
          elapsedToLeg2BoardMin <= 30) {
        final saved = _round1(second.adultFare);
        if (saved > 0.05) {
          return BbiEvaluationResult(
            originalAdultFare: orig,
            discountedAdultFare: _round1(max(0.0, orig - saved)),
            description:
                '八達通輕鐵同車程免費轉乘（第二程免費，慳 \$${saved.toStringAsFixed(1)}）',
            appliedMode: BbiDiscountMode.freeLeg2,
            appliedValue: saved,
            concessionAppliedValue: saved,
            provider: BbiStackingProvider.mtr,
            source: BbiRuleSource.mtrCrossOperator,
            timeLimitMinutes: 30,
          );
        }
      }

      // 4. NLB (新大嶼山巴士) Tung Chung / Lantau feeder BBI
      if (first.mode == TransportMode.nlb &&
          second.mode == TransportMode.nlb &&
          first.routeNo != second.routeNo &&
          elapsedToLeg2BoardMin <= _nlbTimeLimit) {
        final validNlbPair =
            (_nlbTcFeeders.contains(first.routeNo) && _nlbSouthLantau.contains(second.routeNo)) ||
            (_nlbSouthLantau.contains(first.routeNo) && _nlbTcFeeders.contains(second.routeNo));
        if (validNlbPair) {
          final saved = _round1(min(second.adultFare, _nlbDiscount));
          if (saved > 0.05) {
            return BbiEvaluationResult(
              originalAdultFare: orig,
              discountedAdultFare: _round1(max(0.0, orig - saved)),
              description:
                  '嶼巴八達通轉乘優惠（$_nlbTimeLimit分鐘內，第二程減 \$${saved.toStringAsFixed(1)}）',
              appliedMode: BbiDiscountMode.fixedDiscount,
              appliedValue: saved,
              concessionAppliedValue: saved,
              provider: BbiStackingProvider.kmbLwb,
              source: BbiRuleSource.hkBusWiki,
              timeLimitMinutes: _nlbTimeLimit,
            );
          }
        }
      }
    }

    // ==================== SCHEME B: OFFICIAL KMB BBI_routeF1/B1.js (106,777 RULES) ====================
    if (isKmbFamily(first.mode) && isKmbFamily(second.mode)) {
      final lwbInvolved =
          first.mode == TransportMode.lwb || second.mode == TransportMode.lwb;

      // Pre-check 5a: LWB Airport/Lantau routes ONLY qualify for KMB<->LWB BBI when paying
      // Airport/Lantau fare — NEVER on short local NT section fares (e.g. A34 $6.8 in Tuen Mun)!
      if (lwbInvolved) {
        final lwbLeg = first.mode == TransportMode.lwb ? first : second;
        if (lwbLeg.fullAdultFare > 0.05 &&
            lwbLeg.adultFare < lwbLeg.fullAdultFare * 0.75) {
          return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
        }
      }

      // Lookup most specific official rule from BBI_routeF1.js + BBI_routeB1.js
      final matchedRule = _findOfficialKmbRule(
        first,
        second,
        r1Db,
        r2Db,
        elapsedToLeg2BoardMin: elapsedToLeg2BoardMin,
      );

      if (matchedRule != null) {
        final isJoint =
            first.mode == TransportMode.kmbCtb || second.mode == TransportMode.kmbCtb;
        final payLabel = paymentMethod == PaymentMethod.octopus
            ? '八達通／電子支付'
            : '電子支付 (e度嘟/信用卡)';
        final jointHint = isJoint
            ? (paymentMethod == PaymentMethod.ePayment
                ? '（限九巴班次 · 電子支付須兩程均搭同一巴士公司班次）'
                : '（限九巴班次）')
            : '';
        final timeHint = '${matchedRule.timeLimitMinutes}分鐘內';
        final opPrefix = '$payLabel 轉乘優惠$jointHint';

        double leg2Pay = calculateLeg2Payable(
          leg1Paid: first.adultFare,
          leg2BaseFare: second.adultFare,
          discountMode: matchedRule.mode,
          discountValue: matchedRule.amount,
          isJoyYouOrDisabled: false,
          provider: BbiStackingProvider.kmbLwb,
        );

        // Pre-check 6: Section-fare & Pay-the-Difference Safety Invariants
        double disc = _round1(max(0.0, second.adultFare - leg2Pay));

        if (first.isSectionFare || lwbInvolved) {
          disc = _round1(min(disc, first.adultFare));
        }

        // Guard 6b: Pay-the-difference scheme (D ≈ first.fullAdultFare, second.fullAdultFare > first.fullAdultFare)
        // ensures combined total >= max(first.adultFare, second.fullAdultFare).
        if (matchedRule.mode == BbiDiscountMode.fixedDiscount &&
            matchedRule.amount >= 4.5 &&
            (matchedRule.amount - first.fullAdultFare).abs() <= 0.9 &&
            second.fullAdultFare > first.fullAdultFare + 0.05) {
          final minCombined = max(first.adultFare, second.fullAdultFare);
          disc = _round1(min(disc, max(0.0, orig - minCombined)));
        }

        // Guard 6d: On a FIXED_DISCOUNT rule, if leg 2 is boarding on a cheaper section fare
        // while leg 2's full fare exceeds leg 1's paid fare, never wipe leg 2 completely to $0
        // below max(first.adultFare, second.fullAdultFare).
        if (matchedRule.mode == BbiDiscountMode.fixedDiscount &&
            second.isSectionFare &&
            second.fullAdultFare > first.adultFare + 0.05 &&
            second.adultFare - disc <= 0.05) {
          final minCombined = max(first.adultFare, second.fullAdultFare);
          disc = _round1(min(disc, max(0.0, orig - minCombined)));
        }

        // Guard 6e: On a FREE_LEG2 rule outside designated tunnel/highway interchanges (e.g.
        // KMB F1 data quirk on 88K $5.4 -> 87B $7.8), or when leg 1 paid a cheap local section
        // fare (< 75% full fare), never wipe out a more expensive leg 2 completely to $0.
        if (matchedRule.mode == BbiDiscountMode.freeLeg2 &&
            second.adultFare > first.adultFare + 0.5) {
          final leg1ShortSection = first.isSectionFare &&
              first.fullAdultFare > 0.05 &&
              first.adultFare < first.fullAdultFare * 0.75;
          final isMajorTunnel = matchedRule.xchangeLocation.contains('啟隧') ||
              matchedRule.xchangeLocation.contains('隧道') ||
              matchedRule.xchangeLocation.contains('屯門公路') ||
              matchedRule.xchangeLocation.contains('青沙公路');
          if (leg1ShortSection || (!second.isSectionFare && !isMajorTunnel)) {
            disc = _round1(min(disc, first.adultFare));
          }
        }

        if (matchedRule.mode == BbiDiscountMode.combinedFareCap &&
            matchedRule.amount < first.adultFare - 0.05) {
          disc = 0.0;
        }

        disc = _round1(min(second.adultFare, max(0.0, disc)));
        if (disc > 0.05) {
          final netLeg2 = _round1(second.adultFare - disc);
          final hubTag = matchedRule.xchangeLocation.isNotEmpty
              ? '（${matchedRule.xchangeLocation} · $timeHint）'
              : '（$timeHint）';
          final detail = netLeg2 <= 0.05
              ? '次程免費（慳 \$${disc.toStringAsFixed(1)}）'
              : (matchedRule.mode == BbiDiscountMode.combinedFareCap
                  ? '兩程合共 \$${_round1(orig - disc).toStringAsFixed(1)}（慳 \$${disc.toStringAsFixed(1)}）'
                  : '第二程減 \$${disc.toStringAsFixed(1)}（次程補付 \$${netLeg2.toStringAsFixed(1)}）');

          return BbiEvaluationResult(
            originalAdultFare: orig,
            discountedAdultFare: _round1(orig - disc),
            appliedMode: BbiDiscountMode.fixedLeg2Fare,
            appliedValue: netLeg2,
            provider: BbiStackingProvider.kmbLwb,
            source: BbiRuleSource.officialKmb,
            description: '$opPrefix$hubTag：$detail',
            timeLimitMinutes: matchedRule.timeLimitMinutes,
            maxInterchangeCount: matchedRule.maxInterchangeCount,
          );
        }
      }

      // Fall through to Hong Kong Bus Wiki BBI rules for KMB/LWB tunnel hubs not covered above
      // (e.g. 將軍澳隧道, 將藍隧道, 海底隧道, 東區海底隧道, 西區海底隧道, 青嶼幹線, 屯門赤鱲角隧道)
      final wikiKmbRes = _evaluateHkBusWiki(
        first: first,
        second: second,
        orig: orig,
        paymentMethod: paymentMethod,
        r1Db: r1Db,
        r2Db: r2Db,
        elapsedToLeg2BoardMin: elapsedToLeg2BoardMin,
      );
      if (wikiKmbRes != null) return wikiKmbRes;

      return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
    }

    // ==================== SCHEME W: HONG KONG BUS WIKI (CTB / JOINT / HUBS / TRAM / AMS GMB / MTR) ====================
    final wikiRes = _evaluateHkBusWiki(
      first: first,
      second: second,
      orig: orig,
      paymentMethod: paymentMethod,
      r1Db: r1Db,
      r2Db: r2Db,
      elapsedToLeg2BoardMin: elapsedToLeg2BoardMin,
    );
    if (wikiRes != null) return wikiRes;

    // ==================== SCHEME C: CROSS-OPERATOR OCTOPUS ONLY ====================
    if (paymentMethod != PaymentMethod.octopus) {
      return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
    }

    // Airport Express (AEL) is treated as an independent fare system separate from domestic MTR.
    // C2. MTR <-> Specified KMB / CTB / GMB Octopus Interchange Schemes (90 min)
    final busAndMtr = (first.mode == TransportMode.mtr && second.mode != TransportMode.mtr) ||
        (second.mode == TransportMode.mtr && first.mode != TransportMode.mtr);
    if (busAndMtr && elapsedToLeg2BoardMin <= 90) {
      final mtrLeg = first.mode == TransportMode.mtr ? first : second;
      final otherLeg = first.mode == TransportMode.mtr ? second : first;
      final isAel = mtrLeg.mtrLine == 'AEL';

      if (!isAel) {
        final stationLabel = first.mode == TransportMode.mtr ? first.toName : second.fromName;

        // Official MTR <-> HK Green Minibuses (90 min, Octopus only)
        // Base discount $0.5; specified station+route pairs have higher adult Octopus discount
        // while non-adult Octopus categories remain $0.5.
        if (otherLeg.mode == TransportMode.gmb) {
          const specifiedAdultDiscounts = <(String, String), double>{
            ('海洋公園', '52'): 1.0, // 若小巴車費低於 $8.1 則 $0.5
            ('黃竹坑', '4M'): 0.7,
            ('黃竹坑', '5M'): 0.7,
            ('何文田', '8M'): 1.0,
            ('上水', '508'): 0.6,
          };
          final routeUpper = otherLeg.routeNo.trim().toUpperCase();
          double targetAdultDisc = 0.5;
          bool isSpecifiedEnhanced = false;
          for (final entry in specifiedAdultDiscounts.entries) {
            final (staKey, rNo) = entry.key;
            if (routeUpper == rNo && stationLabel.contains(staKey)) {
              if (staKey == '海洋公園' && rNo == '52' && otherLeg.adultFare < 8.1) {
                targetAdultDisc = 0.5;
              } else {
                targetAdultDisc = entry.value;
                isSpecifiedEnhanced = targetAdultDisc > 0.5;
              }
              break;
            }
          }
          final cap = min(mtrLeg.adultFare, otherLeg.adultFare);
          final disc = _round1(min(targetAdultDisc, cap));
          final concessionDisc = _round1(min(0.5, cap));
          if (disc > 0.05) {
            return BbiEvaluationResult(
              originalAdultFare: orig,
              discountedAdultFare: _round1(orig - disc),
              appliedMode: BbiDiscountMode.rebate,
              appliedValue: disc,
              concessionAppliedValue: concessionDisc,
              provider: BbiStackingProvider.mtr,
              source: BbiRuleSource.mtrCrossOperator,
              adultOnly: false,
              description: isSpecifiedEnhanced
                  ? '八達通港鐵↔專線小巴指定路線轉乘優惠（90分鐘內）：成人減 \$${disc.toStringAsFixed(1)}（其他八達通減 \$0.5）'
                  : '八達通港鐵↔專線小巴轉乘優惠（90分鐘內）：減 \$${disc.toStringAsFixed(1)}',
              timeLimitMinutes: 90,
              maxInterchangeCount: 1,
            );
          }
        }

        // Official MTR <-> KMB 19 (Diamond Hill) / 72K (Tai Wo): $1.0 Adult Octopus
        if (otherLeg.mode == TransportMode.kmb) {
          final is19Dh = otherLeg.routeNo == '19' && stationLabel.contains('鑽石山');
          final is72kTw = otherLeg.routeNo == '72K' && stationLabel.contains('太和');
          if (is19Dh || is72kTw) {
            const disc = 1.0;
            return BbiEvaluationResult(
              originalAdultFare: orig,
              discountedAdultFare: _round1(max(0.0, orig - disc)),
              appliedMode: BbiDiscountMode.rebate,
              appliedValue: disc,
              provider: BbiStackingProvider.mtr,
              source: BbiRuleSource.mtrCrossOperator,
              adultOnly: true,
              description: '成人八達通港鐵↔九巴 ${otherLeg.routeNo} 轉乘優惠（90分鐘內）：減 \$1.0',
              timeLimitMinutes: 90,
              maxInterchangeCount: 1,
            );
          }
        }

        // Official MTR <-> CTB 22/22M (Kai Tak / Sung Wong Toi) & 581 (Ma On Shan / Wu Kai Sha): $0.6
        // & 792M (Tseung Kwan O / Tiu Keng Leng): $1.0
        if (otherLeg.mode == TransportMode.ctb) {
          final is22Kt = (otherLeg.routeNo == '22' || otherLeg.routeNo == '22M') &&
              (stationLabel.contains('啟德') || stationLabel.contains('宋皇臺'));
          final is581Mos = otherLeg.routeNo == '581' &&
              (stationLabel.contains('馬鞍山') || stationLabel.contains('烏溪沙'));
          final is792mTko = otherLeg.routeNo == '792M' &&
              (stationLabel.contains('將軍澳') || stationLabel.contains('調景嶺'));
          if (is22Kt || is581Mos || is792mTko) {
            final disc = is792mTko ? 1.0 : 0.6;
            return BbiEvaluationResult(
              originalAdultFare: orig,
              discountedAdultFare: _round1(max(0.0, orig - disc)),
              appliedMode: BbiDiscountMode.rebate,
              appliedValue: disc,
              provider: BbiStackingProvider.mtr,
              source: BbiRuleSource.mtrCrossOperator,
              adultOnly: true,
              description:
                  '成人八達通港鐵↔城巴 ${otherLeg.routeNo} 轉乘優惠（90分鐘內）：減 \$${disc.toStringAsFixed(1)}',
              timeLimitMinutes: 90,
              maxInterchangeCount: 1,
            );
          }
        }
      }
    }

    return BbiEvaluationResult(originalAdultFare: orig, discountedAdultFare: orig);
  }

  // ==================== HONG KONG BUS WIKI BBI EVALUATOR ====================

  static bool _wikiOpMatches(
    int wikiOp,
    TransportMode mode, {
    String routeNo = '',
  }) {
    if (mode == TransportMode.tram || routeNo == 'TRAM') return wikiOp == 4;
    switch (wikiOp) {
      case 0: // ANY_BUS (e.g. joint CHT/EHC/WHC)
        return mode == TransportMode.kmb ||
            mode == TransportMode.ctb ||
            mode == TransportMode.kmbCtb ||
            mode == TransportMode.lwb;
      case 1: // KMB
        return mode == TransportMode.kmb || mode == TransportMode.kmbCtb;
      case 2: // CTB
        return mode == TransportMode.ctb || mode == TransportMode.kmbCtb;
      case 3: // LWB
        return mode == TransportMode.lwb;
      case 4: // TRAM (香港電車)
        return mode == TransportMode.tram || routeNo == 'TRAM';
      case 5: // GMB
        return mode == TransportMode.gmb;
      case 6: // MTR
        return mode == TransportMode.mtr;
      default:
        return false;
    }
  }

  static bool _isHkIslandDest(RouteLeg leg, DbRoute? r) {
    if (leg.mode == TransportMode.tram) return true;
    if (r != null && r.stopIndices.isNotEmpty) {
      final last = TransitDatabase.instance.stops[r.stopIndices.last];
      return last.lat < 22.295;
    }
    final d = _legDestHint(leg, r);
    const hki = [
      '中環', '金鐘', '灣仔', '銅鑼灣', '天后', '北角', '鰂魚涌', '太古', '西灣河',
      '筲箕灣', '柴灣', '小西灣', '杏花邨', '堅尼地城', '上環', '西環', '石塘咀',
      '香港仔', '鴨脷洲', '海怡', '赤柱', '淺水灣', '跑馬地', '數碼港', '華富',
      '華貴', '置富', '利東', '會展', '港澳碼頭', '交易廣場', '摩星嶺', '山頂',
      '嘉亨灣', '石排灣', '黃竹坑', '田灣', '深灣', '薄扶林', '瑪麗醫院', '香港大學',
      '半山', '耀東', '寶馬山', '大坑', '碧瑤灣', '貝沙灣', '海洋公園', '康怡',
      '石澳', '大潭', '興華', '漁灣', '翠灣', '南區', '堅道', '香港大球場', '東院道',
    ];
    return hki.any(d.contains);
  }

  static bool _isTkoDest(RouteLeg leg, DbRoute? r) {
    if (r != null && r.stopIndices.isNotEmpty) {
      final last = TransitDatabase.instance.stops[r.stopIndices.last];
      if (last.lat < 22.332 && last.lng > 114.245) return true;
    }
    final d = _legDestHint(leg, r);
    const tko = ['將軍澳', '尚德', '調景嶺', '坑口', '寶林', '寶琳', '康城', '清水灣', '彩明', '翠林', '康盛', '景林', '厚德', '西貢'];
    return tko.any(d.contains);
  }

  static bool _isNtEastDest(RouteLeg leg, DbRoute? r) {
    if (r != null && r.stopIndices.isNotEmpty) {
      final last = TransitDatabase.instance.stops[r.stopIndices.last];
      if (last.lat > 22.365 && last.lng > 114.12) return true;
    }
    final d = _legDestHint(leg, r);
    const nte = [
      '沙田', '大圍', '馬鞍山', '烏溪沙', '大埔', '粉嶺', '上水', '皇后山', '西沙',
      '水泉澳', '火炭', '科學園', '碩門', '愉翠', '廣源', '顯徑', '禾輋', '泥涌',
      '白石角', '耀安', '錦英', '利安', '頌安', '第一城', '博康', '秦石', '穗禾',
    ];
    return nte.any(d.contains);
  }

  static bool _isLantauWestDest(RouteLeg leg, DbRoute? r) {
    if (r != null && r.stopIndices.isNotEmpty) {
      return TransitDatabase.instance.stops[r.stopIndices.last].lng <= 114.04;
    }
    final d = _legDestHint(leg, r);
    return ['機場', '東涌', '港珠澳', '博覽館', '逸東', '滿東', '迪士尼', '航天城', '迎東']
        .any(d.contains);
  }

  static bool _matchesWikiDirection(
    String dirHint,
    RouteLeg first,
    RouteLeg second,
    DbRoute? r1Db,
    DbRoute? r2Db,
  ) {
    if (dirHint.isEmpty) return true;
    final db = TransitDatabase.instance;

    // 0. Opposite-direction requirement (相反方向)
    if (dirHint == '相反方向') {
      if (identical(first, second)) return true; // For single-route display query
      if (first.toName.contains('大欖隧道') || second.fromName.contains('大欖隧道')) {
        return _isTaiLamEastbound(first, r1Db) != _isTaiLamEastbound(second, r2Db);
      }
      if (_isHkIslandDest(first, r1Db) != _isHkIslandDest(second, r2Db)) return true;
      if (_isNtEastDest(first, r1Db) != _isNtEastDest(second, r2Db)) return true;
      if (_isTkoDest(first, r1Db) != _isTkoDest(second, r2Db)) return true;
      if (_isLantauWestDest(first, r1Db) != _isLantauWestDest(second, r2Db)) return true;
      if (r1Db != null &&
          r2Db != null &&
          r1Db.stopIndices.length >= 2 &&
          r2Db.stopIndices.length >= 2) {
        final a0 = db.stops[r1Db.stopIndices.first];
        final a1 = db.stops[r1Db.stopIndices.last];
        final b0 = db.stops[r2Db.stopIndices.first];
        final b1 = db.stops[r2Db.stopIndices.last];
        final dot = (a1.lat - a0.lat) * (b1.lat - b0.lat) +
            (a1.lng - a0.lng) * (b1.lng - b0.lng);
        return dot < 0;
      }
      return _legDestHint(first, r1Db) != _legDestHint(second, r2Db);
    }

    // 1. Tate's Cairn Tunnel (大老山隧道) Northbound vs Southbound
    if (dirHint.contains('往沙田／北區／西沙') || dirHint == '往新界東') {
      return _isNtEastDest(first, r1Db) && _isNtEastDest(second, r2Db);
    }
    if (dirHint.contains('往港島／九龍／將軍澳') ||
        dirHint == '往港島／九龍方向' ||
        dirHint == '往九龍／新界西／港島') {
      return !_isNtEastDest(first, r1Db) && !_isNtEastDest(second, r2Db);
    }

    // 2. Cross-harbour Hong Kong Island vs Kowloon/NT (including 港島往九龍／新界!)
    if (dirHint == '往港島' ||
        dirHint == '往港島方向' ||
        dirHint.contains('新界／九龍往港島')) {
      return _isHkIslandDest(first, r1Db) && _isHkIslandDest(second, r2Db);
    }
    if (dirHint == '往九龍新界' ||
        dirHint == '往九龍／新界' ||
        dirHint == '港島往九龍／新界' ||
        dirHint == '往新界方向') {
      if (first.mode == TransportMode.tram) {
        return !_isHkIslandDest(second, r2Db);
      }
      return !_isHkIslandDest(first, r1Db) && !_isHkIslandDest(second, r2Db);
    }

    // 3. Tseung Kwan O Tunnel direction (將軍澳方向 vs 往港島／九龍／沙田／大嶼山／荃灣／大埔方向)
    if (dirHint == '將軍澳方向') {
      return _isTkoDest(first, r1Db) && _isTkoDest(second, r2Db);
    }
    if (dirHint.contains('九龍') &&
        dirHint.contains('方向') &&
        !dirHint.contains('將軍澳') &&
        !dirHint.contains('往港島')) {
      return !_isTkoDest(first, r1Db) && !_isTkoDest(second, r2Db);
    }

    // 4. Northbound / Southbound (Aberdeen Tunnel / Queen Mary Hospital)
    if (dirHint == '北行' || dirHint == '南行') {
      bool? isNorth(RouteLeg leg, DbRoute? r) {
        if (r != null && r.stopIndices.length >= 2) {
          final s0 = db.stops[r.stopIndices.first];
          final sN = db.stops[r.stopIndices.last];
          if ((sN.lat - s0.lat).abs() > 0.004) return sN.lat > s0.lat;
        }
        final d = _legDestHint(leg, r);
        const southKeys = [
          '香港仔', '鴨脷洲', '海怡', '華富', '華貴', '數碼港', '置富', '利東',
          '赤柱', '淺水灣', '深灣', '黃竹坑', '田灣', '石排灣', '海洋公園',
        ];
        if (southKeys.any(d.contains)) return false;
        const northKeys = [
          '中環', '金鐘', '灣仔', '銅鑼灣', '天后', '北角', '筲箕灣', '柴灣',
          '小西灣', '跑馬地', '蘇屋', '旺角', '尖沙咀', '長沙灣', '大角咀',
          '堅尼地城', '上環', '紅磡', '何文田',
        ];
        if (northKeys.any(d.contains)) return true;
        return null;
      }
      final n1 = isNorth(first, r1Db);
      final n2 = isNorth(second, r2Db);
      if (dirHint == '北行') {
        return (n1 ?? true) && (n2 ?? true);
      } else {
        return !(n1 ?? false) && !(n2 ?? false);
      }
    }

    // 5. Lantau Link / TMCLKL / LWB Airport Eastbound vs Westbound
    if (dirHint.startsWith('西行') ||
        dirHint.contains('往東涌／機場') ||
        dirHint.contains('往機場') ||
        dirHint.contains('往東涌')) {
      // Also handle explicit route hint like "A31線（往機場..." or "E31線（往東涌..."
      final routeMatch = RegExp(r'^([A-Z0-9]+)線（往([^（）]+)').firstMatch(dirHint);
      if (routeMatch != null) {
        final targetRoute = routeMatch.group(1)!;
        final targetDest = _coreStopToken(routeMatch.group(2)!);
        if (first.routeNo == targetRoute &&
            !_legDestHint(first, r1Db).contains(targetDest)) {
          return false;
        }
        if (second.routeNo == targetRoute &&
            !_legDestHint(second, r2Db).contains(targetDest)) {
          return false;
        }
        return true;
      }
      return _isLantauWestDest(first, r1Db) && _isLantauWestDest(second, r2Db);
    }
    if (dirHint.startsWith('東行') ||
        dirHint.contains('往新界西北／北區') ||
        dirHint.contains('往荃灣') ||
        dirHint.contains('往耀安')) {
      final routeMatch = RegExp(r'^([A-Z0-9]+)線（往([^（）]+)').firstMatch(dirHint);
      if (routeMatch != null) {
        final targetRoute = routeMatch.group(1)!;
        final targetDest = _coreStopToken(routeMatch.group(2)!);
        if (first.routeNo == targetRoute &&
            !_legDestHint(first, r1Db).contains(targetDest)) {
          return false;
        }
        if (second.routeNo == targetRoute &&
            !_legDestHint(second, r2Db).contains(targetDest)) {
          return false;
        }
        return true;
      }
      return !_isLantauWestDest(first, r1Db) && !_isLantauWestDest(second, r2Db);
    }

    // 6. Specific HK Island local direction hints (往耀東邨 / 往寶馬山 / 由耀東邨 / 由寶馬山)
    if (dirHint == '往耀東邨' || dirHint == '往寶馬山') {
      final kw = dirHint.substring(1, 3);
      return _legDestHint(first, r1Db).contains(kw) ||
          _legDestHint(second, r2Db).contains(kw);
    }
    if (dirHint == '由耀東邨' || dirHint == '由寶馬山') {
      final kw = dirHint.substring(1, 3);
      final o1 = r1Db?.origZh ?? first.fromName;
      final o2 = r2Db?.origZh ?? second.fromName;
      return o1.contains(kw) ||
          first.fromName.contains(kw) ||
          o2.contains(kw) ||
          second.fromName.contains(kw) ||
          (r1Db != null && _isCircularDbRoute(r1Db) && r1Db.destZh.contains(kw));
    }

    // 7. Generic route-prefixed direction hint: "<RouteNo>線（往<Dest>方向）"
    final routeMatch = RegExp(r'^([A-Z0-9]+)線（往([^（）]+)').firstMatch(dirHint);
    if (routeMatch != null) {
      final targetRoute = routeMatch.group(1)!;
      final targetDest = _coreStopToken(routeMatch.group(2)!);
      if (first.routeNo == targetRoute) {
        return _legDestHint(first, r1Db).contains(targetDest);
      }
      if (second.routeNo == targetRoute) {
        return _legDestHint(second, r2Db).contains(targetDest);
      }
      return false;
    }

    // Conservative fallback for any unrecognized non-empty direction constraint
    return false;
  }

  BbiEvaluationResult? _evaluateHkBusWiki({
    required RouteLeg first,
    required RouteLeg second,
    required double orig,
    required PaymentMethod paymentMethod,
    required DbRoute? r1Db,
    required DbRoute? r2Db,
    int elapsedToLeg2BoardMin = 25,
  }) {
    final l1Key = first.mode == TransportMode.mtr
        ? 'MTR'
        : (first.mode == TransportMode.tram || first.routeNo == 'TRAM'
            ? 'TRAM'
            : first.routeNo);
    final l2Key = second.mode == TransportMode.mtr
        ? 'MTR'
        : (second.mode == TransportMode.tram || second.routeNo == 'TRAM'
            ? 'TRAM'
            : second.routeNo);

    final candidates = _wikiRulesByLeg1[l1Key];
    if (candidates == null || candidates.isEmpty) return null;

    // Cross-operator transfers (Tram, GMB, MTR, or KMB<->CTB) strictly require Octopus!
    bool sameBusGroup(TransportMode a, TransportMode b) {
      final aKmb = a == TransportMode.kmb || a == TransportMode.lwb || a == TransportMode.kmbCtb;
      final bKmb = b == TransportMode.kmb || b == TransportMode.lwb || b == TransportMode.kmbCtb;
      if (aKmb && bKmb) return true;
      final aCtb = a == TransportMode.ctb || a == TransportMode.kmbCtb;
      final bCtb = b == TransportMode.ctb || b == TransportMode.kmbCtb;
      if (aCtb && bCtb) return true;
      return false;
    }

    final isCrossOp = !sameBusGroup(first.mode, second.mode) ||
        l1Key == 'TRAM' ||
        l2Key == 'TRAM';
    if (isCrossOp && paymentMethod != PaymentMethod.octopus) {
      return null;
    }

    // Guard Airport A-line local section fares (< 75% full fare) against airport BBI misfire
    bool isAirportALine(RouteLeg leg) =>
        (leg.mode == TransportMode.lwb || leg.mode == TransportMode.ctb) &&
        (leg.routeNo.startsWith('A') || leg.routeNo.startsWith('NA'));
    if (isAirportALine(first) &&
        first.fullAdultFare > 0.05 &&
        first.adultFare < first.fullAdultFare * 0.75) {
      return null;
    }
    if (isAirportALine(second) &&
        second.fullAdultFare > 0.05 &&
        second.adultFare < second.fullAdultFare * 0.75) {
      return null;
    }

    WikiBbiRule? matched;
    int bestSpec = -1;
    for (final rule in candidates) {
      if (rule.leg2Route != l2Key) continue;
      if (rule.timeLimitMinutes > 0 && elapsedToLeg2BoardMin > rule.timeLimitMinutes) {
        continue;
      }
      if (!_wikiOpMatches(rule.leg1Op, first.mode, routeNo: l1Key)) continue;
      if (!_wikiOpMatches(rule.leg2Op, second.mode, routeNo: l2Key)) continue;

      // Under e-Payment, reject cross-company rules even when a kmbCtb joint route is involved
      if (paymentMethod == PaymentMethod.ePayment) {
        final leg1StrictlyKmb = rule.leg1Op == 1 ||
            rule.leg1Op == 3 ||
            first.mode == TransportMode.kmb ||
            first.mode == TransportMode.lwb;
        final leg1StrictlyCtb = rule.leg1Op == 2 || first.mode == TransportMode.ctb;
        final leg2StrictlyKmb = rule.leg2Op == 1 ||
            rule.leg2Op == 3 ||
            second.mode == TransportMode.kmb ||
            second.mode == TransportMode.lwb;
        final leg2StrictlyCtb = rule.leg2Op == 2 || second.mode == TransportMode.ctb;
        if ((leg1StrictlyKmb && leg2StrictlyCtb) ||
            (leg1StrictlyCtb && leg2StrictlyKmb)) {
          continue;
        }
      }

      if (rule.leg1DestNorm.isNotEmpty) {
        final ok1 = r1Db != null
            ? _matchesRouteDest(r1Db, rule.leg1DestNorm)
            : _matchesDest(_legDestHint(first, null), rule.leg1DestNorm);
        if (!ok1) continue;
      }
      if (rule.leg2DestNorm.isNotEmpty) {
        final ok2 = r2Db != null
            ? _matchesRouteDest(r2Db, rule.leg2DestNorm)
            : _matchesDest(_legDestHint(second, null), rule.leg2DestNorm);
        if (!ok2) continue;
      }
      if (!_matchesWikiDirection(rule.dirHint, first, second, r1Db, r2Db)) {
        continue;
      }

      // Enforce interchange station match when the rule specifies a major tunnel/hub or MTR station
      if (rule.xchangeLocation.isNotEmpty) {
        if (first.mode == TransportMode.mtr || second.mode == TransportMode.mtr) {
          final staName = first.mode == TransportMode.mtr ? first.toName : second.fromName;
          final staTokens = rule.xchangeLocation.split(RegExp(r'[／/]'));
          final hit = staTokens.any((tok) {
            final clean = tok.replaceAll('站', '').trim();
            return clean.isNotEmpty && staName.contains(clean);
          });
          if (!hit) continue;
        } else if (!_matchesInterchangeLocation(
            rule.xchangeLocation, first.toName, second.fromName)) {
          continue;
        }
      }

      final spec = _wikiRuleSpecificity(rule);
      if (spec > bestSpec) {
        bestSpec = spec;
        matched = rule;
      }
    }

    if (matched == null) return null;

    final refLeg2 = second.fullAdultFare > 0.05 ? second.fullAdultFare : second.adultFare;
    double leg2Pay = calculateLeg2Payable(
      leg1Paid: first.adultFare,
      leg2BaseFare: second.adultFare,
      leg2FullFare: refLeg2,
      discountMode: matched.mode,
      discountValue: matched.amount,
      isJoyYouOrDisabled: false,
      provider: (first.mode == TransportMode.mtr || second.mode == TransportMode.mtr)
          ? BbiStackingProvider.mtr
          : BbiStackingProvider.kmbLwb,
    );

    double disc = _round1(max(0.0, second.adultFare - leg2Pay));

    // Safety invariants: cheap local section fare on leg 1 (< 75% full) never wipes a more expensive leg 2 to $0
    if (first.isSectionFare) {
      disc = _round1(min(disc, first.adultFare));
    }
    if (matched.mode == BbiDiscountMode.combinedFareCap &&
        matched.amount < first.adultFare - 0.05) {
      disc = 0.0;
    }
    if (matched.mode == BbiDiscountMode.freeLeg2 &&
        first.isSectionFare &&
        first.fullAdultFare > 0.05 &&
        first.adultFare < first.fullAdultFare * 0.75 &&
        second.adultFare > first.adultFare + 0.5) {
      disc = _round1(min(disc, first.adultFare));
    }

    disc = _round1(min(second.adultFare, max(0.0, disc)));
    if (disc <= 0.05) return null;

    final netLeg2 = _round1(second.adultFare - disc);
    final isMtrScheme = first.mode == TransportMode.mtr || second.mode == TransportMode.mtr;
    final payLabel = isCrossOp
        ? '八達通'
        : (paymentMethod == PaymentMethod.octopus
            ? '八達通／電子支付'
            : '電子支付');
    final isJoint = first.mode == TransportMode.kmbCtb || second.mode == TransportMode.kmbCtb;
    String jointHint = '';
    if (isJoint) {
      final isKmbRule = matched.leg1Op == 1 ||
          matched.leg2Op == 1 ||
          first.mode == TransportMode.kmb ||
          second.mode == TransportMode.kmb;
      final isCtbRule = matched.leg1Op == 2 ||
          matched.leg2Op == 2 ||
          first.mode == TransportMode.ctb ||
          second.mode == TransportMode.ctb;
      if (paymentMethod == PaymentMethod.ePayment) {
        if (isKmbRule) {
          jointHint = '（限九巴班次 · 電子支付須兩程均搭同一巴士公司班次）';
        } else if (isCtbRule) {
          jointHint = '（限城巴班次 · 電子支付須兩程均搭同一巴士公司班次）';
        } else {
          jointHint = '（電子支付須兩程均搭同一巴士公司班次）';
        }
      } else {
        if (isKmbRule) {
          jointHint = '（限九巴班次）';
        } else if (isCtbRule) {
          jointHint = '（限城巴班次）';
        }
      }
    }
    final hubTag = matched.xchangeLocation.isNotEmpty
        ? '（${matched.xchangeLocation} · ${matched.timeLimitMinutes}分鐘內）'
        : '（${matched.timeLimitMinutes}分鐘內）';
    final detail = netLeg2 <= 0.05
        ? '次程免費（慳 \$${disc.toStringAsFixed(1)}）'
        : (matched.mode == BbiDiscountMode.combinedFareCap
            ? '兩程合共 \$${_round1(orig - disc).toStringAsFixed(1)}（慳 \$${disc.toStringAsFixed(1)}）'
            : '第二程減 \$${disc.toStringAsFixed(1)}（次程補付 \$${netLeg2.toStringAsFixed(1)}）');

    return BbiEvaluationResult(
      originalAdultFare: orig,
      discountedAdultFare: _round1(orig - disc),
      appliedMode: isMtrScheme ? BbiDiscountMode.rebate : BbiDiscountMode.fixedLeg2Fare,
      appliedValue: isMtrScheme ? disc : netLeg2,
      provider: isMtrScheme ? BbiStackingProvider.mtr : BbiStackingProvider.kmbLwb,
      source: BbiRuleSource.hkBusWiki,
      adultOnly: isMtrScheme,
      description: '$payLabel 轉乘優惠$jointHint$hubTag：$detail',
      timeLimitMinutes: matched.timeLimitMinutes,
      maxInterchangeCount: 1,
    );
  }

  // ==================== ROUTE DETAIL BBI QUERY (可轉乘路線 · 第二程車資 · 轉車站) ====================

  static String _formatModeFareLabel(BbiDiscountMode mode, double amount) {
    switch (mode) {
      case BbiDiscountMode.freeLeg2:
        return '次程免費';
      case BbiDiscountMode.fixedDiscount:
        return '次程減 \$${amount.toStringAsFixed(1)}';
      case BbiDiscountMode.combinedFareCap:
        return '兩程合共 \$${amount.toStringAsFixed(1)}';
      case BbiDiscountMode.payHigherLeg:
        return '補付差價';
      case BbiDiscountMode.fixedLeg2Fare:
        return amount <= 0.05 ? '次程免費' : '次程付 \$${amount.toStringAsFixed(1)}';
      case BbiDiscountMode.rebate:
        return '回贈 \$${amount.toStringAsFixed(1)}';
      case BbiDiscountMode.minOfHigherOrFixedDiscount:
        return '補差價或減 \$${amount.toStringAsFixed(1)}';
    }
  }

  static int _modeSortRank(BbiDiscountMode mode) {
    switch (mode) {
      case BbiDiscountMode.freeLeg2:
        return 0;
      case BbiDiscountMode.rebate:
      case BbiDiscountMode.payHigherLeg:
      case BbiDiscountMode.minOfHigherOrFixedDiscount:
        return 1;
      case BbiDiscountMode.fixedLeg2Fare:
      case BbiDiscountMode.combinedFareCap:
      case BbiDiscountMode.fixedDiscount:
        return 2;
    }
  }

  static TransportMode? _wikiOpToMode(int op, TransportMode fallback) {
    switch (op) {
      case 1:
        return TransportMode.kmb;
      case 2:
        return TransportMode.ctb;
      case 3:
        return TransportMode.lwb;
      case 4:
        return TransportMode.tram; // 香港電車
      case 5:
        return TransportMode.gmb;
      case 6:
        return TransportMode.mtr;
      default:
        return fallback;
    }
  }

  /// Returns complete, deduplicated transfer-discount listings for [route]
  /// (可轉乘路線 · 第二程車資 · 轉車站 · 時限) combining Official KMB + HK Bus Wiki.
  List<RouteBbiDisplayItem> getInterchangeInfoForRoute(DbRoute route) {
    if (route.mode == TransportMode.mtr || route.mode == TransportMode.walk) {
      return const [];
    }
    final db = TransitDatabase.instance;
    final items = <String, RouteBbiDisplayItem>{};

    // Helper to resolve partner DbRoute index for tap-to-open navigation
    int? findPartnerIdx(String routeNo, TransportMode? preferredMode, String destNorm) {
      final list = db.routesByNo[routeNo];
      if (list == null || list.isEmpty) return null;
      int? fallback;
      for (final rIdx in list) {
        final cand = db.routes[rIdx];
        if (preferredMode != null &&
            cand.mode != preferredMode &&
            cand.mode != TransportMode.kmbCtb) {
          continue;
        }
        fallback ??= rIdx;
        if (destNorm.isNotEmpty && _matchesRouteDest(cand, destNorm)) {
          return rIdx;
        }
      }
      return fallback ?? list.first;
    }

    // 1. Official KMB / LWB BBI rules (106,777 rules)
    final isKmbLike = route.mode == TransportMode.kmb ||
        route.mode == TransportMode.lwb ||
        route.mode == TransportMode.kmbCtb;
    if (isKmbLike) {
      final kmbRules = _rulesByLeg1[route.routeNo] ?? const [];
      for (final rule in kmbRules) {
        if (!_matchesRouteDest(route, rule.leg1DestNorm)) continue;
        final xc = rule.xchangeLocation.isNotEmpty
            ? rule.xchangeLocation
            : '任何可接駁第二程之巴士站';
        final key = '${rule.leg2Route}|$xc';
        if (items.containsKey(key)) continue;
        final pIdx = findPartnerIdx(rule.leg2Route, null, rule.leg2DestNorm);
        final pMode = pIdx != null ? db.routes[pIdx].mode : TransportMode.kmb;
        final pDest = pIdx != null
            ? db.routes[pIdx].destZh
            : rule.leg2DestNorm;
        items[key] = RouteBbiDisplayItem(
          partnerRouteNo: rule.leg2Route,
          partnerMode: pMode,
          partnerDest: pDest,
          leg2FareLabel: _formatModeFareLabel(rule.mode, rule.amount),
          interchangeLocation: xc,
          timeLimitMinutes: rule.timeLimitMinutes,
          sourceLabel: '九巴官方',
          partnerRouteIdx: pIdx,
          sortRank: _modeSortRank(rule.mode),
        );
      }
    }

    // 2. Hong Kong Bus Wiki BBI rules (Citybus, Cross-Harbour, Tunnel Hubs, LWB, Tram, AMS GMB, MTR)
    final wikiLookupKey =
        route.mode == TransportMode.tram ? 'TRAM' : route.routeNo;
    final wikiRules = _wikiRulesByLeg1[wikiLookupKey] ?? const [];
    for (final rule in wikiRules) {
      if (!_wikiOpMatches(rule.leg1Op, route.mode)) continue;
      if (rule.leg1DestNorm.isNotEmpty && !_matchesRouteDest(route, rule.leg1DestNorm)) {
        continue;
      }
      // Quick direction filter for Wiki rules with dirHint
      if (rule.dirHint.isNotEmpty && route.mode != TransportMode.tram) {
        final dummyLeg = RouteLeg(
          mode: route.mode,
          routeIdx: route.idx,
          routeNo: route.routeNo,
          routeDisplay: route.routeNo,
          fromName: route.origZh,
          toName: route.destZh,
          stopsCount: route.stopIndices.length,
          durationMin: 20,
          adultFare: route.fares.isNotEmpty ? route.fares.first : 5.0,
          note: '',
        );
        if (!_matchesWikiDirection(rule.dirHint, dummyLeg, dummyLeg, route, route)) {
          continue;
        }
      }

      final xc = rule.xchangeLocation.isNotEmpty
          ? rule.xchangeLocation
          : '任何可接駁第二程之車站';
      final key = '${rule.leg2Route}|$xc';
      if (items.containsKey(key)) continue;

      final pMode = _wikiOpToMode(rule.leg2Op, route.mode);
      final isSpecialMode = rule.leg2Route == 'TRAM' || rule.leg2Route == 'MTR';
      final pIdx = isSpecialMode
          ? null
          : findPartnerIdx(rule.leg2Route, pMode, rule.leg2DestNorm);
      final resolvedMode = pIdx != null ? db.routes[pIdx].mode : pMode;
      final pDest = rule.leg2Route == 'TRAM'
          ? '香港電車各線'
          : (rule.leg2Route == 'MTR'
              ? '港鐵各線'
              : (pIdx != null ? db.routes[pIdx].destZh : rule.leg2DestNorm));

      items[key] = RouteBbiDisplayItem(
        partnerRouteNo: rule.leg2Route == 'TRAM'
            ? '香港電車'
            : (rule.leg2Route == 'MTR' ? '港鐵' : rule.leg2Route),
        partnerMode: resolvedMode,
        partnerDest: pDest,
        leg2FareLabel: _formatModeFareLabel(rule.mode, rule.amount),
        interchangeLocation: xc,
        timeLimitMinutes: rule.timeLimitMinutes,
        sourceLabel: '香港巴士大典',
        partnerRouteIdx: pIdx,
        sortRank: _modeSortRank(rule.mode),
      );
    }

    final list = items.values.toList()
      ..sort((a, b) {
        final c1 = a.sortRank.compareTo(b.sortRank);
        if (c1 != 0) return c1;
        // Prefer named interchange stations over generic "任何可接駁"
        final aNamed = a.interchangeLocation.startsWith('任何') ? 1 : 0;
        final bNamed = b.interchangeLocation.startsWith('任何') ? 1 : 0;
        if (aNamed != bNamed) return aNamed.compareTo(bNamed);
        return a.partnerRouteNo.compareTo(b.partnerRouteNo);
      });
    return list;
  }
}
