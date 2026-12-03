import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('all stale routes in tools/stale_routes.json are hidden in real DB + route_flags.json and excluded from search and planner', () async {
    final db = TransitDatabase.instance;
    await db.ensureLoaded();
    await ZoneService.instance.load();

    final staleJson = jsonDecode(
      File('tools/stale_routes.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final staleEntries = (staleJson['routes'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    expect(staleEntries.length, 98);

    final staleIdxSet = <int>{};
    for (final e in staleEntries) {
      final idx = (e['index'] as num).toInt();
      staleIdxSet.add(idx);
      expect(
        db.isRouteHidden(idx),
        isTrue,
        reason: 'Stale route idx=$idx (${e['key']}) must have hd=1',
      );
      expect(
        ZoneService.instance.isRouteHidden(idx),
        isTrue,
        reason: 'ZoneService.isRouteHidden($idx) must be true',
      );
    }

    // None of the hidden stale routes appear in TransitDatabase.searchRoutes for their numbers
    for (final idx in staleIdxSet) {
      final r = db.routes[idx];
      final results = db.searchRoutes(r.routeNo, limit: db.routes.length);
      expect(
        results.any((cand) => cand.idx == idx),
        isFalse,
        reason: 'Hidden route idx=$idx (${r.routeNo}) leaked into searchRoutes',
      );
    }

    // Known non-stale routes with the same number (e.g. joint 307, 110, 118P) still appear
    for (final rno in const ['307', '110', '118P']) {
      final results = db.searchRoutes(rno, limit: db.routes.length);
      expect(
        results.any((cand) => cand.routeNo == rno && !db.isRouteHidden(cand.idx)),
        isTrue,
        reason: 'Active non-stale route $rno should still appear in searchRoutes',
      );
      expect(
        results.any((cand) => staleIdxSet.contains(cand.idx)),
        isFalse,
        reason: 'Stale duplicate $rno must not appear in searchRoutes',
      );
    }

    // Sample planner journey touching stops of a hidden stale route (e.g. idx=17, op5 101)
    final sampleStale = db.routes[17];
    expect(db.isRouteHidden(sampleStale.idx), isTrue);
    final sFrom = db.stops[sampleStale.stopIndices.first];
    final sTo = db.stops[sampleStale.stopIndices.last];
    final opts = await RoutePlanner.planRoutes(
      TransitPlace.fromDbStop(sFrom),
      TransitPlace.fromDbStop(sTo),
      departureTimeHk: DateTime(2026, 6, 1, 10, 0),
      avoidHighFareRoutesOverride: false,
      fetchLiveEta: false,
    );
    expect(opts, isNotEmpty);
    for (final opt in opts) {
      for (final leg in opt.legs) {
        if (leg.routeIdx != null) {
          expect(
            db.isRouteHidden(leg.routeIdx!),
            isFalse,
            reason: 'Planner used hidden route idx=${leg.routeIdx}',
          );
        }
      }
    }
  });
}
