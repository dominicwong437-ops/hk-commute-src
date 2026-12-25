import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';

TransitPlace _place(String nameZh, double lat, double lng) => TransitPlace(
      id: nameZh,
      nameZh: nameZh,
      nameEn: nameZh,
      category: PlaceCategory.landmark,
      subtitle: '',
      lat: lat,
      lng: lng,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await ZoneService.instance.load();
  });

  group('ZoneService.zoneOf landmarks', () {
    test('returns B for Hong Kong Island + Ap Lei Chau and A for others', () {
      final zs = ZoneService.instance;
      final zoneB = <String, (double, double)>{
        '中環': (22.2819, 114.1585),
        '銅鑼灣': (22.2802, 114.1850),
        '堅尼地城': (22.2812, 114.1286),
        '香港仔': (22.2480, 114.1545),
        '赤柱': (22.2185, 114.2130),
        '鴨脷洲': (22.2435, 114.1515),
        '柴灣': (22.2645, 114.2368),
        '灣仔': (22.2775, 114.1731),
        '北角': (22.2910, 114.2005),
        '筲箕灣': (22.2788, 114.2285),
      };
      final zoneA = <String, (double, double)>{
        '尖沙咀': (22.2976, 114.1722),
        '旺角': (22.3193, 114.1694),
        '紅磡': (22.3033, 114.1816),
        '啟德': (22.3304, 114.1994),
        '荃灣': (22.3738, 114.1178),
        '東涌': (22.2892, 113.9412),
        '觀塘': (22.3122, 114.2263),
        '沙田': (22.3822, 114.1872),
        '屯門': (22.3916, 113.9770),
        '元朗': (22.4445, 114.0226),
      };

      for (final e in zoneB.entries) {
        expect(zs.zoneOf(e.value.$1, e.value.$2), 'B', reason: e.key);
      }
      for (final e in zoneA.entries) {
        expect(zs.zoneOf(e.value.$1, e.value.$2), 'A', reason: e.key);
      }
    });

    test('waterfront points on both sides of the harbour', () {
      final zs = ZoneService.instance;
      expect(zs.zoneOf(22.2976, 114.1722), 'A', reason: '尖沙咀');
      expect(zs.zoneOf(22.2775, 114.1731), 'B', reason: '灣仔');
      expect(zs.zoneOf(22.2819, 114.1585), 'B', reason: '中環');
      expect(zs.zoneOf(22.3033, 114.1816), 'A', reason: '紅磡');
      expect(zs.zoneOf(22.2880, 114.2125), 'B', reason: '鰂魚涌');
      expect(zs.zoneOf(22.3046, 114.1615), 'A', reason: '西九龍');
      expect(zs.zoneOf(22.2865, 114.1515), 'B', reason: '上環');
      expect(zs.zoneOf(22.2855, 114.1360), 'B', reason: '西環');
      expect(zs.zoneOf(22.3304, 114.1994), 'A', reason: '啟德');
      expect(zs.zoneOf(22.2910, 114.2005), 'B', reason: '北角');
      expect(zs.zoneOf(22.2435, 114.1515), 'B', reason: '鴨脷洲');
    });

    test('airportArea, borderArea, and islandExempt membership', () {
      final zs = ZoneService.instance;
      final nonRestricted = <String, (double, double)>{
        '筲箕灣': (22.2788, 114.2285),
        '柴灣': (22.2645, 114.2368),
        '小西灣': (22.2630, 114.2500),
        '赤柱': (22.2185, 114.2130),
        '西灣河': (22.2820, 114.2220),
      };
      for (final e in nonRestricted.entries) {
        expect(
          zs.isInAirportArea(e.value.$1, e.value.$2, nameZh: e.key),
          isFalse,
          reason: '${e.key} not in airportArea',
        );
        expect(
          zs.isInBorderArea(e.value.$1, e.value.$2, nameZh: e.key),
          isFalse,
          reason: '${e.key} not in borderArea',
        );
        expect(
          zs.isIslandExempt(e.value.$1, e.value.$2, nameZh: e.key),
          isFalse,
          reason: '${e.key} not in islandExempt',
        );
      }

      expect(zs.isInAirportArea(22.2892, 113.9412, nameZh: '東涌'), isTrue);
      expect(zs.isInAirportArea(22.3130, 113.9250, nameZh: '機場'), isTrue);
      expect(zs.isInAirportArea(22.2950, 114.0150, nameZh: '愉景灣'), isTrue);
      expect(zs.isInAirportArea(22.2650, 113.9980, nameZh: '梅窩'), isTrue);
      expect(zs.isInBorderArea(22.5150, 114.0655, nameZh: '落馬洲'), isTrue);
    });
  });

  group('RoutePlanner.isLegRestricted', () {
    test('R1/R2/R5: same-side harbour rules & MTR exemption', () {
      final db = TransitDatabase.instance;
      final mk = _place('旺角', 22.3193, 114.1694);
      final tst = _place('尖沙咀', 22.2976, 114.1722);
      final cen = _place('中環', 22.2819, 114.1585);
      final wc = _place('灣仔', 22.2775, 114.1731);

      final twlLeg = RouteLeg(
        mode: TransportMode.mtr,
        routeNo: 'TWL',
        routeDisplay: '荃灣綫',
        fromName: '旺角',
        toName: '尖沙咀',
        stopsCount: 3,
        durationMin: 6,
        adultFare: 5.5,
        fullAdultFare: 5.5,
        note: '',
        mtrLine: 'TWL',
      );
      expect(
        RoutePlanner.isLegRestricted(leg: twlLeg, origin: mk, dest: tst, db: db),
        isFalse,
      );

      final islLeg = RouteLeg(
        mode: TransportMode.mtr,
        routeNo: 'ISL',
        routeDisplay: '港島綫',
        fromName: '中環',
        toName: '灣仔',
        stopsCount: 2,
        durationMin: 4,
        adultFare: 4.9,
        fullAdultFare: 4.9,
        note: '',
        mtrLine: 'ISL',
      );
      expect(
        RoutePlanner.isLegRestricted(leg: islLeg, origin: cen, dest: wc, db: db),
        isFalse,
      );
    });

    test('R3/R5: AEL restricted when dest not in airportArea, EAL allowed', () {
      final db = TransitDatabase.instance;
      final tst = _place('尖沙咀', 22.2976, 114.1722);
      final taiWai = _place('大圍', 22.3730, 114.1785);
      final airport = _place('機場', 22.3130, 113.9250);

      final aelLeg = RouteLeg(
        mode: TransportMode.mtr,
        routeNo: 'AEL',
        routeDisplay: '機場快綫',
        fromName: '九龍',
        toName: '青衣',
        stopsCount: 1,
        durationMin: 10,
        adultFare: 65.0,
        fullAdultFare: 65.0,
        note: '',
        mtrLine: 'AEL',
      );
      expect(
        RoutePlanner.isLegRestricted(
            leg: aelLeg, origin: tst, dest: taiWai, db: db),
        isTrue,
      );
      expect(
        RoutePlanner.isLegRestricted(
            leg: aelLeg, origin: tst, dest: airport, db: db),
        isFalse,
      );

      final ealLeg = RouteLeg(
        mode: TransportMode.mtr,
        routeNo: 'EAL',
        routeDisplay: '東鐵綫',
        fromName: '尖東',
        toName: '大圍',
        stopsCount: 3,
        durationMin: 12,
        adultFare: 9.0,
        fullAdultFare: 9.0,
        note: '',
        mtrLine: 'EAL',
      );
      expect(
        RoutePlanner.isLegRestricted(
            leg: ealLeg, origin: tst, dest: taiWai, db: db),
        isFalse,
      );
    });

    test('R7: elderly flat concession exempts non-excluded routes', () {
      final db = TransitDatabase.instance;
      final tst = _place('尖沙咀', 22.2976, 114.1722);
      final taiWai = _place('大圍', 22.3730, 114.1785);
      final busLeg = RouteLeg(
        mode: TransportMode.kmb,
        routeNo: '101',
        routeDisplay: '101',
        fromName: '紅磡',
        toName: '中環',
        stopsCount: 5,
        durationMin: 15,
        adultFare: 12.1,
        fullAdultFare: 12.1,
        note: '',
      );
      expect(
        RoutePlanner.isLegRestricted(
          leg: busLeg,
          origin: tst,
          dest: taiWai,
          db: db,
          passengerType: PassengerType.elderly,
          paymentMethod: PaymentMethod.octopus,
        ),
        isFalse,
      );
    });

    test('R6: islandExempt endpoints detected', () {
      final zs = ZoneService.instance;
      expect(
        zs.isIslandExempt(22.2080, 114.0290, nameZh: '長洲'),
        isTrue,
      );
      expect(
        zs.isIslandExempt(22.2540, 113.8620, nameZh: '大澳'),
        isTrue,
      );
    });
  });

  group('route_flags.json sanity', () {
    test('loaded flags contain cross-harbour, airport, and border entries', () {
      final zs = ZoneService.instance;
      expect(zs.isLoaded, isTrue);
      // At least some routes should have flags loaded
      int hCount = 0, apCount = 0, bdCount = 0;
      for (int i = 0; i < 3000; i++) {
        final f = zs.flagsForRoute(i);
        if (f == null) continue;
        if (f.isCrossHarbour) hCount++;
        if (f.isAirport) apCount++;
        if (f.isBorder) bdCount++;
      }
      expect(hCount, greaterThan(100));
      expect(apCount, greaterThan(50));
      expect(bdCount, greaterThan(10));

      // N21A (idx 3095) has a stop in airportArea and must be classified ap=1
      final n21a = zs.flagsForRoute(3095);
      expect(n21a?.isAirport, isTrue);

      // 上水 and 天富 are NOT in borderArea; 落馬洲 IS in borderArea
      expect(zs.isInBorderArea(22.5010, 114.1280, nameZh: '上水'), isFalse);
      expect(zs.isInBorderArea(22.4630, 113.9970, nameZh: '天富'), isFalse);
      expect(zs.isInBorderArea(22.5150, 114.0655, nameZh: '落馬洲'), isTrue);
    });
  });
}
