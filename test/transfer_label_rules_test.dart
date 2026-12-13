import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/config/transfer_label_config.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/widgets/route_leg_timeline.dart';

RouteLeg _transit({
  required TransportMode mode,
  required String routeNo,
  required String fromName,
  required String toName,
  String? stopId,
  String? mtrLine,
  String? mtrFromSta,
  String? mtrToSta,
}) =>
    RouteLeg(
      mode: mode,
      routeNo: routeNo,
      routeDisplay: routeNo,
      fromName: fromName,
      toName: toName,
      stopsCount: 5,
      durationMin: 12,
      adultFare: 6.0,
      note: '',
      stopId: stopId,
      mtrLine: mtrLine,
      mtrFromSta: mtrFromSta,
      mtrToSta: mtrToSta,
    );

RouteLeg _xfer({
  required String fromName,
  required String toName,
  String? fromStopId,
  String? toStopId,
  int walkMin = 3,
  int? walkMeters,
  String routeNo = '站內轉線',
  String note = '',
}) =>
    RouteLeg(
      mode: TransportMode.walk,
      routeNo: routeNo,
      routeDisplay: routeNo,
      fromName: fromName,
      toName: toName,
      stopsCount: 0,
      durationMin: walkMin,
      adultFare: 0.0,
      note: note,
      isTransferLeg: true,
      walkMin: walkMin,
      walkMeters: walkMeters,
      fromStopId: fromStopId,
      toStopId: toStopId,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('TransferLabelConfig defines exactly 20 heavy-rail stations and 3 connected pairs', () {
    expect(TransferLabelConfig.kHeavyRailSameStationIds.length, 20);
    expect(
      TransferLabelConfig.kHeavyRailSameStationIds,
      containsAll(const [
        'LAK', 'MEF', 'PRE', 'MOK', 'YMT', 'ADM', 'CEN', 'SUN', 'NAC', 'HOK',
        'HUH', 'KOT', 'TAW', 'DIH', 'HOM', 'YAT', 'TIK', 'TKO', 'NOP', 'QUB',
      ]),
    );
    expect(TransferLabelConfig.kHeavyRailConnectedStationPairs.length, 3);
    expect(TransferLabelConfig.isHeavyRailSameStationTransfer('KOW', 'AUS'), isTrue);
    expect(TransferLabelConfig.isHeavyRailSameStationTransfer('AUS', 'KOW'), isTrue);
    expect(TransferLabelConfig.isHeavyRailSameStationTransfer('HOK', 'CEN'), isTrue);
    expect(TransferLabelConfig.isHeavyRailSameStationTransfer('CEN', 'HOK'), isTrue);
    expect(TransferLabelConfig.isHeavyRailSameStationTransfer('TST', 'ETS'), isTrue);
    expect(TransferLabelConfig.isHeavyRailSameStationTransfer('ETS', 'TST'), isTrue);
    expect(TransferLabelConfig.isHeavyRailSameStationTransfer('SHT', 'SHT'), isFalse);
    expect(TransferLabelConfig.isHeavyRailSameStationTransfer('KOW', 'MOK'), isFalse);
  });

  final cases = <({
    String name,
    RouteLeg prev,
    RouteLeg xfer,
    RouteLeg next,
    String expectedTitle,
    bool forbidSameStation,
  })>[
    (
      name: 'A same: bus <-> bus same stopId',
      prev: _transit(mode: TransportMode.kmb, routeNo: '66M', fromName: '大興', toName: '荃灣站總站', stopId: 'S_ORIG'),
      xfer: _xfer(fromName: '荃灣站總站', toName: '荃灣站總站', fromStopId: 'STOP_TWS_1', toStopId: 'STOP_TWS_1', walkMin: 0, routeNo: '轉車', note: '同站轉乘（0 分鐘）'),
      next: _transit(mode: TransportMode.kmb, routeNo: '48X', fromName: '荃灣站總站', toName: '沙田', stopId: 'STOP_TWS_1'),
      expectedTitle: '同站轉乘',
      forbidSameStation: false,
    ),
    (
      name: 'A different: bus <-> bus different stopIds even if walkMin=0',
      prev: _transit(mode: TransportMode.kmb, routeNo: '66M', fromName: '大興', toName: '荃灣站巴士總站', stopId: 'S_ORIG'),
      xfer: _xfer(fromName: '荃灣站巴士總站', toName: '荃灣眾安街', fromStopId: 'STOP_A', toStopId: 'STOP_B', walkMin: 0, routeNo: '轉車', note: '同站轉乘（0 分鐘）'),
      next: _transit(mode: TransportMode.kmb, routeNo: '49X', fromName: '荃灣眾安街', toName: '沙田', stopId: 'STOP_B'),
      expectedTitle: '荃灣站巴士總站 → 荃灣眾安街',
      forbidSameStation: true,
    ),
    (
      name: 'B same: bus <-> heavy rail same identity',
      prev: _transit(mode: TransportMode.kmb, routeNo: '66M', fromName: '大興', toName: '荃灣站', stopId: 'S_ORIG'),
      xfer: _xfer(fromName: '荃灣站', toName: '荃灣站', fromStopId: 'TSW', toStopId: 'TSW', walkMin: 2, routeNo: '步行'),
      next: _transit(mode: TransportMode.mtr, routeNo: 'TWL', mtrLine: 'TWL', mtrFromSta: 'TSW', mtrToSta: 'MOK', fromName: '荃灣站', toName: '旺角站'),
      expectedTitle: '同站轉乘',
      forbidSameStation: false,
    ),
    (
      name: 'B different: bus <-> heavy rail different stopId vs stationId',
      prev: _transit(mode: TransportMode.kmb, routeNo: '258D', fromName: '寶田', toName: '黃大仙中心', stopId: 'S_ORIG'),
      xfer: _xfer(fromName: '黃大仙中心', toName: '黃大仙站（C2 出口）', fromStopId: 'BUS_WTS_1', toStopId: 'WTS', walkMin: 4, routeNo: '步行'),
      next: _transit(mode: TransportMode.mtr, routeNo: 'KTL', mtrLine: 'KTL', mtrFromSta: 'WTS', mtrToSta: 'KOT', fromName: '黃大仙站', toName: '九龍塘站'),
      expectedTitle: '黃大仙中心 → 黃大仙站',
      forbidSameStation: true,
    ),
    (
      name: 'C listed: heavy <-> heavy at ADM (金鐘)',
      prev: _transit(mode: TransportMode.mtr, routeNo: 'TWL', mtrLine: 'TWL', mtrFromSta: 'MOK', mtrToSta: 'ADM', fromName: '旺角站', toName: '金鐘站'),
      xfer: _xfer(fromName: '金鐘站（荃灣綫）', toName: '金鐘站（港島綫）', fromStopId: 'ADM', toStopId: 'ADM', walkMin: 2, routeNo: '站內轉線'),
      next: _transit(mode: TransportMode.mtr, routeNo: 'ISL', mtrLine: 'ISL', mtrFromSta: 'ADM', mtrToSta: 'CAB', fromName: '金鐘站', toName: '銅鑼灣站'),
      expectedTitle: '同站轉乘',
      forbidSameStation: false,
    ),
    (
      name: 'C connected pair: heavy <-> heavy KOW <-> AUS',
      prev: _transit(mode: TransportMode.mtr, routeNo: 'TCL', mtrLine: 'TCL', mtrFromSta: 'TUC', mtrToSta: 'KOW', fromName: '東涌站', toName: '九龍站'),
      xfer: _xfer(fromName: '九龍站', toName: '柯士甸站', fromStopId: 'KOW', toStopId: 'AUS', walkMin: 5, routeNo: '站內轉線'),
      next: _transit(mode: TransportMode.mtr, routeNo: 'TML', mtrLine: 'TML', mtrFromSta: 'AUS', mtrToSta: 'TUM', fromName: '柯士甸站', toName: '屯門站'),
      expectedTitle: '同站轉乘',
      forbidSameStation: false,
    ),
    (
      name: 'C not listed: heavy <-> heavy at unlisted station SHT',
      prev: _transit(mode: TransportMode.mtr, routeNo: 'EAL', mtrLine: 'EAL', mtrFromSta: 'KOT', mtrToSta: 'SHT', fromName: '九龍塘站', toName: '沙田站'),
      xfer: _xfer(fromName: '沙田站', toName: '沙田站', fromStopId: 'SHT', toStopId: 'SHT', walkMin: 2, routeNo: '站內轉線'),
      next: _transit(mode: TransportMode.mtr, routeNo: 'EAL', mtrLine: 'EAL', mtrFromSta: 'SHT', mtrToSta: 'TAP', fromName: '沙田站', toName: '大埔墟站'),
      expectedTitle: '沙田站 → 沙田站',
      forbidSameStation: true,
    ),
    (
      name: 'Airport Express (AEL) treated as non-heavy: AEL(HOK) -> TWL(CEN) does NOT use Rule C connected pair',
      prev: _transit(mode: TransportMode.mtr, routeNo: 'AEL', mtrLine: 'AEL', mtrFromSta: 'AIR', mtrToSta: 'HOK', fromName: '機場站', toName: '香港站'),
      xfer: _xfer(fromName: '香港站', toName: '中環站', fromStopId: 'HOK', toStopId: 'CEN', walkMin: 6, routeNo: '站內轉線'),
      next: _transit(mode: TransportMode.mtr, routeNo: 'TWL', mtrLine: 'TWL', mtrFromSta: 'CEN', mtrToSta: 'MOK', fromName: '中環站', toName: '旺角站'),
      expectedTitle: '香港站 → 中環站',
      forbidSameStation: true,
    ),
    (
      name: 'LRT treated as non-heavy: LRT -> TML different IDs shows arrow',
      prev: _transit(mode: TransportMode.lrt, routeNo: '505', fromName: '三聖', toName: '屯門輕鐵站', stopId: 'LR_001'),
      xfer: _xfer(fromName: '屯門輕鐵站', toName: '屯門站', fromStopId: 'LR_295', toStopId: 'TUM', walkMin: 3, routeNo: '步行'),
      next: _transit(mode: TransportMode.mtr, routeNo: 'TML', mtrLine: 'TML', mtrFromSta: 'TUM', mtrToSta: 'MEF', fromName: '屯門站', toName: '美孚站'),
      expectedTitle: '屯門輕鐵站 → 屯門站',
      forbidSameStation: true,
    ),
  ];

  for (final c in cases) {
    testWidgets('Timeline transfer rule: ${c.name}', (tester) async {
      final opt = RouteOption(
        id: 'test_${c.name}',
        title: c.name,
        legs: [c.prev, c.xfer, c.next],
        totalTimeMin: 27,
        originalAdultFare: 12.0,
        discountedAdultFare: 12.0,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: RouteLegTimeline(
                route: opt,
                passengerType: PassengerType.adult,
                paymentMethod: PaymentMethod.octopus,
                depTime: DateTime(2026, 12, 11, 8, 30),
                isCustomDeparture: true,
                etaChecked: false,
                totalDiscount: 0.0,
                walkBeforeFirstTransit: 0,
                firstLegMatch: null,
                userGpsLocation: null,
                onPickPlaceForPlanner: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text(c.expectedTitle), findsOneWidget, reason: c.name);
      expect(find.textContaining('站內轉線'), findsNothing, reason: '站內轉線 forbidden: ${c.name}');
      if (c.forbidSameStation) {
        expect(find.textContaining('同站轉乘'), findsNothing, reason: '同站轉乘 forbidden: ${c.name}');
      }
    });
  }

  group('F4 same-name transfer disambiguation', () {
    final kmbPrev = _transit(
      mode: TransportMode.kmb,
      routeNo: '66M',
      fromName: '大興',
      toName: '荃灣站',
      stopId: 'S_ORIG',
    );
    final kmbNext = _transit(
      mode: TransportMode.kmb,
      routeNo: '48P',
      fromName: '荃灣站',
      toName: '火炭',
      stopId: '03D5CB9EBB6602B2',
    );

    test('walkMeters > 0 appends （步行約 N 米） when X -> X and not both heavy rail', () {
      final title = TransferLabelConfig.resolveTransferTitle(
        transferLeg: _xfer(
          fromName: '荃灣站',
          toName: '荃灣站',
          fromStopId: '4BDF62F2A7C32429',
          toStopId: '03D5CB9EBB6602B2',
          walkMeters: 193,
          routeNo: '轉車',
        ),
        prevTransitLeg: kmbPrev,
        nextTransitLeg: kmbNext,
      );
      expect(title, '荃灣站 → 荃灣站（步行約 193 米）');
    });

    test('walkMeters == 0 appends （鄰近站位） when X -> X and not both heavy rail', () {
      final title = TransferLabelConfig.resolveTransferTitle(
        transferLeg: _xfer(
          fromName: '竹園邨總站',
          toName: '竹園邨總站',
          fromStopId: '18492910339410B1',
          toStopId: '53F544F4B03B5AE4',
          walkMin: 0,
          walkMeters: 0,
          routeNo: '轉車',
        ),
        prevTransitLeg: kmbPrev,
        nextTransitLeg: kmbNext,
      );
      expect(title, '竹園邨總站 → 竹園邨總站（鄰近站位）');
    });

    test('walkMeters == null leaves X -> X unchanged', () {
      final title = TransferLabelConfig.resolveTransferTitle(
        transferLeg: _xfer(
          fromName: '荃灣站',
          toName: '荃灣站',
          fromStopId: '4BDF62F2A7C32429',
          toStopId: '03D5CB9EBB6602B2',
          walkMeters: null,
          routeNo: '轉車',
        ),
        prevTransitLeg: kmbPrev,
        nextTransitLeg: kmbNext,
      );
      expect(title, '荃灣站 → 荃灣站');
    });

    test('different cleaned names remain unchanged even with walkMeters', () {
      final title = TransferLabelConfig.resolveTransferTitle(
        transferLeg: _xfer(
          fromName: '荃灣站巴士總站',
          toName: '荃灣站',
          fromStopId: '2EA8AA00E0850F35',
          toStopId: '03D5CB9EBB6602B2',
          walkMeters: 150,
          routeNo: '轉車',
        ),
        prevTransitLeg: kmbPrev,
        nextTransitLeg: kmbNext,
      );
      expect(title, '荃灣站巴士總站 → 荃灣站');
    });

    test('same stopId still returns 同站轉乘 regardless of walkMeters', () {
      for (final meters in <int?>[null, 0, 193]) {
        final title = TransferLabelConfig.resolveTransferTitle(
          transferLeg: _xfer(
            fromName: '荃灣站',
            toName: '荃灣站',
            fromStopId: 'STOP_TWS_1',
            toStopId: 'STOP_TWS_1',
            walkMin: 0,
            walkMeters: meters,
            routeNo: '轉車',
          ),
          prevTransitLeg: kmbPrev,
          nextTransitLeg: kmbNext,
        );
        expect(title, '同站轉乘');
      }
    });

    test('heavy <-> heavy outside 20-station list remains unchanged regardless of walkMeters', () {
      final mtrPrev = _transit(
        mode: TransportMode.mtr,
        routeNo: 'EAL',
        mtrLine: 'EAL',
        mtrFromSta: 'KOT',
        mtrToSta: 'SHT',
        fromName: '九龍塘站',
        toName: '沙田站',
      );
      final mtrNext = _transit(
        mode: TransportMode.mtr,
        routeNo: 'EAL',
        mtrLine: 'EAL',
        mtrFromSta: 'SHT',
        mtrToSta: 'TAP',
        fromName: '沙田站',
        toName: '大埔墟站',
      );
      for (final meters in <int?>[null, 0, 193]) {
        final title = TransferLabelConfig.resolveTransferTitle(
          transferLeg: _xfer(
            fromName: '沙田站',
            toName: '沙田站',
            fromStopId: 'SHT',
            toStopId: 'SHT',
            walkMeters: meters,
            routeNo: '站內轉線',
          ),
          prevTransitLeg: mtrPrev,
          nextTransitLeg: mtrNext,
        );
        expect(title, '沙田站 → 沙田站');
      }
    });

    testWidgets('RouteLegTimeline renders F4 disambiguated title for 193m', (tester) async {
      final opt = RouteOption(
        id: 'f4_timeline_193',
        title: '66M → 48P',
        legs: [
          kmbPrev,
          _xfer(
            fromName: '荃灣站',
            toName: '荃灣站',
            fromStopId: '4BDF62F2A7C32429',
            toStopId: '03D5CB9EBB6602B2',
            walkMin: 4,
            walkMeters: 193,
            routeNo: '轉車',
            note: '實際步行：約 193 米',
          ),
          kmbNext,
        ],
        totalTimeMin: 28,
        originalAdultFare: 12.0,
        discountedAdultFare: 12.0,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: RouteLegTimeline(
                route: opt,
                passengerType: PassengerType.adult,
                paymentMethod: PaymentMethod.octopus,
                depTime: DateTime(2026, 12, 13, 9, 0),
                isCustomDeparture: true,
                etaChecked: false,
                totalDiscount: 0.0,
                walkBeforeFirstTransit: 0,
                firstLegMatch: null,
                userGpsLocation: null,
                onPickPlaceForPlanner: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('荃灣站 → 荃灣站（步行約 193 米）'), findsOneWidget);
    });
  });
}
