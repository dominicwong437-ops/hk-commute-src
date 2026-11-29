import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/ferry_fare_service.dart';
import 'package:hk_transit_app/services/remote_data_service.dart';

class _CountingRemoteDataService extends RemoteDataService {
  int loadCalls = 0;
  bool shouldFail = false;
  Completer<String>? gate;

  @override
  Future<String> loadString(
    String name, {
    required String bundledAssetPath,
    DateTime? effectiveDate,
  }) async {
    loadCalls++;
    if (shouldFail) {
      throw Exception('simulated load failure');
    }
    if (gate != null) {
      return gate!.future;
    }
    return '{"routes":{}}';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FerryFareService.instance.resetForTesting();
  });

  tearDown(() {
    FerryFareService.instance.resetForTesting();
  });

  test('concurrent ensureLoaded() calls share a single in-flight load', () async {
    final fake = _CountingRemoteDataService()..gate = Completer<String>();
    final f1 = FerryFareService.instance.ensureLoaded(remoteDataService: fake);
    final f2 = FerryFareService.instance.ensureLoaded(remoteDataService: fake);

    expect(fake.loadCalls, equals(1));
    fake.gate!.complete('{"routes":{}}');
    await Future.wait([f1, f2]);
    expect(fake.loadCalls, equals(1));
  });

  test('failed ensureLoaded() can be retried on subsequent call', () async {
    final fake = _CountingRemoteDataService()..shouldFail = true;

    await FerryFareService.instance.ensureLoaded(remoteDataService: fake);
    expect(fake.loadCalls, equals(1));

    fake.shouldFail = false;
    await FerryFareService.instance.ensureLoaded(remoteDataService: fake);
    expect(fake.loadCalls, equals(2));

    // Subsequent call after success is a no-op
    await FerryFareService.instance.ensureLoaded(remoteDataService: fake);
    expect(fake.loadCalls, equals(2));
  });
}
