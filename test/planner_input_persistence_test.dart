import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlannerInputPersistence.instance.resetForTesting();
  });

  test('Save/restore round trip for every persisted planner input field',
      () async {
    final now = DateTime(2026, 11, 28, 12, 0);
    final futureDep = DateTime(2026, 11, 29, 8, 30);
    const origin = TransitPlace(
      id: 'place_origin',
      nameZh: '太古城中心',
      nameEn: 'Cityplaza',
      lat: 22.2859,
      lng: 114.2176,
      category: PlaceCategory.landmark,
      subtitle: '港島東',
    );
    const dest = TransitPlace(
      id: 'place_dest',
      nameZh: '香港國際機場',
      nameEn: 'HKIA',
      lat: 22.3080,
      lng: 113.9185,
      category: PlaceCategory.landmark,
      subtitle: '大嶼山',
    );

    final ctrl1 = PlannerController();
    ctrl1.setOrigin(origin);
    ctrl1.setDest(dest);
    ctrl1.setCustomDeparture(futureDep);
    ctrl1.setPaymentMethod(PaymentMethod.ePayment);
    ctrl1.setPassengerType(PassengerType.elderly);
    ctrl1.setSearchRadius(750);
    ctrl1.toggleBusModes(false);
    ctrl1.setSortBy('cheapest');
    await ctrl1.flushPersistedInputs();
    ctrl1.dispose();

    // Simulate app restart: clear in-memory cache and preload before build.
    PlannerInputPersistence.instance.resetForTesting();
    final loaded = await PlannerInputPersistence.instance.preload(nowHk: now);
    expect(loaded, isNotNull);

    final ctrl2 = PlannerController();
    expect(ctrl2.origin?.id, origin.id);
    expect(ctrl2.origin?.nameZh, origin.nameZh);
    expect(ctrl2.origin?.lat, closeTo(origin.lat, 1e-6));
    expect(ctrl2.origin?.lng, closeTo(origin.lng, 1e-6));
    expect(ctrl2.origin?.category, PlaceCategory.landmark);
    expect(ctrl2.dest?.id, dest.id);
    expect(ctrl2.dest?.nameZh, dest.nameZh);
    expect(ctrl2.useCurrentLocationFlag, isFalse);
    expect(ctrl2.customDepartureHk, futureDep);
    expect(ctrl2.paymentMethod, PaymentMethod.ePayment);
    expect(ctrl2.passengerType, PassengerType.elderly);
    expect(ctrl2.searchRadiusMeters, 750);
    expect(ctrl2.busModesEnabled, isFalse);
    expect(ctrl2.mtrModesEnabled, isTrue);
    expect(ctrl2.sortBy, 'cheapest');
    // Search results must NOT be persisted or auto-run.
    expect(ctrl2.hasSearched, isFalse);
    expect(ctrl2.routes, isEmpty);
    ctrl2.dispose();
  });

  test('Corrupt JSON and unknown schemaVersion fall back to defaults',
      () async {
    SharedPreferences.setMockInitialValues({
      PlannerInputPersistence.storageKey: '{not valid json!!!',
    });
    PlannerInputPersistence.instance.resetForTesting();
    final corrupt = await PlannerInputPersistence.instance.preload();
    expect(corrupt, isNull);

    final ctrlCorrupt = PlannerController();
    expect(ctrlCorrupt.paymentMethod, PaymentMethod.octopus);
    expect(ctrlCorrupt.passengerType, PassengerType.adult);
    expect(ctrlCorrupt.searchRadiusMeters, 400);
    expect(ctrlCorrupt.sortBy, 'less_walk');
    ctrlCorrupt.dispose();

    // Unknown schemaVersion -> null -> defaults
    SharedPreferences.setMockInitialValues({
      PlannerInputPersistence.storageKey: jsonEncode({
        'schemaVersion': 999,
        'paymentMethod': 'cash',
      }),
    });
    PlannerInputPersistence.instance.resetForTesting();
    final unknownVer = await PlannerInputPersistence.instance.preload();
    expect(unknownVer, isNull);
  });

  test('Past custom departure time resets to now; future custom time restored',
      () async {
    final now = DateTime(2026, 11, 28, 12, 0);
    final past = DateTime(2026, 11, 28, 11, 0);
    final future = DateTime(2026, 11, 28, 15, 30);

    await PlannerInputPersistence.instance.saveNow(
      PlannerInputsSnapshot(
        useCurrentLocation: false,
        origin: null,
        dest: null,
        customDepartureHk: past,
        paymentMethod: PaymentMethod.octopus,
        passengerType: PassengerType.adult,
        searchRadiusMeters: 400,
        enabledModes: Set<TransportMode>.from(kDefaultEnabledTransitModes),
        sortBy: 'less_walk',
      ),
    );
    PlannerInputPersistence.instance.resetForTesting();
    final pastLoaded =
        await PlannerInputPersistence.instance.preload(nowHk: now);
    expect(pastLoaded, isNotNull);
    expect(pastLoaded!.customDepartureHk, isNull);

    await PlannerInputPersistence.instance.saveNow(
      PlannerInputsSnapshot(
        useCurrentLocation: false,
        origin: null,
        dest: null,
        customDepartureHk: future,
        paymentMethod: PaymentMethod.octopus,
        passengerType: PassengerType.adult,
        searchRadiusMeters: 400,
        enabledModes: Set<TransportMode>.from(kDefaultEnabledTransitModes),
        sortBy: 'less_walk',
      ),
    );
    PlannerInputPersistence.instance.resetForTesting();
    final futureLoaded =
        await PlannerInputPersistence.instance.preload(nowHk: now);
    expect(futureLoaded, isNotNull);
    expect(futureLoaded!.customDepartureHk, future);
  });

  test('useCurrentLocation stored as flag without persisting old GPS coords',
      () async {
    const gpsOrigin = TransitPlace(
      id: 'GPS_CURRENT',
      nameZh: '現在位置',
      nameEn: 'Current Location',
      lat: 22.3999,
      lng: 114.1999,
      category: PlaceCategory.landmark,
      subtitle: 'GPS',
      isGps: true,
    );
    final ctrl = PlannerController();
    ctrl.setOrigin(gpsOrigin);
    await ctrl.flushPersistedInputs();
    ctrl.dispose();

    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(PlannerInputPersistence.storageKey)!;
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    expect(decoded['useCurrentLocation'], isTrue);
    expect(decoded['origin'], isNull);

    PlannerInputPersistence.instance.resetForTesting();
    final loaded = await PlannerInputPersistence.instance.preload();
    expect(loaded, isNotNull);
    expect(loaded!.useCurrentLocation, isTrue);
    expect(loaded.origin, isNull);

    final ctrl2 = PlannerController();
    expect(ctrl2.useCurrentLocationFlag, isTrue);
    expect(ctrl2.origin, isNull);
    ctrl2.dispose();
  });

  test('Unresolvable saved stop becomes landmark with coordinates kept',
      () async {
    final db = TransitDatabase.instance;
    await db.ensureLoaded();
    const missingStop = TransitPlace(
      id: 'NON_EXISTENT_STOP_99999',
      nameZh: '已刪除車站',
      nameEn: 'Removed Stop',
      lat: 22.3,
      lng: 114.1,
      category: PlaceCategory.busStop,
      subtitle: '巴士站',
      dbStopIdx: 999999,
    );
    final resolved =
        PlannerInputPersistence.resolveAgainstDatabase(missingStop, db);
    expect(resolved, isNotNull);
    expect(resolved!.category, PlaceCategory.landmark);
    expect(resolved.dbStopIdx, isNull);
    expect(resolved.id, missingStop.id);
    expect(resolved.nameZh, missingStop.nameZh);
    expect(resolved.nameEn, missingStop.nameEn);
    expect(resolved.lat, missingStop.lat);
    expect(resolved.lng, missingStop.lng);
  });

  test('12 filter combinations (walking range + transport modes) round trip',
      () async {
    final combos = <(double, Set<TransportMode>, String)>[
      (150, Set.from(kDefaultEnabledTransitModes), 'less_walk'),
      (250, {TransportMode.mtr}, 'fastest'),
      (300, Set.from(kBusTransportModes), 'cheapest'),
      (400, {TransportMode.gmb}, 'transfers'),
      (500, {TransportMode.tram}, 'less_walk'),
      (600, Set.from(kFerryTransportModes), 'cheapest'),
      (700, {...kBusTransportModes, TransportMode.mtr}, 'fastest'),
      (800, {...kMtrTransportModes, TransportMode.gmb}, 'transfers'),
      (900, {...kFerryTransportModes, TransportMode.tram}, 'less_walk'),
      (1000, {TransportMode.mtr, TransportMode.lrt}, 'fastest'),
      (350, <TransportMode>{}, 'cheapest'),
      (
        650,
        {...kBusTransportModes, ...kFerryTransportModes, TransportMode.gmb},
        'transfers'
      ),
    ];
    expect(combos.length, 12);

    for (final (radius, modes, sortKey) in combos) {
      await PlannerInputPersistence.instance.saveNow(
        PlannerInputsSnapshot(
          useCurrentLocation: false,
          origin: null,
          dest: null,
          customDepartureHk: null,
          paymentMethod: PaymentMethod.octopus,
          passengerType: PassengerType.adult,
          searchRadiusMeters: radius,
          enabledModes: modes,
          sortBy: sortKey,
        ),
      );
      PlannerInputPersistence.instance.resetForTesting();
      final loaded = await PlannerInputPersistence.instance.preload();
      expect(loaded, isNotNull);
      expect(loaded!.searchRadiusMeters, radius);
      expect(loaded.enabledModes, modes);
      expect(loaded.sortBy, sortKey);
    }
  });
}
