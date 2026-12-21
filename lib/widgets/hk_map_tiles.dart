import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Theme;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../services/local_pmtiles_provider.dart';
import '../services/map_pmtiles_installer.dart';

/// Free, API-key-free Hong Kong Lands Department (CSDI) map tile layers
/// (WGS84 basemap + Traditional Chinese / English label overlay), styled via
/// Flutter [ColorFiltered] matrix in dark mode so transit polylines and
/// station markers stand out crisply without inverting markers.
class HkMapTiles {
  static const Color darkMapBg = Color(0xFF14181F);
  static const Color lightMapBg = Color(0xFFF2EFE9);

  /// Default Hong Kong center coordinate [22.3193, 114.1694].
  static const double defaultCenterLat = 22.3193;
  static const double defaultCenterLng = 114.1694;
  static const double minZoom = 10.5;
  static const double maxNativeZoom = 18.0;

  /// Lands Department CSDI WGS84 Basemap XYZ tile URL.
  static const String landsBasemapUrl =
      'https://mapapi.hkmapservice.gov.hk/gs/api/v1.0.0/xyz/basemap/WGS84/{z}/{x}/{y}.png';

  /// Lands Department CSDI WGS84 Label XYZ tile URLs (Traditional Chinese / English).
  static const String landsLabelTcUrl =
      'https://mapapi.hkmapservice.gov.hk/gs/api/v1.0.0/xyz/label/hk/tc/WGS84/{z}/{x}/{y}.png';
  static const String landsLabelEnUrl =
      'https://mapapi.hkmapservice.gov.hk/gs/api/v1.0.0/xyz/label/hk/en/WGS84/{z}/{x}/{y}.png';

  static const String tileUrlTemplate = String.fromEnvironment(
    'MAP_TILE_URL',
    defaultValue: landsBasemapUrl,
  );

  /// Build-time flag selecting the map engine ('vector' or 'raster').
  static const String mapEngine = String.fromEnvironment(
    'MAP_ENGINE',
    defaultValue: 'vector',
  );

  /// Normalizes any engine flag value: only 'vector' selects vector mode;
  /// everything else falls back to 'raster'.
  static String resolveMapEngine(String raw) =>
      raw == 'vector' ? 'vector' : 'raster';

  /// Optional test overrides for exercising vector-map mode without
  /// `--dart-define=MAP_ENGINE=vector` or copying the 30 MB archive.
  @visibleForTesting
  static bool? useVectorMapOverrideForTesting;

  @visibleForTesting
  static Future<MapPmTilesInstallResult> Function()?
      pmtilesInstallerOverrideForTesting;

  @visibleForTesting
  static Future<Widget> Function(String filePath)?
      vectorLayerFactoryOverrideForTesting;

  /// True when the build flag selects the local PMTiles vector map engine.
  static bool get useVectorMap =>
      useVectorMapOverrideForTesting ??
      (resolveMapEngine(mapEngine) == 'vector');

  /// Ensures the bundled PMTiles archive is installed (or invokes the test
  /// override when set).
  static Future<MapPmTilesInstallResult> ensureVectorMapInstalled() =>
      pmtilesInstallerOverrideForTesting != null
          ? pmtilesInstallerOverrideForTesting!()
          : const MapPmTilesInstaller().ensureInstalled();

  /// Opens [filePath] and builds the local [VectorTileLayer] (or invokes the
  /// test override when set). Caller owns and must dispose [provider] if non-null.
  static Future<({LocalPmTilesVectorTileProvider? provider, Widget layer})>
      openVectorLayer(String filePath, {String labelLang = 'tc'}) async {
    if (vectorLayerFactoryOverrideForTesting != null) {
      final layer = await vectorLayerFactoryOverrideForTesting!(filePath);
      return (provider: null, layer: layer);
    }
    final provider = await LocalPmTilesVectorTileProvider.open(filePath);
    final layer = await buildVectorLayer(
      provider: provider,
      labelLang: labelLang,
    );
    return (provider: provider, layer: layer);
  }

  /// Installs and opens the local PMTiles vector map layer when available.
  ///
  /// Returns `null` when installation fails, returns no path, or throws,
  /// allowing callers to fall back silently to LandsD raster layers.
  /// Caller owns and must dispose `provider` if non-null.
  static Future<({LocalPmTilesVectorTileProvider? provider, Widget layer})?>
      initVectorMap({String labelLang = 'tc'}) async {
    try {
      final result = await ensureVectorMapInstalled();
      if (!result.ok || result.filePath == null) return null;
      return await openVectorLayer(result.filePath!, labelLang: labelLang);
    } catch (_) {
      // Automatic fallback to LandsD raster layers.
      return null;
    }
  }

  static const String vectorStyleAssetPath = 'assets/map/style_light.json';

  /// Soft low-saturation muted gray-tone matrix for Light Mode (matching hkbus.app:
  /// `saturate(60%) brightness(96%) contrast(95%)`) so polylines and markers pop.
  static const List<double> lightModeColorMatrix = <double>[
    0.6247, 0.2609, 0.0264, 0.0, 6.375,
    0.0775, 0.8081, 0.0264, 0.0, 6.375,
    0.0775, 0.2609, 0.5736, 0.0, 6.375,
    0.0, 0.0, 0.0, 1.0, 0.0,
  ];

  /// Calibrated high-contrast dark basemap matrix:
  /// - Land (#F2EFE9) -> #14181F (deep charcoal)
  /// - Water (#AAD3DF) -> #293946 (deep slate-blue)
  /// - Parks (#C8FACC) -> #0C1F1A (muted dark green)
  /// - Street lines & bilingual labels (#111111–#333333) -> #B8BBC5–#D6D8E2 (crisp high-contrast)
  static const List<double> darkModeColorMatrix = <double>[
    0.0450, -0.8250, -0.0950, 0.0, 228.5,
    -0.2350, -0.5350, -0.0950, 0.0, 231.0,
    -0.2500, -0.8400, 0.2200, 0.0, 241.0,
    0.0, 0.0, 0.0, 1.0, 0.0,
  ];

  /// Optional override for unit tests to inspect and clear a temp disk tile cache directory.
  @visibleForTesting
  static Directory? diskCacheDirOverrideForTesting;

  static int _dirSizeSync(Directory dir) {
    if (!dir.existsSync()) return 0;
    int total = 0;
    try {
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is File) {
          total += entity.lengthSync();
        }
      }
    } catch (_) {}
    return total;
  }

  /// Current decoded tile & image cache size (memory + disk) in bytes.
  static int estimateCacheBytes() {
    int memBytes = 0;
    try {
      memBytes = PaintingBinding.instance.imageCache.currentSizeBytes;
    } catch (_) {}
    int diskBytes = 0;
    final testDir = diskCacheDirOverrideForTesting;
    if (testDir != null) {
      diskBytes = _dirSizeSync(testDir);
    }
    return memBytes + diskBytes;
  }

  static bool _tileProviderActive = false;

  /// Evicts cached map tiles from Flutter's imageCache AND clears flutter_map 8.x
  /// [BuiltInMapCachingProvider] disk tile cache.
  static Future<void> clearCache() async {
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}

    if (_tileProviderActive) {
      try {
        await BuiltInMapCachingProvider.getOrCreateInstance()
            .destroy(deleteCache: true);
        _tileProviderActive = false;
      } catch (_) {
        // Non-fatal in headless test environments or when provider was never initialized
      }
    }

    final testDir = diskCacheDirOverrideForTesting;
    if (testDir != null && testDir.existsSync()) {
      try {
        for (final entity in testDir.listSync(followLinks: false)) {
          entity.deleteSync(recursive: true);
        }
      } catch (_) {}
    }
  }

  static List<Widget> buildTileLayers({
    bool isDark = true,
    bool ecoDataSaver = false,
    String? customTileUrl,
    String labelLang = 'tc',
  }) {
    _tileProviderActive = true;
    final keepBuf = ecoDataSaver ? 0 : 1;
    final basemapLayer = TileLayer(
      urlTemplate: customTileUrl ?? tileUrlTemplate,
      userAgentPackageName: 'com.hktransit.hk_transit_app',
      tileProvider: _sharedTileProvider,
      maxZoom: 20,
      maxNativeZoom: 18,
      keepBuffer: keepBuf,
      panBuffer: 0,
      errorTileCallback: (_, _, _) {},
    );
    final labelUrl = labelLang == 'en' ? landsLabelEnUrl : landsLabelTcUrl;
    final labelLayer = TileLayer(
      urlTemplate: labelUrl,
      userAgentPackageName: 'com.hktransit.hk_transit_app',
      tileProvider: _sharedTileProvider,
      maxZoom: 20,
      maxNativeZoom: 18,
      keepBuffer: keepBuf,
      panBuffer: 0,
      errorTileCallback: (_, _, _) {},
    );
    // Always render map tiles in muted light mode regardless of app theme mode.
    return [
      for (final layer in [basemapLayer, labelLayer])
        ColorFiltered(
          colorFilter: const ColorFilter.matrix(lightModeColorMatrix),
          child: layer,
        ),
    ];
  }

  /// Builds a local offline [VectorTileLayer] from [provider] and the bundled
  /// style JSON (`assets/map/style_light.json`).
  ///
  /// Uses platform text rendering (no `glyphs` parameter), no [ColorFiltered]
  /// wrapper, and coalesced label fields (`tc` -> `name:zh-Hant`,
  /// `en` -> `name:en`, fallback to plain `name`).
  static Future<Widget> buildVectorLayer({
    required LocalPmTilesVectorTileProvider provider,
    String labelLang = 'tc',
    String? styleJsonOverride,
  }) async {
    final raw =
        styleJsonOverride ?? await rootBundle.loadString(vectorStyleAssetPath);
    final jsonMap = jsonDecode(raw) as Map<String, Object?>;
    final preferredField = labelLang == 'en' ? 'name:en' : 'name:zh-Hant';
    final layers = jsonMap['layers'] as List<Object?>;
    for (final layer in layers) {
      if (layer is Map<String, Object?> && layer['type'] == 'symbol') {
        final layout = layer['layout'] as Map<String, Object?>?;
        if (layout != null && layout.containsKey('text-field')) {
          layout['text-field'] = [
            'coalesce',
            ['get', preferredField],
            ['get', 'name'],
          ];
        }
      }
    }
    final theme =
        ThemeReader().read(jsonMap, id: 'hk-commute-vector|$preferredField');
    final providers = TileProviders({'protomaps': provider});
    return VectorTileLayer(
      theme: theme,
      tileProviders: providers,
    );
  }

  /// Dark-styled North Compass indicator matching the dark basemap
  static Widget northBadge() {
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: const Color(0xFF181C24).withValues(alpha: 0.92),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white24),
        boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 6)],
      ),
      child: const Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.navigation, size: 14, color: Color(0xFFEF4444)),
          Text(
            '北',
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w900,
              color: Colors.white,
              height: 1.0,
            ),
          ),
        ],
      ),
    );
  }

  /// Attribution text for the given map mode.
  static String attributionText({bool useVector = false}) =>
      useVector ? '© OpenStreetMap contributors' : '© Map from Lands Department';

  /// Copyright attribution badge required by map tile licensing terms.
  static Widget attributionBadge({bool useVector = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xFF141820).withValues(alpha: 0.82),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: Colors.white12),
      ),
      child: Text(
        attributionText(useVector: useVector),
        style: const TextStyle(fontSize: 9, color: Colors.white70),
      ),
    );
  }
}

/// Shared memory + disk tile cache for Lands Department CSDI basemap & label tiles.
/// Terms: LandsD CSDI tiles require attribution (`© Map from Lands Department`).
/// Persistent offline redistribution is not permitted; this cache is strictly
/// bounded to 100 MB and 7-day TTL for in-app panning performance.
final TileProvider _sharedTileProvider = _CachedNetworkTileProvider();

@visibleForTesting
_CachedNetworkTileProvider get debugSharedTileProvider =>
    _sharedTileProvider as _CachedNetworkTileProvider;

class _CachedNetworkTileProvider extends TileProvider {
  static const int _maxMemTiles = 256;
  static const int defaultMaxDiskBytes = 100 * 1024 * 1024; // 100 MB
  static const Duration defaultTileTtl = Duration(days: 7);

  final LinkedHashMap<String, Uint8List> _mem = LinkedHashMap();
  Directory? _cacheDir;
  http.Client? _injectedClient;
  Future<Directory> Function()? _dirProvider;
  DateTime Function() _clock = DateTime.now;
  int _maxDiskBytes = defaultMaxDiskBytes;
  Duration _tileTtl = defaultTileTtl;

  @visibleForTesting
  void setTestOverrides({
    http.Client? client,
    Future<Directory> Function()? dirProvider,
    DateTime Function()? clock,
    int? maxDiskBytes,
    Duration? tileTtl,
  }) {
    _injectedClient = client;
    _dirProvider = dirProvider;
    if (clock != null) _clock = clock;
    if (maxDiskBytes != null) _maxDiskBytes = maxDiskBytes;
    if (tileTtl != null) _tileTtl = tileTtl;
  }

  @visibleForTesting
  void resetForTesting() {
    _mem.clear();
    _cacheDir = null;
    _injectedClient = null;
    _dirProvider = null;
    _clock = DateTime.now;
    _maxDiskBytes = defaultMaxDiskBytes;
    _tileTtl = defaultTileTtl;
  }

  @visibleForTesting
  void clearMemoryForTesting() => _mem.clear();

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    final url = getTileUrl(coordinates, options);
    return _CachedTileImageProvider(url, this);
  }

  Future<Directory?> _dir() async {
    if (_cacheDir != null) return _cacheDir;
    try {
      final base = _dirProvider != null
          ? await _dirProvider!()
          : await getTemporaryDirectory();
      final d = Directory('${base.path}/map_tiles_v1');
      if (!await d.exists()) await d.create(recursive: true);
      _cacheDir = d;
      return d;
    } catch (_) {
      return null;
    }
  }

  String _fileKey(String url) =>
      url.hashCode.toUnsigned(32).toRadixString(16);

  Future<Uint8List?> fetchBytes(
    String url, {
    String userAgentPackageName = 'com.hktransit.hk_transit_app',
  }) async {
    final memHit = _mem.remove(url);
    if (memHit != null) {
      _mem[url] = memHit;
      return memHit;
    }

    final d = await _dir();
    if (d != null) {
      final f = File('${d.path}/${_fileKey(url)}.png');
      if (await f.exists()) {
        try {
          final stat = await f.stat();
          if (_clock().difference(stat.modified) > _tileTtl) {
            await f.delete();
          } else {
            final bytes = await f.readAsBytes();
            if (bytes.isNotEmpty) {
              _putMem(url, bytes);
              return bytes;
            }
          }
        } catch (_) {}
      }
    }

    final pkg = userAgentPackageName.isEmpty
        ? 'com.hktransit.hk_transit_app'
        : userAgentPackageName;
    final client = _injectedClient ?? http.Client();
    final ownClient = _injectedClient == null;
    try {
      final resp = await client.get(
        Uri.parse(url),
        headers: {'User-Agent': 'flutter_map ($pkg)'},
      ).timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200 && resp.bodyBytes.isNotEmpty) {
        _putMem(url, resp.bodyBytes);
        if (d != null) {
          final f = File('${d.path}/${_fileKey(url)}.png');
          await f.writeAsBytes(resp.bodyBytes);
          await _evictIfOverCap(d);
        }
        return resp.bodyBytes;
      }
    } catch (_) {
    } finally {
      if (ownClient) client.close();
    }
    return null;
  }

  Future<void> _evictIfOverCap(Directory d) async {
    try {
      final files = await d
          .list()
          .where((e) => e is File && e.path.endsWith('.png'))
          .cast<File>()
          .toList();
      final entries = <(File file, FileStat stat)>[];
      int total = 0;
      for (final f in files) {
        final st = await f.stat();
        total += st.size;
        entries.add((f, st));
      }
      if (total <= _maxDiskBytes) return;
      entries.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
      for (final e in entries) {
        if (total <= _maxDiskBytes) break;
        total -= e.$2.size;
        await e.$1.delete();
      }
    } catch (_) {}
  }

  void _putMem(String url, Uint8List bytes) {
    _mem.remove(url);
    _mem[url] = bytes;
    while (_mem.length > _maxMemTiles) {
      _mem.remove(_mem.keys.first);
    }
  }
}

class _CachedTileImageProvider
    extends ImageProvider<_CachedTileImageProvider> {
  final String url;
  final _CachedNetworkTileProvider provider;

  const _CachedTileImageProvider(this.url, this.provider);

  @override
  Future<_CachedTileImageProvider> obtainKey(
          ImageConfiguration configuration) =>
      SynchronousFuture<_CachedTileImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    _CachedTileImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(decode),
      scale: 1.0,
    );
  }

  Future<ui.Codec> _loadAsync(ImageDecoderCallback decode) async {
    final bytes = await provider.fetchBytes(url);
    if (bytes == null || bytes.isEmpty) {
      throw StateError('Failed to load tile: $url');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is _CachedTileImageProvider && other.url == url);

  @override
  int get hashCode => url.hashCode;
}
