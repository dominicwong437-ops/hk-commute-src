import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart';
import '../l10n/app_strings.dart';
import '../models/transit_models.dart';
import 'transit_database.dart';

class GpsLocationResult {
  final TransitPlace? place;
  final String? errorMessage;
  final bool isCoarse;

  const GpsLocationResult({
    this.place,
    this.errorMessage,
    this.isCoarse = false,
  });
}

class LocationService {
  static const MethodChannel _channel =
      MethodChannel('com.hktransit.hk_transit_app/location');

  static TransitPlace? _cachedPlace;
  static bool _cachedIsCoarse = false;
  static DateTime? _cachedAt;

  static LatLng? get cachedLatLng => _cachedPlace != null
      ? LatLng(_cachedPlace!.lat, _cachedPlace!.lng)
      : null;

  static void clearCache() {
    _cachedPlace = null;
    _cachedIsCoarse = false;
    _cachedAt = null;
  }

  /// Single-shot GPS/coarse lookup (never continuous background tracking) with
  /// 2-min cache to save battery when switching between Planner and Map tabs.
  static Future<GpsLocationResult> detectCurrentOrigin({
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh &&
        _cachedPlace != null &&
        _cachedAt != null &&
        DateTime.now().difference(_cachedAt!).inSeconds < 120) {
      return GpsLocationResult(place: _cachedPlace, isCoarse: _cachedIsCoarse);
    }

    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getCurrentLocation',
      );
      if (raw == null) {
        return const GpsLocationResult(errorMessage: '無法取得定位資訊');
      }
      final lat = (raw['lat'] as num).toDouble();
      final lng = (raw['lng'] as num).toDouble();
      final acc = (raw['accuracy'] as num?)?.round() ?? 0;
      final isCoarse = raw['isCoarse'] == true || acc > 500;

      // Validate coordinates are within Hong Kong SAR bounds
      if (lat < 22.12 || lat > 22.58 || lng < 113.80 || lng > 114.48) {
        return const GpsLocationResult(
          errorMessage: '偵測到目前位置不在香港範圍內，請手動搜尋車站或地標',
        );
      }

      final db = TransitDatabase.instance;
      await db.ensureLoaded();
      final searchRadiusM = isCoarse ? 1200.0 : 500.0;
      final nearby = db.findNearbyStops(lat, lng, searchRadiusM);
      String nameZh = isCoarse ? '目前大概位置' : '目前位置 (GPS)';
      String subtitle = isCoarse
          ? '${AppStrings.locationCoarseNotice} · 精度約 ${acc}m'
          : '精度約 ${acc}m';
      if (nearby.isNotEmpty) {
        final nearestStop = db.stops[nearby.first.$1];
        final distM = nearby.first.$2.round();
        if (isCoarse) {
          nameZh = '目前大概位置（近 ${nearestStop.nameZh}）';
          subtitle =
              '${AppStrings.locationCoarseNotice} · 距最近車站約 $distM 米（${searchRadiusM.round()}米內共 ${nearby.length} 個站）';
        } else {
          nameZh = '目前位置（近 ${nearestStop.nameZh}）';
          subtitle = 'GPS 定位 · 距最近車站約 $distM 米（500米內共 ${nearby.length} 個站）';
        }
      }

      final place = TransitPlace(
        id: 'gps-${lat.toStringAsFixed(4)}-${lng.toStringAsFixed(4)}',
        nameZh: nameZh,
        nameEn: isCoarse ? 'Approximate Location' : 'Current GPS Location',
        lat: lat,
        lng: lng,
        category: PlaceCategory.landmark,
        subtitle: subtitle,
        isGps: true,
      );
      _cachedPlace = place;
      _cachedIsCoarse = isCoarse;
      _cachedAt = DateTime.now();

      return GpsLocationResult(place: place, isCoarse: isCoarse);
    } on PlatformException catch (e) {
      return GpsLocationResult(
        errorMessage: e.message ?? '定位失敗（${e.code}）',
      );
    } catch (e) {
      return GpsLocationResult(errorMessage: '定位發生錯誤：$e');
    }
  }

  static Future<bool> openExternalUrl(String url) async {
    try {
      final ok = await _channel.invokeMethod<bool>('openUrl', {'url': url});
      return ok == true;
    } catch (_) {
      return false;
    }
  }
}
