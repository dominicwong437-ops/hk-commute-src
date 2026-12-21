import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/walk_leg_map_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/ped_route_service.dart';
import 'package:hk_transit_app/widgets/hk_map_tiles.dart';
import 'package:hk_transit_app/widgets/route_leg_timeline.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void _noopPick(TransitPlace _, bool _) {}

RouteOption _buildTestOption({required List<RouteLeg> legs}) {
  final totalMin = legs.fold<int>(0, (s, l) => s + l.durationMin);
  return RouteOption(
    id: 'test_walk_option',
    title: '步行路線測試',
    legs: legs,
    totalTimeMin: totalMin,
    originalAdultFare: 0,
    discountedAdultFare: 0,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    await AppPrefs.instance.setEcoDataSaver(true);
  });

  testWidgets(
    'tapping a 300 m walk opens WalkLegMapScreen with zoom <= maxNativeZoom and preserves scroll on pop',
    (tester) async {
      final scrollCtrl = ScrollController();
      addTearDown(scrollCtrl.dispose);

      // ~300 m straight walk (0.0027 deg lat ~ 300 m)
      final walk300m = RouteLeg(
        mode: TransportMode.walk,
        routeNo: '步行',
        routeDisplay: '步行',
        fromName: '中環站',
        toName: '交易廣場',
        stopsCount: 0,
        durationMin: 4,
        adultFare: 0,
        note: '行人天橋',
        walkMin: 4,
        walkMeters: 300,
        fromLat: 22.2819,
        fromLng: 114.1580,
        toLat: 22.2846,
        toLng: 114.1580,
      );

      final opt = _buildTestOption(legs: [walk300m]);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          home: Scaffold(
            body: ListView(
              controller: scrollCtrl,
              children: [
                const SizedBox(height: 160),
                RouteLegTimeline(
                  route: opt,
                  passengerType: PassengerType.adult,
                  paymentMethod: PaymentMethod.octopus,
                  depTime: DateTime(2026, 6, 1, 10, 0),
                  isCustomDeparture: false,
                  etaChecked: false,
                  totalDiscount: 0,
                  walkBeforeFirstTransit: 4,
                  firstLegMatch: null,
                  userGpsLocation: null,
                  onPickPlaceForPlanner: _noopPick,
                ),
                const SizedBox(height: 600),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      scrollCtrl.jumpTo(120);
      await tester.pump();
      expect(scrollCtrl.offset, 120);

      final walkFinder = find.textContaining('步行 4 分鐘');
      expect(walkFinder, findsOneWidget);

      await tester.tap(walkFinder);
      await tester.pumpAndSettle();

      expect(find.byType(WalkLegMapScreen), findsOneWidget);
      final mapWidget = tester.widget<FlutterMap>(find.byType(FlutterMap));
      expect(
        mapWidget.mapController!.camera.zoom,
        lessThanOrEqualTo(HkMapTiles.maxNativeZoom),
      );

      final markerLayer = tester.widget<MarkerLayer>(find.byType(MarkerLayer));
      expect(markerLayer.markers.length, 2);

      final polylineLayer =
          tester.widget<PolylineLayer>(find.byType(PolylineLayer));
      expect(polylineLayer.polylines.length, 1);

      expect(find.text('概略步行路線（直線示意）'), findsOneWidget);
      expect(find.text('中環站 → 交易廣場'), findsOneWidget);
      expect(find.text('約 4 分鐘 · 約 300 米'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(WalkLegMapScreen), findsNothing);
      expect(find.byType(RouteLegTimeline), findsOneWidget);
      expect(scrollCtrl.offset, 120);
    },
  );

  testWidgets(
    '25 m walks, missing/identical coords, and same-station transfers do nothing on tap',
    (tester) async {
      // ~25 m straight distance
      final walk25m = RouteLeg(
        mode: TransportMode.walk,
        routeNo: '步行',
        routeDisplay: '步行',
        fromName: 'A 巴士站',
        toName: 'B 巴士站',
        stopsCount: 0,
        durationMin: 1,
        adultFare: 0,
        note: '過馬路',
        walkMin: 1,
        walkMeters: 25,
        fromLat: 22.2819,
        fromLng: 114.1580,
        toLat: 22.28212,
        toLng: 114.1580,
      );
      final walkNoCoords = RouteLeg(
        mode: TransportMode.walk,
        routeNo: '步行',
        routeDisplay: '步行',
        fromName: '旺角東站',
        toName: '新世紀廣場',
        stopsCount: 0,
        durationMin: 3,
        adultFare: 0,
        note: '地面步行',
        walkMin: 3,
        walkMeters: 210,
      );
      final sameStationTransfer = RouteLeg(
        mode: TransportMode.walk,
        routeNo: '步行',
        routeDisplay: '步行',
        fromName: '中環站',
        toName: '中環站(港鐵)',
        stopsCount: 0,
        durationMin: 2,
        adultFare: 0,
        note: '站內通道',
        walkMin: 2,
        walkMeters: 120,
        fromLat: 22.2819,
        fromLng: 114.1580,
        toLat: 22.2828,
        toLng: 114.1580,
      );

      expect(walk25m.hasWalkMap, isFalse);
      expect(walkNoCoords.hasWalkMap, isFalse);
      expect(sameStationTransfer.hasWalkMap, isFalse);

      final opt = _buildTestOption(
        legs: [walk25m, walkNoCoords, sameStationTransfer],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: RouteLegTimeline(
                route: opt,
                passengerType: PassengerType.adult,
                paymentMethod: PaymentMethod.octopus,
                depTime: DateTime(2026, 6, 1, 10, 0),
                isCustomDeparture: false,
                etaChecked: false,
                totalDiscount: 0,
                walkBeforeFirstTransit: 6,
                firstLegMatch: null,
                userGpsLocation: null,
                onPickPlaceForPlanner: _noopPick,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.bySemanticsLabel('查看步行路線'), findsNothing);

      await tester.tap(find.textContaining('步行 1 分鐘'));
      await tester.pumpAndSettle();
      expect(find.byType(WalkLegMapScreen), findsNothing);

      await tester.tap(find.textContaining('步行 3 分鐘'));
      await tester.pumpAndSettle();
      expect(find.byType(WalkLegMapScreen), findsNothing);

      await tester.tap(find.textContaining('步行 2 分鐘'));
      await tester.pumpAndSettle();
      expect(find.byType(WalkLegMapScreen), findsNothing);
    },
  );

  testWidgets(
    'zoom + and - buttons have >=48dp targets, change controller zoom, clamp at min/maxNativeZoom, and tolerate tile errors',
    (tester) async {
      final ctrl = MapController();
      addTearDown(ctrl.dispose);

      // ~100 m short walk: initial CameraFit clamps to <= 17, while + button can still reach 18
      final short100mLeg = RouteLeg(
        mode: TransportMode.walk,
        routeNo: '步行',
        routeDisplay: '步行',
        fromName: '灣仔站',
        toName: '修頓球場',
        stopsCount: 0,
        durationMin: 2,
        adultFare: 0,
        note: '',
        walkMin: 2,
        walkMeters: 100,
        fromLat: 22.2775,
        fromLng: 114.1731,
        toLat: 22.2784,
        toLng: 114.1731,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: WalkLegMapScreen(
            leg: short100mLeg,
            mapController: ctrl,
            // No tileLayerOverride here so TileLayer loads & receives HTTP 400 under test binding
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('概略步行路線（直線示意）'), findsOneWidget);
      expect(
        ctrl.camera.zoom,
        lessThanOrEqualTo(17.0),
      );

      final zoomInBtn = find.bySemanticsLabel('放大');
      final zoomOutBtn = find.bySemanticsLabel('縮小');
      expect(zoomInBtn, findsOneWidget);
      expect(zoomOutBtn, findsOneWidget);
      expect(tester.getSize(zoomInBtn).width, greaterThanOrEqualTo(48));
      expect(tester.getSize(zoomInBtn).height, greaterThanOrEqualTo(48));
      expect(tester.getSize(zoomOutBtn).width, greaterThanOrEqualTo(48));
      expect(tester.getSize(zoomOutBtn).height, greaterThanOrEqualTo(48));

      // Zoom out once from clamped initial zoom
      final initialZoom = ctrl.camera.zoom;
      await tester.tap(zoomOutBtn);
      await tester.pump();
      expect(ctrl.camera.zoom, closeTo(initialZoom - 1.0, 1e-6));

      // Zoom back in and exceed 17 -> reaches & clamps at HkMapTiles.maxNativeZoom (18)
      await tester.tap(zoomInBtn);
      await tester.pump();
      await tester.tap(zoomInBtn);
      await tester.pump();
      await tester.tap(zoomInBtn);
      await tester.pump();
      expect(ctrl.camera.zoom, HkMapTiles.maxNativeZoom);

      // Zoom out repeatedly -> clamped at HkMapTiles.minZoom
      for (var i = 0; i < 12; i++) {
        await tester.tap(zoomOutBtn);
        await tester.pump();
      }
      expect(ctrl.camera.zoom, HkMapTiles.minZoom);
    },
  );

  testWidgets(
    'info card shows 實際行人路路線 when PedRouteService returns a polyline',
    (tester) async {
      PedRouteService.instance.resetForTesting();
      final client = MockClient((_) async {
        return http.Response(
          '{"routes":{"features":[{"attributes":{"Total_Length":310.0},'
          '"geometry":{"paths":[[[114.1580,22.2819,10.0],'
          '[114.1580,22.2832,12.0],[114.1580,22.2846,14.0]]]}}]}}',
          200,
        );
      });
      PedRouteService.instance.setTestOverrides(
        client: client,
        dirProvider: () async => throw const FileSystemException('no disk'),
      );
      addTearDown(PedRouteService.instance.resetForTesting);
      final pts = await PedRouteService.instance.getWalkPolyline(
        fromLat: 22.2819,
        fromLng: 114.1580,
        toLat: 22.2846,
        toLng: 114.1580,
        shownMeters: 300,
      );
      expect(pts, isNotNull);

      final walk300m = RouteLeg(
        mode: TransportMode.walk,
        routeNo: '步行',
        routeDisplay: '步行',
        fromName: '中環站',
        toName: '交易廣場',
        stopsCount: 0,
        durationMin: 4,
        adultFare: 0,
        note: '行人天橋',
        walkMin: 4,
        walkMeters: 300,
        fromLat: 22.2819,
        fromLng: 114.1580,
        toLat: 22.2846,
        toLng: 114.1580,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          home: WalkLegMapScreen(
            leg: walk300m,
            tileLayerOverride: const SizedBox.shrink(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('實際行人路路線'), findsOneWidget);
      expect(find.text('概略步行路線（直線示意）'), findsNothing);
    },
  );
}
