import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/screens/transit_home_page.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      PlannerInputPersistence.storageKey: jsonEncode({
        'schemaVersion': PlannerInputsSnapshot.currentSchemaVersion,
        'useCurrentLocation': false,
        'paymentMethod': 'invalid_method',
        'passengerType': 999,
        'searchRadiusMeters': -50,
        'enabledModes': ['kmb'],
        'sortBy': 'nonexistent_sort',
      }),
    });
    PlannerInputPersistence.instance.resetForTesting();
    await AppPrefs.instance.ensureLoaded();
    await PlannerInputPersistence.instance.preload();
  });

  testWidgets('Planning tab survives AppLifecycleState paused -> resumed with saved inputs', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: TransitHomePage(),
      ),
    );
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    expect(find.byType(ErrorWidget), findsNothing);
    expect(find.byType(TransitHomePage), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('PlannerInputsSnapshot.fromJson discards invalid fields without throwing', () {
    final snap = PlannerInputsSnapshot.fromJson({
      'schemaVersion': PlannerInputsSnapshot.currentSchemaVersion,
      'useCurrentLocation': 'not_a_bool',
      'origin': 'bad_origin',
      'dest': 123,
      'customDepartureHk': 'not-a-date',
      'paymentMethod': 'unknown',
      'passengerType': 'invalid',
      'searchRadiusMeters': -10,
      'enabledModes': [123, 'unknown_mode'],
      'sortBy': 'invalid_sort',
    });
    expect(snap, isNotNull);
    expect(snap!.sortBy, equals('less_walk'));
    expect(snap.origin, isNull);
    expect(snap.dest, isNull);
    expect(snap.customDepartureHk, isNull);
  });
}
