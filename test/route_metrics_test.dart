import 'package:flutter_test/flutter_test.dart';
import 'package:session_based_tracking_app/src/utils/route_metrics.dart';

void main() {
  group('distance labels', () {
    test('metres below one kilometre, never rounds to 1000 m', () {
      expect(RouteMetrics.distanceLabel(0), '0 m');
      expect(RouteMetrics.distanceLabel(320), '320 m');
      expect(RouteMetrics.distanceLabel(999.4), '999 m');
      expect(RouteMetrics.distanceLabel(999.6), '1.0 km');
    });

    test('kilometres use one decimal, not raw metres', () {
      expect(RouteMetrics.distanceLabel(1000), '1.0 km');
      expect(RouteMetrics.distanceLabel(1234), '1.2 km');
      expect(RouteMetrics.distanceLabel(1440), '1.4 km');
      expect(RouteMetrics.distanceLabel(15700), '15.7 km');
    });

    test('invalid values degrade to zero instead of NaN', () {
      expect(RouteMetrics.distanceLabel(double.nan), '0 m');
      expect(RouteMetrics.distanceLabel(double.infinity), '0 m');
      expect(RouteMetrics.distanceLabel(-5), '0 m');
    });
  });

  group('ETA labels', () {
    test('seconds under a minute', () {
      expect(RouteMetrics.etaLabel(0), '0s');
      expect(RouteMetrics.etaLabel(45), '45s');
      expect(RouteMetrics.etaLabel(60), '60s');
    });

    test('minutes and seconds above a minute', () {
      expect(RouteMetrics.etaLabel(61), '1m 1s');
      expect(RouteMetrics.etaLabel(200), '3m 20s');
      expect(RouteMetrics.etaLabel(720), '12m');
    });

    test('negative values clamp to zero', () {
      expect(RouteMetrics.etaLabel(-30), '0s');
    });
  });

  group('walking estimate', () {
    test('uses 1.4 m/s', () {
      expect(RouteMetrics.walkingSeconds(140), 100);
      expect(RouteMetrics.walkingSeconds(1.4), 1);
    });

    test('handles zero and invalid distances', () {
      expect(RouteMetrics.walkingSeconds(0), 0);
      expect(RouteMetrics.walkingSeconds(-10), 0);
      expect(RouteMetrics.walkingSeconds(double.nan), 0);
    });
  });
}
