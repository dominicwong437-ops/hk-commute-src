import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/screens/nearby_map_screen.dart';
import 'package:latlong2/latlong.dart';

void main() {
  test('offsetCenterForBottomPanel handles collapsed, half, full, and drag panel heights', () {
    const target = LatLng(22.3260, 114.1700);
    const availH = 800.0;
    const collapsedH = 72.0;
    const halfH = availH * 0.45; // 360 px
    const fullH = availH * 0.90; // 720 px
    const dragH = 512.0;

    expect(offsetCenterForBottomPanel(target, 16.0, 0.0), target);

    final collapsed = offsetCenterForBottomPanel(target, 16.0, collapsedH);
    final half = offsetCenterForBottomPanel(target, 16.0, halfH);
    final drag = offsetCenterForBottomPanel(target, 16.0, dragH);
    final full = offsetCenterForBottomPanel(target, 16.0, fullH);

    // Each larger panel height shifts the camera center further south so the
    // target pin stays centered in the remaining visible map area above the sheet.
    expect(collapsed.latitude, lessThan(target.latitude));
    expect(half.latitude, lessThan(collapsed.latitude));
    expect(drag.latitude, lessThan(half.latitude));
    expect(full.latitude, lessThan(drag.latitude));

    expect((target.latitude - half.latitude) / (target.latitude - collapsed.latitude), closeTo(halfH / collapsedH, 1e-6));
    expect((target.latitude - drag.latitude) / (target.latitude - half.latitude), closeTo(dragH / halfH, 1e-6));
    expect((target.latitude - full.latitude) / (target.latitude - half.latitude), closeTo(fullH / halfH, 1e-6));
  });
}
