import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:path_provider/path_provider.dart';

/// Result of attempting to ensure the bundled PMTiles archive is installed
/// in app support storage.
class MapPmTilesInstallResult {
  final bool ok;
  final String? filePath;
  final bool copied;
  final String? error;

  const MapPmTilesInstallResult._({
    required this.ok,
    this.filePath,
    this.copied = false,
    this.error,
  });

  const MapPmTilesInstallResult.ready({
    required String filePath,
    required bool copied,
  }) : this._(ok: true, filePath: filePath, copied: copied);

  const MapPmTilesInstallResult.failure(String error)
      : this._(ok: false, error: error);
}

/// Installs `assets/map/hong-kong.pmtiles` into
/// `getApplicationSupportDirectory()/maps/hong-kong.pmtiles` using a temp file
/// and atomic rename.
///
/// Peak memory note (computed): `rootBundle.load` materializes the full 30.1 MB
/// asset into a `ByteData` buffer during the first-launch copy only, then
/// releases it once the temp file is flushed and renamed. Subsequent launches
/// skip the copy completely when file size and marker match.
///
/// Never called on the ETA path or during app startup.
class MapPmTilesInstaller {
  static const String assetPath = 'assets/map/hong-kong.pmtiles';
  static const String targetFileName = 'hong-kong.pmtiles';
  static const String markerFileName = 'hong-kong.pmtiles.marker';
  static const int expectedByteSize = 30122435;
  static const String expectedSha256 =
      'bf35adba32e7f58f80bd889cf4dfdfe40ad6317f9002889968b53bfeabcdc85a';

  final AssetBundle? _bundle;
  final Future<Directory> Function() _supportDirProvider;
  final int _expectedSize;
  final String _expectedSha256;
  final String _assetPath;
  final bool _verifyShaAfterCopy;

  const MapPmTilesInstaller({
    AssetBundle? bundle,
    Future<Directory> Function()? supportDirProvider,
    int expectedSize = expectedByteSize,
    String expectedSha256 = expectedSha256,
    String assetPath = assetPath,
    bool? verifyShaAfterCopy,
  })  : _bundle = bundle,
        _supportDirProvider = supportDirProvider ?? getApplicationSupportDirectory,
        _expectedSize = expectedSize,
        _expectedSha256 = expectedSha256,
        _assetPath = assetPath,
        _verifyShaAfterCopy = verifyShaAfterCopy ?? kDebugMode;

  Future<MapPmTilesInstallResult> ensureInstalled() async {
    try {
      final supportDir = await _supportDirProvider();
      final mapsDir = Directory('${supportDir.path}/maps');
      if (!await mapsDir.exists()) {
        await mapsDir.create(recursive: true);
      }

      final targetFile = File('${mapsDir.path}/$targetFileName');
      final markerFile = File('${mapsDir.path}/$markerFileName');
      final expectedMarker = '$_expectedSize:$_expectedSha256';

      if (await targetFile.exists() && await markerFile.exists()) {
        final actualSize = await targetFile.length();
        final actualMarker = (await markerFile.readAsString()).trim();
        if (actualSize == _expectedSize && actualMarker == expectedMarker) {
          return MapPmTilesInstallResult.ready(
            filePath: targetFile.path,
            copied: false,
          );
        }
      }

      final data = await (_bundle ?? rootBundle).load(_assetPath);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      if (bytes.length != _expectedSize) {
        return MapPmTilesInstallResult.failure(
          'Asset size mismatch: expected $_expectedSize, got ${bytes.length}',
        );
      }

      final tempFile = File('${mapsDir.path}/$targetFileName.tmp');
      await tempFile.writeAsBytes(bytes, flush: true);

      if (_verifyShaAfterCopy) {
        final digest = await Sha256().hash(bytes);
        final hex = digest.bytes
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
        if (hex != _expectedSha256) {
          try {
            await tempFile.delete();
          } catch (_) {}
          return MapPmTilesInstallResult.failure(
            'Asset sha256 mismatch: expected $_expectedSha256, got $hex',
          );
        }
      }

      await tempFile.rename(targetFile.path);
      await markerFile.writeAsString(expectedMarker, flush: true);
      return MapPmTilesInstallResult.ready(
        filePath: targetFile.path,
        copied: true,
      );
    } catch (e) {
      return MapPmTilesInstallResult.failure(e.toString());
    }
  }
}
