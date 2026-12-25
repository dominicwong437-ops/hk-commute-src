import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_fare_calculator.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_matcher.dart';
import 'package:hk_transit_app/services/transit_database.dart';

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
/// For MTR/LRT, pass all original **unmerged** consecutive MTR legs so every
/// travelled line code (including `AEL`) is preserved in
/// [BbiLegDescriptor.lines]. The exit station (`isFirstLeg == true`) comes from
/// the last leg's `mtrToSta`; the entry station (`isFirstLeg == false`) comes
/// from the first leg's `mtrFromSta`.
///
/// Note: `RouteLeg.boardStopSeq` is documented as 1-based
/// (`lib/models/transit_models.dart:1354-1355`) while R8 direction checks in
/// `BbiRulesV2Matcher._matchesR8Direction` expect 0-based stop sequences
/// (`lib/services/bbi_rules_v2_matcher.dart:265-285`). Values are forwarded
/// verbatim here without silent shifting.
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
    final stationCode = isFirstLeg ? legs.last.mtrToSta : legs.first.mtrFromSta;
    final lines = <String>{
      for (final leg in legs)
        if (leg.mtrLine != null && leg.mtrLine!.isNotEmpty) leg.mtrLine!,
    };
    return BbiLegDescriptor(
      operator: operator,
      stationCodes: stationCode != null && stationCode.isNotEmpty
          ? <String>{stationCode}
          : const <String>{},
      lines: lines,
      isLightRail: legs.any((leg) => leg.mode == TransportMode.lrt),
    );
  }

  final alightingSeq = primary.boardStopSeq == null
      ? null
      : primary.boardStopSeq! + primary.stopsCount;
  // Preserve stopId verbatim (never trimmed).
  final boardingStopId =
      primary.stopId != null && primary.stopId!.isNotEmpty
          ? primary.stopId
          : null;
  final adultCents = toBbiV2NonNegativeCents(primary.adultFare);
  final fullCents = toBbiV2NonNegativeCents(primary.fullAdultFare);
  final bool? isFullFare =
      (adultCents != null && fullCents != null && fullCents > 0)
          ? adultCents == fullCents
          : null;

  return BbiLegDescriptor(
    operator: operator,
    routeId: buildBbiV2RouteId(primary, db),
    isLightRail: false,
    boardingStopSeq: primary.boardStopSeq,
    alightingStopSeq: alightingSeq,
    boardingStopId: boardingStopId,
    isFullFare: isFullFare,
  );
}

/// Adapts an adjacent pair of transit leg groups into two [BbiLegDescriptor]
/// instances for v2 matching.
///
/// Returns `null` if either side is empty or has no v2 operator mapping.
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
  BbiV2PairResult evaluatePair({
    required List<RouteLeg> firstLegs,
    required List<RouteLeg> secondLegs,
    required DateTime travelDate,
    required PassengerType passengerType,
    required int? leg1FareCents,
    required int? leg2FareCents,
    required int? leg2FullFareCents,
  }) {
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

    final matches = matcher.match(
      adapted.first,
      adapted.second,
      travelDate: travelDate,
    );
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
