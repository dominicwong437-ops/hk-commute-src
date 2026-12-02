import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/ferry_fare_service.dart';
import 'package:hk_transit_app/services/route_label.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';
import 'package:hk_transit_app/theme/app_tokens.dart';
import 'package:hk_transit_app/widgets/route_option_card.dart';

DbRoute _sampleRoute({
  required TransportMode mode,
  required int opCode,
  required String routeNo,
  String origZh = '起點',
  String destZh = '終點',
  String gtfsId = '1',
  List<List<dynamic>> schedules = const [],
}) =>
    DbRoute(
      idx: 0,
      opCode: opCode,
      mode: mode,
      routeNo: routeNo,
      bound: 'O',
      serviceType: '1',
      origZh: origZh,
      destZh: destZh,
      jtMin: 20,
      stopIndices: const [0, 1],
      fares: const [5.0],
      gtfsId: gtfsId,
      schedules: schedules,
    );

void main() {
  test('shortStopName applies mode-specific suffix rules without mutating full names', () {
    const cases = <(String input, TransportMode mode, bool compact, String expShort, String expFull)>[
      ('長洲渡輪碼頭', TransportMode.ferry, true, '長洲', '長洲渡輪碼頭'),
      ('北角(東)渡輪碼頭', TransportMode.ferry, true, '北角(東)', '北角(東)渡輪碼頭'),
      ('蒲台島蒲台公眾碼頭', TransportMode.ferry, true, '蒲台島蒲台', '蒲台島蒲台公眾碼頭'),
      ('香港仔|香港仔海濱公園旁浮躉', TransportMode.ferry, true, '香港仔海濱公園旁', '香港仔海濱公園旁浮躉'),
      ('科學園路馬料水渡輪碼頭|馬料水', TransportMode.ferry, true, '科學園路馬料水', '科學園路馬料水渡輪碼頭'),
      ('天水圍(天慈)碼頭(離島)', TransportMode.ferry, true, '天水圍(天慈)', '天水圍(天慈)碼頭(離島)'),
      ('天星碼頭', TransportMode.starFerry, true, '天星', '天星碼頭'),
      ('竹園邨巴士總站', TransportMode.kmb, true, '竹園邨', '竹園邨巴士總站'),
      ('數碼港公共運輸交匯處', TransportMode.gmb, true, '數碼港', '數碼港公共運輸交匯處'),
      ('竹園邨巴士總站', TransportMode.kmb, false, '竹園邨巴士總站', '竹園邨巴士總站'),
      ('中環站', TransportMode.mtr, true, '中環站', '中環站'),
      ('屯門碼頭', TransportMode.lrt, true, '屯門碼頭', '屯門碼頭'),
      ('筲箕灣', TransportMode.tram, true, '筲箕灣', '筲箕灣'),
    ];

    for (final c in cases) {
      final res = RouteLabel.shortStopName(c.$1, c.$2, compactList: c.$3);
      expect(res.short, c.$4, reason: 'short for ${c.$1} (${c.$2})');
      expect(res.full, c.$5, reason: 'full for ${c.$1} (${c.$2})');
    }
  });

  test('shortStopNamesForRoute falls back to full names on empty or intra-route collision', () {
    // Two distinct stops in one ferry route shorten to the same stem -> both fall back to full
    final collided = RouteLabel.shortStopNamesForRoute(
      const ['長洲渡輪碼頭', '長洲公眾碼頭', '中環五號碼頭'],
      TransportMode.ferry,
    );
    expect(collided[0].short, '長洲渡輪碼頭');
    expect(collided[1].short, '長洲公眾碼頭');
    expect(collided[2].short, '中環五號');

    // Empty-after-strip fallback (e.g. literally named "渡輪碼頭")
    final emptyFallback = RouteLabel.shortStopName('渡輪碼頭', TransportMode.ferry);
    expect(emptyFallback.short, '渡輪碼頭');
    expect(emptyFallback.full, '渡輪碼頭');
  });

  test('badgeSpec assigns operator colors, pier numbers, and never leaks long route names', () {
    final star = RouteLabel.badgeSpec(_sampleRoute(
      mode: TransportMode.starFerry,
      opCode: 9,
      routeNo: '中環線',
      origZh: '民光街中環 七號碼頭',
      destZh: '梳士巴利道天星渡輪碼頭',
      gtfsId: '7030',
    ));
    expect(star.backgroundColor, OperatorColors.starFerry);
    expect(star.text, '7號碼頭');
    expect(star.hasUsableNumber, isFalse);

    final sun = RouteLabel.badgeSpec(_sampleRoute(
      mode: TransportMode.ferry,
      opCode: 10,
      routeNo: '民光街中環五-新興海傍街長',
      origZh: '民光街中環五號碼頭',
      destZh: '新興海傍街長洲渡輪碼頭',
      gtfsId: '7005',
    ));
    expect(sun.backgroundColor, OperatorColors.sunFerry);
    expect(sun.text, '5號碼頭');

    final hkkf = RouteLabel.badgeSpec(_sampleRoute(
      mode: TransportMode.ferry,
      opCode: 10,
      routeNo: '露坪街坪洲-民光街中環六',
      origZh: '露坪街坪洲渡輪碼頭',
      destZh: '民光街中環六號碼頭',
      gtfsId: '7007',
    ));
    expect(hkkf.backgroundColor, OperatorColors.hkkfFerry);
    expect(hkkf.text, '港九');

    final dbay = RouteLabel.badgeSpec(_sampleRoute(
      mode: TransportMode.ferry,
      opCode: 10,
      routeNo: '大嶼山愉景灣-民光街中環三',
      origZh: '大嶼山愉景灣廣場徑愉景灣渡輪碼頭',
      destZh: '民光街中環三號碼頭',
      gtfsId: '7010',
    ));
    expect(dbay.backgroundColor, OperatorColors.discoveryBayFerry);
    expect(dbay.text, '愉景灣');

    final kaito = RouteLabel.badgeSpec(_sampleRoute(
      mode: TransportMode.ferry,
      opCode: 10,
      routeNo: '香港仔|香港-蒲台島蒲台',
      origZh: '香港仔|香港仔海濱公園旁浮躉',
      destZh: '蒲台島蒲台公眾碼頭',
      gtfsId: '7057',
      schedules: const [[64, 600, 900, 300, [600, 900]]],
    ));
    expect(kaito.backgroundColor, OperatorColors.ferry);
    expect(kaito.text, '街渡');

    final mtr = RouteLabel.badgeSpec(_sampleRoute(
      mode: TransportMode.mtr,
      opCode: 2,
      routeNo: 'EAL',
      gtfsId: 'EAL',
    ));
    expect(mtr.backgroundColor, AppTokens.mtrLineColor('EAL'));
    expect(mtr.text, 'EAL');
    expect(mtr.hasUsableNumber, isFalse);

    final tram = RouteLabel.badgeSpec(_sampleRoute(
      mode: TransportMode.tram,
      opCode: 11,
      routeNo: '筲箕灣-跑馬地',
      gtfsId: 'TRAM_1',
    ));
    expect(tram.backgroundColor, OperatorColors.tram);
    expect(tram.text, '電車');
    expect(tram.hasUsableNumber, isFalse);

    final bus = RouteLabel.badgeSpec(_sampleRoute(
      mode: TransportMode.kmb,
      opCode: 0,
      routeNo: '235',
    ));
    expect(bus.text, '235');
    expect(bus.hasUsableNumber, isTrue);
    expect(bus.icon, isNull);
  });

  test('natureTag derives 街渡 / 普通渡輪 / 普通/高速 strictly from data and returns null otherwise', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await FerryFareService.instance.ensureLoaded();

    final kaito = _sampleRoute(
      mode: TransportMode.ferry,
      opCode: 10,
      routeNo: '香港仔|香港-蒲台島蒲台',
      gtfsId: '7057',
      schedules: const [[64, 600, 900, 300, [600, 900]]],
    );
    expect(RouteLabel.natureTag(kaito), '街渡');

    final ordinaryFerry = _sampleRoute(
      mode: TransportMode.ferry,
      opCode: 10,
      routeNo: '民光街中環六-大嶼山梅窩路',
      gtfsId: '7006',
    );
    expect(RouteLabel.natureTag(ordinaryFerry), '普通渡輪');

    final fastAndOrdFerry = _sampleRoute(
      mode: TransportMode.ferry,
      opCode: 10,
      routeNo: '民光街中環五-新興海傍街長',
      gtfsId: '7005',
    );
    expect(RouteLabel.natureTag(fastAndOrdFerry), '普通/高速');

    final unknownFerry = _sampleRoute(
      mode: TransportMode.ferry,
      opCode: 10,
      routeNo: '未知碼頭A-未知碼頭B',
      gtfsId: '99999',
    );
    expect(RouteLabel.natureTag(unknownFerry), isNull);

    final star = _sampleRoute(
      mode: TransportMode.starFerry,
      opCode: 9,
      routeNo: '中環線',
      gtfsId: '7030',
    );
    expect(RouteLabel.natureTag(star), isNull);
  });

  test('formatDayMask formats weekdays, combined holiday masks, and suppresses daily', () {
    expect(RouteLabel.formatDayMask(8), '逢星期三');
    expect(RouteLabel.formatDayMask(20), '逢星期二、四');
    expect(RouteLabel.formatDayMask(65), '逢星期六、日及公眾假期');
    expect(RouteLabel.formatDayMask(1), '逢星期日及公眾假期');
    expect(RouteLabel.formatDayMask(128), '逢公眾假期');
    expect(RouteLabel.formatDayMask(62), '星期一至五');
    expect(RouteLabel.formatDayMask(126), '星期一至六');
    expect(RouteLabel.formatDayMask(85), '逢星期二、四、六、日及公眾假期');
    expect(RouteLabel.formatDayMask(127), isNull);
    expect(RouteLabel.formatDayMask(127, omitDaily: false), '每日');
    expect(RouteLabel.formatDayMask(0), isNull);

    final dailyRoute = _sampleRoute(
      mode: TransportMode.ferry,
      opCode: 10,
      routeNo: '長洲線',
      schedules: const [
        [127, 360, 1380],
      ],
    );
    expect(RouteLabel.routeDayNote(dailyRoute), isNull);
    expect(dailyRoute.scheduleSummary, '每日 06:00–23:00');
  });

  testWidgets('PlannerEmptyStateNotice shows schedule dayMask when destination route does not run on selected day', (tester) async {
    final ctrl = PlannerController();
    addTearDown(ctrl.dispose);
    ctrl.customDepartureHk = DateTime(2026, 12, 2, 10, 0); // Wednesday
    ctrl.routes = const [];
    ctrl.nonOperatingDestRoutes = [
      _sampleRoute(
        mode: TransportMode.ferry,
        opCode: 10,
        routeNo: '香港仔|香港-蒲台島蒲台',
        origZh: '香港仔|香港仔海濱公園旁浮躉',
        destZh: '蒲台島蒲台公眾碼頭',
        gtfsId: '7057',
        schedules: const [
          [1, 495, 495, null, [495]],
          [20, 600, 600, null, [600]],
          [64, 600, 900, 300, [600, 900]],
        ],
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlannerEmptyStateNotice(
            message: ctrl.emptyResultMessage(holidaysOverride: const {}),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('所選日期（星期三）暫無班次前往該目的地'), findsOneWidget);
    expect(find.textContaining('香港仔海濱公園旁 → 蒲台島蒲台：逢星期二、四、六、日及公眾假期'), findsOneWidget);

    ctrl.nonOperatingDestRoutes = const [];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlannerEmptyStateNotice(
            message: ctrl.emptyResultMessage(holidaysOverride: const {}),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('此條件下暫無合適路線'), findsOneWidget);
  });

  test('Real DB: boatTypeLabel table test over all op 9 and op 10 routes', () async {
    await TransitDatabase.instance.ensureLoaded();
    await FerryFareService.instance.ensureLoaded();
    final db = TransitDatabase.instance;

    final ferryRoutes =
        db.routes.where((r) => r.opCode == 9 || r.opCode == 10).toList();
    expect(ferryRoutes.length, 110);

    const expectedTags = {
      '天星小輪',
      '橫水渡',
      '街渡',
      '高速船',
      '普通渡輪',
      '普通/高速',
    };

    // Routes in hk_transit_db without speed/class metadata in ferry_fares.json
    // and without kaito pier IDs (must return null rather than guessing).
    const knownUnderivableGtfsIds = {
      '7014', // 中環 - 喜靈洲
      '7020', // 北角 - 九龍城
      '7021', // 北角 - 啟德
      '7056', // 北角 - 觀塘
      '7000003', // 屯門 - 東涌
      '7000004', // 東涌 - 沙螺灣 - 大澳
      '7000014', // 馬料水 - 黃石
      '7000037', // 中環 - 西九
      '7000038', // 尖沙咀東 - 西九
      '7000039', // 西九 - 中環
      '7000040', // 中環 - 尖沙咀東
    };

    final underivable = <String>[];
    for (final r in ferryRoutes) {
      final badge = RouteLabel.badgeSpec(r);
      expect(badge.text, isNotEmpty, reason: 'badge empty for ${r.routeNo}');
      final boatType = RouteLabel.boatTypeLabel(r);

      if (r.opCode == 9) {
        expect(boatType, '天星小輪', reason: 'Star Ferry ${r.routeNo}');
      } else if (boatType != null) {
        expect(expectedTags, contains(boatType),
            reason: 'Unexpected tag $boatType for ${r.gtfsId} ${r.routeNo}');
        // Leg helper without class must agree with DbRoute helper
        final synthLeg = RouteLeg(
          mode: r.mode,
          routeIdx: r.idx,
          routeNo: r.routeNo,
          routeDisplay: '${r.mode.label} ${r.routeNo}',
          fromName: r.origZh,
          toName: r.destZh,
          stopsCount: r.stopIndices.length,
          durationMin: r.jtMin,
          adultFare: r.fares.isNotEmpty ? r.fares.first : 0,
          bound: r.bound,
          gtfsId: r.gtfsId,
          note: '',
        );
        expect(RouteLabel.boatTypeLabelForLeg(synthLeg, dbRoute: r), boatType);
        expect(RouteLabel.badgeSpecForLeg(synthLeg, dbRoute: r).text, badge.text);
      } else {
        final gid = r.gtfsId.trim();
        final isKnownMissing = knownUnderivableGtfsIds.contains(gid) ||
            r.routeNo.trim() == 'KF4';
        expect(
          isKnownMissing,
          isTrue,
          reason:
              'Unexpectedly underivable route: idx=${r.idx} gtfs=${r.gtfsId} ${r.routeNo}',
        );
        underivable.add('${r.gtfsId}:${r.routeNo}:${r.bound}');
      }
    }
    expect(underivable.length, 21); // 19 licensed without ferry_fares + 2 KF4 bounds
  });

  test('Real DB: all visible op 9/10 routes and licensed Central routes are never 街渡', () async {
    await ZoneService.instance.load();
    final db = TransitDatabase.instance;
    final visibleFerries = db.routes
        .where((r) => (r.opCode == 9 || r.opCode == 10) && !db.isRouteHidden(r.idx))
        .toList();
    expect(visibleFerries.length, 20); // 4 Star Ferry + 16 Sun Ferry

    for (final r in visibleFerries) {
      final badge = RouteLabel.badgeSpec(r);
      final boatType = RouteLabel.boatTypeLabel(r);
      final nature = RouteLabel.natureTag(r);
      // ignore: avoid_print
      print('AUDIT idx=${r.idx} op=${r.opCode} gtfs=${r.gtfsId} bound=${r.bound} '
          'no=${r.routeNo} opLabel=${badge.operatorLabel} badge=${badge.text} '
          'boatType=$boatType nature=$nature');
      expect(badge.operatorLabel, isNot('街渡'), reason: 'idx=${r.idx} ${r.routeNo}');
      expect(badge.text, isNot('街渡'), reason: 'idx=${r.idx} ${r.routeNo}');
      expect(boatType, isNot('街渡'), reason: 'idx=${r.idx} ${r.routeNo}');
      expect(nature, isNot('街渡'), reason: 'idx=${r.idx} ${r.routeNo}');
    }

    // Licensed Central routes (中環–長洲 both boat types, 中環–梅窩, 中環–坪洲, 中環–南丫島)
    for (final gid in ['7005', '7006', '7007', '7008', '7009']) {
      final matches = db.routes.where((r) => r.opCode == 10 && r.gtfsId == gid).toList();
      expect(matches, isNotEmpty, reason: 'Missing gtfsId=$gid');
      for (final r in matches) {
        final leg = RouteLeg(
          mode: r.mode,
          routeIdx: r.idx,
          routeNo: r.routeNo,
          routeDisplay: '${r.mode.label} ${r.routeNo}',
          fromName: r.origZh,
          toName: r.destZh,
          stopsCount: r.stopIndices.length,
          durationMin: r.jtMin,
          adultFare: r.fares.isNotEmpty ? r.fares.first : 0,
          bound: r.bound,
          gtfsId: r.gtfsId,
          note: '',
        );
        expect(RouteLabel.badgeSpec(r).text, isNot('街渡'));
        expect(RouteLabel.badgeSpecForLeg(leg, dbRoute: r).text, isNot('街渡'));
        expect(RouteLabel.natureTag(r), isNot('街渡'));
        expect(RouteLabel.boatTypeLabel(r), isNot('街渡'));
        expect(RouteLabel.boatTypeLabelForLeg(leg, dbRoute: r), isNot('街渡'));
        expect(RouteLabel.boatTypeLabelForLeg(leg, dbRoute: r, ferryClass: 'Ordinary'), isNot('街渡'));
        expect(RouteLabel.boatTypeLabelForLeg(leg, dbRoute: r, ferryClass: 'Fast'), isNot('街渡'));
      }
    }
  });

  test('Official TD/operator boat-type and seat-class terms match RouteLabel single constants', () {
    expect(RouteLabel.ordinaryFerryLabel, '普通渡輪');
    expect(RouteLabel.fastFerryLabel, '高速船');
    expect(RouteLabel.starFerryLabel, '天星小輪');
    expect(RouteLabel.interIslandFerryLabel, '橫水渡');
    expect(RouteLabel.kaitoLabel, '街渡');
    expect(RouteLabel.genericFerryLabel, '渡輪');
    expect(RouteLabel.ordinaryClassLabel, '普通位');
    expect(RouteLabel.deluxeClassLabel, '豪華位');
    expect(RouteLabel.upperDeckLabel, '上層');
    expect(RouteLabel.lowerDeckLabel, '下層');

    expect(RouteLabel.ferryClassLabel('Fast'), RouteLabel.fastFerryLabel);
    expect(RouteLabel.ferryClassLabel('Ordinary'), RouteLabel.ordinaryClassLabel);
    expect(RouteLabel.ferryClassLabel('Deluxe'), RouteLabel.deluxeClassLabel);
    expect(RouteLabel.ferryClassLabel('Upper Deck'), RouteLabel.upperDeckLabel);
    expect(RouteLabel.ferryClassLabel('Lower Deck'), RouteLabel.lowerDeckLabel);

    expect(RouteOptionCard.ferryClassLabel('Fast'), RouteLabel.fastFerryLabel);
    expect(FerryFareService.boatTypeLabelForClass('Fast'), RouteLabel.fastFerryLabel);
    expect(FerryFareService.boatTypeLabelForClass('Ordinary'), RouteLabel.ordinaryFerryLabel);
    expect(FerryFareService.boatTypeLabelForClass('Deluxe'), RouteLabel.ordinaryFerryLabel);
    expect(FerryFareService.boatTypeLabelForClass('Upper Deck'), RouteLabel.starFerryLabel);
  });

  test('No lib/ UI source file uses deprecated ferry aliases (快船, 普通船, 快速船)', () {
    final deprecatedAliasRe = RegExp(r'''['"][^'"]*(?:快船|普通船|快速船)[^'"]*['"]''');
    final libDir = Directory('lib');
    expect(libDir.existsSync(), isTrue);
    final violations = <String>[];
    for (final entity in libDir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        if (deprecatedAliasRe.hasMatch(line)) {
          violations.add('${entity.path}:${i + 1}: ${line.trim()}');
        }
      }
    }
    expect(violations, isEmpty, reason: 'Found deprecated ferry terms in lib/');
  });
}
