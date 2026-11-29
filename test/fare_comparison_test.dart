import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Official TD fare comparison has zero non-allowlisted full-route mismatches', () async {
    final res = await Process.run(
      'python3',
      ['tools/compare_fares.py'],
      environment: const {'PYTHONUTF8': '1', 'PYTHONIOENCODING': 'utf-8'},
    );
    expect(
      res.exitCode,
      0,
      reason: 'compare_fares.py failed:\n${res.stdout}\n${res.stderr}',
    );
  });
}
