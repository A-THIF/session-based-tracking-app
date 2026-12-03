import 'package:flutter_test/flutter_test.dart';
import 'package:session_based_tracking_app/src/services/ably_service.dart';
import 'package:session_based_tracking_app/src/services/background_tracking.dart';

/// Records the commands the UI isolate would send to the background isolate.
class _FakeIsolate {
  final List<String> methods = [];
  final List<Map<String, dynamic>?> args = [];

  void send(String method, [Map<String, dynamic>? payload]) {
    methods.add(method);
    args.add(payload);
  }
}

void main() {
  group('BackgroundTracking lifecycle commands', () {
    test('start sends startTracking with the session payload', () async {
      final fake = _FakeIsolate();
      final tracking = BackgroundTracking(send: fake.send);

      await tracking.start(
        sessionCode: 'ABC123',
        deviceId: 'device-1',
        backendUrl: 'https://example.test',
      );

      expect(fake.methods, ['startTracking']);
      expect(fake.args.single, {
        'sessionCode': 'ABC123',
        'deviceId': 'device-1',
        'backendUrl': 'https://example.test',
      });
      expect(tracking.isRunning, isTrue);
    });

    test('stop sends stopService and marks tracking as stopped', () async {
      final fake = _FakeIsolate();
      final tracking = BackgroundTracking(send: fake.send);

      await tracking.start(
        sessionCode: 'ABC123',
        deviceId: 'device-1',
        backendUrl: 'https://example.test',
      );
      await tracking.stop();

      expect(fake.methods, ['startTracking', 'stopService']);
      expect(tracking.isRunning, isFalse);
    });

    test('stop is safe when tracking was never started', () async {
      final fake = _FakeIsolate();
      final tracking = BackgroundTracking(send: fake.send);

      await expectLater(tracking.stop(), completes);

      expect(fake.methods, ['stopService']);
      expect(tracking.isRunning, isFalse);
    });

    test('repeated stop calls never throw or pile up', () async {
      final fake = _FakeIsolate();
      final tracking = BackgroundTracking(send: fake.send);

      await tracking.stop();
      await tracking.stop();
      await tracking.stop();

      expect(fake.methods, everyElement('stopService'));
      expect(tracking.isRunning, isFalse);
    });

    test('concurrent stop calls are coalesced', () async {
      final fake = _FakeIsolate();
      final tracking = BackgroundTracking(send: fake.send);

      await Future.wait([tracking.stop(), tracking.stop()]);

      expect(fake.methods, ['stopService']);
    });

    test('a failing platform channel never surfaces as a crash', () async {
      final tracking = BackgroundTracking(
        send: (method, [args]) => throw StateError('engine already gone'),
      );

      await expectLater(tracking.stop(), completes);
      expect(tracking.isRunning, isFalse);
    });

    test('a new session can start after a stop', () async {
      final fake = _FakeIsolate();
      final tracking = BackgroundTracking(send: fake.send);

      await tracking.start(
        sessionCode: 'FIRST1',
        deviceId: 'device-1',
        backendUrl: 'https://example.test',
      );
      await tracking.stop();
      await tracking.start(
        sessionCode: 'NEXT22',
        deviceId: 'device-1',
        backendUrl: 'https://example.test',
      );

      expect(fake.methods, [
        'startTracking',
        'stopService',
        'startTracking',
      ]);
      expect(fake.args.last?['sessionCode'], 'NEXT22');
      expect(tracking.isRunning, isTrue);
    });
  });

  group('AblyService publishing after teardown', () {
    test('publishLocation is a no-op once the connection is disposed', () {
      final service = AblyService();

      // A GPS packet that arrives after leave/termination must be dropped,
      // not thrown from the stream callback.
      expect(() => service.publishLocation('device-1', 12.9, 80.2), returnsNormally);

      service.dispose();
      expect(() => service.publishLocation('device-1', 12.9, 80.2), returnsNormally);
    });
  });
}
