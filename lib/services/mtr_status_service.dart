import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;
import '../l10n/app_strings.dart';
import 'remote_data_service.dart';
import 'traffic_news_service.dart';

enum MtrLineServiceState {
  normal,
  alert,
  closed,
}

extension MtrLineServiceStateX on MtrLineServiceState {
  String get label {
    switch (this) {
      case MtrLineServiceState.normal:
        return AppStrings.mtrServiceNormal;
      case MtrLineServiceState.alert:
        return AppStrings.mtrServiceAlert;
      case MtrLineServiceState.closed:
        return AppStrings.mtrServiceClosed;
    }
  }
}

class MtrDirectionWindow {
  final String directionZh;
  final String firstTrain; // HH:mm
  final String lastTrain; // HH:mm

  const MtrDirectionWindow({
    required this.directionZh,
    required this.firstTrain,
    required this.lastTrain,
  });

  factory MtrDirectionWindow.fromJson(Map<String, dynamic> j) {
    return MtrDirectionWindow(
      directionZh: (j['directionZh'] ?? '').toString(),
      firstTrain: (j['firstTrain'] ?? '06:00').toString(),
      lastTrain: (j['lastTrain'] ?? '00:30').toString(),
    );
  }

  static int _parseServiceMinute(String hhmm) {
    final parts = hhmm.split(':');
    if (parts.length != 2) return 360;
    final h = int.tryParse(parts[0]) ?? 6;
    final m = int.tryParse(parts[1]) ?? 0;
    final mins = h * 60 + m;
    // Overnight wrap: 00:00–03:59 belongs to the previous service day (+1440)
    return mins < 240 ? mins + 1440 : mins;
  }

  int get openMinuteOfDay => _parseServiceMinute(firstTrain);
  int get closeMinuteOfDay => _parseServiceMinute(lastTrain);

  /// Checks whether this specific direction is within its first/last train window.
  bool isOpenAt(DateTime hkTime) {
    final mins = hkTime.hour * 60 + hkTime.minute;
    final adjusted = mins < 240 ? mins + 1440 : mins;
    return adjusted >= openMinuteOfDay && adjusted <= closeMinuteOfDay;
  }
}

class MtrLineMetadata {
  final String code;
  final String nameZh;
  final String nameEn;
  final List<String> keywordsZh;
  final List<String> keywordsEn;
  final MtrDirectionWindow upWindow;
  final MtrDirectionWindow downWindow;

  const MtrLineMetadata({
    required this.code,
    required this.nameZh,
    required this.nameEn,
    required this.keywordsZh,
    required this.keywordsEn,
    required this.upWindow,
    required this.downWindow,
  });

  factory MtrLineMetadata.fromJson(Map<String, dynamic> j) {
    return MtrLineMetadata(
      code: (j['code'] ?? '').toString(),
      nameZh: (j['nameZh'] ?? '').toString(),
      nameEn: (j['nameEn'] ?? '').toString(),
      keywordsZh: ((j['keywordsZh'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(growable: false),
      keywordsEn: ((j['keywordsEn'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(growable: false),
      upWindow: MtrDirectionWindow.fromJson(
        (j['upWindow'] as Map<String, dynamic>?) ?? const {},
      ),
      downWindow: MtrDirectionWindow.fromJson(
        (j['downWindow'] as Map<String, dynamic>?) ?? const {},
      ),
    );
  }
}

class MtrLineStatusReport {
  final MtrLineMetadata line;
  final MtrLineServiceState state;
  final List<TrafficNewsItem> alerts;

  const MtrLineStatusReport({
    required this.line,
    required this.state,
    this.alerts = const [],
  });
}

/// Evaluates live MTR service status across all 10 MTR lines by correlating
/// Transport Department Special Traffic News with official regular first/last
/// train operating windows loaded from `assets/mtr_first_last_train.json`.
class MtrStatusService {
  MtrStatusService._();

  static const String timetableAssetPath = 'assets/mtr_first_last_train.json';

  static String _updatedAt = '2026-11-24';
  static String get updatedAt => _updatedAt;

  static List<String> _sourceUrls = const [
    'https://www.mtr.com.hk/ch/customer/services/service_hours_search.php',
    'https://www.mtr.com.hk/ch/customer/services/timetable_index.html',
  ];
  static List<String> get sourceUrls => _sourceUrls;

  static bool _loadedFromAsset = false;

  static List<MtrLineMetadata> _lines = _defaultLines;

  /// Active list of all 10 MTR lines (loaded from JSON asset when available).
  static List<MtrLineMetadata> get allLines => _lines;

  static const List<MtrLineMetadata> _defaultLines = [
    MtrLineMetadata(
      code: 'KTL',
      nameZh: '觀塘綫',
      nameEn: 'Kwun Tong Line',
      keywordsZh: ['觀塘綫', '觀塘線'],
      keywordsEn: ['kwun tong line'],
      upWindow: MtrDirectionWindow(
        directionZh: '黃埔 → 調景嶺',
        firstTrain: '06:10',
        lastTrain: '00:40',
      ),
      downWindow: MtrDirectionWindow(
        directionZh: '調景嶺 → 黃埔',
        firstTrain: '05:57',
        lastTrain: '00:46',
      ),
    ),
    MtrLineMetadata(
      code: 'TWL',
      nameZh: '荃灣綫',
      nameEn: 'Tsuen Wan Line',
      keywordsZh: ['荃灣綫', '荃灣線'],
      keywordsEn: ['tsuen wan line'],
      upWindow: MtrDirectionWindow(
        directionZh: '中環 → 荃灣',
        firstTrain: '06:06',
        lastTrain: '00:54',
      ),
      downWindow: MtrDirectionWindow(
        directionZh: '荃灣 → 中環',
        firstTrain: '06:00',
        lastTrain: '00:30',
      ),
    ),
    MtrLineMetadata(
      code: 'ISL',
      nameZh: '港島綫',
      nameEn: 'Island Line',
      keywordsZh: ['港島綫', '港島線'],
      keywordsEn: ['island line'],
      upWindow: MtrDirectionWindow(
        directionZh: '堅尼地城 → 柴灣',
        firstTrain: '06:00',
        lastTrain: '00:50',
      ),
      downWindow: MtrDirectionWindow(
        directionZh: '柴灣 → 堅尼地城',
        firstTrain: '05:55',
        lastTrain: '00:35',
      ),
    ),
    MtrLineMetadata(
      code: 'SIL',
      nameZh: '南港島綫',
      nameEn: 'South Island Line',
      keywordsZh: ['南港島綫', '南港島線'],
      keywordsEn: ['south island line'],
      upWindow: MtrDirectionWindow(
        directionZh: '金鐘 → 海怡半島',
        firstTrain: '06:11',
        lastTrain: '01:05',
      ),
      downWindow: MtrDirectionWindow(
        directionZh: '海怡半島 → 金鐘',
        firstTrain: '06:00',
        lastTrain: '00:34',
      ),
    ),
    MtrLineMetadata(
      code: 'TKL',
      nameZh: '將軍澳綫',
      nameEn: 'Tseung Kwan O Line',
      keywordsZh: ['將軍澳綫', '將軍澳線'],
      keywordsEn: ['tseung kwan o line'],
      upWindow: MtrDirectionWindow(
        directionZh: '北角 → 寶琳／康城',
        firstTrain: '06:13',
        lastTrain: '01:12',
      ),
      downWindow: MtrDirectionWindow(
        directionZh: '寶琳／康城 → 北角',
        firstTrain: '05:57',
        lastTrain: '00:50',
      ),
    ),
    MtrLineMetadata(
      code: 'TCL',
      nameZh: '東涌綫',
      nameEn: 'Tung Chung Line',
      keywordsZh: ['東涌綫', '東涌線'],
      keywordsEn: ['tung chung line'],
      upWindow: MtrDirectionWindow(
        directionZh: '香港 → 東涌',
        firstTrain: '06:01',
        lastTrain: '00:50',
      ),
      downWindow: MtrDirectionWindow(
        directionZh: '東涌 → 香港',
        firstTrain: '06:02',
        lastTrain: '00:43',
      ),
    ),
    MtrLineMetadata(
      code: 'DRL',
      nameZh: '迪士尼綫',
      nameEn: 'Disneyland Resort Line',
      keywordsZh: ['迪士尼綫', '迪士尼線'],
      keywordsEn: ['disneyland resort line'],
      upWindow: MtrDirectionWindow(
        directionZh: '欣澳 → 迪士尼',
        firstTrain: '06:15',
        lastTrain: '00:45',
      ),
      downWindow: MtrDirectionWindow(
        directionZh: '迪士尼 → 欣澳',
        firstTrain: '06:20',
        lastTrain: '00:40',
      ),
    ),
    MtrLineMetadata(
      code: 'EAL',
      nameZh: '東鐵綫',
      nameEn: 'East Rail Line',
      keywordsZh: ['東鐵綫', '東鐵線'],
      keywordsEn: ['east rail line'],
      upWindow: MtrDirectionWindow(
        directionZh: '金鐘 → 羅湖／上水',
        firstTrain: '06:04',
        lastTrain: '00:22',
      ),
      downWindow: MtrDirectionWindow(
        directionZh: '上水／羅湖 → 金鐘',
        firstTrain: '05:55',
        lastTrain: '00:03',
      ),
    ),
    MtrLineMetadata(
      code: 'TML',
      nameZh: '屯馬綫',
      nameEn: 'Tuen Ma Line',
      keywordsZh: ['屯馬綫', '屯馬線'],
      keywordsEn: ['tuen ma line'],
      upWindow: MtrDirectionWindow(
        directionZh: '屯門 → 烏溪沙',
        firstTrain: '05:38',
        lastTrain: '00:21',
      ),
      downWindow: MtrDirectionWindow(
        directionZh: '烏溪沙 → 屯門',
        firstTrain: '05:38',
        lastTrain: '00:14',
      ),
    ),
    MtrLineMetadata(
      code: 'AEL',
      nameZh: '機場快綫',
      nameEn: 'Airport Express',
      keywordsZh: ['機場快綫', '機場快線'],
      keywordsEn: ['airport express'],
      upWindow: MtrDirectionWindow(
        directionZh: '香港 → 機場／博覽館',
        firstTrain: '05:50',
        lastTrain: '00:48',
      ),
      downWindow: MtrDirectionWindow(
        directionZh: '博覽館／機場 → 香港',
        firstTrain: '05:54',
        lastTrain: '00:48',
      ),
    ),
  ];

  /// Loads official first/last train data from `assets/mtr_first_last_train.json`.
  /// Safely falls back to [_defaultLines] on any error.
  static Future<void> ensureLoaded() async {
    if (_loadedFromAsset) return;
    try {
      final raw = await RemoteDataService.instance.loadString(
        'mtr_first_last_train.json',
        bundledAssetPath: timetableAssetPath,
      );
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final parsed = ((map['lines'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(MtrLineMetadata.fromJson)
          .toList(growable: false);
      if (parsed.isNotEmpty) {
        _lines = parsed;
      }
      if (map['updatedAt'] is String && (map['updatedAt'] as String).isNotEmpty) {
        _updatedAt = map['updatedAt'] as String;
      }
      if (map['sourceUrls'] is List) {
        _sourceUrls = (map['sourceUrls'] as List)
            .map((e) => e.toString())
            .toList(growable: false);
      }
      _loadedFromAsset = true;
    } catch (_) {
      // Fallback to built-in official timetable defaults
    }
  }

  static List<MtrLineMetadata> get lines => _lines;

  @visibleForTesting
  static void resetForTest() {
    _loadedFromAsset = false;
    _lines = _defaultLines;
  }

  /// Checks per-direction operating windows: returns true if either up or down
  /// direction is within its official first/last train window.
  static bool isWithinServiceHours(MtrLineMetadata line, DateTime hkTime) {
    return line.upWindow.isOpenAt(hkTime) || line.downWindow.isOpenAt(hkTime);
  }

  static const List<String> _disruptionKeywordsZh = [
    '受阻',
    '延誤',
    '暫停',
    '服務受影響',
    '額外行車時間',
    '信號故障',
    '列車故障',
    '設備故障',
    '服務調整',
    '服務更改',
    '封閉',
    '不停',
  ];

  static const List<String> _disruptionKeywordsEn = [
    'delay',
    'disrupt',
    'suspend',
    'service affected',
    'extra travelling time',
    'signal fault',
    'train fault',
    'not stop',
  ];

  static bool _hasDisruptionKeyword(String zh, String enLower) {
    for (final k in _disruptionKeywordsZh) {
      if (zh.contains(k)) return true;
    }
    for (final k in _disruptionKeywordsEn) {
      if (enLower.contains(k)) return true;
    }
    return false;
  }

  static bool _matchesLine(TrafficNewsItem item, MtrLineMetadata line) {
    // Status '4' = resolved / 已恢復正常
    if (item.statusCode == '4') return false;
    final zh = item.chinText;
    final en = item.engText.toLowerCase();
    if (zh.contains('已回復正常') ||
        zh.contains('已恢復正常') ||
        en.contains('resumed normal') ||
        en.contains('back to normal')) {
      return false;
    }
    // B2: Must contain BOTH a line mention AND a disruption keyword to avoid false alerts.
    if (!_hasDisruptionKeyword(zh, en)) return false;

    for (final k in line.keywordsZh) {
      if (zh.contains(k)) return true;
    }
    for (final k in line.keywordsEn) {
      if (en.contains(k)) return true;
    }
    // Generic MTR network-wide disruption message
    final isGenericMtr =
        (zh.contains('港鐵全線') || zh.contains('港鐵各線') || en.contains('all mtr lines'));
    return isGenericMtr;
  }

  static List<MtrLineStatusReport> evaluate({
    required List<TrafficNewsItem> newsItems,
    DateTime? nowHk,
  }) {
    final hk = nowHk ?? DateTime.now().toUtc().add(const Duration(hours: 8));
    return allLines.map((line) {
      final matched =
          newsItems.where((n) => _matchesLine(n, line)).toList(growable: false);
      final MtrLineServiceState state;
      if (matched.isNotEmpty) {
        state = MtrLineServiceState.alert;
      } else if (!isWithinServiceHours(line, hk)) {
        state = MtrLineServiceState.closed;
      } else {
        state = MtrLineServiceState.normal;
      }
      return MtrLineStatusReport(
        line: line,
        state: state,
        alerts: matched,
      );
    }).toList(growable: false);
  }
}
