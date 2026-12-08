import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/walk_matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

RouteOption _makeOpt(String id, List<int> waits) {
  return RouteOption(
    id: id,
    title: id,
    legs: [
      for (int i = 0; i < waits.length; i++)
        RouteLeg(
          mode: TransportMode.kmb,
          routeNo: 'R$i',
          routeDisplay: 'R$i',
          fromName: 'A',
          toName: 'B',
          stopsCount: 3,
          durationMin: 15,
          adultFare: 5.0,
          note: '',
          estimatedWaitMin: waits[i],
        ),
    ],
    totalTimeMin: 15 * waits.length,
    originalAdultFare: 5.0,
    discountedAdultFare: 5.0,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('2026-12-09 04:20 SHT->CEN filters >90m wait (798P/982X/798X/985A) when night alternatives exist', () async {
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
    for (final rno in ['798P', '982X', '798X', '985A']) {
      expect(opts.any((o) => o.legs.any((l) => l.routeNo == rno)), isFalse);
    }
    for (final o in opts) {
      for (final l in o.legs) {
        if (l.mode != TransportMode.walk) {
          expect(l.estimatedWaitMin ?? 0, lessThanOrEqualTo(90));
        }
      }
    }
  });

  test('filterExcessiveWaitCandidates: 90m kept, 91m filtered with alt, sole first-service >90m & overnight transfer >90m kept', () {
    final at90 = _makeOpt('at90', [90]);
    final at91 = _makeOpt('at91', [91]);
    final first95 = _makeOpt('first95', [95]);
    final xfer91 = _makeOpt('xfer91', [10, 91]);

    // When <=90m alternative exists: 90m kept, 91m first-board and 91m transfer filtered
    final filtered = RoutePlanner.filterExcessiveWaitCandidates([at90, at91, xfer91]);
    expect(filtered.map((o) => o.id).toList(), ['at90']);

    // When only option has first service >90m, it is kept
    expect(RoutePlanner.filterExcessiveWaitCandidates([first95]).map((o) => o.id).toList(), ['first95']);

    // When only option has overnight transfer >90m, it is kept
    expect(RoutePlanner.filterExcessiveWaitCandidates([xfer91]).map((o) => o.id).toList(), ['xfer91']);
  });
}
