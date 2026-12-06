// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:hk_transit_app/models/transit_models.dart';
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

  testWidgets('PlannerSearchCard hides payment selector and shows plain 現在出發 in now mode', (
    tester,
  ) async {
    final controller = PlannerController();
    addTearDown(controller.dispose);
    controller.setOrigin(const TransitPlace(
      id: 'sht',
      nameZh: '沙田站',
      nameEn: 'Sha Tin',
      category: PlaceCategory.mtr,
      subtitle: '',
      lat: 22.38315,
      lng: 114.18758,
    ));
    controller.setDest(const TransitPlace(
      id: 'kwt',
      nameZh: '觀塘站',
      nameEn: 'Kwun Tong',
      category: PlaceCategory.mtr,
      subtitle: '',
      lat: 22.3121,
      lng: 114.2255,
    ));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: controller,
              builder: (_, _) => PlannerSearchCard(
                controller: controller,
                onUseGps: () {},
                onPickDepartureTime: () {},
                onPlanRoutes: () {},
                onToggleMode: (_, _) {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('八達通'), findsNothing);
    expect(find.text('現在出發'), findsOneWidget);
    expect(find.textContaining('現在出發 ('), findsNothing);
    expect(find.text('成人'), findsOneWidget);
    final wDep = tester.getSize(find.ancestor(of: find.text('現在出發'), matching: find.byType(Container)).first).width;
    final wPax = tester.getSize(find.ancestor(of: find.text('成人'), matching: find.byType(Container)).first).width;
    expect(wDep, closeTo(wPax, 1.0));

    controller.setCustomDeparture(DateTime(2026, 12, 5, 9, 30));
    await tester.pump();
    expect(find.textContaining('09:30'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 350));
  });
}
