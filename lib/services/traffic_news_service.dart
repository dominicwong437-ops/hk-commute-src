import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'app_prefs.dart';

class TrafficNewsItem {
  final String msgId;
  final String statusCode; // 1=新消息, 2=更新, 3=通告, 4=已解決
  final String chinText;
  final String engText;
  final String rawDate;
  final DateTime? hkDateTime;
  final int? ageMinutes;
  final bool isTodayWithin4Hours;

  const TrafficNewsItem({
    required this.msgId,
    required this.statusCode,
    required this.chinText,
    required this.engText,
    required this.rawDate,
    this.hkDateTime,
    this.ageMinutes,
    required this.isTodayWithin4Hours,
  });

  String get statusLabel {
    switch (statusCode) {
      case '1':
        return '突發新消息';
      case '2':
        return '最新更新';
      case '3':
        return '特別通告';
      case '4':
        return '已恢復正常';
      default:
        return '交通消息';
    }
  }

  String get ageText {
    final m = ageMinutes;
    if (m == null) return rawDate;
    if (m <= 1) return '剛剛';
    if (m < 60) return '$m 分鐘前';
    final h = m ~/ 60;
    final rem = m % 60;
    if (h < 24) return rem == 0 ? '$h 小時前' : '$h 小時 $rem 分鐘前';
    return '${h ~/ 24} 日前';
  }
}

class TrafficNewsFetchResult {
  final List<TrafficNewsItem> last4HoursToday;
  final List<TrafficNewsItem> allActive;
  final DateTime fetchedAtHk;
  final String? error;

  const TrafficNewsFetchResult({
    required this.last4HoursToday,
    required this.allActive,
    required this.fetchedAtHk,
    this.error,
  });
}

/// Official Hong Kong Transport Department (運輸署) Special Traffic News Service
/// Source: https://resource.data.one.gov.hk/td/tc/specialtrafficnews.xml
class TrafficNewsService {
  static const String _xmlUrl =
      'https://resource.data.one.gov.hk/td/tc/specialtrafficnews.xml';

  static http.Client _client = http.Client();

  @visibleForTesting
  static void setHttpClientForTesting(http.Client? client) {
    _client = client ?? http.Client();
  }

  static TrafficNewsFetchResult? _cached;
  static DateTime? _cachedAt;

  static bool get hasCache => _cached != null;

  static int estimateCacheBytes() {
    final c = _cached;
    if (c == null) return 0;
    int bytes = 128;
    for (final item in c.allActive) {
      bytes += (item.chinText.length + item.engText.length + item.rawDate.length) * 2 + 64;
    }
    return bytes;
  }

  static void clearCache() {
    _cached = null;
    _cachedAt = null;
  }

  static DateTime _nowHk() => DateTime.now().toUtc().add(const Duration(hours: 8));

  static Future<TrafficNewsFetchResult> fetchSpecialTrafficNews({
    bool forceRefresh = false,
  }) async {
    final ttlMin = AppPrefs.instance.ecoDataSaver ? 30 : 10;
    if (!forceRefresh &&
        _cached != null &&
        _cachedAt != null &&
        _cached!.error == null &&
        DateTime.now().difference(_cachedAt!).inMinutes < ttlMin) {
      return _cached!;
    }

    final nowHk = _nowHk();
    try {
      final resp = await _client
          .get(Uri.parse(_xmlUrl))
          .timeout(const Duration(seconds: 9));
      if (resp.statusCode != 200) {
        return TrafficNewsFetchResult(
          last4HoursToday: const [],
          allActive: const [],
          fetchedAtHk: nowHk,
          error: '運輸署伺服器回應錯誤 (HTTP ${resp.statusCode})',
        );
      }

      final xml = utf8.decode(resp.bodyBytes, allowMalformed: true);
      final msgRegex = RegExp(r'<message>([\s\S]*?)</message>');
      final all = <TrafficNewsItem>[];

      for (final match in msgRegex.allMatches(xml)) {
        final block = match.group(1) ?? '';
        final msgId = _extractTag(block, 'msgID');
        final status = _extractTag(block, 'CurrentStatus');
        final chin = _cleanText(_extractTag(block, 'ChinText'));
        final eng = _cleanText(_extractTag(block, 'EngText'));
        final rawDate = _extractTag(block, 'ReferenceDate').trim();
        if (chin.isEmpty && eng.isEmpty) continue;

        final parsedDt = _parseHkDate(rawDate);
        int? ageMin;
        bool within4hToday = false;
        if (parsedDt != null) {
          ageMin = nowHk.difference(parsedDt).inMinutes;
          within4hToday = ageMin >= -5 && ageMin <= 240;
        }

        all.add(TrafficNewsItem(
          msgId: msgId,
          statusCode: status,
          chinText: chin,
          engText: eng,
          rawDate: rawDate,
          hkDateTime: parsedDt,
          ageMinutes: ageMin,
          isTodayWithin4Hours: within4hToday,
        ));
      }

      // Sort active news first (statusCode != '4'), resolved ('4') at the end, newest-first within each group
      all.sort((a, b) {
        final aResolved = a.statusCode == '4' ? 1 : 0;
        final bResolved = b.statusCode == '4' ? 1 : 0;
        if (aResolved != bResolved) return aResolved.compareTo(bResolved);
        final da = a.hkDateTime ?? DateTime(2000);
        final db = b.hkDateTime ?? DateTime(2000);
        return db.compareTo(da);
      });

      final recent = all.where((e) => e.isTodayWithin4Hours).toList();
      final result = TrafficNewsFetchResult(
        last4HoursToday: recent,
        allActive: all,
        fetchedAtHk: nowHk,
      );
      _cached = result;
      _cachedAt = DateTime.now();
      return result;
    } catch (e) {
      return TrafficNewsFetchResult(
        last4HoursToday: const [],
        allActive: const [],
        fetchedAtHk: nowHk,
        error: '未能連接運輸署特別交通消息：$e',
      );
    }
  }

  static String _extractTag(String block, String tag) {
    final m = RegExp('<$tag>([\\s\\S]*?)</$tag>').firstMatch(block);
    return (m?.group(1) ?? '').trim();
  }

  static String _cleanText(String s) {
    var out = s.replaceAllMapped(
      RegExp(r'<!\[CDATA\[([\s\S]*?)\]\]>'),
      (m) => m.group(1) ?? '',
    );
    out = out
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&quot;', '"')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
          final code = int.tryParse(m.group(1)!, radix: 16);
          return code != null ? String.fromCharCode(code) : m.group(0)!;
        })
        .replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
          final code = int.tryParse(m.group(1)!);
          return code != null ? String.fromCharCode(code) : m.group(0)!;
        })
        .replaceAll('&amp;', '&')
        .replaceAll(RegExp(r'\r\n?'), '\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    return out;
  }

  /// Parses Transport Department HK timestamps such as:
  /// "2026/11/21 下午 10:14:24", "2026/11/21 上午 08:05:10", "2026/11/21 10:14:24 PM"
  static DateTime? _parseHkDate(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;

    // Pattern 1: YYYY/MM/DD (上午|下午)? HH:mm:ss (AM|PM)?
    final m = RegExp(
      r'(\d{4})[/\-](\d{1,2})[/\-](\d{1,2})\s*(上午|下午)?\s*(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(AM|PM)?',
      caseSensitive: false,
    ).firstMatch(s);
    if (m == null) return null;

    final year = int.parse(m.group(1)!);
    final month = int.parse(m.group(2)!);
    final day = int.parse(m.group(3)!);
    final zhMeridiem = m.group(4);
    var hour = int.parse(m.group(5)!);
    final minute = int.parse(m.group(6)!);
    final second = int.tryParse(m.group(7) ?? '0') ?? 0;
    final enMeridiem = m.group(8)?.toUpperCase();

    final isPm = zhMeridiem == '下午' || enMeridiem == 'PM';
    final isAm = zhMeridiem == '上午' || enMeridiem == 'AM';

    if (isPm && hour < 12) hour += 12;
    if (isAm && hour == 12) hour = 0;

    return DateTime.utc(year, month, day, hour, minute, second);
  }
}
