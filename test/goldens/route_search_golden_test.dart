// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_search_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'golden_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? goldenFontFamily;

  setUpAll(() async {
    goldenFontFamily = await loadGoldenFonts();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    // Pin HK clock to 23:30 (isLate window) so KMB 235 headway banner matches the master golden deterministically.
    TransitDatabase.clockOverrideForTesting = () => DateTime.utc(2026, 12, 14, 23, 30);
  });

  tearDown(() {
    TransitDatabase.clockOverrideForTesting = null;
  });

  testWidgets('RouteSearchTab golden (390x1100, light, KMB 235)', (tester) async {
    if (goldenFontFamily == null) {
      markTestSkipped('Golden CJK/MaterialIcons fonts missing on host');
      return;
    }

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 1100);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    const first12Names = [
      '安蔭巴士總站',
      '石排街石歡樓',
      '裘錦秋中學',
      '石蔭東邨',
      '北葵涌街市',
      '昌榮路',
      '葵涌健全街',
      '大窩口轉車站－大窩口站',
      '荃灣眾安街',
      '荃灣建明街',
      '大涌道福來邨',
      '滿樂大廈',
    ];

    final stops = <DbStop>[
      for (var i = 0; i < 25; i++)
        DbStop(
          idx: i,
          stopId: 'KMB_235_$i',
          nameZh: i < first12Names.length ? first12Names[i] : '回程分站 ${i + 1}',
          nameEn: 'Stop ${i + 1}',
          lat: 22.370 + i * 0.0005,
          lng: 114.130 + i * 0.0005,
          mask: 1,
        ),
    ];

    // 26 stops, circular (first == last == 0 -> 安蔭巴士總站)
    final stopIndices235 = <int>[
      for (var i = 0; i < 25; i++) i,
      0,
    ];

    final bbiPartnerNosA = [
      '36M', '57M', '58M', '59M', '60M', '61M', '66M', '260C',
      '31M', '32M', '36A', '36B', '40X', '43A', '48X',
    ];
    final bbiPartnerNosB = [
      'A30', 'A31', 'A32', 'A33', 'A34', 'A36', 'A41', 'A43',
      'E31', 'E32', 'E36', 'E41', 'E42', 'NA31', 'NA32',
    ];

    final routes = <DbRoute>[
      DbRoute(
        idx: 0,
        opCode: 0,
        mode: TransportMode.kmb,
        routeNo: '235',
        bound: 'O',
        serviceType: '1',
        origZh: '葵涌(安蔭邨)',
        destZh: '荃灣',
        jtMin: 42,
        stopIndices: stopIndices235,
        fares: const [5.1],
        gtfsId: 'KMB_235',
      ),
      const DbRoute(
        idx: 1,
        opCode: 0,
        mode: TransportMode.kmb,
        routeNo: '235M',
        bound: 'O',
        serviceType: '1',
        origZh: '安蔭',
        destZh: '葵芳站',
        jtMin: 20,
        stopIndices: [0, 3],
        fares: [4.8],
        gtfsId: 'KMB_235M',
      ),
      // GMB 235 must be filtered out when 九巴 is selected
      const DbRoute(
        idx: 2,
        opCode: 4,
        mode: TransportMode.gmb,
        routeNo: '235',
        bound: 'O',
        serviceType: '1',
        origZh: '石蔭',
        destZh: '荃灣',
        jtMin: 18,
        stopIndices: [3, 8],
        fares: [5.5],
        gtfsId: 'GMB_235',
      ),
    ];

    final kmbBbiPartners = <int, String>{};
    for (final no in bbiPartnerNosA) {
      final idx = routes.length;
      routes.add(DbRoute(
        idx: idx,
        opCode: 0,
        mode: TransportMode.kmb,
        routeNo: no,
        bound: 'O',
        serviceType: '1',
        origZh: '荃灣',
        destZh: '屯門',
        jtMin: 30,
        stopIndices: const [7, 8],
        fares: const [9.4],
        gtfsId: 'KMB_$no',
      ));
      kmbBbiPartners[idx] = 'D4.2';
    }
    for (final no in bbiPartnerNosB) {
      final idx = routes.length;
      routes.add(DbRoute(
        idx: idx,
        opCode: 3,
        mode: TransportMode.lwb,
        routeNo: no,
        bound: 'O',
        serviceType: '1',
        origZh: '荃灣',
        destZh: '機場',
        jtMin: 45,
        stopIndices: const [7, 8],
        fares: const [19.8],
        gtfsId: 'LWB_$no',
      ));
      kmbBbiPartners[idx] = 'D5.1';
    }

    const firstEtas = [null, 1, 3, 5, 7, 9, 11, 13, 17, 19, 21, 23];
    final overrideEtas = <int, List<EtaEntry>>{
      for (var i = 0; i < firstEtas.length; i++)
        if (firstEtas[i] != null)
          i: [
            EtaEntry(minutes: firstEtas[i]!),
            EtaEntry(minutes: firstEtas[i]! + 12),
            EtaEntry(minutes: firstEtas[i]! + 24),
          ],
    };

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(390, 1100),
          devicePixelRatio: 1.0,
          textScaler: TextScaler.noScaling,
        ),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: applyGoldenFonts(AppTheme.light(), goldenFontFamily!),
          home: Scaffold(
            body: RouteSearchTab(
              userGpsLocation: null,
              onPickPlaceForPlanner: (_, _) {},
              initialQuery: '235',
              initialOperatorFilter: RouteOperatorFilter.kmb,
              overrideRoutes: routes,
              overrideStops: stops,
              overrideKmbBbi: {0: kmbBbiPartners},
              overrideStopEtas: overrideEtas,
              overrideNearestStopPos: 3, // 石蔭東邨
              overrideNearestWalkMin: 3,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Operator filtering sanity: 235 + 235M only (GMB 235 excluded)
    expect(find.text('2 條結果'), findsOneWidget);
    expect(find.text('235M'), findsOneWidget);
    // Tap KMB 235 row in vertical list to open its stops & BBI view
    await tester.tap(find.text('235').last);
    await tester.pumpAndSettle();

    expect(find.text('石蔭東邨'), findsOneWidget);
    expect(find.text('最近你 · 步行 3 分'), findsOneWidget);
    expect(find.textContaining('乘此線後轉 30 條路線有折扣'), findsOneWidget);

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/route_search_kmb_235.png'),
    );
  });
}
