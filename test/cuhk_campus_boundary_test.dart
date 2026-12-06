import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_transit_app/services/transit_database.dart';
import 'package:hk_transit_app/services/zone_service.dart';

double _minDistToRingsM(
  List<List<(double, double)>> polys,
  double lat,
  double lng,
) {
  final cosLat = cos(lat * pi / 180.0);
  const mPerLat = 111320.0;
  final mPerLng = 111320.0 * cosLat;
  double best = double.infinity;
  for (final poly in polys) {
    final n = poly.length;
    for (int i = 0; i < n; i++) {
      final a = poly[i];
      final b = poly[(i + 1) % n];
      final ax = (a.$2 - lng) * mPerLng;
      final ay = (a.$1 - lat) * mPerLat;
      final bx = (b.$2 - lng) * mPerLng;
      final by = (b.$1 - lat) * mPerLat;
      final dx = bx - ax;
      final dy = by - ay;
      final len2 = dx * dx + dy * dy;
      final t = len2 == 0.0 ? 0.0 : (-(ax * dx + ay * dy) / len2).clamp(0.0, 1.0);
      final px = ax + t * dx;
      final py = ay + t * dy;
      final d = sqrt(px * px + py * py);
      if (d < best) best = d;
    }
  }
  return best;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('CUHK campus MultiPolygon boundary: outside vs inside assertions', () async {
    final db = TransitDatabase.instance;
    await db.ensureLoaded();
    await ZoneService.instance.ensurePrecomputed(db);

    final raw = await rootBundle.loadString('assets/cuhk_campus.json');
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final rawPolys = decoded['polygons'] as List<dynamic>;
    final polys = rawPolys
        .map((p) => (p as List<dynamic>)
            .map((pt) => ((pt[0] as num).toDouble(), (pt[1] as num).toDouble()))
            .toList())
        .toList();

    final zs = ZoneService.instance;

    // OUTSIDE: 20013016 and 2 nearest stops to it, plus Fo Tan station
    final s20013016 = db.stops.firstWhere((s) => s.stopId == '20013016');
    final nearest2 = db.stops
        .where((s) => s.stopId != '20013016')
        .map((s) => (
              s,
              TransitDatabase.distanceMeters(
                s20013016.lat,
                s20013016.lng,
                s.lat,
                s.lng,
              ),
            ))
        .toList()
      ..sort((a, b) => a.$2.compareTo(b.$2));

    final fotan = db.stops.firstWhere((s) => s.stopId == 'FOT');
    final outsideCases = <(String, double, double)>[
      ('20013016 (Lek Ping Rd)', s20013016.lat, s20013016.lng),
      ('Nearest1 ${nearest2[0].$1.stopId}', nearest2[0].$1.lat, nearest2[0].$1.lng),
      ('Nearest2 ${nearest2[1].$1.stopId}', nearest2[1].$1.lat, nearest2[1].$1.lng),
      ('Fo Tan (FOT)', fotan.lat, fotan.lng),
    ];

    for (final (label, lat, lng) in outsideCases) {
      final d = _minDistToRingsM(polys, lat, lng);
      // ignore: avoid_print
      print('OUTSIDE $label: minDistToRing=${d.toStringAsFixed(1)}m');
      expect(zs.isInsideCuhkCampus(lat, lng), isFalse, reason: '$label must be outside');
    }

    bool strictInPolygon(double lat, double lng) {
      for (final poly in polys) {
        bool inside = false;
        final n = poly.length;
        int j = n - 1;
        for (int i = 0; i < n; i++) {
          final yi = poly[i].$1;
          final xi = poly[i].$2;
          final yj = poly[j].$1;
          final xj = poly[j].$2;
          if (((yi > lat) != (yj > lat)) &&
              (lng <
                  (xj - xi) *
                          (lat - yi) /
                          ((yj - yi) == 0 ? 1e-18 : (yj - yi)) +
                      xi)) {
            inside = !inside;
          }
          j = i;
        }
        if (inside) return true;
      }
      return false;
    }

    // INSIDE: University station, Chung Chi gate, Four-Pillars, 72A stop, hole point
    final kmb72a = db.stops.firstWhere((s) => s.stopId == 'BA62013252AC96B5');
    final insideCases = <(String, double, double, bool)>[
      ('University station', 22.413194, 114.209925, true),
      ('Chung Chi gate', 22.413069, 114.208729, true),
      ('Four-Pillars', 22.418028, 114.202952, true),
      ('72A stop BA62013252AC96B5', kmb72a.lat, kmb72a.lng, true),
      ('Hole point (22.4235,114.2030)', 22.4235, 114.2030, false),
    ];

    for (final (label, lat, lng, requireStrict) in insideCases) {
      final d = _minDistToRingsM(polys, lat, lng);
      final strictIn = strictInPolygon(lat, lng);
      final withinBuf = !strictIn && d <= 30.0;
      // ignore: avoid_print
      print(
        'INSIDE  $label: minDistToRing=${d.toStringAsFixed(1)}m '
        'strictInPolygon=$strictIn withinBuffer=$withinBuf',
      );
      expect(zs.isInsideCuhkCampus(lat, lng), isTrue, reason: '$label must be inside');
    }
  });
}
