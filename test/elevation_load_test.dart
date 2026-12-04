import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/elevation_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ensureLoaded finishes in plain test', () async {
    ElevationService.instance.resetForTesting();
    await ElevationService.instance
        .ensureLoaded()
        .timeout(const Duration(seconds: 30));
    expect(ElevationService.instance.isLoaded, isTrue);
    expect(ElevationService.instance.loadFailed, isFalse);
  });

  testWidgets('ensureLoaded finishes inside testWidgets (FakeAsync)',
      (tester) async {
    ElevationService.instance.resetForTesting();
    // Real asset IO needs the real event loop (same pattern as other services).
    await tester.runAsync(() => ElevationService.instance.ensureLoaded());
    expect(ElevationService.instance.isLoaded, isTrue);
  });
}
