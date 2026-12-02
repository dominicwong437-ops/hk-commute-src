import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/hk_gov_api.dart';
import 'package:hk_transit_app/services/route_planner.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';

RouteOption _buildOption({
  required TransportMode mode,
  required int boardStopSeq,
  String? stopId,
  int durationMin = 15,
  int? estimatedWaitMin,
  int? walkMin,
}) {
  final legs = <RouteLeg>[
    if (walkMin != null && walkMin > 0)
      RouteLeg(
        mode: TransportMode.walk,
        routeNo: '步行',
        routeDisplay: '步行',
        fromName: 'Origin',
        toName: 'Stop',
        stopsCount: 0,
        durationMin: walkMin,
        walkMin: walkMin,
        adultFare: 0.0,
        note: '',
      ),
    RouteLeg(
      mode: mode,
      routeNo: mode == TransportMode.gmb ? '814' : '263',
      routeDisplay: '${mode.label} test',
      fromName: 'StopA',
      toName: 'StopB',
      stopsCount: 4,
      durationMin: durationMin,
      adultFare: 6.0,
      note: '',
      stopId: stopId,
      estimatedWaitMin: estimatedWaitMin,
      boardStopSeq: boardStopSeq,
    ),
  ];
  return RouteOption(
    id: '${mode.name}-seq$boardStopSeq',
    title: 'Test',
    legs: legs,
    totalTimeMin: durationMin + (walkMin ?? 0),
    originalAdultFare: 6.0,
    discountedAdultFare: 6.0,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await ZoneService.instance.load();
  });

  const holidaySet = {'20261201'}; // 2026-12-01 is Tuesday (simulated PH)

  test('(a)-(c) GMB mid-route boarding adds +5 peak working day vs +2 off-peak / Sat / PH', () {
    final gmbFirst = _buildOption(mode: TransportMode.gmb, boardStopSeq: 1);
    final gmbMid = _buildOption(mode: TransportMode.gmb, boardStopSeq: 2);

    // Verify displayed time / wait untouched
    expect(gmbMid.totalTimeMin, gmbFirst.totalTimeMin);
    expect(gmbMid.legs.first.durationMin, gmbFirst.legs.first.durationMin);

    // (a) Tue 08:00 non-holiday (2026-12-08) -> +5
    final tuePeak = DateTime(2026, 12, 8, 8, 0);
    expect(isHkWorkingDay(tuePeak, holidays: holidaySet), isTrue);
    expect(
      RoutePlanner.perceivedCost(gmbMid, departureTimeHk: tuePeak, holidays: holidaySet) -
          RoutePlanner.perceivedCost(gmbFirst, departureTimeHk: tuePeak, holidays: holidaySet),
      closeTo(5.0, 1e-9),
    );

    // (b) Tue 12:00 non-holiday -> +2
    final tueNoon = DateTime(2026, 12, 8, 12, 0);
    expect(
      RoutePlanner.perceivedCost(gmbMid, departureTimeHk: tueNoon, holidays: holidaySet) -
          RoutePlanner.perceivedCost(gmbFirst, departureTimeHk: tueNoon, holidays: holidaySet),
      closeTo(2.0, 1e-9),
    );

    // (c) Sat 08:00 (2026-12-05) -> +2; weekday public holiday 08:00 (Tue 2026-12-01) -> +2
    final satMorning = DateTime(2026, 12, 5, 8, 0);
    final phWeekdayMorning = DateTime(2026, 12, 1, 8, 0);
    expect(isHkWorkingDay(satMorning, holidays: holidaySet), isFalse);
    expect(isHkWorkingDay(phWeekdayMorning, holidays: holidaySet), isFalse);
    expect(
      RoutePlanner.perceivedCost(gmbMid, departureTimeHk: satMorning, holidays: holidaySet) -
          RoutePlanner.perceivedCost(gmbFirst, departureTimeHk: satMorning, holidays: holidaySet),
      closeTo(2.0, 1e-9),
    );
    expect(
      RoutePlanner.perceivedCost(gmbMid, departureTimeHk: phWeekdayMorning, holidays: holidaySet) -
          RoutePlanner.perceivedCost(gmbFirst, departureTimeHk: phWeekdayMorning, holidays: holidaySet),
      closeTo(2.0, 1e-9),
    );
  });

  test('(d) peak boundaries 06:59, 07:00, 09:00, 18:00, 20:00 and scheduled boarding offset', () {
    final gmbFirst = _buildOption(mode: TransportMode.gmb, boardStopSeq: 1);
    final gmbMid = _buildOption(mode: TransportMode.gmb, boardStopSeq: 3);

    double diffAt(DateTime dt, {RouteOption? first, RouteOption? mid}) =>
        RoutePlanner.perceivedCost(mid ?? gmbMid, departureTimeHk: dt, holidays: const {}) -
        RoutePlanner.perceivedCost(first ?? gmbFirst, departureTimeHk: dt, holidays: const {});

    // 07:00 inclusive, 09:00 exclusive, 18:00 inclusive, 20:00 exclusive (Wed 2026-12-02)
    expect(diffAt(DateTime(2026, 12, 2, 6, 59)), closeTo(2.0, 1e-9));
    expect(diffAt(DateTime(2026, 12, 2, 7, 0)), closeTo(5.0, 1e-9));
    expect(diffAt(DateTime(2026, 12, 2, 8, 59)), closeTo(5.0, 1e-9));
    expect(diffAt(DateTime(2026, 12, 2, 9, 0)), closeTo(2.0, 1e-9));
    expect(diffAt(DateTime(2026, 12, 2, 17, 59)), closeTo(2.0, 1e-9));
    expect(diffAt(DateTime(2026, 12, 2, 18, 0)), closeTo(5.0, 1e-9));
    expect(diffAt(DateTime(2026, 12, 2, 19, 59)), closeTo(5.0, 1e-9));
    expect(diffAt(DateTime(2026, 12, 2, 20, 0)), closeTo(2.0, 1e-9));

    // Walk + wait moves boarding from 06:55 into 07:02 -> peak (+5)
    final firstWithOffset = _buildOption(
      mode: TransportMode.gmb,
      boardStopSeq: 1,
      walkMin: 4,
      estimatedWaitMin: 3,
    );
    final midWithOffset = _buildOption(
      mode: TransportMode.gmb,
      boardStopSeq: 2,
      walkMin: 4,
      estimatedWaitMin: 3,
    );
    expect(
      diffAt(DateTime(2026, 12, 2, 6, 55), first: firstWithOffset, mid: midWithOffset),
      closeTo(5.0, 1e-9),
    );
    // Walk + wait pushes boarding from 08:55 to 09:02 -> off-peak (+2)
    expect(
      diffAt(DateTime(2026, 12, 2, 8, 55), first: firstWithOffset, mid: midWithOffset),
      closeTo(2.0, 1e-9),
    );
  });

  test('(e) non-GMB legs are unaffected by boarding stop sequence and copyWith preserves boardStopSeq', () {
    final tuePeak = DateTime(2026, 12, 2, 8, 0);
    for (final mode in [TransportMode.kmb, TransportMode.ctb, TransportMode.mtr]) {
      final first = _buildOption(mode: mode, boardStopSeq: 1);
      final mid = _buildOption(mode: mode, boardStopSeq: 4);
      expect(
        RoutePlanner.perceivedCost(mid, departureTimeHk: tuePeak, holidays: const {}),
        closeTo(
          RoutePlanner.perceivedCost(first, departureTimeHk: tuePeak, holidays: const {}),
          1e-9,
        ),
        reason: 'mode=${mode.name}',
      );
    }

    final gmbMid = _buildOption(mode: TransportMode.gmb, boardStopSeq: 3);
    final copied = gmbMid.legs.single.copyWith(durationMin: 18);
    expect(copied.boardStopSeq, 3);
  });

  test('busy_corridors.json applies morning toCity (+3) vs non-toCity (+0), evening both (+3), off-peak/first/holiday/unlisted (+0), GMB unaffected', () {
    const toCityStop = 'E34E3D48842C9B66'; // 獅子山隧道 (toCity: true)
    const tmlToCityStop = '003358'; // 屯門公路巴士轉乘站 (toCity: true)
    const nonToCityStop = '001475'; // 海底隧道巴士轉乘站 (toCity: false)
    const otherStop = 'NON_CORRIDOR_STOP';
    final tueMorning = DateTime(2026, 12, 8, 8, 0);
    final tueEvening = DateTime(2026, 12, 8, 18, 30);
    final tueNoon = DateTime(2026, 12, 8, 12, 0);
    final phWeekday = DateTime(2026, 12, 1, 8, 0);

    // Direct ZoneService checks
    expect(ZoneService.instance.busyCorridorPenaltyFor(toCityStop, 0, tueMorning, holidays: holidaySet), 3.0);
    expect(ZoneService.instance.busyCorridorPenaltyFor(tmlToCityStop, 5, tueMorning, holidays: holidaySet), 3.0);
    expect(ZoneService.instance.busyCorridorPenaltyFor(nonToCityStop, 0, tueMorning, holidays: holidaySet), 0.0);
    expect(ZoneService.instance.busyCorridorPenaltyFor(toCityStop, 0, tueEvening, holidays: holidaySet), 3.0);
    expect(ZoneService.instance.busyCorridorPenaltyFor(nonToCityStop, 0, tueEvening, holidays: holidaySet), 3.0);
    expect(ZoneService.instance.busyCorridorPenaltyFor(toCityStop, 0, tueNoon, holidays: holidaySet), 0.0);
    expect(ZoneService.instance.busyCorridorPenaltyFor(toCityStop, 0, phWeekday, holidays: holidaySet), 0.0);
    expect(ZoneService.instance.busyCorridorPenaltyFor(toCityStop, 4, tueMorning, holidays: holidaySet), 0.0);

    final kmbFirst = _buildOption(mode: TransportMode.kmb, boardStopSeq: 1, stopId: toCityStop);
    final kmbToCityMid = _buildOption(mode: TransportMode.kmb, boardStopSeq: 3, stopId: toCityStop);
    final kmbNonToCityMid = _buildOption(mode: TransportMode.kmb, boardStopSeq: 3, stopId: nonToCityStop);
    final kmbNonToCityFirst = _buildOption(mode: TransportMode.kmb, boardStopSeq: 1, stopId: nonToCityStop);
    final kmbUnlistedMid = _buildOption(mode: TransportMode.kmb, boardStopSeq: 3, stopId: otherStop);
    final jointToCityMid = _buildOption(mode: TransportMode.kmbCtb, boardStopSeq: 2, stopId: tmlToCityStop);
    final jointToCityFirst = _buildOption(mode: TransportMode.kmbCtb, boardStopSeq: 1, stopId: tmlToCityStop);

    final baseMorning = RoutePlanner.perceivedCost(kmbFirst, departureTimeHk: tueMorning, holidays: holidaySet);
    // Tue 08:00 toCity stop -> +3 (KMB & joint kmbCtb)
    expect(
      RoutePlanner.perceivedCost(kmbToCityMid, departureTimeHk: tueMorning, holidays: holidaySet) - baseMorning,
      closeTo(3.0, 1e-9),
    );
    expect(
      RoutePlanner.perceivedCost(jointToCityMid, departureTimeHk: tueMorning, holidays: holidaySet) -
          RoutePlanner.perceivedCost(jointToCityFirst, departureTimeHk: tueMorning, holidays: holidaySet),
      closeTo(3.0, 1e-9),
    );
    // Tue 08:00 non-toCity stop -> 0
    expect(
      RoutePlanner.perceivedCost(kmbNonToCityMid, departureTimeHk: tueMorning, holidays: holidaySet) -
          RoutePlanner.perceivedCost(kmbNonToCityFirst, departureTimeHk: tueMorning, holidays: holidaySet),
      closeTo(0.0, 1e-9),
    );
    // Tue 18:30 any listed stop -> +3 (both flags)
    expect(
      RoutePlanner.perceivedCost(kmbToCityMid, departureTimeHk: tueEvening, holidays: holidaySet) -
          RoutePlanner.perceivedCost(kmbFirst, departureTimeHk: tueEvening, holidays: holidaySet),
      closeTo(3.0, 1e-9),
    );
    expect(
      RoutePlanner.perceivedCost(kmbNonToCityMid, departureTimeHk: tueEvening, holidays: holidaySet) -
          RoutePlanner.perceivedCost(kmbNonToCityFirst, departureTimeHk: tueEvening, holidays: holidaySet),
      closeTo(3.0, 1e-9),
    );
    // Tue 12:00 -> 0; first-stop boarding -> 0; unlisted stop -> 0; holiday 08:00 -> 0
    expect(
      RoutePlanner.perceivedCost(kmbToCityMid, departureTimeHk: tueNoon, holidays: holidaySet) -
          RoutePlanner.perceivedCost(kmbFirst, departureTimeHk: tueNoon, holidays: holidaySet),
      closeTo(0.0, 1e-9),
    );
    expect(
      RoutePlanner.perceivedCost(kmbUnlistedMid, departureTimeHk: tueMorning, holidays: holidaySet) - baseMorning,
      closeTo(0.0, 1e-9),
    );
    expect(
      RoutePlanner.perceivedCost(kmbToCityMid, departureTimeHk: phWeekday, holidays: holidaySet) -
          RoutePlanner.perceivedCost(kmbFirst, departureTimeHk: phWeekday, holidays: holidaySet),
      closeTo(0.0, 1e-9),
    );
    // GMB unaffected by busy corridors (only GMB penalty +5 at peak)
    final gmbFirst = _buildOption(mode: TransportMode.gmb, boardStopSeq: 1, stopId: toCityStop);
    final gmbMidCorridor = _buildOption(mode: TransportMode.gmb, boardStopSeq: 2, stopId: toCityStop);
    expect(
      RoutePlanner.perceivedCost(gmbMidCorridor, departureTimeHk: tueMorning, holidays: holidaySet) -
          RoutePlanner.perceivedCost(gmbFirst, departureTimeHk: tueMorning, holidays: holidaySet),
      closeTo(5.0, 1e-9),
    );
  });

  test('kCatchBufferSec=45 snaps firstLegEtaMatch & recalculateRouteTimeline on walk+30s vs keeps walk+45s, and integer-only unchanged', () async {
    expect(kCatchBufferSec, 45);
    final refTime = DateTime(2026, 12, 8, 12, 0);

    RouteOption makeKmbWithEtas(List<EtaEntry> etas, {TransportMode mode = TransportMode.kmb}) {
      return RouteOption(
        id: 'eta-${mode.name}',
        title: 'Test',
        legs: [
          RouteLeg(
            mode: TransportMode.walk,
            routeNo: '步行',
            routeDisplay: '步行',
            fromName: 'O',
            toName: 'S1',
            stopsCount: 0,
            durationMin: 2,
            walkMin: 2,
            adultFare: 0.0,
            note: '',
          ),
          RouteLeg(
            mode: mode,
            routeNo: mode == TransportMode.mtr ? 'EAL' : '263',
            routeDisplay: mode.label,
            fromName: 'S1',
            toName: 'S2',
            stopsCount: 4,
            durationMin: 12,
            adultFare: 6.0,
            note: '',
            estimatedWaitMin: 5,
            etas: etas,
            boardStopSeq: 1,
          ),
        ],
        totalTimeMin: 14,
        originalAdultFare: 6.0,
        discountedAdultFare: 6.0,
      );
    }

    // ETA1 = walk(2m=120s)+30s = 150s -> snaps to ETA2 (6m, 370s)
    final snapOpt = makeKmbWithEtas(const [
      EtaEntry(minutes: 2, secondsToArrival: 150),
      EtaEntry(minutes: 6, secondsToArrival: 370),
    ]);
    final mSnap = snapOpt.firstLegEtaMatch();
    expect(mSnap, isNotNull);
    expect(mSnap!.matchedEtaMin, 6);
    expect(mSnap.waitMin, 4);

    final recalcSnap = RoutePlanner.recalculateRouteTimeline(
      snapOpt,
      useLiveEta: true,
      departureTimeHk: refTime,
    );
    expect(recalcSnap.legs[1].matchedEtaMin, 6);
    expect(recalcSnap.legs[1].liveWaitMin, 4);

    // ETA1 = walk(2m=120s)+45s = 165s -> keeps ETA1 (2m, 165s)
    final keepOpt = makeKmbWithEtas(const [
      EtaEntry(minutes: 2, secondsToArrival: 165),
      EtaEntry(minutes: 6, secondsToArrival: 370),
    ]);
    final mKeep = keepOpt.firstLegEtaMatch();
    expect(mKeep, isNotNull);
    expect(mKeep!.matchedEtaMin, 2);
    expect(mKeep.waitMin, 0);

    final recalcKeep = RoutePlanner.recalculateRouteTimeline(
      keepOpt,
      useLiveEta: true,
      departureTimeHk: refTime,
    );
    expect(recalcKeep.legs[1].matchedEtaMin, 2);
    expect(recalcKeep.legs[1].liveWaitMin, 0);

    // perceivedCost reflects the snapped liveWaitMin (4m vs 0m => diff = 4 * 1.5 = 6.0)
    expect(
      RoutePlanner.perceivedCost(recalcSnap, departureTimeHk: refTime, holidays: holidaySet) -
          RoutePlanner.perceivedCost(recalcKeep, departureTimeHk: refTime, holidays: holidaySet),
      closeTo(4 * RoutePlanner.kWaitWeightStandard, 1e-9),
    );

    // Integer-only operator (secondsToArrival == null): retains legacy m >= walkMin rule
    final mtrIntOnly = makeKmbWithEtas(
      const [EtaEntry(minutes: 2), EtaEntry(minutes: 6)],
      mode: TransportMode.mtr,
    );
    expect(mtrIntOnly.firstLegEtaMatch()!.matchedEtaMin, 2);

    // Transfer leg (tArriveStop = 10 min = 600s):
    // seconds present replaces +1m buffer: 645s (10m) kept, 630s snaps to 13m; integer-only still needs >=11
    RouteOption makeTransferOpt(List<EtaEntry> etas2) => RouteOption(
          id: 'xfer',
          title: 'Xfer',
          legs: [
            RouteLeg(
              mode: TransportMode.mtr,
              routeNo: 'EAL',
              routeDisplay: '東鐵',
              fromName: 'A',
              toName: 'B',
              stopsCount: 2,
              durationMin: 8,
              adultFare: 5.0,
              note: '',
              estimatedWaitMin: 2,
            ),
            RouteLeg(
              mode: TransportMode.walk,
              routeNo: '轉車',
              routeDisplay: '轉車',
              fromName: 'B',
              toName: 'C',
              stopsCount: 0,
              durationMin: 0,
              walkMin: 0,
              isTransferLeg: true,
              estimatedWaitMin: 4,
              adultFare: 0.0,
              note: '',
            ),
            RouteLeg(
              mode: TransportMode.kmb,
              routeNo: '272K',
              routeDisplay: '九巴 272K',
              fromName: 'C',
              toName: 'D',
              stopsCount: 3,
              durationMin: 6,
              adultFare: 4.0,
              note: '',
              etas: etas2,
              boardStopSeq: 1,
            ),
          ],
          totalTimeMin: 18,
          originalAdultFare: 9.0,
          discountedAdultFare: 9.0,
        );

    final xferKeep45 = RoutePlanner.recalculateRouteTimeline(
      makeTransferOpt(const [
        EtaEntry(minutes: 10, secondsToArrival: 645),
        EtaEntry(minutes: 13, secondsToArrival: 790),
      ]),
      useLiveEta: true,
      departureTimeHk: refTime,
    );
    expect(xferKeep45.legs[2].matchedEtaMin, 10);

    final xferSnap30 = RoutePlanner.recalculateRouteTimeline(
      makeTransferOpt(const [
        EtaEntry(minutes: 10, secondsToArrival: 630),
        EtaEntry(minutes: 13, secondsToArrival: 790),
      ]),
      useLiveEta: true,
      departureTimeHk: refTime,
    );
    expect(xferSnap30.legs[2].matchedEtaMin, 13);

    final xferIntOnly = RoutePlanner.recalculateRouteTimeline(
      makeTransferOpt(const [
        EtaEntry(minutes: 10),
        EtaEntry(minutes: 11),
      ]),
      useLiveEta: true,
      departureTimeHk: refTime,
    );
    expect(xferIntOnly.legs[2].matchedEtaMin, 11);

    // HkGovApi ISO etaStr parsing uses generated_timestamp to populate secondsToArrival
    HkGovApi.setHttpClientForTesting(MockClient((req) async {
      return http.Response(
        jsonEncode({
          'generated_timestamp': '2026-12-08T12:00:00+08:00',
          'data': [
            {
              'service_type': '1',
              'dir': 'O',
              'seq': 1,
              'eta': '2026-12-08T12:02:30+08:00',
              'rmk_tc': '',
            },
            {
              'service_type': '1',
              'dir': 'O',
              'seq': 1,
              'eta': '2026-12-08T12:05:45+08:00',
              'rmk_tc': '',
            },
          ],
        }),
        200,
      );
    }));
    try {
      final fetched = await HkGovApi.fetchKmbRouteStopEta(
        stopId: 'TEST_STOP_45S',
        route: '263',
        serviceType: '1',
        bound: 'O',
        stopSeq: 1,
        forceRefresh: true,
      );
      expect(fetched.length, 2);
      expect(fetched[0].minutes, 2);
      expect(fetched[0].secondsToArrival, 150);
      expect(fetched[1].minutes, 5);
      expect(fetched[1].secondsToArrival, 345);
    } finally {
      HkGovApi.setHttpClientForTesting(null);
    }
  });
}
