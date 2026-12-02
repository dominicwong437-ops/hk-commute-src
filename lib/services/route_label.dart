import '../models/transit_models.dart';
import 'place_names.dart';

class ShortStopName {
  final String short;
  final String full;

  const ShortStopName({required this.short, required this.full});
}

class RouteTerminiLabels {
  final String shortOrig;
  final String shortDest;
  final String fullOrig;
  final String fullDest;

  const RouteTerminiLabels({
    required this.shortOrig,
    required this.shortDest,
    required this.fullOrig,
    required this.fullDest,
  });
}

class RouteLabel {
  RouteLabel._();

  static const List<String> _ferrySuffixes = [
    '(離島)',
    '（離島）',
    '渡輪碼頭',
    '公眾碼頭',
    '客運碼頭',
    '碼頭',
    '浮躉',
  ];

  static const List<String> _busCompactSuffixes = [
    '公共運輸交匯處',
    '巴士總站',
  ];

  static final RegExp _trailingHintRe = RegExp(
    r'^(.*?)(\((?:東|西|南|北|南丫島|西面泊位|東面泊位)\))$',
  );

  static bool _isBusOrMinibus(TransportMode mode) {
    switch (mode) {
      case TransportMode.kmb:
      case TransportMode.ctb:
      case TransportMode.lwb:
      case TransportMode.gmb:
      case TransportMode.kmbCtb:
      case TransportMode.mtrBus:
      case TransportMode.nlb:
        return true;
      case TransportMode.mtr:
      case TransportMode.lrt:
      case TransportMode.starFerry:
      case TransportMode.ferry:
      case TransportMode.tram:
      case TransportMode.walk:
        return false;
    }
  }

  static String _stripSuffixTable(String input, List<String> suffixes) {
    var out = input.trim();
    var changed = true;
    while (changed) {
      changed = false;
      for (final s in suffixes) {
        if (out.endsWith(s) && out.length > s.length) {
          out = out.substring(0, out.length - s.length).trim();
          changed = true;
          break;
        }
      }
    }
    return out;
  }

  /// Mode-specific display shortening for a stop/terminus name.
  /// Never mutates raw DB strings or lookup keys.
  /// Pass [compactList] = `false` in detail/header subtitles so bus/minibus
  /// names keep their full `巴士總站` / `公共運輸交匯處` suffixes.
  static ShortStopName shortStopName(
    String name,
    TransportMode mode, {
    bool compactList = true,
  }) {
    final full = PlaceNames.instance.display(name).trim();
    if (full.isEmpty) {
      return ShortStopName(short: name.trim(), full: name.trim());
    }

    if (mode == TransportMode.ferry || mode == TransportMode.starFerry) {
      var candidate = PlaceNames.clean(PlaceNames.cleanFerryDisplay(full));
      final hintMatch = _trailingHintRe.firstMatch(candidate);
      if (hintMatch != null) {
        final stem = (hintMatch.group(1) ?? '').trim();
        final hint = hintMatch.group(2) ?? '';
        final strippedStem = _stripSuffixTable(stem, _ferrySuffixes);
        if (strippedStem.isNotEmpty && strippedStem != stem) {
          candidate = '$strippedStem$hint';
        } else {
          candidate = _stripSuffixTable(candidate, _ferrySuffixes);
        }
      } else {
        candidate = _stripSuffixTable(candidate, _ferrySuffixes);
      }
      if (candidate.isEmpty || candidate == '渡輪') candidate = full;
      return ShortStopName(short: candidate, full: full);
    }

    if (_isBusOrMinibus(mode)) {
      if (!compactList) {
        return ShortStopName(short: full, full: full);
      }
      var candidate = _stripSuffixTable(full, _busCompactSuffixes);
      if (candidate.isEmpty) candidate = full;
      return ShortStopName(short: candidate, full: full);
    }

    // MTR / LRT / Tram / Walk: keep existing display convention unchanged.
    return ShortStopName(short: full, full: full);
  }

  /// Shortens a list of stops in the same route, falling back to `full` for
  /// any distinct stops whose shortened labels collide.
  static List<ShortStopName> shortStopNamesForRoute(
    List<String> names,
    TransportMode mode, {
    bool compactList = true,
  }) {
    final items = [
      for (final n in names)
        shortStopName(n, mode, compactList: compactList),
    ];
    final distinctFullByShort = <String, Set<String>>{};
    for (final it in items) {
      distinctFullByShort.putIfAbsent(it.short, () => <String>{}).add(it.full);
    }
    return [
      for (final it in items)
        (distinctFullByShort[it.short]!.length > 1)
            ? ShortStopName(short: it.full, full: it.full)
            : it,
    ];
  }

  /// Computes origin/destination display labels for a route, falling back to
  /// full names on non-circular routes if shortening makes both identical.
  static RouteTerminiLabels shortRouteTermini(
    DbRoute route, {
    bool compactList = true,
  }) {
    final orig = shortStopName(
      route.origZh,
      route.mode,
      compactList: compactList,
    );
    final dest = shortStopName(
      route.destZh,
      route.mode,
      compactList: compactList,
    );
    if (!route.isCircular && orig.short == dest.short && orig.full != dest.full) {
      return RouteTerminiLabels(
        shortOrig: orig.full,
        shortDest: dest.full,
        fullOrig: orig.full,
        fullDest: dest.full,
      );
    }
    return RouteTerminiLabels(
      shortOrig: orig.short,
      shortDest: dest.short,
      fullOrig: orig.full,
      fullDest: dest.full,
    );
  }
}
