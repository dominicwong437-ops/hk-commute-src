import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../controllers/planner_controller.dart';
import '../l10n/app_strings.dart';
import '../models/transit_models.dart';
import '../services/fare_calculator.dart';
import '../services/ferry_fare_service.dart';
import '../services/route_label.dart';
import '../services/transit_database.dart';
import '../theme/app_tokens.dart';
import 'route_leg_timeline.dart';

/// Empty-results notice rendered when a planner search yields no visible routes.
class PlannerEmptyStateNotice extends StatelessWidget {
  final String message;

  const PlannerEmptyStateNotice({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 16),
      child: Center(
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            color: tokens.muted,
            height: 1.5,
          ),
        ),
      ),
    );
  }
}

/// 4-segment sort control matching Main.dc.html (最快 / 最平 / 少步行 / 少轉車).
class RouteSortBar extends StatelessWidget {
  final String selectedSort;
  final ValueChanged<String> onSelected;

  const RouteSortBar({
    super.key,
    required this.selectedSort,
    required this.onSelected,
  });

  static const _items = [
    (value: 'fastest', label: '最快'),
    (value: 'cheapest', label: '最平'),
    (value: 'less_walk', label: '少步行'),
    (value: 'transfers', label: '少轉車'),
  ];

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    return Semantics(
      label: '排序',
      container: true,
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: tokens.segmentBg,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            for (var i = 0; i < _items.length; i++) ...[
              if (i > 0) const SizedBox(width: 3),
              Expanded(
                child: _buildSegment(
                  tokens: tokens,
                  value: _items[i].value,
                  label: _items[i].label,
                  selected: selectedSort == _items[i].value,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSegment({
    required AppPaletteTokens tokens,
    required String value,
    required String label,
    required bool selected,
  }) {
    return Semantics(
      label: label,
      selected: selected,
      button: true,
      child: Material(
        color: selected ? tokens.surface : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: selected
              ? BorderSide(color: tokens.border, width: 1)
              : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => onSelected(value),
          child: Container(
            height: 38,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? tokens.ink : tokens.muted,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Equal-width ferry vessel class selector button (min height 52, radius 10).
class FerryClassButton extends StatelessWidget {
  final String label;
  final String meta;
  final bool selected;
  final VoidCallback onTap;

  const FerryClassButton({
    super.key,
    required this.label,
    required this.meta,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final fg = selected ? OperatorColors.onFerry : tokens.ink;
    final metaFg = selected ? OperatorColors.onFerry : tokens.muted;

    return Semantics(
      label: '$label $meta',
      selected: selected,
      button: true,
      child: Material(
        color: selected ? OperatorColors.ferry : tokens.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: selected ? OperatorColors.ferry : tokens.border,
            width: selected ? 2 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.25,
                      fontWeight: FontWeight.w700,
                      color: fg,
                    ),
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.25,
                        fontWeight: FontWeight.w500,
                        color: metaFg,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class RouteOptionCard extends StatelessWidget {
  final RouteOption route;
  final PlannerController controller;
  final bool isCheapest;
  final bool isFastest;
  final bool isPrimary;
  final VoidCallback onRefreshLiveEta;
  final void Function(TransitPlace place, bool isOrigin) onPickPlaceForPlanner;

  const RouteOptionCard({
    super.key,
    required this.route,
    required this.controller,
    required this.isCheapest,
    required this.isFastest,
    this.isPrimary = false,
    required this.onRefreshLiveEta,
    required this.onPickPlaceForPlanner,
  });

  static String ferryClassLabel(String c) => RouteLabel.ferryClassLabel(c);

  static Color _legFillColor(RouteLeg leg) {
    switch (leg.mode) {
      case TransportMode.mtr:
        return AppTokens.mtrLineColor(leg.mtrLine ?? leg.routeNo);
      case TransportMode.lrt:
        return AppTokens.mtrLineColor('LRT');
      case TransportMode.kmb:
      case TransportMode.kmbCtb:
        return OperatorColors.kmb;
      case TransportMode.ctb:
        return OperatorColors.ctb;
      case TransportMode.nlb:
        return OperatorColors.nlb;
      case TransportMode.lwb:
        return OperatorColors.lwb;
      case TransportMode.mtrBus:
        return OperatorColors.mtrBrand;
      case TransportMode.gmb:
        return OperatorColors.gmb;
      case TransportMode.tram:
        return OperatorColors.tram;
      case TransportMode.ferry:
      case TransportMode.starFerry:
        return OperatorColors.ferry;
      case TransportMode.walk:
        return Colors.transparent;
    }
  }

  static Color _legOnColor(RouteLeg leg) {
    switch (leg.mode) {
      case TransportMode.mtr:
        return AppTokens.mtrLineOnColor(leg.mtrLine ?? leg.routeNo);
      case TransportMode.lrt:
        return AppTokens.mtrLineOnColor('LRT');
      case TransportMode.kmb:
      case TransportMode.kmbCtb:
        return OperatorColors.onKmb;
      case TransportMode.ctb:
        return OperatorColors.onCtb;
      case TransportMode.nlb:
        return OperatorColors.onNlb;
      case TransportMode.lwb:
        return OperatorColors.onLwb;
      case TransportMode.mtrBus:
        return OperatorColors.onMtrBrand;
      case TransportMode.gmb:
        return OperatorColors.onGmb;
      case TransportMode.tram:
        return OperatorColors.onTram;
      case TransportMode.ferry:
      case TransportMode.starFerry:
        return OperatorColors.onFerry;
      case TransportMode.walk:
        return AppTokens.light.muted;
    }
  }

  static String _shortMtrName(RouteLeg leg) {
    final disp = leg.routeDisplay.trim();
    if ((disp.endsWith('線') || disp.endsWith('綫')) && disp.length > 2) {
      return disp.substring(0, disp.length - 1);
    }
    return disp.isNotEmpty ? disp : leg.routeNo;
  }

  static String shortFerryLineName(RouteLeg leg) =>
      RouteLegTimeline.shortFerryLineName(leg);

  int _legMinutesForStrip(RouteLeg leg, DateTime depTime) {
    if (leg.mode == TransportMode.walk) {
      return leg.walkMin ?? leg.durationMin;
    }
    if (leg.mode == TransportMode.ferry ||
        leg.mode == TransportMode.starFerry) {
      final opCode = leg.mode == TransportMode.starFerry ? 9 : 10;
      final selectedClass = controller.ferryClassForLeg(route.id, leg);
      final jm = FerryFareService.instance.resolveJourneyMin(
        opCode: opCode,
        routeNo: leg.routeNo,
        bound: leg.bound ?? 'O',
        hkTime: depTime,
        holidays: TransitDatabase.instance.holidays,
        className: selectedClass,
      );
      if (jm != null) return jm;
    }
    return leg.rideMin ?? leg.durationMin;
  }

  int? _tightTransferMinutes(FirstLegEtaMatch? firstLegMatch) {
    for (var i = 0; i < route.legs.length; i++) {
      final l = route.legs[i];
      if (l.isTightConnection) {
        if (l.liveWaitMin != null && l.liveWaitMin! > 0) {
          return l.liveWaitMin;
        }
        if (i > 0 && route.legs[i - 1].isTransferLeg) {
          final d = route.legs[i - 1].durationMin;
          if (d > 0) return d;
        }
        return l.liveWaitMin ?? l.estimatedWaitMin ?? 2;
      }
    }
    if (firstLegMatch != null && firstLegMatch.isTight) {
      return firstLegMatch.waitMin;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final expanded = controller.expandedIds.contains(route.id);
    final fare = controller.fareFor(route);
    final origFare = controller.origFareFor(route);
    final totalDiscount = (origFare - fare).clamp(0.0, 999.0);
    final transitLegs =
        route.legs.where((l) => l.mode != TransportMode.walk).toList();
    final depTime = controller.effectiveDepartureHk();
    final isCustomDep = controller.customDepartureHk != null;
    final firstLegMatch = !isCustomDep ? route.firstLegEtaMatch() : null;
    int walkBeforeFirstTransit = 0;
    for (final l in route.legs) {
      if (l.mode == TransportMode.walk) {
        walkBeforeFirstTransit += l.walkMin ?? l.durationMin;
      } else {
        break;
      }
    }
    final catchableFirstEtas = (!isCustomDep && transitLegs.isNotEmpty)
        ? transitLegs.first.etas
            .where((e) => e.minutes >= walkBeforeFirstTransit)
            .toList()
        : const <EtaEntry>[];
    final firstEta =
        catchableFirstEtas.isNotEmpty ? catchableFirstEtas.first : null;
    final effectiveMin = controller.effectiveTimeMin(route);
    final arrivalStr =
        PlannerController.formatArrivalTime(depTime, effectiveMin);
    final isLoadingEta = controller.loadingEtaRouteIds.contains(route.id);
    final farePending = FareCalculator.isFarePendingConfirmation(
      route,
      controller.passengerType,
      paymentMethod: controller.paymentMethod,
    );
    final tightMin = _tightTransferMinutes(firstLegMatch);
    final ferryLegs = route.legs
        .where((l) =>
            l.mode == TransportMode.ferry || l.mode == TransportMode.starFerry)
        .toList();
    final hasFerry = ferryLegs.isNotEmpty;
    final fareText = FareCalculator.formatOptionFareLabel(
      route,
      controller.passengerType,
      paymentMethod: controller.paymentMethod,
      departureTimeHk: depTime,
      ferryClassForLeg: (leg) => controller.ferryClassForLeg(route.id, leg),
    );
    final hasDiscount =
        !farePending && !route.hasUnknownFare && origFare > fare + 0.05;

    final borderColor = expanded
        ? tokens.brand
        : (isPrimary ? tokens.ink : tokens.border);
    final borderWidth = (expanded || isPrimary) ? 2.0 : 1.0;

    return Container(
      key: ValueKey(route.id),
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor, width: borderWidth),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (tightMin != null)
            Container(
              width: double.infinity,
              color: tokens.warnBg,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 16,
                    color: tokens.warnInk,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      tightMin > 0
                          ? '轉車時間緊迫 · 只有 $tightMin 分鐘'
                          : '轉車時間緊迫',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: tokens.warnInk,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          InkWell(
            onTap: () => controller.toggleExpanded(route.id),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                14,
                tightMin != null ? 12 : 14,
                14,
                expanded ? 8 : 12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Top row: duration + tag (left) | arrival + fare (right)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: Wrap(
                          crossAxisAlignment: WrapCrossAlignment.end,
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: '$effectiveMin',
                                    style: TextStyle(
                                      fontSize: isPrimary ? 40 : 32,
                                      fontWeight: FontWeight.w900,
                                      height: 0.9,
                                      letterSpacing: -1.0,
                                      color: tokens.ink,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                  TextSpan(
                                    text: ' 分鐘',
                                    style: TextStyle(
                                      fontSize: isPrimary ? 15 : 14,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.ink,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (isFastest)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 3),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tokens.ink,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    '最快',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: isDark
                                          ? tokens.canvas
                                          : tokens.surface,
                                    ),
                                  ),
                                ),
                              ),
                            if (isCheapest)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 3),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.transparent,
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(
                                      color: tokens.ink,
                                      width: 1,
                                    ),
                                  ),
                                  child: Text(
                                    '最平',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.ink,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '$arrivalStr 到',
                            style: TextStyle(
                              fontSize: isPrimary ? 20 : 18,
                              fontWeight: FontWeight.w700,
                              height: 1.1,
                              color: tokens.ink,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                            ),
                          ),
                          const SizedBox(height: 2),
                          if (hasDiscount)
                            Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: '\$${origFare.toStringAsFixed(1)} ',
                                    style: TextStyle(
                                      fontSize: 14,
                                      color: tokens.muted,
                                      decoration: TextDecoration.lineThrough,
                                      decorationColor: tokens.muted,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                  TextSpan(
                                    text: '$fareText 轉乘優惠',
                                    style: TextStyle(
                                      fontSize: 14,
                                      color: tokens.muted,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              textAlign: TextAlign.end,
                            )
                          else
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (route.hasSectionFare) ...[
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      border: Border.all(
                                        color: tokens.border,
                                        width: 1,
                                      ),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      '分段',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: tokens.muted,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Text(
                                  fareText,
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: tokens.muted,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures()
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          if (transitLegs.any((l) {
                            if (l.usesHolidayFare) return true;
                            if (l.routeIdx != null &&
                                TransitDatabase.instance.isLoaded &&
                                l.routeIdx! >= 0 &&
                                l.routeIdx! < TransitDatabase.instance.routes.length) {
                              return TransitDatabase.instance.routes[l.routeIdx!]
                                  .usesHolidayFareAt(
                                depTime,
                                TransitDatabase.instance.holidays,
                              );
                            }
                            return false;
                          }))
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                '星期日及公眾假期車費',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.brand,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // Proportional leg strip
                  _buildProportionalLegStrip(context, tokens, depTime),

                  // Ferry multi-class selector + info footer
                  if (hasFerry) ...[
                    const SizedBox(height: 12),
                    _buildFerrySection(context, tokens, ferryLegs.first, depTime),
                  ] else ...[
                    const SizedBox(height: 12),
                    _buildBottomStatusRow(
                      tokens: tokens,
                      transitLegs: transitLegs,
                      firstEta: firstEta,
                      walkBeforeFirstTransit: walkBeforeFirstTransit,
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Divider(height: 10, color: tokens.divider),
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.segmentBg,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.schedule,
                          size: 14,
                          color: tokens.brand,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '${PlannerController.formatTimeHHmm(depTime)} 出發 → 預計 $arrivalStr 到達',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: tokens.ink,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!isCustomDep && transitLegs.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: OutlinedButton.icon(
                          onPressed: isLoadingEta ? null : onRefreshLiveEta,
                          icon: isLoadingEta
                              ? const SizedBox(
                                  width: 13,
                                  height: 13,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.access_time, size: 14),
                          label: Text(
                            isLoadingEta
                                ? '查詢到站時間中...'
                                : (controller.etaErrorRouteIds
                                        .contains(route.id)
                                    ? AppStrings.etaUnavailable
                                    : '更新即時班次'),
                            style: const TextStyle(fontSize: 12),
                          ),
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      ),
                    ),
                  RouteLegTimeline(
                    route: route,
                    passengerType: controller.passengerType,
                    paymentMethod: controller.paymentMethod,
                    depTime: depTime,
                    isCustomDeparture: isCustomDep,
                    etaChecked:
                        controller.etaCheckedRouteIds.contains(route.id),
                    totalDiscount: totalDiscount,
                    walkBeforeFirstTransit: walkBeforeFirstTransit,
                    firstLegMatch: firstLegMatch,
                    userGpsLocation: controller.userGpsLocation,
                    onPickPlaceForPlanner: onPickPlaceForPlanner,
                    ferryClassForLeg: (leg) =>
                        controller.ferryClassForLeg(route.id, leg),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Allocates pixel widths across segments with transit >= 44px and walk >= 16px,
  /// taking deficit space from walk segments first so total == [usableWidth].
  static List<double> allocateLegStripWidths(
    List<({bool isWalk, int flex})> segs,
    double usableWidth,
  ) {
    if (segs.isEmpty || usableWidth <= 0) {
      return List<double>.filled(segs.length, 0);
    }
    const minTransit = 44.0;
    const minWalk = 16.0;
    final mins = [
      for (final s in segs) s.isWalk ? minWalk : minTransit,
    ];
    final sumMins = mins.fold(0.0, (a, b) => a + b);
    if (sumMins >= usableWidth) {
      final scale = usableWidth / sumMins;
      return [for (final m in mins) m * scale];
    }

    final totalFlex = segs.fold(0, (a, s) => a + s.flex);
    final widths = [
      for (var i = 0; i < segs.length; i++)
        math.max(mins[i], usableWidth * segs[i].flex / totalFlex),
    ];

    void shave({required bool walkOnly}) {
      var excess = widths.fold(0.0, (a, b) => a + b) - usableWidth;
      if (excess <= 0.001) return;
      var slack = 0.0;
      for (var i = 0; i < segs.length; i++) {
        if (segs[i].isWalk != walkOnly) continue;
        slack += math.max(0.0, widths[i] - mins[i]);
      }
      if (slack <= 0.001) return;
      final take = math.min(excess, slack);
      for (var i = 0; i < segs.length; i++) {
        if (segs[i].isWalk != walkOnly) continue;
        final s = math.max(0.0, widths[i] - mins[i]);
        if (s > 0) widths[i] -= take * (s / slack);
      }
    }

    // Take space from walk segments first, then transit segments if needed.
    shave(walkOnly: true);
    shave(walkOnly: false);
    return widths;
  }

  Widget _buildProportionalLegStrip(
    BuildContext context,
    AppPaletteTokens tokens,
    DateTime depTime,
  ) {
    final legs = route.legs;
    final summaryParts = <String>[];
    final segData = <({RouteLeg leg, int minutes, int flex})>[];
    for (final leg in legs) {
      final mins = math.max(1, _legMinutesForStrip(leg, depTime));
      final flex = math.max(2, mins);
      segData.add((leg: leg, minutes: mins, flex: flex));
      if (leg.mode == TransportMode.walk) {
        final kind = leg.isTransferLeg ? '轉線' : '步行';
        summaryParts.add('$kind$mins分鐘');
      } else if (leg.mode == TransportMode.mtr) {
        summaryParts.add('${leg.routeDisplay}$mins分鐘');
      } else if (leg.mode == TransportMode.ferry ||
          leg.mode == TransportMode.starFerry) {
        summaryParts.add('${shortFerryLineName(leg)}$mins分鐘');
      } else {
        summaryParts.add('${leg.mode.label}${leg.routeNo}共$mins分鐘');
      }
    }

    final isSingleDirectTransit =
        legs.where((l) => l.mode != TransportMode.walk).length == 1;
    final textScaler = MediaQuery.textScalerOf(context);
    final defaultStyle = DefaultTextStyle.of(context).style;

    double measureSpan(TextSpan span) {
      final tp = TextPainter(
        text: span,
        maxLines: 1,
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
      )..layout();
      return tp.width;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final totalGap = segData.length > 1 ? 2.0 * (segData.length - 1) : 0.0;
        final usable = math.max(0.0, constraints.maxWidth - totalGap);
        final widths = allocateLegStripWidths(
          [
            for (final s in segData)
              (isWalk: s.leg.mode == TransportMode.walk, flex: s.flex),
          ],
          usable,
        );

        final overflowLabels = <({Color color, String label})>[];
        final children = <Widget>[];

        for (var i = 0; i < segData.length; i++) {
          if (i > 0) children.add(const SizedBox(width: 2));
          final seg = segData[i];
          final w = widths[i];
          final widget = _buildLegSegment(
            tokens: tokens,
            leg: seg.leg,
            minutes: seg.minutes,
            isDirectSingle: isSingleDirectTransit,
            segWidth: w,
            defaultStyle: defaultStyle,
            measureSpan: measureSpan,
            onOverflowLabel: (color, label) =>
                overflowLabels.add((color: color, label: label)),
          );
          children.add(SizedBox(width: w, child: widget));
        }

        return Semantics(
          label: '行程比例：${summaryParts.join('、')}',
          image: true,
          excludeSemantics: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  height: 26,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: children,
                  ),
                ),
              ),
              if (overflowLabels.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  children: [
                    for (final item in overflowLabels)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: item.color,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            item.label,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: tokens.ink,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildLegSegment({
    required AppPaletteTokens tokens,
    required RouteLeg leg,
    required int minutes,
    required bool isDirectSingle,
    required double segWidth,
    required TextStyle defaultStyle,
    required double Function(TextSpan) measureSpan,
    required void Function(Color color, String label) onOverflowLabel,
  }) {
    if (leg.mode == TransportMode.walk) {
      return Center(
        child: Icon(
          Icons.directions_walk,
          size: 14,
          color: tokens.muted,
        ),
      );
    }

    final bg = _legFillColor(leg);
    final fg = _legOnColor(leg);

    final bool isMtrOrFerry = leg.mode == TransportMode.mtr ||
        leg.mode == TransportMode.ferry ||
        leg.mode == TransportMode.starFerry;
    final primaryStyle = defaultStyle.copyWith(
      fontSize: isMtrOrFerry ? 12 : 13,
      fontWeight: isMtrOrFerry ? FontWeight.w700 : FontWeight.w900,
      color: fg,
      height: 1.0,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final subStyle = defaultStyle.copyWith(
      fontSize: 12,
      fontWeight: FontWeight.w500,
      color: fg,
      height: 1.0,
    );

    String primaryText;
    String? richSuffix;
    String? shortFallback;
    String belowLabel;

    if (leg.mode == TransportMode.mtr) {
      primaryText = leg.routeDisplay.isNotEmpty ? leg.routeDisplay : leg.routeNo;
      final shortened = _shortMtrName(leg);
      if (shortened != primaryText) shortFallback = shortened;
      belowLabel = primaryText;
    } else if (leg.mode == TransportMode.ferry ||
        leg.mode == TransportMode.starFerry) {
      DbRoute? dbRoute;
      if (leg.routeIdx != null &&
          TransitDatabase.instance.isLoaded &&
          leg.routeIdx! >= 0 &&
          leg.routeIdx! < TransitDatabase.instance.routes.length) {
        dbRoute = TransitDatabase.instance.routes[leg.routeIdx!];
      }
      final badge = RouteLabel.badgeSpecForLeg(leg, dbRoute: dbRoute);
      final boatType = RouteLabel.boatTypeLabelForLeg(
        leg,
        dbRoute: dbRoute,
        ferryClass: controller.ferryClassForLeg(route.id, leg),
      );
      primaryText = badge.text;
      if (badge.operatorLabel != badge.text) {
        shortFallback = badge.operatorLabel;
      }
      belowLabel = boatType != null && boatType != badge.text
          ? '${badge.text} · $boatType'
          : badge.text;
    } else {
      final numLabel =
          (leg.mode == TransportMode.tram && leg.routeNo.contains('-'))
              ? '電車'
              : leg.routeNo;
      primaryText = numLabel;
      belowLabel = numLabel == '電車' ? '電車' : '${leg.mode.label} $numLabel';
      if (isDirectSingle) {
        richSuffix = ' ${leg.mode.label} · 直達';
      }
    }

    final avail = segWidth - 10;
    Widget inner = const SizedBox.shrink();
    var fitted = false;

    if (avail > 4) {
      if (richSuffix != null) {
        final fullSpan = TextSpan(
          children: [
            TextSpan(text: primaryText, style: primaryStyle),
            TextSpan(text: richSuffix, style: subStyle),
          ],
        );
        if (measureSpan(fullSpan) <= avail) {
          inner = Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 8, right: 2),
              child: Text.rich(fullSpan, maxLines: 1, softWrap: false),
            ),
          );
          fitted = true;
        }
      }

      if (!fitted) {
        final primarySpan = TextSpan(text: primaryText, style: primaryStyle);
        if (measureSpan(primarySpan) <= avail) {
          inner = Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 8, right: 2),
              child: Text(
                primaryText,
                maxLines: 1,
                softWrap: false,
                style: primaryStyle,
              ),
            ),
          );
          fitted = true;
        }
      }

      if (!fitted && shortFallback != null) {
        final shortSpan = TextSpan(text: shortFallback, style: primaryStyle);
        if (measureSpan(shortSpan) <= segWidth - 4) {
          inner = Center(
            child: Text(
              shortFallback,
              maxLines: 1,
              softWrap: false,
              style: primaryStyle,
            ),
          );
          fitted = true;
        }
      }
    }

    if (!fitted) {
      onOverflowLabel(bg, belowLabel);
    }

    return Container(
      color: bg,
      child: inner,
    );
  }

  Widget _buildBottomStatusRow({
    required AppPaletteTokens tokens,
    required List<RouteLeg> transitLegs,
    required EtaEntry? firstEta,
    required int walkBeforeFirstTransit,
  }) {
    final transferText =
        route.transfers == 0 ? '直達' : '轉 ${route.transfers} 次';

    Widget leftContent;
    if (transitLegs.isEmpty) {
      leftContent = Text(
        '經街道／行人天橋步行直達',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 14, color: tokens.muted),
      );
    } else {
      final first = transitLegs.first;
      final lineLabel = first.mode == TransportMode.mtr
          ? first.routeDisplay
          : first.routeNo;
      final cleanStop = first.fromName
          .replaceAll(RegExp(r'\s*[（(][東西南北]行方向[）)]'), '')
          .trim();

      if (firstEta != null) {
        final etaLabel = firstEta.minutes <= 0
            ? '即將到站'
            : '${firstEta.minutes} 分鐘後';
        final contextSuffix = walkBeforeFirstTransit > 0 &&
                first.mode == TransportMode.mtr
            ? '開出 · 步行 $walkBeforeFirstTransit 分到 $cleanStop'
            : ' · ${cleanStop}上車';
        leftContent = Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: '$lineLabel $etaLabel',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: tokens.ink,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              TextSpan(
                text: contextSuffix,
                style: TextStyle(
                  fontSize: 14,
                  color: tokens.muted,
                ),
              ),
            ],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        );
      } else {
        leftContent = Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: cleanStop.isNotEmpty ? cleanStop : lineLabel,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: tokens.ink,
                ),
              ),
              TextSpan(
                text: walkBeforeFirstTransit > 0
                    ? '上車 · 步行 $walkBeforeFirstTransit 分鐘'
                    : '上車',
                style: TextStyle(
                  fontSize: 14,
                  color: tokens.muted,
                ),
              ),
            ],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        );
      }
    }

    return Container(
      padding: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: tokens.divider, width: 1)),
      ),
      child: Row(
        children: [
          if (transitLegs.isNotEmpty) ...[
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: firstEta != null ? tokens.positive : tokens.borderStrong,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(child: leftContent),
          const SizedBox(width: 8),
          Text(
            transferText,
            style: TextStyle(
              fontSize: 13,
              color: tokens.muted,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFerrySection(
    BuildContext context,
    AppPaletteTokens tokens,
    RouteLeg fLeg,
    DateTime depTime,
  ) {
    final opCode = fLeg.mode == TransportMode.starFerry ? 9 : 10;
    final classes = controller.availableFerryClassesForLeg(fLeg);
    final selectedClass = controller.ferryClassForLeg(route.id, fLeg);
    final holidays = TransitDatabase.instance.holidays;
    final dayType = FerryFareService.instance.resolvedDayType(
      opCode: opCode,
      routeNo: fLeg.routeNo,
      bound: fLeg.bound ?? 'O',
      hkTime: depTime,
      holidays: holidays,
      className: selectedClass,
    );
    final dayLabel = FerryFareService.dayTypeLabel(dayType);
    final tt = controller.ferryTimetableForLeg(
      route,
      fLeg,
      className: selectedClass,
    );

    String metaForClass(String c) {
      final jm = FerryFareService.instance.resolveJourneyMin(
        opCode: opCode,
        routeNo: fLeg.routeNo,
        bound: fLeg.bound ?? 'O',
        hkTime: depTime,
        holidays: holidays,
        className: c,
      );
      final cf = FerryFareService.instance.resolveFare(
        opCode: opCode,
        routeNo: fLeg.routeNo,
        bound: fLeg.bound ?? 'O',
        hkTime: depTime,
        holidays: holidays,
        passengerType: controller.passengerType,
        className: c,
      );
      final parts = <String>[];
      if (jm != null) parts.add('$jm 分');
      if (cf != null) parts.add('\$${cf.toStringAsFixed(1)}');
      return parts.join(' · ');
    }

    String? boatScheduleLine;
    if (tt != null) {
      DbRoute? dbRoute;
      if (fLeg.routeIdx != null &&
          TransitDatabase.instance.isLoaded &&
          fLeg.routeIdx! >= 0 &&
          fLeg.routeIdx! < TransitDatabase.instance.routes.length) {
        dbRoute = TransitDatabase.instance.routes[fLeg.routeIdx!];
      }
      final unifiedBoatType = RouteLabel.boatTypeLabelForLeg(
            fLeg,
            dbRoute: dbRoute,
            ferryClass: selectedClass,
          ) ??
          tt.boatType;
      final vesselText = (selectedClass == 'Ordinary' ||
                  selectedClass == 'Deluxe') &&
              tt.sharesOrdinaryVessel
          ? RouteLabel.ordinaryVesselSummary(isDeluxe: selectedClass == 'Deluxe')
          : unifiedBoatType;
      final depText = tt.nextDepartureMin != null
          ? '下一班 ${PlannerController.formatFerryDepartureMin(tt.nextDepartureMin!)}（候車約 ${tt.waitMin!} 分鐘）'
          : '今日$unifiedBoatType已無班次';
      final afterDeps = tt.upcomingDepartures
          .skip(1)
          .take(3)
          .map(PlannerController.formatFerryDepartureMin)
          .toList();
      final afterText =
          afterDeps.isNotEmpty ? ' · 之後 ${afterDeps.join('、')}' : '';
      final hwText =
          tt.headwayDisplay != null ? ' · ${tt.headwayDisplay}' : '';
      boatScheduleLine = '$vesselText · $depText$afterText$hwText';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (classes.length > 1) ...[
          Semantics(
            label: '船級',
            container: true,
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < classes.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    Expanded(
                      child: FerryClassButton(
                        label: ferryClassLabel(classes[i]),
                        meta: metaForClass(classes[i]),
                        selected: classes[i] == selectedClass,
                        onTap: () =>
                            controller.setFerryClass(route.id, fLeg, classes[i]),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          runSpacing: 4,
          children: [
            Text(
              fLeg.fromName,
              style: TextStyle(fontSize: 13, color: tokens.muted),
            ),
            Text(
              '·',
              style: TextStyle(fontSize: 13, color: tokens.muted),
            ),
            Text(
              '${ferryClassLabel(selectedClass)}・$dayLabel',
              style: TextStyle(fontSize: 13, color: tokens.muted),
            ),
          ],
        ),
        if (boatScheduleLine != null) ...[
          const SizedBox(height: 4),
          Text(
            boatScheduleLine,
            style: TextStyle(
              fontSize: 12,
              color: tokens.muted,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ],
    );
  }
}
