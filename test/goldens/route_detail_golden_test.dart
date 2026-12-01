// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/theme/app_theme.dart';
import 'package:hk_transit_app/theme/app_tokens.dart';
import 'package:hk_transit_app/widgets/route_leg_timeline.dart';
import 'golden_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? goldenFontFamily;

  setUpAll(() async {
    goldenFontFamily = await loadGoldenFonts();
  });

  testWidgets('route detail leg timeline golden at 390x1100 light 1.0x', (
    tester,
  ) async {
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

    final dep = DateTime(2026, 6, 1, 8, 42);
    final route = RouteOption(
      id: 'mtr_isl_eal_detail',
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
          walkMeters: 210,
          adultFare: 0,
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.mtr,
          routeNo: 'ISL',
          mtrLine: 'ISL',
          bound: 'DT',
          routeDisplay: '港島線',
          fromName: '銅鑼灣',
          toName: '金鐘',
          stopsCount: 2,
          durationMin: 4,
          rideMin: 4,
          liveWaitMin: 1,
          matchedEtaMin: 2,
          adultFare: 14.8,
          etas: const [
            EtaEntry(minutes: 2, platform: '2'),
            EtaEntry(minutes: 5, platform: '2'),
            EtaEntry(minutes: 8, platform: '2'),
          ],
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: '站內轉線',
          routeDisplay: '站內轉線',
          fromName: '金鐘',
          toName: '金鐘',
          stopsCount: 0,
          durationMin: 4,
          walkMin: 4,
          isTransferLeg: true,
          isTightConnection: true,
          adultFare: 0,
          note: '於 金鐘 轉乘往 東鐵線 9 號月台',
        ),
        RouteLeg(
          mode: TransportMode.mtr,
          routeNo: 'EAL',
          mtrLine: 'EAL',
          bound: 'UT',
          routeDisplay: '東鐵線',
          fromName: '金鐘',
          toName: '沙田',
          stopsCount: 6,
          durationMin: 23,
          rideMin: 23,
          adultFare: 0,
          etas: const [
            EtaEntry(minutes: 3, platform: '9'),
            EtaEntry(minutes: 6, platform: '9'),
            EtaEntry(minutes: 10, platform: '9'),
          ],
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: '站內轉線',
          routeDisplay: '站內轉線',
          fromName: '沙田',
          toName: '沙田',
          stopsCount: 0,
          durationMin: 0,
          walkMin: 0,
          isTransferLeg: true,
          adultFare: 0,
          note: '同站轉乘',
        ),
        RouteLeg(
          mode: TransportMode.kmb,
          routeNo: '81K',
          routeDisplay: '九巴 81K',
          fromName: '沙田市中心',
          toName: '新城市廣場',
          stopsCount: 1,
          durationMin: 4,
          rideMin: 4,
          adultFare: 4.8,
          etas: const [],
          note: '',
        ),
        RouteLeg(
          mode: TransportMode.walk,
          routeNo: '步行',
          routeDisplay: '步行',
          fromName: '沙田站 A 出口',
          toName: '新城市廣場',
          stopsCount: 0,
          durationMin: 2,
          walkMin: 2,
          adultFare: 0,
          note: '',
        ),
      ],
    );

    const firstMatch = FirstLegEtaMatch(
      walkMin: 3,
      waitMin: 1,
      matchedEtaMin: 2,
      isTight: false,
    );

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
          backgroundColor: AppTokens.light.surface,
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              child: RouteLegTimeline(
                route: route,
                passengerType: PassengerType.adult,
                paymentMethod: PaymentMethod.octopus,
                depTime: dep,
                isCustomDeparture: false,
                etaChecked: true,
                totalDiscount: 0,
                walkBeforeFirstTransit: 3,
                firstLegMatch: firstMatch,
                userGpsLocation: null,
                onPickPlaceForPlanner: (_, _) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('route_detail.png'),
    );
  });
}
