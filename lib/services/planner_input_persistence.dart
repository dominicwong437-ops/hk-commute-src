import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/transit_models.dart';
import 'app_prefs.dart';
import 'transit_database.dart';

/// Immutable snapshot of persisted planner inputs (schema v1).
class PlannerInputsSnapshot {
  static const int currentSchemaVersion = 1;
  static const Set<String> validSortKeys = {
    'less_walk',
    'cheapest',
    'fastest',
    'transfers',
  };

  final int schemaVersion;
  final bool useCurrentLocation;
  final TransitPlace? origin;
  final TransitPlace? dest;
  final DateTime? customDepartureHk;
  final PaymentMethod paymentMethod;
  final PassengerType passengerType;
  final double searchRadiusMeters;
  final Set<TransportMode> enabledModes;
  final String sortBy;

  const PlannerInputsSnapshot({
    this.schemaVersion = currentSchemaVersion,
    required this.useCurrentLocation,
    required this.origin,
    required this.dest,
    required this.customDepartureHk,
    required this.paymentMethod,
    required this.passengerType,
    required this.searchRadiusMeters,
    required this.enabledModes,
    required this.sortBy,
  });

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'useCurrentLocation': useCurrentLocation,
        // Never persist raw GPS coordinates when origin is current location.
        'origin': (!useCurrentLocation && origin != null)
            ? AppPrefs.placeToJson(origin!)
            : null,
        'dest': dest != null ? AppPrefs.placeToJson(dest!) : null,
        'departureMode': customDepartureHk == null ? 'now' : 'custom',
        'customDepartureIso': customDepartureHk?.toIso8601String(),
        'paymentMethod': paymentMethod.name,
        'passengerType': passengerType.name,
        'searchRadiusMeters': searchRadiusMeters,
        'enabledModes': enabledModes.map((m) => m.name).toList(),
        'sortBy': sortBy,
      };

  static TransitPlace? _parsePlace(dynamic raw) {
    if (raw is! Map) return null;
    try {
      final map = Map<String, dynamic>.from(raw);
      final lat = (map['lat'] as num?)?.toDouble();
      final lng = (map['lng'] as num?)?.toDouble();
      final zh = (map['zh'] ?? '').toString().trim();
      final en = (map['en'] ?? '').toString().trim();
      if (lat == null ||
          lng == null ||
          lat.isNaN ||
          lng.isNaN ||
          (zh.isEmpty && en.isEmpty)) {
        return null;
      }
      return AppPrefs.placeFromJson(map);
    } catch (_) {
      return null;
    }
  }

  /// Parses a JSON map into a [PlannerInputsSnapshot].
  /// Returns `null` if the schema version is missing/unknown or data is corrupt.
  static PlannerInputsSnapshot? fromJson(
    Map<String, dynamic> map, {
    DateTime? nowHk,
  }) {
    try {
      final ver = (map['schemaVersion'] as num?)?.toInt();
      if (ver != currentSchemaVersion) return null;

      final useCurrentLoc = map['useCurrentLocation'] == true;
      final origin = useCurrentLoc ? null : _parsePlace(map['origin']);
      final dest = _parsePlace(map['dest']);

      DateTime? customDep;
      final depMode = (map['departureMode'] ?? 'now').toString();
      if (depMode == 'custom') {
        final iso = map['customDepartureIso']?.toString();
        if (iso != null && iso.isNotEmpty) {
          final parsed = DateTime.tryParse(iso);
          final refNow = nowHk ?? TransitDatabase.nowHongKong();
          if (parsed != null && parsed.isAfter(refNow)) {
            customDep = parsed;
          }
        }
      }

      final payName = map['paymentMethod']?.toString();
      final paymentMethod = PaymentMethod.values.firstWhere(
        (e) => e.name == payName,
        orElse: () => PaymentMethod.octopus,
      );

      final passName = map['passengerType']?.toString();
      final passengerType = PassengerType.values.firstWhere(
        (e) => e.name == passName,
        orElse: () => PassengerType.adult,
      );

      final rawRadius = (map['searchRadiusMeters'] as num?)?.toDouble() ?? 400.0;
      final searchRadiusMeters =
          rawRadius.isNaN ? 400.0 : rawRadius.clamp(150.0, 1000.0).toDouble();

      final Set<TransportMode> enabledModes;
      final rawModes = map['enabledModes'];
      if (rawModes is List) {
        enabledModes = {};
        for (final item in rawModes) {
          final name = item?.toString();
          for (final m in TransportMode.values) {
            if (m.name == name) {
              enabledModes.add(m);
              break;
            }
          }
        }
      } else {
        enabledModes = Set<TransportMode>.from(kDefaultEnabledTransitModes);
      }

      final rawSort = map['sortBy']?.toString() ?? 'less_walk';
      final sortBy = validSortKeys.contains(rawSort) ? rawSort : 'less_walk';

      return PlannerInputsSnapshot(
        schemaVersion: currentSchemaVersion,
        useCurrentLocation: useCurrentLoc,
        origin: origin,
        dest: dest,
        customDepartureHk: customDep,
        paymentMethod: paymentMethod,
        passengerType: passengerType,
        searchRadiusMeters: searchRadiusMeters,
        enabledModes: enabledModes,
        sortBy: sortBy,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Versioned persistence store for planner inputs backed by [SharedPreferences].
class PlannerInputPersistence {
  PlannerInputPersistence._();
  static final PlannerInputPersistence instance = PlannerInputPersistence._();

  static const String keyPrefix = 'hk_commute_planner_inputs_';
  static const String storageKey =
      '${keyPrefix}v${PlannerInputsSnapshot.currentSchemaVersion}';
  static const Duration debounceDuration = Duration(milliseconds: 300);

  SharedPreferences? _prefs;
  PlannerInputsSnapshot? _cached;
  bool _preloaded = false;
  Timer? _debounceTimer;
  PlannerInputsSnapshot? _pendingSave;

  PlannerInputsSnapshot? get cachedSnapshot => _cached;
  bool get isPreloaded => _preloaded;

  @visibleForTesting
  void resetForTesting() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _pendingSave = null;
    _prefs = null;
    _cached = null;
    _preloaded = false;
  }

  Future<SharedPreferences?> _getPrefs() async {
    if (_prefs != null) return _prefs;
    try {
      _prefs = await SharedPreferences.getInstance();
      return _prefs;
    } catch (_) {
      return null;
    }
  }

  /// Loads persisted planner inputs into memory before the first build.
  Future<PlannerInputsSnapshot?> preload({DateTime? nowHk}) async {
    try {
      final sp = await _getPrefs();
      final raw = sp?.getString(storageKey);
      if (raw == null || raw.isEmpty) {
        _cached = null;
      } else {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          _cached = PlannerInputsSnapshot.fromJson(decoded, nowHk: nowHk);
        } else {
          _cached = null;
        }
      }
    } catch (_) {
      _cached = null;
    }
    _preloaded = true;
    return _cached;
  }

  /// Schedules a debounced (300 ms) save of [snapshot].
  void scheduleSave(PlannerInputsSnapshot snapshot) {
    _cached = snapshot;
    _pendingSave = snapshot;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounceDuration, () {
      final toWrite = _pendingSave;
      _pendingSave = null;
      if (toWrite != null) {
        _writeNow(toWrite);
      }
    });
  }

  /// Immediately flushes any pending debounced save (e.g. on app pause).
  Future<void> flush() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final toWrite = _pendingSave ?? _cached;
    _pendingSave = null;
    if (toWrite != null) {
      await _writeNow(toWrite);
    }
  }

  /// Immediately writes [snapshot] to storage.
  Future<void> saveNow(PlannerInputsSnapshot snapshot) async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _pendingSave = null;
    _cached = snapshot;
    await _writeNow(snapshot);
  }

  Future<void> _writeNow(PlannerInputsSnapshot snapshot) async {
    try {
      final sp = await _getPrefs();
      if (sp == null) return;
      await sp.setString(storageKey, jsonEncode(snapshot.toJson()));
    } catch (_) {
      // Ignore storage write errors gracefully.
    }
  }

  /// Clears persisted planner inputs from storage and memory.
  Future<void> clear() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _pendingSave = null;
    _cached = null;
    try {
      final sp = await _getPrefs();
      await sp?.remove(storageKey);
    } catch (_) {
      // Ignore storage clear errors gracefully.
    }
  }

  static double _haversineMeters(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const r = 6371000.0;
    final p1 = lat1 * math.pi / 180.0;
    final p2 = lat2 * math.pi / 180.0;
    final dp = (lat2 - lat1) * math.pi / 180.0;
    final dl = (lng2 - lng1) * math.pi / 180.0;
    final a = math.sin(dp / 2) * math.sin(dp / 2) +
        math.cos(p1) * math.cos(p2) * math.sin(dl / 2) * math.sin(dl / 2);
    return 2 * r * math.asin(math.sqrt(a));
  }

  static const Map<String, String> defaultStopIdAliases = {
    // LRT zero-route LR0xx -> LRx
    'LR001': 'LR1',
    'LR010': 'LR10',
    'LR015': 'LR15',
    'LR020': 'LR20',
    'LR030': 'LR30',
    'LR040': 'LR40',
    'LR050': 'LR50',
    'LR060': 'LR60',
    'LR070': 'LR70',
    'LR075': 'LR75',
    'LR080': 'LR80',
    'LR090': 'LR90',
    // Ferry bare IDs -> FERRY_*
    '101101': 'FERRY_101101',
    '101107': 'FERRY_101107',
    '101109': 'FERRY_101109',
    // NLB 332 bare IDs -> NLB_*
    '1': 'NLB_1', '2': 'NLB_2', '3': 'NLB_3', '4': 'NLB_4', '5': 'NLB_5', '6': 'NLB_6',
    '7': 'NLB_7', '8': 'NLB_8', '9': 'NLB_9', '10': 'NLB_10', '11': 'NLB_11', '12': 'NLB_12',
    '13': 'NLB_13', '14': 'NLB_14', '15': 'NLB_15', '16': 'NLB_16', '17': 'NLB_17', '18': 'NLB_18',
    '19': 'NLB_19', '20': 'NLB_20', '21': 'NLB_21', '22': 'NLB_22', '23': 'NLB_23', '24': 'NLB_24',
    '25': 'NLB_25', '26': 'NLB_26', '27': 'NLB_27', '28': 'NLB_28', '30': 'NLB_30', '31': 'NLB_31',
    '32': 'NLB_32', '33': 'NLB_33', '34': 'NLB_34', '35': 'NLB_35', '36': 'NLB_36', '37': 'NLB_37',
    '38': 'NLB_38', '39': 'NLB_39', '40': 'NLB_40', '41': 'NLB_41', '42': 'NLB_42', '43': 'NLB_43',
    '44': 'NLB_44', '45': 'NLB_45', '46': 'NLB_46', '47': 'NLB_47', '48': 'NLB_48', '49': 'NLB_49',
    '51': 'NLB_51', '52': 'NLB_52', '53': 'NLB_53', '54': 'NLB_54', '55': 'NLB_55', '56': 'NLB_56',
    '57': 'NLB_57', '58': 'NLB_58', '59': 'NLB_59', '60': 'NLB_60', '62': 'NLB_62', '64': 'NLB_64',
    '65': 'NLB_65', '66': 'NLB_66', '67': 'NLB_67', '68': 'NLB_68', '69': 'NLB_69', '70': 'NLB_70',
    '71': 'NLB_71', '72': 'NLB_72', '73': 'NLB_73', '74': 'NLB_74', '76': 'NLB_76', '77': 'NLB_77',
    '78': 'NLB_78', '79': 'NLB_79', '80': 'NLB_80', '81': 'NLB_81', '83': 'NLB_83', '84': 'NLB_84',
    '88': 'NLB_88', '89': 'NLB_89', '90': 'NLB_90', '91': 'NLB_91', '92': 'NLB_92', '93': 'NLB_93',
    '94': 'NLB_94', '95': 'NLB_95', '96': 'NLB_96', '97': 'NLB_97', '98': 'NLB_98', '99': 'NLB_99',
    '100': 'NLB_100', '101': 'NLB_101', '102': 'NLB_102', '103': 'NLB_103', '104': 'NLB_104', '105': 'NLB_105',
    '106': 'NLB_106', '107': 'NLB_107', '108': 'NLB_108', '109': 'NLB_109', '110': 'NLB_110', '111': 'NLB_111',
    '112': 'NLB_112', '114': 'NLB_114', '115': 'NLB_115', '116': 'NLB_116', '117': 'NLB_117', '118': 'NLB_118',
    '120': 'NLB_120', '121': 'NLB_121', '122': 'NLB_122', '124': 'NLB_124', '125': 'NLB_125', '126': 'NLB_126',
    '127': 'NLB_127', '128': 'NLB_128', '129': 'NLB_129', '131': 'NLB_131', '132': 'NLB_132', '134': 'NLB_134',
    '135': 'NLB_135', '136': 'NLB_136', '137': 'NLB_137', '138': 'NLB_138', '139': 'NLB_139', '140': 'NLB_140',
    '141': 'NLB_141', '142': 'NLB_142', '143': 'NLB_143', '144': 'NLB_144', '145': 'NLB_145', '146': 'NLB_146',
    '147': 'NLB_147', '148': 'NLB_148', '149': 'NLB_149', '150': 'NLB_150', '151': 'NLB_151', '152': 'NLB_152',
    '153': 'NLB_153', '154': 'NLB_154', '155': 'NLB_155', '156': 'NLB_156', '157': 'NLB_157', '158': 'NLB_158',
    '159': 'NLB_159', '160': 'NLB_160', '161': 'NLB_161', '162': 'NLB_162', '163': 'NLB_163', '164': 'NLB_164',
    '165': 'NLB_165', '166': 'NLB_166', '167': 'NLB_167', '168': 'NLB_168', '169': 'NLB_169', '170': 'NLB_170',
    '171': 'NLB_171', '172': 'NLB_172', '173': 'NLB_173', '174': 'NLB_174', '175': 'NLB_175', '176': 'NLB_176',
    '178': 'NLB_178', '179': 'NLB_179', '181': 'NLB_181', '183': 'NLB_183', '184': 'NLB_184', '185': 'NLB_185',
    '186': 'NLB_186', '187': 'NLB_187', '188': 'NLB_188', '190': 'NLB_190', '191': 'NLB_191', '192': 'NLB_192',
    '193': 'NLB_193', '194': 'NLB_194', '195': 'NLB_195', '196': 'NLB_196', '197': 'NLB_197', '199': 'NLB_199',
    '200': 'NLB_200', '201': 'NLB_201', '203': 'NLB_203', '205': 'NLB_205', '206': 'NLB_206', '207': 'NLB_207',
    '221': 'NLB_221', '222': 'NLB_222', '224': 'NLB_224', '225': 'NLB_225', '226': 'NLB_226', '227': 'NLB_227',
    '228': 'NLB_228', '229': 'NLB_229', '230': 'NLB_230', '232': 'NLB_232', '233': 'NLB_233', '234': 'NLB_234',
    '235': 'NLB_235', '236': 'NLB_236', '237': 'NLB_237', '238': 'NLB_238', '239': 'NLB_239', '240': 'NLB_240',
    '241': 'NLB_241', '242': 'NLB_242', '243': 'NLB_243', '244': 'NLB_244', '245': 'NLB_245', '246': 'NLB_246',
    '247': 'NLB_247', '248': 'NLB_248', '249': 'NLB_249', '250': 'NLB_250', '251': 'NLB_251', '252': 'NLB_252',
    '253': 'NLB_253', '254': 'NLB_254', '255': 'NLB_255', '256': 'NLB_256', '257': 'NLB_257', '258': 'NLB_258',
    '259': 'NLB_259', '260': 'NLB_260', '261': 'NLB_261', '262': 'NLB_262', '263': 'NLB_263', '264': 'NLB_264',
    '265': 'NLB_265', '266': 'NLB_266', '269': 'NLB_269', '270': 'NLB_270', '271': 'NLB_271', '273': 'NLB_273',
    '274': 'NLB_274', '276': 'NLB_276', '277': 'NLB_277', '278': 'NLB_278', '279': 'NLB_279', '280': 'NLB_280',
    '282': 'NLB_282', '283': 'NLB_283', '284': 'NLB_284', '286': 'NLB_286', '287': 'NLB_287', '288': 'NLB_288',
    '289': 'NLB_289', '291': 'NLB_291', '292': 'NLB_292', '293': 'NLB_293', '294': 'NLB_294', '295': 'NLB_295',
    '297': 'NLB_297', '298': 'NLB_298', '299': 'NLB_299', '302': 'NLB_302', '303': 'NLB_303', '305': 'NLB_305',
    '306': 'NLB_306', '307': 'NLB_307', '308': 'NLB_308', '309': 'NLB_309', '310': 'NLB_310', '313': 'NLB_313',
    '315': 'NLB_315', '316': 'NLB_316', '317': 'NLB_317', '318': 'NLB_318', '319': 'NLB_319', '320': 'NLB_320',
    '321': 'NLB_321', '322': 'NLB_322', '324': 'NLB_324', '327': 'NLB_327', '328': 'NLB_328', '329': 'NLB_329',
    '330': 'NLB_330', '331': 'NLB_331', '332': 'NLB_332', '333': 'NLB_333', '334': 'NLB_334', '335': 'NLB_335',
    '338': 'NLB_338', '339': 'NLB_339', '340': 'NLB_340', '341': 'NLB_341', '342': 'NLB_342', '343': 'NLB_343',
    '349': 'NLB_349', '350': 'NLB_350', '351': 'NLB_351', '352': 'NLB_352', '353': 'NLB_353', '354': 'NLB_354',
    '355': 'NLB_355', '356': 'NLB_356', '357': 'NLB_357', '358': 'NLB_358', '359': 'NLB_359', '360': 'NLB_360',
    '361': 'NLB_361', '362': 'NLB_362', '363': 'NLB_363', '364': 'NLB_364', '365': 'NLB_365', '366': 'NLB_366',
    '367': 'NLB_367', '368': 'NLB_368', '369': 'NLB_369', '370': 'NLB_370', '371': 'NLB_371', '372': 'NLB_372',
    '373': 'NLB_373', '374': 'NLB_374', '375': 'NLB_375', '376': 'NLB_376', '377': 'NLB_377', '378': 'NLB_378',
    '379': 'NLB_379', '380': 'NLB_380', '381': 'NLB_381', '382': 'NLB_382', '383': 'NLB_383', '384': 'NLB_384',
    '385': 'NLB_385', '386': 'NLB_386', '387': 'NLB_387', '388': 'NLB_388', '389': 'NLB_389', '390': 'NLB_390',
    '391': 'NLB_391', '392': 'NLB_392',
  };

  static TransitPlace _preserveTitle(
    TransitPlace resolved,
    TransitPlace original,
  ) {
    if (original.nameZh.isNotEmpty && original.nameZh != resolved.nameZh) {
      return TransitPlace(
        id: resolved.id,
        nameZh: original.nameZh,
        nameEn: resolved.nameEn,
        lat: resolved.lat,
        lng: resolved.lng,
        category: resolved.category,
        subtitle: resolved.subtitle,
        dbStopIdx: resolved.dbStopIdx,
        isGps: resolved.isGps,
      );
    }
    return resolved;
  }

  /// Validates and resolves a persisted [TransitPlace] against [db].
  /// Never uses the saved `dbStopIdx` to identify a stop.
  static TransitPlace? resolveAgainstDatabase(
    TransitPlace? place,
    TransitDatabase db, {
    Map<String, String> aliasMap = defaultStopIdAliases,
  }) {
    if (place == null) return null;
    if (place.isGps) return null;
    if (!db.isLoaded) return place;

    final isStopCategoryOrId = place.category == PlaceCategory.mtr ||
        place.category == PlaceCategory.busStop ||
        place.category == PlaceCategory.minibusStop ||
        place.id.startsWith('stop-');
    if (!isStopCategoryOrId) {
      if (place.dbStopIdx != null) {
        return TransitPlace(
          id: place.id,
          nameZh: place.nameZh,
          nameEn: place.nameEn,
          lat: place.lat,
          lng: place.lng,
          category: place.category,
          subtitle: place.subtitle,
          dbStopIdx: null,
          isGps: place.isGps,
        );
      }
      return place;
    }

    final hasStopPrefix = place.id.startsWith('stop-');
    final isStopBacked = place.category == PlaceCategory.mtr ||
        place.category == PlaceCategory.busStop ||
        place.category == PlaceCategory.minibusStop ||
        place.dbStopIdx != null;
    final rawId = hasStopPrefix ? place.id.substring(5) : place.id;

    // 1. Alias map (old ID -> new ID, one hop only)
    final aliasedId = aliasMap[rawId];
    if (aliasedId != null) {
      final byAlias = db.getStopPlaceById(aliasedId);
      if (byAlias != null) return _preserveTitle(byAlias, place);
    }

    // 2. Exact ID
    final byId = db.getStopPlaceById(rawId);
    if (byId != null) return _preserveTitle(byId, place);

    // 3. Same nameZh within 50 m (nearest wins), only for stop-backed places
    if (isStopBacked && place.nameZh.isNotEmpty) {
      DbStop? nearest;
      double nearestDist = 50.000001;
      for (final s in db.stops) {
        if (s.nameZh == place.nameZh) {
          final d = _haversineMeters(
            place.lat,
            place.lng,
            s.lat,
            s.lng,
          );
          if (d < nearestDist) {
            nearestDist = d;
            nearest = s;
          }
        }
      }
      if (nearest != null) {
        return _preserveTitle(
          TransitPlace.fromDbStop(
            nearest,
            routePreview: db.routePreviewForStop(nearest.idx),
          ),
          place,
        );
      }
    }

    // 4. Unresolved: keep saved name and coordinates as non-stop landmark
    return TransitPlace(
      id: place.id,
      nameZh: place.nameZh,
      nameEn: place.nameEn,
      lat: place.lat,
      lng: place.lng,
      category: PlaceCategory.landmark,
      subtitle: place.subtitle,
      dbStopIdx: null,
      isGps: place.isGps,
    );
  }
}
