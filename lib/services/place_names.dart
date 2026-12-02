import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

class _PlaceNameEntry {
  final String display;
  final bool isCircular;
  final String? via;
  final String area;

  const _PlaceNameEntry({
    required this.display,
    required this.isCircular,
    this.via,
    required this.area,
  });
}

/// Display-only place name simplification service.
///
/// Reads `assets/place_display_names.json` once at startup and falls back to
/// deterministic rules for any name not in the JSON. Never used for routing,
/// deduplication, API matching, or cache keys.
class PlaceNames {
  PlaceNames._();
  static final PlaceNames instance = PlaceNames._();

  bool _loaded = false;
  final Map<String, _PlaceNameEntry> _jsonEntries = {};
  final Set<String> _useBase = {};
  final Map<String, _PlaceNameEntry> _cache = {};

  Future<void> load() async {
    if (_loaded) return;
    try {
      final raw = await rootBundle.loadString('assets/place_display_names.json');
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      loadFromJson(decoded);
    } catch (e) {
      debugPrint('[PlaceNames] load failed, using fallback rules: $e');
    }
    _loaded = true;
  }

  @visibleForTesting
  void loadFromJson(Map<String, dynamic> decoded) {
    _jsonEntries.clear();
    _useBase.clear();
    _cache.clear();

    final useBaseList = decoded['useBase'] as List<dynamic>?;
    if (useBaseList != null) {
      for (final item in useBaseList) {
        final s = item.toString().trim();
        if (s.isNotEmpty) _useBase.add(s);
      }
    }

    final namesMap = decoded['names'] as Map<String, dynamic>?;
    if (namesMap != null) {
      for (final entry in namesMap.entries) {
        final orig = entry.key;
        final val = entry.value;
        if (val is Map<String, dynamic>) {
          final d = (val['d'] ?? '').toString();
          final c = val['c'] == 1 || val['c'] == true;
          final v = val['v']?.toString();
          final a = (val['a'] ?? '').toString();
          _jsonEntries[orig] = _PlaceNameEntry(
            display: d.isNotEmpty ? d : _computeFallback(orig).display,
            isCircular: c || orig.contains('循環'),
            via: (v != null && v.isNotEmpty) ? v : null,
            area: a.isNotEmpty ? a : _computeArea(d.isNotEmpty ? d : orig),
          );
        }
      }
    }
    _loaded = true;
  }

  String display(String original) {
    if (original.isEmpty) return original;
    return _resolve(original).display;
  }

  bool isCircularLabel(String original) {
    if (original.isEmpty) return false;
    return _resolve(original).isCircular;
  }

  String? via(String original) {
    if (original.isEmpty) return null;
    return _resolve(original).via;
  }

  String area(String original) {
    if (original.isEmpty) return '';
    return _resolve(original).area;
  }

  _PlaceNameEntry _resolve(String original) {
    final cached = _cache[original];
    if (cached != null) return cached;

    final jsonEntry = _jsonEntries[original];
    if (jsonEntry != null) {
      final resolved = _applyUseBase(original, jsonEntry);
      _cache[original] = resolved;
      return resolved;
    }

    final fallback = _applyUseBase(original, _computeFallback(original));
    _cache[original] = fallback;
    return fallback;
  }

  _PlaceNameEntry _applyUseBase(String original, _PlaceNameEntry entry) {
    if (_useBase.isEmpty) return entry;
    final base = _stripTrailingTerminal(entry.display);
    if (base.isNotEmpty &&
        base != entry.display &&
        (_useBase.contains(base) || _useBase.contains(entry.display))) {
      return _PlaceNameEntry(
        display: base,
        isCircular: entry.isCircular,
        via: entry.via,
        area: entry.area,
      );
    }
    return entry;
  }

  static String _stripTrailingTerminal(String s) {
    return s
        .replaceAll(
            RegExp(r'(公共運輸交匯處|巴士總站|總站|站)$'), '')
        .trim();
  }

  static String clean(String s) {
    // Normalize common fullwidth punctuation (NFKC subset for HK transit names)
    var out = s
        .replaceAll('（', '(')
        .replaceAll('）', ')')
        .replaceAll('：', ':')
        .replaceAll('　', ' ');
    // Remove spaces around '(' and ')'
    out = out.replaceAll(RegExp(r'\s*\(\s*'), '(');
    out = out.replaceAll(RegExp(r'\s*\)\s*'), ')');
    // Collapse multiple spaces and trim
    out = out.replaceAll(RegExp(r'\s+'), ' ').trim();
    return out;
  }

  static String _computeArea(String displayStr) {
    final idx = displayStr.indexOf('(');
    final raw = idx == -1 ? displayStr : displayStr.substring(0, idx);
    return clean(raw);
  }

  /// Cleans raw `|` alternate-name separators in ferry route/stop display strings
  /// without mutating underlying DB keys.
  static String cleanFerryDisplay(String raw) {
    if (!raw.contains('|')) return raw;
    if (raw.contains('-')) {
      return raw.split('-').map(_cleanFerryPipeSegment).join('-');
    }
    return _cleanFerryPipeSegment(raw);
  }

  static String _cleanFerryPipeSegment(String seg) {
    if (!seg.contains('|')) return seg.trim();
    final parts = seg
        .split('|')
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '';
    if (parts.length == 1) return parts.first;
    final first = parts[0];
    final second = parts[1];
    if (second.startsWith(first) && first.length <= 4) {
      return second;
    }
    return first;
  }

  static _PlaceNameEntry _computeFallback(String original) {
    final cleaned = clean(cleanFerryDisplay(original));
    final isCirc = original.contains('循環');

    final viaParts = <String>[];
    final viaRegex = RegExp(r'\(經([^)]*)\)');
    for (final m in viaRegex.allMatches(cleaned)) {
      var text = (m.group(1) ?? '').trim();
      if (text.startsWith(':') || text.startsWith('：')) {
        text = text.substring(1).trim();
      }
      if (text.isNotEmpty) {
        viaParts.add(text);
      }
    }

    var disp = cleaned
        .replaceAll(RegExp(r'\(循環線?\)'), '')
        .replaceAll(viaRegex, '');
    disp = clean(disp);
    if (disp.isEmpty) {
      disp = cleaned;
    }

    return _PlaceNameEntry(
      display: disp,
      isCircular: isCirc,
      via: viaParts.isEmpty ? null : viaParts.join('、'),
      area: _computeArea(disp),
    );
  }
}
