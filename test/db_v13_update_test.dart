import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/walk_matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    await TransitDatabase.instance.ensureLoaded();
    await WalkMatrix.instance.ensureLoaded();
  });

  test('290E has O=22 and I=23 stops and none of the 13 removed stop IDs', () {
    final db = TransitDatabase.instance;
    final r290eO = db.routes.firstWhere(
      (r) => r.routeNo == '290E' && r.bound == 'O' && r.serviceType == '1',
    );
    final r290eI = db.routes.firstWhere(
      (r) => r.routeNo == '290E' && r.bound == 'I' && r.serviceType == '1',
    );
    expect(r290eO.stopIndices.length, 22);
    expect(r290eI.stopIndices.length, 23);
    expect(r290eO.jtMin, 95);
    expect(r290eI.jtMin, 95);

    const removedIds = {
      'E721A2E3853D636D', '81C1875EBC7FD3E4', 'FDB6E3CC223991D1', '58584BC1AC41723C',
      '62A1C8EFAC876BDB', '29A62A8FE112766B', '9751EE79B103C9B8', '246ECB0F3B94855D',
      'D198122830A4FDE3', '99EF4CA10B3E1F17', '9FD865B00B2D54A1', '68B207DDC9A182AB',
      '41E95E283D770EF7',
    };
    final oIds = r290eO.stopIndices.map((i) => db.stops[i].stopId).toSet();
    final iIds = r290eI.stopIndices.map((i) => db.stops[i].stopId).toSet();
    expect(oIds.intersection(removedIds), isEmpty);
    expect(iIds.intersection(removedIds), isEmpty);
  });

  test('795 keeps O=25, I=22, jtMin=71/71 and has no OI bound row', () {
    final db = TransitDatabase.instance;
    final r795 = db.routes.where((r) => r.routeNo == '795').toList();
    expect(r795.any((r) => r.bound == 'OI'), isFalse);
    final rO = r795.firstWhere((r) => r.bound == 'O' && r.serviceType == '1');
    final rI = r795.firstWhere((r) => r.bound == 'I' && r.serviceType == '1');
    expect(rO.stopIndices.length, 25);
    expect(rI.stopIndices.length, 22);
    expect(rO.jtMin, 71);
    expect(rI.jtMin, 71);
  });

  test('planRoutes can use newly added E32A I/2 (FAKE_HK_TIME)', () async {
    final db = TransitDatabase.instance;
    final e32a = db.routes.firstWhere(
      (r) => r.routeNo == 'E32A' && r.bound == 'I' && r.serviceType == '2',
    );
    expect(e32a.stopIndices.length, 23);
    final firstStop = db.stops[e32a.stopIndices.first];
    final lastStop = db.stops[e32a.stopIndices.last];
    final orig = TransitPlace(
      id: 'E32A_ORIG',
      nameZh: firstStop.nameZh,
      nameEn: firstStop.nameEn,
      lat: firstStop.lat,
      lng: firstStop.lng,
      category: PlaceCategory.busStop,
      subtitle: '',
    );
    final dest = TransitPlace(
      id: 'E32A_DEST',
      nameZh: lastStop.nameZh,
      nameEn: lastStop.nameEn,
      lat: lastStop.lat,
      lng: lastStop.lng,
      category: PlaceCategory.busStop,
      subtitle: '',
    );
    final opts = await RoutePlanner.planRoutes(
      orig,
      dest,
      departureTimeHk: DateTime(2026, 12, 9, 12, 0),
      fetchLiveEta: false,
    );
    expect(opts.any((o) => o.legs.any((l) => l.routeNo == 'E32A')), isTrue);
  });

  test('all 36 changed/new routes match live fixtures in test/fixtures/v13_live_stops_2026-12-12.json', () {
    final raw = File('test/fixtures/v13_live_stops_2026-12-12.json').readAsStringSync();
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final fetchedAt = data['fetchedAt'] as String;
    expect(DateTime.parse(fetchedAt).isUtc, isTrue);
    final routes = (data['routes'] as List<dynamic>).cast<Map<String, dynamic>>();
    expect(routes.length, 36);
    final db = TransitDatabase.instance;
    for (final entry in routes) {
      final op = entry['opCode'] as int;
      final rno = entry['routeNo'] as String;
      final bound = entry['bound'] as String;
      final st = entry['serviceType'] as String;
      final expectedStops = (entry['stopIds'] as List<dynamic>).cast<String>();
      final r = db.routes.firstWhere(
        (cand) => cand.opCode == op && cand.routeNo == rno && cand.bound == bound && cand.serviceType == st,
      );
      final actualStops = r.stopIndices.map((i) => db.stops[i].stopId).toList();
      expect(actualStops, expectedStops, reason: 'Mismatch on $op $rno $bound $st');
    }
  });
}
