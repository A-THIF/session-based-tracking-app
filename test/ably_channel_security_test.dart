// test/ably_channel_security_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:session_based_tracking_app/src/services/ably_capabilities.dart';
import 'package:session_based_tracking_app/src/services/ably_channels.dart';
import 'package:session_based_tracking_app/src/services/ably_service.dart';

void main() {
  group('Ably channel separation', () {
    test('lifecycle and location channels are distinct', () {
      expect(lifecycleChannelName('AB12CD'), 'session_AB12CD');
      expect(locationChannelName('AB12CD'), 'session_AB12CD_location');
      expect(
        lifecycleChannelName('AB12CD'),
        isNot(locationChannelName('AB12CD')),
      );
    });

    test('pending/disconnected guests cannot resolve the location channel', () {
      // Pending and disconnected guests do not receive publish capability, so
      // the client refuses to subscribe to or publish on the location channel.
      expect(
        locationChannelForAccess('AB12CD', canPublish: false),
        isNull,
      );
    });

    test('approved guests and host can resolve the location channel', () {
      expect(
        locationChannelForAccess('AB12CD', canPublish: true),
        'session_AB12CD_location',
      );
    });

    test('pending-token AblyService cannot publish or subscribe to locations', () async {
      final service = AblyService();
      // Fresh service has no publish capability and no connection: both
      // location operations must be harmless no-ops rather than throwing or
      // emitting peer data.
      expect(service.hasPublishCapability, isFalse);
      expect(() => service.publishLocation('device-1', 12.9, 80.2), returnsNormally);
      expect(() => service.publishSpotlight(true), returnsNormally);
      await expectLater(service.getLocationStream().isEmpty, completion(isTrue));
    });
    test('restricted, missing or malformed location capabilities fail closed', () {
      // Host/approved token: explicit location channel capabilities.
      expect(
        locationPublishAuthorizedFromToken({
          'capabilities': ['subscribe', 'presence', 'publish', 'history'],
          'locationCapabilities': ['subscribe', 'publish', 'history'],
        }),
        isTrue,
      );
      // Pending/disconnected guest: lifecycle subscribe exists but location
      // capabilities are null -> must NOT publish locations.
      expect(
        locationPublishAuthorizedFromToken({
          'capabilities': ['subscribe', 'presence'],
          'locationCapabilities': null,
        }),
        isFalse,
      );
      // Restricted location channel (no publish).
      expect(
        locationPublishAuthorizedFromToken({
          'locationCapabilities': ['subscribe', 'history'],
        }),
        isFalse,
      );
      // Malformed or missing data fails closed.
      for (final malformed in <Map<String, dynamic>>[
        {},
        {'capabilities': ['subscribe', 'presence', 'publish']},
        {'locationCapabilities': 'publish'},
        {'locationCapabilities': ['subscribe', 42, 'publish']},
        {'locationCapabilities': []},
      ]) {
        expect(
          locationPublishAuthorizedFromToken(malformed),
          isFalse,
          reason: 'expected fail-closed for $malformed',
        );
      }
    });
  });
}
