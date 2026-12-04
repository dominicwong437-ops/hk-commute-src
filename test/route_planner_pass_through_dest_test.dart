import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    await TransitDatabase.instance.ensureLoaded();
    await ZoneService.instance.load();
  });

  final dep = DateTime(2026, 12, 4, 10, 11);
  const origin = TransitPlace(
    id: 'gps430',
    nameZh: '屯門GPS',
    nameEn: 'gps',
    category: PlaceCategory.landmark,
    subtitle: '',
    lat: 22.398716,
    lng: 113.971691,
  );

  for (final radius in [700.0, 1000.0]) {
    test('MTR-only to 中環站 drops 上環 pass-through route (r=$radius)', () async {
      final cen = TransitDatabase.instance.getStopPlaceById('CEN')!;
      final opts = await RoutePlanner.planRoutes(
        origin,
        cen,
        searchRadiusMeters: radius,
        departureTimeHk: dep,
        enabledModes: {TransportMode.mtr},
        fetchLiveEta: false,
      );
      expect(opts.length, 1);
      expect(opts.first.transfers, 1);
      expect(opts.first.totalTimeMin, inInclusiveRange(60, 64));
      expect(
        opts.any((o) => o.legs.any((l) => l.toName.contains('上環'))),
        isFalse,
      );
    });
  }

  test('routes not touching destination station group are unaffected', () async {
    final db = TransitDatabase.instance;
    final kwf = db.getStopPlaceById('KWF')!;
    final kwt = db.getStopPlaceById('KWT')!;
    final mtr = await RoutePlanner.planRoutes(
      kwf,
      kwt,
      searchRadiusMeters: 700,
      departureTimeHk: dep,
      enabledModes: {TransportMode.mtr},
      fetchLiveEta: false,
    );
    expect(mtr, isNotEmpty);
    final bus = await RoutePlanner.planRoutes(
      origin,
      db.getStopPlaceById('CEN')!,
      searchRadiusMeters: 700,
      departureTimeHk: dep,
      enabledModes: {TransportMode.kmb, TransportMode.ctb},
      fetchLiveEta: false,
    );
    expect(bus, isNotEmpty);
    expect(bus.every((o) => o.legs.every((l) => l.mode != TransportMode.mtr)),
        isTrue);
  });
}
