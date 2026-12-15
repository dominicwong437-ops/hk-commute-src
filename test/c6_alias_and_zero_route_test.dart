import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/local_place_index.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/stop_merger.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void main() {
  late TransitDatabase db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    db = TransitDatabase.instance;
    await db.ensureLoaded();
    await LocalPlaceIndex.instance.ensureLoaded();
  });

  test('C-6: alias-first resolves stop-LR030 to LR30 even when LR030 exists', () {
    final lr030 = db.stops.firstWhere((s) => s.stopId == 'LR030');
    final lr30 = db.stops.firstWhere((s) => s.stopId == 'LR30');
    final saved = TransitPlace(
      id: 'stop-LR030',
      nameZh: '我的龍門',
      nameEn: 'My Lung Mun',
      lat: lr030.lat,
      lng: lr030.lng,
      category: PlaceCategory.mtr,
      subtitle: '',
      dbStopIdx: lr030.idx,
    );

    final resolved = PlannerInputPersistence.resolveAgainstDatabase(
      saved,
      db,
      aliasMap: const {'LR030': 'LR30'},
    )!;

    expect(resolved.id, 'stop-LR30');
    expect(resolved.dbStopIdx, lr30.idx);
    expect(resolved.nameZh, '我的龍門');
  });

  test('C-6: missing alias target falls through to exact ID', () {
    final lr030 = db.stops.firstWhere((s) => s.stopId == 'LR030');
    final saved = TransitPlace(
      id: 'stop-LR030',
      nameZh: lr030.nameZh,
      nameEn: lr030.nameEn,
      lat: lr030.lat,
      lng: lr030.lng,
      category: PlaceCategory.mtr,
      subtitle: '',
      dbStopIdx: lr030.idx,
    );

    final resolved = PlannerInputPersistence.resolveAgainstDatabase(
      saved,
      db,
      aliasMap: const {'LR030': 'DOES_NOT_EXIST'},
    )!;

    expect(resolved.dbStopIdx, lr030.idx);
  });

  test('C-6: alias resolution is one-hop only (no chaining)', () {
    final lr030 = db.stops.firstWhere((s) => s.stopId == 'LR030');
    final lr040 = db.stops.firstWhere((s) => s.stopId == 'LR040');
    final saved = TransitPlace(
      id: 'stop-LR030',
      nameZh: lr030.nameZh,
      nameEn: lr030.nameEn,
      lat: lr030.lat,
      lng: lr030.lng,
      category: PlaceCategory.mtr,
      subtitle: '',
      dbStopIdx: lr030.idx,
    );

    final resolved = PlannerInputPersistence.resolveAgainstDatabase(
      saved,
      db,
      aliasMap: const {'LR030': 'LR040', 'LR040': 'LR40'},
    )!;

    expect(resolved.dbStopIdx, lr040.idx);
  });

  test('C-6: findNearbyStops hides 0-route stops while getStopPlaceById keeps them', () {
    final lr030 = db.stops.firstWhere((s) => s.stopId == 'LR030');
    final lr30 = db.stops.firstWhere((s) => s.stopId == 'LR30');

    expect(db.hasRoutes(lr030.idx), isFalse);
    expect(db.hasRoutes(lr30.idx), isTrue);
    expect(db.getStopPlaceById('LR030')?.dbStopIdx, lr030.idx);

    final nearby = db.findNearbyStops(lr030.lat, lr030.lng, 50);
    final nearbyIds = nearby.map((e) => db.stops[e.$1].stopId).toList();
    expect(nearbyIds, contains('LR30'));
    expect(nearbyIds, isNot(contains('LR030')));
  });

  test('C-6b (4a-map): StopMerger.buildClusters hides 0-route LR030 and keeps LR30', () {
    final lr030 = db.stops.firstWhere((s) => s.stopId == 'LR030');
    final found = db.findStopsAndRoutesInRadius(lr030.lat, lr030.lng, 100);
    final clusters = StopMerger.buildClusters(found.nearbyStops, maxClusters: null);
    final clusterStopIds = clusters.expand((c) => c.stops.map((s) => s.stopId)).toList();

    expect(clusterStopIds, contains('LR30'));
    expect(clusterStopIds, isNot(contains('LR030')));
  });

  test('C-6b (4a-search): LocalPlaceIndex.search hides 0-route LR030 and keeps LR30', () {
    final results = LocalPlaceIndex.instance.search('龍門', maxResults: 50);
    final ids = results.map((p) => p.id).toList();

    expect(ids, contains('stop_LR30'));
    expect(ids, isNot(contains('stop_LR030')));
  });

  test('C-6b (4a-planner): RoutePlanner boards at LR30, not 0-route LR030', () async {
    final lr030 = db.stops.firstWhere((s) => s.stopId == 'LR030');
    final lr295 = db.stops.firstWhere((s) => s.stopId == 'LR295');
    final origin = TransitPlace(
      id: 'stop-LR030',
      nameZh: lr030.nameZh,
      nameEn: lr030.nameEn,
      lat: lr030.lat,
      lng: lr030.lng,
      category: PlaceCategory.mtr,
      subtitle: '',
      dbStopIdx: lr030.idx,
    );
    final dest = TransitPlace(
      id: 'stop-LR295',
      nameZh: lr295.nameZh,
      nameEn: lr295.nameEn,
      lat: lr295.lat,
      lng: lr295.lng,
      category: PlaceCategory.mtr,
      subtitle: '',
      dbStopIdx: lr295.idx,
    );

    final routes = await RoutePlanner.planRoutes(
      origin,
      dest,
      departureTimeHk: DateTime.utc(2026, 12, 14, 12, 0),
      fetchLiveEta: false,
    );

    expect(routes, isNotEmpty);
    final boardIds = routes
        .expand((r) => r.legs)
        .where((l) => l.mode != TransportMode.walk && l.stopIdx != null)
        .map((l) => db.stops[l.stopIdx!].stopId)
        .toList();
    expect(boardIds, contains('LR30'));
    expect(boardIds, isNot(contains('LR030')));
  });

  test('C-6b (4b): every MTR, ferry (256/512) and tram (1024) stop has routes', () {
    const aliases = PlannerInputPersistence.defaultStopIdAliases;
    for (final s in db.stops) {
      if ((s.mask & (4 | 256 | 512 | 1024)) != 0) {
        if ((s.mask & (256 | 512)) != 0 && aliases.containsKey(s.stopId)) {
          final targetId = aliases[s.stopId]!;
          final targetIdx = db.stopIdToIdx[targetId];
          expect(targetIdx, isNotNull, reason: 'Missing alias target $targetId for ${s.stopId}');
          expect(db.hasRoutes(targetIdx!), isTrue, reason: 'Alias target $targetId has 0 routes');
          continue;
        }
        expect(
          db.hasRoutes(s.idx),
          isTrue,
          reason: '${s.stopId} (${s.nameZh}, mask=${s.mask}) unexpectedly has 0 routes',
        );
      }
    }
  });

  test('C-6b (4c): getStopPlaceById(LR030) still returns the 0-route stop', () {
    final lr030 = db.stops.firstWhere((s) => s.stopId == 'LR030');
    final place = db.getStopPlaceById('LR030');
    expect(place, isNotNull);
    expect(place!.dbStopIdx, lr030.idx);
  });
}
