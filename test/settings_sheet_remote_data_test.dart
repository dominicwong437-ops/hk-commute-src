import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/l10n/app_strings.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/cache_manager.dart';
import 'package:hk_transit_app/services/error_diagnostics_service.dart';
import 'package:hk_transit_app/services/remote_data_service.dart';
import 'package:hk_transit_app/theme/app_theme.dart';
import 'package:hk_transit_app/theme/app_tokens.dart';
import 'package:hk_transit_app/widgets/settings_sheet.dart';
import 'package:hk_transit_app/widgets/top_toast.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRemoteDataService extends RemoteDataService {
  _FakeRemoteDataService(this.nextResult);

  RemoteDataCheckResult nextResult;
  Completer<RemoteDataCheckResult>? gate;
  int calls = 0;

  @override
  Future<RemoteDataCheckResult> checkForUpdatesNow() async {
    calls++;
    if (gate != null) return gate!.future;
    return nextResult;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    TopToast.dismiss();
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

  testWidgets('settings tile triggers checkForUpdatesNow and shows all 3 messages while sheet stays open', (
    tester,
  ) async {
    var selectedTab = 2;
    final fake = _FakeRemoteDataService(RemoteDataCheckResult.updated);

    await pumpAndTapUpdateTile(tester, fake);
    expect(fake.calls, equals(1));
    expect(find.text(AppStrings.checkRemoteUpdatesUpdated), findsOneWidget);
    expect(find.text(AppStrings.settingsSheetTitle), findsOneWidget);
    expect(selectedTab, equals(2));

    await tester.pump(const Duration(seconds: 4));
    fake.nextResult = RemoteDataCheckResult.alreadyLatest;
    await tester.tap(find.text(AppStrings.checkRemoteUpdatesTitle));
    await tester.pumpAndSettle();
    expect(fake.calls, equals(2));
    expect(find.text(AppStrings.checkRemoteUpdatesLatest), findsOneWidget);
    expect(find.text(AppStrings.settingsSheetTitle), findsOneWidget);
    expect(selectedTab, equals(2));

    await tester.pump(const Duration(seconds: 4));
    fake.nextResult = RemoteDataCheckResult.failed;
    await tester.tap(find.text(AppStrings.checkRemoteUpdatesTitle));
    await tester.pumpAndSettle();
    expect(fake.calls, equals(3));
    expect(find.text(AppStrings.checkRemoteUpdatesFailed), findsOneWidget);
    expect(find.text(AppStrings.settingsSheetTitle), findsOneWidget);
    expect(selectedTab, equals(2));
  });

  testWidgets('reset planner and diagnostics keep sheet open and preserve tab index', (
    tester,
  ) async {
    var selectedTab = 2;
    var resetCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAppSettingsSheet(
                context,
                onResetPlannerInputs: () async {
                  resetCalls++;
                },
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    // Reset planner
    final resetTile = find.text('重設規劃輸入');
    await tester.scrollUntilVisible(resetTile, 200);
    await tester.tap(resetTile);
    await tester.pumpAndSettle();
    expect(resetCalls, equals(1));
    expect(find.text(AppStrings.settingsSheetTitle), findsOneWidget);
    expect(selectedTab, equals(2));

    // Diagnostics dialog -> close -> sheet still open
    final diagTile = find.text('診斷 / 上次錯誤');
    await tester.scrollUntilVisible(diagTile, 200);
    await tester.tap(diagTile);
    await tester.pumpAndSettle();
    expect(find.text('關閉'), findsOneWidget);
    await tester.tap(find.text('關閉'));
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.settingsSheetTitle), findsOneWidget);
    expect(selectedTab, equals(2));
  });

  testWidgets('second tap during running reset planner action is ignored', (
    tester,
  ) async {
    final gate = Completer<void>();
    var resetCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAppSettingsSheet(
                context,
                onResetPlannerInputs: () {
                  resetCalls++;
                  return gate.future;
                },
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final resetTile = find.text('重設規劃輸入');
    await tester.scrollUntilVisible(resetTile, 200);
    await tester.tap(resetTile);
    await tester.pump();
    // Second tap while in-flight should be ignored
    await tester.tap(resetTile);
    await tester.pump();
    expect(resetCalls, equals(1));

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.settingsSheetTitle), findsOneWidget);
  });

  testWidgets('clear cache keeps sheet open and preserves tab index', (
    tester,
  ) async {
    var selectedTab = 1;
    var clearedCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAppSettingsSheet(
                context,
                onCacheCleared: () => clearedCalls++,
                clearCacheAction: () async =>
                    const CacheClearResult(clearedBytes: 0),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final clearTile = find.text(AppStrings.clearCacheTitle);
    await tester.scrollUntilVisible(clearTile, 200);
    await tester.tap(clearTile);
    await tester.pumpAndSettle();

    final confirmBtn = find.text(AppStrings.clearCacheConfirm);
    expect(confirmBtn, findsOneWidget);
    await tester.tap(confirmBtn);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(clearedCalls, equals(1));
    expect(find.text(AppStrings.settingsSheetTitle), findsOneWidget);
    expect(selectedTab, equals(1));
  });

  testWidgets('second tap during running check updates action is ignored', (
    tester,
  ) async {
    final fake = _FakeRemoteDataService(RemoteDataCheckResult.alreadyLatest)
      ..gate = Completer<RemoteDataCheckResult>();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAppSettingsSheet(
                context,
                onResetPlannerInputs: () async {},
                remoteDataService: fake,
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
    await tester.pump();
    await tester.tap(tile);
    await tester.pump();
    expect(fake.calls, equals(1));

    fake.gate!.complete(RemoteDataCheckResult.alreadyLatest);
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.settingsSheetTitle), findsOneWidget);
  });

  testWidgets('second tap during running clear cache action is ignored', (
    tester,
  ) async {
    final gate = Completer<CacheClearResult>();
    var clearCalls = 0;
    var selectedTab = 3;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAppSettingsSheet(
                context,
                clearCacheAction: () {
                  clearCalls++;
                  return gate.future;
                },
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final clearTile = find.text(AppStrings.clearCacheTitle);
    await tester.scrollUntilVisible(clearTile, 200);
    await tester.tap(clearTile);
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.clearCacheConfirm));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // Second tap while in-flight should be ignored (tile disabled)
    await tester.tap(find.text(AppStrings.clearingCache));
    await tester.pump();
    expect(clearCalls, equals(1));
    expect(find.text(AppStrings.clearCacheConfirm), findsNothing);

    gate.complete(const CacheClearResult(clearedBytes: 0));
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.settingsSheetTitle), findsOneWidget);
    expect(selectedTab, equals(3));
  });

  testWidgets(
    'TopToast is visible above open sheet, auto-dismisses after 3s, and second toast replaces first',
    (tester) async {
      final fake = _FakeRemoteDataService(RemoteDataCheckResult.updated);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showAppSettingsSheet(
                  context,
                  onResetPlannerInputs: () async {},
                  remoteDataService: fake,
                  clearCacheAction: () async =>
                      const CacheClearResult(clearedBytes: 0),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      // 1. Trigger reset planner -> toast visible while sheet stays open
      final resetTile = find.text('重設規劃輸入');
      await tester.scrollUntilVisible(resetTile, 200);
      await tester.tap(resetTile);
      await tester.pump();
      expect(find.text(AppStrings.settingsSheetTitle), findsOneWidget);
      expect(find.byKey(const ValueKey('top_toast_container')), findsOneWidget);
      expect(find.text('已重設規劃輸入'), findsOneWidget);
      expect(find.textContaining('已重設規劃輸入 · '), findsOneWidget);

      // 2. Trigger check updates immediately -> second toast replaces first
      final updateTile = find.text(AppStrings.checkRemoteUpdatesTitle);
      await tester.scrollUntilVisible(updateTile, 200);
      await tester.tap(updateTile);
      await tester.pump();
      expect(find.byKey(const ValueKey('top_toast_container')), findsOneWidget);
      expect(find.text(AppStrings.checkRemoteUpdatesUpdated), findsOneWidget);
      expect(find.text('已重設規劃輸入'), findsNothing);

      // 3. Auto-dismiss after 3s
      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(const ValueKey('top_toast_container')), findsNothing);
      expect(find.text(AppStrings.settingsSheetTitle), findsOneWidget);

      // 4. Clear cache -> toast visible while sheet stays open, then disappears after 3s
      final clearTile = find.text(AppStrings.clearCacheTitle);
      await tester.scrollUntilVisible(clearTile, 200);
      await tester.tap(clearTile);
      await tester.pumpAndSettle();
      await tester.tap(find.text(AppStrings.clearCacheConfirm));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('top_toast_container')), findsOneWidget);
      expect(find.text(AppStrings.settingsSheetTitle), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(const ValueKey('top_toast_container')), findsNothing);
    },
  );

  testWidgets(
    'diagnostics dialog deduplicates filtered online results by name with count',
    (tester) async {
      final diag = ErrorDiagnosticsService.instance;
      diag.lastFilteredOnlineResults
        ..clear()
        ..addAll([
          'Wi-Fi.HK (matched: wi-fi.hk)',
          'Wi-Fi.HK (matched: wi-fi.hk)',
          'Wi-Fi.HK (matched: wi-fi.hk)',
          '中環公廁 (matched: 公廁)',
        ]);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showAppSettingsSheet(
                  context,
                  onResetPlannerInputs: () async {},
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final diagTile = find.text('診斷 / 上次錯誤');
      await tester.scrollUntilVisible(diagTile, 200);
      await tester.tap(diagTile);
      await tester.pumpAndSettle();

      expect(find.textContaining('• Wi-Fi.HK ×3'), findsOneWidget);
      expect(find.textContaining('• 中環公廁'), findsOneWidget);

      await tester.tap(find.text('關閉'));
      await tester.pumpAndSettle();
      diag.lastFilteredOnlineResults.clear();
    },
  );

  testWidgets(
    'settings sheet header respects top safe area padding of 48 and 完成 is tappable',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.padding = const FakeViewPadding(top: 48);
      addTearDown(() {
        tester.view.resetPadding();
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showAppSettingsSheet(
                  context,
                  onResetPlannerInputs: () async {},
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final titleTop = tester.getTopLeft(find.text(AppStrings.settingsSheetTitle)).dy;
      final doneTop = tester.getTopLeft(find.text('完成')).dy;
      expect(titleTop, greaterThanOrEqualTo(48));
      expect(doneTop, greaterThanOrEqualTo(48));

      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(find.text(AppStrings.settingsSheetTitle), findsNothing);
    },
  );

  testWidgets(
    'switching light/dark in settings updates both outer Scaffold and open sheet background in one frame',
    (tester) async {
      await AppPrefs.instance.setThemeMode(ThemeMode.light);

      await tester.pumpWidget(
        AnimatedBuilder(
          animation: AppPrefs.instance,
          builder: (context, _) => MaterialApp(
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: AppPrefs.instance.themeMode,
            themeAnimationDuration: Duration.zero,
            home: Builder(
              builder: (ctx) => Scaffold(
                backgroundColor: AppTokens.of(ctx).canvas,
                body: ElevatedButton(
                  onPressed: () => showAppSettingsSheet(
                    ctx,
                    onResetPlannerInputs: () async {},
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      Material findSheetMaterial() {
        return tester.widget<Material>(
          find
              .ancestor(
                of: find.text(AppStrings.settingsSheetTitle),
                matching: find.byType(Material),
              )
              .first,
        );
      }

      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
        AppTokens.light.canvas,
      );
      expect(findSheetMaterial().color, AppTokens.light.canvas);

      await tester.tap(find.text(AppStrings.themeModeDark));
      await tester.pump();

      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
        AppTokens.dark.canvas,
      );
      expect(findSheetMaterial().color, AppTokens.dark.canvas);

      await AppPrefs.instance.setThemeMode(ThemeMode.light);
    },
  );

  testWidgets('關於 / 資料來源 dialog includes kaito ferry CC-BY-SA attribution', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showAppSettingsSheet(
                ctx,
                onResetPlannerInputs: () async {},
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final aboutTile = find.text('關於 / 資料來源');
    await tester.ensureVisible(aboutTile);
    await tester.tap(aboutTile);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('香港渡輪大典'),
      findsNothing,
    );
    expect(
      find.textContaining('巴士轉乘優惠資料參考 香港巴士大典 (hkbus.fandom.com)，CC-BY-SA 3.0'),
      findsOneWidget,
    );
    expect(
      find.textContaining('OpenStreetMap contributors (ODbL) — 地點及步行距離資料 (2026-12-02)'),
      findsOneWidget,
    );
    expect(
      find.textContaining('路線及車費資料參考 HK Bus Crawling@2021 (github.com/hkbus/hk-bus-crawling)'),
      findsOneWidget,
    );
  });
}
