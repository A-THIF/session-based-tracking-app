// test/session_control_test.dart
//
// F-02: backend lifecycle events must stop GPS publishing immediately, both
// in the UI isolate and in the background location isolate.

import 'package:flutter_test/flutter_test.dart';
import 'package:session_based_tracking_app/src/services/session_control.dart';

const _self = '11111111-1111-4111-8111-111111111111';
const _other = '22222222-2222-4222-8222-222222222222';

void main() {
  group('F-02 terminal lifecycle message detection', () {
    test('session ended is terminal', () {
      expect(
        isTerminalLifecycleMessage(
          name: 'session_state',
          data: {'state': 'ended', 'reason': 'manual_termination'},
          deviceId: _self,
        ),
        isTrue,
      );
    });

    test('session started is not terminal', () {
      expect(
        isTerminalLifecycleMessage(
          name: 'session_state',
          data: {'state': 'started'},
          deviceId: _self,
        ),
        isFalse,
      );
    });

    test('own rejection and leave are terminal (case-insensitive id)', () {
      for (final status in ['rejected', 'left', 'REJECTED', 'Left']) {
        expect(
          isTerminalLifecycleMessage(
            name: 'participant_status',
            data: {'deviceId': _self.toUpperCase(), 'status': status},
            deviceId: _self,
          ),
          isTrue,
          reason: 'status=$status must stop this device',
        );
      }
    });

    test('non-terminal statuses never stop tracking', () {
      for (final status in ['pending', 'approved', 'disconnected']) {
        expect(
          isTerminalLifecycleMessage(
            name: 'participant_status',
            data: {'deviceId': _self, 'status': status},
            deviceId: _self,
          ),
          isFalse,
          reason: 'status=$status is not terminal',
        );
      }
    });

    test('another device rejection never stops this device', () {
      expect(
        isTerminalLifecycleMessage(
          name: 'participant_status',
          data: {'deviceId': _other, 'status': 'rejected'},
          deviceId: _self,
        ),
        isFalse,
      );
    });

    test('malformed or unrelated messages are ignored', () {
      expect(
        isTerminalLifecycleMessage(
          name: 'session_state',
          data: 'not-a-map',
          deviceId: _self,
        ),
        isFalse,
      );
      expect(
        isTerminalLifecycleMessage(
          name: 'participant_status',
          data: {'deviceId': _self, 'status': 'rejected'},
          deviceId: '',
        ),
        isFalse,
      );
      expect(
        isTerminalLifecycleMessage(
          name: 'location_update',
          data: {'deviceId': _self, 'status': 'rejected'},
          deviceId: _self,
        ),
        isFalse,
      );
    });
  });

  group('F-02 permanent background auth denial', () {
    test('401/403/404/410 are permanent', () {
      for (final status in [401, 403, 404, 410]) {
        expect(isPermanentAuthDeniedStatus(status), isTrue);
      }
    });

    test('transient failures and client errors are not permanent', () {
      for (final status in [400, 408, 429, 500, 502, 503]) {
        expect(isPermanentAuthDeniedStatus(status), isFalse);
      }
    });

    test('BackgroundAuthDenied exposes the HTTP status', () {
      const err = BackgroundAuthDenied(403);
      expect(err.statusCode, 403);
      expect(err.toString(), contains('403'));
    });
  });
}
