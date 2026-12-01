import 'dart:convert';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/transit_home_page.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/error_diagnostics_service.dart';
import 'package:hk_transit_app/services/local_place_index.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'golden_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? goldenFontFamily;
  late Directory diagDir;

  setUpAll(() async {
    goldenFontFamily = await loadGoldenFonts();
  });

  setUp(() async {
    diagDir = await Directory.systemTemp.createTemp('hk_planner_golden_');
    ErrorDiagnosticsService.instance.logFileProviderForTest =
        () => File('${diagDir.path}/last_error.json');

    final modesExceptGmb = kDefaultEnabledTransitModes
        .where((m) => m != TransportMode.gmb)
        .map((m) => m.name)
        .toList();

    SharedPreferences.setMockInitialValues({
      'hk_transit_app_state_v1': jsonEncode({
        'favPlaces': [
          {
            'id': 'fav_ts',
            'zh': '時代廣場',
            'en': 'Times Square',
            'lat': 22.2783,
            'lng': 114.1823,
            'cat': PlaceCategory.landmark.index,
            'sub': '銅鑼灣',
          },
          {
            'id': 'fav_cp',
            'zh': '中環碼頭',
            'en': 'Central Piers',
            'lat': 22.2870,
            'lng': 114.1588,
            'cat': PlaceCategory.landmark.index,
            'sub': '中環',
          },
          {
            'id': 'fav_cc',
            'zh': '長洲碼頭',
            'en': 'Cheung Chau Pier',
            'lat': 22.2089,
            'lng': 114.0282,
            'cat': PlaceCategory.landmark.index,
            'sub': '長洲',
          },
        ],
      }),
      PlannerInputPersistence.storageKey: jsonEncode({
        'schemaVersion': PlannerInputsSnapshot.currentSchemaVersion,
        'useCurrentLocation': false,
        'origin': {
          'id': 'cwb_ts',
          'zh': '銅鑼灣（時代廣場）',
          'en': 'Causeway Bay (Times Square)',
          'lat': 22.2783,
          'lng': 114.1823,
          'cat': PlaceCategory.landmark.index,
          'sub': '銅鑼灣',
        },
        'dest': {
          'id': 'sht_ntp',
          'zh': '沙田（新城市廣場）',
          'en': 'Sha Tin (New Town Plaza)',
          'lat': 22.3819,
          'lng': 114.1881,
          'cat': PlaceCategory.landmark.index,
          'sub': '沙田',
        },
        'departureMode': 'custom',
        'customDepartureIso': '2030-01-15T08:42:00.000',
        'paymentMethod': 'octopus',
        'passengerType': 'adult',
        'searchRadiusMeters': 500,
        'enabledModes': modesExceptGmb,
        'sortBy': 'less_walk',
      }),
    });

    PlannerInputPersistence.instance.resetForTesting();
    await AppPrefs.instance.ensureLoaded();
    await PlannerInputPersistence.instance.preload();
    await LocalPlaceIndex.instance.loadFromRawForTest(
      '{"schemaVersion":1,"minAppVersion":"1.0.0","places":[]}',
    );
  });

  tearDown(() async {
    LocalPlaceIndex.instance.resetForTest();
    ErrorDiagnosticsService.instance.logFileProviderForTest = null;
    if (diagDir.existsSync()) {
      await diagDir.delete(recursive: true);
    }
  });

  testWidgets('planner search tab golden at 390x920 light 1.0x', (tester) async {
    if (goldenFontFamily == null) {
      markTestSkipped('Golden fonts (NotoSansCJK / MaterialIcons) not found');
      return;
    }
    tester.view.physicalSize = const Size(390, 920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.runAsync(() => TransitDatabase.instance.ensureLoaded());

    final baseTheme = AppTheme.light();
    final baseBtnStyle = baseTheme.filledButtonTheme.style;
    await tester.pumpWidget(
      MaterialApp(
        theme: baseTheme.copyWith(
          textTheme: baseTheme.textTheme.apply(fontFamily: goldenFontFamily),
          filledButtonTheme: FilledButtonThemeData(
            style: baseBtnStyle?.copyWith(
              textStyle: WidgetStatePropertyAll(
                TextStyle(
                  fontFamily: goldenFontFamily,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.noScaling,
          ),
          child: child!,
        ),
        home: const TransitHomePage(),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.text('銅鑼灣（時代廣場）'), findsOneWidget);
    expect(find.text('沙田（新城市廣場）'), findsOneWidget);
    expect(find.text('★ 時代廣場'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await expectLater(
      find.byType(TransitHomePage),
      matchesGoldenFile('planner_search.png'),
    );
  });
}
