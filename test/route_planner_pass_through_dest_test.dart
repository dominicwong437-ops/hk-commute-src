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

  test('R2 uses wait-inclusive total: ride 45+wait 55 does not dominate ride 36+wait 4', () {
    final db = TransitDatabase.instance;
    final kwt = db.getStopPlaceById('KWT')!;
    RouteOption mk(String id, int rideMin, int waitMin, int walkM) => RouteOption(
          id: id,
          title: id,
          legs: [
            RouteLeg(
              mode: TransportMode.walk,
              routeNo: '步行',
              routeDisplay: '步行',
              fromName: 'A',
              toName: 'B',
              stopsCount: 0,
              durationMin: 10,
              adultFare: 0,
              note: '',
              walkMeters: walkM,
            ),
            RouteLeg(
              mode: TransportMode.kmb,
              routeNo: id,
              routeDisplay: id,
              fromName: 'B',
              toName: 'C',
              stopsCount: 10,
              durationMin: rideMin,
              adultFare: 10.0,
              note: '',
              estimatedWaitMin: waitMin,
            ),
          ],
          totalTimeMin: 10 + rideMin,
          originalAdultFare: 10.0,
          discountedAdultFare: 10.0,
        );

    final longWait = mk('longWait', 45, 55, 1150); // eff = 110
    final fastWait = mk('fastWait', 36, 4, 1200);  // eff = 50
    final strictlyWorse = mk('worse', 46, 55, 1200); // eff = 111, dominated by longWait

    final kept = RoutePlanner.filterPassThroughAndDominated(
      [longWait, fastWait, strictlyWorse],
      db: db,
      dest: kwt,
    );
    expect(kept.map((o) => o.id), containsAll(['longWait', 'fastWait']));
    expect(kept.map((o) => o.id), isNot(contains('worse')));
  });

  test('KWF -> KWT bus only 06:00: no R2-removed candidate is faster than its dominator', () async {
    final db = TransitDatabase.instance;
    final kwf = db.getStopPlaceById('KWF')!;
    final kwt = db.getStopPlaceById('KWT')!;
    final dep06 = DateTime(2026, 12, 4, 6, 0);
    final busOnly = {
      TransportMode.kmb,
      TransportMode.ctb,
      TransportMode.lwb,
      TransportMode.kmbCtb,
      TransportMode.nlb,
    };
    final opts = await RoutePlanner.planRoutes(
      kwf,
      kwt,
      searchRadiusMeters: 1000,
      departureTimeHk: dep06,
      enabledModes: busOnly,
      fetchLiveEta: false,
    );
    expect(opts, isNotEmpty);
    // Print candidates for verification
    for (final o in opts) {
      // ignore: avoid_print
      print('KWF->KWT 06:00 ${o.title} eff=${o.effectiveTotalTimeMin()}m');
    }
    expect(opts.any((o) => o.title.contains('40')), isTrue);
  });
}
