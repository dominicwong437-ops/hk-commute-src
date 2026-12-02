import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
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

  test('busy_corridors.json penalizes KMB/CTB mid-route peak (+3), off-peak/first/non-corridor/holiday (+0), GMB unaffected', () {
    const corridorStop = '001475'; // 海底隧道巴士轉乘站
    const tmlStop = '003358'; // 屯門公路巴士轉乘站
    const otherStop = 'NON_CORRIDOR_STOP';
    final tuePeak = DateTime(2026, 12, 8, 8, 0);
    final tueOffPeak = DateTime(2026, 12, 8, 12, 0);
    final phWeekday = DateTime(2026, 12, 1, 8, 0);

    // Direct ZoneService checks
    expect(ZoneService.instance.busyCorridorPenaltyFor(corridorStop, 0, tuePeak, holidays: holidaySet), 3.0);
    expect(ZoneService.instance.busyCorridorPenaltyFor(tmlStop, 5, tuePeak, holidays: holidaySet), 3.0);
    expect(ZoneService.instance.busyCorridorPenaltyFor(corridorStop, 0, tueOffPeak, holidays: holidaySet), 0.0);
    expect(ZoneService.instance.busyCorridorPenaltyFor(corridorStop, 0, phWeekday, holidays: holidaySet), 0.0);
    expect(ZoneService.instance.busyCorridorPenaltyFor(corridorStop, 4, tuePeak, holidays: holidaySet), 0.0);

    final kmbFirst = _buildOption(mode: TransportMode.kmb, boardStopSeq: 1, stopId: corridorStop);
    final kmbMidCorridor = _buildOption(mode: TransportMode.kmb, boardStopSeq: 3, stopId: corridorStop);
    final kmbMidOther = _buildOption(mode: TransportMode.kmb, boardStopSeq: 3, stopId: otherStop);
    final ctbJointMid = _buildOption(mode: TransportMode.kmbCtb, boardStopSeq: 2, stopId: corridorStop);
    final ctbFirst = _buildOption(mode: TransportMode.kmbCtb, boardStopSeq: 1, stopId: corridorStop);

    final baseKmb = RoutePlanner.perceivedCost(kmbFirst, departureTimeHk: tuePeak, holidays: holidaySet);
    // Peak weekday mid-route corridor -> +3
    expect(
      RoutePlanner.perceivedCost(kmbMidCorridor, departureTimeHk: tuePeak, holidays: holidaySet) - baseKmb,
      closeTo(3.0, 1e-9),
    );
    expect(
      RoutePlanner.perceivedCost(ctbJointMid, departureTimeHk: tuePeak, holidays: holidaySet) -
          RoutePlanner.perceivedCost(ctbFirst, departureTimeHk: tuePeak, holidays: holidaySet),
      closeTo(3.0, 1e-9),
    );
    // Non-corridor stop -> +0
    expect(
      RoutePlanner.perceivedCost(kmbMidOther, departureTimeHk: tuePeak, holidays: holidaySet) - baseKmb,
      closeTo(0.0, 1e-9),
    );
    // Off-peak -> +0
    expect(
      RoutePlanner.perceivedCost(kmbMidCorridor, departureTimeHk: tueOffPeak, holidays: holidaySet) -
          RoutePlanner.perceivedCost(kmbFirst, departureTimeHk: tueOffPeak, holidays: holidaySet),
      closeTo(0.0, 1e-9),
    );
    // Holiday weekday 08:00 -> +0
    expect(
      RoutePlanner.perceivedCost(kmbMidCorridor, departureTimeHk: phWeekday, holidays: holidaySet) -
          RoutePlanner.perceivedCost(kmbFirst, departureTimeHk: phWeekday, holidays: holidaySet),
      closeTo(0.0, 1e-9),
    );
    // GMB at a corridor stopId does NOT stack with busy_corridors (only GMB penalty +5)
    final gmbFirst = _buildOption(mode: TransportMode.gmb, boardStopSeq: 1, stopId: corridorStop);
    final gmbMidCorridor = _buildOption(mode: TransportMode.gmb, boardStopSeq: 2, stopId: corridorStop);
    expect(
      RoutePlanner.perceivedCost(gmbMidCorridor, departureTimeHk: tuePeak, holidays: holidaySet) -
          RoutePlanner.perceivedCost(gmbFirst, departureTimeHk: tuePeak, holidays: holidaySet),
      closeTo(5.0, 1e-9),
    );
  });
}
