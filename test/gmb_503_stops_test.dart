import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await TransitDatabase.instance.ensureLoaded();
  });

  test('GMB 503 (2004461 I) includes stop 20023890 and matching fares length', () {
    final db = TransitDatabase.instance;
    final route = db.routes.firstWhere(
      (r) =>
          r.mode == TransportMode.gmb &&
          r.routeNo == '503' &&
          r.bound == 'I' &&
          r.serviceType == '1' &&
          r.gtfsId == '2004461',
    );
    final stopIds = route.stopIndices.map((i) => db.stops[i].stopId).toList();
    expect(stopIds, equals([
      '20004165',
      '20012126',
      '20001473',
      '20012127',
      '20023890',
      '20012128',
      '20003249',
      '20012129',
      '20019733',
      '20012604',
    ]));
    expect(route.fares.length, equals(route.stopIndices.length));
  });

  test('GMB 503K (2009576 I) includes stop 20023891 and matching fares length', () {
    final db = TransitDatabase.instance;
    final route = db.routes.firstWhere(
      (r) =>
          r.mode == TransportMode.gmb &&
          r.routeNo == '503K' &&
          r.bound == 'I' &&
          r.serviceType == '3' &&
          r.gtfsId == '2009576',
    );
    final stopIds = route.stopIndices.map((i) => db.stops[i].stopId).toList();
    expect(stopIds, equals([
      '20012126',
      '20001473',
      '20012127',
      '20023891',
      '20012128',
      '20003249',
      '20012129',
      '20019733',
      '20012604',
    ]));
    expect(route.fares.length, equals(route.stopIndices.length));
  });
}
