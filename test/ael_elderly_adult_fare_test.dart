import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';

TransitPlace _p(String nameZh, double lat, double lng) => TransitPlace(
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

  test('AEL elderly/JoyYou pays adult fare (120.0) on all dates; adult 120.0; child unchanged', () async {
    final hok = _p('香港站', 22.2850, 114.1581);
    final air = _p('機場', 22.3156, 113.9367);

    final results = await RoutePlanner.planRoutes(
      hok,
      air,
      departureTimeHk: DateTime(2026, 12, 6, 8, 50),
      fetchLiveEta: false,
    );
    expect(results, isNotEmpty);

    final aelOpt = results.firstWhere(
      (opt) => opt.legs.any(
        (l) => l.mode == TransportMode.mtr && l.mtrLine == 'AEL',
      ),
    );
    final aelLeg = aelOpt.legs.firstWhere((l) => l.mtrLine == 'AEL');
    expect(aelLeg.exactMtrFare, isNotNull);

    final ctrl = PlannerController();
    ctrl.setPaymentMethod(PaymentMethod.octopus);

    // Elderly/JoyYou on 2026-11-29 -> 120.0 (adult)
    ctrl.setPassengerType(PassengerType.elderly);
    ctrl.customDepartureHk = DateTime(2026, 11, 29, 10, 0);
    expect(ctrl.fareFor(aelOpt), closeTo(120.0, 0.01));

    // Elderly/JoyYou on 2027-07-01 -> 120.0 (adult)
    ctrl.customDepartureHk = DateTime(2027, 7, 1, 10, 0);
    expect(ctrl.fareFor(aelOpt), closeTo(120.0, 0.01));

    // Adult -> 120.0
    ctrl.setPassengerType(PassengerType.adult);
    ctrl.customDepartureHk = DateTime(2026, 11, 29, 10, 0);
    expect(ctrl.fareFor(aelOpt), closeTo(120.0, 0.01));

    // Child -> unchanged (exactMtrFare.child)
    ctrl.setPassengerType(PassengerType.child);
    expect(ctrl.fareFor(aelOpt), closeTo(aelLeg.exactMtrFare!.child, 0.01));
  });
}
