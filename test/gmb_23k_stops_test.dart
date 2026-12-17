import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await TransitDatabase.instance.ensureLoaded();
  });

  test('GMB 23K (2001326 O) has official 10-stop sequence with 20008227 and 20006559', () {
    final db = TransitDatabase.instance;
    final route = db.routes.firstWhere(
      (r) =>
          r.mode == TransportMode.gmb &&
          r.routeNo == '23K' &&
          r.bound == 'O' &&
          r.serviceType == '1' &&
          r.gtfsId == '2001326',
    );
    final stopIds = route.stopIndices.map((i) => db.stops[i].stopId).toList();
    expect(stopIds, equals([
      '20001212',
      '20008227',
      '20008221',
      '20008222',
      '20001193',
      '20006559',
      '20008217',
      '20008216',
      '20008226',
      '20001212',
    ]));
  });

  test('GMB 23K (2001327 O) retains unchanged 4-stop sequence', () {
    final db = TransitDatabase.instance;
    final route = db.routes.firstWhere(
      (r) =>
          r.mode == TransportMode.gmb &&
          r.routeNo == '23K' &&
          r.bound == 'O' &&
          r.serviceType == '2' &&
          r.gtfsId == '2001327',
    );
    final stopIds = route.stopIndices.map((i) => db.stops[i].stopId).toList();
    expect(stopIds, equals([
      '20008222',
      '20001193',
      '20006559',
      '20008215',
    ]));
  });
}
