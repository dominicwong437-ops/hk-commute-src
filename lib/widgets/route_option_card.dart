import 'package:flutter/material.dart';
import '../controllers/planner_controller.dart';
import '../l10n/app_strings.dart';
import '../models/transit_models.dart';
import '../services/fare_calculator.dart';
import '../services/ferry_fare_service.dart';
import '../services/transit_database.dart';
import 'route_leg_timeline.dart';

class RouteOptionCard extends StatelessWidget {
  final RouteOption route;
  final PlannerController controller;
  final bool isCheapest;
  final bool isFastest;
  final VoidCallback onRefreshLiveEta;
  final void Function(TransitPlace place, bool isOrigin) onPickPlaceForPlanner;

  const RouteOptionCard({
    super.key,
    required this.route,
    required this.controller,
    required this.isCheapest,
    required this.isFastest,
    required this.onRefreshLiveEta,
    required this.onPickPlaceForPlanner,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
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
        walkBeforeFirstTransit += l.durationMin;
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

    return Container(
      key: ValueKey(route.id),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: expanded
              ? colorScheme.primary.withValues(alpha: 0.45)
              : colorScheme.outlineVariant,
          width: expanded ? 1.2 : 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: expanded
                ? const BorderRadius.vertical(top: Radius.circular(11))
                : BorderRadius.circular(11),
            onTap: () => controller.toggleExpanded(route.id),
            child: Padding(
              padding: EdgeInsets.fromLTRB(13, 12, 13, expanded ? 8 : 11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 4,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (transitLegs.isEmpty)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: TransportMode.walk.color,
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: const Text(
                                      '步行直達',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  )
                                else
                                  for (int i = 0;
                                      i < transitLegs.length;
                                      i++) ...[
                                    if (i > 0)
                                      Icon(
                                        Icons.chevron_right,
                                        size: 14,
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: transitLegs[i].badgeColor,
                                        borderRadius: BorderRadius.circular(5),
                                      ),
                                      child: Text(
                                        transitLegs[i].mode ==
                                                TransportMode.mtr
                                            ? transitLegs[i].routeDisplay
                                            : '${transitLegs[i].mode.label} ${transitLegs[i].routeNo}',
                                        style: TextStyle(
                                          color: transitLegs[i].badgeTextColor,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ],
                                if (isCheapest)
                                  _pill('最平', const Color(0xFF059669)),
                                if (isFastest)
                                  _pill('最快', const Color(0xFF2563EB)),
                                if (route.hasSectionFare)
                                  _pill('分段', const Color(0xFF0284C7)),
                                if (route.isHigherFareFallback)
                                  _pill(
                                    AppStrings.higherFareLabel(),
                                    const Color(0xFFD97706),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              route.title.replaceAll(RegExp(r'\s*[（(][^）)]*站[）)]\s*$'), ''),
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            if (transitLegs.isEmpty)
                              Text(
                                '經街道／行人天橋步行直達',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              )
                            else if (firstEta != null)
                              Row(
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: const BoxDecoration(
                                      color: Color(0xFF059669),
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  Expanded(
                                    child: Text(
                                      '${catchableFirstEtas.take(2).map((e) => e.formatShort()).join(" / ")} · 轉乘 ${route.transfers} 次',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: Color(0xFF059669),
                                        fontWeight: FontWeight.w600,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              )
                            else
                              Text(
                                '轉乘 ${route.transfers} 次${isCustomDep ? " · 預約時段" : ""}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.baseline,
                            textBaseline: TextBaseline.alphabetic,
                            children: [
                              if (!farePending && origFare > fare + 0.05)
                                Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: Text(
                                    '\$${origFare.toStringAsFixed(1)}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: colorScheme.onSurfaceVariant,
                                      decoration: TextDecoration.lineThrough,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                ),
                              Text(
                                FareCalculator.formatOptionFareLabel(
                                  route,
                                  controller.passengerType,
                                  paymentMethod: controller.paymentMethod,
                                  departureTimeHk: depTime,
                                  ferryClassForLeg: (leg) =>
                                      controller.ferryClassForLeg(route.id, leg),
                                ),
                                style: TextStyle(
                                  fontSize: farePending ? 13.5 : 19,
                                  fontWeight: FontWeight.w800,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ],
                                ),
                              ),
                            ],
                          ),
                          if (route.legs.any((l) =>
                              l.mode == TransportMode.ferry ||
                              l.mode == TransportMode.starFerry)) ...[
                            Builder(builder: (context) {
                              final fLeg = route.legs.firstWhere((l) =>
                                  l.mode == TransportMode.ferry ||
                                  l.mode == TransportMode.starFerry);
                              final opCode =
                                  fLeg.mode == TransportMode.starFerry ? 9 : 10;
                              final hkTime = controller.effectiveDepartureHk();
                              final classes =
                                  controller.availableFerryClassesForLeg(fLeg);
                              final selectedClass =
                                  controller.ferryClassForLeg(route.id, fLeg);
                              final dayType =
                                  FerryFareService.instance.resolvedDayType(
                                opCode: opCode,
                                routeNo: fLeg.routeNo,
                                bound: fLeg.bound ?? 'O',
                                hkTime: hkTime,
                                holidays: TransitDatabase.instance.holidays,
                                className: selectedClass,
                              );
                              final dayLabel =
                                  FerryFareService.dayTypeLabel(dayType);
                              String labelFor(String c) => c == 'Upper Deck'
                                  ? '上層'
                                  : c == 'Lower Deck'
                                      ? '下層'
                                      : c == 'Deluxe'
                                          ? '豪華位'
                                          : c == 'Fast'
                                              ? '快船'
                                              : '普通位';
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      '${labelFor(selectedClass)}・$dayLabel',
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                  if (classes.length > 1)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: Wrap(
                                        spacing: 4,
                                        children: classes.map((c) {
                                          final isSel = c == selectedClass;
                                          return ChoiceChip(
                                            label: Text(
                                              labelFor(c),
                                              style:
                                                  const TextStyle(fontSize: 10),
                                            ),
                                            selected: isSel,
                                            visualDensity: VisualDensity.compact,
                                            materialTapTargetSize:
                                                MaterialTapTargetSize
                                                    .shrinkWrap,
                                            onSelected: (_) {
                                              controller.setFerryClass(
                                                  route.id, fLeg, c);
                                            },
                                          );
                                        }).toList(),
                                      ),
                                    ),
                                ],
                              );
                            }),
                          ],
                          const SizedBox(height: 1),
                          Text(
                            '$effectiveMin 分鐘',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: colorScheme.primary,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                            ),
                          ),
                          const SizedBox(height: 2),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '預計 $arrivalStr 到達',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: colorScheme.onSurface,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ],
                                ),
                              ),

                            ],
                          ),
                          const SizedBox(height: 2),
                          Icon(
                            expanded
                                ? Icons.keyboard_arrow_up
                                : Icons.keyboard_arrow_down,
                            size: 16,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ],
                  ),
                  if (route.discountDescription != null) ...[
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFD97706).withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(6),
                        border: const Border(
                          left:
                              BorderSide(color: Color(0xFFD97706), width: 2.5),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(top: 1),
                            child: Icon(
                              Icons.local_offer_outlined,
                              size: 13,
                              color: Color(0xFFB45309),
                            ),
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              route.discountDescription!,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(13, 0, 13, 11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Divider(height: 10),
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.schedule,
                          size: 14,
                          color: colorScheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '${PlannerController.formatTimeHHmm(depTime)} 出發 → 預計 $arrivalStr 到達',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: colorScheme.onSurface,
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
                                : (controller.etaErrorRouteIds.contains(route.id)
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

  Widget _pill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}
