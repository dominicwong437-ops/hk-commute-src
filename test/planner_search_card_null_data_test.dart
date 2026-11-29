// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:hk_transit_app/widgets/planner_search_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PlannerInputPersistence.instance.resetForTesting();
    await AppPrefs.instance.ensureLoaded();
  });

  testWidgets('PlannerSearchCard renders safely before data is loaded (origin/dest null)', (
    tester,
  ) async {
    final controller = PlannerController();
    expect(controller.origin, isNull);
    expect(controller.dest, isNull);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlannerSearchCard(
            controller: controller,
            onUseGps: () {},
            onPickDepartureTime: () {},
            onPlanRoutes: () {},
            onToggleMode: (_, _) {},
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(ErrorWidget), findsNothing);
    controller.dispose();
  });

  testWidgets('PlannerSearchCard shows dbError and Retry button when initDatabase fails', (
    tester,
  ) async {
    final controller = PlannerController();
    controller.dbError = '載入車站資料失敗：network error';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlannerSearchCard(
            controller: controller,
            onUseGps: () {},
            onPickDepartureTime: () {},
            onPlanRoutes: () {},
            onToggleMode: (_, _) {},
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('載入車站資料失敗：network error'), findsOneWidget);
    expect(find.text('重試'), findsOneWidget);
    controller.dispose();
  });
}
