import 'dart:math';

/// Pure geospatial math & Hong Kong coordinate transformation utilities.
///
/// Zero Flutter UI dependencies — designed to be cleanly extractable and testable.
class HkGeoUtils {
  HkGeoUtils._();

  /// Mean Earth radius in meters (WGS84 spherical approximation for Haversine).
  static const double earthRadiusMeters = 6371000.0;

  // International Hayford (1910) ellipsoid parameters for HK80 Datum (EPSG:2326)
  static const double _hk80A = 6378388.0;
  static const double _hk80F = 1.0 / 297.0;
  static const double _hk80E2 = 2.0 * _hk80F - _hk80F * _hk80F;

  // HK1980 Grid Transverse Mercator projection origin (old Trig 2)
  static const double _n0 = 819069.80;
  static const double _e0 = 836694.05;
  static const double _m0 = 1.0;
  static const double _phi0Rad =
      (22.0 + 18.0 / 60.0 + 43.68 / 3600.0) * pi / 180.0;
  static const double _lambda0Rad =
      (114.0 + 10.0 / 60.0 + 42.80 / 3600.0) * pi / 180.0;

  // Official Lands Department HK80 -> WGS84 geographic datum shift (arc-seconds)
  static const double _latShiftDeg = -5.5 / 3600.0;
  static const double _lngShiftDeg = 8.8 / 3600.0;

  // Precomputed meridian arc coefficients
  static const double _a0 = 1.0 -
      _hk80E2 / 4.0 -
      3.0 * _hk80E2 * _hk80E2 / 64.0 -
      5.0 * _hk80E2 * _hk80E2 * _hk80E2 / 256.0;
  static const double _a2 = (3.0 / 8.0) *
      (_hk80E2 +
          _hk80E2 * _hk80E2 / 4.0 +
          15.0 * _hk80E2 * _hk80E2 * _hk80E2 / 128.0);
  static const double _a4 = (15.0 / 256.0) *
      (_hk80E2 * _hk80E2 + 3.0 * _hk80E2 * _hk80E2 * _hk80E2 / 4.0);
  static const double _a6 = 35.0 * _hk80E2 * _hk80E2 * _hk80E2 / 3072.0;

  static final double _mOrigin = _meridianDistance(_phi0Rad);

  static double _meridianDistance(double phiRad) {
    return _hk80A *
        (_a0 * phiRad -
            _a2 * sin(2.0 * phiRad) +
            _a4 * sin(4.0 * phiRad) -
            _a6 * sin(6.0 * phiRad));
  }

  static double _meridianDerivative(double phiRad) {
    return _hk80A *
        (_a0 -
            2.0 * _a2 * cos(2.0 * phiRad) +
            4.0 * _a4 * cos(4.0 * phiRad) -
            6.0 * _a6 * cos(6.0 * phiRad));
  }

  /// Calculates the exact great-circle distance in meters between two WGS84
  /// coordinates using the Haversine formula.
  static double haversineMeters(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const double degToRad = pi / 180.0;
    final dLat = (lat2 - lat1) * degToRad;
    final dLng = (lng2 - lng1) * degToRad;
    final sinDLat = sin(dLat * 0.5);
    final sinDLng = sin(dLng * 0.5);
    final a = sinDLat * sinDLat +
        cos(lat1 * degToRad) * cos(lat2 * degToRad) * sinDLng * sinDLng;
    final clampedA = a.clamp(0.0, 1.0);
    final c = 2.0 * atan2(sqrt(clampedA), sqrt(1.0 - clampedA));
    return earthRadiusMeters * c;
  }

  /// Converts Hong Kong 1980 Grid coordinates ([northing] = `y`, [easting] = `x`)
  /// in EPSG:2326 to WGS84 geographic coordinates `(lat, lng)` in EPSG:4326.
  ///
  /// Uses the Hong Kong Lands Department Transverse Mercator inverse projection
  /// followed by the official HK80 -> WGS84 datum shift (`-5.5"` lat, `+8.8"` lng).
  static ({double lat, double lng}) hk1980ToWgs84({
    required double northing,
    required double easting,
  }) {
    final deltaN = northing - _n0;
    final deltaE = easting - _e0;
    final mP = (deltaN + _mOrigin) / _m0;

    // Solve for foot-point latitude phiP via Newton-Raphson
    double phiP = mP / (_hk80A * _a0);
    for (int i = 0; i < 6; i++) {
      final fVal = _meridianDistance(phiP) - mP;
      final dfVal = _meridianDerivative(phiP);
      phiP -= fVal / dfVal;
    }

    final sinP = sin(phiP);
    final cosP = cos(phiP);
    final tanP = tan(phiP);
    final tanP2 = tanP * tanP;
    final sinP2 = sinP * sinP;

    final denom = sqrt(1.0 - _hk80E2 * sinP2);
    final nuP = _hk80A / denom;
    final rhoP = _hk80A * (1.0 - _hk80E2) / (denom * denom * denom);
    final psiP = nuP / rhoP;

    final x = deltaE / (_m0 * nuP);
    final x2 = x * x;
    final x3 = x2 * x;
    final x5 = x3 * x2;

    final phiHk80 = phiP -
        (tanP / (_m0 * rhoP)) * (deltaE * x / 2.0) +
        (tanP / (24.0 * _m0 * rhoP)) *
            deltaE *
            x3 *
            (-4.0 * psiP * psiP +
                9.0 * psiP * (1.0 - tanP2) +
                12.0 * tanP2);

    final lambdaHk80 = _lambda0Rad +
        (1.0 / cosP) *
            (x -
                (x3 / 6.0) * (psiP + 2.0 * tanP2) +
                (x5 / 120.0) *
                    (-4.0 * psiP * psiP * psiP * (1.0 - 6.0 * tanP2) +
                        psiP * psiP * (9.0 - 68.0 * tanP2) +
                        72.0 * psiP * tanP2 +
                        24.0 * tanP2 * tanP2));

    const double radToDeg = 180.0 / pi;
    final latWgs84 = phiHk80 * radToDeg + _latShiftDeg;
    final lngWgs84 = lambdaHk80 * radToDeg + _lngShiftDeg;
    return (lat: latWgs84, lng: lngWgs84);
  }

  /// Checks whether a coordinate pair falls within Hong Kong's bounding box.
  static bool isValidHongKongWgs84(double lat, double lng) {
    return lat >= 22.12 && lat <= 22.58 && lng >= 113.80 && lng <= 114.48;
  }

  /// Checks whether `(easting, northing)` looks like a valid HK1980 Grid coordinate.
  static bool isValidHk1980Grid(double easting, double northing) {
    return easting >= 795000.0 &&
        easting <= 870000.0 &&
        northing >= 795000.0 &&
        northing <= 855000.0;
  }
}
