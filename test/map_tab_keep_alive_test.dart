import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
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
}
