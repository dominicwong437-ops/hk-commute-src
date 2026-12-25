import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Feature flag selecting the BBI engine (`legacy` by default, or `v2`).
const String kBbiEngineFlag = String.fromEnvironment(
  'BBI_ENGINE',
  defaultValue: 'legacy',
);

/// Default asset path for the v2 BBI rules bundle.
const String kBbiRulesV2AssetPath = 'assets/bbi_rules_v2.bin';

/// Injectable byte loader used by [BbiRulesV2Store].
typedef BbiRulesV2ByteLoader = Future<Uint8List> Function();

/// Supported rule modes in `bbi_rules_v2.bin` (formatVersion 2).
enum BbiRuleMode {
  cappedBusFareOff('CAPPED_BUS_FARE_OFF'),
  conditionalText('CONDITIONAL_TEXT'),
  fixedOff('FIXED_OFF'),
  free('FREE'),
  lrPayAbove('LR_PAY_ABOVE'),
  lrRefundIfAtMost('LR_REFUND_IF_AT_MOST'),
  payHigher('PAY_HIGHER'),
  payHigherMinOff('PAY_HIGHER_MIN_OFF'),
  refundFirstLeg('REFUND_FIRST_LEG'),
  secondMinusFirst('SECOND_MINUS_FIRST'),
  secondPayableConst('SECOND_PAYABLE_CONST'),
  totalAmount('TOTAL_AMOUNT'),
  totalByDayVariant('TOTAL_BY_DAY_VARIANT');

  const BbiRuleMode(this.wireValue);

  final String wireValue;

  static final Map<String, BbiRuleMode> _byWire = {
    for (final mode in BbiRuleMode.values) mode.wireValue: mode,
  };

  static BbiRuleMode fromWire(String raw) {
    final mode = _byWire[raw];
    if (mode == null) {
      throw FormatException('Unknown BBI v2 rule mode: "$raw"');
    }
    return mode;
  }
}

/// Typed representation of a single rule in `bbi_rules_v2.bin` (all 33 fields).
class BbiRuleV2 {
  const BbiRuleV2({
    required this.adultHkd,
    required this.childHkd,
    required this.conditions,
    required this.coveredPairs,
    required this.discountType,
    required this.elderlyHkd,
    required this.excludeSelf,
    required this.firstOperator,
    required this.formula,
    required this.formulaSemantics,
    required this.formulaZh,
    required this.fromLegs,
    required this.fromSetId,
    required this.groupId,
    this.interchangeStopIds,
    required this.jointRoute,
    required this.maxConsecutiveInterchanges,
    required this.mode,
    required this.modeParams,
    required this.otherHkd,
    required this.payment,
    required this.priority,
    this.requiresLeg1FullFare,
    required this.ruleId,
    required this.secondLegPayableFormula,
    required this.secondLegPayableHkd,
    required this.secondOperator,
    required this.status,
    required this.stopRestriction,
    required this.studentHkd,
    required this.timeLimitMinutes,
    required this.toLegs,
    required this.toSetId,
    required this.totalAdultHkd,
    required this.validUntil,
  });

  final double? adultHkd;
  final double? childHkd;
  final String? conditions;
  final int coveredPairs;
  final String discountType;
  final double? elderlyHkd;
  final bool excludeSelf;
  final String firstOperator;
  final String? formula;
  final String? formulaSemantics;
  final String? formulaZh;
  final List<String> fromLegs;
  final String fromSetId;
  final String? groupId;
  final List<String>? interchangeStopIds;
  final bool jointRoute;
  final int? maxConsecutiveInterchanges;
  final BbiRuleMode mode;
  final Map<String, dynamic> modeParams;
  final double? otherHkd;
  final String payment;
  final int priority;
  final bool? requiresLeg1FullFare;
  final String ruleId;
  final String? secondLegPayableFormula;
  final double? secondLegPayableHkd;
  final String secondOperator;
  final String status;
  final String stopRestriction;
  final double? studentHkd;
  final int? timeLimitMinutes;
  final List<String> toLegs;
  final String toSetId;
  final double? totalAdultHkd;
  final String? validUntil;

  factory BbiRuleV2.fromJson(Map<String, dynamic> json) {
    final rawMode = json['mode'];
    if (rawMode is! String) {
      throw FormatException('Invalid or missing BBI v2 rule mode: $rawMode');
    }

    List<String>? interchangeStopIds;
    if (json.containsKey('interchange_stop_ids') &&
        json['interchange_stop_ids'] != null) {
      final rawStops = json['interchange_stop_ids'];
      if (rawStops is! List<dynamic>) {
        throw FormatException(
          'Invalid interchange_stop_ids (expected List): $rawStops',
        );
      }
      final parsedStops = <String>[];
      for (final item in rawStops) {
        if (item is! String || item.isEmpty) {
          throw FormatException(
            'Invalid entry in interchange_stop_ids (expected non-empty String): $item',
          );
        }
        parsedStops.add(item);
      }
      interchangeStopIds = List<String>.unmodifiable(parsedStops);
    }

    bool? requiresLeg1FullFare;
    if (json.containsKey('requires_leg1_full_fare') &&
        json['requires_leg1_full_fare'] != null) {
      final rawFullFare = json['requires_leg1_full_fare'];
      if (rawFullFare is! bool) {
        throw FormatException(
          'Invalid requires_leg1_full_fare (expected bool): $rawFullFare',
        );
      }
      requiresLeg1FullFare = rawFullFare;
    }

    return BbiRuleV2(
      adultHkd: _asDoubleOrNull(json['adult_hkd']),
      childHkd: _asDoubleOrNull(json['child_hkd']),
      conditions: json['conditions'] as String?,
      coveredPairs: json['covered_pairs'] as int,
      discountType: json['discount_type'] as String,
      elderlyHkd: _asDoubleOrNull(json['elderly_hkd']),
      excludeSelf: json['exclude_self'] as bool,
      firstOperator: json['first_operator'] as String,
      formula: json['formula'] as String?,
      formulaSemantics: json['formula_semantics'] as String?,
      formulaZh: json['formula_zh'] as String?,
      fromLegs: List<String>.unmodifiable(
        (json['from_legs'] as List<dynamic>).cast<String>(),
      ),
      fromSetId: json['from_set_id'] as String,
      groupId: json['group_id'] as String?,
      interchangeStopIds: interchangeStopIds,
      jointRoute: json['joint_route'] as bool,
      maxConsecutiveInterchanges: json['max_consecutive_interchanges'] as int?,
      mode: BbiRuleMode.fromWire(rawMode),
      modeParams: Map<String, dynamic>.unmodifiable(
        json['mode_params'] as Map<String, dynamic>,
      ),
      otherHkd: _asDoubleOrNull(json['other_hkd']),
      payment: json['payment'] as String,
      priority: json['priority'] as int,
      requiresLeg1FullFare: requiresLeg1FullFare,
      ruleId: json['rule_id'] as String,
      secondLegPayableFormula: json['second_leg_payable_formula'] as String?,
      secondLegPayableHkd: _asDoubleOrNull(json['second_leg_payable_hkd']),
      secondOperator: json['second_operator'] as String,
      status: json['status'] as String,
      stopRestriction: json['stop_restriction'] as String,
      studentHkd: _asDoubleOrNull(json['student_hkd']),
      timeLimitMinutes: json['time_limit_minutes'] as int?,
      toLegs: List<String>.unmodifiable(
        (json['to_legs'] as List<dynamic>).cast<String>(),
      ),
      toSetId: json['to_set_id'] as String,
      totalAdultHkd: _asDoubleOrNull(json['total_adult_hkd']),
      validUntil: json['valid_until'] as String?,
    );
  }
}

/// A named set of route legs referenced by rules.
class BbiRouteSetV2 {
  const BbiRouteSetV2({
    required this.legCount,
    required this.legs,
    required this.operator,
    required this.usedInRules,
  });

  final int legCount;
  final List<String> legs;
  final String operator;
  final int usedInRules;

  factory BbiRouteSetV2.fromJson(Map<String, dynamic> json) {
    return BbiRouteSetV2(
      legCount: json['leg_count'] as int,
      legs: List<String>.unmodifiable(
        (json['legs'] as List<dynamic>).cast<String>(),
      ),
      operator: json['operator'] as String,
      usedInRules: json['used_in_rules'] as int,
    );
  }
}

/// An MTR/LRT leg binding. [isWildcard] is true when `codes` is `"*"`.
class BbiMtrLegV2 {
  const BbiMtrLegV2({
    required this.isWildcard,
    required this.codes,
    required this.lrtCodes,
  });

  final bool isWildcard;
  final List<String> codes;
  final List<String> lrtCodes;

  factory BbiMtrLegV2.fromJson(Map<String, dynamic> json) {
    final rawCodes = json['codes'];
    final bool isWildcard;
    final List<String> codes;
    if (rawCodes == '*') {
      isWildcard = true;
      codes = const <String>['*'];
    } else if (rawCodes is List<dynamic>) {
      isWildcard = false;
      codes = List<String>.unmodifiable(rawCodes.cast<String>());
    } else {
      throw FormatException('Invalid mtr_legs codes value: $rawCodes');
    }
    return BbiMtrLegV2(
      isWildcard: isWildcard,
      codes: codes,
      lrtCodes: List<String>.unmodifiable(
        (json['lrt_codes'] as List<dynamic>).cast<String>(),
      ),
    );
  }
}

/// A leg that could not be bound to route IDs during compilation.
class BbiUnresolvedLegV2 {
  const BbiUnresolvedLegV2({
    required this.affectedPairs,
    required this.leg,
    required this.operator,
    required this.reason,
    required this.rulesUsed,
  });

  final int affectedPairs;
  final String leg;
  final String operator;
  final String reason;
  final List<String> rulesUsed;

  /// Exact composite key matching `leg_to_route_ids` / `mtr_legs` format.
  String get exactKey => '$operator|$leg';

  factory BbiUnresolvedLegV2.fromJson(Map<String, dynamic> json) {
    return BbiUnresolvedLegV2(
      affectedPairs: json['affected_pairs'] as int,
      leg: json['leg'] as String,
      operator: json['operator'] as String,
      reason: json['reason'] as String,
      rulesUsed: List<String>.unmodifiable(
        (json['rules_used'] as List<dynamic>).cast<String>(),
      ),
    );
  }
}

/// Exclusion flags recorded in `bbi_rules_v2.bin`.
class BbiExclusionsV2 {
  const BbiExclusionsV2({
    required this.description,
    required this.lightRailAndAirportExpress,
  });

  final String description;
  final bool lightRailAndAirportExpress;

  factory BbiExclusionsV2.fromJson(Map<String, dynamic> json) {
    return BbiExclusionsV2(
      description: json['description'] as String,
      lightRailAndAirportExpress: json['light_rail_and_airport_express'] as bool,
    );
  }
}

/// Parsed contents of `bbi_rules_v2.bin` (formatVersion 2).
///
/// All map keys are preserved verbatim (never trimmed).
class BbiRulesV2Data {
  const BbiRulesV2Data({
    required this.formatVersion,
    required this.sourceDbSha256,
    required this.blueprintHashes,
    required this.stats,
    required this.exclusions,
    required this.rules,
    required this.routeSets,
    required this.legToRouteIds,
    required this.mtrLegs,
    required this.unresolvedLegs,
    required this.unresolvedLegsByKey,
  });

  static const int supportedFormatVersion = 2;

  final int formatVersion;
  final String sourceDbSha256;
  final Map<String, String> blueprintHashes;
  final Map<String, dynamic> stats;
  final BbiExclusionsV2 exclusions;
  final List<BbiRuleV2> rules;
  final Map<String, BbiRouteSetV2> routeSets;
  final Map<String, List<String>> legToRouteIds;
  final Map<String, BbiMtrLegV2> mtrLegs;
  final List<BbiUnresolvedLegV2> unresolvedLegs;
  final Map<String, List<BbiUnresolvedLegV2>> unresolvedLegsByKey;

  factory BbiRulesV2Data.fromJson(Map<String, dynamic> json) {
    final version = json['formatVersion'];
    if (version != supportedFormatVersion) {
      throw FormatException(
        'Unsupported BBI rules formatVersion: $version '
        '(expected $supportedFormatVersion)',
      );
    }

    final rawLegToRouteIds = json['leg_to_route_ids'] as Map<String, dynamic>;
    final legToRouteIds = <String, List<String>>{
      for (final entry in rawLegToRouteIds.entries)
        entry.key: List<String>.unmodifiable(
          (entry.value as List<dynamic>).cast<String>(),
        ),
    };

    final rawMtrLegs = json['mtr_legs'] as Map<String, dynamic>;
    final mtrLegs = <String, BbiMtrLegV2>{
      for (final entry in rawMtrLegs.entries)
        entry.key: BbiMtrLegV2.fromJson(entry.value as Map<String, dynamic>),
    };

    final rawRouteSets = json['route_sets'] as Map<String, dynamic>;
    final routeSets = <String, BbiRouteSetV2>{
      for (final entry in rawRouteSets.entries)
        entry.key: BbiRouteSetV2.fromJson(entry.value as Map<String, dynamic>),
    };

    final rawUnresolved = json['unresolved_legs'] as List<dynamic>;
    final unresolvedLegs = List<BbiUnresolvedLegV2>.unmodifiable(
      rawUnresolved.map(
        (item) => BbiUnresolvedLegV2.fromJson(item as Map<String, dynamic>),
      ),
    );
    final unresolvedByKeyMutable = <String, List<BbiUnresolvedLegV2>>{};
    for (final item in unresolvedLegs) {
      unresolvedByKeyMutable.putIfAbsent(item.exactKey, () => []).add(item);
    }
    final unresolvedLegsByKey = Map<String, List<BbiUnresolvedLegV2>>.unmodifiable(
      {
        for (final entry in unresolvedByKeyMutable.entries)
          entry.key: List<BbiUnresolvedLegV2>.unmodifiable(entry.value),
      },
    );

    final rawRules = json['rules'] as List<dynamic>;
    final rules = List<BbiRuleV2>.unmodifiable(
      rawRules.map((item) => BbiRuleV2.fromJson(item as Map<String, dynamic>)),
    );

    final rawBlueprintHashes = json['blueprintHashes'] as Map<String, dynamic>;
    final blueprintHashes = Map<String, String>.unmodifiable({
      for (final entry in rawBlueprintHashes.entries)
        entry.key: entry.value as String,
    });

    final rawStats = json['stats'] as Map<String, dynamic>;
    final stats = Map<String, dynamic>.unmodifiable(rawStats);

    return BbiRulesV2Data(
      formatVersion: version as int,
      sourceDbSha256: json['sourceDbSha256'] as String,
      blueprintHashes: blueprintHashes,
      stats: stats,
      exclusions: BbiExclusionsV2.fromJson(
        json['exclusions'] as Map<String, dynamic>,
      ),
      rules: rules,
      routeSets: Map<String, BbiRouteSetV2>.unmodifiable(routeSets),
      legToRouteIds: Map<String, List<String>>.unmodifiable(legToRouteIds),
      mtrLegs: Map<String, BbiMtrLegV2>.unmodifiable(mtrLegs),
      unresolvedLegs: unresolvedLegs,
      unresolvedLegsByKey: unresolvedLegsByKey,
    );
  }
}

/// Loader and cache for `assets/bbi_rules_v2.bin`, gated behind `BBI_ENGINE=v2`.
class BbiRulesV2Store {
  BbiRulesV2Store({
    BbiRulesV2ByteLoader? byteLoader,
    this.engine = kBbiEngineFlag,
  }) : _byteLoader = byteLoader ?? _defaultByteLoader;

  final BbiRulesV2ByteLoader _byteLoader;

  /// Active engine flag value (`legacy` by default, `v2` enables loading).
  final String engine;

  BbiRulesV2Data? _cached;
  Future<BbiRulesV2Data?>? _inFlightSafeLoad;

  /// Whether the v2 engine feature flag is enabled.
  bool get isEnabled => engine == 'v2';

  /// Currently loaded data, or `null` if not loaded.
  BbiRulesV2Data? get data => _cached;

  static Future<Uint8List> _defaultByteLoader() async {
    final byteData = await rootBundle.load(kBbiRulesV2AssetPath);
    return byteData.buffer.asUint8List(
      byteData.offsetInBytes,
      byteData.lengthInBytes,
    );
  }

  /// Parses raw gzipped JSON bytes into [BbiRulesV2Data].
  static BbiRulesV2Data parseBytes(Uint8List gzippedBytes) {
    final List<int> decodedBytes;
    try {
      decodedBytes = gzip.decode(gzippedBytes);
    } on Object catch (e) {
      throw FormatException('Failed to decompress bbi_rules_v2.bin gzip: $e');
    }

    final Object? decodedJson;
    try {
      decodedJson = jsonDecode(utf8.decode(decodedBytes));
    } on Object catch (e) {
      throw FormatException('Failed to decode bbi_rules_v2.bin JSON: $e');
    }

    if (decodedJson is! Map<String, dynamic>) {
      throw const FormatException(
        'Invalid bbi_rules_v2.bin payload: expected top-level JSON object',
      );
    }
    return BbiRulesV2Data.fromJson(decodedJson);
  }

  /// Parses raw gzipped JSON bytes off the calling isolate.
  ///
  /// Sends only [gzippedBytes] into [Isolate.run] so no store, loader, or
  /// asset-bundle reference is captured.
  static Future<BbiRulesV2Data> parseBytesInBackground(Uint8List gzippedBytes) {
    return Isolate.run(() => parseBytes(gzippedBytes));
  }

  /// Loads and caches the v2 rules bundle only if [isEnabled] is true.
  ///
  /// When [isEnabled] is false (default `legacy`), returns `null` without
  /// invoking the byte loader.
  Future<BbiRulesV2Data?> loadIfEnabled() async {
    if (!isEnabled) return null;
    return load();
  }

  /// Safely loads, parses in a background isolate, and caches the v2 rules
  /// bundle when [isEnabled] is true.
  ///
  /// - When [isEnabled] is false (default `legacy`), returns `null` without
  ///   invoking the byte loader.
  /// - Concurrent calls share a single in-flight load.
  /// - Successful results are cached; failures are not cached, so a later call
  ///   retries.
  /// - On any failure (including [FormatException], [TypeError], and loader
  ///   errors), logs via [debugPrint] and returns `null`.
  Future<BbiRulesV2Data?> loadIfEnabledSafe() {
    if (!isEnabled) return Future<BbiRulesV2Data?>.value(null);
    final existing = _cached;
    if (existing != null) return Future<BbiRulesV2Data?>.value(existing);
    final inFlight = _inFlightSafeLoad;
    if (inFlight != null) return inFlight;

    final future = _runSafeLoad();
    _inFlightSafeLoad = future;
    return future;
  }

  Future<BbiRulesV2Data?> _runSafeLoad() async {
    try {
      final bytes = await Future<Uint8List>.sync(_byteLoader);
      final parsed = await parseBytesInBackground(bytes);
      _cached = parsed;
      return parsed;
    } on Object catch (e, st) {
      debugPrint('BbiRulesV2Store failed to load v2 rules: $e\n$st');
      return null;
    } finally {
      _inFlightSafeLoad = null;
    }
  }

  /// Loads, parses, and caches the v2 rules bundle.
  Future<BbiRulesV2Data> load() async {
    final existing = _cached;
    if (existing != null) return existing;
    final bytes = await _byteLoader();
    final parsed = parseBytes(bytes);
    _cached = parsed;
    return parsed;
  }

  /// Clears any cached rules data.
  void clear() {
    _cached = null;
  }
}

double? _asDoubleOrNull(Object? value) {
  if (value == null) return null;
  if (value is double) return value;
  if (value is int) return value.toDouble();
  throw FormatException('Expected numeric or null value, got $value');
}
