import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/transit_models.dart';
import '../services/app_prefs.dart';
import '../services/local_pmtiles_provider.dart';
import '../services/map_pmtiles_installer.dart';
import '../services/ped_route_service.dart';
import '../services/place_names.dart';
import '../theme/app_tokens.dart';
import '../widgets/hk_map_tiles.dart';

class WalkLegMapScreen extends StatefulWidget {
  final RouteLeg leg;
  final Widget? tileLayerOverride;
  @visibleForTesting
  final MapController? mapController;

  const WalkLegMapScreen({
    super.key,
    required this.leg,
    this.tileLayerOverride,
    this.mapController,
  });

  @override
  State<WalkLegMapScreen> createState() => _WalkLegMapScreenState();
}

class _WalkLegMapScreenState extends State<WalkLegMapScreen> {
  late final MapController _mapCtrl;
  late final bool _ownsController;
  List<LatLng>? _walkPolyline;
  LocalPmTilesVectorTileProvider? _vectorProvider;
  Widget? _vectorLayer;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.mapController == null;
    _mapCtrl = widget.mapController ?? MapController();
    _loadWalkGeometry();
    if (HkMapTiles.useVectorMap && widget.tileLayerOverride == null) {
      _initVectorMap();
    }
  }

  Future<void> _initVectorMap() async {
    try {
      final result = await const MapPmTilesInstaller().ensureInstalled();
      if (!result.ok || result.filePath == null) return;
      final provider = await LocalPmTilesVectorTileProvider.open(result.filePath!);
      final layer = await HkMapTiles.buildVectorLayer(
        provider: provider,
        labelLang: 'tc',
      );
      if (!mounted) {
        provider.dispose();
        return;
      }
      setState(() {
        _vectorProvider = provider;
        _vectorLayer = layer;
      });
    } catch (_) {
      // Automatic fallback to LandsD raster layers.
    }
  }

  Future<void> _loadWalkGeometry() async {
    final leg = widget.leg;
    if (leg.fromLat == null ||
        leg.fromLng == null ||
        leg.toLat == null ||
        leg.toLng == null) {
      return;
    }
    final pts = await PedRouteService.instance.getWalkPolyline(
      fromLat: leg.fromLat!,
      fromLng: leg.fromLng!,
      toLat: leg.toLat!,
      toLng: leg.toLng!,
      shownMeters: leg.walkMeters,
    );
    if (mounted && pts != null && pts.length >= 2) {
      setState(() => _walkPolyline = pts);
    }
  }

  @override
  void dispose() {
    _vectorProvider?.dispose();
    if (_ownsController) {
      _mapCtrl.dispose();
    }
    super.dispose();
  }

  static String _cleanLabel(String raw) {
    final cleaned = PlaceNames.instance.display(raw).trim();
    return cleaned.isNotEmpty ? cleaned : raw.trim();
  }

  void _adjustZoom(double delta) {
    final cam = _mapCtrl.camera;
    final nextZoom = (cam.zoom + delta).clamp(
      HkMapTiles.minZoom,
      HkMapTiles.maxNativeZoom,
    );
    _mapCtrl.move(cam.center, nextZoom);
  }

  Widget _buildZoomControls(AppPaletteTokens tokens) {
    Widget buildBtn({
      required String label,
      required IconData icon,
      required VoidCallback onTap,
    }) {
      return Semantics(
        button: true,
        label: label,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              width: 48,
              height: 48,
              child: Icon(icon, size: 22, color: tokens.ink),
            ),
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          buildBtn(
            label: '放大',
            icon: Icons.add,
            onTap: () => _adjustZoom(1.0),
          ),
          Container(width: 48, height: 1, color: tokens.divider),
          buildBtn(
            label: '縮小',
            icon: Icons.remove,
            onTap: () => _adjustZoom(-1.0),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final leg = widget.leg;
    final fromPt = LatLng(leg.fromLat!, leg.fromLng!);
    final toPt = LatLng(leg.toLat!, leg.toLng!);
    final sameOrTiny = math.max(
          (fromPt.latitude - toPt.latitude).abs(),
          (fromPt.longitude - toPt.longitude).abs(),
        ) <
        1e-5;

    final mapBg = isDark ? HkMapTiles.darkMapBg : HkMapTiles.lightMapBg;
    final mapOptions = sameOrTiny
        ? MapOptions(
            initialCenter: fromPt,
            initialZoom: math.min(17.0, HkMapTiles.maxNativeZoom),
            minZoom: HkMapTiles.minZoom,
            maxZoom: HkMapTiles.maxNativeZoom,
            backgroundColor: mapBg,
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
          )
        : MapOptions(
            minZoom: HkMapTiles.minZoom,
            maxZoom: HkMapTiles.maxNativeZoom,
            backgroundColor: mapBg,
            initialCameraFit: CameraFit.bounds(
              bounds: LatLngBounds.fromPoints([fromPt, toPt]),
              padding: const EdgeInsets.all(64),
              maxZoom: 17.0,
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

    final usingVector = widget.tileLayerOverride == null && _vectorLayer != null;
    final tileChildren = widget.tileLayerOverride != null
        ? <Widget>[widget.tileLayerOverride!]
        : usingVector
            ? <Widget>[_vectorLayer!]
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
            mapController: _mapCtrl,
            options: mapOptions,
            children: [
              ...tileChildren,
              if (!sameOrTiny)
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: _walkPolyline ?? [fromPt, toPt],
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
                    child: _buildZoomControls(tokens),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: HkMapTiles.attributionBadge(useVector: usingVector),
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
