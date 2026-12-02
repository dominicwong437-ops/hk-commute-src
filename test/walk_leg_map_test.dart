import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/walk_leg_map_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/widgets/route_leg_timeline.dart';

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
    'tapping coordinate-bearing walk leg opens WalkLegMapScreen with 2 markers and preserves scroll on pop',
    (tester) async {
      final scrollCtrl = ScrollController();
      addTearDown(scrollCtrl.dispose);

      final walkWithCoords = RouteLeg(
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
        walkMeters: 280,
        fromLat: 22.2819,
        fromLng: 114.1580,
        toLat: 22.2836,
        toLng: 114.1578,
      );

      final opt = _buildTestOption(legs: [walkWithCoords]);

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
      expect(find.byType(FlutterMap), findsOneWidget);

      final markerLayer =
          tester.widget<MarkerLayer>(find.byType(MarkerLayer));
      expect(markerLayer.markers.length, 2);

      final polylineLayer =
          tester.widget<PolylineLayer>(find.byType(PolylineLayer));
      expect(polylineLayer.polylines.length, 1);

      expect(find.text('概略步行路線（直線示意）'), findsOneWidget);
      expect(find.text('中環站 → 交易廣場'), findsOneWidget);
      expect(find.text('約 4 分鐘 · 約 280 米'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(WalkLegMapScreen), findsNothing);
      expect(find.byType(RouteLegTimeline), findsOneWidget);
      expect(scrollCtrl.offset, 120);
    },
  );

  testWidgets(
    'walk legs without coordinates and 0-min same-stop transfers are non-tappable without error',
    (tester) async {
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
      final sameStopTransfer = RouteLeg(
        mode: TransportMode.walk,
        routeNo: '轉車',
        routeDisplay: '同站候車',
        fromName: '紅磡站',
        toName: '紅磡站',
        stopsCount: 0,
        durationMin: 5,
        adultFare: 0,
        note: '同站轉乘，約等 5 分鐘',
        isTransferLeg: true,
        walkMin: 0,
        walkMeters: 0,
      );

      final opt = _buildTestOption(legs: [walkNoCoords, sameStopTransfer]);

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
                walkBeforeFirstTransit: 3,
                firstLegMatch: null,
                userGpsLocation: null,
                onPickPlaceForPlanner: _noopPick,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.textContaining('步行 3 分鐘'));
      await tester.pumpAndSettle();
      expect(find.byType(WalkLegMapScreen), findsNothing);

      await tester.tap(find.textContaining('同站轉乘 0 分鐘'));
      await tester.pumpAndSettle();
      expect(find.byType(WalkLegMapScreen), findsNothing);
    },
  );

  testWidgets(
    'WalkLegMapScreen renders cleanly in dark mode with stubbed tiles and same-point coords',
    (tester) async {
      final leg = RouteLeg(
        mode: TransportMode.walk,
        routeNo: '步行',
        routeDisplay: '步行',
        fromName: '金鐘站',
        toName: '金鐘站',
        stopsCount: 0,
        durationMin: 1,
        adultFare: 0,
        note: '',
        walkMin: 1,
        walkMeters: 20,
        fromLat: 22.2790,
        fromLng: 114.1655,
        toLat: 22.2790,
        toLng: 114.1655,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: WalkLegMapScreen(
            leg: leg,
            tileLayerOverride: const SizedBox.shrink(),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('概略步行路線（直線示意）'), findsOneWidget);
      final markerLayer =
          tester.widget<MarkerLayer>(find.byType(MarkerLayer));
      expect(markerLayer.markers.length, 2);
    },
  );
}
