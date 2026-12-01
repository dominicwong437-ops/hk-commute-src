import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/screens/route_search_screen.dart';
import 'package:hk_transit_app/services/route_bbi_summary.dart';

DbRoute _fakeRoute(int idx, TransportMode mode, String routeNo, {String bound = 'O'}) {
  return DbRoute(
    idx: idx,
    opCode: mode.index,
    mode: mode,
    routeNo: routeNo,
    bound: bound,
    serviceType: '1',
    origZh: '起點',
    destZh: '終點',
    jtMin: 20,
    stopIndices: const [],
    fares: const [5.1],
    gtfsId: 'G$idx',
  );
}

void main() {
  test('groupKmbBbiTargets groups F/D/T/P codes, deduplicates routeNo, and sorts groups', () {
    final routes = [
      _fakeRoute(0, TransportMode.kmb, '235'),
      _fakeRoute(1, TransportMode.kmb, '36M', bound: 'O'),
      _fakeRoute(2, TransportMode.kmb, '36M', bound: 'I'), // duplicate routeNo
      _fakeRoute(3, TransportMode.kmb, '57M'),
      _fakeRoute(4, TransportMode.lwb, 'A31'),
      _fakeRoute(5, TransportMode.kmb, '42C'),
      _fakeRoute(6, TransportMode.kmb, '31M'),
    ];
    final kmbBbi = <int, Map<int, String>>{
      0: {
        1: 'D4.2',
        2: 'D4.2',
        3: 'D4.2',
        4: 'T23.4',
        5: 'F',
        6: 'P5.0',
      },
    };

    final groups = groupKmbBbiTargets(0, kmbBbi, routes);
    expect(groups.map((g) => g.label).toList(), [
      '次程免費',
      '次程減 \$4.2',
      '兩程合共 \$23.4',
      '次程付 \$5.0',
    ]);
    expect(groups[0].targets.map((t) => t.routeNo).toList(), ['42C']);
    expect(groups[1].targets.map((t) => t.routeNo).toList(), ['36M', '57M']);
    expect(groups[2].targets.map((t) => t.routeNo).toList(), ['A31']);
    expect(groups[2].targets.first.mode, TransportMode.lwb);
    expect(groups[3].targets.map((t) => t.routeNo).toList(), ['31M']);
    expect(countDistinctBbiRoutes(groups), 5);
  });

  test('groupKmbBbiTargets returns empty when route has no entries or map is empty', () {
    final routes = [
      _fakeRoute(0, TransportMode.ferry, 'CF'),
      _fakeRoute(1, TransportMode.kmb, '235'),
    ];
    expect(groupKmbBbiTargets(0, const {}, routes), isEmpty);
    expect(groupKmbBbiTargets(0, {1: {0: 'F'}}, routes), isEmpty);
  });

  test('groupKmbBbiTargets safely skips out-of-range indices and unknown codes', () {
    final routes = [
      _fakeRoute(0, TransportMode.kmb, '235'),
      _fakeRoute(1, TransportMode.kmb, '58M'),
    ];
    final kmbBbi = <int, Map<int, String>>{
      0: {
        1: 'D4.2',
        99: 'F',
        -1: 'D1.0',
      },
      1: {
        0: 'X9.9',
      },
    };

    final g0 = groupKmbBbiTargets(0, kmbBbi, routes);
    expect(g0.length, 1);
    expect(g0.first.label, '次程減 \$4.2');
    expect(g0.first.targets.map((t) => t.routeNo).toList(), ['58M']);
    expect(groupKmbBbiTargets(1, kmbBbi, routes), isEmpty);
  });

  test('RouteOperatorFilter mapping enforces single-operator isolation and lwb only under all', () {
    expect(RouteOperatorFilter.kmb.matches(TransportMode.kmb), isTrue);
    expect(RouteOperatorFilter.kmb.matches(TransportMode.kmbCtb), isTrue);
    expect(RouteOperatorFilter.kmb.matches(TransportMode.gmb), isFalse);
    expect(RouteOperatorFilter.kmb.matches(TransportMode.lwb), isFalse);

    expect(RouteOperatorFilter.ctb.matches(TransportMode.ctb), isTrue);
    expect(RouteOperatorFilter.ctb.matches(TransportMode.kmbCtb), isTrue);
    expect(RouteOperatorFilter.ctb.matches(TransportMode.kmb), isFalse);

    expect(RouteOperatorFilter.mtr.matches(TransportMode.mtr), isTrue);
    expect(RouteOperatorFilter.mtr.matches(TransportMode.lrt), isTrue);
    expect(RouteOperatorFilter.mtr.matches(TransportMode.mtrBus), isTrue);

    expect(RouteOperatorFilter.ferry.matches(TransportMode.ferry), isTrue);
    expect(RouteOperatorFilter.ferry.matches(TransportMode.starFerry), isTrue);

    // LWB shows only under 全部
    for (final f in RouteOperatorFilter.values) {
      expect(
        f.matches(TransportMode.lwb),
        f == RouteOperatorFilter.all,
        reason: 'lwb should only match all, failed for $f',
      );
    }
  });
}
