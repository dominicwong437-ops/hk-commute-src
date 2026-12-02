import 'dart:async';
import 'dart:convert';
import '../models/transit_models.dart';
import 'remote_data_service.dart';
import 'route_label.dart';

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

/// Schedule summary grouped by ferry vessel type (Ordinary vs Fast), combining
/// same-vessel seat classes (e.g. Ordinary & Deluxe) onto one entry.
class FerryVesselScheduleGroup {
  final String vesselClass;
  final String boatTypeLabel;
  final List<String> seatClasses;
  final String? seatClassSummary;
  final int? nextDepartureMin;
  final List<int> upcomingDepartures;
  final int? headwayMin;
  final String? headwayDisplay;
  final int? journeyMin;
  final int combinedDayMask;
  final bool operatesToday;
  final String? dayNote;

  const FerryVesselScheduleGroup({
    required this.vesselClass,
    required this.boatTypeLabel,
    required this.seatClasses,
    required this.seatClassSummary,
    required this.nextDepartureMin,
    this.upcomingDepartures = const [],
    required this.headwayMin,
    this.headwayDisplay,
    required this.journeyMin,
    required this.combinedDayMask,
    required this.operatesToday,
    required this.dayNote,
  });
}

class FerryFareService {
  FerryFareService._();
  static final FerryFareService instance = FerryFareService._();

  bool _loaded = false;
  bool get isLoaded => _loaded;
  final Map<String, List<FerryFareClass>> _routes = {};
  final Map<String, Map<String, List<List<dynamic>>>> _timetables = {};

  /// Replaces loaded routes (and optional per-class timetables) in memory for deterministic tests.
  void loadForTesting(
    Map<String, List<FerryFareClass>> routes, {
    Map<String, Map<String, List<List<dynamic>>>>? timetables,
  }) {
    _loaded = true;
    _effectiveTables.clear();
    _effectiveTimetables.clear();
    _routes
      ..clear()
      ..addAll(routes);
    _timetables.clear();
    if (timetables != null) {
      _timetables.addAll(timetables);
    }
  }

  final List<({DateTime effectiveFrom, Map<String, List<FerryFareClass>> routes})>
      _effectiveTables = [];
  final List<({DateTime effectiveFrom, Map<String, Map<String, List<List<dynamic>>>> timetables})>
      _effectiveTimetables = [];

  /// Resets loaded state so the next ensureLoaded() reloads from asset.
  void resetForTesting() {
    _loaded = false;
    _routes.clear();
    _timetables.clear();
    _effectiveTables.clear();
    _effectiveTimetables.clear();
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

  static Map<String, Map<String, List<List<dynamic>>>> _parseTimetablesMap(
    Map<String, dynamic> decoded,
  ) {
    final result = <String, Map<String, List<List<dynamic>>>>{};
    final routesMap = decoded['routes'] as Map<String, dynamic>? ?? const {};
    for (final entry in routesMap.entries) {
      final data = entry.value as Map<String, dynamic>;
      final ttRaw = data['timetables'];
      if (ttRaw is! Map<String, dynamic> || ttRaw.isEmpty) continue;
      final byClass = <String, List<List<dynamic>>>{};
      for (final clsEntry in ttRaw.entries) {
        final rawList = clsEntry.value;
        if (rawList is! List) continue;
        byClass[clsEntry.key] = rawList
            .whereType<List<dynamic>>()
            .map((e) => List<dynamic>.from(e))
            .toList();
      }
      if (byClass.isNotEmpty) {
        result[entry.key] = byClass;
      }
    }
    return result;
  }

  Future<void>? _loading;
  Zone? _loadingZone;

  Future<void> ensureLoaded({RemoteDataService? remoteDataService}) {
    if (_loaded) return Future.value();
    final curZone = Zone.current;
    if (_loading != null && identical(_loadingZone, curZone)) {
      return _loading!;
    }
    _loadingZone = curZone;
    late final Future<void> f;
    f = _doLoad(remoteDataService: remoteDataService).whenComplete(() {
      if (identical(_loading, f)) {
        _loading = null;
        _loadingZone = null;
      }
    });
    _loading = f;
    return f;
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
          final effDay = DateTime(effDate.year, effDate.month, effDate.day);
          _effectiveTables.add((
            effectiveFrom: effDay,
            routes: _parseRoutesMap(data),
          ));
          _effectiveTimetables.add((
            effectiveFrom: effDay,
            timetables: _parseTimetablesMap(data),
          ));
        }
        _effectiveTables.sort((a, b) => a.effectiveFrom.compareTo(b.effectiveFrom));
        _effectiveTimetables
            .sort((a, b) => a.effectiveFrom.compareTo(b.effectiveFrom));
      } else if (decoded is Map<String, dynamic>) {
        _routes.addAll(_parseRoutesMap(decoded));
        _timetables.addAll(_parseTimetablesMap(decoded));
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

  /// Ordinary and Deluxe are seating classes on the same Ordinary vessel.
  static String vesselClassFor(String className) =>
      className == 'Deluxe' ? 'Ordinary' : className;

  /// Human-readable vessel type for a ferry fare/seat class.
  static String boatTypeLabelForClass(String className) =>
      RouteLabel.boatTypeLabelForClass(className);

  Map<String, List<List<dynamic>>>? _routeTimetables(
    int opCode,
    String routeNo,
    String bound, {
    DateTime? hkTime,
  }) {
    final key = '${opCode}_${routeNo}_$bound';
    if (_effectiveTimetables.isNotEmpty) {
      final d = hkTime ?? DateTime.now();
      final targetDay = DateTime(d.year, d.month, d.day);
      Map<String, Map<String, List<List<dynamic>>>>? best;
      for (final table in _effectiveTimetables) {
        if (!table.effectiveFrom.isAfter(targetDay)) {
          best = table.timetables;
        }
      }
      best ??= _effectiveTimetables.first.timetables;
      return best[key];
    }
    return _timetables[key];
  }

  List<List<dynamic>> timetablesForClass(
    int opCode,
    String routeNo,
    String bound, {
    String className = 'Ordinary',
    DateTime? hkTime,
  }) {
    final byClass = _routeTimetables(opCode, routeNo, bound, hkTime: hkTime);
    if (byClass == null || byClass.isEmpty) return const [];
    return byClass[className] ??
        byClass[vesselClassFor(className)] ??
        const [];
  }

  bool hasTimetables(
    int opCode,
    String routeNo,
    String bound, {
    String className = 'Ordinary',
    DateTime? hkTime,
  }) =>
      timetablesForClass(
        opCode,
        routeNo,
        bound,
        className: className,
        hkTime: hkTime,
      ).isNotEmpty;

  bool hasMultipleVesselTimetables(
    int opCode,
    String routeNo,
    String bound, {
    DateTime? hkTime,
  }) {
    final byClass = _routeTimetables(opCode, routeNo, bound, hkTime: hkTime);
    if (byClass == null) return false;
    return (byClass['Ordinary']?.isNotEmpty ?? false) &&
        (byClass['Fast']?.isNotEmpty ?? false);
  }

  static int _dayBitForDate(DateTime dt, Set<String> holidays) {
    final yyyymmdd =
        '${dt.year.toString().padLeft(4, '0')}${dt.month.toString().padLeft(2, '0')}${dt.day.toString().padLeft(2, '0')}';
    if (holidays.contains(yyyymmdd) || dt.weekday == DateTime.sunday) {
      return 0;
    }
    return dt.weekday;
  }

  int? nextDepartureMinForClass({
    required int opCode,
    required String routeNo,
    required String bound,
    required DateTime hkTime,
    required Set<String> holidays,
    String className = 'Ordinary',
  }) {
    final ivs = timetablesForClass(
      opCode,
      routeNo,
      bound,
      className: className,
      hkTime: hkTime,
    );
    if (ivs.isEmpty) return null;
    final dayBit = _dayBitForDate(hkTime, holidays);
    final curMin = hkTime.hour * 60 + hkTime.minute;
    int? best;
    for (final iv in ivs) {
      if (iv.length < 5 || iv[4] is! List) continue;
      final mask = (iv[0] as num).toInt();
      if ((mask & (1 << dayBit)) == 0) continue;
      for (final raw in iv[4] as List) {
        if (raw is! num) continue;
        final m = raw.toInt();
        if (m >= curMin && (best == null || m < best)) {
          best = m;
        }
      }
    }
    if (curMin < 240) {
      final yDayBit =
          _dayBitForDate(hkTime.subtract(const Duration(days: 1)), holidays);
      for (final iv in ivs) {
        if (iv.length < 5 || iv[4] is! List) continue;
        final mask = (iv[0] as num).toInt();
        if ((mask & (1 << yDayBit)) == 0) continue;
        for (final raw in iv[4] as List) {
          if (raw is! num) continue;
          final m = raw.toInt();
          if (m >= 1440) {
            final wrapped = m - 1440;
            if (wrapped >= curMin && (best == null || wrapped < best)) {
              best = wrapped;
            }
          }
        }
      }
    }
    return best;
  }

  /// All sorted, deduplicated explicit `iv[4]` departure minutes matching
  /// [hkTime]'s day-of-week/holiday bitmask for [className].
  List<int> departuresTodayForClass({
    required int opCode,
    required String routeNo,
    required String bound,
    required DateTime hkTime,
    required Set<String> holidays,
    String className = 'Ordinary',
  }) {
    final ivs = timetablesForClass(
      opCode,
      routeNo,
      bound,
      className: className,
      hkTime: hkTime,
    );
    if (ivs.isEmpty) return const [];
    final dayBit = _dayBitForDate(hkTime, holidays);
    final set = <int>{};
    for (final iv in ivs) {
      if (iv.length < 5 || iv[4] is! List) continue;
      final mask = (iv[0] as num).toInt();
      if ((mask & (1 << dayBit)) == 0) continue;
      for (final raw in iv[4] as List) {
        if (raw is num) set.add(raw.toInt());
      }
    }
    if (set.isEmpty) return const [];
    return set.toList()..sort();
  }

  /// Sorted, deduplicated remaining departure minutes (`>= curMin`) today for
  /// [className], including wrapped overnight departures (`< 04:00`).
  List<int> upcomingDeparturesForClass({
    required int opCode,
    required String routeNo,
    required String bound,
    required DateTime hkTime,
    required Set<String> holidays,
    String className = 'Ordinary',
  }) {
    final curMin = hkTime.hour * 60 + hkTime.minute;
    final set = <int>{};
    for (final m in departuresTodayForClass(
      opCode: opCode,
      routeNo: routeNo,
      bound: bound,
      hkTime: hkTime,
      holidays: holidays,
      className: className,
    )) {
      if (m >= curMin) set.add(m);
    }
    if (curMin < 240) {
      final ivs = timetablesForClass(
        opCode,
        routeNo,
        bound,
        className: className,
        hkTime: hkTime,
      );
      final yDayBit =
          _dayBitForDate(hkTime.subtract(const Duration(days: 1)), holidays);
      for (final iv in ivs) {
        if (iv.length < 5 || iv[4] is! List) continue;
        final mask = (iv[0] as num).toInt();
        if ((mask & (1 << yDayBit)) == 0) continue;
        for (final raw in iv[4] as List) {
          if (raw is! num) continue;
          final m = raw.toInt();
          if (m >= 1440) {
            final wrapped = m - 1440;
            if (wrapped >= curMin) set.add(wrapped);
          }
        }
      }
    }
    if (set.isEmpty) return const [];
    return set.toList()..sort();
  }

  /// Returns `'約 N 分鐘一班'` ONLY when all consecutive departure gaps today
  /// are equal within 1 minute (or no explicit `iv[4]` list exists and a fixed
  /// `iv[3]` headway is present); otherwise returns `'HH:mm–HH:mm 每 min–max 分鐘一班'`.
  String? headwayDisplayForClass({
    required int opCode,
    required String routeNo,
    required String bound,
    required DateTime hkTime,
    required Set<String> holidays,
    String className = 'Ordinary',
    bool includeWindow = true,
  }) {
    final deps = departuresTodayForClass(
      opCode: opCode,
      routeNo: routeNo,
      bound: bound,
      hkTime: hkTime,
      holidays: holidays,
      className: className,
    );
    if (deps.length >= 2) {
      return DbRoute.formatExplicitScheduleGaps(
        deps,
        includeWindow: includeWindow,
      );
    }
    if (deps.isNotEmpty) return null;
    final hw = headwayMinForClass(
      opCode: opCode,
      routeNo: routeNo,
      bound: bound,
      hkTime: hkTime,
      holidays: holidays,
      className: className,
    );
    return hw != null ? '約 $hw 分鐘一班' : null;
  }

  int? waitMinutesForClass({
    required int opCode,
    required String routeNo,
    required String bound,
    required DateTime boardTime,
    required Set<String> holidays,
    String className = 'Ordinary',
  }) {
    final nextDep = nextDepartureMinForClass(
      opCode: opCode,
      routeNo: routeNo,
      bound: bound,
      hkTime: boardTime,
      holidays: holidays,
      className: className,
    );
    if (nextDep == null) return null;
    final curMin = boardTime.hour * 60 + boardTime.minute;
    return (nextDep - curMin).clamp(0, 1440);
  }

  int? headwayMinForClass({
    required int opCode,
    required String routeNo,
    required String bound,
    required DateTime hkTime,
    required Set<String> holidays,
    String className = 'Ordinary',
  }) {
    final ivs = timetablesForClass(
      opCode,
      routeNo,
      bound,
      className: className,
      hkTime: hkTime,
    );
    if (ivs.isEmpty) return null;
    final dayBit = _dayBitForDate(hkTime, holidays);
    final curMin = hkTime.hour * 60 + hkTime.minute;
    List<dynamic>? active;
    List<dynamic>? nextToday;
    List<dynamic>? firstToday;
    for (final iv in ivs) {
      if (iv.length < 3) continue;
      final mask = (iv[0] as num).toInt();
      if ((mask & (1 << dayBit)) == 0) continue;
      firstToday ??= iv;
      final first = (iv[1] as num).toInt();
      final last = (iv[2] as num).toInt();
      if (curMin >= first && curMin <= last) {
        active = iv;
        break;
      }
      if (first > curMin && nextToday == null) {
        nextToday = iv;
      }
    }
    final chosen = active ?? nextToday ?? firstToday;
    if (chosen == null) return null;
    if (chosen.length >= 4 && chosen[3] is num) {
      return (chosen[3] as num).toInt();
    }
    if (chosen.length >= 5 && chosen[4] is List) {
      final deps = (chosen[4] as List)
          .whereType<num>()
          .map((e) => e.toInt())
          .toList()
        ..sort();
      if (deps.length >= 2) {
        final diffs = <int>[
          for (var i = 1; i < deps.length; i++)
            if (deps[i] > deps[i - 1]) deps[i] - deps[i - 1],
        ]..sort();
        if (diffs.isNotEmpty) return diffs[diffs.length ~/ 2];
      }
    }
    return null;
  }

  /// Groups ferry timetables by vessel type (`Ordinary` vs `Fast`), keeping
  /// same-vessel seat classes (`普通位／豪華位同船`) on a single entry.
  List<FerryVesselScheduleGroup> vesselScheduleGroups({
    required int opCode,
    required String routeNo,
    required String bound,
    required DateTime hkTime,
    required Set<String> holidays,
  }) {
    final byClass = _routeTimetables(opCode, routeNo, bound, hkTime: hkTime);
    if (byClass == null || byClass.isEmpty) return const [];

    final nonEmptyKeys = [
      for (final entry in byClass.entries)
        if (entry.value.isNotEmpty) entry.key,
    ];
    if (nonEmptyKeys.isEmpty) return const [];

    final orderedKeys = <String>[
      if (nonEmptyKeys.contains('Ordinary')) 'Ordinary',
      if (nonEmptyKeys.contains('Fast')) 'Fast',
      for (final k in nonEmptyKeys)
        if (k != 'Ordinary' && k != 'Fast') k,
    ];

    final allClasses = getClasses(opCode, routeNo, bound, hkTime: hkTime);
    final availableToday = getAvailableClassNames(
      opCode,
      routeNo,
      bound,
      hkTime: hkTime,
      holidays: holidays,
    );
    final dayBit = _dayBitForDate(hkTime, holidays);

    final groups = <FerryVesselScheduleGroup>[];
    for (final vesselKey in orderedKeys) {
      final ivs = byClass[vesselKey]!;
      var combinedMask = 0;
      for (final iv in ivs) {
        if (iv.isEmpty || iv[0] is! num) continue;
        combinedMask |= (iv[0] as num).toInt();
      }

      final seatsToday = [
        for (final c in availableToday)
          if (vesselClassFor(c) == vesselKey) c,
      ];
      final seatsAll = [
        for (final c in allClasses)
          if (vesselClassFor(c.name) == vesselKey) c.name,
      ].toSet().toList();
      final seatClasses = seatsToday.isNotEmpty
          ? seatsToday
          : (seatsAll.isNotEmpty ? seatsAll : [vesselKey]);

      final hasOrdinary = seatClasses.contains('Ordinary');
      final hasDeluxe = seatClasses.contains('Deluxe');
      final seatClassSummary = (hasOrdinary && hasDeluxe)
          ? RouteLabel.ordinarySharedClassesNote
          : null;

      final nextDep = nextDepartureMinForClass(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: hkTime,
        holidays: holidays,
        className: vesselKey,
      );
      final hw = headwayMinForClass(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: hkTime,
        holidays: holidays,
        className: vesselKey,
      );
      final upcoming = upcomingDeparturesForClass(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: hkTime,
        holidays: holidays,
        className: vesselKey,
      );
      final hwDisplay = headwayDisplayForClass(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: hkTime,
        holidays: holidays,
        className: vesselKey,
      );
      final jm = resolveJourneyMin(
        opCode: opCode,
        routeNo: routeNo,
        bound: bound,
        hkTime: hkTime,
        holidays: holidays,
        className: seatClasses.first,
      );
      final operatesToday =
          combinedMask == 0 || (combinedMask & (1 << dayBit)) != 0 || nextDep != null;

      groups.add(
        FerryVesselScheduleGroup(
          vesselClass: vesselKey,
          boatTypeLabel: boatTypeLabelForClass(vesselKey),
          seatClasses: seatClasses,
          seatClassSummary: seatClassSummary,
          nextDepartureMin: nextDep,
          upcomingDepartures: upcoming,
          headwayMin: hw,
          headwayDisplay: hwDisplay,
          journeyMin: jm,
          combinedDayMask: combinedMask,
          operatesToday: operatesToday,
          dayNote: DbRoute.formatDayMask(combinedMask, omitDaily: true),
        ),
      );
    }
    return groups;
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
    final all = getClasses(opCode, routeNo, bound, hkTime: hkTime);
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
    final all = getClasses(opCode, routeNo, bound, hkTime: hkTime);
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
    final all = getClasses(opCode, routeNo, bound, hkTime: hkTime);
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
