import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    await TransitDatabase.instance.ensureLoaded();
  });

  tearDown(() async {
    await AppPrefs.instance.setWalkSpeedKmh(AppPrefs.kDefaultWalkSpeedKmh);
  });

  test('in-station MTR interchange walkMin scales with walkSpeedKmh while vehicle wait does not',
      () async {
    final db = TransitDatabase.instance;
    final originStop = db.getStopPlaceById('CHW')!; // Chai Wan (ISL)
    final destStop = db.getStopPlaceById('KTL') ?? db.getStopPlaceById('DIH')!; // Diamond Hill (KTL/TML) -> CEN/ADM/KOT interchange
    final dep = DateTime(2026, 12, 7, 10, 0);

    Future<RouteOption> planAt(double kmh) async {
      await AppPrefs.instance.setWalkSpeedKmh(kmh);
      final opts = await RoutePlanner.planRoutes(
        originStop,
        destStop,
        departureTimeHk: dep,
        enabledModes: const {TransportMode.mtr},
      );
      return opts.firstWhere(
        (o) => o.legs.any((l) => l.mode == TransportMode.walk && l.isTransferLeg),
      );
    }

    final slow = await planAt(3.0);
    final def = await planAt(4.1);
    final fast = await planAt(6.0);

    RouteLeg xferOf(RouteOption o) =>
        o.legs.firstWhere((l) => l.mode == TransportMode.walk && l.isTransferLeg);

    final slowXfer = xferOf(slow);
    final defXfer = xferOf(def);
    final fastXfer = xferOf(fast);

    // ignore: avoid_print
    print(
      'INTERCHANGE_REPRO CHW->TSW: '
      '3.0km/h(walk=${slowXfer.walkMin}, wait=${slowXfer.estimatedWaitMin}, dur=${slowXfer.durationMin}, total=${slow.totalTimeMin}) | '
      '4.1km/h(walk=${defXfer.walkMin}, wait=${defXfer.estimatedWaitMin}, dur=${defXfer.durationMin}, total=${def.totalTimeMin}) | '
      '6.0km/h(walk=${fastXfer.walkMin}, wait=${fastXfer.estimatedWaitMin}, dur=${fastXfer.durationMin}, total=${fast.totalTimeMin})',
    );

    expect(slowXfer.walkMin!, greaterThan(defXfer.walkMin!));
    expect(fastXfer.walkMin!, lessThan(defXfer.walkMin!));
    expect(slowXfer.estimatedWaitMin, equals(defXfer.estimatedWaitMin));
    expect(fastXfer.estimatedWaitMin, equals(defXfer.estimatedWaitMin));
  });
}
