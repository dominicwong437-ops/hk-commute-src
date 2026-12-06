import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/data/mtr_guide_data.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppPrefs.instance.resetForTesting();
  });

  test('default walk speed keeps estimateHkWalk unchanged', () {
    expect(AppPrefs.instance.walkSpeedKmh, AppPrefs.kDefaultWalkSpeedKmh);
    expect(AppPrefs.instance.walkSpeedMultiplier, 1.0);

    final base = MtrGuideData.estimateHkWalk(
      fromLat: 22.3000,
      fromLng: 114.1700,
      toLat: 22.3060,
      toLng: 114.1700,
    );
    final explicitDefault = MtrGuideData.estimateHkWalk(
      fromLat: 22.3000,
      fromLng: 114.1700,
      toLat: 22.3060,
      toLng: 114.1700,
      walkSpeedMultiplier: 1.0,
    );

    expect(base.walkMeters, explicitDefault.walkMeters);
    expect(base.minutes, explicitDefault.minutes);
  });

  test('1.5x slower walk speed scales minutes ~1.5x with meters unchanged',
      () async {
    await AppPrefs.instance.setWalkSpeedKmh(4.5);
    final fast = MtrGuideData.estimateHkWalk(
      fromLat: 22.3000,
      fromLng: 114.1700,
      toLat: 22.3060,
      toLng: 114.1700,
    );

    await AppPrefs.instance.setWalkSpeedKmh(3.0); // 1.5x slower than 4.5 km/h
    final slow = MtrGuideData.estimateHkWalk(
      fromLat: 22.3000,
      fromLng: 114.1700,
      toLat: 22.3060,
      toLng: 114.1700,
    );

    expect(slow.walkMeters, fast.walkMeters);
    final ratio = slow.minutes / fast.minutes;
    expect(ratio, closeTo(1.5, 0.25));
  });

  test('walkSpeedKmh persists across AppPrefs reload', () async {
    await AppPrefs.instance.ensureLoaded();
    await AppPrefs.instance.setWalkSpeedKmh(5.2);
    expect(AppPrefs.instance.walkSpeedKmh, 5.2);

    AppPrefs.instance.resetForTesting();
    expect(AppPrefs.instance.walkSpeedKmh, AppPrefs.kDefaultWalkSpeedKmh);
    await AppPrefs.instance.ensureLoaded();
    expect(AppPrefs.instance.walkSpeedKmh, 5.2);
  });

  test('changing walkSpeedKmh recomputes walk minutes immediately (no stale cache)',
      () async {
    await AppPrefs.instance.setWalkSpeedKmh(AppPrefs.kDefaultWalkSpeedKmh);
    final first = MtrGuideData.estimateHkWalk(
      fromLat: 22.3000,
      fromLng: 114.1700,
      toLat: 22.3060,
      toLng: 114.1700,
    );

    await AppPrefs.instance.setWalkSpeedKmh(3.0);
    final recomputed = MtrGuideData.estimateHkWalk(
      fromLat: 22.3000,
      fromLng: 114.1700,
      toLat: 22.3060,
      toLng: 114.1700,
    );

    expect(recomputed.walkMeters, first.walkMeters);
    expect(recomputed.minutes, greaterThan(first.minutes));
  });

  test('route_search_screen nearest-stop walkMin scales with walkSpeedMultiplier',
      () async {
    const double bestDist = 750.0; // 10 min at base 75 m/min
    await AppPrefs.instance.setWalkSpeedKmh(AppPrefs.kDefaultWalkSpeedKmh);
    final defaultMin =
        (bestDist / (75 * AppPrefs.instance.walkSpeedMultiplier))
            .clamp(1, 30)
            .round();
    expect(defaultMin, 10);

    await AppPrefs.instance.setWalkSpeedKmh(3.0);
    final slowMin =
        (bestDist / (75 * AppPrefs.instance.walkSpeedMultiplier))
            .clamp(1, 30)
            .round();
    expect(slowMin, greaterThan(defaultMin));
  });
}
