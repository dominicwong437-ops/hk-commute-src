import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_detail_screen.dart';
import 'package:hk_transit_app/screens/route_search_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/bbi_rule_engine.dart';
import 'package:hk_transit_app/services/hk_gov_api.dart';
import 'package:hk_transit_app/services/location_service.dart';
import 'package:hk_transit_app/services/route_bbi_summary.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/theme/app_tokens.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

DbRoute _fakeRoute(int idx, TransportMode mode, String routeNo, {String bound = 'O'}) {
  return DbRoute(
    idx: idx,
    opCode: mode.index,
    mode: mode,
    routeNo: routeNo,
    bound: bound,
    serviceType: '1',
    origZh: '起點',
    destZh: '終點',
    jtMin: 20,
    stopIndices: const [],
    fares: const [5.1],
    gtfsId: 'G$idx',
  );
}

void main() {
  test('groupKmbBbiTargets groups F/D/T/P codes, deduplicates routeNo, and sorts groups', () {
    final routes = [
      _fakeRoute(0, TransportMode.kmb, '235'),
      _fakeRoute(1, TransportMode.kmb, '36M', bound: 'O'),
      _fakeRoute(2, TransportMode.kmb, '36M', bound: 'I'), // duplicate routeNo
      _fakeRoute(3, TransportMode.kmb, '57M'),
      _fakeRoute(4, TransportMode.lwb, 'A31'),
      _fakeRoute(5, TransportMode.kmb, '42C'),
      _fakeRoute(6, TransportMode.kmb, '31M'),
    ];
    final kmbBbi = <int, Map<int, String>>{
      0: {
        1: 'D4.2',
        2: 'D4.2',
        3: 'D4.2',
        4: 'T23.4',
        5: 'F',
        6: 'P5.0',
      },
    };

    final groups = groupKmbBbiTargets(0, kmbBbi, routes);
    expect(groups.map((g) => g.label).toList(), [
      '次程免費',
      '次程減 \$4.2',
      '兩程合共 \$23.4',
      '次程付 \$5.0',
    ]);
    expect(groups[0].targets.map((t) => t.routeNo).toList(), ['42C']);
    expect(groups[1].targets.map((t) => t.routeNo).toList(), ['36M', '57M']);
    expect(groups[2].targets.map((t) => t.routeNo).toList(), ['A31']);
    expect(groups[2].targets.first.mode, TransportMode.lwb);
    expect(groups[3].targets.map((t) => t.routeNo).toList(), ['31M']);
    expect(countDistinctBbiRoutes(groups), 5);
  });

  test('groupKmbBbiTargets returns empty when route has no entries or map is empty', () {
    final routes = [
      _fakeRoute(0, TransportMode.ferry, 'CF'),
      _fakeRoute(1, TransportMode.kmb, '235'),
    ];
    expect(groupKmbBbiTargets(0, const {}, routes), isEmpty);
    expect(groupKmbBbiTargets(0, {1: {0: 'F'}}, routes), isEmpty);
  });

  test('groupKmbBbiTargets safely skips out-of-range indices and unknown codes', () {
    final routes = [
      _fakeRoute(0, TransportMode.kmb, '235'),
      _fakeRoute(1, TransportMode.kmb, '58M'),
    ];
    final kmbBbi = <int, Map<int, String>>{
      0: {
        1: 'D4.2',
        99: 'F',
        -1: 'D1.0',
      },
      1: {
        0: 'X9.9',
      },
    };

    final g0 = groupKmbBbiTargets(0, kmbBbi, routes);
    expect(g0.length, 1);
    expect(g0.first.label, '次程減 \$4.2');
    expect(g0.first.targets.map((t) => t.routeNo).toList(), ['58M']);
    expect(groupKmbBbiTargets(1, kmbBbi, routes), isEmpty);
  });

  test('RouteOperatorFilter mapping enforces single-operator isolation and lwb only under all', () {
    expect(RouteOperatorFilter.kmb.matches(TransportMode.kmb), isTrue);
    expect(RouteOperatorFilter.kmb.matches(TransportMode.kmbCtb), isTrue);
    expect(RouteOperatorFilter.kmb.matches(TransportMode.gmb), isFalse);
    expect(RouteOperatorFilter.kmb.matches(TransportMode.lwb), isFalse);

    expect(RouteOperatorFilter.ctb.matches(TransportMode.ctb), isTrue);
    expect(RouteOperatorFilter.ctb.matches(TransportMode.kmbCtb), isTrue);
    expect(RouteOperatorFilter.ctb.matches(TransportMode.kmb), isFalse);

    expect(RouteOperatorFilter.mtr.matches(TransportMode.mtr), isTrue);
    expect(RouteOperatorFilter.mtr.matches(TransportMode.lrt), isTrue);
    expect(RouteOperatorFilter.mtr.matches(TransportMode.mtrBus), isTrue);

    expect(RouteOperatorFilter.ferry.matches(TransportMode.ferry), isTrue);
    expect(RouteOperatorFilter.ferry.matches(TransportMode.starFerry), isTrue);

    // LWB shows only under 全部
    for (final f in RouteOperatorFilter.values) {
      expect(
        f.matches(TransportMode.lwb),
        f == RouteOperatorFilter.all,
        reason: 'lwb should only match all, failed for $f',
      );
    }
  });

  testWidgets('更新到站時間 refreshes all 12 stops in route view even in eco mode, and tapping a stop only highlights it', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
      await AppPrefs.instance.setEcoDataSaver(true);
    });
    HkGovApi.clearCache();

    final requestedUrls = <String>[];
    final now = DateTime.now();
    final mockClient = MockClient((req) async {
      requestedUrls.add(req.url.toString());
      if (req.url.path.contains('/route-eta/')) {
        final data = [
          for (var seq = 1; seq <= 12; seq++)
            {
              'dir': 'O',
              'service_type': '1',
              'seq': seq,
              'eta': now
                  .add(Duration(minutes: seq + 1, seconds: 30))
                  .toIso8601String(),
              'rmk_tc': '',
            },
        ];
        return http.Response(jsonEncode({'data': data}), 200);
      }
      return http.Response(jsonEncode({'data': const []}), 200);
    });
    HkGovApi.setHttpClientForTesting(mockClient);
    addTearDown(() async {
      HkGovApi.setHttpClientForTesting(null);
      HkGovApi.clearCache();
      await tester.runAsync(() => AppPrefs.instance.setEcoDataSaver(false));
    });

    final stops = [
      for (var i = 0; i < 12; i++)
        DbStop(
          idx: i,
          stopId: 'KMBSTOP0000000${i.toString().padLeft(2, '0')}',
          nameZh: '測試站 ${i + 1}',
          nameEn: 'Stop ${i + 1}',
          lat: 22.30 + i * 0.001,
          lng: 114.17 + i * 0.001,
          mask: 1,
        ),
    ];
    final route = DbRoute(
      idx: 0,
      opCode: 0,
      mode: TransportMode.kmb,
      routeNo: '235',
      bound: 'O',
      serviceType: '1',
      origZh: '起點站',
      destZh: '終點站',
      jtMin: 30,
      stopIndices: [for (var i = 0; i < 12; i++) i],
      fares: const [5.1],
      gtfsId: 'KMB_235',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: (_, _) {},
            initialQuery: '235',
            overrideRoutes: [route],
            overrideStops: stops,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Zero requests on mount
    expect(requestedUrls, isEmpty);

    // Tapping 更新到站時間 refreshes ALL 12 stops via route-eta
    await tester.tap(find.text('更新到站時間'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();
    expect(requestedUrls.length, 1);
    expect(requestedUrls.single, contains('/v1/transport/kmb/route-eta/235/1'));

    // Tapping a stop opens RouteDetailScreen focused on that stop
    await tester.tap(find.text('測試站 2'));
    await tester.pumpAndSettle();
    expect(find.byType(RouteDetailScreen), findsOneWidget);
    final detail =
        tester.widget<RouteDetailScreen>(find.byType(RouteDetailScreen));
    expect(detail.initialStopId, stops[1].stopId);
    expect(detail.route.idx, route.idx);
    Navigator.of(tester.element(find.byType(RouteDetailScreen))).pop();
    await tester.pumpAndSettle();

    // Scroll to the 12th stop and confirm it was updated (13 分, not —)
    await tester.scrollUntilVisible(
      find.text('測試站 12'),
      120,
      scrollable: find.byType(Scrollable).last,
      maxScrolls: 15,
    );
    expect(find.text('測試站 12'), findsOneWidget);
    expect(find.text('13 分'), findsOneWidget);
  });

  test('fetchRouteAllStopsEtas awaits batched CTB calls for every stop', () async {
    HkGovApi.clearCache();
    final seenStopIds = <String>[];
    final now = DateTime.now();
    final mockClient = MockClient((req) async {
      final segs = req.url.pathSegments;
      final stopId = segs[segs.length - 2];
      seenStopIds.add(stopId);
      return http.Response(
        jsonEncode({
          'data': [
            {
              'dir': 'O',
              'seq': int.parse(stopId.substring(3)),
              'eta': now.add(const Duration(minutes: 4)).toIso8601String(),
              'rmk_tc': '',
            },
          ],
        }),
        200,
      );
    });
    HkGovApi.setHttpClientForTesting(mockClient);
    addTearDown(() {
      HkGovApi.setHttpClientForTesting(null);
      HkGovApi.clearCache();
    });

    final stops = [
      for (var i = 0; i < 10; i++)
        (
          rawPos: i,
          stop: DbStop(
            idx: i,
            stopId: 'CTB${(i + 1).toString().padLeft(3, '0')}',
            nameZh: '城巴站 ${i + 1}',
            nameEn: 'CTB ${i + 1}',
            lat: 22.28,
            lng: 114.15,
            mask: 2,
          ),
        ),
    ];
    final route = _fakeRoute(0, TransportMode.ctb, '10');
    final res = await HkGovApi.fetchRouteAllStopsEtas(
      route: route,
      stops: stops,
      forceRefresh: true,
    );
    expect(seenStopIds.toSet().length, 10);
    expect(res.etas.length, 10);
    expect(res.errorPositions, isEmpty);
  });

  testWidgets('Vertical results list shows multiple routes, filters by operator, and auto-opens single result', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
    });
    const stops = [
      DbStop(idx: 0, stopId: 'S0', nameZh: '安蔭總站', nameEn: 'On Yam', lat: 22.37, lng: 114.13, mask: 1),
      DbStop(idx: 1, stopId: 'S1', nameZh: '荃灣站', nameEn: 'Tsuen Wan', lat: 22.37, lng: 114.12, mask: 1),
      DbStop(idx: 2, stopId: 'S2', nameZh: '葵芳站', nameEn: 'Kwai Fong', lat: 22.35, lng: 114.12, mask: 1),
    ];
    const routes = [
      DbRoute(
        idx: 0,
        opCode: 0,
        mode: TransportMode.kmb,
        routeNo: '235',
        bound: 'O',
        serviceType: '1',
        origZh: '安蔭',
        destZh: '荃灣',
        jtMin: 30,
        stopIndices: [0, 1],
        fares: [5.1],
        gtfsId: 'KMB_235',
      ),
      DbRoute(
        idx: 1,
        opCode: 0,
        mode: TransportMode.kmb,
        routeNo: '235M',
        bound: 'O',
        serviceType: '1',
        origZh: '安蔭',
        destZh: '葵芳站',
        jtMin: 20,
        stopIndices: [0, 2],
        fares: [4.8],
        gtfsId: 'KMB_235M',
      ),
      DbRoute(
        idx: 2,
        opCode: 4,
        mode: TransportMode.gmb,
        routeNo: '235',
        bound: 'O',
        serviceType: '1',
        origZh: '石蔭',
        destZh: '荃灣',
        jtMin: 18,
        stopIndices: [0, 1],
        fares: [5.5],
        gtfsId: 'GMB_235',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: (_, _) {},
            initialQuery: '235',
            initialOperatorFilter: RouteOperatorFilter.kmb,
            overrideRoutes: routes,
            overrideStops: stops,
          ),
        ),
      ),
    );
    await tester.pump();

    // 2 KMB results (GMB 235 excluded) -> shows vertical list, not auto-opened
    expect(find.text('2 條結果'), findsOneWidget);
    expect(find.text('安蔭 → 荃灣'), findsOneWidget);
    expect(find.text('安蔭 → 葵芳站'), findsOneWidget);
    expect(find.text('更新到站時間'), findsNothing);

    // Narrow to 235M -> 1 result -> auto-opens
    await tester.enterText(find.byType(TextField), '235M');
    await tester.pump();
    expect(find.text('1 條結果'), findsOneWidget);
    expect(find.text('更新到站時間'), findsOneWidget);
    expect(find.text('安蔭總站'), findsOneWidget);
  });

  testWidgets('Merged directions show one entry per route with toggle, keep special variants separate, and remember chosen direction', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
    });
    const stops = [
      DbStop(idx: 0, stopId: 'S0', nameZh: '沙田市中心', nameEn: 'Sha Tin', lat: 22.38, lng: 114.19, mask: 1),
      DbStop(idx: 1, stopId: 'S1', nameZh: '中環碼頭', nameEn: 'Central', lat: 22.28, lng: 114.15, mask: 1),
      DbStop(idx: 2, stopId: 'S2', nameZh: '大埔墟', nameEn: 'Tai Po', lat: 22.44, lng: 114.17, mask: 1),
    ];
    const routes = [
      DbRoute(
        idx: 0,
        opCode: 0,
        mode: TransportMode.kmb,
        routeNo: '680',
        bound: 'I',
        serviceType: '1',
        origZh: '中環碼頭',
        destZh: '沙田市中心',
        jtMin: 40,
        stopIndices: [1, 0],
        fares: [20.0],
        gtfsId: 'KMB_680_I',
      ),
      DbRoute(
        idx: 1,
        opCode: 0,
        mode: TransportMode.kmb,
        routeNo: '680',
        bound: 'O',
        serviceType: '1',
        origZh: '沙田市中心',
        destZh: '中環碼頭',
        jtMin: 40,
        stopIndices: [0, 1],
        fares: [20.0],
        gtfsId: 'KMB_680_O',
      ),
      DbRoute(
        idx: 2,
        opCode: 0,
        mode: TransportMode.kmb,
        routeNo: '680',
        bound: 'O',
        serviceType: '2',
        origZh: '大埔墟',
        destZh: '中環碼頭',
        jtMin: 45,
        stopIndices: [2, 1],
        fares: [20.0],
        gtfsId: 'KMB_680_SP',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: (_, _) {},
            initialQuery: '680',
            overrideRoutes: routes,
            overrideStops: stops,
          ),
        ),
      ),
    );
    await tester.pump();

    // Outbound + Inbound merged into 1 entry + 1 special variant = 2 rows
    expect(find.text('2 條結果'), findsOneWidget);
    expect(find.text('特別班'), findsOneWidget);

    // Open main 680 entry -> defaults to Outbound (沙田市中心 → 中環碼頭)
    await tester.tap(find.text('沙田市中心 → 中環碼頭'));
    await tester.pump();
    expect(find.text('往中環 / 往沙田市中心', findRichText: true), findsOneWidget);

    // Toggle direction -> switches to Inbound (往沙田市中心 / 往中環)
    await tester.tap(find.byIcon(Icons.swap_horiz));
    await tester.pump();
    expect(find.text('往沙田市中心 / 往中環', findRichText: true), findsOneWidget);

    // Return to list and reopen 680 -> remembers Inbound direction
    await tester.tap(find.byTooltip('返回路線列表'));
    await tester.pump();
    await tester.tap(find.text('沙田市中心 → 中環碼頭'));
    await tester.pump();
    expect(find.text('往沙田市中心 / 往中環', findRichText: true), findsOneWidget);
  });

  testWidgets('Clear (X) button shows when field has text, clears text and results, and keeps focus', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
    });
    const stops = [
      DbStop(idx: 0, stopId: 'S0', nameZh: '安蔭', nameEn: 'On Yam', lat: 22.37, lng: 114.13, mask: 1),
      DbStop(idx: 1, stopId: 'S1', nameZh: '荃灣', nameEn: 'Tsuen Wan', lat: 22.37, lng: 114.12, mask: 1),
    ];
    const routes = [
      DbRoute(
        idx: 0,
        opCode: 0,
        mode: TransportMode.kmb,
        routeNo: '235',
        bound: 'O',
        serviceType: '1',
        origZh: '安蔭',
        destZh: '荃灣',
        jtMin: 30,
        stopIndices: [0, 1],
        fares: [5.1],
        gtfsId: 'KMB_235',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: (_, _) {},
            overrideRoutes: routes,
            overrideStops: stops,
          ),
        ),
      ),
    );
    await tester.pump();

    // Initially empty -> no clear button
    expect(find.byTooltip('清除搜尋'), findsNothing);

    // Enter query -> clear button appears and route opens
    await tester.enterText(find.byType(TextField), '235');
    await tester.pump();
    expect(find.byTooltip('清除搜尋'), findsOneWidget);
    expect(find.text('1 條結果'), findsOneWidget);

    // Tap clear -> clears text & results, keeps focus
    await tester.tap(find.byTooltip('清除搜尋'));
    await tester.pump();
    final tf = tester.widget<TextField>(find.byType(TextField));
    expect(tf.controller?.text, isEmpty);
    expect(tf.focusNode?.hasFocus, isTrue);
    expect(find.text('0 條結果'), findsOneWidget);
    expect(find.byTooltip('清除搜尋'), findsNothing);
  });

  testWidgets('Tapping 查看 or 等N條 on BBI bar opens RouteDetailScreen with BBI section expanded', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
      await AppPrefs.instance.setEcoDataSaver(true);
      await TransitDatabase.instance.ensureLoaded();
      await BbiRuleEngine.instance.ensureLoaded();
    });
    addTearDown(() async {
      await tester.runAsync(() => AppPrefs.instance.setEcoDataSaver(false));
    });

    final db = TransitDatabase.instance;
    final bbiMap = db.kmbBbi;
    // Find a KMB route with >8 BBI targets in one group so 等N條 appears too.
    late DbRoute targetRoute;
    for (final r in db.routes) {
      if (r.mode != TransportMode.kmb || r.serviceType != '1') continue;
      final groups = groupKmbBbiTargets(r.idx, bbiMap, db.routes);
      if (groups.any((g) => g.targets.length > 8)) {
        targetRoute = r;
        break;
      }
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: (_, _) {},
            initialQuery: targetRoute.routeNo,
            initialOperatorFilter: RouteOperatorFilter.kmb,
            overrideRoutes: db.routes,
            overrideStops: db.stops,
            overrideKmbBbi: bbiMap,
          ),
        ),
      ),
    );
    await tester.pump();
    if (find.text('查看').evaluate().isEmpty) {
      await tester.tap(find.text(targetRoute.routeNo).last);
      await tester.pump();
    }

    // 1. Tap 「查看」 directly -> pushes RouteDetailScreen with BBI section expanded
    expect(find.text('查看'), findsOneWidget);
    await tester.tap(find.text('查看'));
    await tester.pumpAndSettle();
    expect(find.byType(RouteDetailScreen), findsOneWidget);
    final detail1 = tester.widget<RouteDetailScreen>(find.byType(RouteDetailScreen));
    expect(detail1.initialExpandBbi, isTrue);
    expect(find.textContaining('搜尋可轉乘路線'), findsOneWidget);

    // Pop back
    Navigator.of(tester.element(find.byType(RouteDetailScreen))).pop();
    await tester.pumpAndSettle();

    // 2. Tap whole BBI bar (「轉乘優惠」 text) -> pushes RouteDetailScreen with BBI expanded
    await tester.tap(find.textContaining('轉乘優惠'));
    await tester.pumpAndSettle();
    expect(find.byType(RouteDetailScreen), findsOneWidget);
    final detailBar = tester.widget<RouteDetailScreen>(find.byType(RouteDetailScreen));
    expect(detailBar.initialExpandBbi, isTrue);
    expect(find.textContaining('搜尋可轉乘路線'), findsOneWidget);

    Navigator.of(tester.element(find.byType(RouteDetailScreen))).pop();
    await tester.pumpAndSettle();

    // 3. Tap expand chevron to expand inline, then tap 「等 N 條」 -> pushes RouteDetailScreen with BBI expanded
    await tester.tap(find.byKey(const Key('bbi_bar_expand_toggle')));
    await tester.pump();
    final moreFinder = find.textContaining(RegExp(r'^等 \d+ 條$'));
    expect(moreFinder, findsWidgets);
    await tester.tap(moreFinder.first);
    await tester.pumpAndSettle();
    expect(find.byType(RouteDetailScreen), findsOneWidget);
    final detail2 = tester.widget<RouteDetailScreen>(find.byType(RouteDetailScreen));
    expect(detail2.initialExpandBbi, isTrue);
    expect(find.textContaining('搜尋可轉乘路線'), findsOneWidget);
  });

  testWidgets('Smart sort orders results by nearest stop with GPS and hides distance without GPS', (tester) async {
    LocationService.clearCache();
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
    });

    // GPS at (22.3000, 114.1700)
    // Stop 0 (~1.2 km away), Stop 1 (~200 m away)
    const stops = [
      DbStop(idx: 0, stopId: 'FAR', nameZh: '遠站', nameEn: 'Far', lat: 22.3108, lng: 114.1700, mask: 1),
      DbStop(idx: 1, stopId: 'NEAR', nameZh: '近站', nameEn: 'Near', lat: 22.3018, lng: 114.1700, mask: 1),
    ];
    const routes = [
      DbRoute(
        idx: 0,
        opCode: 0,
        mode: TransportMode.kmb,
        routeNo: '10',
        bound: 'O',
        serviceType: '1',
        origZh: '遠總站',
        destZh: '市中心',
        jtMin: 30,
        stopIndices: [0],
        fares: [5.1],
        gtfsId: 'KMB_10',
      ),
      DbRoute(
        idx: 1,
        opCode: 0,
        mode: TransportMode.kmb,
        routeNo: '10X',
        bound: 'O',
        serviceType: '1',
        origZh: '近總站',
        destZh: '尖沙咀',
        jtMin: 20,
        stopIndices: [1],
        fares: [6.2],
        gtfsId: 'KMB_10X',
      ),
    ];

    // Without GPS: keeps original order (10 before 10X), no distance text
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            initialQuery: '10',
            overrideRoutes: routes,
            overrideStops: stops,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('最近站'), findsNothing);
    expect(
      tester.getTopLeft(find.text('遠總站 → 市中心')).dy,
      lessThan(tester.getTopLeft(find.text('近總站 → 尖沙咀')).dy),
    );

    // With GPS: sorts 10X (~200 米) before 10 (~1.2 公里)
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: LatLng(22.3000, 114.1700),
            onPickPlaceForPlanner: _noopPick,
            initialQuery: '10',
            overrideRoutes: routes,
            overrideStops: stops,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('最近站 200 米'), findsOneWidget);
    expect(find.textContaining('最近站 1.2 公里'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('近總站 → 尖沙咀')).dy,
      lessThan(tester.getTopLeft(find.text('遠總站 → 市中心')).dy),
    );
  });

  testWidgets('RouteDetailScreen BBI section uses distinct AppTokens style in light and dark', (tester) async {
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
    final kmbBbiRoute = db.routes.firstWhere(
      (r) =>
          r.mode == TransportMode.kmb &&
          r.stopIndices.length >= 2 &&
          db.kmbBbi.containsKey(r.idx) &&
          db.kmbBbi[r.idx]!.isNotEmpty,
    );

    for (final brightness in [Brightness.light, Brightness.dark]) {
      final tokens = brightness == Brightness.dark ? AppTokens.dark : AppTokens.light;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: RouteDetailScreen(
            route: kmbBbiRoute,
            onPickPlaceForPlanner: _noopPick,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final outerFinder = find.ancestor(
        of: find.byKey(const Key('route_detail_bbi_tile')),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.margin == const EdgeInsets.all(12) &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).borderRadius ==
                  BorderRadius.circular(12),
        ),
      );
      expect(outerFinder, findsOneWidget);
      final outer = tester.widget<Container>(outerFinder);
      final outerDec = outer.decoration! as BoxDecoration;
      expect(outerDec.color, tokens.infoBg);
      expect(outerDec.border, Border.all(color: tokens.infoBorder, width: 1));

      final accentFinder = find.ancestor(
        of: find.byKey(const Key('route_detail_bbi_tile')),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).border ==
                  Border(left: BorderSide(color: tokens.infoInk, width: 4)),
        ),
      );
      expect(accentFinder, findsOneWidget);

      final headerFinder = find.textContaining('轉乘優惠');
      expect(headerFinder, findsWidgets);
      final headerWidget = tester.widget<Text>(headerFinder.first);
      expect(headerWidget.style?.fontWeight, FontWeight.w700);
      expect(headerWidget.style?.color, tokens.infoInk);
    }
  });

  testWidgets('Shared BBI detail resolver populates kmbBbi-only routes (B1, B9, B9A, HK1) in RouteDetailScreen', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
      await AppPrefs.instance.setEcoDataSaver(true);
      await TransitDatabase.instance.ensureLoaded();
      await BbiRuleEngine.instance.ensureLoaded();
    });
    addTearDown(() async {
      await tester.runAsync(() => AppPrefs.instance.setEcoDataSaver(false));
    });

    final db = TransitDatabase.instance;
    final targetNos = {'B1', 'B9', 'B9A', 'HK1'};
    final kmbOnlyRoutes = [
      for (final r in db.routes)
        if (r.opCode == 0 &&
            targetNos.contains(r.routeNo) &&
            groupKmbBbiTargets(r.idx, db.kmbBbi, db.routes).isNotEmpty &&
            BbiRuleEngine.instance.getInterchangeInfoForRoute(r).isEmpty)
          r,
    ];
    expect(kmbOnlyRoutes.length, 6);
    for (final r in kmbOnlyRoutes) {
      final groups = resolveRouteBbiGroups(r, kmbBbi: db.kmbBbi, routes: db.routes);
      final detailItems = resolveRouteBbiDetailItems(r, kmbBbi: db.kmbBbi, routes: db.routes);
      expect(groups, isNotEmpty, reason: '${r.routeNo} search groups');
      expect(detailItems, isNotEmpty, reason: '${r.routeNo} detail items');
    }

    await tester.pumpWidget(
      MaterialApp(
        home: RouteDetailScreen(
          route: kmbOnlyRoutes.first,
          onPickPlaceForPlanner: _noopPick,
          initialExpandBbi: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('route_detail_bbi_tile')), findsOneWidget);
    expect(find.textContaining('搜尋可轉乘路線'), findsOneWidget);
  });

  testWidgets('RouteSearchTab preserves scroll offset when opening route detail and popping back', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
      await AppPrefs.instance.setEcoDataSaver(true);
    });
    addTearDown(() async {
      await tester.runAsync(() => AppPrefs.instance.setEcoDataSaver(false));
    });

    final stops = [
      for (var i = 0; i < 20; i++)
        DbStop(
          idx: i,
          stopId: 'S_$i',
          nameZh: '測試站 $i',
          nameEn: 'Test Stop $i',
          lat: 22.30 + i * 0.001,
          lng: 114.17,
          mask: 1,
        ),
    ];
    final stopIndices = [for (var i = 0; i < 20; i++) i];
    final fares = List<double>.filled(20, 5.0);
    final routes = [
      for (var i = 0; i < 25; i++)
        DbRoute(
          idx: i,
          opCode: 0,
          mode: TransportMode.kmb,
          routeNo: '${100 + i}',
          bound: 'O',
          serviceType: '1',
          origZh: '起點$i',
          destZh: '終點$i',
          jtMin: 20,
          stopIndices: stopIndices,
          fares: fares,
          gtfsId: 'KMB_${100 + i}',
        ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            overrideRoutes: routes,
            overrideStops: stops,
          ),
        ),
      ),
    );
    await tester.pump();

    final resultsListFinder =
        find.byKey(const PageStorageKey<String>('route_search_results_list'));
    expect(resultsListFinder, findsOneWidget);

    await tester.drag(resultsListFinder, const Offset(0, -400));
    await tester.pumpAndSettle();

    final resultsScrollable = find.descendant(
      of: resultsListFinder,
      matching: find.byType(Scrollable),
    );
    final offsetBefore =
        tester.state<ScrollableState>(resultsScrollable).position.pixels;
    expect(offsetBefore, greaterThan(100.0));

    // Open a visible route row (inline route view), then scroll stops & push RouteDetailScreen.
    final visibleRouteFinder = find.text('起點12 → 終點12');
    expect(visibleRouteFinder, findsOneWidget);
    await tester.tap(visibleRouteFinder);
    await tester.pumpAndSettle();

    final stopListFinder =
        find.byKey(const PageStorageKey<String>('route_search_stop_list'));
    expect(stopListFinder, findsOneWidget);
    await tester.drag(stopListFinder, const Offset(0, -300));
    await tester.pumpAndSettle();

    final stopScrollable = find.descendant(
      of: stopListFinder,
      matching: find.byType(Scrollable),
    );
    final stopOffsetBefore =
        tester.state<ScrollableState>(stopScrollable).position.pixels;
    expect(stopOffsetBefore, greaterThan(50.0));

    // Tap a visible stop to push RouteDetailScreen, then pop back.
    await tester.tap(find.text('測試站 10'));
    await tester.pumpAndSettle();
    expect(find.byType(RouteDetailScreen), findsOneWidget);

    Navigator.of(tester.element(find.byType(RouteDetailScreen))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(RouteDetailScreen), findsNothing);
    expect(
      tester.state<ScrollableState>(stopScrollable).position.pixels,
      closeTo(stopOffsetBefore, 1.0),
    );

    // Tap 返回路線列表 -> vertical results list stays at the same offset.
    await tester.tap(find.byTooltip('返回路線列表'));
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(resultsScrollable).position.pixels,
      closeTo(offsetBefore, 1.0),
    );
  });

  testWidgets('RouteSearchTab 全部 chip toggles all <-> none and lights up only when all modes selected', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPrefs.instance.ensureLoaded();
    });

    const stops = [
      DbStop(idx: 0, stopId: 'S0', nameZh: '總站A', nameEn: 'A', lat: 22.30, lng: 114.17, mask: 1),
      DbStop(idx: 1, stopId: 'S1', nameZh: '總站B', nameEn: 'B', lat: 22.31, lng: 114.18, mask: 2),
    ];
    const routes = [
      DbRoute(
        idx: 0,
        opCode: 0,
        mode: TransportMode.kmb,
        routeNo: '1',
        bound: 'O',
        serviceType: '1',
        origZh: '九巴起點',
        destZh: '九巴終點',
        jtMin: 20,
        stopIndices: [0, 1],
        fares: [5.0],
        gtfsId: 'KMB_1',
      ),
      DbRoute(
        idx: 1,
        opCode: 1,
        mode: TransportMode.ctb,
        routeNo: '2',
        bound: 'O',
        serviceType: '1',
        origZh: '城巴起點',
        destZh: '城巴終點',
        jtMin: 20,
        stopIndices: [1, 0],
        fares: [6.0],
        gtfsId: 'CTB_2',
      ),
    ];

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: _noopPick,
            overrideRoutes: routes,
            overrideStops: stops,
          ),
        ),
      ),
    );
    await tester.pump();

    Color chipBg(String label) {
      final container = tester.widget<Container>(
        find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Container &&
                w.decoration is BoxDecoration &&
                (w.decoration as BoxDecoration).borderRadius ==
                    BorderRadius.circular(17),
          ),
        ),
      );
      return (container.decoration! as BoxDecoration).color!;
    }

    // Initially all modes selected -> 全部 is ON and both routes show.
    expect(chipBg('全部'), AppTokens.light.ink);
    expect(chipBg('九巴'), AppTokens.light.ink);
    expect(find.text('2 條結果'), findsOneWidget);

    // Tap 全部 when all selected -> deselects all, shows empty-state text.
    await tester.tap(find.text('全部'));
    await tester.pump();
    expect(chipBg('全部'), AppTokens.light.surface);
    expect(chipBg('九巴'), AppTokens.light.surface);
    expect(chipBg('城巴'), AppTokens.light.surface);
    expect(find.text('0 條結果'), findsOneWidget);
    expect(find.text('找不到符合的路線，請嘗試其他路線號或總站名'), findsOneWidget);

    // Tap 全部 when none selected -> selects all again.
    await tester.tap(find.text('全部'));
    await tester.pump();
    expect(chipBg('全部'), AppTokens.light.ink);
    expect(chipBg('九巴'), AppTokens.light.ink);
    expect(find.text('2 條結果'), findsOneWidget);

    // Deselect 九巴 -> 全部 turns OFF (only ON when all modes selected); tapping 全部 re-selects all.
    await tester.tap(find.text('九巴').first);
    await tester.pump();
    expect(chipBg('全部'), AppTokens.light.surface);
    expect(chipBg('九巴'), AppTokens.light.surface);
    expect(chipBg('城巴'), AppTokens.light.ink);
    expect(find.text('1 條結果'), findsOneWidget);

    await tester.tap(find.text('全部'));
    await tester.pump();
    expect(chipBg('全部'), AppTokens.light.ink);
    expect(chipBg('九巴'), AppTokens.light.ink);
    expect(find.text('2 條結果'), findsOneWidget);
  });
}

void _noopPick(TransitPlace _, bool _) {}
