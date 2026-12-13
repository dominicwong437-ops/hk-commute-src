import 'package:flutter/material.dart';

/// Semantic color & surface tokens for Light ("Station Tile") and Dark ("Night Bus")
/// modes, following Hong Kong transit wayfinding conventions.
@immutable
class AppPaletteTokens {
  final Color canvas;
  final Color surface;
  final Color surfaceHigh;
  final Color ink;
  final Color muted;
  final Color subtle;
  final Color border;
  final Color borderStrong;
  final Color divider;
  final Color segmentBg;
  final Color brand;
  final Color onBrand;
  final Color positive;
  final Color positiveBg;
  final Color warnBg;
  final Color warnInk;
  final Color infoBg;
  final Color infoInk;
  final Color infoBorder;
  final Color starActive;
  final Color danger;
  final Color navBg;

  const AppPaletteTokens({
    required this.canvas,
    required this.surface,
    required this.surfaceHigh,
    required this.ink,
    required this.muted,
    required this.subtle,
    required this.border,
    required this.borderStrong,
    required this.divider,
    required this.segmentBg,
    required this.brand,
    required this.onBrand,
    required this.positive,
    required this.positiveBg,
    required this.warnBg,
    required this.warnInk,
    required this.infoBg,
    required this.infoInk,
    required this.infoBorder,
    required this.starActive,
    required this.danger,
    required this.navBg,
  });
}

class AppTokens {
  AppTokens._();

  static const light = AppPaletteTokens(
    canvas: Color(0xFFF2F1EC),
    surface: Color(0xFFFFFFFF),
    surfaceHigh: Color(0xFFECEAE3),
    ink: Color(0xFF16181B),
    muted: Color(0xFF5C5A55),
    subtle: Color(0xFF8A8780),
    border: Color(0xFFDAD8D0),
    borderStrong: Color(0xFFC9C7C0),
    divider: Color(0xFFECEAE3),
    segmentBg: Color(0xFFECEAE3),
    brand: Color(0xFF0F5257),
    onBrand: Color(0xFFFFFFFF),
    positive: Color(0xFF0F7B4F),
    positiveBg: Color(0xFFE6F3EC),
    warnBg: Color(0xFFFFF1D6),
    warnInk: Color(0xFF6B3D00),
    infoBg: Color(0xFFEAF2FA),
    infoInk: Color(0xFF0E3A66),
    infoBorder: Color(0xFFCFE0F1),
    starActive: Color(0xFFB07A00),
    danger: Color(0xFFA3141C),
    navBg: Color(0xFF16181B),
  );

  static const dark = AppPaletteTokens(
    canvas: Color(0xFF0F1113),
    surface: Color(0xFF181B1F),
    surfaceHigh: Color(0xFF252A31),
    ink: Color(0xFFF0EEE8),
    muted: Color(0xFFA9A79F),
    subtle: Color(0xFF8C8A82),
    border: Color(0xFF2C3036),
    borderStrong: Color(0xFF3F454E),
    divider: Color(0xFF24282E),
    segmentBg: Color(0xFF22262C),
    brand: Color(0xFF3FA3A9),
    onBrand: Color(0xFF0A1F21),
    positive: Color(0xFF4ADE80),
    positiveBg: Color(0xFF112A1E),
    warnBg: Color(0xFF2E210A),
    warnInk: Color(0xFFFCD34D),
    infoBg: Color(0xFF13263A),
    infoInk: Color(0xFF93C5FD),
    infoBorder: Color(0xFF234263),
    starActive: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    navBg: Color(0xFF2E343D),
  );

  static AppPaletteTokens of(BuildContext context) {
    return Theme.of(context).brightness == Brightness.dark ? dark : light;
  }

  /// Official HK MTR / LRT line colors keyed by line code.
  static const Map<String, Color> mtrLineColors = {
    'ISL': Color(0xFF007DC5),
    'EAL': Color(0xFF5EB7E8),
    'TWL': Color(0xFFE2231A),
    'KTL': Color(0xFF00AB4E),
    'TKL': Color(0xFF7D499D),
    'TCL': Color(0xFFF7943E),
    'AEL': Color(0xFF00888A),
    'DRL': Color(0xFFF173AC),
    'SIL': Color(0xFFBAC429),
    'TML': Color(0xFF923011),
    'LRT': Color(0xFFD3A809),
  };

  /// Accessible foreground color for each MTR / LRT line badge.
  static const Map<String, Color> mtrLineOnColors = {
    'ISL': Color(0xFFFFFFFF),
    'EAL': Color(0xFF0B2A3B),
    'TWL': Color(0xFFFFFFFF),
    'KTL': Color(0xFF16181B),
    'TKL': Color(0xFFFFFFFF),
    'TCL': Color(0xFF16181B),
    'AEL': Color(0xFFFFFFFF),
    'DRL': Color(0xFF16181B),
    'SIL': Color(0xFF16181B),
    'TML': Color(0xFFFFFFFF),
    'LRT': Color(0xFF16181B),
  };

  static Color mtrLineColor(String lineCode) =>
      mtrLineColors[lineCode.toUpperCase()] ?? OperatorColors.mtrBrand;

  static Color mtrLineOnColor(String lineCode) =>
      mtrLineOnColors[lineCode.toUpperCase()] ?? const Color(0xFFFFFFFF);
}

class OperatorColors {
  OperatorColors._();

  static const Color kmb = Color(0xFFD7111B);
  static const Color onKmb = Color(0xFFFFFFFF);

  static const Color ctb = Color(0xFFF5C400);
  static const Color onCtb = Color(0xFF16181B);

  static const Color nlb = Color(0xFF2C8C7E);
  static const Color onNlb = Color(0xFF16181B);

  static const Color gmb = Color(0xFF00744A);
  static const Color onGmb = Color(0xFFFFFFFF);

  static const Color lwb = Color(0xFFF26B21);
  static const Color onLwb = Color(0xFF16181B);

  static const Color tram = Color(0xFF007549);
  static const Color onTram = Color(0xFFFFFFFF);

  static const Color ferry = Color(0xFF1D3F72);
  static const Color onFerry = Color(0xFFFFFFFF);

  static const Color starFerry = Color(0xFF14532D);
  static const Color onStarFerry = Color(0xFFFFFFFF);

  static const Color sunFerry = Color(0xFFC2410C);
  static const Color onSunFerry = Color(0xFFFFFFFF);

  static const Color hkkfFerry = Color(0xFF0E7490);
  static const Color onHkkfFerry = Color(0xFFFFFFFF);

  static const Color discoveryBayFerry = Color(0xFF3730A3);
  static const Color onDiscoveryBayFerry = Color(0xFFFFFFFF);

  static const Color mtrBrand = Color(0xFFAC2E44);
  static const Color onMtrBrand = Color(0xFFFFFFFF);

  static const Color walkDash = Color(0xFFBDBAB1);
}
