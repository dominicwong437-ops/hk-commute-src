import 'package:flutter/material.dart';
import '../models/transit_models.dart';
import '../theme/app_tokens.dart';
import 'ferry_fare_service.dart';
import 'place_names.dart';

class RouteBadgeSpec {
  final String text;
  final String operatorLabel;
  final Color backgroundColor;
  final Color foregroundColor;
  final IconData? icon;
  final bool hasUsableNumber;

  const RouteBadgeSpec({
    required this.text,
    required this.operatorLabel,
    required this.backgroundColor,
    required this.foregroundColor,
    this.icon,
    required this.hasUsableNumber,
  });
}

class ShortStopName {
  final String short;
  final String full;

  const ShortStopName({required this.short, required this.full});
}

class RouteTerminiLabels {
  final String shortOrig;
  final String shortDest;
  final String fullOrig;
  final String fullDest;

  const RouteTerminiLabels({
    required this.shortOrig,
    required this.shortDest,
    required this.fullOrig,
    required this.fullDest,
  });
}

class RouteLabel {
  RouteLabel._();

  // Official Transport Department & operator ferry vessel type terms
  static const String ordinaryFerryLabel = '普通渡輪';
  static const String fastFerryLabel = '高速船';
  static const String ordinaryAndFastFerryLabel = '普通/高速';
  static const String starFerryLabel = '天星小輪';
  static const String interIslandFerryLabel = '橫水渡';
  static const String kaitoLabel = '街渡';
  static const String genericFerryLabel = '渡輪';

  // Official seat-class / deck terms
  static const String ordinaryClassLabel = '普通位';
  static const String deluxeClassLabel = '豪華位';
  static const String upperDeckLabel = '上層';
  static const String lowerDeckLabel = '下層';
  static const String ordinarySharedClassesNote = '普通位／豪華位同船';
  static const String sameAsOrdinaryClassNote = '與普通位同船';

  static String ferryClassLabel(String className) {
    switch (className) {
      case 'Upper Deck':
        return upperDeckLabel;
      case 'Lower Deck':
        return lowerDeckLabel;
      case 'Deluxe':
        return deluxeClassLabel;
      case 'Fast':
        return fastFerryLabel;
      default:
        return ordinaryClassLabel;
    }
  }

  static String boatTypeLabelForClass(String className) {
    switch (className) {
      case 'Fast':
        return fastFerryLabel;
      case 'Ordinary':
      case 'Deluxe':
        return ordinaryFerryLabel;
      case 'Upper Deck':
      case 'Lower Deck':
        return starFerryLabel;
      default:
        return genericFerryLabel;
    }
  }

  static String ordinaryVesselSummary({required bool isDeluxe}) => isDeluxe
      ? '$ordinaryFerryLabel（$sameAsOrdinaryClassNote）'
      : '$ordinaryFerryLabel（普通／豪華位同船）';

  static const List<String> _ferrySuffixes = [
    '(離島)',
    '（離島）',
    '渡輪碼頭',
    '公眾碼頭',
    '客運碼頭',
    '碼頭',
    '浮躉',
  ];

  static const List<String> _busCompactSuffixes = [
    '公共小型巴士(專綫)服務總站',
    '公共小型巴士(專線)服務總站',
    '公共小型巴士總站',
    '專綫小巴總站',
    '專線小巴總站',
    '小巴總站',
    '公共運輸交匯處',
    '巴士總站',
  ];

  static final RegExp _trailingHintRe = RegExp(
    r'^(.*?)(\((?:東|西|南|北|南丫島|西面泊位|東面泊位)\))$',
  );

  static bool _isBusOrMinibus(TransportMode mode) {
    switch (mode) {
      case TransportMode.kmb:
      case TransportMode.ctb:
      case TransportMode.lwb:
      case TransportMode.gmb:
      case TransportMode.kmbCtb:
      case TransportMode.mtrBus:
      case TransportMode.nlb:
        return true;
      case TransportMode.mtr:
      case TransportMode.lrt:
      case TransportMode.starFerry:
      case TransportMode.ferry:
      case TransportMode.tram:
      case TransportMode.walk:
        return false;
    }
  }

  static String _stripSuffixTable(String input, List<String> suffixes) {
    var out = input.trim();
    var changed = true;
    while (changed) {
      changed = false;
      for (final s in suffixes) {
        if (out.endsWith(s) && out.length > s.length) {
          out = out.substring(0, out.length - s.length).trim();
          changed = true;
          break;
        }
      }
    }
    return out;
  }

  /// Mode-specific display shortening for a stop/terminus name.
  /// Never mutates raw DB strings or lookup keys.
  /// Pass [compactList] = `false` in detail/header subtitles so bus/minibus
  /// names keep their full `巴士總站` / `公共運輸交匯處` suffixes.
  static ShortStopName shortStopName(
    String name,
    TransportMode mode, {
    bool compactList = true,
  }) {
    final full = PlaceNames.instance.display(name).trim();
    if (full.isEmpty) {
      return ShortStopName(short: name.trim(), full: name.trim());
    }

    if (mode == TransportMode.ferry || mode == TransportMode.starFerry) {
      var candidate = PlaceNames.clean(PlaceNames.cleanFerryDisplay(full));
      final hintMatch = _trailingHintRe.firstMatch(candidate);
      if (hintMatch != null) {
        final stem = (hintMatch.group(1) ?? '').trim();
        final hint = hintMatch.group(2) ?? '';
        final strippedStem = _stripSuffixTable(stem, _ferrySuffixes);
        if (strippedStem.isNotEmpty && strippedStem != stem) {
          candidate = '$strippedStem$hint';
        } else {
          candidate = _stripSuffixTable(candidate, _ferrySuffixes);
        }
      } else {
        candidate = _stripSuffixTable(candidate, _ferrySuffixes);
      }
      if (candidate.isEmpty || candidate == '渡輪') candidate = full;
      return ShortStopName(short: candidate, full: full);
    }

    if (_isBusOrMinibus(mode)) {
      if (!compactList) {
        return ShortStopName(short: full, full: full);
      }
      var candidate = _stripSuffixTable(full, _busCompactSuffixes);
      if (candidate.isEmpty) candidate = full;
      return ShortStopName(short: candidate, full: full);
    }

    // MTR / LRT / Tram / Walk: keep existing display convention unchanged.
    return ShortStopName(short: full, full: full);
  }

  /// Shortens a list of stops in the same route, falling back to `full` for
  /// any distinct stops whose shortened labels collide.
  static List<ShortStopName> shortStopNamesForRoute(
    List<String> names,
    TransportMode mode, {
    bool compactList = true,
  }) {
    final items = [
      for (final n in names)
        shortStopName(n, mode, compactList: compactList),
    ];
    final distinctFullByShort = <String, Set<String>>{};
    for (final it in items) {
      distinctFullByShort.putIfAbsent(it.short, () => <String>{}).add(it.full);
    }
    return [
      for (final it in items)
        (distinctFullByShort[it.short]!.length > 1)
            ? ShortStopName(short: it.full, full: it.full)
            : it,
    ];
  }

  /// Computes origin/destination display labels for a route, falling back to
  /// full names on non-circular routes if shortening makes both identical.
  static RouteTerminiLabels shortRouteTermini(
    DbRoute route, {
    bool compactList = true,
  }) {
    final orig = shortStopName(
      route.origZh,
      route.mode,
      compactList: compactList,
    );
    final dest = shortStopName(
      route.destZh,
      route.mode,
      compactList: compactList,
    );
    if (!route.isCircular && orig.short == dest.short && orig.full != dest.full) {
      return RouteTerminiLabels(
        shortOrig: orig.full,
        shortDest: dest.full,
        fullOrig: orig.full,
        fullDest: dest.full,
      );
    }
    return RouteTerminiLabels(
      shortOrig: orig.short,
      shortDest: dest.short,
      fullOrig: orig.full,
      fullDest: dest.full,
    );
  }

  static final RegExp _pierNumRe = RegExp(
    r'([一二三四五六七八九十]+|\d+)\s*號(碼頭|梯台)',
  );

  static String? _parseChineseOrArabicInt(String raw) {
    final trimmed = raw.trim();
    if (RegExp(r'^\d+$').hasMatch(trimmed)) return trimmed;
    const digits = {
      '一': 1,
      '二': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
      '十': 10,
    };
    if (digits.containsKey(trimmed)) return digits[trimmed].toString();
    return null;
  }

  static String? extractPierBadge(String rawOrig) {
    final cleaned = PlaceNames.cleanFerryDisplay(rawOrig);
    final m = _pierNumRe.firstMatch(cleaned);
    if (m == null) return null;
    final numStr = _parseChineseOrArabicInt(m.group(1) ?? '');
    if (numStr == null) return null;
    return '$numStr號${m.group(2) ?? '碼頭'}';
  }

  static const Set<String> _discoveryBayGtfsIds = {
    '7010',
    '7032',
    '7041',
    '7000013',
    '7000016',
    '7000023',
  };

  static const Set<String> _hkkfGtfsIds = {
    '7007',
    '7008',
    '7009',
    '7014',
    '7000009',
    '7000010',
  };

  static const Set<String> _sunFerryGtfsIds = {
    '7005',
    '7006',
    '7015',
    '7019',
    '7020',
    '7000008',
  };

  static const Set<String> _kaitoGtfsIds = {
    '7001',
    '7016',
    '7026',
    '7027',
    '7035',
    '7036',
    '7051',
    '7052',
    '7053',
    '7055',
    '7057',
    '7058',
    '7000005',
    '7000006',
    '7000020',
    '7000025',
    '7000027',
    '7000028',
    '7000029',
    '7000030',
    '7000031',
  };

  static const Set<String> _interIslandGtfsIds = {
    '7015',
    '7000009',
    '7000010',
  };

  static bool isKaitoFerry(DbRoute r) {
    if (r.mode != TransportMode.ferry) return false;
    if (r.schedules.any((iv) => iv.length >= 5 && iv[4] is List)) return true;
    final gid = r.gtfsId.trim();
    return gid.startsWith('kaito_') || _kaitoGtfsIds.contains(gid);
  }

  /// Operator color/icon/short-label descriptor for left list badges and headers.
  /// Never returns a full long `orig-dest` route name as badge text.
  static RouteBadgeSpec badgeSpec(DbRoute r) {
    return _badgeSpecFromFields(
      mode: r.mode,
      routeNo: r.routeNo,
      gtfsId: r.gtfsId,
      origZh: r.origZh,
      destZh: r.destZh,
      isKaito: isKaitoFerry(r),
    );
  }

  /// Operator color/icon/short-label descriptor for a planner [RouteLeg].
  /// Uses [dbRoute] when available so schedule-based kaito detection & pier
  /// extraction match route list badges identically.
  static RouteBadgeSpec badgeSpecForLeg(RouteLeg leg, {DbRoute? dbRoute}) {
    if (dbRoute != null) return badgeSpec(dbRoute);
    final gid = (leg.gtfsId ?? '').trim();
    final isKaito = leg.mode == TransportMode.ferry &&
        (gid.startsWith('kaito_') || _kaitoGtfsIds.contains(gid));
    return _badgeSpecFromFields(
      mode: leg.mode,
      routeNo: leg.routeNo,
      gtfsId: gid,
      origZh: leg.fromName,
      destZh: leg.toName,
      isKaito: isKaito,
    );
  }

  static RouteBadgeSpec _badgeSpecFromFields({
    required TransportMode mode,
    required String routeNo,
    required String gtfsId,
    required String origZh,
    required String destZh,
    required bool isKaito,
  }) {
    switch (mode) {
      case TransportMode.kmb:
      case TransportMode.kmbCtb:
        return RouteBadgeSpec(
          text: routeNo,
          operatorLabel: mode.label,
          backgroundColor: OperatorColors.kmb,
          foregroundColor: OperatorColors.onKmb,
          hasUsableNumber: true,
        );
      case TransportMode.ctb:
        return RouteBadgeSpec(
          text: routeNo,
          operatorLabel: mode.label,
          backgroundColor: OperatorColors.ctb,
          foregroundColor: OperatorColors.onCtb,
          hasUsableNumber: true,
        );
      case TransportMode.lwb:
        return RouteBadgeSpec(
          text: routeNo,
          operatorLabel: mode.label,
          backgroundColor: OperatorColors.lwb,
          foregroundColor: OperatorColors.onLwb,
          hasUsableNumber: true,
        );
      case TransportMode.nlb:
        return RouteBadgeSpec(
          text: routeNo,
          operatorLabel: mode.label,
          backgroundColor: OperatorColors.nlb,
          foregroundColor: OperatorColors.onNlb,
          hasUsableNumber: true,
        );
      case TransportMode.gmb:
        return RouteBadgeSpec(
          text: routeNo,
          operatorLabel: mode.label,
          backgroundColor: OperatorColors.gmb,
          foregroundColor: OperatorColors.onGmb,
          hasUsableNumber: true,
        );
      case TransportMode.lrt:
        return RouteBadgeSpec(
          text: routeNo,
          operatorLabel: mode.label,
          backgroundColor: AppTokens.mtrLineColor('LRT'),
          foregroundColor: AppTokens.mtrLineOnColor('LRT'),
          hasUsableNumber: true,
        );
      case TransportMode.mtrBus:
        return RouteBadgeSpec(
          text: routeNo,
          operatorLabel: mode.label,
          backgroundColor: OperatorColors.mtrBrand,
          foregroundColor: OperatorColors.onMtrBrand,
          hasUsableNumber: true,
        );
      case TransportMode.mtr:
        return RouteBadgeSpec(
          text: routeNo,
          operatorLabel: mode.label,
          backgroundColor: AppTokens.mtrLineColor(routeNo),
          foregroundColor: AppTokens.mtrLineOnColor(routeNo),
          icon: Icons.directions_subway,
          hasUsableNumber: false,
        );
      case TransportMode.tram:
        return const RouteBadgeSpec(
          text: '電車',
          operatorLabel: '電車',
          backgroundColor: OperatorColors.tram,
          foregroundColor: OperatorColors.onTram,
          icon: Icons.tram,
          hasUsableNumber: false,
        );
      case TransportMode.starFerry:
        final pier = extractPierBadge(origZh);
        return RouteBadgeSpec(
          text: pier ?? '天星',
          operatorLabel: '天星',
          backgroundColor: OperatorColors.starFerry,
          foregroundColor: OperatorColors.onStarFerry,
          icon: Icons.directions_boat,
          hasUsableNumber: false,
        );
      case TransportMode.ferry:
        final gid = gtfsId.trim();
        final Color bg;
        final Color fg;
        final String opLabel;
        if (_discoveryBayGtfsIds.contains(gid) ||
            origZh.contains('愉景灣') ||
            destZh.contains('愉景灣')) {
          bg = OperatorColors.discoveryBayFerry;
          fg = OperatorColors.onDiscoveryBayFerry;
          opLabel = '愉景灣';
        } else if (_hkkfGtfsIds.contains(gid) || routeNo.startsWith('KF')) {
          bg = OperatorColors.hkkfFerry;
          fg = OperatorColors.onHkkfFerry;
          opLabel = '港九';
        } else if (_sunFerryGtfsIds.contains(gid)) {
          bg = OperatorColors.sunFerry;
          fg = OperatorColors.onSunFerry;
          opLabel = '新渡輪';
        } else if (isKaito) {
          bg = OperatorColors.ferry;
          fg = OperatorColors.onFerry;
          opLabel = kaitoLabel;
        } else {
          bg = OperatorColors.ferry;
          fg = OperatorColors.onFerry;
          opLabel = genericFerryLabel;
        }
        final pier = extractPierBadge(origZh);
        return RouteBadgeSpec(
          text: pier ?? opLabel,
          operatorLabel: opLabel,
          backgroundColor: bg,
          foregroundColor: fg,
          icon: Icons.directions_boat,
          hasUsableNumber: false,
        );
      case TransportMode.walk:
        return const RouteBadgeSpec(
          text: '步行',
          operatorLabel: '步行',
          backgroundColor: OperatorColors.walkDash,
          foregroundColor: Color(0xFFFFFFFF),
          hasUsableNumber: false,
        );
    }
  }

  /// Short line display name for a ferry [RouteLeg] (e.g. `長洲線`, `中環線`),
  /// used consistently across itinerary summary, timeline headers, and detail views.
  static String shortFerryLineName(RouteLeg leg) {
    final rawNo = leg.routeNo.trim();
    if (rawNo.endsWith('線') && rawNo.length <= 6) return rawNo;

    const knownLines = [
      ('長洲', '長洲線'),
      ('新興海傍街長', '長洲線'),
      ('榕樹灣', '榕樹灣線'),
      ('索罟灣', '索罟灣線'),
      ('坪洲', '坪洲線'),
      ('露坪街坪洲', '坪洲線'),
      ('梅窩', '梅窩線'),
      ('愉景灣', '愉景灣線'),
      ('珀麗灣', '珀麗灣線'),
      ('遊艇徑', '芝麻灣線'),
      ('芝麻灣', '芝麻灣線'),
      ('大澳', '大澳線'),
      ('沙螺灣', '沙螺灣線'),
      ('東涌', '東涌線'),
      ('香港仔', '香港仔線'),
      ('三家村', '三家村線'),
      ('西灣河', '西灣河線'),
      ('觀塘', '觀塘線'),
      ('紅磡', '紅磡線'),
      ('北角', '北角線'),
      ('九龍城', '九龍城線'),
      ('尖沙咀', '尖沙咀線'),
      ('灣仔', '灣仔線'),
      ('中環', '中環線'),
      ('荃灣', '荃灣線'),
      ('屯門', '屯門線'),
    ];
    final candidates = [
      leg.toName.trim(),
      leg.routeDisplay.split('-').last.trim(),
      rawNo.split('-').last.trim(),
    ];
    for (final text in candidates) {
      if (text.isEmpty) continue;
      for (final (key, label) in knownLines) {
        if (text.contains(key)) return label;
      }
    }
    final disp = leg.routeDisplay.trim();
    if (disp.endsWith('線') && disp.length <= 6) return disp;
    return leg.mode.label;
  }

  static String? _boatTypeLabelFromFields({
    required TransportMode mode,
    required int opCode,
    required String routeNo,
    required String bound,
    required String gtfsId,
    required String origZh,
    required String destZh,
    required bool isKaito,
    String? ferryClass,
  }) {
    if (mode == TransportMode.starFerry || opCode == 9) {
      return starFerryLabel;
    }
    if (mode != TransportMode.ferry) {
      return null;
    }
    final gid = gtfsId.trim();
    if (origZh.contains(interIslandFerryLabel) ||
        destZh.contains(interIslandFerryLabel) ||
        routeNo.contains(interIslandFerryLabel) ||
        _interIslandGtfsIds.contains(gid)) {
      return interIslandFerryLabel;
    }
    if (isKaito) {
      return kaitoLabel;
    }
    if (FerryFareService.instance.isLoaded) {
      final classes = FerryFareService.instance.getClasses(
        opCode,
        routeNo,
        bound,
      );
      if (classes.isNotEmpty) {
        if (ferryClass == 'Fast' && classes.any((c) => c.name == 'Fast')) {
          return fastFerryLabel;
        }
        if ((ferryClass == 'Ordinary' || ferryClass == 'Deluxe') &&
            classes.any((c) => c.name == 'Ordinary' || c.name == 'Deluxe')) {
          return ordinaryFerryLabel;
        }
        final hasFast = classes.any((c) => c.name == 'Fast');
        final hasOrdinary = classes.any((c) => c.name == 'Ordinary');
        if (hasFast && !hasOrdinary) return fastFerryLabel;
        if (hasFast && hasOrdinary) return ordinaryAndFastFerryLabel;
        if (hasOrdinary) return ordinaryFerryLabel;
      }
    }
    return null;
  }

  /// Single source of truth for ferry / Star Ferry vessel type label
  /// (`天星小輪`, `橫水渡`, `街渡`, `高速船`, `普通渡輪`, or `普通/高速`).
  /// Returns `null` when vessel type cannot be derived from bundled data.
  static String? boatTypeLabel(DbRoute r) {
    return _boatTypeLabelFromFields(
      mode: r.mode,
      opCode: r.opCode,
      routeNo: r.routeNo,
      bound: r.bound,
      gtfsId: r.gtfsId,
      origZh: r.origZh,
      destZh: r.destZh,
      isKaito: isKaitoFerry(r),
    );
  }

  /// Resolves the vessel type label for a planner [RouteLeg], optionally scoped
  /// to a selected [ferryClass] (`Fast` -> `高速船`, `Ordinary`/`Deluxe` -> `普通渡輪`).
  static String? boatTypeLabelForLeg(
    RouteLeg leg, {
    DbRoute? dbRoute,
    String? ferryClass,
  }) {
    if (dbRoute != null) {
      return _boatTypeLabelFromFields(
        mode: dbRoute.mode,
        opCode: dbRoute.opCode,
        routeNo: dbRoute.routeNo,
        bound: dbRoute.bound,
        gtfsId: dbRoute.gtfsId,
        origZh: dbRoute.origZh,
        destZh: dbRoute.destZh,
        isKaito: isKaitoFerry(dbRoute),
        ferryClass: ferryClass,
      );
    }
    final gid = (leg.gtfsId ?? '').trim();
    final isKaito = leg.mode == TransportMode.ferry &&
        (gid.startsWith('kaito_') || _kaitoGtfsIds.contains(gid));
    return _boatTypeLabelFromFields(
      mode: leg.mode,
      opCode: leg.mode == TransportMode.starFerry ? 9 : 10,
      routeNo: leg.routeNo,
      bound: leg.bound ?? 'O',
      gtfsId: gid,
      origZh: leg.fromName,
      destZh: leg.toName,
      isKaito: isKaito,
      ferryClass: ferryClass,
    );
  }

  /// Supplementary route-nature tag shown in the route search list (omits
  /// Star Ferry because its badge already displays `天星`).
  static String? natureTag(DbRoute r) {
    if (r.mode == TransportMode.starFerry) return null;
    return boatTypeLabel(r);
  }

  /// Shared schedule day-mask formatter (`逢星期三`, `逢星期二、四`,
  /// `逢星期六、日及公眾假期`, `星期一至五`, or `null` for daily `127`).
  static String? formatDayMask(int dayMask, {bool omitDaily = true}) =>
      DbRoute.formatDayMask(dayMask, omitDaily: omitDaily);

  /// Concise non-daily operating-day note for [route], or `null` for daily.
  static String? routeDayNote(DbRoute route) =>
      DbRoute.formatDayMask(route.combinedDayMask, omitDaily: true);
}
