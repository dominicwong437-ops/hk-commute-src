import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_detail_screen.dart';
import 'package:hk_transit_app/screens/route_search_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/ferry_fare_service.dart';
import 'package:hk_transit_app/services/route_label.dart';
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
      await FerryFareService.instance.ensureLoaded();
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
      await FerryFareService.instance.ensureLoaded();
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

  testWidgets('RouteDetailScreen 360dp header title has no ellipsis for ferry/kaito, 37M, and 258D and keeps day note', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      await TransitDatabase.instance.ensureLoaded();
      await AppPrefs.instance.ensureLoaded();
      await AppPrefs.instance.setEcoDataSaver(true);
      await FerryFareService.instance.ensureLoaded();
    });

    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final db = TransitDatabase.instance;
    final kaito = db.routes.firstWhere(
      (r) => r.mode == TransportMode.ferry && r.destZh.contains('蒲台'),
    );
    final ferryCc = db.routes.firstWhere(
      (r) => r.mode == TransportMode.ferry && r.origZh.contains('中環五') && r.destZh.contains('長洲'),
    );
    final bus37m = db.routes.firstWhere(
      (r) => r.routeNo == '37M' && r.isCircular,
    );
    final bus258d = db.routes.firstWhere(
      (r) => r.routeNo == '258D',
    );

    for (final r in [kaito, ferryCc, bus37m, bus258d]) {
      await tester.pumpWidget(
        MaterialApp(
          home: RouteDetailScreen(
            key: ValueKey(r.idx),
            route: r,
            onPickPlaceForPlanner: (_, _) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'No overflow/exception for ${r.routeNo}');

      final titleFinder = find.byKey(const ValueKey('route_detail_header_title'));
      expect(titleFinder, findsOneWidget);
      final rp = tester.renderObject<RenderParagraph>(titleFinder);
      expect(
        rp.didExceedMaxLines,
        isFalse,
        reason: 'Header title truncated at 360dp for ${r.routeNo} (${r.origZh} -> ${r.destZh}): "${rp.text.toPlainText()}"',
      );

      if (r.isCircular) {
        expect(
          find.descendant(of: titleFinder, matching: find.byIcon(Icons.loop)),
          findsOneWidget,
        );
      }

      final expectedDayNote = RouteLabel.routeDayNote(r);
      if (expectedDayNote != null) {
        final dayNoteWidget = tester.widget<Text>(
          find.byKey(const ValueKey('route_detail_header_day_note')),
        );
        expect(dayNoteWidget.data, contains(expectedDayNote));
      }
      final statusRp = tester.renderObject<RenderParagraph>(
        find.byKey(const ValueKey('route_detail_header_status')),
      );
      expect(statusRp.didExceedMaxLines, isFalse);
    }
  });

  testWidgets('RouteDetailScreen 360dp header status line has no truncation across all non-ferry modes', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      await TransitDatabase.instance.ensureLoaded();
      await AppPrefs.instance.ensureLoaded();
      await AppPrefs.instance.setEcoDataSaver(true);
    });

    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final db = TransitDatabase.instance;
    const nonFerryModes = [
      TransportMode.kmb,
      TransportMode.ctb,
      TransportMode.lwb,
      TransportMode.gmb,
      TransportMode.mtr,
      TransportMode.lrt,
      TransportMode.tram,
      TransportMode.nlb,
      TransportMode.mtrBus,
    ];

    for (final mode in nonFerryModes) {
      // Pick a representative non-daily route if present, else first of mode.
      final candidates = db.routes.where((r) => r.mode == mode).toList();
      expect(candidates, isNotEmpty, reason: 'Missing routes for $mode');
      final route = candidates.firstWhere(
        (r) => RouteLabel.routeDayNote(r) != null,
        orElse: () => candidates.first,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: RouteDetailScreen(
            key: ValueKey('status_${mode.name}_${route.idx}'),
            route: route,
            onPickPlaceForPlanner: (_, _) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'No exception for ${mode.name} ${route.routeNo}');

      final statusFinder = find.byKey(const ValueKey('route_detail_header_status'));
      expect(statusFinder, findsOneWidget);
      final rp = tester.renderObject<RenderParagraph>(statusFinder);
      expect(
        rp.didExceedMaxLines,
        isFalse,
        reason: 'Header status truncated at 360dp for ${mode.name} ${route.routeNo}: "${rp.text.toPlainText()}"',
      );
    }
  });

  testWidgets('Item 4: Non-daily day note renders on second line without truncating status in RouteSearchTab, RouteDetailScreen, and per-boat-type ferry rows', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      await TransitDatabase.instance.ensureLoaded();
      await AppPrefs.instance.ensureLoaded();
      await AppPrefs.instance.setEcoDataSaver(true);
      await FerryFareService.instance.ensureLoaded();
    });

    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final db = TransitDatabase.instance;
    final poToi = db.routes.firstWhere(
      (r) =>
          (r.origZh.contains('蒲台') || r.destZh.contains('蒲台')) &&
          RouteLabel.routeDayNote(r) != null,
    );
    final tungLung = db.routes.firstWhere(
      (r) =>
          (r.origZh.contains('東龍洲') || r.destZh.contains('東龍洲')) &&
          RouteLabel.routeDayNote(r) != null,
    );
    final monFriBus = db.routes.firstWhere(
      (r) =>
          (r.mode == TransportMode.kmb || r.mode == TransportMode.ctb) &&
          r.combinedDayMask == 62,
    );
    expect(RouteLabel.routeDayNote(monFriBus), '星期一至五');
    final dailyBus = db.routes.firstWhere(
      (r) =>
          (r.mode == TransportMode.kmb || r.mode == TransportMode.ctb) &&
          r.combinedDayMask == 127,
    );
    expect(RouteLabel.routeDayNote(dailyBus), isNull);

    final testNow = DateTime(2026, 6, 1, 10, 0); // Monday

    for (final r in [poToi, tungLung, monFriBus, dailyBus]) {
      final expectedNote = RouteLabel.routeDayNote(r);

      // 1) RouteSearchTab header card
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RouteSearchTab(
              key: ValueKey('search_${r.idx}'),
              userGpsLocation: null,
              onPickPlaceForPlanner: (_, _) {},
              overrideRoutes: [r],
              overrideStops: db.stops,
              overrideStopEtas: const {},
              nowHkProvider: () => testNow,
              filterByServiceHours: false,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'RouteSearchTab exception on ${r.routeNo}');

      final searchStatusFinder =
          find.byKey(const ValueKey('route_search_header_status'));
      expect(searchStatusFinder, findsOneWidget);
      expect(
        tester.renderObject<RenderParagraph>(searchStatusFinder).didExceedMaxLines,
        isFalse,
        reason: 'RouteSearchTab status truncated on ${r.routeNo}',
      );

      if (expectedNote != null) {
        final noteFinder =
            find.byKey(const ValueKey('route_search_header_day_note'));
        expect(noteFinder, findsOneWidget);
        expect(tester.widget<Text>(noteFinder).data, expectedNote);
        expect(
          tester.renderObject<RenderParagraph>(noteFinder).didExceedMaxLines,
          isFalse,
        );
      } else {
        expect(
          find.byKey(const ValueKey('route_search_header_day_note')),
          findsNothing,
        );
      }

      // 2) RouteDetailScreen AppBar header
      await tester.pumpWidget(
        MaterialApp(
          home: RouteDetailScreen(
            key: ValueKey('detail_${r.idx}'),
            route: r,
            onPickPlaceForPlanner: (_, _) {},
            nowHkProvider: () => testNow,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull, reason: 'RouteDetailScreen exception on ${r.routeNo}');

      final detailStatusFinder =
          find.byKey(const ValueKey('route_detail_header_status'));
      expect(detailStatusFinder, findsOneWidget);
      expect(
        tester.renderObject<RenderParagraph>(detailStatusFinder).didExceedMaxLines,
        isFalse,
        reason: 'RouteDetailScreen status truncated on ${r.routeNo}',
      );

      if (expectedNote != null) {
        final noteFinder =
            find.byKey(const ValueKey('route_detail_header_day_note'));
        expect(noteFinder, findsOneWidget);
        expect(tester.widget<Text>(noteFinder).data, expectedNote);
        expect(
          tester.renderObject<RenderParagraph>(noteFinder).didExceedMaxLines,
          isFalse,
        );
      } else {
        expect(
          find.byKey(const ValueKey('route_detail_header_day_note')),
          findsNothing,
        );
      }
    }

    // 3) Per-boat-type differing day patterns (屯門–大澳: Ordinary Sat/Sun/PH vs Fast daily)
    final tmTaiO = db.routes.firstWhere(
      (r) =>
          r.mode == TransportMode.ferry &&
          r.opCode == 10 &&
          r.routeNo == '屯門Ｄ泊位-大嶼山大澳海' &&
          r.bound == 'O',
    );
    for (final useDetail in [false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          home: useDetail
              ? RouteDetailScreen(
                  route: tmTaiO,
                  onPickPlaceForPlanner: (_, _) {},
                  nowHkProvider: () => testNow,
                )
              : Scaffold(
                  body: RouteSearchTab(
                    userGpsLocation: null,
                    onPickPlaceForPlanner: (_, _) {},
                    overrideRoutes: [tmTaiO],
                    overrideStops: db.stops,
                    overrideStopEtas: const {},
                    nowHkProvider: () => testNow,
                  ),
                ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('ferry_timetable_day_note_Ordinary')))
            .data,
        '逢星期六、日及公眾假期',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('ferry_timetable_day_note_Fast')))
            .data,
        '每日',
      );
    }
  });
}
