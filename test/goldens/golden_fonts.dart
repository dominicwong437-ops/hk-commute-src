import 'dart:io';
import 'package:flutter/material.dart';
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

ThemeData applyGoldenFonts(ThemeData base, String fontFamily) {
  WidgetStateProperty<TextStyle?>? patchTextStyle(
    WidgetStateProperty<TextStyle?>? prop,
  ) {
    if (prop == null) return null;
    return WidgetStateProperty.resolveWith((states) {
      final s = prop.resolve(states);
      return (s ?? const TextStyle()).copyWith(fontFamily: fontFamily);
    });
  }

  return base.copyWith(
    textTheme: base.textTheme.apply(fontFamily: fontFamily),
    primaryTextTheme: base.primaryTextTheme.apply(fontFamily: fontFamily),
    filledButtonTheme: FilledButtonThemeData(
      style: base.filledButtonTheme.style?.copyWith(
        textStyle: patchTextStyle(base.filledButtonTheme.style?.textStyle),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: base.outlinedButtonTheme.style?.copyWith(
        textStyle: patchTextStyle(base.outlinedButtonTheme.style?.textStyle),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: base.textButtonTheme.style?.copyWith(
        textStyle: patchTextStyle(base.textButtonTheme.style?.textStyle),
      ),
    ),
    chipTheme: base.chipTheme.copyWith(
      labelStyle:
          (base.chipTheme.labelStyle ?? const TextStyle()).copyWith(
        fontFamily: fontFamily,
      ),
    ),
  );
}
