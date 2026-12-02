import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/transit_models.dart';
import '../services/app_prefs.dart';
import '../services/place_names.dart';
import '../theme/app_tokens.dart';
import '../widgets/hk_map_tiles.dart';

class WalkLegMapScreen extends StatelessWidget {
  final RouteLeg leg;
  final Widget? tileLayerOverride;

  const WalkLegMapScreen({
    super.key,
    required this.leg,
    this.tileLayerOverride,
  });

  static String _cleanLabel(String raw) {
    final cleaned = PlaceNames.instance.display(raw).trim();
    return cleaned.isNotEmpty ? cleaned : raw.trim();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fromPt = LatLng(leg.fromLat!, leg.fromLng!);
    final toPt = LatLng(leg.toLat!, leg.toLng!);
    final sameOrTiny = math.max(
          (fromPt.latitude - toPt.latitude).abs(),
          (fromPt.longitude - toPt.longitude).abs(),
        ) <
        1e-5;

    final mapOptions = sameOrTiny
        ? MapOptions(
            initialCenter: fromPt,
            initialZoom: 17,
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
          )
        : MapOptions(
            initialCameraFit: CameraFit.bounds(
              bounds: LatLngBounds.fromPoints([fromPt, toPt]),
              padding: const EdgeInsets.all(64),
            ),
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
          );

    final fromLabel = _cleanLabel(leg.fromName);
    final toLabel = _cleanLabel(leg.toName);
    final routeTitle = (toLabel.isNotEmpty && toLabel != fromLabel)
        ? '$fromLabel → $toLabel'
        : (fromLabel.isNotEmpty ? fromLabel : toLabel);

    final walkMin = leg.walkMin ?? leg.durationMin;
    final meters = leg.walkMeters;
    final statsLine = (meters != null && meters > 0)
        ? '約 $walkMin 分鐘 · 約 $meters 米'
        : '約 $walkMin 分鐘';

    final tileChildren = tileLayerOverride != null
        ? <Widget>[tileLayerOverride!]
        : HkMapTiles.buildTileLayers(
            isDark: isDark,
            ecoDataSaver: AppPrefs.instance.ecoDataSaver,
          );

    return Scaffold(
      backgroundColor: tokens.canvas,
      appBar: AppBar(
        title: const Text('步行路線'),
        backgroundColor: tokens.surface,
        foregroundColor: tokens.ink,
        elevation: 0,
      ),
      body: Stack(
        children: [
          FlutterMap(
            options: mapOptions,
            children: [
              ...tileChildren,
              if (!sameOrTiny)
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: [fromPt, toPt],
                      color: tokens.brand,
                      strokeWidth: 4.5,
                      pattern: StrokePattern.dashed(segments: const [10, 8]),
                    ),
                  ],
                ),
              MarkerLayer(
                markers: [
                  Marker(
                    point: fromPt,
                    width: 36,
                    height: 36,
                    child: Semantics(
                      label: '起點：$fromLabel',
                      child: Container(
                        decoration: BoxDecoration(
                          color: tokens.brand,
                          shape: BoxShape.circle,
                          border: Border.all(color: tokens.surface, width: 2.5),
                        ),
                        child: Icon(
                          Icons.directions_walk,
                          size: 18,
                          color: tokens.onBrand,
                        ),
                      ),
                    ),
                  ),
                  Marker(
                    point: toPt,
                    width: 36,
                    height: 36,
                    child: Semantics(
                      label: '終點：$toLabel',
                      child: Container(
                        decoration: BoxDecoration(
                          color: tokens.positive,
                          shape: BoxShape.circle,
                          border: Border.all(color: tokens.surface, width: 2.5),
                        ),
                        child: Icon(
                          Icons.place,
                          size: 18,
                          color: tokens.onBrand,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          Positioned(
            top: 12,
            right: 12,
            child: HkMapTiles.northBadge(),
          ),
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: SafeArea(
              top: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: HkMapTiles.attributionBadge(),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: tokens.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          routeTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: tokens.ink,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          statsLine,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: tokens.muted,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '概略步行路線（直線示意）',
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.subtle,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
