import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Egress (final) walk leg tests against the bundled DB with a fixed
/// departure time and no live ETA, so results are deterministic.
///
/// One scenario per changed egress builder in route_planner.dart:
///  - direct:   single bus leg (36B) -> alight 九龍工業學校
///  - MTR->bus: MTR (EAL) then bus 249X -> alight 青盛苑
///  - bus->bus: two bus legs with a transfer -> alight 九龍工業學校
/// Every test first asserts that an option of the scenario's shape exists.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final dep = DateTime(2026, 12, 16, 10, 0); // Wednesday 10:00 HKT (fixed)

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    await TransitDatabase.instance.ensureLoaded();
  });

  DbStop stopById(String id) {
    final db = TransitDatabase.instance;
    return db.stops[db.stopIdToIdx[id]!];
  }

  Future<List<RouteOption>> plan(TransitPlace o, TransitPlace d) =>
      RoutePlanner.planRoutes(
        o,
        d,
        departureTimeHk: dep,
        fetchLiveEta: false,
        avoidHighFareRoutesOverride: false,
      );

  List<RouteLeg> nonWalk(RouteOption o) =>
      o.legs.where((l) => l.mode != TransportMode.walk).toList();

  int sumLegs(RouteOption o) =>
      o.legs.fold<int>(0, (s, l) => s + l.durationMin);

  // 1 degree latitude ~= 111195 m
  double dLat(double meters) => meters / 111195.0;

  TransitPlace destAt(
    DbStop s, {
    required String id,
    required double meters,
    int? dbStopIdx,
    String name = 'D',
  }) =>
      TransitPlace(
        id: id,
        nameZh: '${name}_$id',
        nameEn: name,
        lat: s.lat + dLat(meters),
        lng: s.lng,
        category: PlaceCategory.landmark,
        subtitle: '',
        dbStopIdx: dbStopIdx,
      );

  final scenarios = <_Scenario>[
    _Scenario(
      name: 'direct (36B)',
      origin: () {
        final db = TransitDatabase.instance;
        final kts = stopById('8CE4B83B45F22F1F');
        final r = db.routes.firstWhere(
            (r) => r.routeNo == '36B' && r.stopIndices.contains(kts.idx));
        final pos = r.stopIndices.indexOf(kts.idx);
        return TransitPlace.fromDbStop(db.stops[r.stopIndices[pos - 12]]);
      },
      alight: () => stopById('8CE4B83B45F22F1F'),
      matches: (o) {
        final nw = nonWalk(o);
        return nw.length == 1 && nw.first.routeNo == '36B';
      },
    ),
    _Scenario(
      name: 'MTR->bus (EAL + 249X)',
      origin: () => TransitPlace.fromDbStop(TransitDatabase.instance.stops
          .firstWhere((s) => s.isMtr && s.nameZh == '沙田')),
      alight: () => stopById('13458794A52910B0'),
      matches: (o) {
        final nw = nonWalk(o);
        return nw.length >= 2 &&
            nw.first.mode == TransportMode.mtr &&
            nw.last.routeNo == '249X';
      },
    ),
    _Scenario(
      name: 'bus->bus (two bus legs)',
      origin: () => TransitPlace.fromDbStop(TransitDatabase.instance.stops
          .firstWhere((s) => s.isMtr && s.nameZh == '沙田')),
      alight: () => stopById('8CE4B83B45F22F1F'),
      matches: (o) {
        final nw = nonWalk(o);
        return nw.length == 2 &&
            nw.every((l) => l.mode != TransportMode.mtr) &&
            o.legs.any((l) => l.isTransferLeg);
      },
    ),
  ];

  /// Stop where the last transit leg alights, resolved from the route sequence
  /// (boardStopSeq is 1-based, stopsCount = number of stops ridden).
  DbStop? alightStopOf(RouteLeg l) {
    final db = TransitDatabase.instance;
    if (l.routeIdx == null || l.boardStopSeq == null) return null;
    final r = db.routes[l.routeIdx!];
    final pos = l.boardStopSeq! - 1 + l.stopsCount;
    if (pos < 0 || pos >= r.stopIndices.length) return null;
    return db.stops[r.stopIndices[pos]];
  }

  /// Finds the option of the scenario's shape whose last transit leg alights
  /// at exactly [alight] (by stop index, not by name). Fails (never passes
  /// vacuously) when none exists.
  RouteOption pick(_Scenario sc, List<RouteOption> res, DbStop alight) {
    final m = res
        .where((o) =>
            sc.matches(o) && alightStopOf(nonWalk(o).last)?.idx == alight.idx)
        .toList();
    expect(m, isNotEmpty,
        reason: '[${sc.name}] no option of expected shape alighting at '
            '${alight.nameZh} (${alight.stopId}); got ${res.map((o) => o.legs.map((l) => '${l.mode.name}:${l.routeNo}>${l.toName}').join(" / ")).join(" || ")}');
    return m.first;
  }

  for (final sc in scenarios) {
    group('egress walk leg: ${sc.name}', () {
      for (final m in [1.0, 30.0, 45.0, 46.0]) {
        test('non-identical destination ${m.toInt()} m from alight stop gets a final walk',
            () async {
          final alight = sc.alight();
          final dest = destAt(alight, id: 'x${m.toInt()}', meters: m);
          final res = await plan(sc.origin(), dest);
          final opt = pick(sc, res, alight);
          final last = opt.legs.last;
          expect(last.mode, TransportMode.walk);
          expect(last.toName, dest.nameZh);
          expect(last.fromName, alight.nameZh);
          expect(last.durationMin, greaterThanOrEqualTo(1));
          expect(opt.totalTimeMin, sumLegs(opt));
        });
      }

      test('identity: matching dbStopIdx with a different id -> no final walk',
          () async {
        final alight = sc.alight();
        // 30 m offset isolates the dbStopIdx rule from the coordinate rule.
        final dest = destAt(alight,
            id: 'custom_idx', meters: 30, dbStopIdx: alight.idx);
        final opt = pick(sc, await plan(sc.origin(), dest), alight);
        expect(opt.legs.last.mode, isNot(TransportMode.walk));
        expect(opt.legs.last.toName, alight.nameZh);
        expect(opt.totalTimeMin, sumLegs(opt));
      });

      test('identity: matching non-empty id -> no final walk', () async {
        final alight = sc.alight();
        // 30 m offset and no dbStopIdx isolate the id rule.
        final dest = destAt(alight, id: alight.stopId, meters: 30);
        final opt = pick(sc, await plan(sc.origin(), dest), alight);
        expect(opt.legs.last.mode, isNot(TransportMode.walk));
        expect(opt.legs.last.toName, alight.nameZh);
        expect(opt.totalTimeMin, sumLegs(opt));
      });

      test('identity: coincident coordinates with a different id -> no final walk',
          () async {
        final alight = sc.alight();
        final dest = destAt(alight, id: 'coincident', meters: 0);
        final opt = pick(sc, await plan(sc.origin(), dest), alight);
        expect(opt.legs.last.mode, isNot(TransportMode.walk));
        expect(opt.legs.last.toName, alight.nameZh);
        expect(opt.totalTimeMin, sumLegs(opt));
      });

      test('identity: the real stop place (TransitPlace.fromDbStop) -> no final walk',
          () async {
        final alight = sc.alight();
        final dest = TransitPlace.fromDbStop(alight);
        final opt = pick(sc, await plan(sc.origin(), dest), alight);
        expect(opt.legs.last.mode, isNot(TransportMode.walk));
        expect(opt.legs.last.toName, alight.nameZh);
        expect(opt.totalTimeMin, sumLegs(opt));
      });
    });
  }

  group('MTR station as destination (negative test)', () {
    for (final nm in ['大圍', '九龍塘']) {
      test('MTR-only option to $nm has no egress leg added by this change',
          () async {
        final db = TransitDatabase.instance;
        final origin = TransitPlace.fromDbStop(
            db.stops.firstWhere((s) => s.isMtr && s.nameZh == '沙田'));
        final stn =
            db.stops.firstWhere((s) => s.isMtr && s.nameZh == nm);
        final dest = TransitPlace.fromDbStop(stn);
        final res = await plan(origin, dest);
        final mtrOnly = res
            .where((o) =>
                o.legs.isNotEmpty &&
                o.legs.every((l) =>
                    l.mode == TransportMode.mtr || l.isTransferLeg))
            .toList();
        expect(mtrOnly, isNotEmpty,
            reason: 'expected an MTR-only option to $nm');
        for (final o in mtrOnly) {
          expect(o.legs.last.mode, TransportMode.mtr);
          expect(
              o.legs.where((l) => (l.note).contains('落車往目的地')), isEmpty);
          expect(o.totalTimeMin, sumLegs(o));
        }
      });
    }
  });
}

class _Scenario {
  final String name;
  final TransitPlace Function() origin;
  final DbStop Function() alight;
  final bool Function(RouteOption) matches;
  _Scenario({
    required this.name,
    required this.origin,
    required this.alight,
    required this.matches,
  });
}
