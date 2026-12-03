import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_detail_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _noopPick(TransitPlace _, bool _) {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'RouteDetailScreen memoizes stop MarkerLayer across rebuilds with identical inputs',
    (tester) async {
      await tester.runAsync(() async {
        SharedPreferences.setMockInitialValues({});
        await AppPrefs.instance.ensureLoaded();
        await AppPrefs.instance.setEcoDataSaver(true);
        await TransitDatabase.instance.ensureLoaded();
      });

      final db = TransitDatabase.instance;
      final route = db.routes.firstWhere(
        (r) => r.opCode == 0 && r.routeNo == '258D',
      );

      Widget buildApp(int tick) => MaterialApp(
            home: Scaffold(
              body: RouteDetailScreen(
                key: const ValueKey('detail_memo'),
                route: route,
                userGpsLocation: null,
                onPickPlaceForPlanner: _noopPick,
              ),
            ),
          );

      await tester.pumpWidget(buildApp(0));
      await tester.pump();
      final state = tester.state<State>(find.byType(RouteDetailScreen)) as dynamic;
      final buildsAfterFirst = state.debugStopMarkerBuildCount as int;
      expect(buildsAfterFirst, greaterThanOrEqualTo(1));

      // Rebuild with identical inputs -> marker list builder must not re-run
      await tester.pumpWidget(buildApp(1));
      await tester.pump();
      expect(state.debugStopMarkerBuildCount, buildsAfterFirst);
    },
  );
}
