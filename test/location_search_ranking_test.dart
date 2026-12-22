import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hk_transit_app/models/transit_models.dart';
import 'package:hk_transit_app/services/fare_calculator.dart';
import 'package:hk_transit_app/services/ferry_fare_service.dart';
import 'package:hk_transit_app/services/hk_location_search_service.dart';

TransitPlace _place(
  String id,
  String nameZh, {
  String nameEn = '',
  PlaceCategory category = PlaceCategory.landmark,
  String subtitle = '',
}) =>
    TransitPlace(
      id: id,
      nameZh: nameZh,
      nameEn: nameEn,
      lat: 22.3,
      lng: 114.1,
      category: category,
      subtitle: subtitle,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await FerryFareService.instance.ensureLoaded();
  });

  test('Ranking: "沙田" -> 沙田站 (heavy rail) first above other prefix matches', () {
    final input = [
      _place('geo-1', '沙田廣場', subtitle: '沙田'),
      _place('LRT-1', '沙田圍輕鐵', category: PlaceCategory.mtr, subtitle: '輕鐵'),
      _place('MTR-SHT', '沙田站', category: PlaceCategory.mtr, subtitle: '港鐵站 · 東鐵綫'),
      _place('geo-2', '沙田大會堂', subtitle: '沙田'),
    ];
    final ranked = HkLocationSearchService.rankPlaces(input, '沙田');
    expect(ranked.first.nameZh, '沙田站');
    expect(ranked[1].nameZh, '沙田圍輕鐵');
  });

  test('Ranking: "美孚" -> 美孚站 & 美孚新邨 above 美孚新邨第X期/X座', () {
    final input = [
      _place('geo-b1', '美孚新邨第8期', subtitle: '荔枝角'),
      _place('geo-b2', '美孚新邨百老匯街1座', subtitle: '荔枝角'),
      _place('geo-base', '美孚新邨', subtitle: '荔枝角'),
      _place('MTR-MEF', '美孚站', category: PlaceCategory.mtr, subtitle: '港鐵站 · 荃灣綫'),
    ];
    final ranked = HkLocationSearchService.rankPlaces(input, '美孚');
    expect(ranked[0].nameZh, '美孚站');
    expect(ranked[1].nameZh, '美孚新邨');
    expect(ranked[2].nameZh, '美孚新邨第8期');
    expect(ranked[3].nameZh, '美孚新邨百老匯街1座');
  });

  test('Ranking: "第一城" -> base entry first above block/phase suffixes', () {
    final input = [
      _place('geo-1', '沙田第一城第12座', subtitle: '沙田'),
      _place('geo-2', '第一城第3期', subtitle: '沙田'),
      _place('geo-base', '第一城', subtitle: '沙田'),
    ];
    final ranked = HkLocationSearchService.rankPlaces(input, '第一城');
    expect(ranked.first.nameZh, '第一城');
  });

  test('Ranking: weak/fuzzy query "沙" must not boost unrelated stations above better matches', () {
    final input = [
      _place('geo-exact', '沙', subtitle: '區'),
      _place('MTR-TST', '尖沙咀站', category: PlaceCategory.mtr, subtitle: '港鐵站'),
      _place('geo-prefix', '沙田第一城', subtitle: '沙田'),
      _place('MTR-CWB', '銅鑼灣站', category: PlaceCategory.mtr, subtitle: '港鐵站'),
    ];
    final ranked = HkLocationSearchService.rankPlaces(input, '沙');
    expect(ranked[0].nameZh, '沙');
    expect(ranked[1].nameZh, '沙田第一城');
  });

  test('No "地政總署地理搜尋" label in GeoInfo parsed results; address/district fallback', () async {
    final mockClient = MockClient((req) async {
      return http.Response(
        jsonEncode([
          {
            'nameZH': '太古城中心',
            'nameEN': 'Cityplaza',
            'addressZH': '太古城道18號',
            'districtZH': '東區',
            'x': 840000,
            'y': 816000,
          },
          {
            'nameZH': '維多利亞公園',
            'nameEN': 'Victoria Park',
            'addressZH': '',
            'districtZH': '灣仔區',
            'x': 837500,
            'y': 816000,
          },
          {
            'nameZH': '無地址地點',
            'nameEN': 'No Addr',
            'addressZH': '',
            'districtZH': '',
            'x': 836000,
            'y': 816000,
          },
        ]),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final parsed = await HkLocationSearchService.searchLocations(
      '太古城',
      client: mockClient,
      enableFallbacks: false,
    );
    expect(parsed.length, 3);
    for (final p in parsed) {
      expect(p.subtitle.contains('地政總署地理搜尋'), isFalse);
    }
    expect(parsed[0].subtitle, '太古城道18號');
    expect(parsed[1].subtitle, '灣仔區');
    expect(parsed[2].subtitle, '');
  });

  test('Ferry default class = lowest adult fare for day type', () {
    final mon = DateTime(2026, 11, 30, 10, 0); // Monday
    final sat = DateTime(2026, 11, 28, 10, 0); // Saturday

    final ccLeg = RouteLeg(
      mode: TransportMode.ferry,
      routeNo: '7005',
      bound: 'O',
      routeDisplay: '中環 - 長洲',
      fromName: '中環五號碼頭',
      toName: '長洲渡輪碼頭',
      stopsCount: 2,
      durationMin: 55,
      adultFare: 16.7,
      note: '',
    );
    expect(
      FareCalculator.defaultFerryClassForLeg(ccLeg, departureTimeHk: mon),
      'Ordinary',
    );

    final sfLeg = RouteLeg(
      mode: TransportMode.starFerry,
      routeNo: '中環線',
      bound: 'O',
      routeDisplay: '中環 - 尖沙咀',
      fromName: '中環碼頭',
      toName: '尖沙咀碼頭',
      stopsCount: 2,
      durationMin: 10,
      adultFare: 4.0,
      note: '',
    );
    expect(
      FareCalculator.defaultFerryClassForLeg(sfLeg, departureTimeHk: mon),
      'Lower Deck',
    );
    expect(
      FareCalculator.defaultFerryClassForLeg(sfLeg, departureTimeHk: sat),
      'Lower Deck',
    );
  });

  test('Location search uses www.map.gov.hk as primary host without duplicate fallback', () async {
    HkLocationSearchService.clearCache();
    final requestedHosts = <String>[];
    final mockClient = MockClient((req) async {
      requestedHosts.add(req.url.host);
      return http.Response('[]', 200);
    });
    await HkLocationSearchService.searchLocations(
      'central',
      client: mockClient,
      enableFallbacks: true,
    );
    expect(requestedHosts.first, 'www.map.gov.hk');
    expect(
      requestedHosts.where((h) => h == 'www.map.gov.hk').length,
      1,
    );
    expect(requestedHosts, isNot(contains('geodata.gov.hk')));
  });
}
