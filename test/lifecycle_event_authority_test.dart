// test/lifecycle_event_authority_test.dart
//
// TRC-01: lifecycle events (`session_state`, `participant_status`) are
// published only by the backend. The Flutter client must have no API that
// publishes them on the lifecycle channel.

import 'package:flutter_test/flutter_test.dart';
import 'package:session_based_tracking_app/src/services/ably_service.dart';

void main() {
  test('AblyService exposes no lifecycle publish API', () {
    final service = AblyService();

    expect(
      () => (service as dynamic).publishSessionEnded(),
      throwsNoSuchMethodError,
      reason: 'clients must not publish session_state: ended',
    );
    expect(
      () => (service as dynamic).publishSessionStarted(),
      throwsNoSuchMethodError,
      reason: 'clients must not publish session_state: started',
    );
  });
}
