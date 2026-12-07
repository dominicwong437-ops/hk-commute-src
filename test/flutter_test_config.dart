import 'dart:async';
import 'dart:io';
import 'package:hk_transit_app/services/transit_database.dart';

/// Optional test clock override: set `FAKE_HK_TIME` (ISO-8601, e.g.
/// `2026-12-08T05:30:00`) when invoking `flutter test` to pin
/// `TransitDatabase.nowHongKong()`. No-op when unset or empty.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final fake = Platform.environment['FAKE_HK_TIME'];
  if (fake != null && fake.isNotEmpty) {
    final dt = DateTime.parse(fake);
    TransitDatabase.clockOverrideForTesting = () => dt;
  }
  await testMain();
}
