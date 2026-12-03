import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/route_geometry_service.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:latlong2/latlong.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('simplifyDouglasPeucker keeps exact endpoints, >=2 points, and respects tolerance', () {
    final pts = <LatLng>[
      const LatLng(22.3000, 114.1700),
      const LatLng(22.30005, 114.1710), // ~5.5m deviation
      const LatLng(22.3000, 114.1720),
      const LatLng(22.3020, 114.1740), // ~220m corner
      const LatLng(22.3000, 114.1760),
    ];

    final simplified = RouteGeometryService.simplifyDouglasPeucker(pts, 25.0);
    expect(simplified.first, pts.first);
    expect(simplified.last, pts.last);
    expect(simplified.length, lessThan(pts.length));
    expect(simplified.length, greaterThanOrEqualTo(2));
    expect(simplified, contains(const LatLng(22.3020, 114.1740)));

    final twoPt = RouteGeometryService.simplifyDouglasPeucker(
      [pts.first, pts.last],
      500.0,
    );
    expect(twoPt.length, 2);
  });

  test('RouteGeometryService decodes real asset off UI isolate, simplifies KMB 960, and reuses cache', () async {
    final db = TransitDatabase.instance;
    await db.ensureLoaded();

    final swDecode = Stopwatch()..start();
    await RouteGeometryService.instance.ensureLoaded();
    swDecode.stop();
    // ignore: avoid_print
    print('GEOM_DECODE_MS: ${swDecode.elapsedMilliseconds}');
    expect(RouteGeometryService.instance.loadedRouteCount, greaterThan(100));

    final kmb960 = db.routes.firstWhere(
      (r) => r.opCode == 0 && r.routeNo == '960',
    );
    final raw = RouteGeometryService.instance.getGeometry(kmb960);
    expect(raw, isNotNull);
    expect(raw!.length, greaterThan(50));

    final z11a = RouteGeometryService.instance.getSimplifiedGeometry(kmb960, zoom: 11.5);
    final z11b = RouteGeometryService.instance.getSimplifiedGeometry(kmb960, zoom: 12.0);
    final z13 = RouteGeometryService.instance.getSimplifiedGeometry(kmb960, zoom: 13.5);
    final z16 = RouteGeometryService.instance.getSimplifiedGeometry(kmb960, zoom: 16.0);

    expect(identical(z11a, z11b), isTrue); // Same bucket (0) reuses cached list
    expect(z11a!.length, lessThan(raw.length));
    expect(z13!.length, lessThanOrEqualTo(raw.length));
    expect(z16!.length, lessThanOrEqualTo(raw.length));
    expect(z11a.first, raw.first);
    expect(z11a.last, raw.last);

    // ignore: avoid_print
    print('KMB_960_PTS: raw=${raw.length} z11=${z11a.length} z13=${z13.length} z16=${z16.length}');
  });
}
