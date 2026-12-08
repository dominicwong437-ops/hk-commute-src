import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/screens/nearby_map_screen.dart';
import 'package:latlong2/latlong.dart';

void main() {
  test('offsetCenterForBottomPanel shifts center south proportionally to panel height', () {
    const target = LatLng(22.3260, 114.1700);
    expect(offsetCenterForBottomPanel(target, 16.0, 0.0), target);

    final half = offsetCenterForBottomPanel(target, 16.0, 360.0);
    expect(half.longitude, target.longitude);
    expect(half.latitude, lessThan(target.latitude));

    final full = offsetCenterForBottomPanel(target, 16.0, 720.0);
    expect(full.latitude, lessThan(half.latitude));
    expect((target.latitude - full.latitude) / (target.latitude - half.latitude), closeTo(2.0, 1e-6));
  });
}
