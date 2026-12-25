import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_store.dart';

Uint8List _gzipJson(Map<String, dynamic> payload) {
  final raw = utf8.encode(jsonEncode(payload));
  return Uint8List.fromList(gzip.encode(raw));
}

Map<String, dynamic> _minimalValidPayload({
  int formatVersion = 2,
  String mode = 'FREE',
}) {
  return {
    'formatVersion': formatVersion,
    'sourceDbSha256': 'abc123',
    'blueprintHashes': <String, String>{},
    'stats': <String, dynamic>{},
    'exclusions': {
      'description': 'test',
      'light_rail_and_airport_express': true,
    },
    'route_sets': <String, dynamic>{},
    'leg_to_route_ids': <String, dynamic>{},
    'mtr_legs': <String, dynamic>{},
    'unresolved_legs': <dynamic>[],
    'rules': [
      {
        'adult_hkd': null,
        'child_hkd': null,
        'conditions': null,
        'covered_pairs': 1,
        'discount_type': 'free',
        'elderly_hkd': null,
        'exclude_self': false,
        'first_operator': 'KMB',
        'formula': null,
        'formula_semantics': null,
        'formula_zh': null,
        'from_legs': ['1@A'],
        'from_set_id': 'S1',
        'group_id': null,
        'joint_route': false,
        'max_consecutive_interchanges': null,
        'mode': mode,
        'mode_params': <String, dynamic>{},
        'other_hkd': null,
        'payment': 'octopus',
        'priority': 1,
        'rule_id': 'R1',
        'second_leg_payable_formula': null,
        'second_leg_payable_hkd': null,
        'second_operator': 'KMB',
        'status': 'active',
        'stop_restriction': 'none',
        'student_hkd': null,
        'time_limit_minutes': 120,
        'to_legs': ['2@B'],
        'to_set_id': 'S2',
        'total_adult_hkd': null,
        'valid_until': null,
      },
    ],
  };
}

void main() {
  group('BbiRulesV2Store real asset', () {
    late BbiRulesV2Data data;

    setUpAll(() async {
      final bytes = await File('assets/bbi_rules_v2.bin').readAsBytes();
      final store = BbiRulesV2Store(
        byteLoader: () async => bytes,
        engine: 'v2',
      );
      data = (await store.loadIfEnabled())!;
    });

    test('loads expected entity counts and metadata', () {
      expect(data.formatVersion, 2);
      expect(data.sourceDbSha256, hasLength(64));
      expect(data.rules, hasLength(8740));
      expect(data.legToRouteIds, hasLength(3769));
      expect(data.mtrLegs, hasLength(36));
      expect(data.unresolvedLegs, hasLength(990));
      expect(data.routeSets, hasLength(890));
      expect(data.exclusions.lightRailAndAirportExpress, isTrue);
      expect(data.mtrLegs.values.any((m) => m.isWildcard), isTrue);
      expect(data.mtrLegs.values.any((m) => m.lrtCodes.isNotEmpty), isTrue);
    });

    test(
      'every from_legs and to_legs reference resolves exactly (0 missing)',
      () {
        var missing = 0;
        var emptySide = 0;
        for (final rule in data.rules) {
          final fromLegs = (rule.fromSetId.isNotEmpty && rule.fromSetId != '-')
              ? data.routeSets[rule.fromSetId]!.legs
              : rule.fromLegs;
          final toLegs = (rule.toSetId.isNotEmpty && rule.toSetId != '-')
              ? data.routeSets[rule.toSetId]!.legs
              : rule.toLegs;
          if (fromLegs.isEmpty || toLegs.isEmpty) emptySide++;
          for (final leg in fromLegs) {
            final key = '${rule.firstOperator}|$leg';
            final found =
                data.legToRouteIds.containsKey(key) ||
                data.mtrLegs.containsKey(key) ||
                data.unresolvedLegsByKey.containsKey(key);
            if (!found) missing++;
          }
          for (final leg in toLegs) {
            final key = '${rule.secondOperator}|$leg';
            final found =
                data.legToRouteIds.containsKey(key) ||
                data.mtrLegs.containsKey(key) ||
                data.unresolvedLegsByKey.containsKey(key);
            if (!found) missing++;
          }
        }
        expect(emptySide, 0);
        expect(missing, 0);
      },
    );

    test('preserves exact whitespace-padded keys without trimming', () {
      expect(data.legToRouteIds.containsKey('KMB|87S@往大學站'), isTrue);
      expect(data.legToRouteIds.containsKey('KMB|87S@往大學站 '), isTrue);
      expect(data.legToRouteIds.containsKey('KMB|281@往新田圍 '), isTrue);
      expect(data.legToRouteIds.containsKey('KMB|281@往新田圍'), isFalse);
    });
  });

  group('BbiRulesV2Store validation and flag', () {
    test('rejects corrupt gzip bytes', () {
      final corrupt = Uint8List.fromList([0x1f, 0x8b, 0x00, 0x01, 0x02]);
      expect(
        () => BbiRulesV2Store.parseBytes(corrupt),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects unsupported formatVersion', () {
      final bytes = _gzipJson(_minimalValidPayload(formatVersion: 99));
      expect(
        () => BbiRulesV2Store.parseBytes(bytes),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('formatVersion'),
          ),
        ),
      );
    });

    test('rejects unknown rule mode', () {
      final bytes = _gzipJson(_minimalValidPayload(mode: 'NOT_A_REAL_MODE'));
      expect(
        () => BbiRulesV2Store.parseBytes(bytes),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('NOT_A_REAL_MODE'),
          ),
        ),
      );
    });

    test('feature flag defaults to legacy and does not load asset', () async {
      expect(kBbiEngineFlag, 'legacy');
      var called = false;
      final store = BbiRulesV2Store(
        byteLoader: () async {
          called = true;
          return _gzipJson(_minimalValidPayload());
        },
      );
      expect(store.isEnabled, isFalse);
      final result = await store.loadIfEnabled();
      expect(result, isNull);
      expect(called, isFalse);
    });
  });

  group('BbiRuleV2 optional restrictions parsing', () {
    Map<String, dynamic> baseRule() => {
      'rule_id': 'OPT_01',
      'first_operator': 'KMB',
      'second_operator': 'KMB',
      'from_set_id': '-',
      'to_set_id': '-',
      'from_legs': <String>['53@O'],
      'to_legs': <String>['68A@O'],
      'exclude_self': true,
      'covered_pairs': 1,
      'mode': 'SECOND_MINUS_FIRST',
      'mode_params': <String, dynamic>{},
      'discount_type': 'formula',
      'stop_restriction': 'PHYSICAL_STOP_ONLY',
      'joint_route': false,
      'payment': 'octopus',
      'status': 'verified',
      'priority': 2,
    };

    test('absent keys parse to null', () {
      final rule = BbiRuleV2.fromJson(baseRule());
      expect(rule.interchangeStopIds, isNull);
      expect(rule.requiresLeg1FullFare, isNull);
    });

    test('valid values parse correctly', () {
      final rule = BbiRuleV2.fromJson({
        ...baseRule(),
        'interchange_stop_ids': ['STOP_A', 'STOP_B'],
        'requires_leg1_full_fare': true,
      });
      expect(rule.interchangeStopIds, ['STOP_A', 'STOP_B']);
      expect(rule.requiresLeg1FullFare, isTrue);

      final ruleFalse = BbiRuleV2.fromJson({
        ...baseRule(),
        'interchange_stop_ids': <String>[],
        'requires_leg1_full_fare': false,
      });
      expect(ruleFalse.interchangeStopIds, isEmpty);
      expect(ruleFalse.requiresLeg1FullFare, isFalse);
    });

    test('invalid interchange_stop_ids throws FormatException', () {
      for (final bad in <dynamic>['STOP_A', 123, true, [''], [123], [null]]) {
        expect(
          () => BbiRuleV2.fromJson({
            ...baseRule(),
            'interchange_stop_ids': bad,
          }),
          throwsFormatException,
          reason: 'Expected FormatException for $bad',
        );
      }
    });

    test('invalid requires_leg1_full_fare throws FormatException', () {
      for (final bad in <dynamic>['true', 1, <String>[]]) {
        expect(
          () => BbiRuleV2.fromJson({
            ...baseRule(),
            'requires_leg1_full_fare': bad,
          }),
          throwsFormatException,
          reason: 'Expected FormatException for $bad',
        );
      }
    });
  });

  group('BbiRulesV2Store background isolate and loadIfEnabledSafe', () {
    test('real asset parsed in background matches parseBytes (8740 rules, same order)', () async {
      final bytes = await File('assets/bbi_rules_v2.bin').readAsBytes();
      final syncParsed = BbiRulesV2Store.parseBytes(bytes);
      final bgParsed = await BbiRulesV2Store.parseBytesInBackground(bytes);
      expect(bgParsed.rules, hasLength(8740));
      expect(
        bgParsed.rules.map((r) => r.ruleId).toList(),
        syncParsed.rules.map((r) => r.ruleId).toList(),
      );
    });

    test('corrupt gzip returns null without throwing', () async {
      final store = BbiRulesV2Store(
        byteLoader: () async => Uint8List.fromList([0x1f, 0x8b, 0x00, 0x01, 0x02]),
        engine: 'v2',
      );
      expect(await store.loadIfEnabledSafe(), isNull);
      expect(store.data, isNull);
    });

    test('wrong-typed field (TypeError) returns null without throwing', () async {
      final payload = _minimalValidPayload();
      (payload['rules'] as List<dynamic>)[0]['priority'] = 'not_an_int';
      final bytes = _gzipJson(payload);
      final store = BbiRulesV2Store(
        byteLoader: () async => bytes,
        engine: 'v2',
      );
      expect(await store.loadIfEnabledSafe(), isNull);
      expect(store.data, isNull);
    });

    test('loader throws -> returns null, then retry succeeds and caches', () async {
      var calls = 0;
      final validBytes = _gzipJson(_minimalValidPayload());
      final store = BbiRulesV2Store(
        byteLoader: () async {
          calls++;
          if (calls == 1) throw StateError('simulated loader failure');
          return validBytes;
        },
        engine: 'v2',
      );

      expect(await store.loadIfEnabledSafe(), isNull);
      expect(store.data, isNull);
      expect(calls, 1);

      final loaded = await store.loadIfEnabledSafe();
      expect(loaded, isNotNull);
      expect(loaded!.rules, hasLength(1));
      expect(store.data, same(loaded));
      expect(calls, 2);

      // Subsequent call returns cached result without calling loader again.
      final cached = await store.loadIfEnabledSafe();
      expect(cached, same(loaded));
      expect(calls, 2);
    });

    test('two concurrent calls share one in-flight load (loader called once)', () async {
      var calls = 0;
      final validBytes = _gzipJson(_minimalValidPayload());
      final store = BbiRulesV2Store(
        byteLoader: () async {
          calls++;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return validBytes;
        },
        engine: 'v2',
      );

      final results = await Future.wait([
        store.loadIfEnabledSafe(),
        store.loadIfEnabledSafe(),
      ]);
      expect(calls, 1);
      expect(results[0], isNotNull);
      expect(results[1], same(results[0]));
    });

    test('legacy engine returns null and never calls loader', () async {
      var called = false;
      final store = BbiRulesV2Store(
        byteLoader: () async {
          called = true;
          return _gzipJson(_minimalValidPayload());
        },
        engine: 'legacy',
      );
      expect(await store.loadIfEnabledSafe(), isNull);
      expect(called, isFalse);
      expect(store.data, isNull);
    });

    test('synchronously throwing non-async loader does not cache failure', () async {
      var calls = 0;
      final validBytes = _gzipJson(_minimalValidPayload());
      final store = BbiRulesV2Store(
        byteLoader: () {
          calls++;
          if (calls == 1) throw StateError('sync loader failure');
          return Future<Uint8List>.value(validBytes);
        },
        engine: 'v2',
      );

      expect(await store.loadIfEnabledSafe(), isNull);
      expect(store.data, isNull);
      expect(calls, 1);

      final loaded = await store.loadIfEnabledSafe();
      expect(loaded, isNotNull);
      expect(loaded!.rules, hasLength(1));
      expect(store.data, same(loaded));
      expect(calls, 2);

      final cached = await store.loadIfEnabledSafe();
      expect(cached, same(loaded));
      expect(calls, 2);
    });
  });
}
