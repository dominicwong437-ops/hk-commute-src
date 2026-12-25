import 'dart:math';

import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_store.dart';
import 'package:hk_transit_app/services/fare_calculator.dart';

/// Result of computing the second-leg payable fare (in integer cents) for a
/// [BbiRuleV2] rule.
class BbiRuleV2FareResult {
  const BbiRuleV2FareResult.computable(this.secondLegPayableCents)
      : reason = null;

  const BbiRuleV2FareResult.notComputable(this.reason)
      : secondLegPayableCents = null;

  /// Second-leg payable fare in integer HKD cents, or `null` if not computable.
  final int? secondLegPayableCents;

  /// Non-null diagnostic reason when [isComputable] is `false`.
  final String? reason;

  bool get isComputable => secondLegPayableCents != null;
}

/// Pure integer-cent fare calculator for [BbiRuleV2] rules.
///
/// Reuses [FareCalculator.computeStackedLeg2Fare] (and transitively
/// [FareCalculator.applyJoyYouConcession]) for elderly JoyYou stacking.
///
/// UNPROVEN semantics (documented per Task 16b/16c):
/// - Official stacking order for operators outside KMB, LWB, MTR, LRT.
/// - Official 10-cent rounding for `> $10 -> 20%` JoyYou concession.
/// - Official elderly treatment of non-`FIXED_OFF` BBI modes.
class BbiRulesV2FareCalculator {
  const BbiRulesV2FareCalculator._();

  /// Maps a v2 rule operator wire string (14 known values) to a
  /// [TransportMode], or `null` if no unambiguous single-mode mapping exists.
  ///
  /// Unmapped (returns `null` -> not computable for elderly):
  /// - `LOKMA_CHAU_SHUTTLE`
  /// - `MTR/LRT` (composite operator)
  /// - `PARKISLAND`
  static TransportMode? mapOperatorToTransportMode(String operator) {
    switch (operator) {
      case 'CTB':
        return TransportMode.ctb;
      case 'FERRY':
        return TransportMode.ferry;
      case 'GMB':
        return TransportMode.gmb;
      case 'KMB':
        return TransportMode.kmb;
      case 'KMB/CTB':
        return TransportMode.kmbCtb;
      case 'LRT':
        return TransportMode.lrt;
      case 'LWB':
        return TransportMode.lwb;
      case 'MTR':
        return TransportMode.mtr;
      case 'MTRBUS':
        return TransportMode.mtrBus;
      case 'NLB':
        return TransportMode.nlb;
      case 'TRAM':
        return TransportMode.tram;
      case 'LOKMA_CHAU_SHUTTLE':
      case 'MTR/LRT':
      case 'PARKISLAND':
      default:
        return null;
    }
  }

  /// Converts a HKD double amount to integer cents, or `null` if absent.
  static int? hkdToCents(double? hkd) {
    if (hkd == null || !hkd.isFinite) return null;
    return (hkd * 100).round();
  }

  static int? _paramCents(Map<String, dynamic> params, String key) {
    final raw = params[key];
    if (raw is num && raw.isFinite) {
      return (raw.toDouble() * 100).round();
    }
    return null;
  }

  /// Computes the second-leg payable fare in integer cents for [rule].
  ///
  /// - [leg1PaidCents]: adult first-leg fare paid (`l1`).
  /// - [leg2FareCents]: adult second-leg fare (`l2`).
  /// - [leg2FullFareCents]: adult full second-leg fare (`l2full`). No fallback
  ///   from `l2full` to `l2`.
  /// - [passengerType]: defaults to [PassengerType.adult]. `child`, `student`,
  ///   and any non-adult/non-elderly type return not computable.
  ///
  /// For [PassengerType.elderly]: computes the adult result first, derives
  /// `discount = max(0, l2 - adultResult)`, and delegates to
  /// [FareCalculator.computeStackedLeg2Fare] with the second leg's
  /// [TransportMode]. Never reads `elderlyHkd` or `elderly_cap_hkd`.
  static BbiRuleV2FareResult calculateSecondLegPayable({
    required BbiRuleV2 rule,
    int? leg1PaidCents,
    int? leg2FareCents,
    int? leg2FullFareCents,
    PassengerType passengerType = PassengerType.adult,
  }) {
    if (passengerType != PassengerType.adult &&
        passengerType != PassengerType.elderly) {
      return BbiRuleV2FareResult.notComputable(
        'Unsupported passenger type: ${passengerType.name}',
      );
    }

    if (passengerType == PassengerType.elderly &&
        rule.modeParams.containsKey('elderly_free')) {
      final rawElderlyFree = rule.modeParams['elderly_free'];
      if (rawElderlyFree is! bool) {
        return const BbiRuleV2FareResult.notComputable(
          'Invalid mode_params.elderly_free (expected bool)',
        );
      }
      if (rawElderlyFree) {
        return const BbiRuleV2FareResult.computable(0);
      }
    }

    final adultResult = _calculateAdult(
      rule: rule,
      l1: leg1PaidCents,
      l2: leg2FareCents,
      l2full: leg2FullFareCents,
    );
    if (!adultResult.isComputable || passengerType == PassengerType.adult) {
      return adultResult;
    }

    if (rule.mode == BbiRuleMode.secondMinusFirst &&
        rule.modeParams.containsKey('surcharge_hkd')) {
      return const BbiRuleV2FareResult.notComputable(
        'Unverified elderly rule for SECOND_MINUS_FIRST with surcharge_hkd',
      );
    }

    if (rule.mode == BbiRuleMode.secondMinusFirst &&
        rule.modeParams.containsKey('ref_l2_hkd')) {
      return const BbiRuleV2FareResult.notComputable(
        'Unverified elderly rule for SECOND_MINUS_FIRST with ref_l2_hkd',
      );
    }

    // Elderly stacking requires l2 and an unambiguous second-leg mode.
    if (leg2FareCents == null) {
      return const BbiRuleV2FareResult.notComputable(
        'Missing leg2FareCents for elderly stacking',
      );
    }
    final leg2Mode = mapOperatorToTransportMode(rule.secondOperator);
    if (leg2Mode == null) {
      return BbiRuleV2FareResult.notComputable(
        'No evidence-based TransportMode mapping for operator: ${rule.secondOperator}',
      );
    }

    final adultPayable = adultResult.secondLegPayableCents!;
    final discountCents = max(0, leg2FareCents - adultPayable);

    // UNPROVEN: stacking order for non-KMB/LWB/MTR/LRT operators,
    // 10-cent rounding for "> $10 -> 20%", and elderly treatment of
    // non-FIXED_OFF modes. Reuses FareCalculator.computeStackedLeg2Fare as-is.
    final stackedHkd = FareCalculator.computeStackedLeg2Fare(
      mode: leg2Mode,
      leg2AdultFare: leg2FareCents / 100.0,
      bbiSaved: discountCents / 100.0,
      isElderlyJoyYou: true,
    );
    return BbiRuleV2FareResult.computable((stackedHkd * 100).round());
  }

  static BbiRuleV2FareResult _calculateAdult({
    required BbiRuleV2 rule,
    required int? l1,
    required int? l2,
    required int? l2full,
  }) {
    switch (rule.mode) {
      case BbiRuleMode.fixedOff:
        if (l2 == null) {
          return const BbiRuleV2FareResult.notComputable('Missing l2');
        }
        final off = hkdToCents(rule.adultHkd);
        if (off == null) {
          return const BbiRuleV2FareResult.notComputable('Missing adult_hkd');
        }
        return BbiRuleV2FareResult.computable(max(0, l2 - off));

      case BbiRuleMode.free:
        return const BbiRuleV2FareResult.computable(0);

      case BbiRuleMode.secondMinusFirst:
        if (rule.modeParams.containsKey('ref_l2_hkd')) {
          if (rule.modeParams.containsKey('surcharge_hkd')) {
            return const BbiRuleV2FareResult.notComputable(
              'Conflicting mode_params: ref_l2_hkd and surcharge_hkd',
            );
          }
          final rawRef = rule.modeParams['ref_l2_hkd'];
          if (rawRef is! num || !rawRef.isFinite || rawRef < 0) {
            return const BbiRuleV2FareResult.notComputable(
              'Invalid mode_params.ref_l2_hkd',
            );
          }
          if (l1 == null) {
            return const BbiRuleV2FareResult.notComputable('Missing l1');
          }
          final refL2 = (rawRef.toDouble() * 100).round();
          return BbiRuleV2FareResult.computable(max(0, refL2 - l1));
        }
        if (l1 == null || l2 == null) {
          return const BbiRuleV2FareResult.notComputable('Missing l1 or l2');
        }
        if (!rule.modeParams.containsKey('surcharge_hkd')) {
          return BbiRuleV2FareResult.computable(max(0, l2 - l1));
        }
        final surcharge = _paramCents(rule.modeParams, 'surcharge_hkd');
        if (surcharge == null || surcharge < 0) {
          return const BbiRuleV2FareResult.notComputable(
            'Invalid mode_params.surcharge_hkd',
          );
        }
        if (l2 < l1) {
          return const BbiRuleV2FareResult.notComputable(
            'Undecided rule: l2 < l1 with surcharge_hkd',
          );
        }
        return BbiRuleV2FareResult.computable(l2 - l1 + surcharge);

      case BbiRuleMode.refundFirstLeg:
        if (l1 == null || l2 == null) {
          return const BbiRuleV2FareResult.notComputable('Missing l1 or l2');
        }
        return BbiRuleV2FareResult.computable(max(0, l2 - l1));

      case BbiRuleMode.payHigher:
        if (l1 == null || l2 == null) {
          return const BbiRuleV2FareResult.notComputable('Missing l1 or l2');
        }
        return BbiRuleV2FareResult.computable(max(0, max(l1, l2) - l1));

      case BbiRuleMode.payHigherMinOff:
        if (l1 == null || l2 == null || l2full == null) {
          return const BbiRuleV2FareResult.notComputable(
            'Missing l1, l2, or l2full',
          );
        }
        final minOff = _paramCents(rule.modeParams, 'min_off_hkd');
        if (minOff == null) {
          return const BbiRuleV2FareResult.notComputable(
            'Missing mode_params.min_off_hkd',
          );
        }
        final optHigher = max(l1, l2full);
        final optDiscount = l1 + l2 - minOff;
        return BbiRuleV2FareResult.computable(
          max(0, min(optHigher, optDiscount) - l1),
        );

      case BbiRuleMode.secondPayableConst:
        final amount = _paramCents(rule.modeParams, 'amount_hkd');
        if (amount == null) {
          return const BbiRuleV2FareResult.notComputable(
            'Missing mode_params.amount_hkd',
          );
        }
        return BbiRuleV2FareResult.computable(amount);

      case BbiRuleMode.totalAmount:
        if (l1 == null) {
          return const BbiRuleV2FareResult.notComputable('Missing l1');
        }
        final total = _paramCents(rule.modeParams, 'amount_hkd') ??
            hkdToCents(rule.totalAdultHkd);
        if (total == null) {
          return const BbiRuleV2FareResult.notComputable(
            'Missing total amount',
          );
        }
        return BbiRuleV2FareResult.computable(max(0, total - l1));

      case BbiRuleMode.lrPayAbove:
        if (l2 == null) {
          return const BbiRuleV2FareResult.notComputable('Missing l2');
        }
        final threshold = _paramCents(rule.modeParams, 'threshold_hkd');
        if (threshold == null) {
          return const BbiRuleV2FareResult.notComputable(
            'Missing mode_params.threshold_hkd',
          );
        }
        return BbiRuleV2FareResult.computable(max(0, l2 - threshold));

      case BbiRuleMode.lrRefundIfAtMost:
        if (l1 == null || l2 == null) {
          return const BbiRuleV2FareResult.notComputable('Missing l1 or l2');
        }
        final threshold = _paramCents(rule.modeParams, 'threshold_hkd');
        if (threshold == null) {
          return const BbiRuleV2FareResult.notComputable(
            'Missing mode_params.threshold_hkd',
          );
        }
        return BbiRuleV2FareResult.computable(
          l1 <= threshold ? max(0, l2 - l1) : l2,
        );

      case BbiRuleMode.cappedBusFareOff:
        if (l2 == null) {
          return const BbiRuleV2FareResult.notComputable('Missing l2');
        }
        final cap = _paramCents(rule.modeParams, 'adult_cap_hkd');
        if (cap == null) {
          return const BbiRuleV2FareResult.notComputable(
            'Missing mode_params.adult_cap_hkd',
          );
        }
        final leg1IsBus = rule.firstOperator == 'MTRBUS';
        final leg2IsBus = rule.secondOperator == 'MTRBUS';
        if (leg1IsBus == leg2IsBus) {
          return const BbiRuleV2FareResult.notComputable(
            'Expected exactly one MTRBUS leg',
          );
        }
        final busFare = leg2IsBus ? l2 : l1;
        if (busFare == null) {
          return const BbiRuleV2FareResult.notComputable(
            'Missing MTRBUS leg fare',
          );
        }
        final discount = min(cap, busFare);
        return BbiRuleV2FareResult.computable(max(0, l2 - discount));

      case BbiRuleMode.conditionalText:
      case BbiRuleMode.totalByDayVariant:
        return BbiRuleV2FareResult.notComputable(
          'Mode ${rule.mode.wireValue} is not computable',
        );
    }
  }
}
