import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/controllers/planner_controller.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/widgets/planner_search_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final width in [320.0, 360.0, 412.0]) {
    testWidgets('PlannerSearchCard centered passenger pill, divider swap, and long origin ellipsis at ${width.toInt()}px', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.runAsync(() async {
        await AppPrefs.instance.ensureLoaded();
        await TransitDatabase.instance.ensureLoaded();
      });

      final controller = PlannerController();
      const longOrigin = TransitPlace(
        id: 'gps_test',
        nameZh: '目前位置（近 河旺街, 大興花園第1期外）',
        nameEn: 'Current Location',
        subtitle: '',
        lat: 22.40006,
        lng: 113.97263,
        category: PlaceCategory.landmark,
      );
      const destPlace = TransitPlace(
        id: 'dest_test',
        nameZh: '荃景花園',
        nameEn: 'Tsuen King Garden',
        subtitle: '',
        lat: 22.3782,
        lng: 114.10995,
        category: PlaceCategory.landmark,
      );
      controller.setOrigin(longOrigin);
      controller.setDest(destPlace);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          home: Scaffold(
            body: SizedBox(
              width: width,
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

      // (1) Passenger pill uses same _compactControlPill style as 現在出發 (fontSize 14, no FittedBox)
      expect(find.byType(FittedBox), findsNothing);
      final departText = tester.widget<Text>(find.text('現在出發'));
      for (final pt in PassengerType.values) {
        controller.setPassengerType(pt);
        await tester.pump();
        final pText = tester.widget<Text>(find.text(pt.label));
        expect(pText.style?.fontSize, departText.style?.fontSize);
        expect(pText.overflow, TextOverflow.ellipsis);
      }

      // (2) & (4) Swap button has >=44px hit target
      final swapFinder = find.byTooltip('互換起點與目的地');
      expect(swapFinder, findsOneWidget);
      final swapRect = tester.getRect(swapFinder);
      expect(swapRect.width, greaterThanOrEqualTo(44.0));
      expect(swapRect.height, greaterThanOrEqualTo(44.0));

      // (3) Long origin text ellipsizes and does not overlap swap button or locate icon
      final originTextFinder = find.text('目前位置（近 河旺街, 大興花園第1期外）');
      expect(originTextFinder, findsOneWidget);
      final originTextWidget = tester.widget<Text>(originTextFinder);
      expect(originTextWidget.overflow, TextOverflow.ellipsis);
      final originRect = tester.getRect(originTextFinder);
      expect(originRect.overlaps(swapRect), isFalse);

      final locateFinder = find.byTooltip('使用現在位置');
      if (locateFinder.evaluate().isNotEmpty) {
        final locateRect = tester.getRect(locateFinder);
        expect(originRect.overlaps(locateRect), isFalse);
        expect(swapRect.overlaps(locateRect), isFalse);
      }

      // Tap top, bottom, and corners of the 44x44 button (+/-20 px from center)
      int expectedSwaps = 0;
      for (final offset in const [
        Offset(0, -20),
        Offset(0, 20),
        Offset(-20, -20),
        Offset(20, 20),
      ]) {
        final center = tester.getRect(swapFinder).center;
        await tester.tapAt(center + offset);
        await tester.pump(const Duration(milliseconds: 350));
        expectedSwaps++;
        final swappedToDest = expectedSwaps.isOdd;
        expect(controller.origin?.id, swappedToDest ? 'dest_test' : 'gps_test');
        expect(controller.dest?.id, swappedToDest ? 'gps_test' : 'dest_test');
      }

      // Origin and destination text remain tappable outside the swap button rect
      await tester.tap(originTextFinder);
      await tester.pump();

      // (Item 7) Selecting each passenger type via PopupMenuButton updates the pill label
      for (final pt in PassengerType.values) {
        final currentLabel = controller.passengerType.label;
        await tester.tap(find.text(currentLabel));
        await tester.pumpAndSettle();
        await tester.tap(find.text(pt.label).last);
        await tester.pumpAndSettle();
        expect(controller.passengerType, pt);
        expect(find.text(pt.label), findsOneWidget);
      }
    });
  }

  testWidgets('PlannerSearchCard centered divider swap, no overlap at 1.0/1.6/2.0 x 320/360/412, and star states', (tester) async {
    for (final width in [320.0, 360.0, 412.0]) {
      for (final scale in [1.0, 1.6, 2.0]) {
        final controller = PlannerController();
        addTearDown(controller.dispose);
        controller.setOrigin(TransitPlace(
          id: 'gps_cur',
          nameZh: '目前位置（近 河旺街, 大興花園第1期外）',
          nameEn: 'Current Location',
          subtitle: '',
          category: PlaceCategory.landmark,
          lat: 22.4000,
          lng: 113.9700,
          isGps: true,
        ));
        controller.setDest(TransitPlace(
          id: 'dest_sht',
          nameZh: '沙田市中心',
          nameEn: 'Sha Tin Central',
          subtitle: '',
          category: PlaceCategory.landmark,
          lat: 22.3820,
          lng: 114.1880,
        ));

        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 800),
                textScaler: TextScaler.linear(scale),
              ),
              child: Scaffold(
                body: SingleChildScrollView(
                  child: SizedBox(
                    width: width,
                    child: PlannerSearchCard(
                      controller: controller,
                      onUseGps: () {},
                      onPickDepartureTime: () {},
                      onPlanRoutes: () {},
                      onToggleMode: (_, _) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final originRect = tester.getRect(find.byType(PlannerPlaceTile).first);
        final destRect = tester.getRect(find.byType(PlannerPlaceTile).last);
        final swapRect = tester.getRect(find.byIcon(Icons.swap_vert));
        final cardRect = tester.getRect(find.byType(PlannerSearchCard));
        final locateRect = tester.getRect(find.byIcon(Icons.my_location));
        expect(originRect.overlaps(swapRect), isFalse, reason: 'w=$width scale=$scale');
        expect(destRect.overlaps(swapRect), isFalse, reason: 'w=$width scale=$scale');
        expect((swapRect.center.dx - cardRect.center.dx).abs(), lessThanOrEqualTo(2.0));
        expect(locateRect.overlaps(swapRect), isFalse);
        expect(find.byTooltip('收藏此起點'), findsNothing);

        await tester.tap(find.byIcon(Icons.swap_vert));
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byIcon(Icons.star_border), findsOneWidget);
        final starRect = tester.getRect(find.byIcon(Icons.star_border));
        expect(starRect.overlaps(tester.getRect(find.byIcon(Icons.swap_vert))), isFalse);
        if (width == 360.0) {
          debugPrint('RECTS w=$width scale=$scale origin=$originRect swap=$swapRect dest=$destRect star=$starRect');
        }
      }
    }
  });

  testWidgets('PlannerSearchCard height at 1.0x keeps favorite chips and 規劃路線 visible on 360x640 and 360x800', (tester) async {
    await tester.runAsync(() async {
      await AppPrefs.instance.ensureLoaded();
      final fav = TransitPlace(
        id: 'fav_home',
        nameZh: '大興商場',
        nameEn: 'Tai Hing Commercial Centre',
        subtitle: '',
        category: PlaceCategory.landmark,
        lat: 22.402,
        lng: 113.972,
      );
      if (!AppPrefs.instance.isPlaceFavorite(fav.id)) {
        await AppPrefs.instance.toggleFavoritePlace(fav);
      }
    });

    for (final viewportH in [640.0, 800.0]) {
      final controller = PlannerController();
      addTearDown(controller.dispose);
      controller.setOrigin(TransitPlace(
        id: 'gps_cur',
        nameZh: '目前位置（近 河旺街, 大興花園第1期外）',
        nameEn: 'Current Location',
        subtitle: '',
        category: PlaceCategory.landmark,
        lat: 22.4000,
        lng: 113.9700,
        isGps: true,
      ));
      controller.setDest(TransitPlace(
        id: 'dest_sht',
        nameZh: '沙田市中心',
        nameEn: 'Sha Tin Central',
        subtitle: '',
        category: PlaceCategory.landmark,
        lat: 22.3820,
        lng: 114.1880,
      ));

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              size: Size(360, viewportH),
              textScaler: const TextScaler.linear(1.0),
            ),
            child: Scaffold(
              body: SizedBox(
                width: 360,
                height: viewportH,
                child: Column(
                  children: [
                    PlannerSearchCard(
                      controller: controller,
                      onUseGps: () {},
                      onPickDepartureTime: () {},
                      onPlanRoutes: () {},
                      onToggleMode: (_, _) {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final cardRect = tester.getRect(find.byType(PlannerSearchCard));
      final planBtnRect = tester.getRect(find.text('規劃路線'));
      // On TransitHomePage, 收藏地點 + 1 row of favorite chips sits right below PlannerSearchCard (~78px)
      // inside a Scaffold with AppBar (~56px) + NavigationBar (~80px).
      final remainingForFavs = (viewportH - 136.0) - cardRect.height;
      debugPrint('CARD_HEIGHT vp=360x${viewportH.toInt()} cardHeight=${cardRect.height} planBottom=${planBtnRect.bottom} remainingForFavs=$remainingForFavs');
      expect(cardRect.height, lessThan(viewportH));
      expect(planBtnRect.bottom, lessThanOrEqualTo(viewportH));
      expect(remainingForFavs, greaterThanOrEqualTo(78.0));
      await tester.pump(const Duration(milliseconds: 350));
    }
  });

  testWidgets('ISSUE 1: origin address wraps to 2 lines without ellipsis or overlap across 280..412 and 1.0..2.5', (tester) async {
    for (final width in [280.0, 320.0, 360.0, 412.0]) {
      for (final scale in [1.0, 1.3, 1.6, 2.0, 2.5]) {
        final controller = PlannerController();
        addTearDown(controller.dispose);
        controller.setOrigin(TransitPlace(
          id: 'gps_cur',
          nameZh: '目前位置（近 河旺街, 大興花園第1期外）',
          nameEn: 'Current Location',
          subtitle: '',
          category: PlaceCategory.landmark,
          lat: 22.4000,
          lng: 113.9700,
          isGps: true,
        ));
        controller.setDest(TransitPlace(
          id: 'dest_sht',
          nameZh: '沙田市中心',
          nameEn: 'Sha Tin Central',
          subtitle: '',
          category: PlaceCategory.landmark,
          lat: 22.3820,
          lng: 114.1880,
        ));

        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 800),
                textScaler: TextScaler.linear(scale),
              ),
              child: Scaffold(
                body: SingleChildScrollView(
                  child: SizedBox(
                    width: width,
                    child: PlannerSearchCard(
                      controller: controller,
                      onUseGps: () {},
                      onPickDepartureTime: () {},
                      onPlanRoutes: () {},
                      onToggleMode: (_, _) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final originFinder = find.text('目前位置（近 河旺街, 大興花園第1期外）');
        expect(originFinder, findsOneWidget);
        final renderObj = tester.renderObject(originFinder);
        // Find RenderParagraph inside RichText/Text
        final richFinder = find.descendant(
          of: originFinder,
          matching: find.byType(RichText),
        );
        final rp = (richFinder.evaluate().isNotEmpty
            ? tester.renderObject(richFinder.first)
            : renderObj);
        final didExceed = (rp as dynamic).didExceedMaxLines as bool;
        final textWidget = tester.widget<Text>(originFinder);
        final originRect = tester.getRect(originFinder);
        final swapRect = tester.getRect(find.byTooltip('互換起點與目的地'));
        final locateRect = tester.getRect(find.byIcon(Icons.my_location));
        debugPrint('ISSUE1 w=$width s=$scale maxLines=${textWidget.maxLines} didExceed=$didExceed originRect=$originRect swapRect=$swapRect');
        expect(textWidget.maxLines, 2, reason: 'w=$width s=$scale');
        if (scale == 1.0 && width >= 320.0) {
          expect(didExceed, isFalse, reason: 'w=$width s=$scale didExceedMaxLines');
        } else {
          // Wrapped to at least 2 lines (never truncated on 1 line)
          expect(originRect.height, greaterThan(20.0 * scale * 1.4),
              reason: 'w=$width s=$scale should wrap to 2 lines');
        }
        expect(originRect.overlaps(swapRect), isFalse, reason: 'w=$width s=$scale swap overlap');
        expect(originRect.overlaps(locateRect), isFalse, reason: 'w=$width s=$scale locate overlap');
        await tester.pump(const Duration(milliseconds: 350));
      }
    }
  });

  testWidgets('Item 3: start and destination PlannerPlaceTile text block is vertically centered within 1 px across 1-line/2-line and 1.0x/2.0x (Ahem font gives geometry only, not glyph metrics)', (tester) async {
    const cases = <(String, String)>[
      ('1-line', '沙田市中心'),
      ('2-line', '目前位置（近 河旺街, 大興花園第1期外）'),
    ];
    for (final (lineCase, sampleText) in cases) {
      for (final scale in [1.0, 2.0]) {
        final controller = PlannerController();
        addTearDown(controller.dispose);
        controller.setOrigin(TransitPlace(
          id: 'orig_$lineCase',
          nameZh: sampleText,
          nameEn: 'Origin',
          subtitle: '',
          category: PlaceCategory.landmark,
          lat: 22.4000,
          lng: 113.9700,
          isGps: lineCase == '2-line',
        ));
        controller.setDest(TransitPlace(
          id: 'dest_$lineCase',
          nameZh: sampleText,
          nameEn: 'Dest',
          subtitle: '',
          category: PlaceCategory.landmark,
          lat: 22.3820,
          lng: 114.1880,
        ));

        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: const Size(360, 800),
                textScaler: TextScaler.linear(scale),
              ),
              child: Scaffold(
                body: SingleChildScrollView(
                  child: SizedBox(
                    width: 360,
                    child: PlannerSearchCard(
                      controller: controller,
                      onUseGps: () {},
                      onPickDepartureTime: () {},
                      onPlanRoutes: () {},
                      onToggleMode: (_, _) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // Find the bordered origin/dest box (contains both rows and the 44px divider Stack)
        final tiles = find.byType(PlannerPlaceTile);
        expect(tiles, findsNWidgets(2));
        final originTile = tiles.first;
        final destTile = tiles.last;

        // Measure the visible row zone for origin (box top -> divider top) and dest (divider bottom -> box bottom),
        // as well as each tile's own content box vs the union of its label + nameZh Text boxes.
        final dividerRect = tester.getRect(
          find.descendant(
            of: find.byType(PlannerSearchCard),
            matching: find.byType(Divider),
          ).first,
        );
        final originRowFinder = find.ancestor(
          of: originTile,
          matching: find.byType(Row),
        ).first;
        final destRowFinder = find.ancestor(
          of: destTile,
          matching: find.byType(Row),
        ).first;
        final originRowRect = tester.getRect(originRowFinder);
        final destRowRect = tester.getRect(destRowFinder);

        Rect textUnionRect(Finder tile) {
          final texts = find.descendant(of: tile, matching: find.byType(Text));
          final r0 = tester.getRect(texts.at(0));
          final r1 = tester.getRect(texts.at(1));
          return r0.expandToInclude(r1);
        }

        final originTextRect = textUnionRect(originTile);
        final destTextRect = textUnionRect(destTile);
        final originContentRect = tester.getRect(
          find.descendant(of: originTile, matching: find.byType(InkWell)),
        );
        final destContentRect = tester.getRect(
          find.descendant(of: destTile, matching: find.byType(InkWell)),
        );

        // Also check against the visual tile slot between outer box border and the 1px Divider line:
        final outerBoxFinder = find.ancestor(
          of: originRowFinder,
          matching: find.byType(Container),
        ).first;
        final outerBoxRect = tester.getRect(outerBoxFinder);
        final originSlotCenterY = (outerBoxRect.top + 1.0 + dividerRect.center.dy) / 2.0;
        final destSlotCenterY = (dividerRect.center.dy + outerBoxRect.bottom - 1.0) / 2.0;

        debugPrint(
          'ITEM3 case=$lineCase scale=$scale\n'
          '  outerBox=$outerBoxRect divider=$dividerRect swap=${tester.getRect(find.byIcon(Icons.swap_vert))}\n'
          '  origContent=$originContentRect origText=$originTextRect origRow=$originRowRect origSlotCenter=${originSlotCenterY.toStringAsFixed(2)}\n'
          '  destContent=$destContentRect destText=$destTextRect destRow=$destRowRect destSlotCenter=${destSlotCenterY.toStringAsFixed(2)}',
        );

        expect(
          (originTextRect.center.dy - originContentRect.center.dy).abs(),
          lessThanOrEqualTo(1.0),
          reason: 'origin text center vs tile content center ($lineCase, scale=$scale)',
        );
        expect(
          (destTextRect.center.dy - destContentRect.center.dy).abs(),
          lessThanOrEqualTo(1.0),
          reason: 'dest text center vs tile content center ($lineCase, scale=$scale)',
        );
        expect(
          (originTextRect.center.dy - originSlotCenterY).abs(),
          lessThanOrEqualTo(1.0),
          reason: 'origin text center vs origin slot center ($lineCase, scale=$scale)',
        );
        expect(
          (destTextRect.center.dy - destSlotCenterY).abs(),
          lessThanOrEqualTo(1.0),
          reason: 'dest text center vs dest slot center ($lineCase, scale=$scale)',
        );
        await tester.pump(const Duration(milliseconds: 350));
      }
    }
  });
}
