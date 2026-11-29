import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/bbi_rule_engine.dart';
import 'package:hk_transit_app/services/fare_calculator.dart';
import 'package:hk_transit_app/services/mtr_status_service.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final cacheDir = Directory('${Directory.systemTemp.path}/hk_commute_remote_data');

  Future<void> writeCache(String name, String content) async {
    if (!cacheDir.existsSync()) {
      cacheDir.createSync(recursive: true);
    }
    await File('${cacheDir.path}/$name').writeAsString(content);
  }

  Future<void> removeCache(String name) async {
    final f = File('${cacheDir.path}/$name');
    if (f.existsSync()) {
      await f.delete();
    }
  }

  tearDown(() async {
    for (final name in const [
      'holidays.json',
      'elderly_concession_exclusions.json',
      'mtr_first_last_train.json',
      'hk_island_polygon.json',
      'bbi_rules_config.json',
    ]) {
      await removeCache(name);
    }
    TransitDatabase.instance.resetForTest();
    MtrStatusService.resetForTest();
    ZoneService.instance.resetForTest();
    BbiRuleEngine.instance.resetForTest();
  });

  test('1) holidays.json -> TransitDatabase uses valid cache, falls back on corrupt', () async {
    const syntheticHoliday = '2099-12-31';
    await writeCache('holidays.json', jsonEncode([syntheticHoliday]));
    TransitDatabase.instance.resetForTest();
    await TransitDatabase.instance.ensureLoaded();
    expect(TransitDatabase.instance.holidays.contains(syntheticHoliday), isTrue);

    // Invalid JSON -> fallback to bundled
    await writeCache('holidays.json', '{not valid json');
    TransitDatabase.instance.resetForTest();
    await TransitDatabase.instance.ensureLoaded();
    expect(TransitDatabase.instance.holidays.contains(syntheticHoliday), isFalse);

    // Valid JSON with missing required structure (object instead of list) -> fallback
    await writeCache('holidays.json', '{}');
    TransitDatabase.instance.resetForTest();
    await TransitDatabase.instance.ensureLoaded();
    expect(TransitDatabase.instance.holidays.contains(syntheticHoliday), isFalse);
  });

  test('2) elderly_concession_exclusions.json -> FareCalculator uses valid cache, falls back on corrupt', () async {
    await writeCache(
      'elderly_concession_exclusions.json',
      jsonEncode({
        'categories': {'synthetic': []},
        'patterns': ['^ZZZ\\d+'],
      }),
    );
    final testLeg = RouteLeg(
      mode: TransportMode.kmb,
      routeNo: 'ZZZ99',
      routeDisplay: 'ZZZ99',
      fromName: 'A',
      toName: 'B',
      stopsCount: 2,
      durationMin: 10,
      adultFare: 10.0,
      note: '',
    );
    await FareCalculator.loadConcessionExclusions();
    expect(FareCalculator.isElderlyConcessionExcluded(testLeg), isTrue);

    // Invalid JSON -> fallback to bundled
    await writeCache('elderly_concession_exclusions.json', '{bad json');
    await FareCalculator.loadConcessionExclusions();
    expect(FareCalculator.isElderlyConcessionExcluded(testLeg), isFalse);

    // Valid JSON missing required keys -> fallback
    await writeCache('elderly_concession_exclusions.json', '{}');
    await FareCalculator.loadConcessionExclusions();
    expect(FareCalculator.isElderlyConcessionExcluded(testLeg), isFalse);
  });

  test('3) mtr_first_last_train.json -> MtrStatusService uses valid cache, falls back on corrupt', () async {
    await writeCache(
      'mtr_first_last_train.json',
      jsonEncode({
        'lines': [
          {
            'code': 'ISL',
            'nameZh': '港島綫',
            'nameEn': 'Island Line',
            'keywordsZh': ['港島綫', '港島線'],
            'keywordsEn': ['island line'],
            'upWindow': {'directionZh': '上行', 'firstTrain': '06:00', 'lastTrain': '12:00'},
            'downWindow': {'directionZh': '下行', 'firstTrain': '06:00', 'lastTrain': '12:00'},
          }
        ],
      }),
    );
    MtrStatusService.resetForTest();
    await MtrStatusService.ensureLoaded();
    final earlyAfternoon = DateTime(2026, 11, 28, 15, 0);
    expect(
      MtrStatusService.isWithinServiceHours(
        MtrStatusService.lines.firstWhere((l) => l.code == 'ISL'),
        earlyAfternoon,
      ),
      isFalse,
    );

    // Invalid JSON -> fallback to bundled
    await writeCache('mtr_first_last_train.json', '{bad');
    MtrStatusService.resetForTest();
    await MtrStatusService.ensureLoaded();
    expect(
      MtrStatusService.isWithinServiceHours(
        MtrStatusService.lines.firstWhere((l) => l.code == 'ISL'),
        earlyAfternoon,
      ),
      isTrue,
    );

    // Valid JSON missing 'lines' -> fallback
    await writeCache('mtr_first_last_train.json', '{}');
    MtrStatusService.resetForTest();
    await MtrStatusService.ensureLoaded();
    expect(
      MtrStatusService.isWithinServiceHours(
        MtrStatusService.lines.firstWhere((l) => l.code == 'ISL'),
        earlyAfternoon,
      ),
      isTrue,
    );
  });

  test('4) hk_island_polygon.json -> ZoneService uses valid cache, falls back on corrupt', () async {
    // Small square around (22.40, 114.30) which is NOT on HK Island in bundled data
    await writeCache(
      'hk_island_polygon.json',
      jsonEncode({
        'polygon': [
          [22.39, 114.29],
          [22.39, 114.31],
          [22.41, 114.31],
          [22.41, 114.29],
        ],
      }),
    );
    ZoneService.instance.resetForTest();
    await ZoneService.instance.load();
    expect(ZoneService.instance.zoneOf(22.40, 114.30), equals('B'));

    // Invalid JSON -> fallback to bundled
    await writeCache('hk_island_polygon.json', '{bad');
    ZoneService.instance.resetForTest();
    await ZoneService.instance.load();
    expect(ZoneService.instance.zoneOf(22.40, 114.30), equals('A'));

    // Valid JSON missing 'polygon' -> fallback
    await writeCache('hk_island_polygon.json', '{}');
    ZoneService.instance.resetForTest();
    await ZoneService.instance.load();
    expect(ZoneService.instance.zoneOf(22.40, 114.30), equals('A'));
  });

  test('5) bbi_rules_config.json -> BbiRuleEngine uses valid cache, falls back on corrupt', () async {
    await writeCache(
      'bbi_rules_config.json',
      jsonEncode({
        'rules': {
          'lrtMtrFreeCap': {'value': 99.0},
        },
      }),
    );
    BbiRuleEngine.instance.resetForTest();
    await BbiRuleEngine.instance.ensureLoaded();
    expect(BbiRuleEngine.lrtMtrFreeCap, equals(99.0));

    // Invalid JSON -> fallback to bundled (5.4)
    await writeCache('bbi_rules_config.json', '{bad');
    BbiRuleEngine.instance.resetForTest();
    await BbiRuleEngine.instance.ensureLoaded();
    expect(BbiRuleEngine.lrtMtrFreeCap, equals(5.4));

    // Valid JSON missing 'rules' -> fallback (5.4)
    await writeCache('bbi_rules_config.json', '{}');
    BbiRuleEngine.instance.resetForTest();
    await BbiRuleEngine.instance.ensureLoaded();
    expect(BbiRuleEngine.lrtMtrFreeCap, equals(5.4));
  });
}
