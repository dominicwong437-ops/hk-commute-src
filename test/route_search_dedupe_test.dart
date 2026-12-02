import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_search_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/ferry_fare_service.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void _noopPick(TransitPlace _, bool _) {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await TransitDatabase.instance.ensureLoaded();
    await FerryFareService.instance.ensureLoaded();
  });

  testWidgets('XB2 collapses O/I pair to 1 row with direction toggle and 258D stays 1 row',
      (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            initialQuery: 'xb2',
            overrideStopEtas: const {},
            nowHkProvider: () => DateTime(2026, 5, 31, 10, 0),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('1 條結果'), findsOneWidget);
    expect(find.text('切換方向'), findsOneWidget);
    final xb2Before = tester
        .widget<Text>(find.byKey(const ValueKey('route_search_header_title')))
        .data!;
    await tester.tap(find.byKey(const ValueKey('route_search_direction_toggle')));
    await tester.pump();
    final xb2After = tester
        .widget<Text>(find.byKey(const ValueKey('route_search_header_title')))
        .data!;
    expect(xb2After, isNot(equals(xb2Before)));
    expect('$xb2Before|$xb2After', contains('深圳灣口岸'));
    expect('$xb2Before|$xb2After', contains('元朗'));

    // Search 258D in same tab -> stays 1 collapsed O/I result.
    await tester.enterText(find.byType(TextField), '258D');
    await tester.pump();
    expect(find.text('1 條結果'), findsOneWidget);
  });

  testWidgets('Near-identical same-direction variants merge while distinct termini variants stay separate',
      (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
    });

    final db = TransitDatabase.instance;
    final nlb11Routes = [
      for (final r in db.routes)
        if (r.opCode == 8 && r.routeNo == '11') r,
    ];
    final nlb1Routes = [
      for (final r in db.routes)
        if (r.opCode == 8 && r.routeNo == '1') r,
    ];

    // 1. NLB 11 (15 DB entries): 6 O/I 東涌<->大澳 pairs merge into 1 row,
    //    3 distinct termini variants stay separate = 4 rows.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            initialQuery: '11',
            overrideRoutes: nlb11Routes,
            overrideStops: db.stops,
            overrideStopEtas: const {},
            filterByServiceHours: false,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('4 條結果'), findsOneWidget);
    expect(find.textContaining('沙咀懲教所'), findsOneWidget);
    expect(find.textContaining('沙咀開'), findsOneWidget);
    expect(find.textContaining('水口開'), findsOneWidget);

    // 2. NLB 1 (11 DB entries across svc=1..6): collapses to 1 row.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            key: const ValueKey('nlb1'),
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            initialQuery: '1',
            overrideRoutes: nlb1Routes,
            overrideStops: db.stops,
            overrideStopEtas: const {},
            nowHkProvider: () => DateTime(2026, 6, 1, 10, 0),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('1 條結果'), findsOneWidget);
    expect(find.text('切換方向'), findsOneWidget);
    final beforeDir = tester
        .widget<Text>(find.byKey(const ValueKey('route_search_header_title')))
        .data!;
    await tester.tap(find.byKey(const ValueKey('route_search_direction_toggle')));
    await tester.pump();
    final afterDir = tester
        .widget<Text>(find.byKey(const ValueKey('route_search_header_title')))
        .data!;
    expect(afterDir, isNot(equals(beforeDir)));
    expect('$beforeDir|$afterDir', contains('梅窩'));
    expect('$beforeDir|$afterDir', contains('大澳'));
  });

  testWidgets('Duplicate ferry pairs appear once per direction in ferry filter list',
      (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
    });

    final db = TransitDatabase.instance;
    const targetRouteNos = [
      '民光街中環三-大嶼山愉景灣',
      '大嶼山愉景灣-民光街中環三',
      '大嶼山遊艇徑-大嶼山梅窩路',
      '大嶼山梅窩路-大嶼山遊艇徑',
      '露坪街坪洲|-大嶼山遊艇徑',
      '大嶼山遊艇徑-露坪街坪洲|',
    ];
    final ferrySubset = [
      for (final r in db.routes)
        if ((r.opCode == 9 || r.opCode == 10) && targetRouteNos.contains(r.routeNo))
          r,
    ];
    expect(ferrySubset.length, 12);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            key: const ValueKey('ferry_dedupe'),
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            initialOperatorFilter: RouteOperatorFilter.ferry,
            overrideRoutes: ferrySubset,
            overrideStops: db.stops,
            overrideStopEtas: const {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('3 條結果'), findsOneWidget);
    expect(find.text('民光街中環三-大嶼山愉景灣'), findsNothing);
    expect(find.text('大嶼山遊艇徑-大嶼山梅窩路'), findsNothing);
    expect(find.text('露坪街坪洲-大嶼山遊艇徑'), findsNothing);
    expect(find.text('3號碼頭'), findsOneWidget);
    expect(find.text('愉景灣'), findsWidgets);
    expect(find.text('民光街中環三號'), findsOneWidget);
    expect(find.text('往 大嶼山愉景灣廣場徑愉景灣'), findsOneWidget);
  });

  testWidgets('NLB 37M circular variants stay distinct with stop-count differentiator tags',
      (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
    });

    final db = TransitDatabase.instance;
    final nlb37m = [
      for (final r in db.routes)
        if (r.opCode == 8 && r.routeNo == '37M') r,
    ];
    expect(nlb37m.length, 2);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            key: const ValueKey('nlb37m'),
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            initialQuery: '37M',
            overrideRoutes: nlb37m,
            overrideStops: db.stops,
            overrideStopEtas: const {},
            nowHkProvider: () => DateTime(2026, 6, 1, 22, 5),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('2 條結果'), findsOneWidget);
    expect(find.text('10 站'), findsOneWidget);
    expect(find.text('12 站'), findsOneWidget);
  });

  testWidgets('Long ferry route at 360dp cleans pipe names and wraps status without ellipsis',
      (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
    });

    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = TransitDatabase.instance;
    final potoi = db.routes.firstWhere(
      (r) => r.opCode == 10 && r.routeNo == '香港仔|香港-蒲台島蒲台',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            key: const ValueKey('ferry_360dp'),
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            overrideRoutes: [potoi],
            overrideStops: db.stops,
            overrideStopEtas: const {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.textContaining('|'), findsNothing);
    expect(find.text('香港仔-蒲台島蒲台'), findsNothing);
    expect(find.text('街渡'), findsOneWidget);
    expect(find.text('香港仔海濱公園旁浮躉 → 蒲台島蒲台公眾碼頭'), findsOneWidget);

    final statusFinder = find.byKey(const ValueKey('route_search_header_status'));
    expect(statusFinder, findsOneWidget);
    final statusWidget = tester.widget<Text>(statusFinder);
    expect(statusWidget.data, isNot(contains('${potoi.stopIndices.length} 站')));
    expect(statusWidget.overflow, isNot(TextOverflow.ellipsis));
    expect(statusWidget.maxLines, greaterThanOrEqualTo(2));
  });

  testWidgets('360dp list renders ferry, kaito, tram, MTR, bus, and minibus with equal badge widths and no overflow',
      (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
    });

    tester.view.physicalSize = const Size(360, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = TransitDatabase.instance;
    final longFerry = db.routes.firstWhere(
      (r) => r.opCode == 10 && r.gtfsId == '7015' && r.bound == 'O',
    );
    final kaitoFerry = db.routes.firstWhere(
      (r) => r.opCode == 10 && r.gtfsId == '7057' && r.bound == 'O',
    );
    final tramRoute = db.routes.firstWhere((r) => r.opCode == 11);
    final mtrRoute = db.routes.firstWhere(
      (r) => r.opCode == 2 && r.routeNo == 'EAL',
    );
    final busRoute = db.routes.firstWhere(
      (r) => r.opCode == 0 && r.routeNo == '235',
    );
    final gmbRoute = db.routes.firstWhere((r) => r.opCode == 4);

    final sample = [
      longFerry,
      kaitoFerry,
      tramRoute,
      mtrRoute,
      busRoute,
      gmbRoute,
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            key: const ValueKey('all_modes_360dp'),
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            overrideRoutes: sample,
            overrideStops: db.stops,
            overrideStopEtas: const {},
            nowHkProvider: () => DateTime(2026, 6, 1, 10, 0),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('6 條結果'), findsOneWidget);

    // Every mode badge has identical fixed left width (68dp).
    final widths = [
      for (final r in sample)
        tester.getSize(find.byKey(ValueKey('route_badge_${r.idx}'))).width,
    ];
    expect(widths.toSet(), {68.0});

    // Multi-stop ferry (>2 stops) shows first -> last destination cleanly, plus nature tags.
    expect(find.text('往 新興海傍街長洲'), findsOneWidget);
    expect(find.text('街渡'), findsWidgets);
    expect(find.text('橫水渡'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(ValueKey('route_badge_${tramRoute.idx}')),
        matching: find.text('電車'),
      ),
      findsOneWidget,
    );
    expect(find.text('EAL'), findsOneWidget);

    // Tap kaito row and confirm header status line wraps without ellipsis at 360dp.
    await tester.tap(find.byKey(ValueKey('route_badge_${kaitoFerry.idx}')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final statusFinder = find.byKey(const ValueKey('route_search_header_status'));
    expect(statusFinder, findsOneWidget);
    final statusWidget = tester.widget<Text>(statusFinder);
    expect(statusWidget.data, isNot(contains('${kaitoFerry.stopIndices.length} 站')));
    expect(statusWidget.overflow, isNot(TextOverflow.ellipsis));
    expect(statusWidget.maxLines, greaterThanOrEqualTo(2));
  });

  testWidgets('RouteSearchTab header cards at 360dp textScaler 1.3 never clip badge, termini, or status',
      (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
    });

    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = TransitDatabase.instance;
    final kmb39m = db.routes.firstWhere(
      (r) => r.opCode == 0 && r.routeNo == '39M',
    );
    final nlb37m = db.routes.firstWhere(
      (r) => r.opCode == 8 && r.routeNo == '37M',
    );
    final kmb258d = db.routes.firstWhere(
      (r) => r.opCode == 0 && r.routeNo == '258D',
    );
    final route170 = db.routes.firstWhere(
      (r) => r.routeNo == '170',
    );
    final ferry = db.routes.firstWhere(
      (r) => r.opCode == 10 && r.gtfsId == '7015' && r.bound == 'O',
    );
    final kaito = db.routes.firstWhere(
      (r) => r.opCode == 10 && r.gtfsId == '7057' && r.bound == 'O',
    );
    final mtr = db.routes.firstWhere(
      (r) => r.opCode == 2 && r.routeNo == 'EAL',
    );
    final tram = db.routes.firstWhere((r) => r.opCode == 11);

    final routesToCheck = [
      (route: kmb39m, now: DateTime(2026, 6, 1, 10, 0)),
      (route: nlb37m, now: DateTime(2026, 6, 1, 22, 30)),
      (route: kmb258d, now: DateTime(2026, 6, 1, 10, 0)),
      (route: route170, now: DateTime(2026, 5, 31, 10, 0)), // Between intervals Sunday
      (route: ferry, now: DateTime(2026, 6, 1, 10, 0)),
      (route: kaito, now: DateTime(2026, 5, 31, 10, 0)), // Sun/PH day note on 2nd line
      (route: mtr, now: DateTime(2026, 6, 1, 10, 0)),
      (route: tram, now: DateTime(2026, 6, 1, 10, 0)),
    ];

    void assertNoTextOverflow(Finder finder, String label) {
      expect(finder, findsOneWidget, reason: '$label missing');
      final richFinder = find.descendant(
        of: finder,
        matching: find.byType(RichText),
      );
      expect(richFinder, findsWidgets, reason: '$label RichText missing');
      final rp = tester.renderObject<RenderParagraph>(richFinder.first);
      expect(
        rp.didExceedMaxLines,
        isFalse,
        reason: '$label exceeded ${rp.maxLines} lines at width ${rp.size.width}: '
            '"${rp.text.toPlainText()}"',
      );
    }

    for (var i = 0; i < routesToCheck.length; i++) {
      final entry = routesToCheck[i];
      final r = entry.route;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
            child: Scaffold(
              body: RouteSearchTab(
                key: ValueKey('header_360_$i'),
                userGpsLocation: null,
                onPickPlaceForPlanner: _noopPick,
                overrideRoutes: [r],
                overrideStops: db.stops,
                overrideStopEtas: const {},
                nowHkProvider: () => entry.now,
                filterByServiceHours: false,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        tester.takeException(),
        isNull,
        reason: 'RenderFlex overflow on ${r.routeNo} at ${entry.now}',
      );

      assertNoTextOverflow(
        find.byKey(const ValueKey('route_search_header_badge')),
        '${r.routeNo} badge',
      );
      assertNoTextOverflow(
        find.byKey(const ValueKey('route_search_header_title')),
        '${r.routeNo} title',
      );
      assertNoTextOverflow(
        find.byKey(const ValueKey('route_search_header_status')),
        '${r.routeNo} status',
      );

      final statusText = tester
          .widget<Text>(find.byKey(const ValueKey('route_search_header_status')))
          .data!;
      expect(statusText, isNot(contains('頭班車')));
      expect(statusText, isNot(contains('站 ·')));

      if (find
          .byKey(const ValueKey('route_search_header_day_note'))
          .evaluate()
          .isNotEmpty) {
        assertNoTextOverflow(
          find.byKey(const ValueKey('route_search_header_day_note')),
          '${r.routeNo} day note',
        );
      }
    }
  });

  testWidgets('RouteSearchTab direction toggle bar shows compact fixed 切換方向 (>=44dp, 360dp textScaler 1.3, zero overflow)', (tester) async {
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
    final longTermRoute = db.routes.firstWhere(
      (r) => r.mode == TransportMode.kmb && db.findOppositeRoute(r) != null,
    );
    final oppRoute = db.findOppositeRoute(longTermRoute)!;

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            body: RouteSearchTab(
              userGpsLocation: null,
              onPickPlaceForPlanner: _noopPick,
              overrideRoutes: [longTermRoute, oppRoute],
              overrideStops: db.stops,
              overrideStopEtas: const {},
              nowHkProvider: () => DateTime(2026, 6, 1, 10, 0),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    final toggleFinder = find.byKey(const ValueKey('route_search_direction_toggle'));
    expect(toggleFinder, findsOneWidget);
    expect(
      find.descendant(of: toggleFinder, matching: find.text('切換方向')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: toggleFinder, matching: find.byIcon(Icons.swap_horiz)),
      findsOneWidget,
    );
    expect(tester.getSize(toggleFinder).height, greaterThanOrEqualTo(44.0));

    final labelRp = tester.renderObject<RenderParagraph>(
      find.descendant(of: toggleFinder, matching: find.text('切換方向')),
    );
    expect(labelRp.didExceedMaxLines, isFalse);

    expect(find.textContaining('手動更新全線'), findsNothing);
    final refreshFinder = find.text('更新到站時間');
    expect(refreshFinder, findsOneWidget);
    final sharedRow = find.ancestor(of: refreshFinder, matching: find.byType(Row));
    expect(sharedRow, findsWidgets);
    expect(
      find.descendant(of: sharedRow.first, matching: toggleFinder),
      findsOneWidget,
    );

    final headerBefore = tester
        .widget<Text>(find.byKey(const ValueKey('route_search_header_title')))
        .data!;
    await tester.tap(toggleFinder);
    await tester.pump();
    expect(tester.takeException(), isNull);
    final headerAfter = tester
        .widget<Text>(find.byKey(const ValueKey('route_search_header_title')))
        .data!;
    expect(headerAfter, isNot(equals(headerBefore)));
  });
}
