import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/hk_gov_api.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await TransitDatabase.instance.ensureLoaded();
  });

  tearDown(() {
    HkGovApi.setHttpClientForTesting(null);
    HkGovApi.clearCache();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', null);
  });

  RouteLeg makeKmbCtbLeg({
    required String routeNo,
    required String bound,
    required String kmbStopId,
  }) {
    final db = TransitDatabase.instance;
    final stopIdx = db.stopIdToIdx[kmbStopId];
    return RouteLeg(
      mode: TransportMode.kmbCtb,
      routeNo: routeNo,
      routeDisplay: routeNo,
      bound: bound,
      serviceType: '1',
      stopId: kmbStopId,
      stopIdx: stopIdx,
      fromName: 'Test From',
      toName: 'Test To',
      stopsCount: 1,
      durationMin: 10,
      adultFare: 10.0,
      note: '',
    );
  }

  String ctbEtaJson(String dir, String etaIso) => jsonEncode({
        'data': [
          {'dir': dir, 'eta': etaIso, 'rmk_tc': ''}
        ]
      });

  const emptyEtaJson = '{"data":[]}';

  test('T1: mapped CTB ID absent from db.stops requests correct ID', () async {
    // Real entry from assets/ctb_joint_stop_map.json:
    // 101X|I|07521BB848913F74 -> ["003366", "O"] (003366 is absent from db.stops)
    final ctbEtaStopIds = <String>[];
    HkGovApi.setHttpClientForTesting(MockClient((req) async {
      final url = req.url.toString();
      final m = RegExp(r'/citybus/eta/CTB/([^/]+)/101X').firstMatch(url);
      if (m != null) {
        ctbEtaStopIds.add(m.group(1)!);
        if (m.group(1) == '003366') {
          return http.Response(
            ctbEtaJson('O', DateTime.now().add(const Duration(minutes: 10)).toIso8601String()),
            200,
          );
        }
      }
      return http.Response(emptyEtaJson, 200);
    }));

    final etas = await HkGovApi.fetchEtaForLeg(
      makeKmbCtbLeg(routeNo: '101X', bound: 'I', kmbStopId: '07521BB848913F74'),
      forceRefresh: true,
    );

    expect(ctbEtaStopIds, equals(['003366']));
    expect(etas.any((e) => e.operatorTag == '城巴'), isTrue);
  });

  test('T2: mapped ID and bound used even when distance matching picks opposite direction', () async {
    // Real entry from assets/ctb_joint_stop_map.json:
    // 101X|I|3CE7B5D1EBF9C5F7 -> ["001656", "O"]
    // 001656 is absent from db.stops; 001650 is in db.stops and only in opposite-direction list.
    final ctbEtaStopIds = <String>[];
    final usedBounds = <String>[];
    HkGovApi.setHttpClientForTesting(MockClient((req) async {
      final url = req.url.toString();
      if (url.contains('/citybus/route-stop/CTB/101X/outbound')) {
        return http.Response(
          jsonEncode({
            'data': [
              {'stop': '001152'},
              {'stop': '001656'},
              {'stop': '002977'},
            ]
          }),
          200,
        );
      }
      if (url.contains('/citybus/route-stop/CTB/101X/inbound')) {
        return http.Response(
          jsonEncode({
            'data': [
              {'stop': '002977'},
              {'stop': '001650'},
              {'stop': '001152'},
            ]
          }),
          200,
        );
      }
      final m = RegExp(r'/citybus/eta/CTB/([^/]+)/101X').firstMatch(url);
      if (m != null) {
        final sid = m.group(1)!;
        ctbEtaStopIds.add(sid);
        if (sid == '001656') {
          usedBounds.add('O');
          return http.Response(
            ctbEtaJson('O', DateTime.now().add(const Duration(minutes: 10)).toIso8601String()),
            200,
          );
        }
        if (sid == '001650') {
          usedBounds.add('I');
          return http.Response(
            ctbEtaJson('I', DateTime.now().add(const Duration(minutes: 10)).toIso8601String()),
            200,
          );
        }
      }
      return http.Response(emptyEtaJson, 200);
    }));

    final etas = await HkGovApi.fetchEtaForLeg(
      makeKmbCtbLeg(routeNo: '101X', bound: 'I', kmbStopId: '3CE7B5D1EBF9C5F7'),
      forceRefresh: true,
    );

    expect(ctbEtaStopIds, equals(['001656']));
    expect(usedBounds, equals(['O']));
    expect(etas.any((e) => e.operatorTag == '城巴'), isTrue);
  });

  test('T3: hit with empty CTB response does not fall back to distance matching', () async {
    final ctbEtaStopIds = <String>[];
    final routeStopUrls = <String>[];
    HkGovApi.setHttpClientForTesting(MockClient((req) async {
      final url = req.url.toString();
      if (url.contains('/citybus/route-stop/')) {
        routeStopUrls.add(url);
      }
      final m = RegExp(r'/citybus/eta/CTB/([^/]+)/101X').firstMatch(url);
      if (m != null) {
        ctbEtaStopIds.add(m.group(1)!);
      }
      return http.Response(emptyEtaJson, 200);
    }));

    await HkGovApi.fetchEtaForLeg(
      makeKmbCtbLeg(routeNo: '101X', bound: 'I', kmbStopId: '07521BB848913F74'),
      forceRefresh: true,
    );

    expect(ctbEtaStopIds, equals(['003366']));
    expect(routeStopUrls, isEmpty);
  });

  test('T4: same KMB stop on two routes with different mappings has no cache leak', () async {
    // Real entries from assets/ctb_joint_stop_map.json:
    // 914|I|0016BA6EDE99B8E3 -> ["002440", "O"]
    // 948|I|0016BA6EDE99B8E3 -> ["002440", "I"]
    final ctbEtaUrls = <String>[];
    HkGovApi.setHttpClientForTesting(MockClient((req) async {
      final url = req.url.toString();
      if (url.contains('/citybus/eta/CTB/')) {
        ctbEtaUrls.add(url);
      }
      if (url.contains('/citybus/eta/CTB/002440/914')) {
        return http.Response(
          ctbEtaJson('O', DateTime.now().add(const Duration(minutes: 10)).toIso8601String()),
          200,
        );
      }
      if (url.contains('/citybus/eta/CTB/002440/948')) {
        return http.Response(
          ctbEtaJson('I', DateTime.now().add(const Duration(minutes: 12)).toIso8601String()),
          200,
        );
      }
      return http.Response(emptyEtaJson, 200);
    }));

    final etas914 = await HkGovApi.fetchEtaForLeg(
      makeKmbCtbLeg(routeNo: '914', bound: 'I', kmbStopId: '0016BA6EDE99B8E3'),
      forceRefresh: true,
    );
    final etas948 = await HkGovApi.fetchEtaForLeg(
      makeKmbCtbLeg(routeNo: '948', bound: 'I', kmbStopId: '0016BA6EDE99B8E3'),
      forceRefresh: true,
    );

    expect(
      ctbEtaUrls,
      equals([
        'https://rt.data.gov.hk/v2/transport/citybus/eta/CTB/002440/914',
        'https://rt.data.gov.hk/v2/transport/citybus/eta/CTB/002440/948',
      ]),
    );
    expect(etas914.where((e) => e.operatorTag == '城巴').length, equals(1));
    expect(etas948.where((e) => e.operatorTag == '城巴').length, equals(1));
  });

  test('T5: miss falls back to existing distance-matching behaviour', () async {
    final db = TransitDatabase.instance;
    final kmbIdx = db.stopIdToIdx['FA8CD68ED6042BE2']!;
    final kmbStop = db.stops[kmbIdx];
    String? nearbyDbStopId;
    for (final s in db.stops) {
      if (s.stopId.length == 6 &&
          TransitDatabase.distanceMeters(kmbStop.lat, kmbStop.lng, s.lat, s.lng) <= 140.0) {
        nearbyDbStopId = s.stopId;
        break;
      }
    }
    expect(nearbyDbStopId, isNotNull);

    final requestedUrls = <String>[];
    HkGovApi.setHttpClientForTesting(MockClient((req) async {
      final url = req.url.toString();
      requestedUrls.add(url);
      if (url.contains('/citybus/route-stop/CTB/621/outbound')) {
        return http.Response(jsonEncode({'data': [{'stop': nearbyDbStopId}]}), 200);
      }
      if (url.contains('/citybus/route-stop/CTB/621/inbound')) {
        return http.Response(jsonEncode({'data': []}), 200);
      }
      if (url.contains('/citybus/eta/CTB/$nearbyDbStopId/621')) {
        return http.Response(
          ctbEtaJson('O', DateTime.now().add(const Duration(minutes: 15)).toIso8601String()),
          200,
        );
      }
      return http.Response(emptyEtaJson, 200);
    }));

    final etas = await HkGovApi.fetchEtaForLeg(
      makeKmbCtbLeg(routeNo: '621', bound: 'I', kmbStopId: 'FA8CD68ED6042BE2'),
      forceRefresh: true,
    );

    expect(requestedUrls.any((u) => u.contains('/citybus/route-stop/CTB/621/')), isTrue);
    expect(etas.any((e) => e.operatorTag == '城巴'), isTrue);
  });

  test('T6: asset load failure falls back to existing behaviour', () async {
    rootBundle.evict('assets/ctb_joint_stop_map.json');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) async {
      final key = const StringCodec().decodeMessage(message);
      if (key == 'assets/ctb_joint_stop_map.json') {
        return null;
      }
      return null;
    });
    await HkGovApi.reloadCtbJointStopMapForTesting();

    final requestedUrls = <String>[];
    HkGovApi.setHttpClientForTesting(MockClient((req) async {
      requestedUrls.add(req.url.toString());
      return http.Response(emptyEtaJson, 200);
    }));

    await HkGovApi.fetchEtaForLeg(
      makeKmbCtbLeg(routeNo: '101X', bound: 'I', kmbStopId: '07521BB848913F74'),
      forceRefresh: true,
    );

    expect(requestedUrls.any((u) => u.contains('/citybus/route-stop/CTB/101X/')), isTrue);
  });
}
