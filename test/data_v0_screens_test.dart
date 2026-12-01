import 'dart:async';
import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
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
    await AppPrefs.instance.ensureLoaded();
  });

  testWidgets('All main screens/tabs render safely at DataV 0 (db not loaded)', (
    tester,
  ) async {
    // 1. PlannerSearchCard (Planning tab) at DataV 0
    final ctrl = PlannerController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlannerSearchCard(
            controller: ctrl,
            onUseGps: () {},
            onPickDepartureTime: () {},
            onPlanRoutes: () {},
            onToggleMode: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    ctrl.dispose();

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
        'origin': {'id': 'SHT', 'nameZh': '沙田站', 'nameEn': 'Sha Tin', 'lat': 22.382, 'lng': 114.188, 'type': 'stop'},
        'dest': {'id': 'CEN', 'nameZh': '中環站', 'nameEn': 'Central', 'lat': 22.282, 'lng': 114.158, 'type': 'stop'},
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

    await tester.runAsync(() => TransitDatabase.instance.ensureLoaded());
    unawaited(controller.initDatabase(databaseLoader: () => completer.future));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('正在載入路線資料…'), findsOneWidget);

    completer.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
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

    // Tap Retry -> re-runs initDatabase() and recovers
    await tester.runAsync(() async {
      await TransitDatabase.instance.ensureLoaded();
    });
    await tester.tap(find.text('重試'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    expect(controller.dbError, isNull);
    expect(controller.origin, isNotNull);
    expect(controller.dest, isNotNull);
    controller.dispose();
  });

  testWidgets('Favourite chips fill focused field / replace dest, and long-press menu supports set origin/dest/edit/delete', (
    tester,
  ) async {
    await tester.runAsync(() => TransitDatabase.instance.ensureLoaded());
    const mk = TransitPlace(
      id: 'fav_mk',
      nameZh: '旺角站',
      nameEn: 'Mong Kok',
      lat: 22.319,
      lng: 114.169,
      category: PlaceCategory.mtr,
      subtitle: '港鐵',
    );
    const cwb = TransitPlace(
      id: 'fav_cwb',
      nameZh: '銅鑼灣站',
      nameEn: 'Causeway Bay',
      lat: 22.280,
      lng: 114.185,
      category: PlaceCategory.mtr,
      subtitle: '港鐵',
    );
    await AppPrefs.instance.toggleFavoritePlace(mk);
    await AppPrefs.instance.toggleFavoritePlace(cwb);

    await tester.pumpWidget(
      const MaterialApp(home: TransitHomePage()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Default init sets SHT -> CEN. Neither focused & both filled: tap chip replaces dest.
    await tester.tap(find.text('★ 旺角站'));
    await tester.pump();
    expect(find.text('旺角站'), findsWidgets);

    // Focus origin field, then tap ★ 銅鑼灣站 -> fills origin.
    await tester.tap(find.byType(PlannerPlaceTile).first);
    await tester.pump();
    await tester.tap(find.text('★ 銅鑼灣站'));
    await tester.pump();
    expect(find.text('銅鑼灣站'), findsWidgets);

    // Long-press shows menu: 設為起點 / 設為終點 / 編輯 / 刪除
    await tester.longPress(find.text('★ 旺角站'));
    await tester.pumpAndSettle();
    expect(find.text('設為起點'), findsOneWidget);
    expect(find.text('設為終點'), findsOneWidget);
    expect(find.text('編輯'), findsOneWidget);
    expect(find.text('刪除'), findsOneWidget);

    // Test 編輯
    await tester.tap(find.text('編輯'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '旺角東');
    await tester.tap(find.text('儲存'));
    await tester.pumpAndSettle();
    expect(find.text('★ 旺角東'), findsOneWidget);

    // Test 刪除
    await tester.longPress(find.text('★ 旺角東'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刪除'));
    await tester.pumpAndSettle();
    expect(find.text('★ 旺角東'), findsNothing);
    expect(AppPrefs.instance.isPlaceFavorite('fav_mk'), isFalse);
  });
}
