import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/screens/nearby_map_screen.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/map_pmtiles_installer.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/widgets/hk_map_tiles.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const center = LatLng(22.2819, 114.1580);

  setUp(() async {
    HkMapTiles.useVectorMapOverrideForTesting = null;
    HkMapTiles.pmtilesInstallerOverrideForTesting = null;
    HkMapTiles.vectorLayerFactoryOverrideForTesting = null;
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    await TransitDatabase.instance.ensureLoaded();
  });

  tearDown(() {
    HkMapTiles.useVectorMapOverrideForTesting = null;
    HkMapTiles.pmtilesInstallerOverrideForTesting = null;
    HkMapTiles.vectorLayerFactoryOverrideForTesting = null;
  });

  Widget buildTab({bool isVisible = true}) => MaterialApp(
        home: Scaffold(
          body: NearbyMapTab(
            initialCenter: center,
            userGpsLocation: null,
            searchRadiusMeters: 500,
            isVisible: isVisible,
            onRadiusChanged: (_) {},
            onUserGpsUpdated: (_) {},
            onPickPlaceForPlanner: (_, _) {},
          ),
        ),
      );

  testWidgets('a. explicit raster engine renders raster tile layers and LandsD attribution',
      (tester) async {
    HkMapTiles.useVectorMapOverrideForTesting = false;
    await tester.pumpWidget(buildTab());
    await tester.pump();
    expect(find.byType(TileLayer), findsWidgets);
    expect(find.byKey(const ValueKey('fake-nearby-vector-layer')), findsNothing);
    expect(find.text('© Map from Lands Department'), findsOneWidget);
    expect(find.text('© OpenStreetMap contributors'), findsNothing);
  });

  testWidgets('b. vector engine calls installer once and shows OSM attribution',
      (tester) async {
    var installCalls = 0;
    var factoryCalls = 0;
    const fakeLayer =
        SizedBox.shrink(key: ValueKey('fake-nearby-vector-layer'));

    HkMapTiles.useVectorMapOverrideForTesting = true;
    HkMapTiles.pmtilesInstallerOverrideForTesting = () async {
      installCalls++;
      return const MapPmTilesInstallResult.ready(
        filePath: '/fake/hong-kong.pmtiles',
        copied: false,
      );
    };
    HkMapTiles.vectorLayerFactoryOverrideForTesting = (_) async {
      factoryCalls++;
      return fakeLayer;
    };

    await tester.pumpWidget(buildTab());
    await tester.pump();
    await tester.pump();

    expect(installCalls, 1);
    expect(factoryCalls, 1);
    expect(
      find.byKey(const ValueKey('fake-nearby-vector-layer')),
      findsOneWidget,
    );
    expect(find.byType(TileLayer), findsNothing);
    expect(find.text('© OpenStreetMap contributors'), findsOneWidget);
    expect(find.text('© Map from Lands Department'), findsNothing);
  });

  testWidgets('c. installer failure falls back to raster layers and stays usable',
      (tester) async {
    var installCalls = 0;
    HkMapTiles.useVectorMapOverrideForTesting = true;
    HkMapTiles.pmtilesInstallerOverrideForTesting = () async {
      installCalls++;
      return const MapPmTilesInstallResult.failure('disk full');
    };

    await tester.pumpWidget(buildTab());
    await tester.pump();
    await tester.pump();

    expect(installCalls, 1);
    expect(tester.takeException(), isNull);
    expect(find.byType(TileLayer), findsWidgets);
    expect(find.text('© Map from Lands Department'), findsOneWidget);
  });

  testWidgets(
      'd. rebuild and tab visibility toggle do not recreate vector layer or re-call installer',
      (tester) async {
    var installCalls = 0;
    var factoryCalls = 0;
    const fakeLayer =
        SizedBox.shrink(key: ValueKey('fake-nearby-vector-layer'));

    HkMapTiles.useVectorMapOverrideForTesting = true;
    HkMapTiles.pmtilesInstallerOverrideForTesting = () async {
      installCalls++;
      return const MapPmTilesInstallResult.ready(
        filePath: '/fake/hong-kong.pmtiles',
        copied: false,
      );
    };
    HkMapTiles.vectorLayerFactoryOverrideForTesting = (_) async {
      factoryCalls++;
      return fakeLayer;
    };

    await tester.pumpWidget(buildTab(isVisible: true));
    await tester.pump();
    await tester.pump();

    final firstWidget =
        tester.widget(find.byKey(const ValueKey('fake-nearby-vector-layer')));

    // Tab visibility toggle via didUpdateWidget (hide then show)
    await tester.pumpWidget(buildTab(isVisible: false));
    await tester.pump();
    await tester.pumpWidget(buildTab(isVisible: true));
    await tester.pump();

    // Rebuild via AppPrefs listener
    await tester.runAsync(() => AppPrefs.instance.setEcoDataSaver(true));
    await tester.pump();
    addTearDown(
      () => tester.runAsync(() => AppPrefs.instance.setEcoDataSaver(false)),
    );

    final secondWidget =
        tester.widget(find.byKey(const ValueKey('fake-nearby-vector-layer')));

    expect(installCalls, 1);
    expect(factoryCalls, 1);
    expect(identical(firstWidget, secondWidget), isTrue);
  });
}
