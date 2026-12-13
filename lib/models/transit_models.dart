import 'dart:math' as math;

import 'package:flutter/material.dart';

enum TransportMode {
  kmb,
  ctb,
  mtr,
  lwb,
  gmb,
  kmbCtb,
  lrt,
  mtrBus,
  nlb,
  starFerry,
  ferry,
  tram,
  walk,
}

/// Default set of enabled public transport modes shared by PlannerController and NearbyMapTab.
const Set<TransportMode> kDefaultEnabledTransitModes = {
  TransportMode.kmb,
  TransportMode.ctb,
  TransportMode.mtr,
  TransportMode.lwb,
  TransportMode.gmb,
  TransportMode.kmbCtb,
  TransportMode.lrt,
  TransportMode.mtrBus,
  TransportMode.nlb,
  TransportMode.starFerry,
  TransportMode.ferry,
  TransportMode.tram,
};

/// Bus operators grouped together under the unified "巴士" filter chip.
const Set<TransportMode> kBusTransportModes = {
  TransportMode.kmb,
  TransportMode.ctb,
  TransportMode.lwb,
  TransportMode.kmbCtb,
  TransportMode.mtrBus,
  TransportMode.nlb,
};

/// MTR & Light Rail grouped together under the unified "港鐵" filter chip.
const Set<TransportMode> kMtrTransportModes = {
  TransportMode.mtr,
  TransportMode.lrt,
};

/// Ferry operators grouped together under the unified "渡輪" filter chip.
const Set<TransportMode> kFerryTransportModes = {
  TransportMode.starFerry,
  TransportMode.ferry,
};

/// Individual filter modes shown alongside "全部", "巴士", "港鐵", and "渡輪".
const List<TransportMode> kNonBusFilterModes = [
  TransportMode.gmb,
  TransportMode.tram,
];

/// Unified check for whether [mode] is active in [enabled], handling joint
/// `kmbCtb` routes consistently across planner and nearby map.
bool isTransitModeEnabled(Set<TransportMode> enabled, TransportMode mode) {
  if (mode == TransportMode.kmbCtb) {
    return enabled.contains(TransportMode.kmb) ||
        enabled.contains(TransportMode.ctb);
  }
  return enabled.contains(mode);
}

extension TransportModeX on TransportMode {
  String get label {
    switch (this) {
      case TransportMode.kmb:
        return '九巴';
      case TransportMode.ctb:
        return '城巴';
      case TransportMode.mtr:
        return '港鐵';
      case TransportMode.lwb:
        return '龍運';
      case TransportMode.gmb:
        return '專線小巴';
      case TransportMode.kmbCtb:
        return '九巴/城巴';
      case TransportMode.lrt:
        return '輕鐵';
      case TransportMode.mtrBus:
        return '港鐵巴士';
      case TransportMode.nlb:
        return '大嶼山巴士';
      case TransportMode.starFerry:
        return '天星小輪';
      case TransportMode.ferry:
        return '渡輪';
      case TransportMode.tram:
        return '電車';
      case TransportMode.walk:
        return '步行';
    }
  }

  Color get color {
    switch (this) {
      case TransportMode.kmb:
        return const Color(0xFFDC2626); // 九巴：鮮紅
      case TransportMode.ctb:
        return const Color(0xFFFACC15); // 城巴：亮黃
      case TransportMode.mtr:
        return const Color(0xFFA61C3C); // 港鐵：酒紅
      case TransportMode.lwb:
        return const Color(0xFFEA580C); // 龍運：鮮橙
      case TransportMode.gmb:
        return const Color(0xFF16A34A); // 專線小巴：草綠
      case TransportMode.kmbCtb:
        return const Color(0xFF7C3AED); // 聯營過海：紫羅蘭
      case TransportMode.lrt:
        return const Color(0xFF78350F); // 輕鐵：咖啡棕（與龍運鮮橙區分）
      case TransportMode.mtrBus:
        return const Color(0xFF0284C7); // 港鐵巴士：天藍
      case TransportMode.nlb:
        return const Color(0xFF0D9488); // 大嶼山巴士：青綠
      case TransportMode.starFerry:
        return const Color(0xFF312E81); // 天星小輪：靛藍（與小巴/電車區分）
      case TransportMode.ferry:
        return const Color(0xFF1D4ED8); // 渡輪：寶藍（與港鐵巴士天藍區分）
      case TransportMode.tram:
        return const Color(0xFF65A30D); // 電車：橄欖萊姆綠（與小巴草綠區分）
      case TransportMode.walk:
        return const Color(0xFF64748B); // 步行：灰藍
    }
  }

  Color get textColor {
    return this == TransportMode.ctb ? const Color(0xFF1E293B) : Colors.white;
  }

  /// Official MTR line colors (港鐵官方路綫代表色)
  static Color mtrLineColor(String? lineCode) {
    switch (lineCode?.toUpperCase()) {
      case 'KTL':
        return const Color(0xFF00AB4E); // 觀塘綫 綠
      case 'TWL':
        return const Color(0xFFE2231A); // 荃灣綫 紅
      case 'ISL':
        return const Color(0xFF0071CE); // 港島綫 藍
      case 'TKL':
        return const Color(0xFF7D499D); // 將軍澳綫 紫
      case 'TCL':
        return const Color(0xFFF7943E); // 東涌綫 橙
      case 'AEL':
        return const Color(0xFF00888A); // 機場快綫 青綠
      case 'EAL':
        return const Color(0xFF53B7E8); // 東鐵綫 淺藍
      case 'TML':
        return const Color(0xFF9A3B26); // 屯馬綫 啡
      case 'SIL':
        return const Color(0xFFCBD300); // 南港島綫 黃綠
      case 'DRL':
        return const Color(0xFFF173AC); // 迪士尼綫 粉紅
      default:
        return TransportMode.mtr.color;
    }
  }

  static Color mtrLineTextColor(String? lineCode) {
    switch (lineCode?.toUpperCase()) {
      case 'SIL':
      case 'EAL':
      case 'DRL':
        return const Color(0xFF0F172A);
      default:
        return Colors.white;
    }
  }

  static TransportMode fromOpCode(int code) {
    switch (code) {
      case 0:
        return TransportMode.kmb;
      case 1:
        return TransportMode.ctb;
      case 2:
        return TransportMode.mtr;
      case 3:
        return TransportMode.lwb;
      case 4:
        return TransportMode.gmb;
      case 5:
        return TransportMode.kmbCtb;
      case 6:
        return TransportMode.lrt;
      case 7:
        return TransportMode.mtrBus;
      case 8:
        return TransportMode.nlb;
      case 9:
        return TransportMode.starFerry;
      case 10:
        return TransportMode.ferry;
      case 11:
        return TransportMode.tram;
      default:
        return TransportMode.kmb;
    }
  }
}

enum PassengerType { adult, elderly, student, child }

extension PassengerTypeX on PassengerType {
  String get label {
    switch (this) {
      case PassengerType.adult:
        return '成人';
      case PassengerType.elderly:
        return '長者/樂悠咭 (\$2)';
      case PassengerType.student:
        return '學生優惠';
      case PassengerType.child:
        return '小童半價';
    }
  }
}

enum PaymentMethod { octopus, ePayment }

extension PaymentMethodX on PaymentMethod {
  String get label {
    switch (this) {
      case PaymentMethod.octopus:
        return '八達通';
      case PaymentMethod.ePayment:
        return '電子支付 (e度嘟/信用卡)';
    }
  }

  String get shortLabel {
    switch (this) {
      case PaymentMethod.octopus:
        return '八達通';
      case PaymentMethod.ePayment:
        return '電子支付';
    }
  }
}

enum PlaceCategory { mtr, busStop, minibusStop, landmark }

extension PlaceCategoryX on PlaceCategory {
  String get label {
    switch (this) {
      case PlaceCategory.mtr:
        return '港鐵站';
      case PlaceCategory.busStop:
        return '巴士站';
      case PlaceCategory.minibusStop:
        return '小巴站';
      case PlaceCategory.landmark:
        return '地址/地標';
    }
  }
}

/// Real stop from official HK DATA.GOV.HK database (13,609 stops)
class DbStop {
  final int idx;
  final String stopId;
  final String nameZh;
  final String nameEn;
  final double lat;
  final double lng;
  final int mask; // KMB=1, CTB=2, MTR=4, LWB=8, GMB=16

  const DbStop({
    required this.idx,
    required this.stopId,
    required this.nameZh,
    required this.nameEn,
    required this.lat,
    required this.lng,
    required this.mask,
  });

  bool get isKmb => (mask & 1) != 0;
  bool get isCtb => (mask & 2) != 0;
  bool get isMtr => (mask & 4) != 0;
  bool get isLwb => (mask & 8) != 0;
  bool get isGmb => (mask & 16) != 0;
  bool get isLrt => (mask & 32) != 0;
  bool get isMtrBus => (mask & 64) != 0;
  bool get isNlb => (mask & 128) != 0;
  bool get isStarFerry => (mask & 256) != 0;
  bool get isFerry => (mask & 512) != 0;
  bool get isTram => (mask & 1024) != 0;

  PlaceCategory get primaryCategory {
    if (isMtr || isLrt) return PlaceCategory.mtr;
    if (isGmb && !isKmb && !isCtb && !isLwb && !isMtrBus && !isNlb && !isTram) {
      return PlaceCategory.minibusStop;
    }
    return PlaceCategory.busStop;
  }

  String get operatorSummary {
    final parts = <String>[];
    if (isMtr) parts.add('港鐵');
    if (isLrt) parts.add('輕鐵');
    if (isTram) parts.add('電車');
    if (isKmb) parts.add('九巴');
    if (isCtb) parts.add('城巴');
    if (isLwb) parts.add('龍運');
    if (isMtrBus) parts.add('港鐵巴士');
    if (isNlb) parts.add('大嶼山巴士');
    if (isGmb) parts.add('專線小巴');
    if (isStarFerry) parts.add('天星小輪');
    if (isFerry) parts.add('渡輪');
    return parts.join(' / ');
  }
}

/// Lightweight accessor allowing [DbRoute.boardableAt] to look up [DbStop] names
/// from the loaded [TransitDatabase] without introducing a circular library import.
class TransitDatabaseAccessor {
  TransitDatabaseAccessor._();
  static List<DbStop> Function()? stopsGetter;
}

/// Real directional route from official HK DATA.GOV.HK database (3,283 routes)
class DbRoute {
  final int idx;
  final int opCode;
  final TransportMode mode;
  final String routeNo;
  final String bound;
  final String serviceType;
  final String origZh;
  final String destZh;
  final int jtMin;
  final List<int> stopIndices;
  final List<double> fares;
  final List<double> holidayFares;
  final String gtfsId;
  /// Compressed operating intervals:
  /// `[dayMask, startMin, endMin]`, `[..., headwayMin]`, or
  /// `[..., headwayMin|null, departures]` (`iv[4]` = sorted minutes).
  /// dayMask: bit 0 = Sun/PH, bit 1 = Mon, ..., bit 6 = Sat
  final List<List<dynamic>> schedules;

  const DbRoute({
    required this.idx,
    required this.opCode,
    required this.mode,
    required this.routeNo,
    required this.bound,
    required this.serviceType,
    required this.origZh,
    required this.destZh,
    required this.jtMin,
    required this.stopIndices,
    required this.fares,
    this.holidayFares = const [],
    required this.gtfsId,
    this.schedules = const [],
  });

  bool get hasHolidayFares => holidayFares.isNotEmpty;

  static bool isHolidayFareDay(DateTime hkDate, Set<String> holidays) =>
      _dayBitForDate(hkDate, holidays) == 0;

  bool usesHolidayFareAt(DateTime hkDate, Set<String> holidays) =>
      holidayFares.isNotEmpty && isHolidayFareDay(hkDate, holidays);

  List<double> activeFaresAt({
    DateTime? hkTime,
    Set<String>? holidays,
  }) {
    if (holidayFares.isNotEmpty &&
        hkTime != null &&
        isHolidayFareDay(hkTime, holidays ?? const <String>{})) {
      return holidayFares;
    }
    return fares;
  }

  double fullFareAt({
    DateTime? hkTime,
    Set<String>? holidays,
  }) {
    final active = activeFaresAt(hkTime: hkTime, holidays: holidays);
    return active.isNotEmpty ? active.first : 0.0;
  }

  double fareAtPosition(
    int pos, {
    DateTime? hkTime,
    Set<String>? holidays,
  }) {
    final active = activeFaresAt(hkTime: hkTime, holidays: holidays);
    if (active.isEmpty) return 0.0;
    if (active.length == 1) return active[0];
    if (pos >= 0 && pos < active.length) return active[pos];
    return active.first;
  }

  Color get badgeColor => mode == TransportMode.mtr
      ? TransportModeX.mtrLineColor(routeNo)
      : mode.color;

  Color get badgeTextColor => mode == TransportMode.mtr
      ? TransportModeX.mtrLineTextColor(routeNo)
      : mode.textColor;

  bool hasSectionFaresAt({
    DateTime? hkTime,
    Set<String>? holidays,
  }) {
    final active = activeFaresAt(hkTime: hkTime, holidays: holidays);
    if (mode == TransportMode.mtr || active.length <= 1) return false;
    final full = active.first;
    return active.any((f) => f > 0 && f < full - 0.05);
  }

  bool get hasSectionFares => hasSectionFaresAt();

  // Dart weekday: Mon=1..Sat=6, Sun=7 -> bit index: Sun/PH=0, Mon=1..Sat=6
  static int _dayBitForDate(DateTime hkDate, Set<String> holidays) {
    final yyyymmdd =
        '${hkDate.year}${hkDate.month.toString().padLeft(2, "0")}${hkDate.day.toString().padLeft(2, "0")}';
    final isHoliday = holidays.contains(yyyymmdd);
    return isHoliday ? 0 : (hkDate.weekday == 7 ? 0 : hkDate.weekday);
  }

  /// Checks whether this directional route is actually operating at [hkTime]
  /// (accounting for HK day-of-week, public holidays, overnight wrap, and mid-route boarding margin)
  bool isOperatingAt(
    DateTime hkTime,
    Set<String> holidays, {
    int leadGraceMin = 15,
    int boardGraceMin = 25,
  }) {
    if (schedules.isEmpty) return true;

    final dayBit = _dayBitForDate(hkTime, holidays);
    final prevDayBit =
        _dayBitForDate(hkTime.subtract(const Duration(days: 1)), holidays);
    final nextDayBit =
        _dayBitForDate(hkTime.add(const Duration(days: 1)), holidays);
    final curMin = hkTime.hour * 60 + hkTime.minute;

    for (final iv in schedules) {
      if (iv.length < 3) continue;
      final mask = (iv[0] as num).toInt();
      final startM = (iv[1] as num).toInt();
      final rawEnd = (iv[2] as num).toInt();
      final normalizedEnd = rawEnd < startM ? rawEnd + 1440 : rawEnd;
      final endM = normalizedEnd + boardGraceMin;

      // Same-day window (allow leadGraceMin before first departure)
      if ((mask & (1 << dayBit)) != 0) {
        if (curMin >= startM - leadGraceMin && curMin <= endM) {
          return true;
        }
      }
      // Overnight wrap from previous day (e.g. 23:30..25:00 = 1410..1500 checked at 00:30 = 30)
      if (endM >= 1440 && (mask & (1 << prevDayBit)) != 0) {
        final wrappedEnd = endM - 1440;
        if (curMin <= wrappedEnd) {
          return true;
        }
      }
      // Early-morning lead grace crossing backwards past midnight (e.g. 00:05 - 10m = 23:55 prev day)
      if (startM < leadGraceMin && (mask & (1 << nextDayBit)) != 0) {
        if (curMin >= 1440 + startM - leadGraceMin) {
          return true;
        }
      }
    }
    return false;
  }

  /// Whether this route should be shown in live-service search results at
  /// [hkTime]. MTR, LRT, ferry, and routes with no schedule intervals (`iv`)
  /// are always shown; others use [isOperatingAt] with a 10-minute lead/tail grace.
  bool isInServiceForSearch(DateTime hkTime, Set<String> holidays) {
    if (mode == TransportMode.mtr ||
        mode == TransportMode.lrt ||
        mode == TransportMode.ferry ||
        mode == TransportMode.starFerry ||
        schedules.isEmpty) {
      return true;
    }
    return isOperatingAt(
      hkTime,
      holidays,
      leadGraceMin: 10,
      boardGraceMin: 10,
    );
  }

  static String _fmtMin(int m) {
    final norm = m % 1440;
    final hh = (norm ~/ 60).toString().padLeft(2, '0');
    final mm = (norm % 60).toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  /// Concise Cantonese operating hours badge (e.g. "平日繁忙 07:05–08:40", "每日 05:10–00:05")
  String get scheduleSummary {
    if (mode == TransportMode.mtr) return '每日 05:50–00:55';
    if (schedules.isEmpty) return '常規服務';

    int combinedMask = 0;
    int minStart = 9999;
    int maxEnd = 0;
    for (final iv in schedules) {
      if (iv.length < 3) continue;
      combinedMask |= (iv[0] as num).toInt();
      final sM = (iv[1] as num).toInt();
      final eM = (iv[2] as num).toInt();
      if (sM < minStart) minStart = sM;
      if (eM > maxEnd) maxEnd = eM;
    }
    if (minStart == 9999) return '常規服務';

    final dayStr = formatDayMask(combinedMask, omitDaily: false) ?? '每日';
    return '$dayStr ${_fmtMin(minStart)}–${_fmtMin(maxEnd)}';
  }

  /// Formats a schedule day-of-week/holiday bitmask (`bit 0 = Sun/PH`,
  /// `bits 1..6 = Mon..Sat`, `bit 7 = PH-only`) into natural Cantonese text.
  /// Returns `null` for daily (`mask == 127`) when [omitDaily] is `true`, or
  /// for empty/zero masks.
  static String? formatDayMask(int dayMask, {bool omitDaily = true}) {
    if (dayMask <= 0) return null;
    final norm = dayMask & 0xFF;
    if ((norm & 127) == 127) {
      return omitDaily ? null : '每日';
    }
    if (norm == 128) return '逢公眾假期';

    const dayChars = ['日', '一', '二', '三', '四', '五', '六'];
    final hasSunPh = (norm & 1) != 0;
    final weekdayBits = <int>[
      for (var b = 1; b <= 6; b++)
        if ((norm & (1 << b)) != 0) b,
    ];

    if (weekdayBits.isEmpty) {
      return hasSunPh ? '逢星期日及公眾假期' : null;
    }

    if (!hasSunPh) {
      final first = weekdayBits.first;
      final last = weekdayBits.last;
      if (weekdayBits.length >= 3 && last - first + 1 == weekdayBits.length) {
        return '星期${dayChars[first]}至${dayChars[last]}';
      }
      final joined = weekdayBits.map((b) => dayChars[b]).join('、');
      return '逢星期$joined';
    }

    final joined = weekdayBits.map((b) => dayChars[b]).join('、');
    return '逢星期$joined、日及公眾假期';
  }

  /// Returns a concise Cantonese label for [hkDate] (e.g. `星期三`, `公眾假期`).
  static String weekdayHolidayLabel(DateTime hkDate, Set<String> holidays) {
    final yyyymmdd =
        '${hkDate.year}${hkDate.month.toString().padLeft(2, "0")}${hkDate.day.toString().padLeft(2, "0")}';
    if (holidays.contains(yyyymmdd)) return '公眾假期';
    const dayChars = ['日', '一', '二', '三', '四', '五', '六'];
    return '星期${dayChars[hkDate.weekday % 7]}';
  }

  static final RegExp _terminusCodeParenRe = RegExp(r'\([A-Za-z]{2}\d{3}\)');
  static final RegExp _terminusNoiseParenRe = RegExp(
    r'\(\s*(?:往|向|去|方向|只供|上客|落客|上落客|落客站|上客站|總站|巴士總站|月台|站位|stop|platform|to\s)[^()]*\)',
    caseSensitive: false,
  );
  static final RegExp _terminusPunctRe = RegExp(
    r'[\s\-–—/／,，.。:：;；!！?？\x27"「」『』【】\[\]]+',
  );

  /// Normalizes a stop or destination name to its canonical terminus stem
  /// (e.g. "沙田站巴士總站" / "上水轉車站 - 上水站" / "藍田站 (落客站)" -> "沙田" / "上水" / "藍田").
  static String normalizeTerminusStem(String raw) {
    var s = raw
        .replaceAll('（', '(')
        .replaceAll('）', ')')
        .replaceAll('\u3000', ' ')
        .toLowerCase()
        .trim();
    s = s.replaceAll(_terminusCodeParenRe, '');
    s = s.replaceAll(_terminusNoiseParenRe, '');
    if (s.contains(' - ')) {
      s = s.split(' - ').last.trim();
    }
    const replacements = [
      ('港鐵站', '站'),
      ('鐵路站', '站'),
      ('巴士總站', '總站'),
      ('小巴總站', '總站'),
      ('公共小巴總站', '總站'),
      ('專綫小巴總站', '總站'),
      ('專線小巴總站', '總站'),
      ('公共交通交匯處', '公共運輸交匯處'),
      ('公共交通總站', '總站'),
    ];
    for (final (from, to) in replacements) {
      s = s.replaceAll(from, to);
    }
    s = s.replaceAll(_terminusPunctRe, '');
    for (final suffix in const ['公共運輸交匯處', '巴士總站', '總站', '站']) {
      if (s.endsWith(suffix) && s.length > suffix.length) {
        s = s.substring(0, s.length - suffix.length);
      }
    }
    return s;
  }

  /// Whether this route is a circular loop route (no opposite-bound counterpart)
  bool get isCircular =>
      destZh.contains('循環') ||
      origZh.contains('循環') ||
      (origZh.isNotEmpty && origZh == destZh) ||
      (stopIndices.length >= 2 && stopIndices.first == stopIndices.last);

  /// Whether passengers can board this route at [stopIdx].
  ///
  /// Returns `false` when:
  /// - [stopIdx] is not in [stopIndices];
  /// - [stopIdx] is an explicit alighting-only stop (`落客` / `只供落客`);
  /// - [stopIdx] only appears in the trailing arrival terminus segment of this route
  ///   (including the final stop `stopIndices.last`, consecutive trailing stops at the
  ///   same destination terminus such as alighting bay + parking bay at 沙田站/屯門站/大埔墟站/上水/藍田站,
  ///   or 1-stop terminal tail loops such as 皇后山總站 -> 山麗苑 -> 皇后山總站),
  ///   except for true circular routes where [stopIdx] is only at the turnaround end if no origin stop exists.
  bool boardableAt(int stopIdx, [List<DbStop>? allStops]) {
    if (stopIndices.isEmpty) return false;
    final stopsList = allStops ??
        (TransitDatabaseAccessor.stopsGetter != null
            ? TransitDatabaseAccessor.stopsGetter!()
            : const <DbStop>[]);

    String stopNameOf(int idx) =>
        (idx >= 0 && idx < stopsList.length) ? stopsList[idx].nameZh : '';

    final targetName = stopNameOf(stopIdx);
    if (targetName.contains('落客')) {
      return false;
    }

    // For circular routes where the final listed stop is NOT a separate alighting-only
    // duplicate of the origin terminus (e.g. Light Rail circular loops 705/706/610P or
    // synthetic circular routes [100, 200, 300] where firstStem != lastStem),
    // all stops on the circular route are boardable.
    final firstIdx = stopIndices.first;
    final lastIdx = stopIndices.last;
    final firstName = stopNameOf(firstIdx);
    final lastName = stopNameOf(lastIdx);
    final firstStem =
        firstName.isNotEmpty ? normalizeTerminusStem(firstName) : '';
    final lastStem =
        lastName.isNotEmpty ? normalizeTerminusStem(lastName) : '';
    if (isCircular &&
        firstIdx != lastIdx &&
        (firstStem.isEmpty || lastStem.isEmpty || firstStem != lastStem) &&
        !lastName.contains('落客')) {
      return stopIndices.contains(stopIdx);
    }

    int endExclusive = stopIndices.length - 1;
    if (endExclusive <= 0) return false;

    // Strip consecutive trailing stops belonging to the same arrival terminus
    // (e.g. penultimate alighting stop + final parking bay at 沙田站/屯門站/大埔墟站/朗屏邨/上水/藍田站/九龍城碼頭/機場地面運輸中心).
    while (endExclusive > 1) {
      final prevIdx = stopIndices[endExclusive - 1];
      final prevName = stopNameOf(prevIdx);
      final sameAsLast = prevIdx == lastIdx ||
          prevName.contains('落客') ||
          (lastStem.isNotEmpty &&
              normalizeTerminusStem(prevName) == lastStem);
      if (sameAsLast) {
        endExclusive--;
      } else {
        break;
      }
    }

    // Handle 1-stop terminal tail loops on non-circular routes (e.g. 278A/78A/78B at
    // [皇后山總站, 山麗苑, 皇后山總站], E28 at [將軍澳工業邨, TVB, 將軍澳工業邨],
    // 252/63 at [屯門公路轉車站, 大欖涌, 屯門公路轉車站], T277 at [上水站, 翠麗花園, 上水總站],
    // 56A/78C/79/79P/79X/979 at [皇后山邨, 山麗苑, 皇后山邨]).
    if (!isCircular &&
        endExclusive >= 2 &&
        stopIndices.length >= 4 &&
        endExclusive == stopIndices.length - 1) {
      final preLoopIdx = stopIndices[endExclusive - 2];
      final preLoopName = stopNameOf(preLoopIdx);
      final isTailLoop = preLoopIdx == lastIdx ||
          (lastStem.isNotEmpty &&
              normalizeTerminusStem(preLoopName) == lastStem);
      if (isTailLoop &&
          (stopIdx == preLoopIdx ||
              (lastStem.isNotEmpty &&
                  normalizeTerminusStem(targetName) == lastStem))) {
        // Check if stopIdx only appears at/after endExclusive - 2
        bool appearsBeforeTailLoop = false;
        for (int i = 0; i < endExclusive - 2; i++) {
          if (stopIndices[i] == stopIdx) {
            appearsBeforeTailLoop = true;
            break;
          }
        }
        if (!appearsBeforeTailLoop) return false;
      }
    }

    for (int i = 0; i < endExclusive; i++) {
      if (stopIndices[i] == stopIdx) return true;
    }
    return false;
  }

  /// Earliest first departure time string (e.g. "06:30")
  String get firstDepartureStr {
    if (mode == TransportMode.mtr) return '05:50';
    int minStart = 9999;
    for (final iv in schedules) {
      if (iv.length >= 3) {
        final sM = (iv[1] as num).toInt();
        if (sM < minStart) minStart = sM;
      }
    }
    return minStart == 9999 ? '06:00' : _fmtMin(minStart);
  }

  /// Compact service hours range (e.g. "06:30–00:45")
  String get serviceHoursRange {
    if (mode == TransportMode.mtr) return '05:50–00:55';
    int minStart = 9999;
    int maxEnd = 0;
    for (final iv in schedules) {
      if (iv.length < 3) continue;
      final sM = (iv[1] as num).toInt();
      final eM = (iv[2] as num).toInt();
      if (sM < minStart) minStart = sM;
      if (eM > maxEnd) maxEnd = eM;
    }
    if (minStart == 9999) return '常規服務';
    return '${_fmtMin(minStart)}–${_fmtMin(maxEnd)}';
  }

  /// Estimated headway frequency for the given Hong Kong time-of-day
  String estimatedHeadway(DateTime hkTime) {
    final h = hkTime.hour;
    final isWeekday = hkTime.weekday >= 1 && hkTime.weekday <= 5;
    final isPeak = isWeekday && ((h >= 7 && h <= 9) || (h >= 17 && h <= 19));
    final isLate = h >= 23 || h < 6;

    if (mode == TransportMode.mtr) {
      if (routeNo == 'AEL') return '約 10 分鐘一班';
      if (routeNo == 'DRL') return '約 10–20 分鐘一班';
      if (isPeak) return '約 2–4 分鐘一班';
      if (isLate) return '約 6–10 分鐘一班';
      return '約 4–6 分鐘一班';
    }

    if (routeNo.startsWith('N')) {
      return '約 20–30 分鐘一班';
    }

    // Special peak-only short-window routes
    if (serviceType != '1') {
      return '約 15–20 分鐘一班';
    }

    if (mode == TransportMode.tram) {
      if (isPeak) return '約 2–4 分鐘一班';
      if (isLate) return '約 10–15 分鐘一班';
      return '約 4–8 分鐘一班';
    }

    if (mode == TransportMode.lrt) {
      if (isPeak) return '約 4–8 分鐘一班';
      if (isLate) return '約 12–18 分鐘一班';
      return '約 6–12 分鐘一班';
    }

    if (mode == TransportMode.mtrBus) {
      if (isPeak) return '約 6–10 分鐘一班';
      if (isLate) return '約 15–20 分鐘一班';
      return '約 10–15 分鐘一班';
    }

    if (mode == TransportMode.nlb) {
      if (isPeak) return '約 15–20 分鐘一班';
      if (isLate) return '約 30–40 分鐘一班';
      return '約 20–30 分鐘一班';
    }

    if (mode == TransportMode.starFerry) {
      if (isPeak) return '約 6–8 分鐘一班';
      if (isLate) return '約 10–12 分鐘一班';
      return '約 8–10 分鐘一班';
    }

    if (mode == TransportMode.ferry) {
      if (isPeak) return '約 25–35 分鐘一班';
      return '約 30–45 分鐘一班';
    }

    if (mode == TransportMode.gmb) {
      if (isPeak) return '約 6–10 分鐘一班';
      if (isLate) return '約 15–20 分鐘一班';
      return '約 10–15 分鐘一班';
    }

    if (isPeak) return '約 8–12 分鐘一班';
    if (isLate) return '約 18–25 分鐘一班';
    return '約 12–18 分鐘一班';
  }

  /// Resolves today's real headway interval (active at [hkTime], or next
  /// interval today if between intervals). Returns `null` when today has no
  /// intervals carrying real `iv[3]` headways (or if already past the last one).
  ({
    int startMin,
    int endMin,
    int headwayMin,
    bool isActiveNow,
    bool hasMultipleIntervalsToday,
  })? realHeadwayInterval(DateTime hkTime, Set<String> holidays) {
    if (schedules.isEmpty) return null;
    final dayBit = _dayBitForDate(hkTime, holidays);
    final prevDayBit =
        _dayBitForDate(hkTime.subtract(const Duration(days: 1)), holidays);
    final curMin = hkTime.hour * 60 + hkTime.minute;

    final todayWithHw = <({int s, int e, int hw})>[];
    int todayIntervalCount = 0;
    for (final iv in schedules) {
      if (iv.length < 3) continue;
      final mask = (iv[0] as num).toInt();
      if ((mask & (1 << dayBit)) != 0) {
        todayIntervalCount++;
        if (iv.length >= 4 && iv[3] is num) {
          final hw = (iv[3] as num).toInt();
          if (hw > 0) {
            todayWithHw.add((
              s: (iv[1] as num).toInt(),
              e: (iv[2] as num).toInt(),
              hw: hw,
            ));
          }
        }
      }
    }

    // 1. Active interval on today's schedule
    for (final iv in todayWithHw) {
      if (curMin >= iv.s && curMin <= iv.e) {
        return (
          startMin: iv.s,
          endMin: iv.e,
          headwayMin: iv.hw,
          isActiveNow: true,
          hasMultipleIntervalsToday: todayIntervalCount > 1,
        );
      }
    }

    // 2. Overnight continuation from yesterday (end >= 1440)
    for (final iv in schedules) {
      if (iv.length < 4 || iv[3] is! num) continue;
      final hw = (iv[3] as num).toInt();
      if (hw <= 0) continue;
      final mask = (iv[0] as num).toInt();
      final endM = (iv[2] as num).toInt();
      if (endM >= 1440 &&
          (mask & (1 << prevDayBit)) != 0 &&
          curMin <= endM - 1440) {
        return (
          startMin: (iv[1] as num).toInt(),
          endMin: endM,
          headwayMin: hw,
          isActiveNow: true,
          hasMultipleIntervalsToday: todayIntervalCount > 1,
        );
      }
    }

    // 3. Between intervals today -> next upcoming interval
    todayWithHw.sort((a, b) => a.s.compareTo(b.s));
    for (final iv in todayWithHw) {
      if (iv.s > curMin) {
        return (
          startMin: iv.s,
          endMin: iv.e,
          headwayMin: iv.hw,
          isActiveNow: false,
          hasMultipleIntervalsToday: todayIntervalCount > 1,
        );
      }
    }
    return null;
  }

  /// Whether any interval matching [hkTime]'s day-of-week/holiday bitmask
  /// carries real `iv[3]` headway data.
  bool hasRealHeadwayIntervalsToday(DateTime hkTime, Set<String> holidays) {
    if (schedules.isEmpty) return false;
    final dayBit = _dayBitForDate(hkTime, holidays);
    for (final iv in schedules) {
      if (iv.length < 4 || iv[3] is! num) continue;
      if ((iv[3] as num).toInt() <= 0) continue;
      if (((iv[0] as num).toInt() & (1 << dayBit)) != 0) return true;
    }
    return false;
  }

  /// Formats the real headway text for [hkTime] (active window if >1 interval
  /// today, next interval if between intervals, `'今日已無班次'` if all today's
  /// intervals ended), or returns `null` if today lacks real `iv[3]` headways.
  String? realHeadwayDisplay(DateTime hkTime, Set<String> holidays) {
    final match = realHeadwayInterval(hkTime, holidays);
    if (match != null) {
      if (!match.isActiveNow) {
        return '下時段 ${_fmtMin(match.startMin)}–${_fmtMin(match.endMin)} 約 ${match.headwayMin} 分鐘一班';
      }
      if (match.hasMultipleIntervalsToday) {
        return '${_fmtMin(match.startMin)}–${_fmtMin(match.endMin)} 約 ${match.headwayMin} 分鐘一班';
      }
      return '約 ${match.headwayMin} 分鐘一班';
    }
    if (hasRealHeadwayIntervalsToday(hkTime, holidays)) {
      return '今日已無班次';
    }
    return null;
  }

  /// Formats consecutive departure gaps from a sorted list of today's
  /// explicit departure minutes. Returns `'約 N 分鐘一班'` only when all gaps
  /// are equal within 1 minute; otherwise returns a time-windowed min–max
  /// range (`'HH:mm–HH:mm 每 min–max 分鐘一班'`).
  static String? formatExplicitScheduleGaps(
    List<int> sortedDeps, {
    bool includeWindow = true,
  }) {
    if (sortedDeps.length < 3) return null;
    int? minGap;
    int? maxGap;
    for (var i = 1; i < sortedDeps.length; i++) {
      final g = sortedDeps[i] - sortedDeps[i - 1];
      if (g <= 0) continue;
      if (minGap == null || g < minGap) minGap = g;
      if (maxGap == null || g > maxGap) maxGap = g;
    }
    if (minGap == null || maxGap == null) return null;
    if (maxGap - minGap <= 1) {
      final avg = ((minGap + maxGap) / 2).round();
      return '約 $avg 分鐘一班';
    }
    if (includeWindow) {
      return '${_fmtMin(sortedDeps.first)}–${_fmtMin(sortedDeps.last)} 每 $minGap–$maxGap 分鐘一班';
    }
    return '每 $minGap–$maxGap 分鐘一班';
  }

  /// All sorted, deduplicated explicit `iv[4]` departure minutes matching
  /// [hkTime]'s day-of-week/holiday bitmask.
  List<int> explicitDeparturesToday(DateTime hkTime, Set<String> holidays) {
    if (schedules.isEmpty) return const [];
    final dayBit = _dayBitForDate(hkTime, holidays);
    final set = <int>{};
    for (final iv in schedules) {
      if (iv.length < 5 || iv[4] is! List) continue;
      final mask = (iv[0] as num).toInt();
      if ((mask & (1 << dayBit)) == 0) continue;
      for (final raw in iv[4] as List) {
        if (raw is num) set.add(raw.toInt());
      }
    }
    if (set.isEmpty) return const [];
    return set.toList()..sort();
  }

  /// Formats explicit departure status for [hkTime]. For ferries, includes the
  /// next 2–3 departures (`之後 HH:mm、...`) or equal-gap headway (`約 N 分鐘一班`)
  /// and never displays a single fixed interval when departure gaps vary.
  String explicitDeparturesSummary(DateTime hkTime, Set<String> holidays) {
    final nextDep = nextDepartureMin(hkTime, holidays);
    if (nextDep == null) return '今日已無班次';
    if (mode != TransportMode.ferry && mode != TransportMode.starFerry) {
      return '下一班 ${_fmtMin(nextDep)}';
    }
    final deps = explicitDeparturesToday(hkTime, holidays);
    final gapText = formatExplicitScheduleGaps(deps);
    if (gapText != null && gapText.startsWith('約 ')) {
      return '下一班 ${_fmtMin(nextDep)} · $gapText';
    }
    final after = deps.where((m) => m > nextDep).take(3).map(_fmtMin).toList();
    if (after.isNotEmpty) {
      return '下一班 ${_fmtMin(nextDep)} · 之後 ${after.join('、')}';
    }
    return '下一班 ${_fmtMin(nextDep)}';
  }

  /// Real interval headway text when today has real intervals, otherwise falls
  /// back to time-of-day heuristic [estimatedHeadway].
  String headwayOrEstimatedDisplay(
    DateTime hkTime,
    Set<String> holidays, {
    bool tagEstimated = true,
  }) {
    if (hasExplicitDeparturesAt(hkTime, holidays)) {
      return explicitDeparturesSummary(hkTime, holidays);
    }
    final realText = realHeadwayDisplay(hkTime, holidays);
    if (realText != null) return realText;
    final est = estimatedHeadway(hkTime);
    return tagEstimated ? '$est（估算）' : est;
  }

  /// Real headway in minutes from [schedules] (`iv[3]`) matching [hkTime]
  /// (holiday-aware, handling `end >= 1440` overnight wrap), or `null` if unavailable.
  int? realHeadwayMin(DateTime hkTime, Set<String> holidays) {
    if (schedules.isEmpty) return null;
    final dayBit = _dayBitForDate(hkTime, holidays);
    final prevDayBit =
        _dayBitForDate(hkTime.subtract(const Duration(days: 1)), holidays);
    final curMin = hkTime.hour * 60 + hkTime.minute;

    for (final iv in schedules) {
      if (iv.length < 4 || iv[3] is! num) continue;
      final hw = (iv[3] as num).toInt();
      if (hw <= 0) continue;
      final mask = (iv[0] as num).toInt();
      final startM = (iv[1] as num).toInt();
      final endM = (iv[2] as num).toInt();
      if ((mask & (1 << dayBit)) != 0 && curMin >= startM && curMin <= endM) {
        return hw;
      }
      if (endM >= 1440 && (mask & (1 << prevDayBit)) != 0) {
        if (curMin <= endM - 1440) {
          return hw;
        }
      }
    }
    return null;
  }

  /// Combined day-of-week/holiday bitmask across all schedule intervals
  /// (bit 0 = Sun/PH, bits 1..6 = Mon..Sat), or `0` if unscheduled.
  int get combinedDayMask {
    var combined = 0;
    for (final iv in schedules) {
      if (iv.length < 3) continue;
      combined |= (iv[0] as num).toInt();
    }
    return combined;
  }

  /// Whether any schedule interval covers [hkDate]'s day-of-week / holiday bit.
  bool operatesOnDay(DateTime hkDate, Set<String> holidays) {
    final mask = combinedDayMask;
    if (mask == 0) return schedules.isEmpty;
    final dayBit = _dayBitForDate(hkDate, holidays);
    return (mask & (1 << dayBit)) != 0;
  }

  /// Whether [hkTime] should resolve against an explicit departures list
  /// (`iv[4]`) rather than frequency-band headways.
  ///
  /// For mixed-mode routes that have both fixed-time trips and frequency bands
  /// on the same day, an active or sooner-upcoming frequency band takes precedence
  /// over an already-departed or later fixed trip.
  bool hasExplicitDeparturesAt(DateTime hkTime, Set<String> holidays) {
    if (schedules.isEmpty) return false;
    final dayBit = _dayBitForDate(hkTime, holidays);
    final prevDayBit =
        _dayBitForDate(hkTime.subtract(const Duration(days: 1)), holidays);
    final curMin = hkTime.hour * 60 + hkTime.minute;

    final explicitIvs = <List<dynamic>>[];
    final freqOnlyIvs = <List<dynamic>>[];
    for (final iv in schedules) {
      if (iv.length < 3) continue;
      final mask = (iv[0] as num).toInt();
      final endM = (iv[2] as num).toInt();
      final matchesToday = (mask & (1 << dayBit)) != 0;
      final matchesPrevOvernight =
          endM >= 1440 && (mask & (1 << prevDayBit)) != 0 && curMin <= endM - 1440;
      if (!matchesToday && !matchesPrevOvernight) continue;
      if (iv.length >= 5 && iv[4] is List) {
        explicitIvs.add(iv);
      } else {
        freqOnlyIvs.add(iv);
      }
    }
    if (explicitIvs.isEmpty) return false;
    if (freqOnlyIvs.isEmpty) return true;

    int? nextFreqStart;
    for (final iv in freqOnlyIvs) {
      final mask = (iv[0] as num).toInt();
      final sM = (iv[1] as num).toInt();
      final eM = (iv[2] as num).toInt();
      if ((mask & (1 << dayBit)) != 0) {
        if (curMin >= sM && curMin <= eM) return false;
        if (sM > curMin && (nextFreqStart == null || sM < nextFreqStart)) {
          nextFreqStart = sM;
        }
      }
      if (eM >= 1440 &&
          (mask & (1 << prevDayBit)) != 0 &&
          curMin <= eM - 1440) {
        return false;
      }
    }

    for (final iv in explicitIvs) {
      final mask = (iv[0] as num).toInt();
      if ((mask & (1 << dayBit)) == 0) continue;
      final sM = (iv[1] as num).toInt();
      final eM = (iv[2] as num).toInt();
      if (curMin >= sM - 15 && curMin <= eM + 25) return true;
    }

    final nextDep = nextDepartureMin(hkTime, holidays);
    return nextDep != null &&
        (nextFreqStart == null || nextDep < nextFreqStart);
  }

  /// Next departure minute (`>= curMin`) from `schedules` intervals matching
  /// today's `dayMask` (holiday-aware) with `iv[4]` present, or `null` if none
  /// remain today.
  int? nextDepartureMin(DateTime hkTime, Set<String> holidays) {
    if (schedules.isEmpty) return null;
    final dayBit = _dayBitForDate(hkTime, holidays);
    final curMin = hkTime.hour * 60 + hkTime.minute;
    int? best;
    for (final iv in schedules) {
      if (iv.length < 5 || iv[4] is! List) continue;
      final mask = (iv[0] as num).toInt();
      if ((mask & (1 << dayBit)) == 0) continue;
      for (final raw in iv[4] as List) {
        if (raw is! num) continue;
        final m = raw.toInt();
        if (m >= curMin && (best == null || m < best)) {
          best = m;
        }
      }
    }
    return best;
  }

  /// Unified service status + official operating hours + headway/next-departure string
  String statusAndScheduleBanner(DateTime hkTime, Set<String> holidays) {
    final running = isOperatingAt(hkTime, holidays);
    final range = serviceHoursRange;
    if (running) {
      if (hasExplicitDeparturesAt(hkTime, holidays)) {
        final depText = explicitDeparturesSummary(hkTime, holidays);
        return '服務中 · $range · $depText';
      }
      final hwText = headwayOrEstimatedDisplay(hkTime, holidays);
      return '服務中 · $range · $hwText';
    }
    final curMin = hkTime.hour * 60 + hkTime.minute;
    final dayBit = _dayBitForDate(hkTime, holidays);
    final hadEarlierToday = schedules.any((iv) =>
        iv.length >= 3 &&
        ((iv[0] as num).toInt() & (1 << dayBit)) != 0 &&
        (iv[1] as num).toInt() < curMin);
    if (hadEarlierToday) {
      final nextIv = realHeadwayInterval(hkTime, holidays);
      if (nextIv != null && !nextIv.isActiveNow) {
        return '暫停服務 · $range · 下時段 ${_fmtMin(nextIv.startMin)}–${_fmtMin(nextIv.endMin)} 約 ${nextIv.headwayMin} 分鐘一班';
      }
    }
    return '現已收車 · 頭班車 $firstDepartureStr（$range）';
  }
}

/// Unified selectable location (either a real DB stop or a geocoded HK address)
class TransitPlace {
  final String id;
  final String nameZh;
  final String nameEn;
  final double lat;
  final double lng;
  final PlaceCategory category;
  final String subtitle;
  final int? dbStopIdx;
  final bool isGps;

  const TransitPlace({
    required this.id,
    required this.nameZh,
    required this.nameEn,
    required this.lat,
    required this.lng,
    required this.category,
    required this.subtitle,
    this.dbStopIdx,
    this.isGps = false,
  });

  factory TransitPlace.fromDbStop(DbStop s, {String? routePreview}) {
    final sub = routePreview != null && routePreview.isNotEmpty
        ? '${s.operatorSummary} · $routePreview'
        : '${s.operatorSummary} · ${s.nameEn}';
    return TransitPlace(
      id: 'stop-${s.stopId}',
      nameZh: s.isMtr ? '${s.nameZh}站 (港鐵)' : s.nameZh,
      nameEn: s.nameEn,
      lat: s.lat,
      lng: s.lng,
      category: s.primaryCategory,
      subtitle: sub,
      dbStopIdx: s.idx,
    );
  }
}

class MtrFareTuple {
  final double adult;
  final double student;
  final double joyYou60;
  final double child;

  const MtrFareTuple(this.adult, this.student, this.joyYou60, this.child);

  double forPassenger(PassengerType type) {
    switch (type) {
      case PassengerType.adult:
        return adult;
      case PassengerType.student:
        return student;
      case PassengerType.elderly:
        return joyYou60;
      case PassengerType.child:
        return child;
    }
  }
}

/// Minimum safety margin (seconds) required to catch a bus/GMB/NLB arrival
/// when sub-minute ETA timestamps (`secondsToArrival`) are available.
const int kCatchBufferSec = 45;

class EtaEntry {
  final int minutes;
  final int? secondsToArrival;
  final String remark;
  final String? operatorTag; // e.g. '九巴' or '城巴' for joint cross-harbour routes
  final String? platform;
  final bool isLive;

  const EtaEntry({
    required this.minutes,
    this.secondsToArrival,
    this.remark = '',
    this.operatorTag,
    this.platform,
    this.isLive = true,
  });

  /// Whether this ETA is catchable after arriving at the stop at
  /// [arriveStopMin] minutes. When [secondsToArrival] is known, requires
  /// `secondsToArrival >= arriveStopMin * 60 + kCatchBufferSec`; otherwise falls
  /// back to integer-minute comparison with [fallbackBufferMin].
  bool isCatchableAfter(int arriveStopMin, {int fallbackBufferMin = 0}) {
    final sec = secondsToArrival;
    if (sec != null) {
      return sec >= arriveStopMin * 60 + kCatchBufferSec;
    }
    return minutes.clamp(0, 90) >= arriveStopMin + fallbackBufferMin;
  }

  /// Comparison key (seconds) for ordering catchable ETAs consistently.
  int get catchSortSeconds => secondsToArrival ?? minutes.clamp(0, 90) * 60;

  String formatShort() {
    final base = minutes == 0 ? '即將到站' : '$minutes分鐘';
    if (operatorTag != null && operatorTag!.isNotEmpty) {
      return '$base($operatorTag)';
    }
    if (remark.isNotEmpty && remark != '原定班次' && remark.length <= 8) {
      return '$base($remark)';
    }
    return base;
  }
}

class FirstLegEtaMatch {
  final int walkMin;
  final int waitMin;
  final int matchedEtaMin;
  final bool isTight;

  const FirstLegEtaMatch({
    required this.walkMin,
    required this.waitMin,
    required this.matchedEtaMin,
    required this.isTight,
  });
}

class RouteLeg {
  final TransportMode mode;
  final int? routeIdx;
  final int? stopIdx;
  final String routeNo;
  final String routeDisplay;
  final String fromName;
  final String toName;
  final int stopsCount;
  final int durationMin;
  final double adultFare;
  final double fullAdultFare;
  final String note;
  // Real DATA.GOV.HK identifiers for live ETA queries
  final String? stopId;
  final String? bound;
  final String? serviceType;
  final String? gtfsId;
  final String? mtrLine;
  final String? mtrFromSta;
  final String? mtrToSta;
  final MtrFareTuple? exactMtrFare;
  List<EtaEntry> etas;
  // Structured walk & transfer wait metadata for unified cumulative timeline calculation
  final bool isTransferLeg;
  final int? walkMin;
  final int? walkMeters;
  final String? walkDetailExtra;
  final int? estimatedWaitMin;
  final String? headwayHint;
  final int? liveWaitMin;
  final int? matchedEtaMin;
  final bool isTightConnection;
  final int? rideMin;
  final int? arriveStopMin;
  final bool usesHolidayFare;
  /// 1-based boarding stop sequence within [routeIdx] (`1` = terminus/first stop).
  final int? boardStopSeq;
  final double? fromLat;
  final double? fromLng;
  final double? toLat;
  final double? toLng;
  /// Stop/station IDs for walk/transfer legs so sameness is decided by identity.
  final String? fromStopId;
  final String? toStopId;
  /// Ranking-only terrain penalty (min) for walk legs; never in durationMin.
  final double climbPenaltyMin;
  /// Signed gradient (dh / straight metres) of a walk leg; 0 if unknown.
  final double walkGradient;
  /// Walk leg ascent gradient >= 0.25 (see MtrGuideData.kHardSlopeGradient).
  final bool hardSlope;

  RouteLeg({
    required this.mode,
    this.routeIdx,
    this.stopIdx,
    required this.routeNo,
    required this.routeDisplay,
    required this.fromName,
    required this.toName,
    required this.stopsCount,
    required this.durationMin,
    required this.adultFare,
    double? fullAdultFare,
    required this.note,
    this.stopId,
    this.bound,
    this.serviceType,
    this.gtfsId,
    this.mtrLine,
    this.mtrFromSta,
    this.mtrToSta,
    this.exactMtrFare,
    this.etas = const [],
    this.isTransferLeg = false,
    this.walkMin,
    this.walkMeters,
    this.walkDetailExtra,
    this.estimatedWaitMin,
    this.headwayHint,
    this.liveWaitMin,
    this.matchedEtaMin,
    this.isTightConnection = false,
    this.rideMin,
    this.arriveStopMin,
    this.usesHolidayFare = false,
    this.boardStopSeq,
    this.fromLat,
    this.fromLng,
    this.toLat,
    this.toLng,
    this.fromStopId,
    this.toStopId,
    this.climbPenaltyMin = 0.0,
    this.walkGradient = 0.0,
    this.hardSlope = false,
  }) : fullAdultFare = fullAdultFare ?? adultFare;

  static double _straightMeters(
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
    return 2.0 * r * math.atan2(math.sqrt(a), math.sqrt(1.0 - a));
  }

  static String _normalizeStationEndpoint(String raw) {
    var s = raw.trim().toLowerCase();
    s = s.replaceAll(RegExp(r'[\(（][^\)）]*[\)）]'), '');
    s = s.replaceAll(RegExp(r'\s+'), '');
    for (final suffix in const ['港鐵站', '鐵路站', '地鐵站', '站']) {
      if (s.endsWith(suffix) && s.length > suffix.length) {
        s = s.substring(0, s.length - suffix.length);
        break;
      }
    }
    return s;
  }

  /// Whether this leg can open a meaningful walking map (distinct non-null
  /// endpoints >= 60m straight distance apart and different station names).
  bool get hasWalkMap {
    if (fromLat == null || fromLng == null || toLat == null || toLng == null) {
      return false;
    }
    if (fromLat == toLat && fromLng == toLng) return false;
    if (_straightMeters(fromLat!, fromLng!, toLat!, toLng!) < 60.0) {
      return false;
    }
    if (isTransferLeg && routeNo == '站內轉線') return false;
    final normFrom = _normalizeStationEndpoint(fromName);
    final normTo = _normalizeStationEndpoint(toName);
    if (normFrom.isNotEmpty && normFrom == normTo) {
      return false;
    }
    return true;
  }

  bool get hasWalkCoords => hasWalkMap;

  RouteLeg copyWith({
    int? durationMin,
    String? note,
    List<EtaEntry>? etas,
    bool? isTransferLeg,
    int? walkMin,
    int? walkMeters,
    String? walkDetailExtra,
    int? estimatedWaitMin,
    String? headwayHint,
    int? liveWaitMin,
    bool clearLiveWait = false,
    int? matchedEtaMin,
    bool clearMatchedEta = false,
    bool? isTightConnection,
    int? rideMin,
    int? arriveStopMin,
    bool? usesHolidayFare,
    int? boardStopSeq,
  }) {
    return RouteLeg(
      mode: mode,
      routeIdx: routeIdx,
      stopIdx: stopIdx,
      routeNo: routeNo,
      routeDisplay: routeDisplay,
      fromName: fromName,
      toName: toName,
      stopsCount: stopsCount,
      durationMin: durationMin ?? this.durationMin,
      adultFare: adultFare,
      fullAdultFare: fullAdultFare,
      note: note ?? this.note,
      stopId: stopId,
      bound: bound,
      serviceType: serviceType,
      gtfsId: gtfsId,
      mtrLine: mtrLine,
      mtrFromSta: mtrFromSta,
      mtrToSta: mtrToSta,
      exactMtrFare: exactMtrFare,
      etas: etas ?? this.etas,
      isTransferLeg: isTransferLeg ?? this.isTransferLeg,
      walkMin: walkMin ?? this.walkMin,
      walkMeters: walkMeters ?? this.walkMeters,
      walkDetailExtra: walkDetailExtra ?? this.walkDetailExtra,
      estimatedWaitMin: estimatedWaitMin ?? this.estimatedWaitMin,
      headwayHint: headwayHint ?? this.headwayHint,
      liveWaitMin: clearLiveWait ? null : (liveWaitMin ?? this.liveWaitMin),
      matchedEtaMin: clearMatchedEta ? null : (matchedEtaMin ?? this.matchedEtaMin),
      isTightConnection: isTightConnection ?? this.isTightConnection,
      rideMin: rideMin ?? this.rideMin,
      arriveStopMin: arriveStopMin ?? this.arriveStopMin,
      usesHolidayFare: usesHolidayFare ?? this.usesHolidayFare,
      boardStopSeq: boardStopSeq ?? this.boardStopSeq,
      fromLat: fromLat,
      fromLng: fromLng,
      toLat: toLat,
      toLng: toLng,
      fromStopId: fromStopId,
      toStopId: toStopId,
      climbPenaltyMin: climbPenaltyMin,
      walkGradient: walkGradient,
      hardSlope: hardSlope,
    );
  }

  Color get badgeColor => mode == TransportMode.mtr
      ? TransportModeX.mtrLineColor(mtrLine ?? routeNo)
      : mode.color;

  Color get badgeTextColor => mode == TransportMode.mtr
      ? TransportModeX.mtrLineTextColor(mtrLine ?? routeNo)
      : mode.textColor;

  bool get isSectionFare =>
      mode != TransportMode.walk &&
      mode != TransportMode.mtr &&
      fullAdultFare > adultFare + 0.05;

  /// Genuinely free transit routes (e.g., NLB cemetery shuttles 34S / 7S).
  static const Set<(TransportMode, String)> freeTransitRoutes = {
    (TransportMode.nlb, '34S'),
    (TransportMode.nlb, '7S'),
  };

  bool get isGenuinelyFreeRoute =>
      freeTransitRoutes.contains((mode, routeNo.trim().toUpperCase()));

  bool get hasUnknownFare =>
      mode != TransportMode.walk &&
      mode != TransportMode.mtr &&
      adultFare <= 0 &&
      !isGenuinelyFreeRoute;
}

class RouteOption {
  final String id;
  final String title;
  final List<RouteLeg> legs;
  final int totalTimeMin;
  final double originalAdultFare;
  final double discountedAdultFare;
  final String? discountDescription;
  final bool hasLiveEta;
  final bool isHigherFareFallback;
  final bool isWalkRadiusFallback;
  final double backtrackPenaltyMin;

  const RouteOption({
    required this.id,
    required this.title,
    required this.legs,
    required this.totalTimeMin,
    required this.originalAdultFare,
    required this.discountedAdultFare,
    this.discountDescription,
    this.hasLiveEta = false,
    this.isHigherFareFallback = false,
    this.isWalkRadiusFallback = false,
    this.backtrackPenaltyMin = 0.0,
  });

  RouteOption copyWith({
    double? backtrackPenaltyMin,
    bool? isWalkRadiusFallback,
  }) =>
      RouteOption(
        id: id,
        title: title,
        legs: legs,
        totalTimeMin: totalTimeMin,
        originalAdultFare: originalAdultFare,
        discountedAdultFare: discountedAdultFare,
        discountDescription: discountDescription,
        hasLiveEta: hasLiveEta,
        isHigherFareFallback: isHigherFareFallback,
        isWalkRadiusFallback: isWalkRadiusFallback ?? this.isWalkRadiusFallback,
        backtrackPenaltyMin: backtrackPenaltyMin ?? this.backtrackPenaltyMin,
      );

  int get transfers {
    final transitLegs = legs.where((l) => l.mode != TransportMode.walk).length;
    return transitLegs > 0 ? transitLegs - 1 : 0;
  }

  bool get hasSectionFare => legs.any((l) => l.isSectionFare);

  bool get hasUnknownFare => legs.any((l) => l.hasUnknownFare);

  /// Matches the earliest catchable live ETA (T_valid >= W1) for the first transit leg.
  /// Returns null if there are no live ETAs or all ETAs are earlier than initial walk W1.
  FirstLegEtaMatch? firstLegEtaMatch() {
    int walkBeforeFirstTransit = 0;
    for (final l in legs) {
      if (l.mode == TransportMode.walk) {
        walkBeforeFirstTransit += l.durationMin;
      } else {
        if (l.etas.isEmpty) return null;
        EtaEntry? bestCatchable;
        for (final eta in l.etas) {
          if (eta.isCatchableAfter(walkBeforeFirstTransit)) {
            if (bestCatchable == null ||
                eta.catchSortSeconds < bestCatchable.catchSortSeconds) {
              bestCatchable = eta;
            }
          }
        }
        if (bestCatchable == null) return null;
        final bestCatchableEta = bestCatchable.minutes.clamp(0, 90);
        final wait = (bestCatchableEta - walkBeforeFirstTransit).clamp(0, 90);
        return FirstLegEtaMatch(
          walkMin: walkBeforeFirstTransit,
          waitMin: wait,
          matchedEtaMin: bestCatchableEta,
          isTight: bestCatchableEta == walkBeforeFirstTransit &&
              walkBeforeFirstTransit > 0,
        );
      }
    }
    return null;
  }

  /// Additional waiting minutes at the first transit stop after accounting for
  /// the initial walk time to reach that stop.
  ///
  /// Live ETAs are measured from departure ("now"), so the initial walk happens
  /// in parallel with the vehicle approaching the stop:
  /// e.g. walk 8 min + bus ETA 15 min -> extra wait at stop is 7 min, so time
  /// from departure to boarding is 15 min (not 8 + 15 = 23 min).
  /// If an earlier ETA is shorter than the walk time (un-catchable), selects
  /// the earliest catchable ETA >= initial walk time.
  int firstLegExtraWaitMin() {
    return firstLegEtaMatch()?.waitMin ?? 0;
  }

  /// Effective total trip duration (minutes) including waiting time.
  /// Once [RoutePlanner.recalculateRouteTimeline] has baked wait time into every
  /// transit leg (indicated by `rideMin != null`), [totalTimeMin] already equals
  /// the full effective trip duration without double-counting.
  int effectiveTotalTimeMin({bool includeLiveWait = true}) {
    final bt = backtrackPenaltyMin.round();
    for (final l in legs) {
      if (l.mode != TransportMode.walk) {
        if (l.rideMin != null) {
          return totalTimeMin + bt;
        }
        break;
      }
    }
    if (!includeLiveWait) return totalTimeMin + bt;
    return totalTimeMin + firstLegExtraWaitMin() + bt;
  }
}
