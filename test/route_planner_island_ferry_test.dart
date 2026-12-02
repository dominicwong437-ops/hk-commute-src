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
  final weekdayMorning = DateTime(2026, 6, 1, 10, 0);

  test('Outlying island Po Toi widens walk radius for ferry piers with realistic walk', () async {
    final poToiIslands = _place('蒲台群島', 22.17571, 114.27601);
    final results = await RoutePlanner.planRoutes(
      shaTinStation,
      poToiIslands,
      departureTimeHk: weekdayMorning,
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
      departureTimeHk: weekdayMorning,
      enabledModes: const {
        TransportMode.mtr,
        TransportMode.kmb,
        TransportMode.ctb,
        TransportMode.gmb,
      },
      fetchLiveEta: false,
    );
    expect(noFerryResults, isEmpty);

    // City destinations with stops within radius must never widen walk legs > 1.5km.
    final tsimShaTsui = _place('尖沙咀', 22.2976, 114.1722);
    final cityResults = await RoutePlanner.planRoutes(
      shaTinStation,
      tsimShaTsui,
      departureTimeHk: weekdayMorning,
      fetchLiveEta: false,
    );
    expect(cityResults, isNotEmpty);
    for (final opt in cityResults.take(5)) {
      for (final leg in opt.legs.where((l) => l.mode == TransportMode.walk)) {
        expect(leg.walkMeters ?? 0, lessThanOrEqualTo(1500));
      }
    }
  });

  test('Outlying islands probe from Sha Tin Station', () async {
    final targets = <(String, double, double)>[
      ('坪洲', 22.28484, 114.03841),
      ('塔門', 22.47576, 114.36005),
      ('吉澳', 22.55173, 114.28909),
      ('南丫島', 22.22311, 114.11558),
      ('東龍洲', 22.25508, 114.29682),
    ];
    for (final (name, lat, lng) in targets) {
      final results = await RoutePlanner.planRoutes(
        shaTinStation,
        _place(name, lat, lng),
        departureTimeHk: weekdayMorning,
        fetchLiveEta: false,
      );
      final topSummary = results.isEmpty
          ? 'EMPTY'
          : results.first.legs.map((l) => '${l.mode.name}:${l.routeNo}').join(' -> ');
      // ignore: avoid_print
      print('PROBE 沙田站 -> $name: ${results.length} options | top=$topSummary');
      if (name != '東龍洲') {
        expect(results, isNotEmpty);
      }
    }
  });
}
