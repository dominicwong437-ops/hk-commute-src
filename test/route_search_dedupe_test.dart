import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_search_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void _noopPick(TransitPlace _, bool _) {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await TransitDatabase.instance.ensureLoaded();
  });

  testWidgets('XB2 collapses O/I pair to 1 row with direction toggle and 258D stays 1 row',
      (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
    });

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            initialQuery: 'xb2',
            overrideStopEtas: {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('1 條結果'), findsOneWidget);
    expect(find.textContaining('往深圳灣口岸(特快)'), findsWidgets);
    expect(find.textContaining('往元朗港鐵站(特快)'), findsWidgets);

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
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('1 條結果'), findsOneWidget);
    expect(find.textContaining('往大澳'), findsWidgets);
    expect(find.textContaining('往梅窩'), findsWidgets);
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

    final statusFinder = find.textContaining('${potoi.stopIndices.length} 站 ·');
    expect(statusFinder, findsOneWidget);
    final statusWidget = tester.widget<Text>(statusFinder);
    expect(statusWidget.overflow, isNot(TextOverflow.ellipsis));
    expect(statusWidget.maxLines, 2);
  });
}
