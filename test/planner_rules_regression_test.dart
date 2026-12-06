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

  group('A1 backtracking & over-ride-then-walk-back penalty', () {
    test('penalizes backtracking leg where d(B,D) > d(A,D) + 150m', () {
      final db = TransitDatabase.instance;
      // 74A -> 大埔尾 -> 73A 麗坪路 style: board A closer to D than alight B
      const dest = TransitPlace(
        id: 'dest_lp',
        nameZh: '麗坪路',
        nameEn: 'Lai Ping Rd',
        subtitle: '',
        lat: 22.4110,
        lng: 114.2100,
        category: PlaceCategory.landmark,
      );
      final backtrackOpt = RouteOption(
        id: 'bt',
        title: '74A -> 73A',
        legs: [
          RouteLeg(
            mode: TransportMode.kmb,
            routeNo: '74A',
            routeDisplay: '74A',
            fromName: 'A',
            toName: 'B',
            stopsCount: 3,
            durationMin: 10,
            adultFare: 6.0,
            note: '',
            fromLat: 22.4160, // ~556m from dest
            fromLng: 114.2100,
            toLat: 22.4260, // ~1668m from dest (backtracked ~1112m!)
            toLng: 114.2100,
          ),
        ],
        totalTimeMin: 15,
        originalAdultFare: 6.0,
        discountedAdultFare: 6.0,
      );

      final pen = RoutePlanner.computeBacktrackPenaltyMin(
        backtrackOpt,
        db: db,
        dest: dest,
      );
      // extra ~ 1112 - 150 = 962m => (300 + 0.5*962)/60 ~ 13.0 min
      expect(pen, greaterThan(10.0));

      final penalized = backtrackOpt.copyWith(backtrackPenaltyMin: pen);
      expect(
        penalized.effectiveTotalTimeMin(),
        equals(15 + pen.round()),
      );
      expect(
        RoutePlanner.perceivedCost(penalized),
        greaterThan(RoutePlanner.perceivedCost(backtrackOpt)),
      );
    });

    test('penalizes over-ride-then-walk-back (cos < -0.5 and walk > 250m)', () {
      final db = TransitDatabase.instance;
      const dest = TransitPlace(
        id: 'dest_mid',
        nameZh: '中途',
        nameEn: 'Mid',
        subtitle: '',
        lat: 22.3050,
        lng: 114.1700,
        category: PlaceCategory.landmark,
      );
      final overrideOpt = RouteOption(
        id: 'or',
        title: 'Override',
        legs: [
          RouteLeg(
            mode: TransportMode.kmb,
            routeNo: '1',
            routeDisplay: '1',
            fromName: 'A',
            toName: 'B',
            stopsCount: 2,
            durationMin: 8,
            adultFare: 5.0,
            note: '',
            fromLat: 22.3000,
            fromLng: 114.1700,
            toLat: 22.3090, // over-rode north past dest (22.3050)
            toLng: 114.1700,
          ),
          RouteLeg(
            mode: TransportMode.walk,
            routeNo: '步行',
            routeDisplay: '步行',
            fromName: 'B',
            toName: '中途',
            stopsCount: 0,
            durationMin: 6,
            adultFare: 0.0,
            note: '',
            walkMin: 6,
            walkMeters: 450,
            fromLat: 22.3090,
            fromLng: 114.1700,
            toLat: 22.3050, // walking south back toward dest (cos = -1.0)
            toLng: 114.1700,
          ),
        ],
        totalTimeMin: 14,
        originalAdultFare: 5.0,
        discountedAdultFare: 5.0,
      );

      final pen = RoutePlanner.computeBacktrackPenaltyMin(
        overrideOpt,
        db: db,
        dest: dest,
      );
      expect(pen, greaterThanOrEqualTo(3.0));
    });
  });

  group('A2 short-trip filter', () {
    test('keeps pure-walk <=10m and drops transit not saving >=4m or walk >0.6x', () {
      final pureWalk = RouteOption(
        id: 'walk-direct',
        title: '直接步行前往（免費）',
        legs: [
          RouteLeg(
            mode: TransportMode.walk,
            routeNo: '步行',
            routeDisplay: '步行',
            fromName: 'A',
            toName: 'B',
            stopsCount: 0,
            durationMin: 9,
            adultFare: 0,
            note: '',
            walkMin: 9,
            walkMeters: 600,
          ),
        ],
        totalTimeMin: 9,
        originalAdultFare: 0,
        discountedAdultFare: 0,
      );
      final slowTransit = RouteOption(
        id: 'bus-slow',
        title: '九巴 1',
        legs: [
          RouteLeg(
            mode: TransportMode.walk,
            routeNo: '步行',
            routeDisplay: '步行',
            fromName: 'A',
            toName: 'S1',
            stopsCount: 0,
            durationMin: 3,
            adultFare: 0,
            note: '',
            walkMin: 3,
            walkMeters: 200,
          ),
          RouteLeg(
            mode: TransportMode.kmb,
            routeNo: '1',
            routeDisplay: '1',
            fromName: 'S1',
            toName: 'S2',
            stopsCount: 1,
            durationMin: 5,
            adultFare: 5.0,
            note: '',
          ),
        ],
        totalTimeMin: 8, // only 1m faster than 9m walk -> drop
        originalAdultFare: 5.0,
        discountedAdultFare: 5.0,
      );
      final fastLowWalkTransit = RouteOption(
        id: 'bus-fast',
        title: '專線小巴 2',
        legs: [
          RouteLeg(
            mode: TransportMode.walk,
            routeNo: '步行',
            routeDisplay: '步行',
            fromName: 'A',
            toName: 'S1',
            stopsCount: 0,
            durationMin: 2,
            adultFare: 0,
            note: '',
            walkMin: 2,
            walkMeters: 150, // <= 0.6 * 600 = 360
          ),
          RouteLeg(
            mode: TransportMode.gmb,
            routeNo: '2',
            routeDisplay: '2',
            fromName: 'S1',
            toName: 'S2',
            stopsCount: 1,
            durationMin: 3,
            adultFare: 4.0,
            note: '',
          ),
        ],
        totalTimeMin: 5, // <= 9 - 4 = 5 -> keep
        originalAdultFare: 4.0,
        discountedAdultFare: 4.0,
      );

      final filtered = RoutePlanner.filterShortTripTransitOptions(
        [pureWalk, slowTransit, fastLowWalkTransit],
      );
      expect(filtered.map((o) => o.id).toList(), ['walk-direct', 'bus-fast']);
    });
  });
}
