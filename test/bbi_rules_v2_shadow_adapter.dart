import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_matcher.dart';
import 'package:hk_transit_app/services/transit_database.dart';

/// Builds the canonical v2 `route_id` (`opCode|routeNo|bound|serviceType|gtfsId`)
/// matching `tools/bbi/align_directions.py:153-154`.
String? buildV2RouteId(RouteLeg leg, TransitDatabase db) {
  final idx = leg.routeIdx;
  if (idx == null || idx < 0 || idx >= db.routes.length) return null;
  final r = db.routes[idx];
  return '${r.opCode}|${r.routeNo}|${r.bound}|${r.serviceType}|${r.gtfsId}';
}

/// Maps a [TransportMode] to the v2 rule operator wire string, or `null` if
/// no unambiguous mapping exists.
String? mapTransportModeToV2Operator(TransportMode mode) {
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

/// Converts a HKD fare to integer cents, or `null` if negative/non-finite.
int? toNonNegativeCents(double hkd) {
  if (!hkd.isFinite || hkd < 0) return null;
  return (hkd * 100).round();
}

/// Adapts an adjacent `(leg1, leg2)` [RouteLeg] pair into two
/// [BbiLegDescriptor] instances for v2 matching.
///
/// Returns `null` if either leg has no v2 operator mapping.
({BbiLegDescriptor first, BbiLegDescriptor second})? adaptLegPairToV2({
  required RouteLeg leg1,
  required RouteLeg leg2,
  required TransitDatabase db,
}) {
  final op1 = mapTransportModeToV2Operator(leg1.mode);
  final op2 = mapTransportModeToV2Operator(leg2.mode);
  if (op1 == null || op2 == null) return null;

  return (
    first: _adaptSingleLeg(leg1, op1, db, isFirstLeg: true),
    second: _adaptSingleLeg(leg2, op2, db, isFirstLeg: false),
  );
}

BbiLegDescriptor _adaptSingleLeg(
  RouteLeg leg,
  String operator,
  TransitDatabase db, {
  required bool isFirstLeg,
}) {
  final isMtrOrLrt =
      leg.mode == TransportMode.mtr || leg.mode == TransportMode.lrt;
  final stationCode = isFirstLeg ? leg.mtrToSta : leg.mtrFromSta;
  final alightingSeq = leg.boardStopSeq == null
      ? null
      : leg.boardStopSeq! + leg.stopsCount;
  final boardingStopId =
      (!isMtrOrLrt && leg.stopId != null && leg.stopId!.isNotEmpty)
          ? leg.stopId
          : null;
  final adultCents = toNonNegativeCents(leg.adultFare);
  final fullCents = toNonNegativeCents(leg.fullAdultFare);
  final bool? isFullFare = isMtrOrLrt
      ? null
      : (adultCents != null && fullCents != null && fullCents > 0)
          ? adultCents == fullCents
          : null;

  return BbiLegDescriptor(
    operator: operator,
    routeId: isMtrOrLrt ? null : buildV2RouteId(leg, db),
    stationCodes: isMtrOrLrt && stationCode != null && stationCode.isNotEmpty
        ? <String>{stationCode}
        : const <String>{},
    lines: leg.mtrLine != null && leg.mtrLine!.isNotEmpty
        ? <String>{leg.mtrLine!}
        : const <String>{},
    isLightRail: leg.mode == TransportMode.lrt,
    boardingStopSeq: leg.boardStopSeq,
    alightingStopSeq: alightingSeq,
    boardingStopId: boardingStopId,
    isFullFare: isFullFare,
  );
}
