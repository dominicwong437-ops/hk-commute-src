import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/walk_matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('2026-12-09 04:20 SHT->CEN filters >90m wait (798P) when night alternatives exist', () async {
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    await TransitDatabase.instance.ensureLoaded();
    await WalkMatrix.instance.ensureLoaded();
    final db = TransitDatabase.instance;
    final dep = DateTime(2026, 12, 9, 4, 20);
    final opts = await RoutePlanner.planRoutes(
      db.getStopPlaceById('SHT')!,
      db.getStopPlaceById('CEN')!,
      departureTimeHk: dep,
      searchRadiusMeters: 1000.0,
    );
    expect(opts, isNotEmpty);
    expect(opts.any((o) => o.legs.any((l) => l.routeNo == '798P')), isFalse);
    for (final o in opts) {
      for (final l in o.legs) {
        if (l.mode != TransportMode.walk) {
          expect(l.estimatedWaitMin ?? 0, lessThanOrEqualTo(90));
        }
      }
    }
  });

  test('2026-12-09 04:20 SHT->LP keeps >90m wait routes when no <=90m alternative exists', () async {
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    await TransitDatabase.instance.ensureLoaded();
    await WalkMatrix.instance.ensureLoaded();
    final db = TransitDatabase.instance;
    final dep = DateTime(2026, 12, 9, 4, 20);
    const laiPing = TransitPlace(
      id: 'lp_test',
      nameZh: '麗坪路',
      nameEn: 'Lai Ping Rd',
      subtitle: '',
      lat: 22.41045,
      lng: 114.21007,
      category: PlaceCategory.landmark,
    );
    final opts = await RoutePlanner.planRoutes(
      db.getStopPlaceById('SHT')!,
      laiPing,
      departureTimeHk: dep,
      searchRadiusMeters: 1000.0,
      enabledModes: {TransportMode.kmb},
    );
    expect(opts, isNotEmpty);
  });
}
