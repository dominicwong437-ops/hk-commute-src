// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/transit_home_page.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/widgets/planner_search_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final db = TransitDatabase.instance;
  final fixedDep = DateTime.utc(2026, 12, 14, 12, 0);

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await db.ensureLoaded();
  });

  test('1: exact ID with wrong saved idx -> resolves to correct stop', () {
    final cen = db.stops[db.stopIdToIdx['CEN']!];
    final wrongIdx = cen.idx == 0 ? 1 : 0;
    final saved = TransitPlace(
      id: 'stop-CEN',
      nameZh: cen.nameZh,
      nameEn: cen.nameEn,
      lat: cen.lat,
      lng: cen.lng,
      category: PlaceCategory.mtr,
      subtitle: '',
      dbStopIdx: wrongIdx,
    );
    final resolved = PlannerInputPersistence.resolveAgainstDatabase(saved, db);
    expect(resolved, isNotNull);
    expect(resolved!.dbStopIdx, cen.idx);
    expect(resolved.id, 'stop-CEN');
  });

  test('2: alias hit (injected test map) -> resolves to new stop', () {
    final cen = db.stops[db.stopIdToIdx['CEN']!];
    const saved = TransitPlace(
      id: 'stop-OLD_CEN_ID',
      nameZh: '舊中環站',
      nameEn: 'Old Central',
      lat: 22.2819,
      lng: 114.1589,
      category: PlaceCategory.mtr,
      subtitle: '',
      dbStopIdx: 999999,
    );
    final resolved = PlannerInputPersistence.resolveAgainstDatabase(
      saved,
      db,
      aliasMap: const {'OLD_CEN_ID': 'CEN'},
    );
    expect(resolved, isNotNull);
    expect(resolved!.dbStopIdx, cen.idx);
    expect(resolved.category, PlaceCategory.mtr);
  });

  test('3: missing ID, same name within 50 m -> resolves to that stop', () {
    final s0 = db.stops[0];
    final saved = TransitPlace(
      id: 'MISSING_ID_WITHIN_50M',
      nameZh: s0.nameZh,
      nameEn: s0.nameEn,
      lat: s0.lat + 0.0001,
      lng: s0.lng,
      category: PlaceCategory.busStop,
      subtitle: '',
      dbStopIdx: 999999,
    );
    final resolved = PlannerInputPersistence.resolveAgainstDatabase(saved, db);
    expect(resolved, isNotNull);
    expect(resolved!.dbStopIdx, s0.idx);
    expect(resolved.id, 'stop-${s0.stopId}');
  });

  test('4: missing ID, same name far away -> unresolved, coordinates kept', () {
    final s0 = db.stops[0];
    final saved = TransitPlace(
      id: 'MISSING_ID_FAR',
      nameZh: s0.nameZh,
      nameEn: s0.nameEn,
      lat: 22.5000,
      lng: 114.0000,
      category: PlaceCategory.busStop,
      subtitle: '',
      dbStopIdx: 0,
    );
    final resolved = PlannerInputPersistence.resolveAgainstDatabase(saved, db);
    expect(resolved, isNotNull);
    expect(resolved!.category, PlaceCategory.landmark);
    expect(resolved.dbStopIdx, isNull);
    expect(resolved.lat, 22.5000);
    expect(resolved.lng, 114.0000);
  });

  test('5: missing ID, idx out of range -> RoutePlanner throws no exception', () async {
    final dest = db.getStopPlaceById('CEN')!;
    final saved = TransitPlace(
      id: 'NONEXISTENT_OOB',
      nameZh: '不存在站',
      nameEn: 'Nonexistent',
      lat: 22.3193,
      lng: 114.1694,
      category: PlaceCategory.busStop,
      subtitle: '',
      dbStopIdx: db.stops.length + 50,
    );
    final routes = await RoutePlanner.planRoutes(
      saved,
      dest,
      departureTimeHk: fixedDep,
      fetchLiveEta: false,
    );
    expect(routes, isA<List<RouteOption>>());
  });

  test('6: missing ID, idx points to different stop -> wrong stop not forced', () async {
    final dest = db.getStopPlaceById('CEN')!;
    final wrongStop = db.stops[10];
    const saved = TransitPlace(
      id: 'NONEXISTENT_WRONG_IDX',
      nameZh: '完全不同站名',
      nameEn: 'Different',
      lat: 22.3193,
      lng: 114.1694,
      category: PlaceCategory.busStop,
      subtitle: '',
      dbStopIdx: 10,
    );
    final resolved = PlannerInputPersistence.resolveAgainstDatabase(saved, db)!;
    expect(resolved.dbStopIdx, isNull);
    final routes = await RoutePlanner.planRoutes(
      resolved,
      dest,
      departureTimeHk: fixedDep,
      fetchLiveEta: false,
    );
    for (final opt in routes) {
      for (final leg in opt.legs) {
        expect(leg.stopId, isNot(wrongStop.stopId));
      }
    }
  });

  testWidgets('7: TransitHomePage favourites and recent trips tap calls resolver',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    AppPrefs.instance.resetForTesting();
    PlannerInputPersistence.instance.resetForTesting();
    await tester.runAsync(() async {
      await db.ensureLoaded();
      await AppPrefs.instance.ensureLoaded();
      await PlannerInputPersistence.instance.preload();
    });

    final cen = db.stops[db.stopIdToIdx['CEN']!];
    final sht = db.stops[db.stopIdToIdx['SHT']!];
    var wrongIdx = 0;
    while (wrongIdx == cen.idx || wrongIdx == sht.idx) {
      wrongIdx++;
    }
    expect(wrongIdx, isNot(cen.idx));
    expect(wrongIdx, isNot(sht.idx));
    final staleCen = TransitPlace(
      id: 'stop-CEN',
      nameZh: '自訂中環',
      nameEn: cen.nameEn,
      lat: cen.lat,
      lng: cen.lng,
      category: PlaceCategory.mtr,
      subtitle: '',
      dbStopIdx: wrongIdx,
    );
    final staleSht = TransitPlace(
      id: 'stop-SHT',
      nameZh: sht.nameZh,
      nameEn: sht.nameEn,
      lat: sht.lat,
      lng: sht.lng,
      category: PlaceCategory.mtr,
      subtitle: '',
      dbStopIdx: wrongIdx,
    );
    await tester.runAsync(() async {
      await AppPrefs.instance.toggleFavoritePlace(staleCen);
      await AppPrefs.instance.recordRecentTrip(staleCen, staleSht);
    });

    await tester.pumpWidget(
      const MaterialApp(home: TransitHomePage()),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    final cardFinder = find.byType(PlannerSearchCard);
    expect(cardFinder, findsOneWidget);

    // Tap favourite chip -> _applyFavoritePlace resolves staleCen to cen.idx
    final favChip = find.text('★ 自訂中環');
    expect(favChip, findsOneWidget);
    await tester.ensureVisible(favChip);
    await tester.tap(favChip);
    await tester.pump();

    final ctrlAfterFav = tester.widget<PlannerSearchCard>(cardFinder).controller;
    expect(ctrlAfterFav.dest?.dbStopIdx, cen.idx);
    expect(ctrlAfterFav.dest?.nameZh, '自訂中環');

    // Tap recent trip chip -> resolves staleCen and staleSht to cen.idx and sht.idx
    final recChip = find.text('自訂中環 → ${sht.nameZh}');
    expect(recChip, findsOneWidget);
    await tester.ensureVisible(recChip);
    await tester.tap(recChip);
    await tester.pump();

    final ctrlAfterRec = tester.widget<PlannerSearchCard>(cardFinder).controller;
    expect(ctrlAfterRec.origin?.dbStopIdx, cen.idx);
    expect(ctrlAfterRec.dest?.dbStopIdx, sht.idx);

    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('8: PlannerController restore then save keeps unresolved place (not SHT/CEN)',
      () async {
    const initialJson =
        '{"schemaVersion":1,"useCurrentLocation":false,'
        '"origin":{"id":"stop-DELETED_STOP_XYZ","zh":"已刪除巴士站","en":"Deleted Bus Stop","lat":22.35,"lng":114.12,"cat":1,"sub":"","idx":999999},'
        '"dest":{"id":"stop-CEN","zh":"中環","en":"Central","lat":22.2819,"lng":114.1589,"cat":0,"sub":"","idx":0},'
        '"departureMode":"now","paymentMethod":"octopus","passengerType":"adult",'
        '"searchRadiusMeters":400.0,"enabledModes":["mtr","bus"],"sortBy":"fastest"}';
    SharedPreferences.setMockInitialValues({
      PlannerInputPersistence.storageKey: initialJson,
    });
    PlannerInputPersistence.instance.resetForTesting();
    await PlannerInputPersistence.instance.preload();
    final ctrl = PlannerController();
    await ctrl.initDatabase(databaseLoader: () => db.ensureLoaded());
    expect(ctrl.origin?.id, 'stop-DELETED_STOP_XYZ');
    expect(ctrl.origin?.category, PlaceCategory.landmark);
    expect(ctrl.origin?.dbStopIdx, isNull);
    expect(ctrl.origin?.lat, 22.35);
    expect(ctrl.origin?.lng, 114.12);

    // Trigger a save via sortBy change and flush
    ctrl.setSortBy('cheapest');
    await ctrl.flushPersistedInputs();

    final sp = await SharedPreferences.getInstance();
    final savedRaw = sp.getString(PlannerInputPersistence.storageKey)!;
    expect(savedRaw, isNot(equals(initialJson)));
    expect(savedRaw, contains('"sortBy":"cheapest"'));
    expect(savedRaw, contains('stop-DELETED_STOP_XYZ'));
    expect(savedRaw, contains('22.35'));
    expect(savedRaw, isNot(contains('"id":"stop-SHT"')));
    ctrl.dispose();
  });

  test('9: never-stop-backed landmark does NOT get 50 m name fallback', () {
    final s0 = db.stops[0]; // real stop within ~5 m of landmark coordinates
    final landmarkLat = s0.lat + 0.00004;
    final landmarkLng = s0.lng + 0.00004;
    final landmark = TransitPlace(
      id: 'place-custom-123',
      nameZh: s0.nameZh,
      nameEn: s0.nameEn,
      lat: landmarkLat,
      lng: landmarkLng,
      category: PlaceCategory.landmark,
      subtitle: '地標',
      dbStopIdx: null,
    );
    final resolved =
        PlannerInputPersistence.resolveAgainstDatabase(landmark, db);
    expect(resolved, isNotNull);
    expect(resolved!.id, 'place-custom-123');
    expect(resolved.category, PlaceCategory.landmark);
    expect(resolved.dbStopIdx, isNull);
    expect(resolved.lat, landmarkLat);
    expect(resolved.lng, landmarkLng);
  });

  test('10: landmark with dbStopIdx != null (e.g. lm-test-1) clears dbStopIdx without 50m fallback',
      () {
    final s0 = db.stops[0]; // real stop ~6 m from landmark coordinates
    final wrongIdx = s0.idx == 0 ? 1 : 0;
    final landmarkLat = s0.lat + 0.00004;
    final landmarkLng = s0.lng + 0.00004;
    final mergedLandmark = TransitPlace(
      id: 'lm-test-1',
      nameZh: s0.nameZh,
      nameEn: s0.nameEn,
      lat: landmarkLat,
      lng: landmarkLng,
      category: PlaceCategory.landmark,
      subtitle: '香港地標',
      dbStopIdx: wrongIdx,
    );
    final resolved =
        PlannerInputPersistence.resolveAgainstDatabase(mergedLandmark, db);
    expect(resolved, isNotNull);
    expect(resolved!.id, 'lm-test-1');
    expect(resolved.category, PlaceCategory.landmark);
    expect(resolved.lat, landmarkLat);
    expect(resolved.lng, landmarkLng);
    expect(resolved.dbStopIdx, isNull);
  });
}
