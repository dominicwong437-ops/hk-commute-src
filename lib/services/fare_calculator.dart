import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import '../l10n/app_strings.dart';
import '../models/transit_models.dart';
import 'bbi_rule_engine.dart';
import 'bbi_rules_v2_adapter.dart';
import 'bbi_rules_v2_matcher.dart';
import 'bbi_rules_v2_store.dart';
import 'ferry_fare_service.dart';
import 'remote_data_service.dart';
import 'transit_database.dart';

class FareCalculator {
  static const String defaultExclusionsAssetPath =
      'assets/elderly_concession_exclusions.json';

  static double _round1(double v) => double.parse(v.toStringAsFixed(1));

  static bool _exclusionsLoaded = false;
  static Set<String> _excludedRoutes = const {};

  /// Whether the elderly concession exclusion list JSON was successfully loaded.
  static bool get exclusionsDataLoaded => _exclusionsLoaded;

  /// Currently loaded excluded route numbers (uppercase).
  static Set<String> get excludedRoutes => Set.unmodifiable(_excludedRoutes);

  static final List<RegExp> _defaultExcludedPatterns = [RegExp(r'^(?:N?A)\d')];
  static List<RegExp> _excludedPatterns = _defaultExcludedPatterns;

  static bool _matchesExcludedPattern(String no) {
    for (final re in _excludedPatterns) {
      if (re.hasMatch(no)) return true;
    }
    return false;
  }

  /// Loads racecourse / long-haul / tourist routes and regex patterns excluded from the HK $2 / 20%
  /// elderly concession from [assetPath]. If missing or unreadable, marks
  /// [exclusionsDataLoaded] as `false` so callers display [AppStrings.farePendingConfirm].
  static Future<void> loadConcessionExclusions({
    String assetPath = defaultExclusionsAssetPath,
  }) async {
    try {
      final raw = assetPath == defaultExclusionsAssetPath
          ? await RemoteDataService.instance.loadString(
              'elderly_concession_exclusions.json',
              bundledAssetPath: assetPath,
            )
          : await rootBundle.loadString(assetPath);
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        _exclusionsLoaded = false;
        _excludedRoutes = const {};
        _excludedPatterns = _defaultExcludedPatterns;
        return;
      }
      final parsed = <String>{};
      final categories = decoded['categories'];
      if (categories is Map<String, dynamic>) {
        for (final entry in categories.values) {
          if (entry is List<dynamic>) {
            for (final item in entry) {
              final s = item.toString().trim().toUpperCase();
              if (s.isNotEmpty) parsed.add(s);
            }
          }
        }
      }
      final flat = decoded['routes'];
      if (flat is List<dynamic>) {
        for (final item in flat) {
          final s = item.toString().trim().toUpperCase();
          if (s.isNotEmpty) parsed.add(s);
        }
      }
      final rawPatterns = decoded['patterns'];
      if (rawPatterns is List<dynamic> && rawPatterns.isNotEmpty) {
        _excludedPatterns = rawPatterns
            .map((p) => RegExp(p.toString(), caseSensitive: false))
            .toList(growable: false);
      } else {
        _excludedPatterns = _defaultExcludedPatterns;
      }
      _excludedRoutes = Set.unmodifiable(parsed);
      _exclusionsLoaded = true;
    } catch (_) {
      _exclusionsLoaded = false;
      _excludedRoutes = const {};
      _excludedPatterns = _defaultExcludedPatterns;
    }
  }

  @visibleForTesting
  static void resetExclusionsForTesting({
    bool loaded = false,
    Set<String> routes = const {},
  }) {
    _exclusionsLoaded = loaded;
    _excludedRoutes = Set.unmodifiable(
      routes.map((r) => r.trim().toUpperCase()).where((r) => r.isNotEmpty),
    );
    _excludedPatterns = _defaultExcludedPatterns;
  }

  /// Returns true if a non-MTR route is excluded from the HK $2 / 20% elderly concession
  /// (airport A/NA patterns plus racecourse, long-haul, and tourist routes loaded from JSON).
  static bool isElderlyConcessionExcluded(RouteLeg leg) {
    if (leg.mode == TransportMode.mtr || leg.mode == TransportMode.walk) {
      return false;
    }
    final no = leg.routeNo.trim().toUpperCase();
    if (_matchesExcludedPattern(no)) return true;
    return _excludedRoutes.contains(no);
  }

  /// Returns true when elderly $2/20% concession fare cannot be confirmed because
  /// the exclusion asset JSON has not been loaded / is missing for a bus/GMB leg.
  static bool isFarePendingConfirmation(
    RouteOption opt,
    PassengerType type, {
    PaymentMethod paymentMethod = PaymentMethod.octopus,
  }) {
    if (type != PassengerType.elderly || paymentMethod != PaymentMethod.octopus) {
      return false;
    }
    if (_exclusionsLoaded) return false;
    return opt.legs.any((l) {
      if (l.mode == TransportMode.walk ||
          l.mode == TransportMode.mtr) {
        return false;
      }
      final no = l.routeNo.trim().toUpperCase();
      return !_matchesExcludedPattern(no);
    });
  }

  /// Formats option fare or returns [AppStrings.farePendingConfirm] when exclusion
  /// data is missing for an elderly Octopus bus/GMB trip.
  static String formatOptionFareLabel(
    RouteOption opt,
    PassengerType type, {
    bool applyDiscount = true,
    PaymentMethod paymentMethod = PaymentMethod.octopus,
    DateTime? departureTimeHk,
    String Function(RouteLeg leg)? ferryClassForLeg,
  }) {
    if (opt.hasUnknownFare) {
      return '車資待定';
    }
    if (isFarePendingConfirmation(opt, type, paymentMethod: paymentMethod)) {
      return AppStrings.farePendingConfirm;
    }
    final fare = calculateOptionFare(
      opt,
      type,
      applyDiscount: applyDiscount,
      paymentMethod: paymentMethod,
      departureTimeHk: departureTimeHk,
      ferryClassForLeg: ferryClassForLeg,
    );
    return '\$${fare.toStringAsFixed(1)}';
  }

  /// JoyYou Card (樂悠咭) $2 / 20% concession rounding.
  /// NOTE: Official TD rounding for "> $10 -> 20% fare" (nearest $0.1) is unconfirmed;
  /// kept in one place so it can be adjusted easily.
  /// Intentional: for the 374 Lo Wu / Lok Ma Chau MTR OD pairs, elderly pays full adult fare.
  static double applyJoyYouConcession(double fare) {
    if (fare <= 2.0) return fare;
    if (fare <= 10.0) return 2.0;
    return (fare * 0.2 * 10).round() / 10.0;
  }

  /// Stacking order for leg 2 fare:
  /// - KMB/LWB: BBI discount first, then $2 / 20% JoyYou concession.
  /// - MTR: $2 / 20% JoyYou concession first, then BBI/interchange rebate.
  static double computeStackedLeg2Fare({
    required TransportMode mode,
    required double leg2AdultFare,
    required double bbiSaved,
    required bool isElderlyJoyYou,
  }) {
    if (!isElderlyJoyYou) {
      return max(0.0, leg2AdultFare - bbiSaved);
    }
    if (mode == TransportMode.mtr || mode == TransportMode.lrt) {
      final afterConcession = applyJoyYouConcession(leg2AdultFare);
      return max(0.0, ((afterConcession - bbiSaved) * 10).round() / 10.0);
    }
    // KMB / LWB / other buses: BBI first, then $2 / 20%
    final afterBbi = max(0.0, leg2AdultFare - bbiSaved);
    return applyJoyYouConcession(afterBbi);
  }

  /// Calculates individual leg fare for the selected passenger type & payment method.
  /// Under official Transport Department rules, the $2 / 20% elderly concession applies
  /// ONLY to 樂悠咭 (JoyYou Card) (never ordinary/non-JoyYou Octopus or contactless e-Payment).
  static double legFareForPassenger(
    RouteLeg leg,
    PassengerType type, {
    PaymentMethod paymentMethod = PaymentMethod.octopus,
    DateTime? departureTimeHk,
    String ferryClass = 'Ordinary',
  }) {
    if (leg.mode == TransportMode.walk || leg.adultFare <= 0) return 0.0;
    final effectiveType =
        (type == PassengerType.elderly && paymentMethod != PaymentMethod.octopus)
            ? PassengerType.adult
            : type;
    if (leg.mode == TransportMode.ferry ||
        leg.mode == TransportMode.starFerry) {
      final opCode = leg.mode == TransportMode.starFerry ? 9 : 10;
      final hkTime =
          departureTimeHk ?? DateTime.now().toUtc().add(const Duration(hours: 8));
      if (effectiveType == PassengerType.elderly && ferryClass != 'Deluxe') {
        final adultFare = FerryFareService.instance.resolveFare(
              opCode: opCode,
              routeNo: leg.routeNo,
              bound: leg.bound ?? 'O',
              hkTime: hkTime,
              holidays: TransitDatabase.instance.holidays,
              passengerType: PassengerType.adult,
              className: ferryClass,
            ) ??
            leg.adultFare;
        return _round1(applyJoyYouConcession(adultFare));
      }
      // Decision confirmed: Ferry Deluxe keeps TD 65+ half fare (note: 60-64 JoyYou users are under-charged here).
      final ferryFare = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: leg.routeNo,
        bound: leg.bound ?? 'O',
        hkTime: hkTime,
        holidays: TransitDatabase.instance.holidays,
        passengerType: effectiveType,
        className: ferryClass,
      );
      if (ferryFare != null) {
        return _round1(ferryFare);
      }
    }
    if ((leg.mode == TransportMode.mtr || leg.mode == TransportMode.lrt) && leg.exactMtrFare != null) {
      return _round1(leg.exactMtrFare!.forPassenger(effectiveType));
    }
    if (effectiveType == PassengerType.elderly &&
        isElderlyConcessionExcluded(leg)) {
      return _round1(leg.adultFare);
    }
    return _adjustNonMtrFare(
      leg.adultFare,
      effectiveType,
      isAirportExpress: leg.mtrLine == 'AEL',
    );
  }

  /// Calculates full route passenger fare (for section-fare comparison label)
  static double legFullFareForPassenger(
    RouteLeg leg,
    PassengerType type, {
    PaymentMethod paymentMethod = PaymentMethod.octopus,
  }) {
    if (leg.mode == TransportMode.walk || leg.fullAdultFare <= 0) return 0.0;
    if (leg.mode == TransportMode.mtr || leg.mode == TransportMode.lrt) {
      return legFareForPassenger(leg, type, paymentMethod: paymentMethod);
    }
    final effectiveType =
        (type == PassengerType.elderly && paymentMethod != PaymentMethod.octopus)
            ? PassengerType.adult
            : type;
    if (effectiveType == PassengerType.elderly &&
        isElderlyConcessionExcluded(leg)) {
      return _round1(leg.fullAdultFare);
    }
    return _adjustNonMtrFare(
      leg.fullAdultFare,
      effectiveType,
      isAirportExpress: false,
    );
  }

  static double _adjustNonMtrFare(
    double adultFare,
    PassengerType type, {
    required bool isAirportExpress,
  }) {
    if (adultFare <= 0) return 0.0;
    switch (type) {
      case PassengerType.adult:
        return _round1(adultFare);
      case PassengerType.elderly:
        if (isAirportExpress) {
          return _round1(adultFare);
        }
        // Official April 3, 2026 HK 「兩蚊兩折」 scheme
        return BbiRuleEngine.applyTwoDollarTwentyPct(adultFare);
      case PassengerType.child:
        return _round1(adultFare * 0.5);
      case PassengerType.student:
        // Hong Kong buses & GMB charge adult fare for students
        return _round1(adultFare);
    }
  }

  /// Calculates accurate total fare for a RouteOption according to passenger type,
  /// applying the official April 3, 2026 「兩蚊兩折」 stacking order:
  /// - KMB/LWB BBI: deduct BBI first, then apply 「兩蚊兩折」
  /// - MTR BBI: apply 「兩蚊兩折」 first, then deduct MTR BBI (skipped if adult-only)
  static String defaultFerryClassForLeg(
    RouteLeg leg, {
    DateTime? departureTimeHk,
  }) {
    if (leg.mode != TransportMode.ferry &&
        leg.mode != TransportMode.starFerry) {
      return 'Ordinary';
    }
    final opCode = leg.mode == TransportMode.starFerry ? 9 : 10;
    return FerryFareService.instance.defaultClassName(
      opCode,
      leg.routeNo,
      leg.bound ?? 'O',
      hkTime: departureTimeHk ?? TransitDatabase.nowHongKong(),
      holidays: TransitDatabase.instance.holidays,
    );
  }

  static double calculateOptionFare(
    RouteOption opt,
    PassengerType type, {
    bool applyDiscount = true,
    PaymentMethod paymentMethod = PaymentMethod.octopus,
    DateTime? departureTimeHk,
    String Function(RouteLeg leg)? ferryClassForLeg,
  }) {
    final effectiveType =
        (type == PassengerType.elderly && paymentMethod != PaymentMethod.octopus)
            ? PassengerType.adult
            : type;

    final transit = BbiRuleEngine.mergeConsecutiveMtrLegs(opt.legs)
        .map((e) => e.leg)
        .toList();

    final hasFerry = transit.any(
      (l) => l.mode == TransportMode.ferry || l.mode == TransportMode.starFerry,
    );

    if (effectiveType == PassengerType.adult) {
      if (hasFerry && (departureTimeHk != null || ferryClassForLeg != null)) {
        double sum = 0.0;
        for (final leg in transit) {
          sum += legFareForPassenger(
            leg,
            PassengerType.adult,
            paymentMethod: paymentMethod,
            departureTimeHk: departureTimeHk,
            ferryClass: ferryClassForLeg?.call(leg) ??
                defaultFerryClassForLeg(leg, departureTimeHk: departureTimeHk),
          );
        }
        if (!applyDiscount) return _round1(sum);
        final adultBbiSaving =
            max(0.0, opt.originalAdultFare - opt.discountedAdultFare);
        return _round1(max(0.0, sum - adultBbiSaving));
      }
      if (!applyDiscount) return opt.originalAdultFare;
      if (paymentMethod != PaymentMethod.octopus &&
          transit.length >= 2 &&
          opt.discountedAdultFare < opt.originalAdultFare - 0.05) {
        return BbiRuleEngine.instance
            .evaluate(legs: opt.legs, paymentMethod: paymentMethod)
            .discountedAdultFare;
      }
      return opt.discountedAdultFare;
    }

    double sum = 0.0;
    for (final leg in transit) {
      sum += legFareForPassenger(
        leg,
        effectiveType,
        paymentMethod: paymentMethod,
        departureTimeHk: departureTimeHk,
        ferryClass: ferryClassForLeg?.call(leg) ??
                defaultFerryClassForLeg(leg, departureTimeHk: departureTimeHk),
      );
    }

    if (applyDiscount &&
        (opt.discountedAdultFare < opt.originalAdultFare - 0.05 ||
            transit.length >= 2)) {
      final mergedEntries = BbiRuleEngine.mergeConsecutiveMtrLegs(opt.legs);
      if (mergedEntries.length >= 2) {
        double totalSavings = 0.0;
        for (int i = 0; i < mergedEntries.length - 1; i++) {
          final slice = opt.legs.sublist(
            mergedEntries[i].startIdx,
            mergedEntries[i + 1].endIdx + 1,
          );
          final eval = BbiRuleEngine.instance.evaluate(
            legs: slice,
            paymentMethod: paymentMethod,
          );
          if (!eval.hasDiscount) continue;
          final desc = eval.description ?? opt.discountDescription ?? '';
          final isAdultOnly = eval.adultOnly || desc.contains('成人八達通');
          if (isAdultOnly) continue;

          final leg1 = mergedEntries[i].leg;
          final leg2 = mergedEntries[i + 1].leg;
          final evalAdultDiscount =
              _round1(eval.originalAdultFare - eval.discountedAdultFare);
          final leg1PassFare = legFareForPassenger(
            leg1,
            effectiveType,
            paymentMethod: paymentMethod,
            departureTimeHk: departureTimeHk,
            ferryClass: ferryClassForLeg?.call(leg1) ?? 'Ordinary',
          );
          final leg2PassFare = legFareForPassenger(
            leg2,
            effectiveType,
            paymentMethod: paymentMethod,
            departureTimeHk: departureTimeHk,
            ferryClass: ferryClassForLeg?.call(leg2) ?? 'Ordinary',
          );
          final effectiveConcessionValue =
              eval.concessionAppliedValue ?? eval.appliedValue;

          double pairSaving = 0.0;
          if (eval.provider == BbiStackingProvider.mtr &&
              leg1.mode == TransportMode.mtr &&
              leg2.mode == TransportMode.mtr &&
              eval.appliedMode == BbiDiscountMode.freeLeg2) {
            final freeLeg = leg1.mtrLine == 'AEL' ? leg2 : leg1;
            pairSaving = legFareForPassenger(
              freeLeg,
              effectiveType,
              paymentMethod: paymentMethod,
            );
          } else if (effectiveType == PassengerType.child) {
            if (eval.concessionAppliedValue != null) {
              pairSaving = min(leg2PassFare, effectiveConcessionValue);
            } else if (eval.exactChildLeg2Amount != null) {
              pairSaving = max(0.0, leg2PassFare - eval.exactChildLeg2Amount!);
            } else {
              pairSaving = min(leg2PassFare, _round1(evalAdultDiscount * 0.5));
            }
          } else if (effectiveType == PassengerType.elderly) {
            if (eval.isCashbackRebate) {
              // KMB Tai Lam Tunnel cashback rebate: deduct cashback from adult fare first, then apply 「兩蚊兩折」
              final twoLegElderly = BbiRuleEngine.applyTwoDollarTwentyPct(
                eval.discountedAdultFare,
              );
              pairSaving =
                  max(0.0, (leg1PassFare + leg2PassFare) - twoLegElderly);
            } else if (eval.provider == BbiStackingProvider.mtr &&
                leg1.mode == TransportMode.mtr &&
                leg2.mode != TransportMode.mtr) {
              final leg2Payable = _round1(
                max(0.0, leg2PassFare - effectiveConcessionValue),
              );
              pairSaving = max(0.0, leg2PassFare - leg2Payable);
            } else {
              final leg2Adult = leg2.adultFare;
              final leg2Full =
                  leg2.fullAdultFare > 0.05 ? leg2.fullAdultFare : leg2Adult;
              final leg2JoyYouBase = ((leg2.mode == TransportMode.mtr || leg2.mode == TransportMode.lrt) &&
                      leg2.exactMtrFare != null)
                  ? leg2.exactMtrFare!.joyYou60
                  : null;
              final leg2Payable = BbiRuleEngine.calculateLeg2Payable(
                leg1Paid: leg1.adultFare,
                leg2BaseFare: leg2Adult,
                leg2FullFare: leg2Full,
                leg2JoyYouBaseFare: leg2JoyYouBase,
                discountMode: eval.appliedMode ?? BbiDiscountMode.fixedDiscount,
                discountValue: eval.appliedMode != null
                    ? effectiveConcessionValue
                    : evalAdultDiscount,
                isJoyYouOrDisabled: !isElderlyConcessionExcluded(leg2),
                provider: eval.provider,
                isCashbackRebate: eval.isCashbackRebate,
              );
              pairSaving = max(0.0, leg2PassFare - leg2Payable);
            }
          } else if (effectiveType == PassengerType.student) {
            final discCap = eval.concessionAppliedValue ?? evalAdultDiscount;
            pairSaving = min(leg2PassFare, discCap);
          }

          totalSavings += pairSaving;
        }
        sum = max(0.0, sum - totalSavings);
      }
    }

    return _round1(sum);
  }

  static String _legFareLabel(RouteLeg l) {
    if (l.mode == TransportMode.mtr) {
      return l.mtrLine == 'AEL' ? '機場快綫' : '港鐵';
    }
    return '${l.mode.label} ${l.routeNo}';
  }

  /// Human-readable per-leg fare breakdown minus any transfer discount (no "= total" equation),
  /// e.g. "港鐵 $17.1 · 城巴 6 $4.8" or "九巴 48X $9.3 · 九巴 46X $9.3（轉乘優惠 -$9.3）"
  static String buildFareFormula(
    RouteOption opt,
    PassengerType type, {
    PaymentMethod paymentMethod = PaymentMethod.octopus,
  }) {
    final paidLegs = opt.legs
        .where((l) =>
            l.mode != TransportMode.walk &&
            legFareForPassenger(l, type, paymentMethod: paymentMethod) > 0)
        .toList();
    if (paidLegs.isEmpty) return '免費';

    final origTotal = calculateOptionFare(
      opt,
      type,
      applyDiscount: false,
      paymentMethod: paymentMethod,
    );
    final finalTotal = calculateOptionFare(
      opt,
      type,
      applyDiscount: true,
      paymentMethod: paymentMethod,
    );
    final disc = _round1(max(0.0, origTotal - finalTotal));

    final parts = paidLegs
        .map((l) =>
            '${_legFareLabel(l)} \$${legFareForPassenger(l, type, paymentMethod: paymentMethod).toStringAsFixed(1)}')
        .join(' · ');

    if (disc > 0.05) {
      return '$parts（轉乘優惠 -\$${disc.toStringAsFixed(1)}）';
    }
    return parts;
  }

  static BbiRulesV2Data? _cachedV2Data;
  static BbiRulesV2Adapter? _cachedV2Adapter;

  static BbiRulesV2Adapter _v2AdapterFor(
    BbiRulesV2Data data,
    TransitDatabase db,
  ) {
    final existing = _cachedV2Adapter;
    if (existing != null &&
        identical(_cachedV2Data, data) &&
        identical(existing.db, db)) {
      return existing;
    }
    final adapter = BbiRulesV2Adapter(
      matcher: BbiRulesV2Matcher(data),
      db: db,
    );
    _cachedV2Data = data;
    _cachedV2Adapter = adapter;
    return adapter;
  }

  /// Unified entry point for adult BBI evaluation.
  ///
  /// When [TransitDatabase.instance.bbiRulesV2Data] is `null` (default
  /// `legacy` flag, not loaded, or failed to load), delegates unchanged to
  /// [BbiRuleEngine.instance.evaluate]. Otherwise evaluates adjacent groups
  /// from [groupJourneyLegsForBbiV2] in order, applies only the FIRST pair
  /// that returns [BbiV2PairApplied], and never falls back to legacy on
  /// [BbiV2PairNoDiscount].
  static BbiEvaluationResult calculateAdultWithBbi(
    List<RouteLeg> legs, {
    PaymentMethod paymentMethod = PaymentMethod.octopus,
    DateTime? travelDate,
  }) {
    final v2Data = TransitDatabase.instance.bbiRulesV2Data;
    if (v2Data == null) {
      return BbiRuleEngine.instance.evaluate(
        legs: legs,
        paymentMethod: paymentMethod,
      );
    }

    int originalCents = 0;
    for (final leg in legs) {
      if (leg.mode == TransportMode.walk) continue;
      final cents = toBbiV2NonNegativeCents(leg.adultFare);
      if (cents == null) {
        final fallbackOrig = _round1(
          legs
              .where((l) => l.mode != TransportMode.walk)
              .fold<double>(0.0, (sum, l) => sum + l.adultFare),
        );
        return BbiEvaluationResult(
          originalAdultFare: fallbackOrig,
          discountedAdultFare: fallbackOrig,
        );
      }
      originalCents += cents;
    }
    final origHkd = originalCents / 100.0;

    final groups = groupJourneyLegsForBbiV2(legs);
    if (groups.length < 2) {
      return BbiEvaluationResult(
        originalAdultFare: origHkd,
        discountedAdultFare: origHkd,
      );
    }

    final effectiveDate =
        travelDate ?? DateTime.now().toUtc().add(const Duration(hours: 8));
    final adapter = _v2AdapterFor(v2Data, TransitDatabase.instance);

    for (int i = 0; i < groups.length - 1; i++) {
      final firstGroup = groups[i];
      final secondGroup = groups[i + 1];
      final leg1FareCents =
          sumBbiV2GroupCents(firstGroup.legs, (l) => l.adultFare);
      final leg2FareCents =
          sumBbiV2GroupCents(secondGroup.legs, (l) => l.adultFare);
      final leg2FullFareCents =
          sumBbiV2GroupCents(secondGroup.legs, (l) => l.fullAdultFare);

      final result = adapter.evaluatePair(
        firstLegs: firstGroup.legs,
        secondLegs: secondGroup.legs,
        travelDate: effectiveDate,
        passengerType: PassengerType.adult,
        paymentMethod: paymentMethod,
        leg1FareCents: leg1FareCents,
        leg2FareCents: leg2FareCents,
        leg2FullFareCents: leg2FullFareCents,
      );

      if (result is BbiV2PairApplied && leg2FareCents != null) {
        final savingCents = max(0, leg2FareCents - result.secondLegPayableCents);
        final totalCents = max(0, originalCents - savingCents);
        return BbiEvaluationResult(
          originalAdultFare: origHkd,
          discountedAdultFare: totalCents / 100.0,
          description: 'BBI v2 (${result.ruleId})',
        );
      }
    }

    return BbiEvaluationResult(
      originalAdultFare: origHkd,
      discountedAdultFare: origHkd,
    );
  }
}
