import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/bbi_rules_v2_store.dart';
import 'package:hk_transit_app/services/transit_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Uint8List realV2Bytes;

  setUpAll(() async {
    realV2Bytes = await File(kBbiRulesV2AssetPath).readAsBytes();
  });

  tearDown(() {
    TransitDatabase.instance.setBbiRulesV2StoreForTest(BbiRulesV2Store());
    TransitDatabase.instance.resetForTest();
  });

  test('legacy flag leaves bbiRulesV2Data null and never calls byte loader', () async {
    int loaderCalls = 0;
    final store = BbiRulesV2Store(
      engine: 'legacy',
      byteLoader: () async {
        loaderCalls++;
        return realV2Bytes;
      },
    );

    TransitDatabase.instance.setBbiRulesV2StoreForTest(store);
    TransitDatabase.instance.resetForTest();

    await TransitDatabase.instance.ensureLoaded();

    expect(loaderCalls, 0);
    expect(TransitDatabase.instance.bbiRulesV2Data, isNull);
  });

  test('v2 flag loads bbiRulesV2Data during ensureLoaded', () async {
    int loaderCalls = 0;
    final store = BbiRulesV2Store(
      engine: 'v2',
      byteLoader: () async {
        loaderCalls++;
        return realV2Bytes;
      },
    );

    TransitDatabase.instance.setBbiRulesV2StoreForTest(store);
    TransitDatabase.instance.resetForTest();

    await TransitDatabase.instance.ensureLoaded();

    expect(loaderCalls, 1);
    final data = TransitDatabase.instance.bbiRulesV2Data;
    expect(data, isNotNull);
    expect(data!.formatVersion, BbiRulesV2Data.supportedFormatVersion);
    expect(data.rules, isNotEmpty);
  });

  test('v2 flag failure does not throw from ensureLoaded and allows retry', () async {
    int loaderCalls = 0;
    bool shouldFail = true;
    final store = BbiRulesV2Store(
      engine: 'v2',
      byteLoader: () async {
        loaderCalls++;
        if (shouldFail) {
          throw const FileSystemException('simulated load failure');
        }
        return realV2Bytes;
      },
    );

    TransitDatabase.instance.setBbiRulesV2StoreForTest(store);
    TransitDatabase.instance.resetForTest();

    await TransitDatabase.instance.ensureLoaded();

    expect(loaderCalls, 1);
    expect(TransitDatabase.instance.bbiRulesV2Data, isNull);

    shouldFail = false;
    final retried = await TransitDatabase.instance.loadBbiRulesV2IfEnabled();

    expect(loaderCalls, 2);
    expect(retried, isNotNull);
    expect(TransitDatabase.instance.bbiRulesV2Data, same(retried));
  });
}
