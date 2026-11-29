import 'dart:math';
import 'dart:ui' show Offset;

import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/transit_models.dart';
import 'stop_merger.dart';
import 'transit_database.dart';

/// Centralized configuration for zoom-tiered map marker filtering & screen-space aggregation.
class MapMarkerConfig {
  /// Zoom below this threshold shows only high-importance hubs (`importance >= 10` or MTR).
  final double lowZoomThreshold;

  /// Zoom at or above this threshold shows all clusters (plus name labels).
  final double highZoomThreshold;

  /// Minimum importance score when `zoom < lowZoomThreshold`.
  final int lowZoomMinImportance;

  /// Minimum importance score when `lowZoomThreshold <= zoom < highZoomThreshold`.
  final int midZoomMinImportance;

  /// Screen-space grid cell size in logical pixels for marker aggregation.
  final double gridCellSizePx;

  /// Hard cap on total visible markers/bubbles rendered on the map.
  final int maxVisibleItems;

  /// Radius (meters) above which the dense-area hint banner is shown.
  final double denseRadiusHintMeters;

  /// Camera change debounce duration in milliseconds.
  final int cameraDebounceMs;

  /// Pan distance (meters) from `_searchCenter` before showing "Search this area".
  final double panThresholdMeters;

  /// Zoom delta from last search zoom before showing "Search this area".
  final double zoomThresholdDelta;

  const MapMarkerConfig({
    this.lowZoomThreshold = 15.0,
    this.highZoomThreshold = 17.0,
    this.lowZoomMinImportance = 10,
    this.midZoomMinImportance = 5,
    this.gridCellSizePx = 48.0,
    this.maxVisibleItems = 40,
    this.denseRadiusHintMeters = 700.0,
    this.cameraDebounceMs = 200,
    this.panThresholdMeters = 80.0,
    this.zoomThresholdDelta = 0.8,
  });

  /// Discrete zoom tier index (0 = <15, 1 = 15..17, 2 = >=17) for memo keys.
  int zoomTierFor(double zoom) {
    if (zoom < lowZoomThreshold) return 0;
    if (zoom < highZoomThreshold) return 1;
    return 2;
  }
}

/// A visible map marker or aggregated multi-cluster bubble produced by [MapMarkerClusterer].
class MapMarkerItem {
  /// Highest-importance [StopCluster] in this grid cell.
  final StopCluster cluster;

  /// All [StopCluster]s aggregated into this grid cell (sorted by importance desc).
  final List<StopCluster> memberClusters;

  /// Display coordinate (average of members for bubbles; cluster coordinate for single markers).
  final LatLng point;

  /// Geographic bounding box of [memberClusters] for `fitCamera` when tapping a bubble.
  final LatLngBounds bounds;

  /// Distinct boardable route count of [cluster].
  final int boardableRouteCount;

  /// Importance score of [cluster] (`boardableRouteCount + (hasMtr ? 10 : 0)`).
  final int importance;

  /// Whether to render the stop name label (true at `zoom >= 17` for single markers,
  /// max one label per grid cell).
  final bool showLabel;

  const MapMarkerItem({
    required this.cluster,
    required this.memberClusters,
    required this.point,
    required this.bounds,
    required this.boardableRouteCount,
    required this.importance,
    required this.showLabel,
  });

  bool get isBubble => memberClusters.length > 1;
  int get count => memberClusters.length;

  /// Badge text for single stop markers ("9+" when > 9).
  String get routeCountBadge =>
      boardableRouteCount > 9 ? '9+' : '$boardableRouteCount';

  /// Bubble diameter in logical pixels, scaling smoothly with aggregated count.
  double get bubbleDiameter =>
      (30.0 + min(count, 20) * 1.1).clamp(32.0, 52.0);
}

class _ScoredCluster {
  final StopCluster cluster;
  final int boardableCount;
  final int importance;
  final bool hasMtr;

  const _ScoredCluster({
    required this.cluster,
    required this.boardableCount,
    required this.importance,
    required this.hasMtr,
  });
}

/// Pure, deterministic screen-space marker aggregator & zoom-tier filter.
class MapMarkerClusterer {
  MapMarkerClusterer._();

  static const Epsg3857 _defaultCrs = Epsg3857();

  /// Default Web Mercator projection matching `flutter_map`'s [MapCamera.projectAtZoom].
  static Offset defaultProject(LatLng latLng, double zoom) {
    return _defaultCrs.latLngToOffset(latLng, zoom);
  }

  /// Filters [clusters] by zoom tier (when [majorHubsOnly] is true), aggregates
  /// into a screen-space pixel grid of [MapMarkerConfig.gridCellSizePx] (48px),
  /// keeps the highest-importance cluster per cell, and enforces the hard cap of
  /// [MapMarkerConfig.maxVisibleItems] (40) by dropping lowest-importance items first.
  static List<MapMarkerItem> aggregate({
    required List<StopCluster> clusters,
    required TransitDatabase db,
    required double zoom,
    Offset Function(LatLng latLng)? project,
    Set<TransportMode>? enabledModes,
    bool majorHubsOnly = true,
    MapMarkerConfig config = const MapMarkerConfig(),
  }) {
    if (clusters.isEmpty) return const [];

    final projector = project ?? (LatLng pt) => defaultProject(pt, zoom);
    final tier = config.zoomTierFor(zoom);

    // 1. Score & zoom-tier filter
    final scored = <_ScoredCluster>[];
    for (final c in clusters) {
      final bCount = c.boardableRouteCount(db, enabledModes: enabledModes);
      final hasMtr = c.hasMtr;
      final imp = bCount + (hasMtr ? 10 : 0);

      if (majorHubsOnly) {
        if (tier == 0 && imp < config.lowZoomMinImportance && !hasMtr) {
          continue;
        }
        if (tier == 1 && imp < config.midZoomMinImportance) {
          continue;
        }
      }

      scored.add(_ScoredCluster(
        cluster: c,
        boardableCount: bCount,
        importance: imp,
        hasMtr: hasMtr,
      ));
    }

    if (scored.isEmpty) return const [];

    // 2. Project to pixels & bucket into 48px grid cells
    final cells = <String, List<_ScoredCluster>>{};
    final cellSize = config.gridCellSizePx;
    for (final s in scored) {
      final px = projector(LatLng(s.cluster.lat, s.cluster.lng));
      final gx = (px.dx / cellSize).floor();
      final gy = (px.dy / cellSize).floor();
      (cells['$gx,$gy'] ??= []).add(s);
    }

    // 3. Per cell: sort deterministically by importance desc, minDistM asc, stopIdx asc
    int compareScored(_ScoredCluster a, _ScoredCluster b) {
      final impCmp = b.importance.compareTo(a.importance);
      if (impCmp != 0) return impCmp;
      final distCmp = a.cluster.minDistM.compareTo(b.cluster.minDistM);
      if (distCmp != 0) return distCmp;
      return a.cluster.representativeStop.idx
          .compareTo(b.cluster.representativeStop.idx);
    }

    final items = <MapMarkerItem>[];
    for (final members in cells.values) {
      members.sort(compareScored);
      final best = members.first;
      final memberClusters = [for (final m in members) m.cluster];

      double sumLat = 0;
      double sumLng = 0;
      final pts = <LatLng>[];
      for (final m in memberClusters) {
        sumLat += m.lat;
        sumLng += m.lng;
        pts.add(LatLng(m.lat, m.lng));
      }
      final point = memberClusters.length == 1
          ? LatLng(best.cluster.lat, best.cluster.lng)
          : LatLng(sumLat / memberClusters.length, sumLng / memberClusters.length);
      final bounds = LatLngBounds.fromPoints(pts);

      items.add(MapMarkerItem(
        cluster: best.cluster,
        memberClusters: memberClusters,
        point: point,
        bounds: bounds,
        boardableRouteCount: best.boardableCount,
        importance: best.importance,
        showLabel: tier >= 2 && memberClusters.length == 1,
      ));
    }

    // 4. Hard cap at maxVisibleItems (40): drop lowest-importance first
    items.sort((a, b) {
      final impCmp = b.importance.compareTo(a.importance);
      if (impCmp != 0) return impCmp;
      final cntCmp = b.count.compareTo(a.count);
      if (cntCmp != 0) return cntCmp;
      final distCmp = a.cluster.minDistM.compareTo(b.cluster.minDistM);
      if (distCmp != 0) return distCmp;
      return a.cluster.representativeStop.idx
          .compareTo(b.cluster.representativeStop.idx);
    });

    final capped = items.length > config.maxVisibleItems
        ? items.sublist(0, config.maxVisibleItems)
        : items;

    // 5. Return in ascending importance order so highest-importance markers paint on top
    return capped.reversed.toList();
  }
}
