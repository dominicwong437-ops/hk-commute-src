import '../models/transit_models.dart';
import 'bbi_rules_v2_fare_calculator.dart';
import 'bbi_rules_v2_matcher.dart';
import 'transit_database.dart';

/// Builds the canonical v2 `route_id` (`opCode|routeNo|bound|serviceType|gtfsId`)
/// matching `tools/bbi/align_directions.py:153-154`.
String? buildBbiV2RouteId(RouteLeg leg, TransitDatabase db) {
  final idx = leg.routeIdx;
  if (idx == null || idx < 0 || idx >= db.routes.length) return null;
  final r = db.routes[idx];
  return '${r.opCode}|${r.routeNo}|${r.bound}|${r.serviceType}|${r.gtfsId}';
}

/// Maps a [TransportMode] to the v2 rule operator wire string, or `null` if
/// no unambiguous mapping exists.
String? mapTransportModeToBbiV2Operator(TransportMode mode) {
  switch (mode) {
    case TransportMode.kmb:
      return 'KMB';
    case TransportMode.lwb:
      return 'LWB';
    case TransportMode.ctb:
      return 'CTB';
    case TransportMode.kmbCtb:
      return 'KMB/CTB';
    case TransportMode.gmb:
      return 'GMB';
    case TransportMode.mtr:
      return 'MTR';
    case TransportMode.lrt:
      return 'LRT';
    case TransportMode.mtrBus:
      return 'MTRBUS';
    case TransportMode.nlb:
      return 'NLB';
    case TransportMode.ferry:
    case TransportMode.starFerry:
      return 'FERRY';
    case TransportMode.tram:
      return 'TRAM';
    case TransportMode.walk:
      return null;
  }
}

/// Converts a HKD fare to integer cents, or `null` if missing/negative/non-finite.
int? toBbiV2NonNegativeCents(double? hkd) {
  if (hkd == null || !hkd.isFinite || hkd < 0) return null;
  return (hkd * 100).round();
}

/// Result of evaluating a single adjacent leg pair against BBI v2 rules.
///
/// Under v2, both "no matching rule" and "not computable" yield
/// [BbiV2PairNoDiscount] — callers must never fall back to legacy rules per leg.
sealed class BbiV2PairResult {
  const BbiV2PairResult();
}

/// A v2 rule matched and produced a computable second-leg payable fare.
final class BbiV2PairApplied extends BbiV2PairResult {
  const BbiV2PairApplied({
    required this.ruleId,
    required this.secondLegPayableCents,
  });

  final String ruleId;
  final int secondLegPayableCents;
}

/// No v2 interchange discount applies to this pair.
final class BbiV2PairNoDiscount extends BbiV2PairResult {
  const BbiV2PairNoDiscount(this.reason);

  final String reason;
}

/// Adapts one transit leg group into a [BbiLegDescriptor] for v2 matching.
///
/// For MTR/LRT, pass all original **unmerged** consecutive MTR legs (uniform
/// mode: all [TransportMode.mtr] or all [TransportMode.lrt]) so every travelled
/// line code (including `AEL`) is preserved in [BbiLegDescriptor.lines]. The
/// exit station (`isFirstLeg == true`) comes from the last leg's `mtrToSta`;
/// the entry station (`isFirstLeg == false`) comes from the first leg's
/// `mtrFromSta`.
///
/// Mixed MTR/LRT groups (or any non-uniform mode within an MTR/LRT group) and
/// non-MTR groups with more than one leg return `null`.
///
/// `RouteLeg.boardStopSeq` is 1-based (`lib/models/transit_models.dart:1354-1355`),
/// whereas `BbiRulesV2Matcher._matchesR8Direction` expects 0-based stop
/// sequences (`lib/services/bbi_rules_v2_matcher.dart:255-285`, matching the
/// 0-based stop indices of `5|R8|O|1|1453` and `5|R8|O|2|8769` in
/// `assets/hk_transit_db.bin`). Invalid values (`boardStopSeq < 1` or
/// `stopsCount < 1`) become `null`.
BbiLegDescriptor? adaptTransitLegsToV2Descriptor(
  List<RouteLeg> legs, {
  required TransitDatabase db,
  required bool isFirstLeg,
}) {
  if (legs.isEmpty) return null;

  final primary = legs.first;
  final operator = mapTransportModeToBbiV2Operator(primary.mode);
  if (operator == null) return null;

  final isMtrOrLrt =
      primary.mode == TransportMode.mtr || primary.mode == TransportMode.lrt;

  if (isMtrOrLrt) {
    // Reject mixed MTR/LRT (or any non-uniform mode) groups.
    if (legs.any((leg) => leg.mode != primary.mode)) return null;
    if (primary.mode == TransportMode.lrt && legs.length != 1) return null;

    final stationCode = isFirstLeg ? legs.last.mtrToSta : legs.first.mtrFromSta;
    final lines = <String>{
      for (final leg in legs)
        if (leg.mtrLine != null && leg.mtrLine!.isNotEmpty) leg.mtrLine!,
    };
    return BbiLegDescriptor(
      operator: operator,
      routeId: primary.mode == TransportMode.lrt
          ? buildBbiV2RouteId(primary, db)
          : null,
      stationCodes: stationCode != null && stationCode.isNotEmpty
          ? <String>{stationCode}
          : const <String>{},
      lines: lines,
      isLightRail: primary.mode == TransportMode.lrt,
    );
  }

  // Non-MTR groups must contain exactly one leg.
  if (legs.length != 1) return null;

  final int? boardingStopSeq0 =
      (primary.boardStopSeq != null && primary.boardStopSeq! >= 1)
          ? primary.boardStopSeq! - 1
          : null;
  final int? alightingStopSeq0 =
      (boardingStopSeq0 != null && primary.stopsCount >= 1)
          ? boardingStopSeq0 + primary.stopsCount
          : null;
  // Preserve stopId verbatim (never trimmed).
  final boardingStopId =
      primary.stopId != null && primary.stopId!.isNotEmpty
          ? primary.stopId
          : null;
  final adultCents = toBbiV2NonNegativeCents(primary.adultFare);
  final fullCents = toBbiV2NonNegativeCents(primary.fullAdultFare);
  final bool? isFullFare = (adultCents != null &&
          fullCents != null &&
          adultCents > 0 &&
          fullCents > 0)
      ? adultCents == fullCents
      : null;

  return BbiLegDescriptor(
    operator: operator,
    routeId: buildBbiV2RouteId(primary, db),
    isLightRail: false,
    boardingStopSeq: boardingStopSeq0,
    alightingStopSeq: alightingStopSeq0,
    boardingStopId: boardingStopId,
    isFullFare: isFullFare,
  );
}

/// Adapts an adjacent pair of transit leg groups into two [BbiLegDescriptor]
/// instances for v2 matching.
///
/// Returns `null` if either side is empty, invalid, mixed MTR/LRT, multi-leg
/// non-MTR, or has no v2 operator mapping.
({BbiLegDescriptor first, BbiLegDescriptor second})? adaptLegPairToV2({
  required List<RouteLeg> firstLegs,
  required List<RouteLeg> secondLegs,
  required TransitDatabase db,
}) {
  final first = adaptTransitLegsToV2Descriptor(
    firstLegs,
    db: db,
    isFirstLeg: true,
  );
  final second = adaptTransitLegsToV2Descriptor(
    secondLegs,
    db: db,
    isFirstLeg: false,
  );
  if (first == null || second == null) return null;
  return (first: first, second: second);
}

bool _isSameNonMtrRoute(
  BbiLegDescriptor firstDesc,
  RouteLeg firstLeg,
  BbiLegDescriptor secondDesc,
  RouteLeg secondLeg,
) {
  if (firstDesc.operator != secondDesc.operator) return false;
  if (firstLeg.mode == TransportMode.mtr ||
      firstLeg.mode == TransportMode.lrt) {
    return false;
  }
  final r1 = firstLeg.routeNo.trim().toUpperCase();
  final r2 = secondLeg.routeNo.trim().toUpperCase();
  return r1.isNotEmpty && r1 == r2;
}

/// Pure BBI v2 adapter combining [BbiRulesV2Matcher] and
/// [BbiRulesV2FareCalculator] for a single adjacent leg pair.
///
/// No legacy fallback is performed and discounts are never chained across more
/// than one pair.
class BbiRulesV2Adapter {
  const BbiRulesV2Adapter({required this.matcher, required this.db});

  final BbiRulesV2Matcher matcher;
  final TransitDatabase db;

  /// Evaluates a single adjacent pair of transit leg groups.
  ///
  /// Missing fares must be passed as `null` and are never coerced to `0`.
  /// Negative fare-cent inputs return [BbiV2PairNoDiscount].
  BbiV2PairResult evaluatePair({
    required List<RouteLeg> firstLegs,
    required List<RouteLeg> secondLegs,
    required DateTime travelDate,
    required PassengerType passengerType,
    PaymentMethod paymentMethod = PaymentMethod.octopus,
    required int? leg1FareCents,
    required int? leg2FareCents,
    required int? leg2FullFareCents,
  }) {
    if ((leg1FareCents != null && leg1FareCents < 0) ||
        (leg2FareCents != null && leg2FareCents < 0) ||
        (leg2FullFareCents != null && leg2FullFareCents < 0)) {
      return const BbiV2PairNoDiscount('Negative fare is not valid');
    }

    final adapted = adaptLegPairToV2(
      firstLegs: firstLegs,
      secondLegs: secondLegs,
      db: db,
    );
    if (adapted == null) {
      return const BbiV2PairNoDiscount(
        'Unable to adapt leg pair to v2 descriptors',
      );
    }

    if (_isSameNonMtrRoute(
      adapted.first,
      firstLegs.first,
      adapted.second,
      secondLegs.first,
    )) {
      return const BbiV2PairNoDiscount(
        'Same route transfer is not eligible',
      );
    }

    final matches = matcher
        .match(
          adapted.first,
          adapted.second,
          travelDate: travelDate,
        )
        .where((rule) => _ruleAllowsPayment(rule.payment, paymentMethod))
        .toList();
    if (matches.isEmpty) {
      return const BbiV2PairNoDiscount('No matching v2 rule');
    }

    final top = matches.first;
    final calc = BbiRulesV2FareCalculator.calculateSecondLegPayable(
      rule: top,
      leg1PaidCents: leg1FareCents,
      leg2FareCents: leg2FareCents,
      leg2FullFareCents: leg2FullFareCents,
      passengerType: passengerType,
    );
    if (!calc.isComputable) {
      return BbiV2PairNoDiscount(calc.reason ?? 'Not computable');
    }

    return BbiV2PairApplied(
      ruleId: top.ruleId,
      secondLegPayableCents: calc.secondLegPayableCents!,
    );
  }
}

bool _ruleAllowsPayment(String paymentField, PaymentMethod paymentMethod) {
  final tokens = paymentField
      .split(';')
      .map((t) => t.trim().toLowerCase())
      .where((t) => t.isNotEmpty)
      .toSet();
  switch (paymentMethod) {
    case PaymentMethod.octopus:
      return tokens.contains('octopus');
    case PaymentMethod.ePayment:
      return tokens.contains('e-payment');
  }
}

/// Sums fares across a [BbiV2LegGroup]'s legs in integer cents.
///
/// Returns `null` if any leg fare is non-finite/negative or if the sum is `0`.
int? sumBbiV2GroupCents(
  List<RouteLeg> legs,
  double Function(RouteLeg leg) selector,
) {
  if (legs.isEmpty) return null;
  int total = 0;
  for (final leg in legs) {
    final cents = toBbiV2NonNegativeCents(selector(leg));
    if (cents == null) return null;
    total += cents;
  }
  return total > 0 ? total : null;
}

/// Ordered group of transit legs from a journey with original 0-based indices.
class BbiV2LegGroup {
  const BbiV2LegGroup({
    required this.legs,
    required this.indices,
  });

  /// Original unmerged [RouteLeg] objects in journey order.
  final List<RouteLeg> legs;

  /// Original 0-based indices of [legs] within the input journey list.
  final List<int> indices;
}

/// Groups a journey's [legs] into ordered [BbiV2LegGroup] entries without
/// mutating or merging [legs].
///
/// - Consecutive [TransportMode.mtr] legs (including `AEL`) stay unmerged in
///   one group, including across in-station interchange/tunnel walks marked
///   `routeNo == '站內轉線'` (`lib/services/route_planner.dart:1005`, `:1087`).
/// - An out-of-station walk (`routeNo != '站內轉線'`) splits MTR legs into
///   separate groups (no rule in code/data proves they share a paid journey).
/// - Each non-MTR ride (including [TransportMode.lrt]) is its own single-leg
///   group; LRT is never mixed with MTR.
/// - Walk legs are never emitted as a group.
List<BbiV2LegGroup> groupJourneyLegsForBbiV2(List<RouteLeg> legs) {
  final groups = <BbiV2LegGroup>[];
  List<RouteLeg>? currentMtrLegs;
  List<int>? currentMtrIndices;

  void flushMtr() {
    if (currentMtrLegs != null) {
      groups.add(
        BbiV2LegGroup(
          legs: List<RouteLeg>.unmodifiable(currentMtrLegs!),
          indices: List<int>.unmodifiable(currentMtrIndices!),
        ),
      );
      currentMtrLegs = null;
      currentMtrIndices = null;
    }
  }

  for (int i = 0; i < legs.length; i++) {
    final leg = legs[i];
    if (leg.mode == TransportMode.walk) {
      if (currentMtrLegs != null && leg.routeNo != '站內轉線') {
        flushMtr();
      }
      continue;
    }

    if (leg.mode == TransportMode.mtr) {
      if (currentMtrLegs == null) {
        currentMtrLegs = <RouteLeg>[leg];
        currentMtrIndices = <int>[i];
      } else {
        currentMtrLegs!.add(leg);
        currentMtrIndices!.add(i);
      }
      continue;
    }

    flushMtr();
    groups.add(
      BbiV2LegGroup(
        legs: List<RouteLeg>.unmodifiable(<RouteLeg>[leg]),
        indices: List<int>.unmodifiable(<int>[i]),
      ),
    );
  }

  flushMtr();
  return List<BbiV2LegGroup>.unmodifiable(groups);
}
