import 'dart:math' as math;

/// Single source of truth for the numbers shown in the proximity card.
///
/// Before this existed, the route-based values from the routing provider were
/// recomputed on every GPS tick as a straight-line/walking estimate, so the
/// card flickered between two different measurements. Keeping the formatting
/// (and the walking-speed conversion) in one place means the routed number and
/// the fallback number are produced by the same rules.
class RouteMetrics {
  /// Average walking speed behind the "ETA (walking)" readout.
  static const double walkingSpeedMps = 1.4;

  /// `320 m` / `1.4 km` — never shows `1000 m` or a bare metre count >= 1 km.
  static String distanceLabel(double meters) {
    final value = (meters.isFinite && meters > 0) ? meters : 0.0;
    final roundedMeters = value.round();
    if (roundedMeters >= 1000) {
      return '${(value / 1000).toStringAsFixed(1)} km';
    }
    return '$roundedMeters m';
  }

  /// `45s` / `3m 20s` / `12m`
  static String etaLabel(int seconds) {
    final value = seconds > 0 ? seconds : 0;
    if (value > 60) {
      final minutes = value ~/ 60;
      final rest = value % 60;
      return rest == 0 ? '${minutes}m' : '${minutes}m ${rest}s';
    }
    return '${value}s';
  }

  /// Walking time for a distance, in whole seconds.
  static int walkingSeconds(double meters) {
    if (!meters.isFinite || meters <= 0) return 0;
    return math.max(0, (meters / walkingSpeedMps).round());
  }
}
