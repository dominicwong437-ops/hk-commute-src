import 'package:hk_transit_app/services/bbi_rules_v2_store.dart';

/// Descriptor for one leg of a journey passed to [BbiRulesV2Matcher].
///
/// For non-MTR modes (bus, GMB, ferry, etc.), provide [operator] and [routeId].
/// For MTR / MTR/LRT legs, provide [operator] (`'MTR'`, `'MTR/LRT'`, or `'LRT'`),
/// [stationCodes] (alighting/exit station when first leg; boarding/entry station
/// when second leg), and ALL [lines] travelled on that leg (e.g. `{'EAL', 'AEL'}`).
class BbiLegDescriptor {
  const BbiLegDescriptor({
    required this.operator,
    this.routeId,
    this.stationCodes = const <String>{},
    this.lines = const <String>{},
    this.isLightRail = false,
    this.boardingStopSeq,
    this.alightingStopSeq,
    this.boardingStopId,
    this.isFullFare,
  });

  final String operator;
  final String? routeId;
  final Set<String> stationCodes;
  final Set<String> lines;
  final bool isLightRail;
  final int? boardingStopSeq;
  final int? alightingStopSeq;
  final String? boardingStopId;
  final bool? isFullFare;

  bool get _isLightRailLeg =>
      isLightRail || operator == 'LRT' || lines.contains('LRT');

  bool get _includesAirportExpress => lines.contains('AEL');
}

/// Rule matcher for `bbi_rules_v2.bin` (matching only; no fare calculation or stacking).
///
/// Uses a reverse index built from `leg_to_route_ids` with exact, untrimmed keys.
/// Skips `unverified` rules and expired rules (`valid_until` is inclusive YYYY-MM-DD).
class BbiRulesV2Matcher {
  BbiRulesV2Matcher(this.data)
    : _routeIdToLegKeys = _buildRouteIdReverseIndex(data.legToRouteIds),
      _rulesByOpPair = _indexRulesByOpPair(data.rules),
      _fromLegsByRuleId = _resolveAllLegSets(
        data.rules,
        data.routeSets,
        isFrom: true,
      ),
      _toLegsByRuleId = _resolveAllLegSets(
        data.rules,
        data.routeSets,
        isFrom: false,
      );

  final BbiRulesV2Data data;
  final Map<String, Set<String>> _routeIdToLegKeys;
  final Map<String, List<BbiRuleV2>> _rulesByOpPair;
  final Map<String, List<String>> _fromLegsByRuleId;
  final Map<String, List<String>> _toLegsByRuleId;

  static Map<String, List<String>> _resolveAllLegSets(
    List<BbiRuleV2> rules,
    Map<String, BbiRouteSetV2> routeSets, {
    required bool isFrom,
  }) {
    final resolved = <String, List<String>>{};
    for (final rule in rules) {
      final setId = isFrom ? rule.fromSetId : rule.toSetId;
      if (setId.isNotEmpty && setId != '-') {
        final routeSet = routeSets[setId];
        if (routeSet == null) {
          final side = isFrom ? 'from_set_id' : 'to_set_id';
          throw FormatException(
            'Missing route_set "$setId" referenced by rule ${rule.ruleId} ($side)',
          );
        }
        resolved[rule.ruleId] = routeSet.legs;
      } else {
        resolved[rule.ruleId] = isFrom ? rule.fromLegs : rule.toLegs;
      }
    }
    return resolved;
  }

  static Map<String, Set<String>> _buildRouteIdReverseIndex(
    Map<String, List<String>> legToRouteIds,
  ) {
    final index = <String, Set<String>>{};
    for (final entry in legToRouteIds.entries) {
      final exactLegKey = entry.key;
      for (final routeId in entry.value) {
        index.putIfAbsent(routeId, () => <String>{}).add(exactLegKey);
      }
    }
    return index;
  }

  static Map<String, List<BbiRuleV2>> _indexRulesByOpPair(
    List<BbiRuleV2> rules,
  ) {
    final map = <String, List<BbiRuleV2>>{};
    for (final rule in rules) {
      final opKey = '${rule.firstOperator}\u0000${rule.secondOperator}';
      map.putIfAbsent(opKey, () => <BbiRuleV2>[]).add(rule);
    }
    return map;
  }

  static bool _isExpired(String? validUntil, DateTime travelDate) {
    if (validUntil == null) return false;
    final y = travelDate.year.toString().padLeft(4, '0');
    final m = travelDate.month.toString().padLeft(2, '0');
    final d = travelDate.day.toString().padLeft(2, '0');
    final travelIso = '$y-$m-$d';
    // valid_until is inclusive YYYY-MM-DD.
    return travelIso.compareTo(validUntil) > 0;
  }

  static bool _isMtrOperator(String op) => op == 'MTR' || op == 'MTR/LRT';

  static List<String> _expandOperators(String op) {
    if (op == 'MTR') return const <String>['MTR', 'MTR/LRT'];
    if (op == 'LRT') return const <String>['LRT', 'MTR/LRT'];
    if (op == 'MTR/LRT') return const <String>['MTR/LRT', 'MTR', 'LRT'];
    return <String>[op];
  }

  static String? _extractRouteNo(String? routeId) {
    if (routeId == null || routeId.isEmpty) return null;
    final parts = routeId.split('|');
    if (parts.length < 2) return null;
    final routeNo = parts[1].trim().toUpperCase();
    return routeNo.isEmpty ? null : routeNo;
  }

  /// Returns all matching rules for `(first, second)` on [travelDate],
  /// sorted by `priority` descending (tie-break: `ruleId` ascending).
  ///
  /// Heavy-rail `'MTR'` journeys are evaluated against both `'MTR'` and
  /// `'MTR/LRT'` rules; `'LRT'` journeys are evaluated against both `'LRT'`
  /// and `'MTR/LRT'` rules. Duplicate matches are removed by `ruleId`.
  List<BbiRuleV2> match(
    BbiLegDescriptor first,
    BbiLegDescriptor second, {
    required DateTime travelDate,
  }) {
    final firstRouteNo = _extractRouteNo(first.routeId);
    final secondRouteNo = _extractRouteNo(second.routeId);
    if (firstRouteNo != null && firstRouteNo == secondRouteNo) {
      return const <BbiRuleV2>[];
    }

    final firstOps = _expandOperators(first.operator);
    final secondOps = _expandOperators(second.operator);

    final firstRouteKeys = first.routeId == null
        ? const <String>{}
        : (_routeIdToLegKeys[first.routeId!] ?? const <String>{});
    final secondRouteKeys = second.routeId == null
        ? const <String>{}
        : (_routeIdToLegKeys[second.routeId!] ?? const <String>{});

    final seenRuleIds = <String>{};
    final matches = <BbiRuleV2>[];
    for (final op1 in firstOps) {
      for (final op2 in secondOps) {
        final candidates = _rulesByOpPair['$op1\u0000$op2'];
        if (candidates == null || candidates.isEmpty) continue;
        for (final rule in candidates) {
          if (seenRuleIds.contains(rule.ruleId)) continue;
          if (rule.status == 'unverified') continue;
          if (_isExpired(rule.validUntil, travelDate)) continue;

          if (rule.interchangeStopIds != null) {
            final stopId = second.boardingStopId;
            if (stopId == null || !rule.interchangeStopIds!.contains(stopId)) {
              continue;
            }
          }
          if (rule.requiresLeg1FullFare != null) {
            if (first.isFullFare != rule.requiresLeg1FullFare) {
              continue;
            }
          }

          final hit1 = _matchSide(
            op: rule.firstOperator,
            ruleLegs: _fromLegsByRuleId[rule.ruleId]!,
            leg: first,
            routeLegKeys: firstRouteKeys,
            stopRestriction: rule.stopRestriction,
            isFromLeg: true,
          );
          if (hit1.isEmpty) continue;

          final hit2 = _matchSide(
            op: rule.secondOperator,
            ruleLegs: _toLegsByRuleId[rule.ruleId]!,
            leg: second,
            routeLegKeys: secondRouteKeys,
            stopRestriction: rule.stopRestriction,
            isFromLeg: false,
          );
          if (hit2.isEmpty) continue;

          // tools/bbi/lookup.py:111-114
          if (rule.excludeSelf && rule.firstOperator == rule.secondOperator) {
            if (hit1.length == 1 &&
                hit2.length == 1 &&
                hit1.first == hit2.first) {
              continue;
            }
          }

          seenRuleIds.add(rule.ruleId);
          matches.add(rule);
        }
      }
    }

    matches.sort((a, b) {
      final p = b.priority.compareTo(a.priority);
      if (p != 0) return p;
      return a.ruleId.compareTo(b.ruleId);
    });
    return matches;
  }

  static const String _r8LwbToLantauLinkKey = 'LWB|R8@往青嶼幹線轉車站';

  static const Set<String> _r8CtbInterchangeKeys = <String>{
    'CTB|R8@青嶼幹線巴士轉乘站',
    'CTB|R8@青嶼幹線轉乘站',
  };

  static const Set<String> _r8ToDisneylandKeys = <String>{
    'LWB|R8@往迪士尼樂園',
    'CTB|R8@迪士尼樂園',
  };

  static bool _matchesR8Direction(
    String exactLegKey,
    BbiLegDescriptor leg, {
    required bool isFromLeg,
  }) {
    final isLwbLantauLink = exactLegKey == _r8LwbToLantauLinkKey;
    final isCtbInterchange = _r8CtbInterchangeKeys.contains(exactLegKey);
    final isDisneyland = _r8ToDisneylandKeys.contains(exactLegKey);
    if (!isLwbLantauLink && !isCtbInterchange && !isDisneyland) return true;

    final int t;
    final int maxSeq;
    if (leg.routeId == '5|R8|O|1|1453') {
      t = 1;
      maxSeq = 3;
    } else if (leg.routeId == '5|R8|O|2|8769') {
      t = 2;
      maxSeq = 5;
    } else {
      return false;
    }

    if (isLwbLantauLink) {
      if (isFromLeg) {
        final s = leg.alightingStopSeq;
        return s != null && s >= 1 && s <= t + 1;
      } else {
        final s = leg.boardingStopSeq;
        return s != null && s >= 0 && s <= t - 1;
      }
    } else if (isCtbInterchange) {
      final s = isFromLeg ? leg.alightingStopSeq : leg.boardingStopSeq;
      return s != null && (s == t || s == t + 1);
    } else {
      // Disneyland direction
      if (isFromLeg) {
        final s = leg.alightingStopSeq;
        return s != null && s >= t + 2 && s <= maxSeq;
      } else {
        final s = leg.boardingStopSeq;
        return s != null && s >= t && s <= maxSeq - 1;
      }
    }
  }

  Set<String> _matchSide({
    required String op,
    required List<String> ruleLegs,
    required BbiLegDescriptor leg,
    required Set<String> routeLegKeys,
    required String stopRestriction,
    required bool isFromLeg,
  }) {
    final hits = <String>{};
    if (_isMtrOperator(op)) {
      // User decision (Task 15): any journey whose MTR leg lines include AEL
      // matches NO MTR or MTR/LRT rule, whether "*" or station-code rule.
      if (leg._includesAirportExpress) return hits;

      for (final ruleLeg in ruleLegs) {
        final exactKey = '$op|$ruleLeg';
        final mtrLeg = data.mtrLegs[exactKey];
        if (mtrLeg == null) continue;
        if (mtrLeg.isWildcard) {
          // User decision: PHYSICAL_STOP_ONLY rules with wildcard MTR "*" must
          // NOT match until a designated-station list exists.
          if (stopRestriction == 'PHYSICAL_STOP_ONLY') continue;
          // "*" never matches Light Rail.
          if (leg._isLightRailLeg) continue;
          hits.add(exactKey);
        } else {
          final codeHit =
              mtrLeg.codes.any((c) => leg.stationCodes.contains(c)) ||
              mtrLeg.lrtCodes.any((c) => leg.stationCodes.contains(c));
          if (codeHit) {
            hits.add(exactKey);
          }
        }
      }
      return hits;
    }

    final opWildcardMarker = 'OPERATOR_WILDCARD:$op';
    for (final ruleLeg in ruleLegs) {
      final exactKey = '$op|$ruleLeg';
      final bindings = data.legToRouteIds[exactKey];
      if (bindings != null && bindings.contains(opWildcardMarker)) {
        hits.add(exactKey);
        continue;
      }
      if (routeLegKeys.contains(exactKey)) {
        if (!_matchesR8Direction(exactKey, leg, isFromLeg: isFromLeg)) {
          continue;
        }
        hits.add(exactKey);
      }
    }
    return hits;
  }
}
