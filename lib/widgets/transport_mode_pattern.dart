import 'package:flutter/material.dart';
import '../models/transit_models.dart';

/// Distinct visual pattern assigned to each Hong Kong public transport mode
/// so operators remain easily distinguishable even for similar hues or
/// color-vision deficiency.
enum TransportPattern {
  solid,
  diagonalStripes,
  horizontalStripes,
  verticalStripes,
  dots,
  grid,
  waves,
  diamonds,
  railTrack,
  dashedTrack,
  chevron,
}

extension TransportModePatternX on TransportMode {
  TransportPattern get pattern => TransportPattern.solid;

  String get patternLabel {
    switch (pattern) {
      case TransportPattern.solid:
        return '純色';
      case TransportPattern.diagonalStripes:
        return '斜紋';
      case TransportPattern.horizontalStripes:
        return '橫紋';
      case TransportPattern.verticalStripes:
        return '直紋';
      case TransportPattern.dots:
        return '圓點';
      case TransportPattern.grid:
        return '格紋';
      case TransportPattern.waves:
        return '波紋';
      case TransportPattern.diamonds:
        return '菱格';
      case TransportPattern.railTrack:
        return '雙軌';
      case TransportPattern.dashedTrack:
        return '虛線';
      case TransportPattern.chevron:
        return '折線';
    }
  }
}

/// CustomPainter that draws subtle, crisp geometric patterns inside badges
/// and map markers without obscuring foreground text.
class TransportPatternPainter extends CustomPainter {
  final TransportPattern pattern;
  final Color strokeColor;

  const TransportPatternPainter({
    required this.pattern,
    this.strokeColor = const Color(0x33FFFFFF),
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (pattern == TransportPattern.solid || size.isEmpty) return;

    final paint = Paint()
      ..color = strokeColor
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    final fillPaint = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.fill;

    switch (pattern) {
      case TransportPattern.solid:
        break;
      case TransportPattern.diagonalStripes:
        const step = 7.0;
        for (double x = -size.height; x < size.width + size.height; x += step) {
          canvas.drawLine(
            Offset(x, size.height),
            Offset(x + size.height, 0),
            paint,
          );
        }
        break;
      case TransportPattern.horizontalStripes:
        const step = 5.0;
        for (double y = 3.0; y < size.height; y += step) {
          canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
        }
        break;
      case TransportPattern.verticalStripes:
        const step = 5.5;
        for (double x = 3.0; x < size.width; x += step) {
          canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
        }
        break;
      case TransportPattern.dots:
        const step = 7.0;
        for (double y = 3.5; y < size.height; y += step) {
          final offset = ((y ~/ step) % 2 == 0) ? 0.0 : step * 0.5;
          for (double x = 3.5 + offset; x < size.width; x += step) {
            canvas.drawCircle(Offset(x, y), 1.3, fillPaint);
          }
        }
        break;
      case TransportPattern.grid:
        const step = 6.5;
        for (double x = 3.5; x < size.width; x += step) {
          canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
        }
        for (double y = 3.5; y < size.height; y += step) {
          canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
        }
        break;
      case TransportPattern.waves:
        const stepY = 6.0;
        for (double y = 4.0; y < size.height + 2; y += stepY) {
          final path = Path()..moveTo(0, y);
          for (double x = 0; x < size.width; x += 8.0) {
            path.quadraticBezierTo(x + 2, y - 2.2, x + 4, y);
            path.quadraticBezierTo(x + 6, y + 2.2, x + 8, y);
          }
          canvas.drawPath(path, paint);
        }
        break;
      case TransportPattern.diamonds:
        const step = 8.0;
        for (double x = -size.height; x < size.width + size.height; x += step) {
          canvas.drawLine(
            Offset(x, 0),
            Offset(x + size.height, size.height),
            paint,
          );
          canvas.drawLine(
            Offset(x, size.height),
            Offset(x + size.height, 0),
            paint,
          );
        }
        break;
      case TransportPattern.railTrack:
        canvas.drawLine(
          Offset(0, 2.5),
          Offset(size.width, 2.5),
          paint..strokeWidth = 1.6,
        );
        canvas.drawLine(
          Offset(0, size.height - 2.5),
          Offset(size.width, size.height - 2.5),
          paint..strokeWidth = 1.6,
        );
        break;
      case TransportPattern.dashedTrack:
        for (double x = 2.0; x < size.width; x += 7.0) {
          canvas.drawLine(Offset(x, 2.5), Offset(x + 4.0, 2.5), paint);
          canvas.drawLine(
            Offset(x, size.height - 2.5),
            Offset(x + 4.0, size.height - 2.5),
            paint,
          );
        }
        break;
      case TransportPattern.chevron:
        const stepX = 8.0;
        for (double y = 5.0; y < size.height + 4; y += 7.0) {
          final path = Path()..moveTo(0, y);
          for (double x = 0; x < size.width + stepX; x += stepX) {
            path.lineTo(x + stepX * 0.5, y - 3.0);
            path.lineTo(x + stepX, y);
          }
          canvas.drawPath(path, paint);
        }
        break;
    }
  }

  @override
  bool shouldRepaint(covariant TransportPatternPainter oldDelegate) {
    return oldDelegate.pattern != pattern ||
        oldDelegate.strokeColor != strokeColor;
  }
}

/// Patterned badge container for displaying route numbers or mode tags with
/// both brand color and distinct geometric pattern.
class TransportModeBadge extends StatelessWidget {
  final TransportMode mode;
  final Color? backgroundColor;
  final Color? textColor;
  final String text;
  final double? width;
  final EdgeInsetsGeometry padding;
  final double borderRadius;
  final double fontSize;

  const TransportModeBadge({
    super.key,
    required this.mode,
    required this.text,
    this.backgroundColor,
    this.textColor,
    this.width,
    this.padding = const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
    this.borderRadius = 6,
    this.fontSize = 11.5,
  });

  @override
  Widget build(BuildContext context) {
    final Color? borderColor;
    final Color bg;
    final Color fg;
    final Gradient? gradient;

    switch (mode) {
      case TransportMode.mtr:
        if (backgroundColor != null) {
          borderColor = null;
          bg = backgroundColor!;
          fg = textColor ?? mode.textColor;
        } else {
          borderColor = const Color(0xFFDC2626); // 紅色
          bg = Colors.white;
          fg = borderColor;
        }
        gradient = null;
        break;
      case TransportMode.ferry:
        borderColor = const Color(0xFF1D4ED8); // 藍色
        bg = Colors.white;
        fg = borderColor;
        gradient = null;
        break;
      case TransportMode.gmb:
        borderColor = const Color(0xFF16A34A); // 綠色
        bg = Colors.white;
        fg = borderColor;
        gradient = null;
        break;
      case TransportMode.nlb:
        borderColor = const Color(0xFF0D9488); // 湖水色
        bg = Colors.white;
        fg = borderColor;
        gradient = null;
        break;
      case TransportMode.starFerry:
        borderColor = const Color(0xFF374151); // 深灰色
        bg = Colors.white;
        fg = borderColor;
        gradient = null;
        break;
      case TransportMode.kmbCtb:
        borderColor = null;
        bg = const Color(0xFFDC2626);
        fg = textColor ?? Colors.white;
        gradient = const LinearGradient(
          colors: [Color(0xFFDC2626), Color(0xFFFACC15)],
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
        );
        break;
      default:
        borderColor = null;
        bg = backgroundColor ?? mode.color;
        fg = textColor ?? mode.textColor;
        gradient = null;
        break;
    }

    final displayText = text.trim().isNotEmpty ? text : mode.label;
    return Semantics(
      label: '${mode.label} $displayText',
      excludeSemantics: true,
      child: Container(
        width: width,
        padding: padding,
        alignment: width != null ? Alignment.center : null,
        decoration: BoxDecoration(
          color: gradient == null ? bg : null,
          gradient: gradient,
          borderRadius: BorderRadius.circular(borderRadius),
          border: borderColor != null
              ? Border.all(color: borderColor, width: 2.5)
              : null,
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            displayText,
            maxLines: 2,
            textAlign: TextAlign.center,
            softWrap: true,
            style: TextStyle(
              color: fg,
              fontWeight: FontWeight.w700,
              fontSize: fontSize,
            ),
          ),
        ),
      ),
    );
  }
}

/// Returns the text to display inside a route badge:
/// - For ferry, tram, starFerry, or routes without a routeNo, returns a concise
///   destination name (e.g. '尖沙咀', '中環', '筲箕灣').
/// - Otherwise returns `r.routeNo`.
String shortBadgeLabel(dynamic r) {
  if (r.mode != TransportMode.ferry &&
      r.mode != TransportMode.tram &&
      r.mode != TransportMode.starFerry &&
      r.routeNo.trim().isNotEmpty) {
    return r.routeNo;
  }
  var dest = r.destZh.replaceAll(RegExp(r'[\(（].*?[\)）]'), '').trim();
  const knownPlaces = [
    '啟德',
    '西九',
    '尖沙咀',
    '中環',
    '灣仔',
    '北角',
    '紅磡',
    '九龍城',
    '觀塘',
    '西灣河',
    '鯉魚門',
    '長洲',
    '梅窩',
    '坪洲',
    '榕樹灣',
    '索罟灣',
    '愉景灣',
    '珀麗灣',
    '馬灣',
    '屯門',
    '東涌',
    '大澳',
    '塔門',
    '馬料水',
    '西貢',
    '香港仔',
    '赤柱',
    '蒲台島',
    '東龍洲',
    '吉澳',
    '鴨洲',
    '荔枝窩',
    '黃石',
    '筲箕灣',
    '上環',
    '堅尼地城',
    '屈地街',
    '石塘咀',
    '跑馬地',
    '銅鑼灣',
    '天后',
    '西港城',
    '將軍澳',
    '深水埗',
    '荔枝角',
    '黃埔',
    '尖東',
    '柴灣',
    '小西灣',
  ];
  for (final place in knownPlaces) {
    if (dest.contains(place)) return place;
  }
  if (dest.contains('梳士巴利道')) return '尖沙咀';
  dest = dest
      .replaceAll(RegExp(r'[一二三四五六七八九十0-9]+號(梯台|梯枱|碼頭)'), '')
      .replaceAll(RegExp(r'(天星)?(渡輪|公眾)?碼頭$'), '')
      .replaceAll(RegExp(r'總站$'), '')
      .trim();
  return dest.isNotEmpty ? dest : r.mode.label;
}
