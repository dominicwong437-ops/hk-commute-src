import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/widgets/planner_search_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Heights measured on the pre-change code (25c4a25), width 360, light theme.
const double kStartH = 387;
const double kOriginEndH = 326;
const double kDestEndH = 326;

const _origin = TransitPlace(
  id: 'o_test',
  nameZh: '起點測試',
  nameEn: 'Origin Test',
  subtitle: '',
  lat: 22.40006,
  lng: 113.97263,
  category: PlaceCategory.landmark,
);
const _dest = TransitPlace(
  id: 'd_test',
  nameZh: '荃景花園',
  nameEn: 'Tsuen King Garden',
  subtitle: '',
  lat: 22.3782,
  lng: 114.10995,
  category: PlaceCategory.landmark,
);

Future<void> _pumpCard(WidgetTester tester,
    {bool disableAnimations = false}) async {
  SharedPreferences.setMockInitialValues({});
  await tester.runAsync(() async {
    await AppPrefs.instance.ensureLoaded();
    await TransitDatabase.instance.ensureLoaded();
  });
  final controller = PlannerController()
    ..setOrigin(_origin)
    ..setDest(_dest);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.light(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: disableAnimations),
        child: child!,
      ),
      home: Scaffold(
        body: SizedBox(
          width: 360,
          child: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: controller,
              builder: (_, __) => PlannerSearchCard(
                controller: controller,
                onUseGps: () {},
                onPickDepartureTime: () {},
                onPlanRoutes: () {},
                onToggleMode: (_, __) {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  // Drain the controller's 300 ms debounced persistence timer (fake clock).
  await tester.pump(const Duration(seconds: 1));
}

double _h(WidgetTester t) => t.getSize(find.byType(PlannerSearchCard)).height;

bool _fieldFocused(WidgetTester t) {
  final e = t.widget<EditableText>(find.byType(EditableText));
  return e.focusNode.hasFocus;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final isOrigin in [true, false]) {
    final name = isOrigin ? 'origin' : 'dest';
    final label = isOrigin ? '起點' : '目的地';
    final endH = isOrigin ? kOriginEndH : kDestEndH;

    group('PlannerSearchCard height animation ($name)', () {
      testWidgets('entering edit mode animates start -> end', (tester) async {
        await _pumpCard(tester);
        expect(_h(tester), kStartH, reason: 'start height (measured)');

        await tester.tap(find.text(label));
        await tester.pump(); // frame 0 of the transition
        await tester.pump(const Duration(milliseconds: 90)); // mid
        final mid = _h(tester);
        expect(mid, lessThan(kStartH), reason: 'mid must be below start');
        expect(mid, greaterThan(endH), reason: 'mid must be above end');

        await tester.pumpAndSettle();
        expect(_h(tester), endH, reason: 'end height (measured)');
        expect(_fieldFocused(tester), isTrue);
      });

      testWidgets('leaving edit mode animates end -> start', (tester) async {
        await _pumpCard(tester);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(_h(tester), endH);

        await tester.tap(find.byTooltip('收起'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        final mid = _h(tester);
        expect(mid, greaterThan(endH));
        expect(mid, lessThan(kStartH));

        await tester.pumpAndSettle();
        expect(_h(tester), kStartH);
      });

      testWidgets('disableAnimations jumps in one frame', (tester) async {
        await _pumpCard(tester, disableAnimations: true);
        expect(_h(tester), kStartH);
        await tester.tap(find.text(label));
        await tester.pump();
        expect(_h(tester), endH);
        await tester.pump();
        expect(_fieldFocused(tester), isTrue);
        await tester.tap(find.byTooltip('收起'));
        await tester.pump();
        expect(_h(tester), kStartH);
      });
    });
  }
}
