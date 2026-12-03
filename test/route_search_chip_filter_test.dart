import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_search_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/ferry_fare_service.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';

void _noopPick(TransitPlace _, bool _) {}

List<String> _visibleResultKeys(WidgetTester tester) {
  final listFinder = find.byKey(
    const PageStorageKey<String>('route_search_results_list'),
  );
  if (listFinder.evaluate().isEmpty) {
    final badgeFinder = find.byKey(const ValueKey('route_search_header_badge'));
    if (badgeFinder.evaluate().isEmpty) return const [];
    final title = tester
        .widget<Text>(find.byKey(const ValueKey('route_search_header_title')))
        .data;
    return ['single:${title ?? ""}'];
  }
  final lv = tester.widget<ListView>(listFinder);
  final delegate = lv.childrenDelegate as SliverChildBuilderDelegate;
  final count = delegate.estimatedChildCount ?? 0;
  final keys = <String>[];
  for (var i = 0; i < count && i < 20; i++) {
    final w = tester.element(listFinder);
    final child = delegate.builder(w, i);
    if (child?.key is ValueKey<String>) {
      keys.add((child!.key! as ValueKey<String>).value);
    }
  }
  return keys;
}

String _resultCountText(WidgetTester tester) {
  final texts = tester
      .widgetList<Text>(find.byType(Text))
      .map((t) => t.data ?? '')
      .where((s) => s.endsWith(' 條結果'))
      .toList();
  return texts.isEmpty ? '' : texts.first;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    await TransitDatabase.instance.ensureLoaded();
    await ZoneService.instance.load();
    await FerryFareService.instance.ensureLoaded();
  });

  testWidgets(
    'per-operator chip filter matches direct initialOperatorFilter across queries',
    (tester) async {
      final now = DateTime(2026, 6, 1, 10, 0);
      final targets = <(RouteOperatorFilter, String)>[
        (RouteOperatorFilter.kmb, '九巴'),
        (RouteOperatorFilter.ctb, '城巴'),
        (RouteOperatorFilter.nlb, '嶼巴'),
        (RouteOperatorFilter.gmb, '專線小巴'),
        (RouteOperatorFilter.mtr, '港鐵'),
        (RouteOperatorFilter.tram, '電車'),
        (RouteOperatorFilter.ferry, '渡輪'),
      ];

      for (final query in ['', '258', 'N', '中環']) {
        for (final (opFilter, label) in targets) {
          // Baseline: fresh RouteSearchTab initialized directly with opFilter
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: RouteSearchTab(
                  key: ValueKey('base_${query}_${opFilter.name}'),
                  userGpsLocation: null,
                  onPickPlaceForPlanner: _noopPick,
                  initialQuery: query,
                  initialOperatorFilter: opFilter,
                  nowHkProvider: () => now,
                ),
              ),
            ),
          );
          await tester.pump();
          final expectedCount = _resultCountText(tester);
          final expectedKeys = _visibleResultKeys(tester);

          // Interactive: start on ALL, tap 全部 (clear all), then tap target chip
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: RouteSearchTab(
                  key: ValueKey('tap_${query}_${opFilter.name}'),
                  userGpsLocation: null,
                  onPickPlaceForPlanner: _noopPick,
                  initialQuery: query,
                  initialOperatorFilter: RouteOperatorFilter.all,
                  nowHkProvider: () => now,
                ),
              ),
            ),
          );
          await tester.pump();

          await tester.tap(find.text('全部').first);
          await tester.pump();
          await tester.tap(find.text(label).first);
          await tester.pump();

          expect(
            _resultCountText(tester),
            expectedCount,
            reason: 'Count mismatch for query="$query" op=$label',
          );
          expect(
            _visibleResultKeys(tester),
            expectedKeys,
            reason: 'Entries mismatch for query="$query" op=$label',
          );
        }
      }
    },
  );

  testWidgets(
    'repeated operator chip toggles reuse cached search results without re-running search',
    (tester) async {
      final db = TransitDatabase.instance;
      var searchCallCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RouteSearchTab(
              userGpsLocation: null,
              onPickPlaceForPlanner: _noopPick,
              nowHkProvider: () => DateTime(2026, 6, 1, 10, 0),
              searchRoutesOverride: (q) {
                searchCallCount++;
                return db.searchRoutes(q, limit: db.routes.length);
              },
            ),
          ),
        ),
      );
      await tester.pump();
      expect(searchCallCount, 1);

      for (final label in [
        '九巴',
        '城巴',
        '嶼巴',
        '專線小巴',
        '全部',
        '九巴',
        '全部',
      ]) {
        await tester.tap(find.text(label).first);
        await tester.pump();
      }
      expect(
        searchCallCount,
        1,
        reason: 'Operator chip toggles should reuse cached query results',
      );

      // Changing the query triggers one search, and toggling chips stays cached
      await tester.enterText(find.byType(TextField), '258');
      await tester.pump();
      expect(searchCallCount, 2);

      await tester.tap(find.text('九巴').first);
      await tester.pump();
      await tester.tap(find.text('全部').first);
      await tester.pump();
      expect(searchCallCount, 2);
    },
  );

  testWidgets(
    'background prewarm caches 九巴 before first tap and disposing mid-prewarm does not throw',
    (tester) async {
      final db = TransitDatabase.instance;
      var searchCallCount = 0;

      // Baseline cold result count for 九巴
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RouteSearchTab(
              key: const ValueKey('cold_kmb'),
              userGpsLocation: null,
              onPickPlaceForPlanner: _noopPick,
              initialOperatorFilter: RouteOperatorFilter.kmb,
              nowHkProvider: () => DateTime(2026, 6, 1, 10, 0),
            ),
          ),
        ),
      );
      await tester.pump();
      final expectedKmbCount = _resultCountText(tester);

      // Start on 全部, let post-frame prewarm run to completion
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RouteSearchTab(
              key: const ValueKey('prewarm_all'),
              userGpsLocation: null,
              onPickPlaceForPlanner: _noopPick,
              nowHkProvider: () => DateTime(2026, 6, 1, 10, 0),
              searchRoutesOverride: (q) {
                searchCallCount++;
                return db.searchRoutes(q, limit: db.routes.length);
              },
            ),
          ),
        ),
      );
      await tester.pump();
      // Pump enough microtask/zero-delay slices for all 7 operators to prewarm
      for (var i = 0; i < 10; i++) {
        await tester.pump(Duration.zero);
      }
      expect(searchCallCount, 1);

      // Clear all, then first tap on 九巴: hits prewarmed cache, zero extra search calls
      final sw = Stopwatch()..start();
      await tester.tap(find.text('全部').first);
      await tester.pump();
      await tester.tap(find.text('九巴').first);
      await tester.pump();
      sw.stop();
      // ignore: avoid_print
      print('PREWARM_FIRST_TAP_KMB_MS: ${sw.elapsedMilliseconds}');

      expect(searchCallCount, 1);
      expect(_resultCountText(tester), expectedKmbCount);

      // Disposing mid-prewarm must not throw
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RouteSearchTab(
              key: const ValueKey('dispose_mid_prewarm'),
              userGpsLocation: null,
              onPickPlaceForPlanner: _noopPick,
              nowHkProvider: () => DateTime(2026, 6, 1, 10, 0),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox.shrink())));
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
    },
  );
}
