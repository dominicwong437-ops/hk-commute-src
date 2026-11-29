import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/services/hk_location_search_service.dart';
import 'package:hk_transit_app/services/local_place_index.dart';
import 'package:hk_transit_app/widgets/planner_search_card.dart';
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    LocalPlaceIndex.instance.resetForTest();
    HkLocationSearchService.clientFactoryForTesting = null;
  });

  setUp(() async {
    await LocalPlaceIndex.instance.loadFromRawForTest(
      '{"schemaVersion":1,"minAppVersion":"1.0.0","places":[{"id":"ha_qmh","zh":"瑪麗醫院","en":"Queen Mary Hospital","lat":22.2704,"lng":114.1312,"type":"hospital"}]}',
    );
  });

  testWidgets('offline HTTP failure shows local results and offline hint without error banner', (
    tester,
  ) async {
    HkLocationSearchService.clientFactoryForTesting = () => MockClient(
          (_) async => throw const SocketException('Offline'),
        );

    final ctrl = PlannerController();
    await tester.runAsync(() => ctrl.initDatabase());
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PlannerSearchCard(
              controller: ctrl,
              onUseGps: () {},
              onPickDepartureTime: () {},
              onPlanRoutes: () {},
              onToggleMode: (_, _) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Tap origin field to open inline search
    await tester.tap(find.byType(InkWell).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Type a query with < 5 local matches so online fallback is attempted & fails
    await tester.enterText(find.byType(TextField).first, '瑪麗醫院');
    await tester.pump();

    // Local results shown immediately
    expect(find.textContaining('瑪麗醫院'), findsWidgets);

    // Wait past debounce (450ms) so online search runs and fails offline
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();

    // Offline hint shown, local results still shown, no error banner
    expect(find.text('離線：只顯示本地結果'), findsOneWidget);
    expect(find.textContaining('找不到相符的地政總署地點'), findsNothing);
  });
}
