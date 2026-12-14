import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/nearby_map_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/map_marker_clusterer.dart';
import 'package:hk_transit_app/services/stop_merger.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('offsetCenterForBottomPanel handles collapsed, half, full, and drag panel heights', () {
    const target = LatLng(22.3260, 114.1700);
    const availH = 800.0;
    const collapsedH = 72.0;
    const halfH = availH * 0.45;
    const fullH = availH * 0.90;
    const dragH = 512.0;

    expect(offsetCenterForBottomPanel(target, 16.0, 0.0), target);

    final collapsed = offsetCenterForBottomPanel(target, 16.0, collapsedH);
    final half = offsetCenterForBottomPanel(target, 16.0, halfH);
    final drag = offsetCenterForBottomPanel(target, 16.0, dragH);
    final full = offsetCenterForBottomPanel(target, 16.0, fullH);

    expect(collapsed.latitude, lessThan(target.latitude));
    expect(half.latitude, lessThan(collapsed.latitude));
    expect(drag.latitude, lessThan(half.latitude));
    expect(full.latitude, lessThan(drag.latitude));

    expect((target.latitude - half.latitude) / (target.latitude - collapsed.latitude), closeTo(halfH / collapsedH, 1e-6));
    expect((target.latitude - drag.latitude) / (target.latitude - half.latitude), closeTo(dragH / halfH, 1e-6));
    expect((target.latitude - full.latitude) / (target.latitude - half.latitude), closeTo(fullH / halfH, 1e-6));
  });

  testWidgets('NearbyMapTab bottom panel height updates on drag and snap', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      await AppPrefs.instance.ensureLoaded();
      await TransitDatabase.instance.ensureLoaded();
    });

    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 390,
            height: 800,
            child: NearbyMapTab(
              initialCenter: const LatLng(22.3260, 114.1700),
              userGpsLocation: null,
              searchRadiusMeters: 500.0,
              initialBottomTab: 0,
              isVisible: true,
              onRadiusChanged: (_) {},
              onUserGpsUpdated: (_) {},
              onPickPlaceForPlanner: (_, __) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final panelFinder = find.byKey(const Key('nearby_map_bottom_panel'));
    expect(panelFinder, findsOneWidget);
    final halfHeight = tester.getSize(panelFinder).height;
    expect(halfHeight, closeTo(400.0, 5.0)); // 50% of 800px screen

    // Drag panel handle down to collapse
    await tester.dragFrom(
      tester.getRect(panelFinder).topCenter + const Offset(0, 12),
      const Offset(0, 260),
    );
    await tester.pumpAndSettle();
    final collapsedHeight = tester.getSize(panelFinder).height;
    expect(collapsedHeight, lessThan(halfHeight));

    // Drag panel handle up to expand
    await tester.dragFrom(
      tester.getRect(panelFinder).topCenter + const Offset(0, 12),
      const Offset(0, -500),
    );
    await tester.pumpAndSettle();
    final expandedHeight = tester.getSize(panelFinder).height;
    expect(expandedHeight, greaterThan(halfHeight));
  });

  testWidgets('tapping stop marker does not show popup card and list tile exposes planner actions', (tester) async {
    await tester.runAsync(() async {
      await AppPrefs.instance.ensureLoaded();
      await TransitDatabase.instance.ensureLoaded();
    });

    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    Object? pickedPlace;
    bool? pickedIsOrigin;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 390,
            height: 800,
            child: NearbyMapTab(
              initialCenter: const LatLng(22.3260, 114.1700),
              userGpsLocation: null,
              searchRadiusMeters: 500.0,
              initialBottomTab: 0,
              isVisible: true,
              onRadiusChanged: (_) {},
              onUserGpsUpdated: (_) {},
              onPickPlaceForPlanner: (place, isOrigin) {
                pickedPlace = place;
                pickedIsOrigin = isOrigin;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // No popup card ActionChip on map overlay
    expect(find.byType(ActionChip), findsNothing);

    // Bottom list tile expands on tap and exposes 設為起點 / 設為目的地
    final firstTile = find.descendant(
      of: find.byKey(const Key('nearby_map_bottom_panel')),
      matching: find.byIcon(Icons.expand_more),
    ).first;
    await tester.tap(firstTile);
    await tester.pump();

    expect(find.byType(ActionChip), findsNothing);
    final originBtn = find.descendant(
      of: find.byKey(const Key('nearby_map_bottom_panel')),
      matching: find.text('設為起點'),
    );
    final destBtn = find.descendant(
      of: find.byKey(const Key('nearby_map_bottom_panel')),
      matching: find.text('設為目的地'),
    );
    expect(originBtn, findsWidgets);
    expect(destBtn, findsWidgets);

    await tester.tap(originBtn.first);
    await tester.pump();
    expect(pickedPlace, isNotNull);
    expect(pickedIsOrigin, isTrue);

    await tester.tap(destBtn.first);
    await tester.pump();
    expect(pickedIsOrigin, isFalse);
  });

  testWidgets('NearbyMapTab initial camera places target at visible-area center and pure drag does not move camera', (tester) async {
    await tester.runAsync(() async {
      await AppPrefs.instance.ensureLoaded();
      await TransitDatabase.instance.ensureLoaded();
    });

    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    const target = LatLng(22.3260, 114.1700);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 390,
            height: 800,
            child: NearbyMapTab(
              initialCenter: target,
              userGpsLocation: null,
              searchRadiusMeters: 500.0,
              initialBottomTab: 0,
              isVisible: true,
              onRadiusChanged: (_) {},
              onUserGpsUpdated: (_) {},
              onPickPlaceForPlanner: (_, __) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final mapWidget = tester.widget<FlutterMap>(find.byType(FlutterMap));
    final ctrl = mapWidget.mapController!;
    final panelFinder = find.byKey(const Key('nearby_map_bottom_panel'));
    final panelH = tester.getSize(panelFinder).height;
    final expectedVisibleCenterY = (800.0 - panelH) / 2.0;

    final sp = ctrl.camera.latLngToScreenOffset(target);
    expect(sp.dx, closeTo(195.0, 2.0));
    expect(sp.dy, closeTo(expectedVisibleCenterY, 2.0));

    // Verify at zooms 13, 15, 17 with collapsed/half/full panel heights
    for (final z in [13.0, 15.0, 17.0]) {
      for (final ph in [120.0, 400.0, 680.0]) {
        ctrl.move(offsetCenterForBottomPanel(target, z, ph), z);
        await tester.pump();
        final pt = ctrl.camera.latLngToScreenOffset(target);
        expect(pt.dx, closeTo(195.0, 2.0), reason: 'z=$z ph=$ph');
        expect(pt.dy, closeTo((800.0 - ph) / 2.0, 2.0), reason: 'z=$z ph=$ph');
      }
    }

    // Pure drag of the panel does not move the camera
    final beforeDragCenter = ctrl.camera.center;
    final gesture = await tester.startGesture(
      tester.getRect(panelFinder).topCenter + const Offset(0, 12),
    );
    await gesture.moveBy(const Offset(0, 120));
    await tester.pump();
    expect(ctrl.camera.center.latitude, closeTo(beforeDragCenter.latitude, 1e-7));
    expect(ctrl.camera.center.longitude, closeTo(beforeDragCenter.longitude, 1e-7));
    await gesture.up();
    await tester.pumpAndSettle();

    // Target zoom differs from current zoom (14.0 -> 16.5)
    const target2 = LatLng(22.3305, 114.1755);
    ctrl.move(target, 14.0);
    await tester.pump();
    expect(ctrl.camera.zoom, closeTo(14.0, 0.01));
    final panelHAfter = tester.getSize(panelFinder).height;
    ctrl.move(offsetCenterForBottomPanel(target2, 16.5, panelHAfter), 16.5);
    await tester.pump();
    final ptDiffZoom = ctrl.camera.latLngToScreenOffset(target2);
    expect(ptDiffZoom.dx, closeTo(195.0, 2.0));
    expect(ptDiffZoom.dy, closeTo((800.0 - panelHAfter) / 2.0, 2.0));
  });

  testWidgets('ISSUE 4: tapping 沙田市中心 then 沙田站 centers drawn marker at visible-area center', (tester) async {
    await tester.runAsync(() async {
      await AppPrefs.instance.ensureLoaded();
      await TransitDatabase.instance.ensureLoaded();
    });

    const vp = Size(360, 780); // 1080x2340 @ dpr=3
    tester.view.physicalSize = vp;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: vp.width,
            height: vp.height,
            child: NearbyMapTab(
              initialCenter: const LatLng(22.3820, 114.1880),
              userGpsLocation: null,
              searchRadiusMeters: 400.0,
              initialBottomTab: 0,
              isVisible: true,
              onRadiusChanged: (_) {},
              onUserGpsUpdated: (_) {},
              onPickPlaceForPlanner: (_, __) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final mapWidget = tester.widget<FlutterMap>(find.byType(FlutterMap));
    final ctrl = mapWidget.mapController!;
    final panelFinder = find.byKey(const Key('nearby_map_bottom_panel'));

    // Find 沙田市中心 and 沙田 (MTR) tiles in the list
    final dynamic state = tester.state(find.byType(NearbyMapTab));
    for (final label in ['沙田市中心', '沙田']) {
      final tileFinder = find.text(label);
      expect(tileFinder, findsWidgets, reason: 'Missing tile $label');
      final movesBefore = state.debugCameraMoveCount as int;
      final panelHBefore = tester.getSize(panelFinder).height;
      await tester.ensureVisible(tileFinder.first);
      await tester.tap(tileFinder.first);
      await tester.pumpAndSettle();
      final movesAfter = state.debugCameraMoveCount as int;
      final panelHAfter = tester.getSize(panelFinder).height;
      expect(movesAfter - movesBefore, 1, reason: '$label camera moves');

      final markersLayer = tester.widget<MarkerLayer>(find.byType(MarkerLayer).last);
      final visibleCenter = Offset(vp.width / 2.0, (vp.height - panelHAfter) / 2.0);
      debugPrint('ISSUE4_TAP[$label] zoom=${ctrl.camera.zoom} camCenter=${ctrl.camera.center} panelH=$panelHBefore->$panelHAfter visibleCenter=$visibleCenter');

      // Find the drawn marker nearest to visibleCenter
      double bestDist = 1e9;
      for (final m in markersLayer.markers) {
        final scr = ctrl.camera.latLngToScreenOffset(m.point);
        final d = (scr - visibleCenter).distance;
        if (d < bestDist) bestDist = d;
      }
      expect(bestDist, lessThanOrEqualTo(2.0), reason: '$label drawn marker within 2px');
    }
  });

  testWidgets('ISSUE 4: clusterAnchor centers multi-cluster MTR cell at zooms 15/16.5/17.5 and half/collapsed/full', (tester) async {
    const bus = DbStop(idx: 1, stopId: 'BUS_1', nameZh: '巴士站', nameEn: 'Bus', lat: 22.3820, lng: 114.1880, mask: 1);
    const mtr = DbStop(idx: 2, stopId: 'SHT', nameZh: '沙田', nameEn: 'Sha Tin', lat: 22.38218, lng: 114.18818, mask: 4);
    final cBus = StopCluster(stops: const [bus], lat: bus.lat, lng: bus.lng, minDistM: 10);
    final cMtr = StopCluster(stops: const [mtr], lat: mtr.lat, lng: mtr.lng, minDistM: 25);

    const vp = Size(360, 780);
    tester.view.physicalSize = vp;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final ctrl = MapController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: vp.width,
            height: vp.height,
            child: FlutterMap(
              mapController: ctrl,
              options: const MapOptions(
                initialCenter: LatLng(22.3820, 114.1880),
                initialZoom: 15.0,
              ),
              children: const [],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    for (final z in [15.0, 16.5, 17.5]) {
      final cellCenter = LatLng((cBus.lat + cMtr.lat) / 2, (cBus.lng + cMtr.lng) / 2);
      final item = MapMarkerItem(
        cluster: cMtr,
        memberClusters: [cMtr, cBus],
        point: cellCenter,
        bounds: LatLngBounds.fromPoints([LatLng(cBus.lat, cBus.lng), LatLng(cMtr.lat, cMtr.lng)]),
        boardableRouteCount: 1,
        importance: 100,
        showLabel: false,
      );
      final anchor = NearbyMapTab.clusterAnchor(cMtr, [item]);
      expect(anchor.latitude, closeTo(cellCenter.latitude, 1e-7));
      expect(anchor.longitude, closeTo(cellCenter.longitude, 1e-7));

      for (final panelH in [120.0, 390.0, 702.0]) {
        ctrl.move(offsetCenterForBottomPanel(anchor, z, panelH), z);
        await tester.pump();
        final scr = ctrl.camera.latLngToScreenOffset(item.point);
        expect(scr.dx, closeTo(vp.width / 2.0, 2.0), reason: 'z=$z panelH=$panelH');
        expect(scr.dy, closeTo((vp.height - panelH) / 2.0, 2.0), reason: 'z=$z panelH=$panelH');
      }
    }
  });

  testWidgets('Panel height formula vs actual RenderBox across 360x640, 360x800, 412x915', (tester) async {
    await tester.runAsync(() async {
      await AppPrefs.instance.ensureLoaded();
      await TransitDatabase.instance.ensureLoaded();
    });

    for (final vp in const [Size(360, 640), Size(360, 800), Size(412, 915)]) {
      tester.view.physicalSize = vp;
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: vp.width,
              height: vp.height,
              child: NearbyMapTab(
                initialCenter: const LatLng(22.3820, 114.1880),
                userGpsLocation: null,
                searchRadiusMeters: 400.0,
                initialBottomTab: 0,
                isVisible: true,
                onRadiusChanged: (_) {},
                onUserGpsUpdated: (_) {},
                onPickPlaceForPlanner: (_, __) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final panelFinder = find.byKey(const Key('nearby_map_bottom_panel'));
      final initialH = tester.getSize(panelFinder).height;
      final collapsedFormula = (96.0).clamp(80.0, vp.height * 0.45);
      final halfFormula = (vp.height * 0.50).clamp(collapsedFormula + 40.0, vp.height * 0.75);
      final fullFormula = (vp.height * 0.90).clamp(halfFormula + 40.0, vp.height);
      debugPrint('PANEL_H vp=${vp.width.toInt()}x${vp.height.toInt()} initial=$initialH collapsedFormula=$collapsedFormula halfFormula=$halfFormula fullFormula=$fullFormula');
      expect(initialH, closeTo(halfFormula, 0.5));
    }
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  testWidgets('NearbyMapTab splits opposite-bearing roadside stops into 2 clusters', (tester) async {
    final s0 = DbStop(idx: 0, stopId: 'R_N', nameZh: '測試大道', nameEn: 'Test Rd', lat: 22.30000, lng: 114.17000, mask: 1);
    final s1 = DbStop(idx: 1, stopId: 'R_N_NEXT', nameZh: '北行下站', nameEn: 'N Next', lat: 22.30200, lng: 114.17000, mask: 1);
    final s2 = DbStop(idx: 2, stopId: 'R_S', nameZh: '測試大道', nameEn: 'Test Rd', lat: 22.30000, lng: 114.17020, mask: 1);
    final s3 = DbStop(idx: 3, stopId: 'R_S_NEXT', nameZh: '南行下站', nameEn: 'S Next', lat: 22.29800, lng: 114.17020, mask: 1);
    final s4 = DbStop(idx: 4, stopId: 'R_N_PREV', nameZh: '北行前站', nameEn: 'N Prev', lat: 22.29800, lng: 114.17000, mask: 1);
    final s5 = DbStop(idx: 5, stopId: 'R_S_PREV', nameZh: '南行前站', nameEn: 'S Prev', lat: 22.30200, lng: 114.17020, mask: 1);
    TransitDatabase.instance.seedForTest(
      stops: [s0, s1, s2, s3, s4, s5],
      routes: [
        DbRoute(
          idx: 0, opCode: 0, mode: TransportMode.kmb, routeNo: '1', bound: 'O',
          serviceType: '1', origZh: 'A', destZh: 'B', jtMin: 10,
          stopIndices: [4, 0, 1], fares: const [], holidayFares: const [],
          gtfsId: '', schedules: const [],
        ),
        DbRoute(
          idx: 1, opCode: 0, mode: TransportMode.kmb, routeNo: '1', bound: 'I',
          serviceType: '1', origZh: 'B', destZh: 'A', jtMin: 10,
          stopIndices: [5, 2, 3], fares: const [], holidayFares: const [],
          gtfsId: '', schedules: const [],
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 800,
            child: NearbyMapTab(
              initialCenter: const LatLng(22.30000, 114.17010),
              userGpsLocation: null,
              searchRadiusMeters: 100.0,
              initialBottomTab: 0,
              isVisible: true,
              onRadiusChanged: (_) {},
              onUserGpsUpdated: (_) {},
              onPickPlaceForPlanner: (_, __) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('附近車站 (2)'), findsOneWidget);
  });
}
