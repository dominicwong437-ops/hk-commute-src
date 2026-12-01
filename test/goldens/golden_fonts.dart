import 'dart:io';
import 'package:flutter/services.dart';

const String goldenCjkFontFamily = 'NotoSansCJK';

Future<String?> loadGoldenFonts() async {
  final cjkCandidates = [
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc',
    '/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc',
  ];
  String? cjkPath;
  for (final p in cjkCandidates) {
    if (File(p).existsSync()) {
      cjkPath = p;
      break;
    }
  }
  if (cjkPath == null) return null;

  final flutterRoot = Platform.environment['FLUTTER_ROOT'] ?? '/opt/flutter';
  final iconsPath =
      '$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
  if (!File(iconsPath).existsSync()) return null;

  final cjkLoader = FontLoader(goldenCjkFontFamily);
  cjkLoader.addFont(
    Future.value(ByteData.sublistView(File(cjkPath).readAsBytesSync())),
  );
  await cjkLoader.load();

  final iconsLoader = FontLoader('MaterialIcons');
  iconsLoader.addFont(
    Future.value(ByteData.sublistView(File(iconsPath).readAsBytesSync())),
  );
  await iconsLoader.load();

  return goldenCjkFontFamily;
}
