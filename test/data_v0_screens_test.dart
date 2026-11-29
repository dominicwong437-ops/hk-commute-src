import 'dart:async';
import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/screens/nearby_map_screen.dart';
import 'package:hk_transit_app/screens/route_search_screen.dart';
import 'package:hk_transit_app/screens/traffic_news_screen.dart';
import 'package:hk_transit_app/screens/transit_home_page.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/widgets/planner_search_card.dart';
import 'package:hk_transit_app/widgets/settings_sheet.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PlannerInputPersistence.instance.resetForTesting();
    TransitDatabase.instance.resetForTest();
    await AppPrefs.instance.ensureLoaded();
  });

  testWidgets('All main screens/tabs render safely at DataV 0 (db not loaded)', (
    tester,
  ) async {
    // 1. TransitHomePage (Planning tab)
    await tester.pumpWidget(const MaterialApp(home: TransitHomePage()));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());

    // 2. RouteSearchTab (Routes tab)
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteSearchTab(
            userGpsLocation: null,
            onPickPlaceForPlanner: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    // 3. NearbyMapTab (Map tab)
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NearbyMapTab(
            initialCenter: LatLng(22.3193, 114.1694),
            userGpsLocation: null,
            searchRadiusMeters: 500,
            initialBottomTab: 0,
            isVisible: false,
            onRadiusChanged: (_) {},
            onUserGpsUpdated: (_) {},
            onPickPlaceForPlanner: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    // 4. TrafficNewsScreen (Messages tab)
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: TrafficNewsTab(isVisible: false),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    // 5. Settings sheet
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showAppSettingsSheet(ctx),
              child: const Text('Settings'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Cold start with delayed initDatabase shows loading then restores inputs', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      PlannerInputPersistence.storageKey: jsonEncode({
        'schemaVersion': PlannerInputsSnapshot.currentSchemaVersion,
        'useCurrentLocation': false,
        'origin': {'nameZh': '中環碼頭', 'nameEn': 'Central Pier', 'lat': 22.287, 'lng': 114.158},
        'dest': {'nameZh': '長洲', 'nameEn': 'Cheung Chau', 'lat': 22.209, 'lng': 114.028},
        'sortBy': 'fastest',
      }),
    });
    PlannerInputPersistence.instance.resetForTesting();

    final controller = PlannerController();
    final completer = Completer<void>();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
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
    );

    unawaited(controller.initDatabase(databaseLoader: () => completer.future));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('正在載入路線資料…'), findsOneWidget);

    await TransitDatabase.instance.ensureLoaded();
    completer.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(controller.sortBy, equals('fastest'));
    expect(controller.origin, isNotNull);
    expect(controller.dest, isNotNull);
    controller.dispose();
  });

  testWidgets('initDatabase timeout sets dbError and shows Retry button', (
    tester,
  ) async {
    final controller = PlannerController();
    final neverCompletes = Completer<void>();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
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
    );

    unawaited(
      controller.initDatabase(
        databaseLoader: () => neverCompletes.future,
        timeout: const Duration(milliseconds: 50),
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(controller.dbError, isNotNull);
    expect(find.text('重試'), findsOneWidget);
    controller.dispose();
  });
}
