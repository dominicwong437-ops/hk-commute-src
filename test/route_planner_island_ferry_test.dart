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
}
