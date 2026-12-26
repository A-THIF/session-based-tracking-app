import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:session_based_tracking_app/src/utils/location_gate.dart';

void main() {
  group('LocationGate', () {
    test('always accepts first fix even with poor accuracy', () {
      final gate = LocationGate();
      final res = gate.process(
        latitude: 12.9000,
        longitude: 80.2000,
        accuracy: 80.0,
        speedMps: 0.0,
      );
      expect(res.accepted, true);
      expect(res.position?.latitude, 12.9000);
    });

    test('ignores fixes with accuracy worse than 30m after first fix', () {
      final gate = LocationGate();
      gate.process(
        latitude: 12.9000,
        longitude: 80.2000,
        accuracy: 5.0,
        speedMps: 1.5,
      );
      final rejected = gate.process(
        latitude: 12.9010,
        longitude: 80.2010,
        accuracy: 35.0,
        speedMps: 2.0,
      );
      expect(rejected.accepted, false);
      expect(rejected.position?.latitude, 12.9000);
    });

    test('holds position when stationary until 3 consecutive fixes fall outside max(8m, accuracy)', () {
      final gate = LocationGate();
      gate.process(
        latitude: 12.9000,
        longitude: 80.2000,
        accuracy: 5.0,
        speedMps: 0.0,
      );

      // Small jitter within 8m -> held
      final jitter = gate.process(
        latitude: 12.90003,
        longitude: 80.20003,
        accuracy: 5.0,
        speedMps: 0.2,
      );
      expect(jitter.isStationary, true);
      expect(jitter.position?.latitude, 12.9000);

      // 1st and 2nd fixes outside (~20m north) -> still held
      final out1 = gate.process(
        latitude: 12.9002,
        longitude: 80.2000,
        accuracy: 5.0,
        speedMps: 0.2,
      );
      expect(out1.isStationary, true);
      expect(out1.position?.latitude, 12.9000);

      final out2 = gate.process(
        latitude: 12.9002,
        longitude: 80.2000,
        accuracy: 5.0,
        speedMps: 0.2,
      );
      expect(out2.isStationary, true);
      expect(out2.position?.latitude, 12.9000);

      // 3rd consecutive fix outside -> breaks lock and moves
      final out3 = gate.process(
        latitude: 12.9002,
        longitude: 80.2000,
        accuracy: 5.0,
        speedMps: 0.2,
      );
      expect(out3.isStationary, false);
      expect(out3.position?.latitude, greaterThan(12.9000));
    });

    test('seed carries position across handover and rejects poor first fix (> 30m)', () {
      final gate = LocationGate();
      gate.seed(
        const LatLng(12.9500, 80.2500),
        accuracy: 6.0,
      );

      // Immediately after handover, a poor accuracy fix (> 30m) must be rejected.
      final poor = gate.process(
        latitude: 12.9600,
        longitude: 80.2600,
        accuracy: 45.0,
        speedMps: 1.5,
      );
      expect(poor.accepted, false);
      expect(poor.position?.latitude, 12.9500);
      expect(poor.position?.longitude, 80.2500);
    });
  });
}
