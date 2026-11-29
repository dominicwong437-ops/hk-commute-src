import 'package:flutter/foundation.dart';
import '../widgets/hk_map_tiles.dart';
import 'hk_gov_api.dart';
import 'hot_update_service.dart';
import 'location_service.dart';
import 'traffic_news_service.dart';

class CacheClearResult {
  final int clearedBytes;

  const CacheClearResult({required this.clearedBytes});

  double get clearedMb => clearedBytes / (1024 * 1024);

  String get formattedMb => clearedMb.toStringAsFixed(2);
}

/// Unified cache orchestrator that clears ephemeral transit caches while
/// strictly preserving all user data (favorites, home/work, recent trips, settings).
class CacheManager {
  CacheManager._();

  /// Incremented on every successful [clearAll] so screens can safely reload.
  static final ValueNotifier<int> cacheVersion = ValueNotifier<int>(0);

  /// Estimates total bytes currently occupied by clearable caches.
  static int estimateTotalCacheBytes() {
    return HkGovApi.estimateCacheBytes() +
        TrafficNewsService.estimateCacheBytes() +
        HkMapTiles.estimateCacheBytes() +
        HotUpdateService.instance.estimateCacheBytes();
  }

  /// Formats a byte size cleanly for confirmation dialogs.
  static String formatBytesHuman(int bytes) {
    if (bytes <= 0) return '約 0.00 MB';
    final mb = bytes / (1024 * 1024);
    if (mb < 0.01) {
      final kb = (bytes / 1024).toStringAsFixed(1);
      return '約 $kb KB';
    }
    return '約 ${mb.toStringAsFixed(2)} MB';
  }

  /// Clears all ephemeral caches across services and reloads bundled assets for OTA.
  /// Never touches user data (favorites, home/work, recent searches, preferences).
  /// Propagates exceptions to caller so failures are never swallowed silently.
  static Future<CacheClearResult> clearAll({
    Future<void> Function()? extraTaskForTesting,
  }) async {
    final beforeBytes = estimateTotalCacheBytes();

    HkGovApi.clearCache();
    TrafficNewsService.clearCache();
    await HkMapTiles.clearCache();
    LocationService.clearCache();
    await HotUpdateService.instance.clearCache();

    if (extraTaskForTesting != null) {
      await extraTaskForTesting();
    }

    cacheVersion.value++;
    return CacheClearResult(clearedBytes: beforeBytes);
  }
}
