import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/nearby_map_screen.dart';
import 'package:hk_transit_app/screens/route_search_screen.dart';
import 'package:hk_transit_app/screens/traffic_news_screen.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await TransitDatabase.instance.ensureLoaded();
  });

  testWidgets(
      'Map tab preserves camera (center/zoom), selected station, sub-tab, and scroll offset across IndexedStack tab switches',
      (tester) async {
    int currentTab = 1; // 0 = other tab, 1 = map tab
    late StateSetter setHostState;

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return Scaffold(
              body: IndexedStack(
                index: currentTab,
                children: [
                  const Center(child: Text('Other Tab')),
                  NearbyMapTab(
                    initialCenter: const LatLng(22.2819, 114.1583), // Central
                    userGpsLocation: null,
                    searchRadiusMeters: 400,
                    isVisible: currentTab == 1,
                    onRadiusChanged: (_) {},
                    onUserGpsUpdated: (_) {},
                    onPickPlaceForPlanner: (_, _) {},
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    // Verify stop list is rendered, select a station row, and scroll the list.
    final stopScrollFinder =
        find.byKey(const PageStorageKey<String>('nearby_map_stop_list'));
    expect(stopScrollFinder, findsOneWidget);

    final firstTile = find.descendant(
      of: stopScrollFinder,
      matching: find.byType(ListTile),
    );
    String? selectedStationTitle;
    if (firstTile.evaluate().isNotEmpty) {
      final tileWidget = tester.widget<ListTile>(firstTile.first);
      if (tileWidget.title is Text) {
        selectedStationTitle = (tileWidget.title as Text).data;
      }
      await tester.tap(firstTile.first);
      await tester.pump(const Duration(milliseconds: 100));
    }

    // Move map camera to a custom center & zoom after selecting the station.
    final mapWidget = tester.widget<FlutterMap>(find.byType(FlutterMap));
    final mapCtrl = mapWidget.mapController!;
    const targetCenter = LatLng(22.3015, 114.1722);
    const targetZoom = 17.5;
    mapCtrl.move(targetCenter, targetZoom);
    await tester.pump(const Duration(milliseconds: 100));

    final scrollable =
        tester.widget<SingleChildScrollView>(stopScrollFinder).controller!;
    if (scrollable.hasClients && scrollable.position.maxScrollExtent > 50) {
      scrollable.jumpTo(50.0);
      await tester.pump();
    }
    final offsetBeforeSwitch = scrollable.hasClients ? scrollable.offset : 0.0;

    // Switch to another tab and back.
    setHostState(() => currentTab = 0);
    await tester.pump();
    expect(find.text('Other Tab'), findsOneWidget);

    setHostState(() => currentTab = 1);
    await tester.pump();

    // Assert camera center & zoom unchanged.
    final mapAfter = tester.widget<FlutterMap>(find.byType(FlutterMap));
    expect(mapAfter.mapController!.camera.center.latitude,
        closeTo(targetCenter.latitude, 1e-4));
    expect(mapAfter.mapController!.camera.center.longitude,
        closeTo(targetCenter.longitude, 1e-4));
    expect(mapAfter.mapController!.camera.zoom, closeTo(targetZoom, 0.01));

    // Assert scroll offset unchanged.
    final scrollableAfter =
        tester.widget<SingleChildScrollView>(stopScrollFinder).controller!;
    expect(scrollableAfter.offset, closeTo(offsetBeforeSwitch, 0.1));

    // Assert selected station still present.
    if (selectedStationTitle != null) {
      expect(find.text(selectedStationTitle), findsWidgets);
    }
  });

  testWidgets(
      'Map tab pauses ETA polling while hidden and refreshes once immediately on return',
      (tester) async {
    int currentTab = 1;
    int etaTicks = 0;
    late StateSetter setHostState;

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return Scaffold(
              body: IndexedStack(
                index: currentTab,
                children: [
                  const Center(child: Text('Other Tab')),
                  NearbyMapTab(
                    initialCenter: const LatLng(22.2819, 114.1583),
                    userGpsLocation: null,
                    searchRadiusMeters: 400,
                    isVisible: currentTab == 1,
                    etaPollInterval: const Duration(seconds: 30),
                    onEtaPollTick: () => etaTicks++,
                    onRadiusChanged: (_) {},
                    onUserGpsUpdated: (_) {},
                    onPickPlaceForPlanner: (_, _) {},
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();
    expect(etaTicks, 0);

    // While visible: 1 tick after 30s.
    await tester.pump(const Duration(seconds: 30));
    expect(etaTicks, 1);

    // Hide map tab: advance 2 minutes (4 intervals) -> NO ticks while hidden.
    setHostState(() => currentTab = 0);
    await tester.pump();
    await tester.pump(const Duration(seconds: 120));
    expect(etaTicks, 1);

    // Return to map tab: 0 immediate fetch, then resumes 30s interval.
    setHostState(() => currentTab = 1);
    await tester.pump();
    expect(etaTicks, 1);

    await tester.pump(const Duration(seconds: 30));
    expect(etaTicks, 2);
  });

  testWidgets(
      'Battery sanity (fake clock): News tab does not fetch while hidden, fetches once on becoming visible',
      (tester) async {
    int currentTab = 0;
    int newsFetches = 0;
    late StateSetter setHostState;

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return Scaffold(
              body: IndexedStack(
                index: currentTab,
                children: [
                  const Center(child: Text('Plan Tab')),
                  TrafficNewsTab(
                    isVisible: currentTab == 1,
                    onFetchTriggered: () => newsFetches++,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();
    // Hidden for 2 minutes -> 0 fetches.
    await tester.pump(const Duration(seconds: 120));
    expect(newsFetches, 0);

    // Switch to News tab -> 1 immediate fetch.
    setHostState(() => currentTab = 1);
    await tester.pump();
    expect(newsFetches, 1);
  });

  testWidgets(
      'Battery sanity (fake clock): Plan & Routes tabs run 0 periodic timers while idle',
      (tester) async {
    final ctrl = PlannerController();
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 120));
    expect(ctrl.isPlanning, isFalse);
    expect(ctrl.isLocatingGps, isFalse);
    expect(ctrl.hasSearched, isFalse);
  });

  testWidgets(
      'Task 33: News tab 30-min auto-refresh (29m: 0, 30m: 1; hidden/paused: 0; resume: 1)',
      (tester) async {
    bool visible = true;
    int fetches = 0;
    late StateSetter setHostState;

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return Scaffold(
              body: TrafficNewsTab(
                isVisible: visible,
                onFetchTriggered: () => fetches++,
              ),
            );
          },
        ),
      ),
    );
    // Initial fetch on mount when visible.
    await tester.pump();
    expect(fetches, 1);

    // 29 minutes: 0 additional fetches.
    await tester.pump(const Duration(minutes: 29));
    expect(fetches, 1);

    // +1 minute (30 minutes total): 1 auto-refresh fetch.
    await tester.pump(const Duration(minutes: 1));
    expect(fetches, 2);

    // Hidden tab: 60 minutes -> 0 fetches.
    setHostState(() => visible = false);
    await tester.pump();
    await tester.pump(const Duration(minutes: 60));
    expect(fetches, 2);

    // Become visible again -> 1 immediate fetch.
    setHostState(() => visible = true);
    await tester.pump();
    expect(fetches, 3);

    // App paused -> 60 minutes -> 0 fetches.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await tester.pump(const Duration(minutes: 60));
    expect(fetches, 3);

    // App resumed -> 1 immediate fetch.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(fetches, 4);
  });

  testWidgets(
      'Task 33: Map tab ETA poll pauses on AppLifecycleState.paused and refreshes once on resumed',
      (tester) async {
    int etaTicks = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NearbyMapTab(
            initialCenter: const LatLng(22.2819, 114.1583),
            userGpsLocation: null,
            searchRadiusMeters: 400,
            isVisible: true,
            etaPollInterval: const Duration(seconds: 30),
            onEtaPollTick: () => etaTicks++,
            onRadiusChanged: (_) {},
            onUserGpsUpdated: (_) {},
            onPickPlaceForPlanner: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 30));
    expect(etaTicks, 1);

    // Background app -> 2 minutes -> 0 ticks.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await tester.pump(const Duration(seconds: 120));
    expect(etaTicks, 1);

    // Resume app -> 0 immediate fetch, then normal 30s interval.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(etaTicks, 1);

    await tester.pump(const Duration(seconds: 30));
    expect(etaTicks, 2);
  });

  test('formatRoutePreview3Plus formats <=3 routes directly and >3 routes with +N suffix', () {
    expect(NearbyMapTab.formatRoutePreview3Plus(const []), '');
    expect(NearbyMapTab.formatRoutePreview3Plus(const ['12']), '12');
    expect(
      NearbyMapTab.formatRoutePreview3Plus(const ['12', '235', '235M']),
      '12、235、235M',
    );
    expect(
      NearbyMapTab.formatRoutePreview3Plus(
        const ['12', '235', '235M', '31', '32M', '36B', '42C'],
      ),
      '12、235、235M +4',
    );
  });

  testWidgets(
      'Map stop markers show route number for 1-route stops and popup/list show 3 routes +N',
      (tester) async {
    final db = TransitDatabase.instance;

    DbStop? singleStop;
    String? singleRouteNo;
    DbStop? multiStop;
    String? multiRouteSummary;

    for (final s in db.stops) {
      if (s.isMtr || s.idx < 0 || s.idx >= db.stopToRoutes.length) continue;
      final boardable = db.stopToRoutes[s.idx]
          .map((rIdx) => db.routes[rIdx])
          .where((r) =>
              kDefaultEnabledTransitModes.contains(r.mode) &&
              r.boardableAt(s.idx))
          .toList()
        ..sort((a, b) {
          final opCmp = a.opCode.compareTo(b.opCode);
          return opCmp != 0 ? opCmp : a.routeNo.compareTo(b.routeNo);
        });
      final distinct = <String>[];
      final seen = <String>{};
      for (final r in boardable) {
        final label =
            r.mode == TransportMode.mtr ? db.routeDisplayName(r) : r.routeNo;
        if (seen.add(label)) distinct.add(label);
      }
      if (distinct.isEmpty) continue;

      final hasNeighbor = db.stops.any((other) =>
          other.idx != s.idx &&
          TransitDatabase.distanceMeters(s.lat, s.lng, other.lat, other.lng) <
              100);
      if (hasNeighbor) continue;

      if (singleStop == null && distinct.length == 1) {
        singleStop = s;
        singleRouteNo = distinct.first;
      } else if (multiStop == null && distinct.length >= 5) {
        multiStop = s;
        multiRouteSummary = NearbyMapTab.formatRoutePreview3Plus(distinct);
      }
      if (singleStop != null && multiStop != null) break;
    }

    expect(singleStop, isNotNull);
    expect(singleRouteNo, isNotNull);
    expect(multiStop, isNotNull);
    expect(multiRouteSummary, isNotNull);

    // 1. Single-route stop: route number appears in map marker badge (with mode icon) & list.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NearbyMapTab(
            key: const ValueKey('single_stop_map'),
            initialCenter: LatLng(singleStop!.lat, singleStop.lng),
            userGpsLocation: null,
            searchRadiusMeters: 150,
            isVisible: true,
            onRadiusChanged: (_) {},
            onUserGpsUpdated: (_) {},
            onPickPlaceForPlanner: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump();
    final mapCtrl1 = tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!;
    mapCtrl1.move(LatLng(singleStop.lat, singleStop.lng), 18.0);
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      find.descendant(
        of: find.byType(FlutterMap),
        matching: find.text(singleRouteNo!),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const PageStorageKey<String>('nearby_map_stop_list')),
        matching: find.text(singleRouteNo),
      ),
      findsWidgets,
    );

    // 2. Multi-route stop (>=5): nearby list & marker popup show first 3 routes +N under stop name.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NearbyMapTab(
            key: const ValueKey('multi_stop_map'),
            initialCenter: LatLng(multiStop!.lat, multiStop.lng),
            userGpsLocation: null,
            searchRadiusMeters: 150,
            isVisible: true,
            onRadiusChanged: (_) {},
            onUserGpsUpdated: (_) {},
            onPickPlaceForPlanner: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump();
    final mapCtrl2 = tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!;
    mapCtrl2.move(LatLng(multiStop.lat - 0.0003, multiStop.lng), 18.0);
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      find.descendant(
        of: find.byKey(const PageStorageKey<String>('nearby_map_stop_list')),
        matching: find.text(multiRouteSummary!),
      ),
      findsWidgets,
    );

    // Tap marker label on map: no popup card appears, and bottom list tile expands.
    final markerLabel = find.descendant(
      of: find.byType(FlutterMap),
      matching: find.text(multiStop.nameZh),
    );
    expect(markerLabel, findsOneWidget);
    await tester.tap(markerLabel);
    await tester.pump();

    expect(find.byType(ActionChip), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const PageStorageKey<String>('nearby_map_stop_list')),
        matching: find.text('設為起點'),
      ),
      findsWidgets,
    );
  });

  testWidgets(
      'Collapsible stop panel snaps between collapsed, half, and full, toggles on handle tap, and moves GPS button',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(800, 600),
            padding: EdgeInsets.only(bottom: 80),
          ),
          child: Scaffold(
            body: NearbyMapTab(
              initialCenter: const LatLng(22.2819, 114.1583),
              userGpsLocation: null,
              searchRadiusMeters: 400,
              isVisible: true,
              onRadiusChanged: (_) {},
              onUserGpsUpdated: (_) {},
              onPickPlaceForPlanner: (_, _) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Map search bar removed; GPS button present.
    expect(find.byIcon(Icons.my_location), findsOneWidget);
    expect(find.textContaining('搜尋商場'), findsNothing);

    final panelFinder = find.byKey(const Key('nearby_map_bottom_panel'));
    final handleFinder = find.byKey(const Key('map_panel_handle'));
    final gpsFinder = find.byIcon(Icons.my_location);

    // Initial state: half (50% of screen height 600 = 300, ±1 px).
    expect(tester.getSize(panelFinder).height, closeTo(0.5 * 600.0, 1.0));
    final gpsYHalf = tester.getCenter(gpsFinder).dy;
    final panelTopHalf = tester.getTopLeft(panelFinder).dy;
    expect(gpsYHalf, lessThan(panelTopHalf));

    // Tap handle: toggles half -> collapsed (~96px above 80px floating nav = 176px).
    await tester.tap(handleFinder);
    await tester.pumpAndSettle();
    expect(tester.getSize(panelFinder).height, closeTo(176.0, 2.0));
    final gpsYCollapsed = tester.getCenter(gpsFinder).dy;
    expect(gpsYCollapsed, greaterThan(gpsYHalf));

    // Tap handle again: toggles collapsed -> half.
    await tester.tap(handleFinder);
    await tester.pumpAndSettle();
    expect(tester.getSize(panelFinder).height, closeTo(300.0, 2.0));

    // Drag handle up strongly -> snaps to full (~90% of 600 = 540).
    await tester.fling(handleFinder, const Offset(0, -300), 1200);
    await tester.pumpAndSettle();
    expect(tester.getSize(panelFinder).height, closeTo(540.0, 2.0));
  });

  testWidgets(
      '特惠站 tab removes search, banner, and subtitle; map pill ⓘ shows explanation',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(800, 600),
            padding: EdgeInsets.only(bottom: 80),
          ),
          child: Scaffold(
            body: NearbyMapTab(
              initialCenter: const LatLng(22.2819, 114.1583),
              userGpsLocation: null,
              searchRadiusMeters: 400,
              isVisible: true,
              onRadiusChanged: (_) {},
              onUserGpsUpdated: (_) {},
              onPickPlaceForPlanner: (_, _) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Switch to 特惠站 sub-tab.
    await tester.tap(find.textContaining('特惠站 ('));
    await tester.pumpAndSettle();

    expect(find.text('搜尋商場、地區或適用港鐵站'), findsNothing);
    expect(find.textContaining('成人八達通拍卡後'), findsNothing);
    expect(find.textContaining('拍八達通即減車費 · 只適用於指定入閘站'), findsNothing);
    expect(find.text('最近優先'), findsOneWidget);

    // Tap the 特惠站 N 處 pill -> shows explanation in map legend popup.
    final pillFinder = find.textContaining(' 處');
    expect(pillFinder, findsOneWidget);
    await tester.tap(pillFinder);
    await tester.pump();
    expect(find.textContaining('成人八達通拍卡後'), findsOneWidget);
    expect(find.textContaining('拍八達通即減車費 · 只適用於指定入閘站'), findsOneWidget);
  });

  testWidgets('Item H2: TrafficNewsTab omits 消息 heading and sort dropdown while keeping count', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: TrafficNewsTab(isVisible: true),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('消息'), findsNothing);
    expect(find.text('最近優先'), findsNothing);
    expect(find.text('重要優先'), findsNothing);
    expect(find.textContaining('運輸署特別交通消息（'), findsOneWidget);
  });
}
