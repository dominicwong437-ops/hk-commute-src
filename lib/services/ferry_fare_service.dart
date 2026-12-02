import 'dart:convert';
import '../models/transit_models.dart';
import 'remote_data_service.dart';

class FerryFareClass {
  final String name;
  final String dayType;
  final double? adult;
  final double? child;
  final double? elderly;
  final int? journeyMin;

  const FerryFareClass({
    required this.name,
    required this.dayType,
    this.adult,
    this.child,
    this.elderly,
    this.journeyMin,
  });

  factory FerryFareClass.fromJson(Map<String, dynamic> json) {
    return FerryFareClass(
      name: (json['name'] as String?) ?? 'Ordinary',
      dayType: (json['dayType'] as String?) ?? 'weekday',
      adult: (json['adult'] as num?)?.toDouble(),
      child: (json['child'] as num?)?.toDouble(),
      elderly: (json['elderly'] as num?)?.toDouble(),
      journeyMin: (json['journeyMin'] as num?)?.toInt(),
    );
  }
}

class FerryFareService {
  FerryFareService._();
  static final FerryFareService instance = FerryFareService._();

  bool _loaded = false;
  bool get isLoaded => _loaded;
  final Map<String, List<FerryFareClass>> _routes = {};

  /// Replaces loaded routes in memory for deterministic unit/widget tests.
  void loadForTesting(Map<String, List<FerryFareClass>> routes) {
    _loaded = true;
    _routes
      ..clear()
      ..addAll(routes);
  }

  final List<({DateTime effectiveFrom, Map<String, List<FerryFareClass>> routes})>
      _effectiveTables = [];

  /// Resets loaded state so the next ensureLoaded() reloads from asset.
  void resetForTesting() {
    _loaded = false;
    _routes.clear();
    _effectiveTables.clear();
  }

  static Map<String, List<FerryFareClass>> _parseRoutesMap(
    Map<String, dynamic> decoded,
  ) {
    final result = <String, List<FerryFareClass>>{};
    final routesMap = decoded['routes'] as Map<String, dynamic>? ?? const {};
    for (final entry in routesMap.entries) {
      final data = entry.value as Map<String, dynamic>;
      final classes = (data['classes'] as List<dynamic>? ?? const [])
          .map((e) => FerryFareClass.fromJson(e as Map<String, dynamic>))
          .toList();
      result[entry.key] = classes;
    }
    return result;
  }

  Future<void>? _loading;

  Future<void> ensureLoaded({RemoteDataService? remoteDataService}) {
    if (_loaded) return Future.value();
    if (_loading != null) return _loading!;
    _loading = _doLoad(remoteDataService: remoteDataService).whenComplete(() {
      _loading = null;
    });
    return _loading!;
  }

  Future<void> _doLoad({RemoteDataService? remoteDataService}) async {
    try {
      final loader = remoteDataService ?? RemoteDataService.instance;
      final raw = await loader.loadString(
        'ferry_fares.json',
        bundledAssetPath: 'assets/ferry_fares.json',
      );
      final decoded = jsonDecode(raw);
      if (decoded is List && decoded.isNotEmpty) {
        for (final item in decoded) {
          if (item is! Map<String, dynamic>) continue;
          final effStr = item['effectiveFrom']?.toString();
          final data = item['data'];
          if (effStr == null || data is! Map<String, dynamic>) continue;
          final effDate = DateTime.tryParse(effStr);
          if (effDate == null) continue;
          _effectiveTables.add((
            effectiveFrom: DateTime(effDate.year, effDate.month, effDate.day),
            routes: _parseRoutesMap(data),
          ));
        }
        _effectiveTables.sort((a, b) => a.effectiveFrom.compareTo(b.effectiveFrom));
      } else if (decoded is Map<String, dynamic>) {
        _routes.addAll(_parseRoutesMap(decoded));
      }
      _loaded = true;
    } catch (_) {
      // Fail-open if asset missing
    }
  }

  static List<String> dayTypeCandidates(DateTime hkTime, Set<String> holidays) {
    final yyyymmdd =
        '${hkTime.year.toString().padLeft(4, '0')}${hkTime.month.toString().padLeft(2, '0')}${hkTime.day.toString().padLeft(2, '0')}';
    if (hkTime.weekday == DateTime.sunday || holidays.contains(yyyymmdd)) {
      return const ['sun_ph', 'sat_sun_ph', 'daily'];
    }
    if (hkTime.weekday == DateTime.saturday) {
      return const ['sat', 'sat_sun_ph', 'mon_sat', 'weekday', 'daily'];
    }
    return const ['mon_fri', 'mon_sat', 'weekday', 'daily'];
  }

  List<FerryFareClass> getClasses(
    int opCode,
    String routeNo,
    String bound, {
    DateTime? hkTime,
  }) {
    final key = '${opCode}_${routeNo}_$bound';
    if (_effectiveTables.isNotEmpty) {
      final d = hkTime ?? DateTime.now();
      final targetDay = DateTime(d.year, d.month, d.day);
      Map<String, List<FerryFareClass>>? best;
      for (final table in _effectiveTables) {
        if (!table.effectiveFrom.isAfter(targetDay)) {
          best = table.routes;
        }
      }
      best ??= _effectiveTables.first.routes;
      return best[key] ?? const [];
    }
    return _routes[key] ?? const [];
  }

  List<String> getAvailableClassNames(
    int opCode,
    String routeNo,
    String bound, {
    required DateTime hkTime,
    required Set<String> holidays,
  }) {
    final candidates = dayTypeCandidates(hkTime, holidays);
    final all = getClasses(opCode, routeNo, bound, hkTime: hkTime);
    final names = <String>[];
    for (final c in all) {
      if (candidates.contains(c.dayType) && !names.contains(c.name)) {
        names.add(c.name);
      }
    }
    if (names.isEmpty) {
      for (final c in all) {
        if (!names.contains(c.name)) names.add(c.name);
      }
    }
    return names;
  }

  bool hasJourneyTimeData(int opCode, String routeNo, String bound) {
    return getClasses(opCode, routeNo, bound).any((c) => c.journeyMin != null);
  }

  /// Resolves the per-class journey time in minutes, or null if not specified
  /// for this route/class (in which case callers fall back to the route's single duration).
  int? resolveJourneyMin({
    required int opCode,
    required String routeNo,
    required String bound,
    required DateTime hkTime,
    required Set<String> holidays,
    String className = 'Ordinary',
  }) {
    final all = getClasses(opCode, routeNo, bound);
    if (all.isEmpty) return null;
    final candidates = dayTypeCandidates(hkTime, holidays);
    for (final dt in candidates) {
      for (final c in all) {
        if (c.name == className && c.dayType == dt && c.journeyMin != null) {
          return c.journeyMin;
        }
      }
    }
    for (final c in all) {
      if (c.name == className && c.journeyMin != null) {
        return c.journeyMin;
      }
    }
    return null;
  }

  /// Returns the default class for the given leg, date/day type, and sort mode.
  /// - When [preferFastest] is true: picks the class with minimum journey time;
  ///   ties broken by lowest adult fare.
  /// - Otherwise: picks the class with the lowest adult fare.
  /// Falls back to 'Ordinary' if no fare entries are found.
  String defaultClassName(
    int opCode,
    String routeNo,
    String bound, {
    DateTime? hkTime,
    Set<String> holidays = const {},
    bool preferFastest = false,
    int? fallbackJourneyMin,
  }) {
    final effectiveTime = hkTime ?? DateTime.now();
    final classes = getAvailableClassNames(
      opCode,
      routeNo,
      bound,
      hkTime: effectiveTime,
      holidays: holidays,
    );
    if (classes.isEmpty) return 'Ordinary';
    String bestClass = classes.first;
    int bestTime = 1 << 20;
    double bestFare = double.infinity;
    for (final c in classes) {
      final f = resolveFare(
            opCode: opCode,
            routeNo: routeNo,
            bound: bound,
            passengerType: PassengerType.adult,
            className: c,
            hkTime: effectiveTime,
            holidays: holidays,
          ) ??
          double.infinity;
      if (preferFastest) {
        final t = resolveJourneyMin(
              opCode: opCode,
              routeNo: routeNo,
              bound: bound,
              hkTime: effectiveTime,
              holidays: holidays,
              className: c,
            ) ??
            fallbackJourneyMin ??
            (1 << 19);
        if (t < bestTime || (t == bestTime && f < bestFare)) {
          bestTime = t;
          bestFare = f;
          bestClass = c;
        }
      } else {
        if (f < bestFare) {
          bestFare = f;
          bestClass = c;
        }
      }
    }
    return bestClass;
  }

  /// Returns the matched `dayType` string for the given route, class, HK time,
  /// and holidays. Used by both fare resolution and UI day-type labels.
  String? resolvedDayType({
    required int opCode,
    required String routeNo,
    required String bound,
    required DateTime hkTime,
    required Set<String> holidays,
    String className = 'Ordinary',
  }) {
    final all = getClasses(opCode, routeNo, bound);
    if (all.isEmpty) return null;
    final candidates = dayTypeCandidates(hkTime, holidays);
    for (final dt in candidates) {
      for (final c in all) {
        if (c.name == className && c.dayType == dt) {
          return c.dayType;
        }
      }
    }
    for (final dt in candidates) {
      for (final c in all) {
        if (c.dayType == dt) return c.dayType;
      }
    }
    return all.first.dayType;
  }

  /// Human-readable Chinese label for the resolved day type.
  static String dayTypeLabel(String? dayType) {
    switch (dayType) {
      case 'sun_ph':
      case 'sat_sun_ph':
        return '假日(星期日或公眾假期)';
      case 'sat':
        return '週六';
      default:
        return '平日';
    }
  }

  double? resolveFare({
    required int opCode,
    required String routeNo,
    required String bound,
    required DateTime hkTime,
    required Set<String> holidays,
    required PassengerType passengerType,
    String className = 'Ordinary',
    bool isJoyYou60to64 = false,
  }) {
    final all = getClasses(opCode, routeNo, bound);
    if (all.isEmpty) return null;
    final candidates = dayTypeCandidates(hkTime, holidays);
    FerryFareClass? match;
    for (final dt in candidates) {
      for (final c in all) {
        if (c.name == className && c.dayType == dt) {
          match = c;
          break;
        }
      }
      if (match != null) break;
    }
    match ??= all.firstWhere(
      (c) => candidates.contains(c.dayType),
      orElse: () => all.first,
    );
    if (isJoyYou60to64) {
      return match.adult;
    }
    switch (passengerType) {
      case PassengerType.adult:
      case PassengerType.student:
        return match.adult;
      case PassengerType.child:
        return match.child ?? (match.adult != null ? match.adult! * 0.5 : null);
      case PassengerType.elderly:
        return match.elderly ??
            (match.adult != null ? match.adult! * 0.5 : null);
    }
  }
}
