import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/data/mtr_guide_data.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';

TransitPlace _place(
  String id,
  String nameZh,
  double lat,
  double lng, {
  PlaceCategory category = PlaceCategory.landmark,
}) =>
    TransitPlace(
      id: id,
      nameZh: nameZh,
      nameEn: nameZh,
      category: category,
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

  final taiHing = _place('osm_way_220339640', '大興花園第一期', 22.40006, 113.97263);
  final shaTinMtr = _place('SHT', '沙田', 22.38315, 114.18758, category: PlaceCategory.mtr);
  final cuhk = _place('cuhk', '香港中文大學 (中大)', 22.4196, 114.2068);
  final weekdayMorning = DateTime(2026, 12, 2, 9, 0);

  test('destWideMtrRadius widens CUHK landmark to 1000m without changing ordinary places', () {
    expect(ZoneService.instance.destWideMtrRadius(cuhk, 400), 1000);
    expect(ZoneService.instance.destWideMtrRadius(taiHing, 400), 400);
    final hkuMtr = _place('HKU', '香港大學站', 22.2839, 114.1355, category: PlaceCategory.mtr);
    expect(ZoneService.instance.destWideMtrRadius(hkuMtr, 400), 400);
  });

  test('Pure-MTR/EAL option alighting 大學站 is generated for CUHK at default radius with estimateHkWalk final walk', () async {
    final opts = await RoutePlanner.planRoutes(
      shaTinMtr,
      cuhk,
      departureTimeHk: weekdayMorning,
      fetchLiveEta: false,
    );
    final uniPureMtr = opts.where((o) =>
        o.legs.any((l) => l.mode == TransportMode.mtr && l.toName.contains('大學')) &&
        o.legs.every((l) => l.mode == TransportMode.mtr || l.mode == TransportMode.walk));
    expect(uniPureMtr, isNotEmpty);

    final walkToDest = uniPureMtr.first.legs.last;
    expect(walkToDest.mode, TransportMode.walk);
    final nearestUniExit = MtrGuideData.nearestExitTo('UNI', cuhk.lat, cuhk.lng);
    final expectedWalk = MtrGuideData.estimateHkWalk(
      fromLat: nearestUniExit?.$1.lat ?? 22.41366,
      fromLng: nearestUniExit?.$1.lng ?? 114.21004,
      toLat: cuhk.lat,
      toLng: cuhk.lng,
      overrideStraightMeters: nearestUniExit?.$2,
      mtrStationCode: 'UNI',
    );
    expect(walkToDest.walkMeters, expectedWalk.walkMeters);
    expect(walkToDest.durationMin, expectedWalk.minutes);
  });

  test('大興花園 -> CUHK includes option alighting 大學站 at default radius', () async {
    final opts = await RoutePlanner.planRoutes(
      taiHing,
      cuhk,
      departureTimeHk: weekdayMorning,
      fetchLiveEta: false,
    );
    expect(opts, isNotEmpty);
    final hasUni = opts.any((o) =>
        o.legs.any((l) => l.mode == TransportMode.mtr && l.toName.contains('大學')));
    expect(hasUni, isTrue);
  });
}
