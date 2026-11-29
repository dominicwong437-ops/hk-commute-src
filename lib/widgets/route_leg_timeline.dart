import '../services/place_names.dart';
import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import '../models/transit_models.dart';
import '../screens/route_detail_screen.dart';
import '../services/fare_calculator.dart';
import '../services/ferry_fare_service.dart';
import '../services/route_planner.dart';
import '../services/transit_database.dart';

class RouteLegTimeline extends StatelessWidget {
  final RouteOption route;
  final PassengerType passengerType;
  final PaymentMethod paymentMethod;
  final DateTime depTime;
  final bool isCustomDeparture;
  final bool etaChecked;
  final double totalDiscount;
  final int walkBeforeFirstTransit;
  final FirstLegEtaMatch? firstLegMatch;
  final LatLng? userGpsLocation;
  final void Function(TransitPlace place, bool isOrigin) onPickPlaceForPlanner;
  final String Function(RouteLeg leg)? ferryClassForLeg;

  const RouteLegTimeline({
    super.key,
    required this.route,
    required this.passengerType,
    required this.paymentMethod,
    required this.depTime,
    required this.isCustomDeparture,
    required this.etaChecked,
    required this.totalDiscount,
    required this.walkBeforeFirstTransit,
    required this.firstLegMatch,
    required this.userGpsLocation,
    required this.onPickPlaceForPlanner,
    this.ferryClassForLeg,
  });

  @override
  Widget build(BuildContext context) {
    final db = TransitDatabase.instance;
    final colorScheme = Theme.of(context).colorScheme;
    final transitLegs =
        route.legs.where((l) => l.mode != TransportMode.walk).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (int legIdx = 0; legIdx < route.legs.length; legIdx++)
          _buildLegItem(context, db, colorScheme, transitLegs, legIdx),
      ],
    );
  }

  Widget _buildLegItem(
    BuildContext context,
    TransitDatabase db,
    ColorScheme colorScheme,
    List<RouteLeg> transitLegs,
    int legIdx,
  ) {
    final l = route.legs[legIdx];
    final isLastLeg = legIdx == route.legs.length - 1;
    final legFare = FareCalculator.legFareForPassenger(
      l,
      passengerType,
      paymentMethod: paymentMethod,
      departureTimeHk: depTime,
      ferryClass: ferryClassForLeg?.call(l) ?? 'Ordinary',
    );
    final legFullFare = FareCalculator.legFullFareForPassenger(
      l,
      passengerType,
      paymentMethod: paymentMethod,
    );
    final isTransit = l.mode != TransportMode.walk;
    final currentTransitIdx = isTransit
        ? route.legs
            .take(legIdx)
            .where((x) => x.mode != TransportMode.walk)
            .length
        : -1;
    final isDiscountedSecondLeg =
        currentTransitIdx == 1 && totalDiscount > 0.05;
    final netLeg2Fare = isDiscountedSecondLeg
        ? (legFare - totalDiscount).clamp(0.0, legFare)
        : legFare;

    // Per-class ferry journey time override (if defined for this route/class)
    int? ferryClassJourneyMin;
    if (l.mode == TransportMode.ferry || l.mode == TransportMode.starFerry) {
      final opCode = l.mode == TransportMode.starFerry ? 9 : 10;
      ferryClassJourneyMin = FerryFareService.instance.resolveJourneyMin(
        opCode: opCode,
        routeNo: l.routeNo,
        bound: l.bound ?? 'O',
        hkTime: depTime,
        holidays: TransitDatabase.instance.holidays,
        className: ferryClassForLeg?.call(l) ?? 'Ordinary',
      );
    }

    // Unified wait & ride calculation across ALL transport modes and ALL legs (1st, 2nd, 3rd...)
    final int? legLiveWait;
    final int? legMatchedEta;
    final int? legEstWait;
    final int legRideForDisplay;
    final int legCombinedForDisplay;
    final bool isLegTight;
    if (!isTransit) {
      legLiveWait = null;
      legMatchedEta = null;
      legEstWait = null;
      legRideForDisplay = l.durationMin;
      legCombinedForDisplay = l.durationMin;
      isLegTight = false;
    } else if (l.rideMin != null) {
      legLiveWait = !isCustomDeparture ? l.liveWaitMin : null;
      legMatchedEta = !isCustomDeparture ? l.matchedEtaMin : null;
      legEstWait = l.estimatedWaitMin;
      final rideOverride = ferryClassJourneyMin ?? l.rideMin!;
      legRideForDisplay = rideOverride;
      legCombinedForDisplay = l.durationMin + (rideOverride - l.rideMin!);
      isLegTight = !isCustomDeparture && l.isTightConnection;
    } else if (currentTransitIdx == 0) {
      legLiveWait =
          (!isCustomDeparture && firstLegMatch != null)
              ? firstLegMatch!.waitMin
              : null;
      legMatchedEta =
          (!isCustomDeparture && firstLegMatch != null)
              ? firstLegMatch!.matchedEtaMin
              : null;
      legEstWait = l.estimatedWaitMin ??
          RoutePlanner.estimateWaitMinutesForLeg(l, depTime);
      legRideForDisplay = ferryClassJourneyMin ?? l.durationMin;
      legCombinedForDisplay = legRideForDisplay + (legLiveWait ?? legEstWait);
      isLegTight =
          !isCustomDeparture && firstLegMatch != null && firstLegMatch!.isTight;
    } else {
      legLiveWait = !isCustomDeparture ? l.liveWaitMin : null;
      legMatchedEta = !isCustomDeparture ? l.matchedEtaMin : null;
      legEstWait = l.estimatedWaitMin ??
          RoutePlanner.estimateWaitMinutesForLeg(l, depTime);
      legRideForDisplay = ferryClassJourneyMin ?? l.durationMin;
      legCombinedForDisplay = legRideForDisplay + (legLiveWait ?? legEstWait);
      isLegTight = !isCustomDeparture && l.isTightConnection;
    }

    final String legDurationLabel;
    if (l.isTransferLeg) {
      legDurationLabel = (l.walkMin ?? l.durationMin) > 0
          ? '${l.durationMin} 分鐘'
          : '同站轉乘 0 分鐘';
    } else if (isTransit) {
      final displayMin = ferryClassJourneyMin != null
          ? legRideForDisplay
          : legCombinedForDisplay;
      legDurationLabel = '約 $displayMin 分鐘';
    } else {
      legDurationLabel = '${l.durationMin} 分鐘';
    }

    String fareLabel;
    if (l.mode == TransportMode.walk) {
      fareLabel = l.routeNo == '站內轉線' ? '站內轉線' : '步行';
    } else if (l.mode == TransportMode.mtr && legFare <= 0.05) {
      fareLabel = '站內轉乘';
    } else {
      fareLabel = '\$${legFare.toStringAsFixed(1)}';
    }

    DbRoute? dbRoute = (l.routeIdx != null &&
            l.routeIdx! >= 0 &&
            l.routeIdx! < db.routes.length)
        ? db.routes[l.routeIdx!]
        : null;
    if (dbRoute == null && l.mode == TransportMode.mtr) {
      final targetLine = (l.mtrLine ?? l.routeNo).toUpperCase();
      final targetBound = (l.bound ?? '').toUpperCase();
      DbRoute? fallback;
      for (final r in db.routes) {
        if (r.mode == TransportMode.mtr && r.routeNo.toUpperCase() == targetLine) {
          fallback ??= r;
          if (targetBound.isNotEmpty && r.bound.toUpperCase() == targetBound) {
            dbRoute = r;
            break;
          }
        }
      }
      dbRoute ??= fallback;
    }

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Vertical itinerary timeline rail
          SizedBox(
            width: 14,
            child: Column(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  margin: const EdgeInsets.only(top: 5),
                  decoration: BoxDecoration(
                    color: l.mode == TransportMode.walk
                        ? Colors.transparent
                        : l.badgeColor,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: l.mode == TransportMode.walk
                          ? colorScheme.onSurfaceVariant
                          : l.badgeColor,
                      width: 1.8,
                    ),
                  ),
                ),
                if (!isLastLeg)
                  Expanded(
                    child: Container(
                      width: 1.5,
                      margin: const EdgeInsets.symmetric(vertical: 2),
                      color: l.mode == TransportMode.walk
                          ? colorScheme.outlineVariant
                          : l.badgeColor.withValues(alpha: 0.4),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLastLeg ? 2 : 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            GestureDetector(
                              onTap: dbRoute == null
                                  ? null
                                  : () => _openRouteDetail(context, dbRoute!, l),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: l.mode == TransportMode.walk
                                      ? colorScheme.surfaceContainerHighest
                                      : l.badgeColor,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  l.mode == TransportMode.mtr
                                      ? l.routeDisplay
                                      : (l.mode == TransportMode.walk
                                          ? (l.routeNo == '轉車'
                                              ? '轉車'
                                              : '步行')
                                          : '${l.mode.label} ${l.routeNo}'),
                                  style: TextStyle(
                                    color: l.mode == TransportMode.walk
                                        ? colorScheme.onSurfaceVariant
                                        : l.badgeTextColor,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                isTransit
                                    ? (() {
                                        final String? dirLabel;
                                        if (l.mode == TransportMode.mtr) {
                                          dirLabel = _mtrTerminusZh(
                                                  l.mtrLine ?? l.routeNo,
                                                  l.bound) ??
                                              l.toName
                                                  .replaceAll(
                                                      RegExp(
                                                          r'\s*[（(][東西南北]行方向[）)]'),
                                                      '')
                                                  .replaceAll(
                                                      RegExp(r'站$'), '')
                                                  .trim();
                                        } else {
                                          final xferMatch = RegExp(
                                                  r'^於\s+.+?\s+轉乘往\s+(.+)$')
                                              .firstMatch(l.note);
                                          dirLabel = dbRoute != null
                                              ? PlaceNames.instance
                                                  .display(dbRoute.destZh)
                                              : xferMatch?.group(1)?.trim();
                                        }
                                        if (dirLabel != null &&
                                            dirLabel.isNotEmpty &&
                                            l.stopsCount > 0) {
                                          return '（往$dirLabel方向，共 ${l.stopsCount} 個站）';
                                        } else if (dirLabel != null &&
                                            dirLabel.isNotEmpty) {
                                          return '（往$dirLabel方向）';
                                        } else if (l.stopsCount > 0) {
                                          return '（共 ${l.stopsCount} 個站）';
                                        }
                                        return '';
                                      })()
                                    : legDurationLabel,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: colorScheme.onSurfaceVariant,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ],
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (isLegTight) ...[
                              const SizedBox(width: 5),
                              _pill('時間緊迫', const Color(0xFFD97706)),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Builder(builder: (context) {
                          String cleanStop(String s) => s
                              .replaceAll(
                                  RegExp(r'\s*[（(][東西南北]行方向[）)]'), '')
                              .replaceAll(
                                  RegExp(r'\s*[（(][A-Z0-9]+\s*出口[）)]'), '')
                              .trim();

                          var fromClean = cleanStop(l.fromName);
                          final toClean = cleanStop(l.toName);
                          if (l.mode == TransportMode.mtr && l.etas.isNotEmpty) {
                            final plat = l.etas.first.platform;
                            if (plat != null && plat.isNotEmpty) {
                              fromClean = '$fromClean（$plat號月台）';
                            }
                          }

                          String? rightLabel;
                          String displayNote = l.note;

                          if (isTransit) {
                            rightLabel = legDurationLabel;
                            displayNote = '';
                          } else {
                            final xferMatch = RegExp(r'^於\s+.+?\s+轉乘往\s+(.+)$')
                                .firstMatch(l.note);
                            if (xferMatch != null) {
                              rightLabel = '（往 ${xferMatch.group(1)!.trim()}）';
                              displayNote = '';
                            } else if (l.mode == TransportMode.walk) {
                              if (displayNote.startsWith('同站轉乘')) {
                                displayNote = '';
                              } else {
                                displayNote = displayNote
                                    .replaceAllMapped(
                                      RegExp(r'^實際步行：\s*\d+\s*分鐘\s*[（(]([^）)]+)[）)]$'),
                                      (m) => m.group(1)!,
                                    )
                                    .replaceAllMapped(
                                      RegExp(r'(實際步行：約\s*\d+\s*米)\s*[（(][^）)]*[）)]'),
                                      (m) => m.group(1)!,
                                    )
                                    .replaceAll(
                                      RegExp(r'\s*[，,·]\s*約\s*\d+\s*分鐘'),
                                      '',
                                    );
                              }
                            }
                          }

                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.baseline,
                                textBaseline: TextBaseline.alphabetic,
                                children: [
                                  Flexible(
                                    child: Text(
                                      '$fromClean → $toClean',
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  if (rightLabel != null) ...[
                                    const SizedBox(width: 6),
                                    Text(
                                      rightLabel,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              if (displayNote.isNotEmpty)
                                Text(
                                  displayNote,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          );
                        }),
                        if (l.isSectionFare)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.sell_outlined,
                                  size: 12,
                                  color: Color(0xFF0369A1),
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    '此站分段收費 \$${legFare.toStringAsFixed(1)}（本線全程 \$${legFullFare.toStringAsFixed(1)}）',
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: Color(0xFF0369A1),
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (isTransit)
                          _buildEtaAndWaitSection(
                            colorScheme: colorScheme,
                            leg: l,
                            legIdx: legIdx,
                            currentTransitIdx: currentTransitIdx,
                            transitLegs: transitLegs,
                            legLiveWait: legLiveWait,
                            legMatchedEta: legMatchedEta,
                            legEstWait: legEstWait,
                            isLegTight: isLegTight,
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        fareLabel,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          decoration: isDiscountedSecondLeg
                              ? TextDecoration.lineThrough
                              : null,
                          color: l.mode == TransportMode.walk
                              ? colorScheme.onSurfaceVariant
                              : (l.isSectionFare
                                  ? const Color(0xFF0369A1)
                                  : null),
                        ),
                      ),
                      if (isDiscountedSecondLeg)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            netLeg2Fare <= 0.05
                                ? '轉乘免費'
                                : '折後 \$${netLeg2Fare.toStringAsFixed(1)}',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF059669),
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEtaAndWaitSection({
    required ColorScheme colorScheme,
    required RouteLeg leg,
    required int legIdx,
    required int currentTransitIdx,
    required List<RouteLeg> transitLegs,
    required int? legLiveWait,
    required int? legMatchedEta,
    required int? legEstWait,
    required bool isLegTight,
  }) {
    final int minEta;
    if (leg.arriveStopMin != null) {
      minEta = currentTransitIdx == 0
          ? leg.arriveStopMin!
          : leg.arriveStopMin! + 1;
    } else if (currentTransitIdx == 0) {
      minEta = walkBeforeFirstTransit;
    } else {
      int elapsed = 0;
      for (int k = 0; k < legIdx; k++) {
        elapsed += route.legs[k].durationMin;
      }
      if (transitLegs.isNotEmpty &&
          transitLegs.first.rideMin == null &&
          firstLegMatch != null) {
        elapsed += firstLegMatch!.waitMin;
      }
      minEta = elapsed + 1; // +1 min buffer
    }

    final String etaText;
    final bool etaIsLiveHighlight;
    if (isCustomDeparture) {
      etaText = '即時班次：預約時段（按班次估算）';
      etaIsLiveHighlight = false;
    } else if (leg.etas.isNotEmpty) {
      final catchableEtas =
          leg.etas.where((e) => e.minutes >= minEta).take(3).toList();
      if (catchableEtas.isNotEmpty) {
        etaText =
            '即時班次：${catchableEtas.map((e) => e.formatShort()).join(" / ")}';
        etaIsLiveHighlight = true;
      } else {
        etaText = '即時班次：超出預報範圍（抵站時班次尚未公佈）';
        etaIsLiveHighlight = false;
      }
    } else if (etaChecked) {
      etaText = '即時班次：暫無資料';
      etaIsLiveHighlight = false;
    } else {
      etaText = '即時班次：尚未載入（按上方「更新即時班次」查詢）';
      etaIsLiveHighlight = false;
    }

    final bool hasLiveWait =
        !isCustomDeparture && legLiveWait != null && legMatchedEta != null;
    final String waitText;
    if (hasLiveWait) {
      final target = legMatchedEta == 0
          ? '趕上即將到站班次'
          : '趕上 $legMatchedEta 分鐘後班次';
      final tightStr = isLegTight ? ' · 時間緊迫' : '';
      waitText = '實際候車：約 $legLiveWait 分鐘（$target$tightStr）';
    } else {
      final estWait = legEstWait ??
          RoutePlanner.estimateWaitMinutesForLeg(leg, depTime);
      waitText = '預計候車：約 $estWait 分鐘（按班次估算）';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Text(
            etaText,
            style: TextStyle(
              fontSize: 11,
              color: etaIsLiveHighlight
                  ? const Color(0xFF059669)
                  : colorScheme.onSurfaceVariant,
              fontWeight:
                  etaIsLiveHighlight ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            waitText,
            style: TextStyle(
              fontSize: 11,
              fontWeight: hasLiveWait ? FontWeight.w600 : FontWeight.normal,
              color: hasLiveWait
                  ? (isLegTight
                      ? const Color(0xFFD97706)
                      : const Color(0xFF059669))
                  : colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  void _openRouteDetail(BuildContext context, DbRoute dbRoute, RouteLeg leg) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RouteDetailScreen(
          route: dbRoute,
          userGpsLocation: userGpsLocation,
          onPickPlaceForPlanner: onPickPlaceForPlanner,
          boardingStopIdx: leg.stopIdx,
          boardingStopId: leg.mtrFromSta ?? leg.stopId,
          alightingStopId: leg.mtrToSta,
          boardingStopName: leg.fromName,
          alightingStopName: leg.toName,
        ),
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

  static String? _mtrTerminusZh(String line, String? bound) {
    final b = (bound ?? '').toUpperCase();
    final isUp = b.contains('UT') || b == 'UP';
    final isDown = b.contains('DT') || b == 'DOWN';
    if (!isUp && !isDown) return null;
    switch (line.toUpperCase()) {
      case 'TWL':
        return isUp ? '荃灣' : '中環';
      case 'KTL':
        return isUp ? '調景嶺' : '黃埔';
      case 'ISL':
        return isUp ? '柴灣' : '堅尼地城';
      case 'TKL':
        return isUp ? '寶琳／康城' : '北角';
      case 'TCL':
        return isUp ? '東涌' : '香港';
      case 'EAL':
        return isUp ? '羅湖／落馬洲' : '金鐘';
      case 'TML':
        return isUp ? '屯門' : '烏溪沙';
      case 'SIL':
        return isUp ? '海怡半島' : '金鐘';
      case 'AEL':
        return isUp ? '博覽館' : '香港';
      case 'DRL':
        return isUp ? '迪士尼' : '欣澳';
      default:
        return null;
    }
  }
}
