import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    await TransitDatabase.instance.ensureLoaded();
  });

  // 8CE4B83B45F22F1F: 九龍工業學校 (22.3338, 114.15855)
  const ktsLat = 22.3338;
  const ktsLng = 114.15855;

  // 1 degree lat ≈ 111,195 m
  double latOffsetMeters(double meters) => meters / 111195.0;

  group('Egress walk leg at 0, 1, 30, 45, 46 m', () {
    const origin = TransitPlace(
      id: 'mtr_SHT',
      nameZh: '沙田站',
      nameEn: 'Sha Tin Station',
      subtitle: '港鐵',
      lat: 22.3827,
      lng: 114.1880,
      category: PlaceCategory.mtr,
    );

    test('d = 0 m (dest IS the alighting stop 8CE4B83B45F22F1F): no extra egress walk', () async {
      const dest = TransitPlace(
        id: '8CE4B83B45F22F1F',
        nameZh: '九龍工業學校',
        nameEn: 'Kowloon Technical School',
        subtitle: '',
        lat: ktsLat,
        lng: ktsLng,
        category: PlaceCategory.busStop,
      );

      final options = await RoutePlanner.planRoutes(origin, dest);
      expect(options, isNotEmpty);
      final alightingAtKts = options.where(
        (o) => o.legs.any((l) => l.mode != TransportMode.walk && l.toName.contains('九龍工業學校')),
      );
      for (final opt in alightingAtKts) {
        expect(opt.legs.last.mode, isNot(TransportMode.walk));
      }
    });

    for (final distM in [1.0, 30.0, 45.0, 46.0]) {
      test('d = ${distM.toInt()} m from 九龍工業學校: always adds egress walk leg (>= 1 min)', () async {
        final dest = TransitPlace(
          id: 'landmark_${distM.toInt()}m',
          nameZh: '測試目的地${distM.toInt()}米',
          nameEn: 'Test Dest ${distM.toInt()}m',
          subtitle: '',
          lat: ktsLat + latOffsetMeters(distM),
          lng: ktsLng,
          category: PlaceCategory.landmark,
        );

        final options = await RoutePlanner.planRoutes(origin, dest);
        expect(options, isNotEmpty);
        for (final opt in options) {
          expect(opt.legs.last.mode, TransportMode.walk, reason: '${opt.title} missing egress walk');
          expect(opt.legs.last.toName, dest.nameZh);
          expect(opt.legs.last.durationMin, greaterThanOrEqualTo(1));
          expect(
            opt.totalTimeMin,
            opt.legs.fold<int>(0, (sum, l) => sum + l.durationMin),
          );
        }
      });
    }

    test('negative test: destination IS MTR station itself (KOT)', () async {
      const dest = TransitPlace(
        id: 'KOT',
        nameZh: '九龍塘站',
        nameEn: 'Kowloon Tong Station',
        subtitle: '港鐵',
        lat: 22.3369,
        lng: 114.1762,
        category: PlaceCategory.mtr,
      );

      final options = await RoutePlanner.planRoutes(origin, dest);
      expect(options, isNotEmpty);
      final mtrOnly = options.where(
        (o) => o.legs.every((l) => l.mode == TransportMode.mtr || l.mode == TransportMode.walk),
      );
      expect(mtrOnly, isNotEmpty);
    });
  });
}
