class KalmanFilter {
  final double _q; // Process noise
  final double _r; // Default measurement noise
  double _x = 0; // Estimated value
  double _p = 1; // Estimation error covariance
  double _k = 0; // Kalman gain

  KalmanFilter({double q = 0.001, double r = 0.01}) : _q = q, _r = r;

  double filter(double measurement, {double? measurementNoise}) {
    final r = (measurementNoise != null && measurementNoise > 0)
        ? measurementNoise
        : _r;
    _p = _p + _q;
    _k = _p / (_p + r);
    _x = _x + _k * (measurement - _x);
    _p = (1 - _k) * _p;
    return _x;
  }

  void reset(double value) {
    _x = value;
    _p = 1.0;
  }
}
