import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'app_prefs.dart';

/// Stage 5: Automated detection of Hong Kong Observatory adverse weather
/// warnings (`badWeatherMode`). `ecoDataSaver` is toggled manually by the user
/// in Settings (default OFF).
class AutoEnvironmentService {
  AutoEnvironmentService._();
  static final AutoEnvironmentService instance = AutoEnvironmentService._();

  static const String hkoWarnSumUrl =
      'https://data.weather.gov.hk/weatherAPI/opendata/weather.php?dataType=warnsum&lang=tc';

  /// Whether Tropical Cyclone Signal No. 1 (TC1 戒備信號) triggers badWeatherMode.
  static const bool triggerOnTyphoonSignal1 = false;

  /// If weather fetch fails and the last successful fetch is >= 30 minutes old
  /// (or never succeeded), badWeatherMode automatically resets to false.
  static const Duration weatherStaleExpiry = Duration(minutes: 30);

  static const Set<String> _adverseWarningCodes = {
    'WTCSGNL', // 熱帶氣旋警告信號 (filtered to T3+ unless triggerOnTyphoonSignal1 is true)
    'WRAIN', // 黃／紅／黑暴雨警告信號
    'WRAINA',
    'WRAINR',
    'WRAINB',
    'WTS', // 雷暴警告
  };

  static http.Client _client = http.Client();

  @visibleForTesting
  static void setHttpClientForTesting(http.Client? client) {
    _client = client ?? http.Client();
  }

  String _activeWeatherWarningSummary = '';
  String get activeWeatherWarningSummary => _activeWeatherWarningSummary;

  DateTime? _lastWeatherFetch;

  @visibleForTesting
  void setLastWeatherFetchForTesting(DateTime? dt) {
    _lastWeatherFetch = dt;
  }

  /// Refreshes HKO adverse weather warnings (`badWeatherMode` is automatic,
  /// while `ecoDataSaver` is controlled manually by the user and defaults to OFF).
  Future<void> refreshAll({bool forceWeather = false}) async {
    await refreshWeatherState(force: forceWeather);
  }

  Future<bool> _handleWeatherFetchFailure(DateTime now) async {
    final isStale = _lastWeatherFetch == null ||
        now.difference(_lastWeatherFetch!) >= weatherStaleExpiry;
    if (isStale) {
      _activeWeatherWarningSummary = '';
      await AppPrefs.instance.setBadWeatherMode(false);
      return false;
    }
    return AppPrefs.instance.badWeatherMode;
  }

  /// Queries Hong Kong Observatory Open Data `warnsum` API and automatically
  /// enables or disables [AppPrefs.instance.badWeatherMode].
  Future<bool> refreshWeatherState({
    bool force = false,
    DateTime? nowOverride,
  }) async {
    final now = nowOverride ?? DateTime.now();
    if (!force &&
        _lastWeatherFetch != null &&
        now.difference(_lastWeatherFetch!).inMinutes < 10) {
      return AppPrefs.instance.badWeatherMode;
    }
    try {
      final resp = await _client
          .get(Uri.parse(hkoWarnSumUrl))
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode != 200) {
        return await _handleWeatherFetchFailure(now);
      }
      _lastWeatherFetch = now;
      final parsed = parseHkoWarnSum(utf8.decode(resp.bodyBytes, allowMalformed: true));
      _activeWeatherWarningSummary = parsed.summary;
      await AppPrefs.instance.setBadWeatherMode(parsed.isBadWeather);
      return parsed.isBadWeather;
    } catch (_) {
      return _handleWeatherFetchFailure(now);
    }
  }

  /// Parses HKO `warnsum` JSON payload and determines whether adverse outdoor
  /// walking weather is currently in effect (T3+, Amber/Red/Black Rainstorm,
  /// or Thunderstorm).
  static ({bool isBadWeather, String summary}) parseHkoWarnSum(String jsonBody) {
    try {
      final decoded = jsonDecode(jsonBody);
      if (decoded is! Map<String, dynamic> || decoded.isEmpty) {
        return (isBadWeather: false, summary: '');
      }
      final labels = <String>[];
      for (final entry in decoded.entries) {
        final key = entry.key.toUpperCase();
        final val = entry.value;
        if (val is! Map<String, dynamic>) continue;
        final action = (val['actionCode'] as String? ?? '').toUpperCase();
        if (action == 'CANCEL') continue;
        final code = (val['code'] as String? ?? key).toUpperCase();
        if (!_adverseWarningCodes.contains(key) &&
            !_adverseWarningCodes.contains(code)) {
          continue;
        }
        final type = (val['type'] as String?)?.trim() ?? '';
        final name = (val['name'] as String?)?.trim() ?? '';

        // Skip T1 Standby Signal unless explicitly enabled
        if (!triggerOnTyphoonSignal1 &&
            (key == 'WTCSGNL' || code.startsWith('TC'))) {
          final isT1 = code == 'TC1' ||
              type.contains('一號') ||
              type.contains('戒備') ||
              name.contains('一號') ||
              name.contains('戒備');
          if (isT1) continue;
        }

        final String label;
        if (type.isNotEmpty && name.isNotEmpty && type != name) {
          label = '$name（$type）';
        } else {
          label = type.isNotEmpty ? type : (name.isNotEmpty ? name : code);
        }
        if (label.isNotEmpty && !labels.contains(label)) {
          labels.add(label);
        }
      }
      return (
        isBadWeather: labels.isNotEmpty,
        summary: labels.join('、'),
      );
    } catch (_) {
      return (isBadWeather: false, summary: '');
    }
  }
}
