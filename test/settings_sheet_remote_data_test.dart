// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/l10n/app_strings.dart';
import 'package:hk_transit_app/services/remote_data_service.dart';
import 'package:hk_transit_app/widgets/settings_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRemoteDataService extends RemoteDataService {
  _FakeRemoteDataService(this.nextResult);

  RemoteDataCheckResult nextResult;
  int calls = 0;

  @override
  Future<RemoteDataCheckResult> checkForUpdatesNow() async {
    calls++;
    return nextResult;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pumpAndTapUpdateTile(
    WidgetTester tester,
    _FakeRemoteDataService fakeService,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAppSettingsSheet(
                context,
                onResetPlannerInputs: () async {},
                remoteDataService: fakeService,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final tile = find.text(AppStrings.checkRemoteUpdatesTitle);
    await tester.scrollUntilVisible(tile, 200);
    await tester.tap(tile);
    await tester.pumpAndSettle();
  }

  testWidgets('settings tile triggers checkForUpdatesNow and shows all 3 messages', (
    tester,
  ) async {
    final fake = _FakeRemoteDataService(RemoteDataCheckResult.updated);

    await pumpAndTapUpdateTile(tester, fake);
    expect(fake.calls, equals(1));
    expect(find.text(AppStrings.checkRemoteUpdatesUpdated), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
    fake.nextResult = RemoteDataCheckResult.alreadyLatest;
    await pumpAndTapUpdateTile(tester, fake);
    expect(fake.calls, equals(2));
    expect(find.text(AppStrings.checkRemoteUpdatesLatest), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
    fake.nextResult = RemoteDataCheckResult.failed;
    await pumpAndTapUpdateTile(tester, fake);
    expect(fake.calls, equals(3));
    expect(find.text(AppStrings.checkRemoteUpdatesFailed), findsOneWidget);
  });
}
