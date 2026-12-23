// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/remote_data_service.dart';
import 'package:hk_transit_app/widgets/settings_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopRemoteDataService extends RemoteDataService {
  @override
  Future<RemoteDataCheckResult> checkForUpdatesNow() async =>
      RemoteDataCheckResult.alreadyLatest;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('About / Data Sources dialog shows route-geometry attribution', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAppSettingsSheet(
                context,
                onResetPlannerInputs: () async {},
                remoteDataService: _NoopRemoteDataService(),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final aboutRow = find.text('關於 / 資料來源');
    await tester.ensureVisible(aboutRow);
    await tester.tap(aboutRow);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('https://portal.csdi.gov.hk/csdi-webpage/doc/TNC'),
      findsOneWidget,
    );
    expect(find.textContaining('hkbus/route-waypoints'), findsOneWidget);
    expect(find.textContaining('GPL-2.0'), findsOneWidget);
    expect(
      find.textContaining('https://github.com/hkbus/route-waypoints'),
      findsOneWidget,
    );
    expect(
      find.textContaining('© OpenStreetMap contributors'),
      findsOneWidget,
    );
  });
}
