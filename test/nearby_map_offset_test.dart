import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/screens/nearby_map_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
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
}
