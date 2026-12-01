import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_detail_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('resolveInitialMapView centers and zooms on boarding stop when given', () {
    const pts = [
      LatLng(22.280, 114.158),
      LatLng(22.300, 114.170),
      LatLng(22.320, 114.180),
      LatLng(22.340, 114.190),
    ];
    final withBoarding = RouteDetailScreen.resolveInitialMapView(pts, 1);
    expect(withBoarding.center, pts[1]);
    expect(withBoarding.zoom, greaterThanOrEqualTo(15.5));

    final noBoarding = RouteDetailScreen.resolveInitialMapView(pts, null);
    expect(noBoarding.center, pts.first);
    expect(noBoarding.zoom, 15.0);
  });

  testWidgets('RouteDetailScreen opens centered/zoomed on boarding stop with fit-whole-route button', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
      await AppPrefs.instance.setEcoDataSaver(true);
      await TransitDatabase.instance.ensureLoaded();
    });
    addTearDown(() async {
      await tester.runAsync(() => AppPrefs.instance.setEcoDataSaver(false));
    });

    final db = TransitDatabase.instance;
    final route = db.routes.firstWhere((r) => r.stopIndices.length >= 6);
    final displayStops = RouteDetailScreen.collapseConsecutiveStops(route, db.stops);
    const boardPos = 2;
    final boardStop = displayStops[boardPos].stop;

    await tester.pumpWidget(
      MaterialApp(
        home: RouteDetailScreen(
          route: route,
          onPickPlaceForPlanner: (_, _) {},
          boardingStopIdx: boardStop.idx,
          boardingStopId: boardStop.stopId,
          boardingStopName: boardStop.nameZh,
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
    expect(map.options.initialCenter.latitude, closeTo(boardStop.lat, 1e-6));
    expect(map.options.initialCenter.longitude, closeTo(boardStop.lng, 1e-6));
    expect(map.options.initialZoom, 15.8);
    expect(find.byTooltip('顯示全線'), findsOneWidget);
    expect(find.textContaining('開出'), findsNothing);
    expect(find.textContaining('分段收費：全程'), findsNothing);
    expect(find.text('共 ${displayStops.length} 站'), findsOneWidget);
    expect(find.text(boardStop.nameZh), findsWidgets);
  });

  testWidgets('RouteDetailScreen with initialStopId centers map and highlights stop without boarding tag', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
      await AppPrefs.instance.setEcoDataSaver(true);
      await TransitDatabase.instance.ensureLoaded();
    });
    addTearDown(() async {
      await tester.runAsync(() => AppPrefs.instance.setEcoDataSaver(false));
    });

    final db = TransitDatabase.instance;
    final route = db.routes.firstWhere((r) => r.stopIndices.length >= 12);
    final displayStops = RouteDetailScreen.collapseConsecutiveStops(route, db.stops);
    final focusIdx = displayStops.length - 2;
    final focusStop = displayStops[focusIdx].stop;

    await tester.pumpWidget(
      MaterialApp(
        home: RouteDetailScreen(
          route: route,
          onPickPlaceForPlanner: (_, _) {},
          initialStopId: focusStop.stopId,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
    expect(map.options.initialCenter.latitude, closeTo(focusStop.lat, 1e-6));
    expect(map.options.initialCenter.longitude, closeTo(focusStop.lng, 1e-6));
    expect(map.options.initialZoom, 15.8);
    expect(find.text('上車'), findsNothing);
    expect(find.text(focusStop.nameZh), findsWidgets);
    expect(find.byIcon(Icons.map), findsNothing);
    expect(find.byIcon(Icons.map_outlined), findsNothing);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byWidgetPredicate(
          (w) => w is Icon && (w.icon == Icons.star || w.icon == Icons.star_border),
        ),
      ),
      findsOneWidget,
    );
  });

  test('findOppositeRoute resolves ferries (swapped termini) and unique cross-gtfsId KMB/CTB variants', () async {
    await TransitDatabase.instance.ensureLoaded();
    final db = TransitDatabase.instance;

    int nonCirc = 0;
    int noOppAfter = 0;
    for (final r in db.routes) {
      if (r.isCircular) continue;
      nonCirc++;
      if (db.findOppositeRoute(r) == null) {
        noOppAfter++;
      }
    }
    // ignore: avoid_print
    print('findOppositeRoute: nonCircular=$nonCirc nullAfter=$noOppAfter');
    // Baseline before fix was 581/3132; ferry + unique fallback reduces nulls strictly.
    expect(noOppAfter, lessThan(581));

    // Ferry example: Central Pier 5 -> Cheung Chau matches Cheung Chau -> Central Pier 5
    final ccOut = db.routes.firstWhere(
      (r) =>
          r.mode == TransportMode.ferry &&
          r.origZh.contains('中環五') &&
          r.destZh.contains('長洲'),
    );
    final ccOpp = db.findOppositeRoute(ccOut);
    expect(ccOpp, isNotNull);
    expect(ccOpp!.origZh, ccOut.destZh);
    expect(ccOpp.destZh, ccOut.origZh);

    // KMB/CTB joint example where gtfsId differs across unique opposite bound
    final jointCandidates = db.routes.where((r) =>
        !r.isCircular &&
        r.mode == TransportMode.kmbCtb &&
        db.findOppositeRoute(r) != null &&
        db.findOppositeRoute(r)!.gtfsId != r.gtfsId);
    expect(jointCandidates, isNotEmpty);
    final jointSample = jointCandidates.first;
    final jointOpp = db.findOppositeRoute(jointSample)!;
    expect(jointOpp.opCode, jointSample.opCode);
    expect(jointOpp.routeNo, jointSample.routeNo);
    expect(jointOpp.bound, isNot(jointSample.bound));
  });
}
