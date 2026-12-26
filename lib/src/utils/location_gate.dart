import 'dart:math' as math;
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'kalman_filter.dart';

/// Maximum GPS accuracy (in metres) accepted after the first fix.
const double kMaxAcceptedAccuracyMeters = 30.0;

/// Speed (m/s) below which the device is considered stationary.
const double kStationarySpeedMps = 0.8;

/// Minimum radius (m) around the held position while stationary.
const double kMinStationaryRadiusMeters = 8.0;

/// Consecutive fixes outside the stationary radius required to break lock.
const int kStationaryBreakoutFixes = 3;

/// Approximate metres per degree of latitude (used to convert accuracy in
/// metres into degrees² variance for [KalmanFilter]).
const double kEarthMetersPerDegreeLat = 111320.0;

class LocationGateResult {
  final bool accepted;
  final bool isStationary;
  final LatLng? position;
  final double accuracy;

  const LocationGateResult({
    required this.accepted,
    required this.isStationary,
    required this.position,
    required this.accuracy,
  });
}

/// Filters raw GPS fixes:
/// 1. Accuracy check (always accepts first fix; ignores accuracy > 30 m after).
/// 2. Stationary lock (if speed < 0.8 m/s, holds position until 3 consecutive
///    fixes fall outside max(8 m, accuracy) of the held point).
/// 3. Accuracy-scaled Kalman smoothing (in consistent degrees² units).
class LocationGate {
  final KalmanFilter _latFilter = KalmanFilter(q: 1e-10, r: 1e-9);
  final KalmanFilter _lngFilter = KalmanFilter(q: 1e-10, r: 1e-9);

  bool _hasFirstFix = false;
  LatLng? _heldPosition;
  int _outsideCount = 0;

  void reset() {
    _hasFirstFix = false;
    _heldPosition = null;
    _outsideCount = 0;
  }

  /// Seeds the gate with the last accepted position carried over from the
  /// previous publisher (foreground ↔ background handover). Because
  /// `_hasFirstFix` becomes true, the very next fix is still accuracy-gated
  /// (> 30 m rejected) and stationary-locked against this position.
  void seed(LatLng position, {double accuracy = kMinStationaryRadiusMeters}) {
    _hasFirstFix = true;
    _heldPosition = position;
    _outsideCount = 0;
    _latFilter.reset(position.latitude);
    _lngFilter.reset(position.longitude);
  }

  /// Converts horizontal accuracy (metres) to variance in degrees².
  static double accuracyToDegreeVariance(double accuracyMeters) {
    final clamped = math.max(1.0, accuracyMeters);
    final deg = clamped / kEarthMetersPerDegreeLat;
    return deg * deg;
  }

  LocationGateResult process({
    required double latitude,
    required double longitude,
    required double accuracy,
    required double speedMps,
  }) {
    final raw = LatLng(latitude, longitude);
    final safeAccuracy =
        (accuracy.isFinite && accuracy > 0) ? accuracy : kMinStationaryRadiusMeters;
    final safeSpeed = (speedMps.isFinite && speedMps >= 0) ? speedMps : 0.0;

    // 1. Accuracy gate: always accept the first fix.
    if (!_hasFirstFix) {
      _hasFirstFix = true;
      _latFilter.reset(latitude);
      _lngFilter.reset(longitude);
      _heldPosition = raw;
      _outsideCount = 0;
      return LocationGateResult(
        accepted: true,
        isStationary: safeSpeed < kStationarySpeedMps,
        position: raw,
        accuracy: safeAccuracy,
      );
    }

    if (safeAccuracy > kMaxAcceptedAccuracyMeters) {
      return LocationGateResult(
        accepted: false,
        isStationary: true,
        position: _heldPosition,
        accuracy: safeAccuracy,
      );
    }

    // 2. Stationary lock
    if (safeSpeed < kStationarySpeedMps && _heldPosition != null) {
      final dist = Geolocator.distanceBetween(
        _heldPosition!.latitude,
        _heldPosition!.longitude,
        latitude,
        longitude,
      );
      final threshold = math.max(kMinStationaryRadiusMeters, safeAccuracy);
      if (dist <= threshold) {
        _outsideCount = 0;
        return LocationGateResult(
          accepted: true,
          isStationary: true,
          position: _heldPosition,
          accuracy: safeAccuracy,
        );
      }

      _outsideCount++;
      if (_outsideCount < kStationaryBreakoutFixes) {
        return LocationGateResult(
          accepted: true,
          isStationary: true,
          position: _heldPosition,
          accuracy: safeAccuracy,
        );
      }
      // 3 consecutive fixes outside -> break lock.
      _outsideCount = 0;
    } else {
      _outsideCount = 0;
    }

    // 3. Accuracy-scaled Kalman filter
    final r = accuracyToDegreeVariance(safeAccuracy);
    final smoothed = LatLng(
      _latFilter.filter(latitude, measurementNoise: r),
      _lngFilter.filter(longitude, measurementNoise: r),
    );
    _heldPosition = smoothed;

    return LocationGateResult(
      accepted: true,
      isStationary: false,
      position: smoothed,
      accuracy: safeAccuracy,
    );
  }
}
