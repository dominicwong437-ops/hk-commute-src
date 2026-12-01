// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/ferry_fare_service.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:hk_transit_app/theme/app_theme.dart';
import 'package:hk_transit_app/theme/app_tokens.dart';
import 'package:hk_transit_app/widgets/route_option_card.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'golden_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? goldenFontFamily;

  setUpAll(() async {
    goldenFontFamily = await loadGoldenFonts();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlannerInputPersistence.instance.resetForTesting();
    FerryFareService.instance.loadForTesting({
      '10_民光街中環五-新興海傍街長_O': const [
        FerryFareClass(name: 'Fast', dayType: 'weekday', adult: 32.9, journeyMin: 40),
        FerryFareClass(name: 'Ordinary', dayType: 'weekday', adult: 16.7, journeyMin: 60),
      ],
    });
  });

  tearDown(() {
    FerryFareService.instance.resetForTesting();
  });

  testWidgets('route results cards golden at 390x1100 light 1.0x', (tester) async {
    if (goldenFontFamily == null) {
      markTestSkipped('Golden fonts (NotoSansCJK / MaterialIcons) not found');
      return;
    }

    tester.view.physicalSize = const Size(390, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final dep = DateTime(2026, 6, 1, 8, 42); // Monday 08:42
    final controller = PlannerController();
    controller.customDepartureHk = dep;
    controller.sortBy = 'less_walk';
    addTearDown(controller.dispose);

    // (a) 36-min MTR route 港島線 → 東鐵線 with walks, tagged 最快
    final routeA = RouteOption(
      id: 'mtr_isl_eal',
      title: '港島線 → 東鐵線',
      totalTimeMin: 36,
      originalAdultFare: 14.8,
      discountedAdultFare: 14.8,
      legs: [
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: '步行',
          routeDisplay: '步行',
          fromName: '時代廣場',
          toName: '銅鑼灣站 C 出口',
          stopsCount: 0,
          durationMin: 3,
          walkMin: 3,
          adultFare: 0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.mtr,
          routeNo: 'ISL',
          mtrLine: 'ISL',
          routeDisplay: '港島線',
          fromName: '銅鑼灣站 C 出口',
          toName: '金鐘站',
          stopsCount: 2,
          durationMin: 4,
          rideMin: 4,
          adultFare: 14.8,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: '站內轉線',
          routeDisplay: '站內轉線',
          fromName: '金鐘站',
          toName: '金鐘站',
          stopsCount: 0,
          durationMin: 4,
          walkMin: 4,
          isTransferLeg: true,
          adultFare: 0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.mtr,
          routeNo: 'EAL',
          mtrLine: 'EAL',
          routeDisplay: '東鐵線',
          fromName: '金鐘站',
          toName: '沙田站',
          stopsCount: 6,
          durationMin: 23,
          rideMin: 23,
          adultFare: 0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: '步行',
          routeDisplay: '步行',
          fromName: '沙田站',
          toName: '新城市廣場',
          stopsCount: 0,
          durationMin: 2,
          walkMin: 2,
          adultFare: 0,
          note: '',
        ),
      ],
    );

    // (b) 44-min 城巴 170 direct, 最平
    final routeB = RouteOption(
      id: 'ctb_170',
      title: '城巴 170',
      totalTimeMin: 44,
      originalAdultFare: 12.2,
      discountedAdultFare: 12.2,
      legs: [
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: '步行',
          routeDisplay: '步行',
          fromName: '時代廣場',
          toName: '興發街維園站',
          stopsCount: 0,
          durationMin: 4,
          walkMin: 4,
          adultFare: 0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.ctb,
          routeNo: '170',
          routeDisplay: '城巴 170',
          fromName: '興發街維園站',
          toName: '沙田市中心',
          stopsCount: 12,
          durationMin: 40,
          rideMin: 40,
          adultFare: 12.2,
          fullAdultFare: 17.7,
          note: '',
        ),
      ],
    );

    // (c) 47-min 九巴 108 → 81C with tight transfer 2 min & discount $18.4 → $14.2
    final routeC = RouteOption(
      id: 'kmb_108_81c',
      title: '九巴 108 → 九巴 81C',
      totalTimeMin: 47,
      originalAdultFare: 18.4,
      discountedAdultFare: 14.2,
      discountDescription: '八達通轉乘優惠減 \$4.2',
      legs: [
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: '步行',
          routeDisplay: '步行',
          fromName: '時代廣場',
          toName: '怡和街',
          stopsCount: 0,
          durationMin: 5,
          walkMin: 5,
          adultFare: 0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.kmb,
          routeNo: '108',
          routeDisplay: '九巴 108',
          fromName: '怡和街',
          toName: '紅隧收費廣場',
          stopsCount: 4,
          durationMin: 22,
          rideMin: 22,
          adultFare: 9.8,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.kmb,
          routeNo: '81C',
          routeDisplay: '九巴 81C',
          fromName: '紅隧收費廣場',
          toName: '沙田市中心',
          stopsCount: 8,
          durationMin: 20,
          rideMin: 20,
          liveWaitMin: 2,
          isTightConnection: true,
          adultFare: 8.6,
          note: '',
        ),
      ],
    );

    // (d) Central → 長洲 ferry with 快船 40/$32.9 and 普通船 60/$16.7, 快船 selected
    final ferryLeg = RouteLeg(
      mode: TransportMode.ferry,
      routeNo: '民光街中環五-新興海傍街長',
      routeDisplay: '中環 - 長洲',
      bound: 'O',
      fromName: '中環 5 號碼頭',
      toName: '長洲碼頭',
      stopsCount: 2,
      durationMin: 60,
      rideMin: 60,
      estimatedWaitMin: 0,
      adultFare: 16.7,
      note: '',
    );
    final routeD = RouteOption(
      id: 'ferry_cc',
      title: '中環 - 長洲',
      totalTimeMin: 68,
      originalAdultFare: 16.7,
      discountedAdultFare: 16.7,
      legs: [
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: '步行',
          routeDisplay: '步行',
          fromName: '中環',
          toName: '中環 5 號碼頭',
          stopsCount: 0,
          durationMin: 8,
          walkMin: 8,
          adultFare: 0,
          note: '',
        ),
        ferryLeg,
      ],
    );

    controller.routes = [routeA, routeB, routeC, routeD];
    controller.setFerryClass(routeD.id, ferryLeg, 'Fast');

    await tester.pumpWidget(
      MaterialApp(
        theme: applyGoldenFonts(AppTheme.light(), goldenFontFamily!),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.noScaling,
          ),
          child: child!,
        ),
        home: Scaffold(
          backgroundColor: AppTokens.light.canvas,
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
              children: [
                RouteSortBar(
                  selectedSort: 'fastest',
                  onSelected: (_) {},
                ),
                const SizedBox(height: 12),
                RouteOptionCard(
                  route: routeA,
                  controller: controller,
                  isPrimary: true,
                  isFastest: true,
                  isCheapest: false,
                  onRefreshLiveEta: () {},
                  onPickPlaceForPlanner: (_, _) {},
                ),
                RouteOptionCard(
                  route: routeB,
                  controller: controller,
                  isFastest: false,
                  isCheapest: true,
                  onRefreshLiveEta: () {},
                  onPickPlaceForPlanner: (_, _) {},
                ),
                RouteOptionCard(
                  route: routeC,
                  controller: controller,
                  isFastest: false,
                  isCheapest: false,
                  onRefreshLiveEta: () {},
                  onPickPlaceForPlanner: (_, _) {},
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
                  child: Text(
                    '離島航線 · 中環 → 長洲',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppTokens.light.muted,
                    ),
                  ),
                ),
                RouteOptionCard(
                  route: routeD,
                  controller: controller,
                  isFastest: false,
                  isCheapest: false,
                  onRefreshLiveEta: () {},
                  onPickPlaceForPlanner: (_, _) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('route_results.png'),
    );
  });
}
