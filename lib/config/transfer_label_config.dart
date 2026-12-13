import '../models/transit_models.dart';

/// Centralized configuration and resolver for planner route-detail timeline
/// transfer labels.
///
/// Rules:
/// - Heavy rail = MTR lines excluding Airport Express (`AEL`).
/// - Non-heavy = bus, minibus, tram, LRT, ferry, Airport Express (`AEL`).
/// - A (non-heavy <-> non-heavy) and B (non-heavy <-> heavy rail):
///   same stop/station identity (`fromStopId == toStopId`, non-empty) -> `'同站轉乘'`;
///   different stops -> `'[alighting stop] → [boarding stop]'`.
/// - C (heavy <-> heavy, direct):
///   `'同站轉乘'` ONLY at [kHeavyRailSameStationIds] or [kHeavyRailConnectedStationPairs];
///   any other heavy-rail transfer -> `'[alighting station] → [boarding station]'`.
/// - `'站內轉線'` is never emitted in the timeline.
class TransferLabelConfig {
  TransferLabelConfig._();

  /// The 20 MTR heavy-rail interchange stations that display `'同站轉乘'`
  /// for direct heavy-rail to heavy-rail transfers, keyed by official MTR
  /// station ID (avoids CJK character variants such as 茘景 vs 荔景).
  static const Set<String> kHeavyRailSameStationIds = {
    'LAK', // 荔景
    'MEF', // 美孚
    'PRE', // 太子
    'MOK', // 旺角
    'YMT', // 油麻地
    'ADM', // 金鐘
    'CEN', // 中環
    'SUN', // 欣澳
    'NAC', // 南昌
    'HOK', // 香港
    'HUH', // 紅磡
    'KOT', // 九龍塘
    'TAW', // 大圍
    'DIH', // 鑽石山
    'HOM', // 何文田
    'YAT', // 油塘
    'TIK', // 調景嶺
    'TKO', // 將軍澳
    'NOP', // 北角
    'QUB', // 鰂魚涌
  };

  /// Connected heavy-rail station pairs that display `'同站轉乘'`
  /// for direct heavy-rail to heavy-rail transfers (unordered pairs).
  static const List<(String, String)> kHeavyRailConnectedStationPairs = [
    ('KOW', 'AUS'), // 九龍 <-> 柯士甸
    ('HOK', 'CEN'), // 香港 <-> 中環
    ('TST', 'ETS'), // 尖沙咀 <-> 尖東
  ];

  static bool isHeavyRailLeg(RouteLeg? leg) {
    if (leg == null || leg.mode != TransportMode.mtr) return false;
    final line = (leg.mtrLine ?? leg.routeNo).trim().toUpperCase();
    return line != 'AEL';
  }

  static bool isHeavyRailSameStationTransfer(String? fromId, String? toId) {
    final a = fromId?.trim().toUpperCase() ?? '';
    final b = toId?.trim().toUpperCase() ?? '';
    if (a.isEmpty || b.isEmpty) return false;
    if (a == b) {
      return kHeavyRailSameStationIds.contains(a);
    }
    for (final (p1, p2) in kHeavyRailConnectedStationPairs) {
      if ((a == p1 && b == p2) || (a == p2 && b == p1)) {
        return true;
      }
    }
    return false;
  }

  static bool isSameStopOrStation({
    required RouteLeg transferLeg,
    RouteLeg? prevTransitLeg,
    RouteLeg? nextTransitLeg,
  }) {
    final fromId = _resolveFromId(transferLeg, prevTransitLeg);
    final toId = _resolveToId(transferLeg, nextTransitLeg);
    if (fromId.isEmpty || toId.isEmpty) return false;

    final prevHeavy = isHeavyRailLeg(prevTransitLeg);
    final nextHeavy = isHeavyRailLeg(nextTransitLeg);
    if (prevHeavy && nextHeavy) {
      return isHeavyRailSameStationTransfer(fromId, toId);
    }
    // Rules A (non-heavy <-> non-heavy) and B (non-heavy <-> heavy rail):
    // decided strictly by stop/station identity, never by name or distance alone.
    return fromId == toId;
  }

  static String _resolveFromId(RouteLeg transferLeg, RouteLeg? prevTransitLeg) {
    final direct = transferLeg.fromStopId?.trim();
    if (direct != null && direct.isNotEmpty) return direct;
    final mtrTo = prevTransitLeg?.mtrToSta?.trim();
    if (mtrTo != null && mtrTo.isNotEmpty) return mtrTo;
    return '';
  }

  static String _resolveToId(RouteLeg transferLeg, RouteLeg? nextTransitLeg) {
    final direct = transferLeg.toStopId?.trim();
    if (direct != null && direct.isNotEmpty) return direct;
    final mtrFrom = nextTransitLeg?.mtrFromSta?.trim();
    if (mtrFrom != null && mtrFrom.isNotEmpty) return mtrFrom;
    final stopId = nextTransitLeg?.stopId?.trim();
    if (stopId != null && stopId.isNotEmpty) return stopId;
    return '';
  }

  static String _cleanEndpoint(String s) => s
      .replaceAll(RegExp(r'\s*[（(][東西南北]行方向[）)]'), '')
      .replaceAll(RegExp(r'\s*[（(][A-Z0-9]+\s*出口[）)]'), '')
      .replaceAll(RegExp(r'\s*[（(][^）)]*綫[）)]'), '')
      .trim();

  /// Returns the timeline transfer title for [transferLeg]:
  /// - `'同站轉乘'` when [isSameStopOrStation] is true,
  /// - `'[alighting] → [boarding]'` otherwise, with F4 disambiguation when
  ///   both cleaned names are identical, not both legs are heavy rail, and
  ///   `transferLeg.walkMeters` is non-null (`> 0` -> `（步行約 N 米）`,
  ///   `== 0` -> `（鄰近站位）`).
  static String resolveTransferTitle({
    required RouteLeg transferLeg,
    RouteLeg? prevTransitLeg,
    RouteLeg? nextTransitLeg,
  }) {
    if (isSameStopOrStation(
      transferLeg: transferLeg,
      prevTransitLeg: prevTransitLeg,
      nextTransitLeg: nextTransitLeg,
    )) {
      return '同站轉乘';
    }
    final fromClean = _cleanEndpoint(
      transferLeg.fromName.isNotEmpty
          ? transferLeg.fromName
          : (prevTransitLeg?.toName ?? ''),
    );
    final toClean = _cleanEndpoint(
      transferLeg.toName.isNotEmpty
          ? transferLeg.toName
          : (nextTransitLeg?.fromName ?? ''),
    );
    if (fromClean.isNotEmpty && toClean.isNotEmpty) {
      if (fromClean == toClean) {
        final bothHeavy =
            isHeavyRailLeg(prevTransitLeg) && isHeavyRailLeg(nextTransitLeg);
        final walkMeters = transferLeg.walkMeters;
        if (!bothHeavy && walkMeters != null) {
          if (walkMeters > 0) {
            return '$fromClean → $toClean（步行約 $walkMeters 米）';
          }
          if (walkMeters == 0) {
            return '$fromClean → $toClean（鄰近站位）';
          }
        }
      }
      return '$fromClean → $toClean';
    }
    return fromClean.isNotEmpty ? fromClean : toClean;
  }
}
