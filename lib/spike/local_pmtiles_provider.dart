import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart';
import 'package:pmtiles/pmtiles.dart';

/// A [VectorTileProvider] backed by a local PMTiles archive file.
///
/// Uses `pmtiles` package's [PmTilesArchive.fromFile] directly, with zero
/// network tile fetching. Sets [cacheBytesToDisk] to false so tiles are not
/// duplicated into an on-disk cache.
class LocalPmTilesVectorTileProvider extends VectorTileProvider {
  LocalPmTilesVectorTileProvider({
    required this.archive,
    required this.filePath,
  });

  final PmTilesArchive archive;
  final String filePath;

  static Future<LocalPmTilesVectorTileProvider> open(String path) async {
    final archive = await PmTilesArchive.fromFile(File(path));
    return LocalPmTilesVectorTileProvider(archive: archive, filePath: path);
  }

  @override
  int get minimumZoom => archive.minZoom;

  @override
  int get maximumZoom => archive.maxZoom;

  @override
  String get cacheKey => 'local-pmtiles://$filePath';

  @override
  bool get cacheBytesToDisk => false;

  @override
  Future<TileResponse> load(
    TileKey tile, {
    CancellationToken? cancellation,
  }) async {
    if (cancellation?.isCancelled ?? false) {
      return const TileResponseCancelled();
    }
    try {
      final tileId = ZXY(tile.z, tile.x, tile.y).toTileId();
      final result = await archive.tile(tileId);
      if (cancellation?.isCancelled ?? false) {
        return const TileResponseCancelled();
      }
      final bytes = result.bytes();
      if (bytes.isEmpty) {
        return const TileResponseNotFound();
      }
      return TileResponseData(Uint8List.fromList(bytes));
    } on TileNotFoundException {
      return const TileResponseNotFound();
    } catch (e) {
      return TileResponseError(e);
    }
  }

  @override
  void dispose() {
    archive.close();
  }
}
