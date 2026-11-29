import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/error_diagnostics_service.dart';
import 'package:hk_transit_app/services/planner_input_persistence.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory diagDir;

  setUp(() async {
    diagDir = await Directory.systemTemp.createTemp('hk_diag_cold_start_');
    ErrorDiagnosticsService.instance.logFileProviderForTest =
        () => File('${diagDir.path}/last_error.json');
  });

  tearDown(() async {
    await ErrorDiagnosticsService.instance.clearLastError();
    ErrorDiagnosticsService.instance.logFileProviderForTest = null;
    if (diagDir.existsSync()) {
      await diagDir.delete(recursive: true);
    }
  });

  test('ErrorDiagnosticsService records, reads, and clears last error', () async {
    await ErrorDiagnosticsService.instance.clearLastError();
    expect(await ErrorDiagnosticsService.instance.readLastError(), isNull);

    ErrorDiagnosticsService.instance.recordError(
      StateError('test error'),
      StackTrace.current,
    );
    final recorded = await ErrorDiagnosticsService.instance.readLastError();
    expect(recorded, isNotNull);
    expect(recorded, contains('Bad state: test error'));
    expect(recorded, contains('Version: ${ErrorDiagnosticsService.appVersion}'));

    await ErrorDiagnosticsService.instance.clearLastError();
    expect(await ErrorDiagnosticsService.instance.readLastError(), isNull);
  });

  test('cold start preload validates stale/invalid persisted inputs without throwing', () async {
    SharedPreferences.setMockInitialValues({
      PlannerInputPersistence.storageKey: jsonEncode({
        'schemaVersion': PlannerInputsSnapshot.currentSchemaVersion,
        'useCurrentLocation': false,
        'origin': {'nameZh': '不存在起點', 'nameEn': 'Missing', 'lat': 22.3, 'lng': 114.1},
        'dest': {'nameZh': '不存在終點', 'nameEn': 'Missing2', 'lat': 22.4, 'lng': 114.2},
        'paymentMethod': 'invalid_method',
        'passengerType': 999,
        'searchRadiusMeters': -50,
        'enabledModes': ['kmb'],
        'sortBy': 'nonexistent_sort',
      }),
    });
    PlannerInputPersistence.instance.resetForTesting();
    final snap = await PlannerInputPersistence.instance.preload();
    expect(snap, isNotNull);
    expect(snap!.sortBy, equals('less_walk'));
  });
}
