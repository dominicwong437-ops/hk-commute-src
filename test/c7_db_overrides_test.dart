import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/local_place_index.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void main() {
  late TransitDatabase db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    db = TransitDatabase.instance;
    await db.ensureLoaded();
    await LocalPlaceIndex.instance.ensureLoaded();
  });

  test('C-7a: every defaultStopIdAliases target exists, has >=1 route, and key != target', () {
    const aliases = PlannerInputPersistence.defaultStopIdAliases;
    expect(aliases.length, 347);
    for (final entry in aliases.entries) {
      expect(entry.key, isNot(equals(entry.value)));
      expect(entry.key.startsWith('stop-'), isFalse);
      final keyIdx = db.stopIdToIdx[entry.key];
      expect(keyIdx, isNotNull, reason: 'Missing alias key ${entry.key}');
      expect(
        db.hasRoutes(keyIdx!),
        isFalse,
        reason: 'Alias key ${entry.key} still has routes',
      );
      final targetIdx = db.stopIdToIdx[entry.value];
      expect(targetIdx, isNotNull, reason: 'Missing alias target ${entry.value}');
      expect(
        db.hasRoutes(targetIdx!),
        isTrue,
        reason: 'Alias target ${entry.value} has 0 routes',
      );
    }
  });

  test('C-7b: LRT coords updated for LR430, LR455, LR1', () {
    final lr430 = db.stops[db.stopIdToIdx['LR430']!];
    expect(lr430.lat, closeTo(22.448321, 1e-6));
    expect(lr430.lng, closeTo(114.004743, 1e-6));

    final lr455 = db.stops[db.stopIdToIdx['LR455']!];
    expect(lr455.lat, closeTo(22.456832, 1e-6));
    expect(lr455.lng, closeTo(114.005776, 1e-6));

    final lr1 = db.stops[db.stopIdToIdx['LR1']!];
    expect(lr1.lat, closeTo(22.373026, 1e-6));
    expect(lr1.lng, closeTo(113.966122, 1e-6));
  });

  test('C-7b: NLB_152 coords updated to TD coords', () {
    final nlb152 = db.stops[db.stopIdToIdx['NLB_152']!];
    expect(nlb152.lat, closeTo(22.501407, 1e-6));
    expect(nlb152.lng, closeTo(113.945805, 1e-6));
  });

  test('C-7b: KMB A7C1A969F48B62C0 and TRAM_99104 English names fixed', () {
    final kmb = db.stops[db.stopIdToIdx['A7C1A969F48B62C0']!];
    expect(kmb.nameEn, 'NORTH DISTRICT SPORTS GROUND');

    final tram = db.stops[db.stopIdToIdx['TRAM_99104']!];
    expect(tram.nameEn, 'Holy Cross Path (West bound)');
  });

  test('C-7b: R33 and R42 routes have opCode 3 (LWB)', () {
    final r33 = db.routes.where((r) => r.routeNo == 'R33').toList();
    final r42 = db.routes.where((r) => r.routeNo == 'R42').toList();
    expect(r33.length, 4);
    expect(r42.length, 2);
    for (final r in [...r33, ...r42]) {
      expect(r.opCode, 3);
    }
  });

  test('C-7b: defaultStopIdAliases resolves LR030->LR30, 101101->FERRY_101101, 5->NLB_5', () {
    final lr30Idx = db.stopIdToIdx['LR30']!;
    final ferryIdx = db.stopIdToIdx['FERRY_101101']!;
    final nlb5Idx = db.stopIdToIdx['NLB_5']!;

    final resLr = PlannerInputPersistence.resolveAgainstDatabase(
      const TransitPlace(
        id: 'stop-LR030',
        nameZh: '龍門',
        nameEn: 'Lung Mun',
        lat: 22.385,
        lng: 113.965,
        category: PlaceCategory.mtr,
        subtitle: '',
      ),
      db,
    )!;
    expect(resLr.dbStopIdx, lr30Idx);

    final resFerry = PlannerInputPersistence.resolveAgainstDatabase(
      const TransitPlace(
        id: 'stop-101101',
        nameZh: '長洲',
        nameEn: 'Cheung Chau',
        lat: 22.209,
        lng: 114.027,
        category: PlaceCategory.busStop,
        subtitle: '',
      ),
      db,
    )!;
    expect(resFerry.dbStopIdx, ferryIdx);

    final resNlb = PlannerInputPersistence.resolveAgainstDatabase(
      const TransitPlace(
        id: 'stop-5',
        nameZh: '銀景中心',
        nameEn: 'Ngan King Centre',
        lat: 22.265,
        lng: 113.997,
        category: PlaceCategory.busStop,
        subtitle: '',
      ),
      db,
    )!;
    expect(resNlb.dbStopIdx, nlb5Idx);
  });

  test('C-7b: nearby/search hides merged-away stops (LR030, 101101, 5)', () {
    for (final oldId in const ['LR030', '101101', '5']) {
      final idx = db.stopIdToIdx[oldId]!;
      expect(db.hasRoutes(idx), isFalse, reason: '$oldId should have 0 routes');
      final s = db.stops[idx];
      final nearby = db.findNearbyStops(s.lat, s.lng, 50).map((e) => db.stops[e.$1].stopId);
      expect(nearby, isNot(contains(oldId)));
    }
    final searchIds = LocalPlaceIndex.instance.search('銀景中心', maxResults: 30).map((p) => p.id);
    expect(searchIds, contains('stop_NLB_5'));
    expect(searchIds, isNot(contains('stop_5')));
  });
}
