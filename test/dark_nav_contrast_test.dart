import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/theme/app_theme.dart';
import 'package:hk_transit_app/theme/app_tokens.dart';

double _relativeLuminance(Color c) {
  double lin(double v) =>
      v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b);
}

double _contrastRatio(Color a, Color b) {
  final l1 = _relativeLuminance(a);
  final l2 = _relativeLuminance(b);
  final hi = math.max(l1, l2);
  final lo = math.min(l1, l2);
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  test('Dark mode bottom nav bar has >= 1.3:1 contrast vs scaffold/surface and light mode is unchanged', () {
    final darkTheme = AppTheme.dark();
    final lightTheme = AppTheme.light();

    final darkBg = darkTheme.scaffoldBackgroundColor;
    final darkNavThemeBg = darkTheme.navigationBarTheme.backgroundColor!;
    final darkNavToken = AppTokens.dark.navBg;
    final darkSurface = AppTokens.dark.surface;

    final darkThemeRatio = _contrastRatio(darkNavThemeBg, darkBg);
    final darkTokenCanvasRatio = _contrastRatio(darkNavToken, darkBg);
    final darkTokenSurfaceRatio = _contrastRatio(darkNavToken, darkSurface);

    final lightBg = lightTheme.scaffoldBackgroundColor;
    final lightNavThemeBg = lightTheme.navigationBarTheme.backgroundColor!;
    final lightNavToken = AppTokens.light.navBg;
    final lightThemeRatio = _contrastRatio(lightNavThemeBg, lightBg);
    final lightTokenRatio = _contrastRatio(lightNavToken, lightBg);

    // Dark mode nav bar contrast >= 1.3:1 against both scaffold background and surface
    expect(darkThemeRatio, greaterThanOrEqualTo(1.3),
        reason: 'dark navigationBarTheme.backgroundColor vs scaffoldBackgroundColor = ${darkThemeRatio.toStringAsFixed(3)}');
    expect(darkTokenCanvasRatio, greaterThanOrEqualTo(1.3),
        reason: 'AppTokens.dark.navBg vs canvas = ${darkTokenCanvasRatio.toStringAsFixed(3)}');
    expect(darkTokenSurfaceRatio, greaterThanOrEqualTo(1.3),
        reason: 'AppTokens.dark.navBg vs surface = ${darkTokenSurfaceRatio.toStringAsFixed(3)}');

    // Light mode unchanged
    expect(lightBg, const Color(0xFFF2F1EC));
    expect(lightNavThemeBg, const Color(0xFFFFFFFF));
    expect(lightNavToken, const Color(0xFF16181B));
    expect(lightThemeRatio, closeTo(1.131, 0.01));
    expect(lightTokenRatio, closeTo(15.728, 0.01));
  });
}
