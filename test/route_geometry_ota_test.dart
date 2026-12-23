import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/remote_data_service.dart';
import 'package:hk_transit_app/services/route_geometry_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _gzipJson(Object obj) {
  return Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(obj))));
}

Map<String, List<List<double>>> _validGeometryMap({int count = 2501}) {
  final map = <String, List<List<double>>>{};
  for (var i = 0; i < count; i++) {
    map['KMB|${i + 1}|O|1|'] = [
      [22.3000, 114.1700],
      [22.3100, 114.1800],
    ];
  }
  return map;
}

class _FakeDecodeFailRemoteDataService extends RemoteDataService {
  _FakeDecodeFailRemoteDataService({required this.bytesToReturn});

  final Uint8List bytesToReturn;

  @override
  Future<Uint8List> loadBytes(
    String fileName, {
    required String bundledAssetPath,
    String? Function(Uint8List)? validator,
  }) async {
    return bytesToReturn;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('route_geom_ota_test_');
    RouteGeometryService.instance.resetForTest();
  });

  tearDown(() async {
    RouteGeometryService.instance.resetForTest();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('RouteGeometryService.validateGeometryBytes', () {
    test('accepts valid gzip JSON object within ±30% of 3572', () {
      final bytes = _gzipJson(_validGeometryMap(count: 2501));
      expect(RouteGeometryService.validateGeometryBytes(bytes), isNull);
    });

    test('rejects empty bytes', () {
      expect(
        RouteGeometryService.validateGeometryBytes(Uint8List(0)),
        isNotNull,
      );
    });

    test('rejects corrupt non-gzip bytes', () {
      final bytes = Uint8List.fromList(utf8.encode('not gzip data'));
      expect(RouteGeometryService.validateGeometryBytes(bytes), isNotNull);
    });

    test('rejects non-object JSON root', () {
      final bytes = _gzipJson([1, 2, 3]);
      expect(RouteGeometryService.validateGeometryBytes(bytes), isNotNull);
    });

    test('rejects key count below 2501 (-30% of 3572)', () {
      final bytes = _gzipJson(_validGeometryMap(count: 2500));
      expect(RouteGeometryService.validateGeometryBytes(bytes), isNotNull);
    });

    test('rejects key count above 4643 (+30% of 3572)', () {
      final bytes = _gzipJson(_validGeometryMap(count: 4644));
      expect(RouteGeometryService.validateGeometryBytes(bytes), isNotNull);
    });

    test('rejects line with fewer than 2 points', () {
      final map = _validGeometryMap(count: 2501);
      map['KMB|1|O|1|'] = [
        [22.3000, 114.1700],
      ];
      final bytes = _gzipJson(map);
      expect(RouteGeometryService.validateGeometryBytes(bytes), isNotNull);
    });

    test('rejects line with fewer than 2 valid numeric points', () {
      final map = <String, dynamic>{..._validGeometryMap(count: 2501)};
      map['KMB|1|O|1|'] = [
        [22.3000, 114.1700],
        ['bad', 'coord'],
      ];
      final bytes = _gzipJson(map);
      expect(RouteGeometryService.validateGeometryBytes(bytes), isNotNull);
    });

    test('rejects line with fewer than 2 points inside HK bounding box', () {
      final map = _validGeometryMap(count: 2501);
      map['KMB|1|O|1|'] = [
        [22.3000, 114.1700], // inside HK
        [23.1291, 113.2644], // Guangzhou (outside HK)
      ];
      final bytes = _gzipJson(map);
      expect(RouteGeometryService.validateGeometryBytes(bytes), isNotNull);
    });
  });

  group('RouteGeometryService OTA loading', () {
    test('loads valid OTA route_geometries.bin from verified cache', () async {
      final otaMap = _validGeometryMap(count: 2501);
      otaMap['0|OTA|O|1|'] = [
        [22.2800, 114.1580],
        [22.2850, 114.1620],
      ];
      final otaBytes = _gzipJson(otaMap);
      final sha = RemoteDataService.sha256Hex(otaBytes);

      final dataFile = File('${tempDir.path}/route_geometries.bin');
      dataFile.writeAsBytesSync(otaBytes);
      final metaFile = File('${tempDir.path}/route_geometries.bin.meta.json');
      metaFile.writeAsStringSync(jsonEncode({'version': 2, 'sha256': sha}));

      final svc = RemoteDataService(
        cacheDirProvider: () async => tempDir,
        httpClient: MockClient((_) async => http.Response('', 404)),
      );

      await RouteGeometryService.instance.ensureLoaded(remoteDataService: svc);

      expect(RouteGeometryService.instance.loadedRouteCount, 2502);
      final geom = RouteGeometryService.instance.getGeometry(
        const DbRoute(
          idx: 0,
          opCode: 0,
          mode: TransportMode.kmb,
          routeNo: 'OTA',
          bound: 'O',
          serviceType: '1',
          origZh: '',
          destZh: '',
          jtMin: 10,
          stopIndices: [],
          fares: [],
          gtfsId: '',
        ),
      );
      expect(geom, isNotNull);
      expect(geom!.length, 2);
      expect(geom.first.latitude, closeTo(22.2800, 1e-4));
    });

    test('falls back to bundled asset when OTA bytes fail decode', () async {
      final corruptSvc = _FakeDecodeFailRemoteDataService(
        bytesToReturn: Uint8List.fromList([0xde, 0xad, 0xbe, 0xef]),
      );

      await RouteGeometryService.instance
          .ensureLoaded(remoteDataService: corruptSvc);

      expect(RouteGeometryService.instance.loadedRouteCount, greaterThan(2000));
    });
  });

  group('Schema version 4 and bundled_data_versions.json', () {
    test('kDataSchemaVersion is 4 and bundled_data_versions has route_geometries.bin: 1', () async {
      expect(RemoteDataService.kDataSchemaVersion, 4);
      expect(RemoteDataService.supportedSchemaVersion, 4);

      final raw = await rootBundle.loadString('assets/bundled_data_versions.json');
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      expect(decoded['route_geometries.bin'], 1);
    });
  });

  group('Real asset and pre-ensureLoaded download path', () {
    test('validateGeometryBytes accepts real assets/route_geometries.bin', () async {
      final data = await rootBundle.load('assets/route_geometries.bin');
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      expect(RouteGeometryService.validateGeometryBytes(bytes), isNull);
    });

    test('checkForUpdates rejects invalid route_geometries.bin before ensureLoaded()', () async {
      // Do NOT call RouteGeometryService.instance.ensureLoaded() here.
      final badMap = _validGeometryMap(count: 2501);
      badMap['KMB|1|O|1|'] = [
        [22.3000, 114.1700],
        [23.1291, 113.2644], // outside HK
      ];
      final badBytes = _gzipJson(badMap);
      final badSha = RemoteDataService.sha256Hex(badBytes);

      final manifest = jsonEncode({
        'schemaVersion': 4,
        'manifestVersion': 1,
        'files': {
          'route_geometries.bin': {
            'version': 2,
            'sha256': badSha,
            'url': 'route_geometries.bin',
            'size': badBytes.length,
          },
        },
      });

      final svc = RemoteDataService(
        cacheDirProvider: () async => tempDir,
        allowUnsignedForDebug: true,
        isReleaseModeOverride: false,
        baseUrlOverride: 'https://example.invalid/',
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('manifest.json')) {
            return http.Response(manifest, 200);
          }
          if (req.url.path.endsWith('route_geometries.bin')) {
            return http.Response.bytes(badBytes, 200);
          }
          return http.Response('', 404);
        }),
      );

      final result = await svc.checkForUpdates(force: true);
      expect(result, isNot(RemoteDataCheckResult.updated));
      expect(File('${tempDir.path}/route_geometries.bin').existsSync(), isFalse);
      final fileStatus = svc.fileStatuses['route_geometries.bin'];
      expect(fileStatus, isNotNull);
      expect(fileStatus!.lastRejection, contains('fewer than 2 points inside HK'));
    });
  });
}
