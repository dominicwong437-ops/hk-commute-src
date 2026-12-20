import 'package:flutter/material.dart';

import 'spike/spike_pmtiles_screen.dart';

/// Standalone entrypoint for the isolated PMTiles vector-map render spike.
/// Run with: `flutter run -t lib/spike_pmtiles_main.dart`
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const MaterialApp(
      title: 'PMTiles Spike',
      home: SpikePmtilesScreen(),
    ),
  );
}
