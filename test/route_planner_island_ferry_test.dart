import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/local_place_index.dart';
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

  test('Outlying island Cheung Chau widens walk radius for kept Sun Ferry piers while excluding hidden Po Toi', () async {
    final cheungChauFar = _place('長洲南角', 22.1925, 114.0310);
    final results = await RoutePlanner.planRoutes(
      shaTinStation,
      cheungChauFar,
      departureTimeHk: saturdayMorning,
      fetchLiveEta: false,
    );
    expect(results, isNotEmpty);

    final ferryToCc = results.where((opt) {
      return opt.legs.any((l) =>
          (l.mode == TransportMode.ferry ||
              l.mode == TransportMode.starFerry) &&
          l.toName.contains('長洲'));
    }).toList();
    expect(ferryToCc, isNotEmpty);

    final walkToDest = ferryToCc.first.legs.last;
    expect(walkToDest.mode, TransportMode.walk);
    expect(walkToDest.walkMeters ?? 0, greaterThan(1500));
    expect(walkToDest.durationMin, greaterThan(15));

    // When ferry mode is disabled, widening must not add ferry piers.
    final noFerryResults = await RoutePlanner.planRoutes(
      shaTinStation,
      cheungChauFar,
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
    final unmatchedPlace = _place('海岸無關點', 22.1925, 114.0310);
    final unmatchedResults = await RoutePlanner.planRoutes(
      shaTinStation,
      unmatchedPlace,
      departureTimeHk: saturdayMorning,
      fetchLiveEta: false,
    );
    expect(unmatchedResults, isEmpty);

    final mismatchedIsland = _place('南丫某點', 22.1925, 114.0310);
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

  test('Kept Sun Ferry outlying islands route cleanly while hidden non-Star/non-Sun islands are excluded', () async {
    // Kept Sun Ferry destinations (長洲 via 7005, 梅窩 via 7006, 坪洲 via 橫水渡 from 梅窩)
    final central = _place('中環', 22.2819, 114.1589);
    final cheungChau = _place('長洲', 22.20963, 114.02919);
    final muiWo = _place('梅窩', 22.2646, 114.0014);
    final pengChau = _place('坪洲', 22.28592, 114.04135);
    final sat10 = DateTime(2026, 12, 5, 10, 0);
    final wed10 = DateTime(2026, 12, 2, 10, 0);
    final sun10 = DateTime(2026, 12, 6, 10, 0);

    for (final (orig, dest) in [
      (central, cheungChau),
      (central, muiWo),
      (muiWo, pengChau),
    ]) {
      for (final dt in [wed10, sat10, sun10]) {
        final opts = await RoutePlanner.planRoutes(
          orig,
          dest,
          departureTimeHk: dt,
          fetchLiveEta: false,
        );
        expect(opts, isNotEmpty, reason: 'Expected Sun Ferry/bus routes ${orig.nameZh} -> ${dest.nameZh} at $dt');
      }
    }

    // Hidden non-Star/non-Sun islands (蒲台, 東平洲, 東龍洲, 塔門, 吉澳, 南丫島) must not plan or trigger non-operating notices.
    final hiddenTargets = [
      _place('蒲台', 22.1681, 114.26223),
      _place('東平洲', 22.54557, 114.43296),
      _place('東龍洲', 22.24819, 114.28959),
      _place('塔門', 22.47576, 114.36005),
      _place('吉澳漁民村', 22.55173, 114.28909),
      _place('南丫島', 22.22311, 114.11558),
    ];
    for (final h in hiddenTargets) {
      final opts = await RoutePlanner.planRoutes(
        central,
        h,
        departureTimeHk: sat10,
        fetchLiveEta: false,
      );
      expect(opts, isEmpty, reason: 'Hidden ferry destination ${h.nameZh} must not route');
      final nonOp = RoutePlanner.findNonOperatingRoutesToDest(
        h,
        departureTimeHk: wed10,
      );
      expect(nonOp, isEmpty, reason: 'Hidden ferry destination ${h.nameZh} must not return non-operating routes');
    }
  });

  test('LocalPlaceIndex skips hidden-only ferry piers and keeps visible piers', () async {
    await LocalPlaceIndex.instance.ensureLoaded();
    final hiddenPierResults = LocalPlaceIndex.instance
        .search('東平洲公眾碼頭')
        .where((r) => r.id.startsWith('stop_') && r.subtitle == '渡輪碼頭')
        .toList();
    expect(hiddenPierResults, isEmpty);

    final visiblePierResults = LocalPlaceIndex.instance
        .search('長洲渡輪碼頭')
        .where((r) => r.id.startsWith('stop_') && r.subtitle == '渡輪碼頭')
        .toList();
    expect(visiblePierResults, isNotEmpty);
  });
}
