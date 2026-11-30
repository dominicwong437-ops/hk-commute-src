import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Persists the last 5 uncaught FlutterError / PlatformDispatcher errors to a
/// local file so release-build errors can be inspected in Settings -> 診斷 / 上次錯誤.
class ErrorDiagnosticsService {
  ErrorDiagnosticsService._();
  static final ErrorDiagnosticsService instance = ErrorDiagnosticsService._();

  static const String appVersion = '1.0.0';
  static const int maxEntries = 5;

  String currentTab = 'planning';
  int dataVersion = 0;
  String launchContext = 'cold_start';
  int? lastIndexBuildMs;
  final List<String> lastSearchTimings = [];
  String? lastSearchQuery;
  List<String> lastSearchTopResults = const [];
  String? lastFilteredOnlineQuery;
  final List<String> lastFilteredOnlineResults = [];

  void recordSearchTiming({required int localMs, int? onlineMs}) {
    final entry = onlineMs != null
        ? 'local=${localMs}ms, online=${onlineMs}ms'
        : 'local=${localMs}ms';
    lastSearchTimings.add(entry);
    while (lastSearchTimings.length > 10) {
      lastSearchTimings.removeAt(0);
    }
  }

  void recordLastSearchResults(String query, List<String> topLines) {
    lastSearchQuery = query;
    lastSearchTopResults = topLines.take(8).toList(growable: false);
  }

  void beginFilteredOnlineSearch(String query) {
    if (lastFilteredOnlineQuery != query) {
      lastFilteredOnlineResults.clear();
      lastFilteredOnlineQuery = query;
    }
  }

  void recordFilteredOnline(
    String name,
    String matchedPattern, {
    String? query,
  }) {
    if (query != null && lastFilteredOnlineQuery != query) {
      lastFilteredOnlineResults.clear();
      lastFilteredOnlineQuery = query;
    }
    lastFilteredOnlineResults.add('$name (matched: $matchedPattern)');
    while (lastFilteredOnlineResults.length > 20) {
      lastFilteredOnlineResults.removeAt(0);
    }
  }

  @visibleForTesting
  File Function()? logFileProviderForTest;

  File get _logFile =>
      logFileProviderForTest?.call() ??
      File('${Directory.systemTemp.path}/hk_commute_last_error.json');

  void markResumed() {
    launchContext = 'resumed';
  }

  void installHandlers() {
    final prevFlutterError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      recordError(details.exception, details.stack);
      prevFlutterError?.call(details);
    };

    PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      recordError(error, stack);
      return false;
    };
  }

  List<Map<String, dynamic>> _readEntriesSync() {
    try {
      if (!_logFile.existsSync()) return [];
      final decoded = jsonDecode(_logFile.readAsStringSync());
      if (decoded is List) {
        return decoded.whereType<Map<String, dynamic>>().toList();
      }
    } catch (_) {}
    return [];
  }

  void recordError(Object error, StackTrace? stack) {
    try {
      final entries = _readEntriesSync();
      entries.add({
        'timestamp': DateTime.now().toUtc().toIso8601String(),
        'version': appVersion,
        'tab': currentTab,
        'dataVersion': dataVersion,
        'context': launchContext,
        'error': error.toString(),
        'stack': stack?.toString() ?? '',
      });
      while (entries.length > maxEntries) {
        entries.removeAt(0);
      }
      _logFile.writeAsStringSync(jsonEncode(entries), flush: true);
    } catch (_) {
      // Never throw from error logger.
    }
  }

  Future<String?> readLastError() async {
    try {
      final entries = _readEntriesSync();
      if (entries.isEmpty) return null;
      final buf = StringBuffer();
      for (var i = entries.length - 1; i >= 0; i--) {
        final e = entries[i];
        buf.writeln('=== #${entries.length - i} ===');
        buf.writeln('Time: ${e['timestamp']}');
        buf.writeln('Version: ${e['version']} | Tab: ${e['tab']} | DataV: ${e['dataVersion']} | ${e['context']}');
        buf.writeln('Error: ${e['error']}');
        final st = (e['stack'] ?? '').toString();
        if (st.isNotEmpty) buf.writeln(st);
        buf.writeln();
      }
      return buf.toString().trim();
    } catch (_) {
      return null;
    }
  }

  Future<void> clearLastError() async {
    try {
      if (_logFile.existsSync()) {
        await _logFile.delete();
      }
    } catch (_) {}
  }
}
