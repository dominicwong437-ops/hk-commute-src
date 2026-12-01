import 'dart:convert';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/screens/transit_home_page.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/error_diagnostics_service.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory diagDir;

  setUp(() async {
    diagDir = await Directory.systemTemp.createTemp('hk_diag_blind_spots_');
    ErrorDiagnosticsService.instance.logFileProviderForTest =
        () => File('${diagDir.path}/last_error.json');
    SharedPreferences.setMockInitialValues({
      PlannerInputPersistence.storageKey: jsonEncode({
        'schemaVersion': PlannerInputsSnapshot.currentSchemaVersion,
        'useCurrentLocation': false,
        'origin': {'nameZh': '不存在起點', 'nameEn': 'Missing', 'lat': 22.3, 'lng': 114.1},
        'dest': {'nameZh': '不存在終點', 'nameEn': 'Missing2', 'lat': 22.4, 'lng': 114.2},
        'paymentMethod': 'octopus',
        'passengerType': 0,
        'searchRadiusMeters': 500,
        'enabledModes': ['kmb', 'mtr', 'ferry'],
        'sortBy': 'fastest',
      }),
    });
    PlannerInputPersistence.instance.resetForTesting();
    await AppPrefs.instance.ensureLoaded();
    await PlannerInputPersistence.instance.preload();
    await ErrorDiagnosticsService.instance.clearLastError();
  });

  tearDown(() async {
    ErrorDiagnosticsService.instance.logFileProviderForTest = null;
    if (diagDir.existsSync()) {
      await diagDir.delete(recursive: true);
    }
  });

  testWidgets('a+b) Tab switching Planning -> Map -> Routes -> Messages -> Planning with paused/resumed', (
    tester,
  ) async {
    final errors = <FlutterErrorDetails>[];
    final prevOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      errors.add(details);
      prevOnError?.call(details);
    };
    addTearDown(() => FlutterError.onError = prevOnError);

    await tester.runAsync(() => TransitDatabase.instance.ensureLoaded());

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const TransitHomePage(),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    for (final label in const ['地圖', '路線', '消息', '規劃']) {
      final textMatch = find.text(label);
      final navItem =
          textMatch.evaluate().isNotEmpty ? textMatch : find.byTooltip(label);
      expect(navItem, findsWidgets);
      await tester.tap(navItem.last);
      await tester.pump();
      expect(tester.takeException(), isNull);
      for (final state in const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pump();
      }
      expect(tester.takeException(), isNull);
    }

    expect(errors, isEmpty);
    expect(find.byType(ErrorWidget), findsNothing);
  });

  testWidgets('c) Restore before data loaded & dispose while async init pending', (
    tester,
  ) async {
    final errors = <FlutterErrorDetails>[];
    final prevOnError = FlutterError.onError;
    FlutterError.onError = (details) => errors.add(details);
    addTearDown(() => FlutterError.onError = prevOnError);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const TransitHomePage(),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    // Dispose immediately while async database load may still be in flight
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
    expect(errors, isEmpty);
  });

  testWidgets('d) Text scales (1.0, 1.3, 2.0), dark theme, small screen (360x640) have no layout errors', (
    tester,
  ) async {
    final errors = <FlutterErrorDetails>[];
    final prevOnError = FlutterError.onError;
    FlutterError.onError = (details) => errors.add(details);
    addTearDown(() {
      FlutterError.onError = prevOnError;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;

    for (final scale in const [1.0, 1.3, 2.0]) {
      for (final isDark in const [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: isDark ? AppTheme.dark() : AppTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
              ),
              child: child!,
            ),
            home: const TransitHomePage(),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
      }
    }

    expect(errors, isEmpty);
  });

  test('ErrorDiagnosticsService keeps last 5 errors with tab/dataVersion/context', () async {
    ErrorDiagnosticsService.instance.currentTab = 'planning';
    ErrorDiagnosticsService.instance.dataVersion = 3;
    ErrorDiagnosticsService.instance.markResumed();

    for (var i = 1; i <= 7; i++) {
      ErrorDiagnosticsService.instance.recordError(StateError('err-$i'), null);
    }

    final text = await ErrorDiagnosticsService.instance.readLastError();
    expect(text, isNotNull);
    expect(text, contains('err-7'));
    expect(text, contains('err-3'));
    expect(text, isNot(contains('err-1')));
    expect(text, isNot(contains('err-2')));
    expect(text, contains('Tab: planning'));
    expect(text, contains('DataV: 3'));
    expect(text, contains('resumed'));
  });
}
