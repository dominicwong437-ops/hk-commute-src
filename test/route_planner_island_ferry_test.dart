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
    await TransitDatabase.instance.ensureLoaded();
    await ZoneService.instance.load();
  });

  final shaTinStation = _place('沙田站', 22.38315, 114.18758);
  final saturdayMorning = DateTime(2026, 6, 6, 10, 0);

  test('Outlying island Po Toi widens walk radius for ferry piers with realistic walk', () async {
    final poToiIslands = _place('蒲台群島', 22.17571, 114.27601);
    // Po Toi kaito does not run on Mondays.
    final mondayResults = await RoutePlanner.planRoutes(
      shaTinStation,
      poToiIslands,
      departureTimeHk: DateTime(2026, 6, 1, 10, 0),
      fetchLiveEta: false,
    );
    expect(mondayResults, isEmpty);

    final results = await RoutePlanner.planRoutes(
      shaTinStation,
      poToiIslands,
      departureTimeHk: saturdayMorning,
      fetchLiveEta: false,
    );
    expect(results, isNotEmpty);

    final ferryToPoToi = results.where((opt) {
      final hasPoToiFerry = opt.legs.any((l) =>
          (l.mode == TransportMode.ferry ||
              l.mode == TransportMode.starFerry) &&
          l.toName.contains('蒲台'));
      return hasPoToiFerry;
    }).toList();
    expect(ferryToPoToi, isNotEmpty);

    final firstOpt = ferryToPoToi.first;
    final walkToDest = firstOpt.legs.last;
    expect(walkToDest.mode, TransportMode.walk);
    expect(walkToDest.walkMeters ?? 0, greaterThan(2000));
    expect(walkToDest.durationMin, greaterThan(20));

    // When ferry mode is disabled, widening must not add ferry piers.
    final noFerryResults = await RoutePlanner.planRoutes(
      shaTinStation,
      poToiIslands,
      departureTimeHk: saturdayMorning,
      enabledModes: const {
        TransportMode.mtr,
        TransportMode.kmb,
        TransportMode.ctb,
        TransportMode.gmb,
      },
      fetchLiveEta: false,
    );
    expect(noFerryResults, isEmpty);

    // Beyond 1500 m, places without a matching island keyword must be capped at 1500 m.
    final unmatchedPlace = _place('海岸無關點', 22.17571, 114.27601);
    final unmatchedResults = await RoutePlanner.planRoutes(
      shaTinStation,
      unmatchedPlace,
      departureTimeHk: saturdayMorning,
      fetchLiveEta: false,
    );
    expect(unmatchedResults, isEmpty);

    final mismatchedIsland = _place('塔門某點', 22.17571, 114.27601);
    final mismatchedResults = await RoutePlanner.planRoutes(
      shaTinStation,
      mismatchedIsland,
      departureTimeHk: saturdayMorning,
      fetchLiveEta: false,
    );
    expect(mismatchedResults, isEmpty);

    // City destinations with stops within radius must never widen walk legs > 1.5km.
    final tsimShaTsui = _place('尖沙咀', 22.2976, 114.1722);
    final cityResults = await RoutePlanner.planRoutes(
      shaTinStation,
      tsimShaTsui,
      departureTimeHk: saturdayMorning,
      fetchLiveEta: false,
    );
    expect(cityResults, isNotEmpty);
    for (final opt in cityResults.take(5)) {
      for (final leg in opt.legs.where((l) => l.mode == TransportMode.walk)) {
        expect(leg.walkMeters ?? 0, lessThanOrEqualTo(1500));
      }
    }
  });

  test('Outlying islands probe from Sha Tin Station picks same-island piers', () async {
    final targets = <(String, String, double, double)>[
      ('坪洲', '坪洲', 22.28484, 114.03841),
      ('塔門', '塔門', 22.47576, 114.36005),
      ('吉澳漁民村', '吉澳', 22.55173, 114.28909),
      ('南丫島', '南丫', 22.22311, 114.11558),
      ('東龍洲炮台', '東龍', 22.25508, 114.29682),
    ];
    for (final (name, expectedPierKw, lat, lng) in targets) {
      final results = await RoutePlanner.planRoutes(
        shaTinStation,
        _place(name, lat, lng),
        departureTimeHk: saturdayMorning,
        fetchLiveEta: false,
      );
      expect(results, isNotEmpty);
      final ferryLeg = results.first.legs.firstWhere(
        (l) => l.mode == TransportMode.ferry || l.mode == TransportMode.starFerry,
      );
      expect(ferryLeg.toName, contains(expectedPierKw));
    }
  });

  test('5 islands real-DB routing across Wed 2026-12-02 vs Sat vs Sun and non-operating detection', () async {
    final central = _place('中環', 22.2819, 114.1589);
    final poToi = _place('蒲台', 22.1681, 114.26223);
    final tungLung = _place('東龍洲', 22.24819, 114.28959);
    final tungPing = _place('東平洲', 22.54557, 114.43296);
    final pengChau = _place('坪洲', 22.28592, 114.04135);
    final cheungChau = _place('長洲', 22.20963, 114.02919);

    final wed10 = DateTime(2026, 12, 2, 10, 0);
    final sat10 = DateTime(2026, 12, 5, 10, 0);
    final sun08 = DateTime(2026, 12, 6, 8, 0);
    final sun10 = DateTime(2026, 12, 6, 10, 0);

    // Po Toi: no sailing on Wednesday (Tue/Thu/Sat/Sun/PH only),
    // but reachable on Sat 10:00 and Sun 10:00 (via Stanley CTB->Blake Pier).
    final poToiWed = await RoutePlanner.planRoutes(
      central,
      poToi,
      departureTimeHk: wed10,
      fetchLiveEta: false,
    );
    expect(poToiWed, isEmpty);
    final poToiNonOp = RoutePlanner.findNonOperatingRoutesToDest(
      poToi,
      departureTimeHk: wed10,
    );
    expect(poToiNonOp, isNotEmpty);
    expect(
      poToiNonOp.any((r) => !r.operatesOnDay(wed10, TransitDatabase.instance.holidays)),
      isTrue,
    );

    final poToiSat = await RoutePlanner.planRoutes(
      central,
      poToi,
      departureTimeHk: sat10,
      fetchLiveEta: false,
    );
    expect(poToiSat, isNotEmpty);

    final poToiSun = await RoutePlanner.planRoutes(
      central,
      poToi,
      departureTimeHk: sun10,
      fetchLiveEta: false,
    );
    expect(poToiSun, isNotEmpty);

    // Tung Ping Chau: no sailing on Wednesday (Sat/Sun/PH only);
    // reachable on Sat 10:00 (15:30 boat via UNI Exit D 451m) and Sun 08:00 (09:00 boat).
    final tpcWed = await RoutePlanner.planRoutes(
      central,
      tungPing,
      departureTimeHk: wed10,
      fetchLiveEta: false,
    );
    expect(tpcWed, isEmpty);
    final tpcNonOp = RoutePlanner.findNonOperatingRoutesToDest(
      tungPing,
      departureTimeHk: wed10,
    );
    expect(tpcNonOp, isNotEmpty);
    expect(
      tpcNonOp.any((r) => !r.operatesOnDay(wed10, TransitDatabase.instance.holidays)),
      isTrue,
    );

    final tpcSat = await RoutePlanner.planRoutes(
      central,
      tungPing,
      departureTimeHk: sat10,
      fetchLiveEta: false,
    );
    expect(tpcSat, isNotEmpty);

    final tpcSun08 = await RoutePlanner.planRoutes(
      central,
      tungPing,
      departureTimeHk: sun08,
      fetchLiveEta: false,
    );
    expect(tpcSun08, isNotEmpty);

    // Tung Lung Chau, Peng Chau, Cheung Chau operate across Wed/Sat/Sun.
    for (final dest in [tungLung, pengChau, cheungChau]) {
      for (final dt in [wed10, sat10, sun10]) {
        final opts = await RoutePlanner.planRoutes(
          central,
          dest,
          departureTimeHk: dt,
          fetchLiveEta: false,
        );
        expect(opts, isNotEmpty, reason: 'Expected routes to ${dest.nameZh} at $dt');
      }
    }
  });
}
