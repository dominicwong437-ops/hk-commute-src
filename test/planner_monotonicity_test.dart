import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/app_prefs.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('radius monotonicity across 15 real queries and [300, 400, 600, 800, 1000]',
      () async {
    SharedPreferences.setMockInitialValues({});
    await AppPrefs.instance.ensureLoaded();
    await TransitDatabase.instance.ensureLoaded();

    final db = TransitDatabase.instance;
    final dep = DateTime(2026, 12, 6, 8, 50);

    const tsuenKing = TransitPlace(
      id: 'osm_way_176355915',
      nameZh: '荃景花園',
      nameEn: 'Tsuen King Garden',
      subtitle: '',
      lat: 22.3782,
      lng: 114.10995,
      category: PlaceCategory.landmark,
    );
    const suiWo = TransitPlace(
      id: 'osm_way_290097243',
      nameZh: '穗禾苑商場',
      nameEn: 'Sui Wo Court Shopping Centre',
      subtitle: '',
      lat: 22.39208,
      lng: 114.19423,
      category: PlaceCategory.landmark,
    );
    const laiPing = TransitPlace(
      id: 'lp_test',
      nameZh: '麗坪路',
      nameEn: 'Lai Ping Rd',
      subtitle: '',
      lat: 22.41045,
      lng: 114.21007,
      category: PlaceCategory.landmark,
    );
    const cuhk = TransitPlace(
      id: 'cuhk:uni',
      nameZh: '香港中文大學 (大學站)',
      nameEn: 'CUHK (University Station)',
      subtitle: '',
      lat: 22.4137,
      lng: 114.2102,
      category: PlaceCategory.landmark,
    );

    final queries = <(String, TransitPlace, TransitPlace)>[
      ('TSW->SuiWo', db.getStopPlaceById('TSW')!, suiWo),
      ('TsuenKing->SuiWo', tsuenKing, suiWo),
      ('TAP->LP', db.getStopPlaceById('TAP')!, laiPing),
      ('FOT->CUHK', db.getStopPlaceById('FOT')!, cuhk),
      ('KWF->KWT', db.getStopPlaceById('KWF')!, db.getStopPlaceById('KWT')!),
      ('SHT->MOK', db.getStopPlaceById('SHT')!, db.getStopPlaceById('MOK')!),
      ('TAW->HOK', db.getStopPlaceById('TAW')!, db.getStopPlaceById('HOK')!),
      ('YMT->NOP', db.getStopPlaceById('YMT')!, db.getStopPlaceById('NOP')!),
      ('DIH->ADM', db.getStopPlaceById('DIH')!, db.getStopPlaceById('ADM')!),
      ('PRE->QUB', db.getStopPlaceById('PRE')!, db.getStopPlaceById('QUB')!),
      ('MEF->CEN', db.getStopPlaceById('MEF')!, db.getStopPlaceById('CEN')!),
      ('KOT->TST', db.getStopPlaceById('KOT')!, db.getStopPlaceById('TST')!),
      ('LAK->WHA', db.getStopPlaceById('LAK')!, db.getStopPlaceById('WHA')!),
      ('TSY->KOB', db.getStopPlaceById('TSY')!, db.getStopPlaceById('KOB')!),
      ('UNI->SHT', db.getStopPlaceById('UNI')!, db.getStopPlaceById('SHT')!),
      (
        'TaiHing->Allway',
        const TransitPlace(id: 'osm_way_220339640', nameZh: '大興花園第一期', nameEn: 'Tai Hing Garden Phase 1', subtitle: '', lat: 22.40006, lng: 113.97263, category: PlaceCategory.landmark),
        const TransitPlace(id: 'osm_relation_10958787', nameZh: '荃威花園', nameEn: 'Allway Gardens', subtitle: '', lat: 22.37823, lng: 114.10381, category: PlaceCategory.landmark),
      ),
      (
        'TaiHing->TK',
        const TransitPlace(id: 'osm_way_220339640', nameZh: '大興花園第一期', nameEn: 'Tai Hing Garden Phase 1', subtitle: '', lat: 22.40006, lng: 113.97263, category: PlaceCategory.landmark),
        tsuenKing,
      ),
      (
        'TUM->TK',
        db.getStopPlaceById('TUM')!,
        tsuenKing,
      ),
    ];

    const radii = [300.0, 400.0, 500.0, 600.0, 800.0, 1000.0];
    int violations = 0;
    int classA = 0;
    int classTruncated = 0;
    int classB = 0;

    String routeSeq(RouteOption o) => o.legs
        .where((l) => l.mode != TransportMode.walk)
        .map((l) => '${l.mode.name}:${l.routeNo}')
        .join('->');
    int walkMeters(RouteOption o) => o.legs
        .where((l) => l.mode == TransportMode.walk)
        .fold<int>(0, (s, l) => s + (l.walkMeters ?? 0));

    for (final q in queries) {
      List<RouteOption>? prevOpts;
      double? prevRad;
      for (final r in radii) {
        final opts = await RoutePlanner.planRoutes(
          q.$2,
          q.$3,
          departureTimeHk: dep,
          searchRadiusMeters: r,
        );
        if (prevOpts != null && prevOpts.isNotEmpty && !prevOpts.first.isWalkRadiusFallback) {
          final prevBest = prevOpts.first;
          final prevPc = RoutePlanner.perceivedCost(prevBest, departureTimeHk: dep);
          final stillPresent = opts.any((o) => o.id == prevBest.id);
          final dominatedByBetter = opts.isNotEmpty &&
              RoutePlanner.perceivedCost(opts.first, departureTimeHk: dep) <=
                  prevPc + 0.05;
          if (!stillPresent && !dominatedByBetter) {
            violations++;
            // ignore: avoid_print
            print(
              'MONOTONICITY_VIOLATION ${q.$1} $prevRad->$r: '
              'prevBest=${prevBest.title}(pc=${prevPc.toStringAsFixed(1)}) '
              'newBest=${opts.isEmpty ? "EMPTY" : "${opts.first.title}(pc=${RoutePlanner.perceivedCost(opts.first, departureTimeHk: dep).toStringAsFixed(1)})"}',
            );
          }
          final lastPc = opts.length >= 10
              ? RoutePlanner.perceivedCost(opts.last, departureTimeHk: dep)
              : double.infinity;
          for (final po in prevOpts) {
            final pSeq = routeSeq(po);
            if (opts.any((o) => routeSeq(o) == pSeq)) continue;
            final pEff = po.effectiveTotalTimeMin();
            final pFare = po.discountedAdultFare;
            final pWalk = walkMeters(po);
            final pPc = RoutePlanner.perceivedCost(po, departureTimeHk: dep);
            final sup = opts.any((o) {
              final oEff = o.effectiveTotalTimeMin();
              final oFare = o.discountedAdultFare;
              final oWalk = walkMeters(o);
              if (oEff > pEff || oFare > pFare + 0.001 || oWalk > pWalk) return false;
              return oEff < pEff || oFare < pFare - 0.001 || oWalk < pWalk;
            });
            final directReplaced = po.transfers >= 1 &&
                opts.any((o) =>
                    (o.transfers == 0 &&
                        o.effectiveTotalTimeMin() <= pEff &&
                        o.discountedAdultFare <= pFare + 0.001) ||
                    (o.transfers <= po.transfers &&
                        RoutePlanner.perceivedCost(o, departureTimeHk: dep) <=
                            pPc));
            if (sup || directReplaced) {
              classA++;
            } else if (opts.length >= 10 && pPc >= lastPc - 0.05) {
              classTruncated++;
            } else {
              classB++;
              // ignore: avoid_print
              print('CLASS_B ${q.$1} $prevRad->$r: $pSeq(eff=$pEff,fare=$pFare,w=$pWalk,pc=${pPc.toStringAsFixed(1)})');
            }
          }
        }
        prevOpts = opts;
        prevRad = r;
      }
    }
    // ignore: avoid_print
    print('MONOTONICITY_AUDIT: bestViolations=$violations classA=$classA truncated=$classTruncated classB=$classB');
    expect(violations, 0);
    expect(classB, 0);
  });
}
