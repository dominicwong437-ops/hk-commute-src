import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' hide Theme;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';

import 'local_pmtiles_provider.dart';

/// Isolated PMTiles vector-map render spike screen.
///
/// Reads `hong-kong.pmtiles` from `getExternalStorageDirectory()`.
/// If missing, displays the expected absolute path.
class SpikePmtilesScreen extends StatefulWidget {
  const SpikePmtilesScreen({super.key});

  @override
  State<SpikePmtilesScreen> createState() => _SpikePmtilesScreenState();
}

class _SpikePmtilesScreenState extends State<SpikePmtilesScreen> {
  static const _central = LatLng(22.2820, 114.1580);
  static const _cuhk = LatLng(22.4196, 114.2068);
  static const _kowloonTong = LatLng(22.3370, 114.1760);

  // Label fields verified present in hong-kong.pmtiles (Part 1).
  // Note: `name:zh` is absent (0 features); archive uses `name:zh-Hant`.
  static const _labelFields = ['name', 'name:zh-Hant', 'name:en'];

  final _mapController = MapController();

  String _activeLabelField = 'name';
  String? _error;
  bool _loading = true;
  LocalPmTilesVectorTileProvider? _provider;
  ({Theme theme, TileProviders providers})? _style;

  @override
  void initState() {
    super.initState();
    _initMap();
  }

  @override
  void dispose() {
    _provider?.dispose();
    _mapController.dispose();
    super.dispose();
  }

  Future<void> _initMap() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final dir = await getExternalStorageDirectory();
      final basePath = dir?.path ?? '(external storage unavailable)';
      final expectedPath = '$basePath/hong-kong.pmtiles';
      if (dir == null || !File(expectedPath).existsSync()) {
        setState(() {
          _error = 'PMTiles file not found.\nExpected path:\n$expectedPath';
          _loading = false;
        });
        return;
      }

      _provider?.dispose();
      final provider = await LocalPmTilesVectorTileProvider.open(expectedPath);
      final style = await _loadStyle(provider, _activeLabelField);
      if (!mounted) {
        provider.dispose();
        return;
      }
      setState(() {
        _provider = provider;
        _style = style;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to initialize PMTiles map: $e';
        _loading = false;
      });
    }
  }

  Future<({Theme theme, TileProviders providers})> _loadStyle(
    LocalPmTilesVectorTileProvider provider,
    String labelField,
  ) async {
    final raw = await rootBundle.loadString('assets/spike/style_light.json');
    final jsonMap = jsonDecode(raw) as Map<String, Object?>;
    final layers = jsonMap['layers'] as List<Object?>;
    for (final layer in layers) {
      if (layer is Map<String, Object?> && layer['type'] == 'symbol') {
        final layout = layer['layout'] as Map<String, Object?>?;
        if (layout != null && layout.containsKey('text-field')) {
          layout['text-field'] = ['get', labelField];
        }
      }
    }
    final theme = ThemeReader().read(jsonMap, id: 'spike-pmtiles|$labelField');
    final providers = TileProviders({'protomaps': provider});
    return (theme: theme, providers: providers);
  }

  Future<void> _switchLabelField(String field) async {
    final provider = _provider;
    if (provider == null || field == _activeLabelField) return;
    final style = await _loadStyle(provider, field);
    if (!mounted) return;
    setState(() {
      _activeLabelField = field;
      _style = style;
    });
  }

  void _jumpTo(LatLng target, {double zoom = 14}) {
    _mapController.move(target, zoom);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('PMTiles Spike'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(44),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              children: [
                TextButton(
                  onPressed: () => _jumpTo(_central),
                  child: const Text('Central'),
                ),
                TextButton(
                  onPressed: () => _jumpTo(_cuhk),
                  child: const Text('CUHK'),
                ),
                TextButton(
                  onPressed: () => _jumpTo(_kowloonTong),
                  child: const Text('Kowloon Tong'),
                ),
                const SizedBox(width: 8),
                for (final field in _labelFields)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: ChoiceChip(
                      label: Text(field),
                      selected: _activeLabelField == field,
                      onSelected: (_) => _switchLabelField(field),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SelectableText(
            _error!,
            style: const TextStyle(color: Colors.red, fontSize: 14),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final style = _style;
    if (style == null) {
      return const Center(child: Text('No style loaded'));
    }
    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: const MapOptions(
            initialCenter: _central,
            initialZoom: 14,
            minZoom: 0,
            maxZoom: 18,
          ),
          children: [
            VectorTileLayer(
              theme: style.theme,
              tileProviders: style.providers,
            ),
            // Overlay interop proof: hard-coded polyline & markers in Central
            PolylineLayer(
              polylines: [
                Polyline(
                  points: const [
                    LatLng(22.2819, 114.1556),
                    LatLng(22.2820, 114.1580),
                    LatLng(22.2810, 114.1610),
                  ],
                  color: Colors.blue,
                  strokeWidth: 4,
                ),
              ],
            ),
            const MarkerLayer(
              markers: [
                Marker(
                  point: _central,
                  width: 32,
                  height: 32,
                  child: Icon(Icons.location_on, color: Colors.red, size: 32),
                ),
              ],
            ),
          ],
        ),
        const Positioned(
          right: 8,
          bottom: 8,
          child: DecoratedBox(
            decoration: BoxDecoration(color: Color(0xCCFFFFFF)),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text(
                '© OpenStreetMap contributors',
                style: TextStyle(fontSize: 11, color: Colors.black87),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
