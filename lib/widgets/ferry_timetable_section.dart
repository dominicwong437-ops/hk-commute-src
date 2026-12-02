import 'package:flutter/material.dart';
import '../models/transit_models.dart';
import '../services/ferry_fare_service.dart';
import '../theme/app_tokens.dart';

/// Displays per-vessel-type ferry departure times and headways from
/// [FerryFareService] so ordinary and fast ferries are never merged into one
/// timetable line, while same-sailing seat classes (`普通位／豪華位同船`) stay
/// together on the ordinary ferry line.
class FerryTimetableSection extends StatelessWidget {
  final DbRoute route;
  final DateTime nowHk;
  final Set<String> holidays;

  const FerryTimetableSection({
    super.key,
    required this.route,
    required this.nowHk,
    required this.holidays,
  });

  static String _fmtMin(int min) {
    final m = ((min % 1440) + 1440) % 1440;
    final hh = (m ~/ 60).toString().padLeft(2, '0');
    final mm = (m % 60).toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    if (!FerryFareService.instance.isLoaded) {
      return const SizedBox.shrink();
    }
    final groups = FerryFareService.instance.vesselScheduleGroups(
      opCode: route.opCode,
      routeNo: route.routeNo,
      bound: route.bound,
      hkTime: nowHk,
      holidays: holidays,
    );
    if (groups.isEmpty) {
      return const SizedBox.shrink();
    }

    final t = AppTokens.of(context);
    final distinctMasks = groups.map((g) => g.combinedDayMask).toSet();
    final showPerGroupDayNote = distinctMasks.length > 1;

    return Container(
      key: const ValueKey('ferry_timetable_section'),
      width: double.infinity,
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(bottom: BorderSide(color: t.border, width: 1)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < groups.length; i++) ...[
            if (i > 0) Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Divider(height: 1, thickness: 1, color: t.divider),
            ),
            _VesselScheduleRow(
              group: groups[i],
              showDayNote: showPerGroupDayNote,
              tokens: t,
              fmtMin: _fmtMin,
            ),
          ],
        ],
      ),
    );
  }
}

class _VesselScheduleRow extends StatelessWidget {
  final FerryVesselScheduleGroup group;
  final bool showDayNote;
  final AppPaletteTokens tokens;
  final String Function(int) fmtMin;

  const _VesselScheduleRow({
    required this.group,
    required this.showDayNote,
    required this.tokens,
    required this.fmtMin,
  });

  @override
  Widget build(BuildContext context) {
    final g = group;
    final afterDeps = g.upcomingDepartures.skip(1).take(3).toList();
    final statusParts = <String>[
      if (!g.operatesToday)
        '今日無服務'
      else ...[
        if (g.nextDepartureMin != null) ...[
          '下一班 ${fmtMin(g.nextDepartureMin!)}',
          if (afterDeps.isNotEmpty)
            '之後 ${afterDeps.map(fmtMin).join('、')}',
        ] else
          '今日已無班次',
        if (g.headwayDisplay != null)
          g.headwayDisplay!
        else if (g.headwayMin != null && g.upcomingDepartures.isEmpty)
          '約 ${g.headwayMin} 分鐘一班',
      ],
    ];
    final dayLabel = showDayNote
        ? (DbRoute.formatDayMask(g.combinedDayMask, omitDaily: false))
        : g.dayNote;

    return Column(
      key: ValueKey('ferry_timetable_group_${g.vesselClass}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: tokens.segmentBg,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: tokens.border, width: 1),
              ),
              child: Text(
                g.boatTypeLabel,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: tokens.ink,
                ),
              ),
            ),
            if (g.seatClassSummary != null)
              Text(
                g.seatClassSummary!,
                style: TextStyle(
                  fontSize: 12,
                  color: tokens.muted,
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          statusParts.join(' · '),
          key: ValueKey('ferry_timetable_status_${g.vesselClass}'),
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: g.operatesToday ? tokens.ink : tokens.muted,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        if (showDayNote && dayLabel != null && dayLabel.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            dayLabel,
            key: ValueKey('ferry_timetable_day_note_${g.vesselClass}'),
            style: TextStyle(
              fontSize: 12,
              color: tokens.muted,
            ),
          ),
        ],
      ],
    );
  }
}
