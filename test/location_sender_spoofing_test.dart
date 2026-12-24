// test/location_sender_spoofing_test.dart
//
// TRC-05: location sender identity must come from Ably's authenticated
// clientId, never from the payload's deviceId.

import 'package:flutter_test/flutter_test.dart';
import 'package:session_based_tracking_app/src/services/location_message_validator.dart';

const _self = '11111111-1111-4111-8111-111111111111';
const _peer = '22222222-2222-4222-8222-222222222222';
const _other = '33333333-3333-4333-8333-333333333333';

Map<String, dynamic> _payload({
  Object? deviceId = _peer,
  Object? lat = 12.9716,
  Object? lng = 77.5946,
  Object? heading = 90.0,
  Object? speed = 1.5,
}) => {
  'deviceId': deviceId,
  'lat': lat,
  'lng': lng,
  'heading': heading,
  'speed': speed,
};

void main() {
  group('TRC-05 location sender validation', () {
    test('accepts a normal participant update identified by clientId', () {
      final update = validateLocationUpdateMessage(
        authenticatedClientId: _peer,
        data: _payload(),
        selfDeviceId: _self,
        authorizedMemberIds: normalizeMemberIds([_peer]),
      );

      expect(update, isNotNull);
      expect(update!.senderId, _peer);
      expect(update.latitude, 12.9716);
      expect(update.longitude, 77.5946);
      expect(update.heading, 90.0);
      expect(update.speed, 1.5);
    });

    test('rejects missing/blank authenticated clientId even with valid payload deviceId', () {
      for (final clientId in [null, '', '   ']) {
        expect(
          validateLocationUpdateMessage(
            authenticatedClientId: clientId,
            data: _payload(deviceId: _peer),
            selfDeviceId: _self,
            authorizedMemberIds: normalizeMemberIds([_peer]),
          ),
          isNull,
          reason: 'payload deviceId must never authenticate a sender',
        );
      }
    });

    test('rejects payload deviceId that mismatches the authenticated sender', () {
      // Attacker publishes under their own clientId but claims the victim id.
      expect(
        validateLocationUpdateMessage(
          authenticatedClientId: _other,
          data: _payload(deviceId: _peer),
          selfDeviceId: _self,
          authorizedMemberIds: normalizeMemberIds([_peer, _other]),
        ),
        isNull,
      );
    });

    test('accepts payload without deviceId using clientId as identity', () {
      final update = validateLocationUpdateMessage(
        authenticatedClientId: _peer,
        data: _payload(deviceId: null),
        selfDeviceId: _self,
        authorizedMemberIds: normalizeMemberIds([_peer]),
      );
      expect(update, isNotNull);
      expect(update!.senderId, _peer);
    });

    test('rejects non-string payload deviceId', () {
      expect(
        validateLocationUpdateMessage(
          authenticatedClientId: _peer,
          data: _payload(deviceId: 42),
          selfDeviceId: _self,
          authorizedMemberIds: normalizeMemberIds([_peer]),
        ),
        isNull,
      );
    });

    test('rejects senders outside the authorized member set', () {
      // Pending/rejected/left members are excluded by the host.
      expect(
        validateLocationUpdateMessage(
          authenticatedClientId: _other,
          data: _payload(deviceId: _other),
          selfDeviceId: _self,
          authorizedMemberIds: normalizeMemberIds([_peer]),
        ),
        isNull,
      );
    });

    test('membership matching is case-insensitive', () {
      final update = validateLocationUpdateMessage(
        authenticatedClientId: _peer.toUpperCase(),
        data: _payload(deviceId: null),
        selfDeviceId: _self,
        authorizedMemberIds: normalizeMemberIds([_peer]),
      );
      expect(update, isNotNull);
    });

    test('ignores own echo', () {
      expect(
        validateLocationUpdateMessage(
          authenticatedClientId: _self,
          data: _payload(deviceId: _self),
          selfDeviceId: _self,
          authorizedMemberIds: normalizeMemberIds([_self, _peer]),
        ),
        isNull,
      );
    });

    test('rejects malformed payload structure and coordinates', () {
      final malformed = <Object?>[
        'not-a-map',
        null,
        <String, dynamic>{},
        _payload(lat: null),
        _payload(lng: '77.5'),
        _payload(lat: double.nan),
        _payload(lng: double.infinity),
        _payload(lat: 91),
        _payload(lat: -91),
        _payload(lng: 181),
        _payload(lng: -181),
        _payload(heading: 'north'),
        _payload(speed: true),
      ];
      for (final data in malformed) {
        expect(
          validateLocationUpdateMessage(
            authenticatedClientId: _peer,
            data: data,
            selfDeviceId: _self,
            authorizedMemberIds: normalizeMemberIds([_peer]),
          ),
          isNull,
          reason: 'expected rejection for $data',
        );
      }
    });

    test('optional heading/speed default to zero when absent', () {
      final update = validateLocationUpdateMessage(
        authenticatedClientId: _peer,
        data: {'deviceId': _peer, 'lat': 10.0, 'lng': 20.0},
        selfDeviceId: _self,
        authorizedMemberIds: normalizeMemberIds([_peer]),
      );
      expect(update, isNotNull);
      expect(update!.heading, 0.0);
      expect(update.speed, 0.0);
    });

    test('null authorizedMemberIds leaves transport-level Ably binding as proof', () {
      final update = validateLocationUpdateMessage(
        authenticatedClientId: _peer,
        data: _payload(),
        selfDeviceId: _self,
        authorizedMemberIds: null,
      );
      expect(update, isNotNull);
      expect(update!.senderId, _peer);
    });
  });
}
