import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import '../config/transfer_label_config.dart';
import '../models/transit_models.dart';
import '../screens/route_detail_screen.dart';
import '../screens/walk_leg_map_screen.dart';
import '../services/fare_calculator.dart';
import '../services/ferry_fare_service.dart';
import '../services/place_names.dart';
import '../services/route_label.dart';
import '../services/route_planner.dart';
import '../services/transit_database.dart';
import '../theme/app_tokens.dart';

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

  static String shortFerryLineName(RouteLeg leg) =>
      RouteLabel.shortFerryLineName(leg);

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
        return AppTokens.light.ink;
    }
  }

  static String _formatHHmm(DateTime dt) =>
      '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

  static String _cleanStop(String s) => s
      .replaceAll(RegExp(r'\s*[（(][東西南北]行方向[）)]'), '')
      .replaceAll(RegExp(r'\s*[（(][A-Z0-9]+\s*出口[）)]'), '')
      .trim();

  @override
  Widget build(BuildContext context) {
    final db = TransitDatabase.instance;
    final tokens = AppTokens.of(context);
    final transitLegs =
        route.legs.where((l) => l.mode != TransportMode.walk).toList();

    var cursor = depTime;
    final legRows = <Widget>[];

    for (int legIdx = 0; legIdx < route.legs.length; legIdx++) {
      final legStart = cursor;
      final item = _buildLegItem(
        context: context,
        db: db,
        tokens: tokens,
        transitLegs: transitLegs,
        legIdx: legIdx,
        legStartTime: legStart,
        onDurationComputed: (durMin) {
          cursor = cursor.add(Duration(minutes: durMin));
        },
      );
      legRows.add(item);
    }

    final finalDest = route.legs.isNotEmpty
        ? _cleanStop(route.legs.last.toName)
        : '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ...legRows,
        if (finalDest.isNotEmpty)
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 52,
                child: Text(
                  _formatHHmm(cursor),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                    color: tokens.ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 20,
                child: Center(
                  child: Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      color: tokens.ink,
                      shape: BoxShape.circle,
                    ),
                    child: Center(
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: tokens.surface,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  finalDest,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    color: tokens.ink,
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildLegItem({
    required BuildContext context,
    required TransitDatabase db,
    required AppPaletteTokens tokens,
    required List<RouteLeg> transitLegs,
    required int legIdx,
    required DateTime legStartTime,
    required void Function(int durMin) onDurationComputed,
  }) {
    final l = route.legs[legIdx];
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

    // Per-class ferry journey time and timetable override
    int? ferryClassJourneyMin;
    int? ferryClassWaitMin;
    String? ferryScheduleNote;
    if (l.mode == TransportMode.ferry || l.mode == TransportMode.starFerry) {
      final opCode = l.mode == TransportMode.starFerry ? 9 : 10;
      final bound = l.bound ?? 'O';
      final ferryClass = ferryClassForLeg?.call(l) ?? 'Ordinary';
      final svc = FerryFareService.instance;
      ferryClassJourneyMin = svc.resolveJourneyMin(
        opCode: opCode,
        routeNo: l.routeNo,
        bound: bound,
        hkTime: depTime,
        holidays: TransitDatabase.instance.holidays,
        className: ferryClass,
      );
      if (l.routeIdx != null &&
          svc.hasTimetables(
            opCode,
            l.routeNo,
            bound,
            className: ferryClass,
            hkTime: depTime,
          )) {
        final boardTime = l.arriveStopMin != null
            ? depTime.add(Duration(minutes: l.arriveStopMin!))
            : legStartTime;
        final nextDep = svc.nextDepartureMinForClass(
          opCode: opCode,
          routeNo: l.routeNo,
          bound: bound,
          hkTime: boardTime,
          holidays: TransitDatabase.instance.holidays,
          className: ferryClass,
        );
        ferryClassWaitMin = nextDep != null
            ? (nextDep - (boardTime.hour * 60 + boardTime.minute))
                .clamp(0, 1440)
            : null;
        final upcoming = svc.upcomingDeparturesForClass(
          opCode: opCode,
          routeNo: l.routeNo,
          bound: bound,
          hkTime: boardTime,
          holidays: TransitDatabase.instance.holidays,
          className: ferryClass,
        );
        final hwDisplay = svc.headwayDisplayForClass(
          opCode: opCode,
          routeNo: l.routeNo,
          bound: bound,
          hkTime: boardTime,
          holidays: TransitDatabase.instance.holidays,
          className: ferryClass,
        );
        final avail = svc.getAvailableClassNames(
          opCode,
          l.routeNo,
          bound,
          hkTime: depTime,
          holidays: TransitDatabase.instance.holidays,
        );
        final sharesOrd = (ferryClass == 'Ordinary' || ferryClass == 'Deluxe') &&
            avail.contains('Ordinary') &&
            avail.contains('Deluxe');
        final boatLabel = RouteLabel.boatTypeLabelForLeg(
              l,
              ferryClass: ferryClass,
            ) ??
            FerryFareService.boatTypeLabelForClass(ferryClass);
        final vesselText = (ferryClass == 'Ordinary' || ferryClass == 'Deluxe') &&
                sharesOrd
            ? RouteLabel.ordinaryVesselSummary(isDeluxe: ferryClass == 'Deluxe')
            : boatLabel;
        String fmtMin(int m) {
          final norm = ((m % 1440) + 1440) % 1440;
          return '${(norm ~/ 60).toString().padLeft(2, '0')}:${(norm % 60).toString().padLeft(2, '0')}';
        }
        final depText = nextDep != null
            ? '下一班 ${fmtMin(nextDep)}（候車約 ${ferryClassWaitMin!} 分鐘）'
            : '今日$boatLabel已無班次';
        final afterDeps = upcoming.skip(1).take(3).map(fmtMin).toList();
        final afterText =
            afterDeps.isNotEmpty ? ' · 之後 ${afterDeps.join('、')}' : '';
        final hwText = hwDisplay != null ? ' · $hwDisplay' : '';
        ferryScheduleNote = '$vesselText · $depText$afterText$hwText';
      }
    }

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
      isLegTight = l.isTightConnection ||
          (legIdx + 1 < route.legs.length &&
              route.legs[legIdx + 1].isTightConnection);
    } else if (l.rideMin != null) {
      legLiveWait = !isCustomDeparture ? l.liveWaitMin : null;
      legMatchedEta = !isCustomDeparture ? l.matchedEtaMin : null;
      legEstWait = ferryClassWaitMin ?? l.estimatedWaitMin;
      final rideOverride = ferryClassJourneyMin ?? l.rideMin!;
      legRideForDisplay = rideOverride;
      final waitOverride = ferryClassWaitMin ?? (l.durationMin - l.rideMin!);
      legCombinedForDisplay = rideOverride + waitOverride;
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
      legEstWait = ferryClassWaitMin ??
          l.estimatedWaitMin ??
          RoutePlanner.estimateWaitMinutesForLeg(l, depTime);
      legRideForDisplay = ferryClassJourneyMin ?? l.durationMin;
      legCombinedForDisplay = legRideForDisplay + (legLiveWait ?? legEstWait);
      isLegTight =
          !isCustomDeparture && firstLegMatch != null && firstLegMatch!.isTight;
    } else {
      legLiveWait = !isCustomDeparture ? l.liveWaitMin : null;
      legMatchedEta = !isCustomDeparture ? l.matchedEtaMin : null;
      legEstWait = ferryClassWaitMin ??
          l.estimatedWaitMin ??
          RoutePlanner.estimateWaitMinutesForLeg(l, depTime);
      legRideForDisplay = ferryClassJourneyMin ?? l.durationMin;
      legCombinedForDisplay = legRideForDisplay + (legLiveWait ?? legEstWait);
      isLegTight = !isCustomDeparture && l.isTightConnection;
    }

    final int effectiveStepMin = isTransit
        ? (ferryClassJourneyMin != null
            ? legRideForDisplay
            : legCombinedForDisplay)
        : l.durationMin;
    onDurationComputed(effectiveStepMin);

    final String legDurationLabel = '約 $effectiveStepMin 分鐘';

    String fareLabel;
    if (l.mode == TransportMode.walk) {
      fareLabel = '步行';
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

    final isFerryLeg =
        l.mode == TransportMode.ferry || l.mode == TransportMode.starFerry;
    final ferryBadge =
        isFerryLeg ? RouteLabel.badgeSpecForLeg(l, dbRoute: dbRoute) : null;
    final legColor = ferryBadge?.backgroundColor ?? _legFillColor(l);
    final legOnColor = ferryBadge?.foregroundColor ?? _legOnColor(l);

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Time column (52)
          SizedBox(
            width: 52,
            child: Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(
                _formatHHmm(legStartTime),
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: tokens.ink,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          // Rail column (20)
          SizedBox(
            width: 20,
            child: Column(
              children: [
                if (isTransit)
                  Container(
                    width: 14,
                    height: 14,
                    margin: const EdgeInsets.only(top: 2),
                    decoration: BoxDecoration(
                      color: legColor,
                      shape: BoxShape.circle,
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.directions_walk,
                      size: 16,
                      color: tokens.muted,
                    ),
                  ),
                Expanded(
                  child: isTransit
                      ? Container(
                          width: 6,
                          margin: const EdgeInsets.symmetric(vertical: 2),
                          decoration: BoxDecoration(
                            color: legColor,
                            borderRadius: BorderRadius.circular(3),
                          ),
                        )
                      : Container(
                          width: 2,
                          margin: const EdgeInsets.symmetric(vertical: 2),
                          decoration: BoxDecoration(
                            color: tokens.borderStrong,
                            borderRadius: BorderRadius.circular(1),
                          ),
                        ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          // Content column
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: isTransit
                  ? _buildTransitContent(
                      context: context,
                      tokens: tokens,
                      l: l,
                      dbRoute: dbRoute,
                      legColor: legColor,
                      legOnColor: legOnColor,
                      legDurationLabel: legDurationLabel,
                      fareLabel: fareLabel,
                      legFare: legFare,
                      legFullFare: legFullFare,
                      isDiscountedSecondLeg: isDiscountedSecondLeg,
                      netLeg2Fare: netLeg2Fare,
                      legIdx: legIdx,
                      currentTransitIdx: currentTransitIdx,
                      transitLegs: transitLegs,
                      legLiveWait: legLiveWait,
                      legMatchedEta: legMatchedEta,
                      legEstWait: legEstWait,
                      ferryScheduleNote: ferryScheduleNote,
                      isLegTight: isLegTight,
                    )
                  : _buildWalkOrTransferContent(
                      context: context,
                      tokens: tokens,
                      l: l,
                      legIdx: legIdx,
                      isLegTight: isLegTight,
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWalkOrTransferContent({
    required BuildContext context,
    required AppPaletteTokens tokens,
    required RouteLeg l,
    required int legIdx,
    required bool isLegTight,
  }) {
    final fromClean = _cleanStop(l.fromName);
    final toClean = _cleanStop(l.toName);
    final xferMatch = RegExp(r'^於\s+.+?\s+轉乘往\s+(.+)$').firstMatch(l.note);

    Widget wrapIfTappable(Widget content) {
      if (!l.hasWalkMap) return content;
      return Semantics(
        button: true,
        label: '查看步行路線',
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => _openWalkLegMap(context, l),
          child: content,
        ),
      );
    }

    if (l.isTransferLeg) {
      RouteLeg? prevTransit;
      for (int i = legIdx - 1; i >= 0; i--) {
        if (route.legs[i].mode != TransportMode.walk) {
          prevTransit = route.legs[i];
          break;
        }
      }
      RouteLeg? nextTransit;
      for (int i = legIdx + 1; i < route.legs.length; i++) {
        if (route.legs[i].mode != TransportMode.walk) {
          nextTransit = route.legs[i];
          break;
        }
      }
      final isSame = TransferLabelConfig.isSameStopOrStation(
        transferLeg: l,
        prevTransitLeg: prevTransit,
        nextTransitLeg: nextTransit,
      );
      final title = TransferLabelConfig.resolveTransferTitle(
        transferLeg: l,
        prevTransitLeg: prevTransit,
        nextTransitLeg: nextTransit,
      );
      final rawHint = xferMatch != null
          ? '往 ${xferMatch.group(1)!.trim()}'
          : (l.note.isNotEmpty ? l.note : '步行轉乘');
      final sanitizedHint = rawHint.replaceAll('站內轉線', '步行轉乘');
      final hint = (!isSame && sanitizedHint.contains('同站轉乘'))
          ? '步行轉乘'
          : sanitizedHint;
      return wrapIfTappable(Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: tokens.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (isLegTight)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.warnBg,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '時間緊迫 · ${l.durationMin} 分鐘',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: tokens.warnInk,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              Text(
                hint,
                style: TextStyle(
                  fontSize: 13,
                  color: tokens.muted,
                ),
              ),
            ],
          ),
        ],
      ));
    }

    final metersPart = (l.walkMeters != null && l.walkMeters! > 0)
        ? ' · 約 ${l.walkMeters} 米'
        : '';
    final targetPart = toClean.isNotEmpty && toClean != fromClean
        ? ' → $toClean'
        : '';
    return wrapIfTappable(Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          fromClean.isNotEmpty ? fromClean : toClean,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: tokens.ink,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '步行 ${l.durationMin} 分鐘$metersPart$targetPart',
          style: TextStyle(
            fontSize: 14,
            color: tokens.muted,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    ));
  }

  Widget _buildTransitContent({
    required BuildContext context,
    required AppPaletteTokens tokens,
    required RouteLeg l,
    required DbRoute? dbRoute,
    required Color legColor,
    required Color legOnColor,
    required String legDurationLabel,
    required String fareLabel,
    required double legFare,
    required double legFullFare,
    required bool isDiscountedSecondLeg,
    required double netLeg2Fare,
    required int legIdx,
    required int currentTransitIdx,
    required List<RouteLeg> transitLegs,
    required int? legLiveWait,
    required int? legMatchedEta,
    required int? legEstWait,
    String? ferryScheduleNote,
    required bool isLegTight,
  }) {
    final String? dirLabel;
    if (l.mode == TransportMode.mtr) {
      dirLabel = _mtrTerminusZh(l.mtrLine ?? l.routeNo, l.bound) ??
          l.toName
              .replaceAll(RegExp(r'\s*[（(][東西南北]行方向[）)]'), '')
              .replaceAll(RegExp(r'站$'), '')
              .trim();
    } else {
      final xferMatch = RegExp(r'^於\s+.+?\s+轉乘往\s+(.+)$').firstMatch(l.note);
      dirLabel = dbRoute != null
          ? PlaceNames.instance.display(dbRoute.destZh)
          : xferMatch?.group(1)?.trim();
    }

    var fromClean = _cleanStop(l.fromName);
    final toClean = _cleanStop(l.toName);
    if (l.mode == TransportMode.mtr && l.etas.isNotEmpty) {
      final plat = l.etas.first.platform;
      if (plat != null && plat.isNotEmpty) {
        fromClean = '$fromClean（$plat 號月台）';
      }
    }

    final isFerry = l.mode == TransportMode.ferry ||
        l.mode == TransportMode.starFerry;
    final String? ferryDayNote =
        (isFerry && dbRoute != null) ? RouteLabel.routeDayNote(dbRoute) : null;
    final ferryBadge =
        isFerry ? RouteLabel.badgeSpecForLeg(l, dbRoute: dbRoute) : null;
    final ferryClass = isFerry ? ferryClassForLeg?.call(l) : null;
    final ferryBoatType = isFerry
        ? RouteLabel.boatTypeLabelForLeg(
            l,
            dbRoute: dbRoute,
            ferryClass: ferryClass,
          )
        : null;
    final plateText = l.mode == TransportMode.mtr
        ? l.routeDisplay
        : (isFerry ? ferryBadge!.text : '${l.mode.label} ${l.routeNo}');
    final String? headerLineName =
        isFerry ? RouteLabel.shortFerryLineName(l) : null;
    final bool usesHolidayFare = l.usesHolidayFare ||
        (dbRoute?.usesHolidayFareAt(
              depTime,
              TransitDatabase.instance.holidays,
            ) ??
            false);
    final dirParts = <String>[
      if (dirLabel != null && dirLabel.isNotEmpty) '往$dirLabel',
      legDurationLabel,
      if (ferryDayNote != null) ferryDayNote,
      if (usesHolidayFare) '星期日及公眾假期車費',
    ];
    final String dirAndDurationText = dirParts.join(' · ');

    final Widget fareWidget;
    if (isDiscountedSecondLeg) {
      fareWidget = Text(
        netLeg2Fare <= 0.05
            ? '轉乘免費'
            : '折後 \$${netLeg2Fare.toStringAsFixed(1)}',
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: tokens.positive,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
    } else {
      fareWidget = Text(
        fareLabel,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: tokens.ink,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Fixed 2-line header: Line 1 = badge + route/line name (+ fare/stops),
        // Line 2 = 「往xxx · 約 N 分鐘」 (+ tight connection badge)
        InkWell(
          onTap: dbRoute != null
              ? () => _openRouteDetail(context, dbRoute, l)
              : null,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: legColor,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              plateText,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: legOnColor,
                              ),
                            ),
                          ),
                          if (headerLineName != null)
                            Text(
                              headerLineName,
                              softWrap: true,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: tokens.ink,
                              ),
                            ),
                          if (ferryBoatType != null &&
                              ferryBoatType != plateText)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: tokens.segmentBg,
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(color: tokens.border),
                              ),
                              child: Text(
                                ferryBoatType,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.muted,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    fareWidget,
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Flexible(
                      fit: FlexFit.tight,
                      child: Text(
                        dirAndDurationText,
                        maxLines: 2,
                        softWrap: true,
                        style: TextStyle(
                          fontSize: 14,
                          color: tokens.muted,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    if (isLegTight) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.warnBg,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '時間緊迫',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: tokens.warnInk,
                          ),
                        ),
                      ),
                    ],
                    if (dbRoute != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        l.stopsCount > 0 ? '${l.stopsCount} 站 ›' : '站點 ›',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: tokens.brand,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        // Stop line A -> B
        Text(
          '$fromClean → $toClean',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: tokens.ink,
          ),
        ),
        if (l.isSectionFare) ...[
          const SizedBox(height: 4),
          Text(
            '此站分段收費 \$${legFare.toStringAsFixed(1)}（本線全程 \$${legFullFare.toStringAsFixed(1)}）',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: tokens.brand,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
        const SizedBox(height: 8),
        _buildEtaBox(
          tokens: tokens,
          leg: l,
          legIdx: legIdx,
          currentTransitIdx: currentTransitIdx,
          transitLegs: transitLegs,
          legLiveWait: legLiveWait,
          legMatchedEta: legMatchedEta,
          legEstWait: legEstWait,
          ferryScheduleNote: ferryScheduleNote,
          isLegTight: isLegTight,
        ),
      ],
    );
  }

  Widget _buildEtaBox({
    required AppPaletteTokens tokens,
    required RouteLeg leg,
    required int legIdx,
    required int currentTransitIdx,
    required List<RouteLeg> transitLegs,
    required int? legLiveWait,
    required int? legMatchedEta,
    required int? legEstWait,
    String? ferryScheduleNote,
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
      minEta = elapsed + 1;
    }

    final catchableEtas = (!isCustomDeparture && leg.etas.isNotEmpty)
        ? leg.etas.where((e) => e.minutes >= minEta).take(3).toList()
        : const <EtaEntry>[];

    Widget content;
    if (catchableEtas.isNotEmpty) {
      final first = catchableEtas.first;
      final rest = catchableEtas.skip(1).toList();
      content = Row(
        children: [
          Text(
            '下個班次',
            style: TextStyle(fontSize: 12, color: tokens.muted),
          ),
          const SizedBox(width: 10),
          Text(
            '${first.minutes}',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w900,
              color: tokens.positive,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          for (final e in rest) ...[
            Text(
              ' · ${e.minutes}',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: tokens.muted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
          const SizedBox(width: 4),
          Text(
            '分鐘',
            style: TextStyle(fontSize: 13, color: tokens.muted),
          ),
        ],
      );
    } else {
      final String fallback;
      if (ferryScheduleNote != null) {
        fallback = ferryScheduleNote;
      } else if (isCustomDeparture) {
        final estWait =
            legEstWait ?? RoutePlanner.estimateWaitMinutesForLeg(leg, depTime);
        fallback = '預約時段 · 預計候車約 $estWait 分鐘';
      } else if (leg.etas.isNotEmpty) {
        final headwayEst = RoutePlanner.headwayEstimateWaitMinutes(
          leg,
          depTime.add(Duration(minutes: minEta)),
        );
        fallback = headwayEst != null
            ? '約 $headwayEst 分鐘（估算）'
            : '超出預報範圍（抵站時班次尚未公佈）';
      } else if (etaChecked) {
        final estWait =
            legEstWait ?? RoutePlanner.estimateWaitMinutesForLeg(leg, depTime);
        fallback = '即時班次：暫無資料 · 預計候車約 $estWait 分鐘';
      } else {
        fallback = '即時班次：尚未載入（按上方「更新即時班次」查詢）';
      }
      content = Text(
        fallback,
        style: TextStyle(
          fontSize: 13,
          color: tokens.muted,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: tokens.canvas,
        borderRadius: BorderRadius.circular(8),
      ),
      child: content,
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

  void _openWalkLegMap(BuildContext context, RouteLeg leg) {
    if (!leg.hasWalkMap) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => WalkLegMapScreen(leg: leg),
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
