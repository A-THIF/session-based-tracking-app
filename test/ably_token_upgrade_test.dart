// test/ably_token_upgrade_test.dart
//
// Unit tests for `buildAblyTokenDetails` metadata mapping and `AblyService`'s
// Dart-side `authCallback` bootstrap-then-refresh flow.
//
// NOTE: These tests do NOT execute the Android native Ably SDK
// (`io.ably:ably-android:1.6.0`) or platform method channels; `authorize()`
// invocation and proactive SDK renewal on Android still require verification
// on a physical Android device.

import 'dart:async';
import 'dart:convert';

import 'package:ably_flutter/ably_flutter.dart' as ably;
import 'package:flutter_test/flutter_test.dart';
import 'package:session_based_tracking_app/src/services/ably_service.dart';
import 'package:session_based_tracking_app/src/services/ably_token_details.dart';
import 'package:session_based_tracking_app/src/services/api_service.dart';

class _QueuedTokenApi extends ApiService {
  final List<Future<Map<String, dynamic>> Function(String code)> handlers = [];
  final List<String> requestedCodes = [];

  void enqueue(Map<String, dynamic> response) {
    handlers.add((_) async => response);
  }

  void enqueueHandler(Future<Map<String, dynamic>> Function(String code) fn) {
    handlers.add(fn);
  }

  @override
  Future<Map<String, dynamic>> getAblyToken(String code) {
    requestedCodes.add(code);
    if (handlers.isEmpty) {
      throw StateError('No queued token response for $code');
    }
    return handlers.removeAt(0)(code);
  }
}

void main() {
  const bootstrapIssued = 1766266800000;
  const bootstrapExpires = 1766270400000;
  const refreshedIssued = 1766270300000;
  const refreshedExpires = 1766273900000;

  Map<String, dynamic> pendingTokenMap() => {
        'success': true,
        'token': 'app.bootstrap-token',
        'expires': bootstrapExpires,
        'issued': bootstrapIssued,
        'capability': jsonEncode({
          'session_AB12CD': ['subscribe', 'presence'],
        }),
        'clientId': 'guest-1',
        'capabilities': ['subscribe', 'presence'],
        'locationCapabilities': null,
      };

  Map<String, dynamic> approvedTokenMap({
    String token = 'app.upgraded-token',
    int issued = refreshedIssued,
    int expires = refreshedExpires,
  }) =>
      {
        'success': true,
        'token': token,
        'expires': expires,
        'issued': issued,
        'capability': jsonEncode({
          'session_AB12CD': ['subscribe', 'presence', 'publish', 'history'],
          'session_AB12CD_location': ['subscribe', 'publish', 'history'],
        }),
        'clientId': 'guest-1',
        'capabilities': ['subscribe', 'presence', 'publish', 'history'],
        'locationCapabilities': ['subscribe', 'publish', 'history'],
      };

  group('buildAblyTokenDetails', () {
    test('preserves token, epoch-ms timestamps, capability JSON, and clientId',
        () {
      final details = buildAblyTokenDetails(pendingTokenMap());

      expect(details.token, 'app.bootstrap-token');
      expect(details.expires, bootstrapExpires);
      expect(details.issued, bootstrapIssued);
      expect(
        details.capability,
        jsonEncode({
          'session_AB12CD': ['subscribe', 'presence'],
        }),
      );
      expect(details.clientId, 'guest-1');
    });

    test('omits invalid/zero timestamps and encodes map capabilities', () {
      final details = buildAblyTokenDetails({
        'token': 'app.token',
        'expires': 0,
        'issued': -10,
        'capability': {
          'session_AB12CD': ['subscribe'],
        },
        'clientId': '',
      });

      expect(details.token, 'app.token');
      expect(details.expires, isNull);
      expect(details.issued, isNull);
      expect(details.capability, jsonEncode({'session_AB12CD': ['subscribe']}));
      expect(details.clientId, isNull);
    });

    test('throws when token string is missing or empty', () {
      expect(() => buildAblyTokenDetails({}), throwsException);
      expect(() => buildAblyTokenDetails({'token': ''}), throwsException);
      expect(() => buildAblyTokenDetails({'token': null}), throwsException);
    });
  });

  group('AblyService authCallback bootstrap and refresh flow', () {
    test('returns bootstrap token once, then fetches fresh token with metadata',
        () async {
      final api = _QueuedTokenApi()..enqueue(approvedTokenMap());
      final service = AblyService(apiService: api);
      service.setBootstrapPublishCapability(false);

      final callback = service.createAuthCallback('AB12CD', pendingTokenMap());

      // First invocation returns the already-fetched bootstrap TokenDetails
      // without issuing an extra HTTP request.
      final first = await callback(ably.TokenParams()) as ably.TokenDetails;
      expect(api.requestedCodes, isEmpty);
      expect(first.token, 'app.bootstrap-token');
      expect(first.expires, bootstrapExpires);
      expect(first.issued, bootstrapIssued);
      expect(first.clientId, 'guest-1');
      expect(service.hasPublishCapability, isFalse);

      // Second invocation fetches a fresh token and upgrades publish rights.
      final second = await callback(ably.TokenParams()) as ably.TokenDetails;
      expect(api.requestedCodes, ['AB12CD']);
      expect(second.token, 'app.upgraded-token');
      expect(second.expires, refreshedExpires);
      expect(second.issued, refreshedIssued);
      expect(second.clientId, 'guest-1');
      expect(
        second.capability,
        jsonEncode({
          'session_AB12CD': ['subscribe', 'presence', 'publish', 'history'],
          'session_AB12CD_location': ['subscribe', 'publish', 'history'],
        }),
      );
      expect(service.hasPublishCapability, isTrue);
    });

    test('subsequent renewal revokes publish capability when backend restricts it',
        () async {
      final api = _QueuedTokenApi()
        ..enqueue(approvedTokenMap())
        ..enqueue(pendingTokenMap());
      final service = AblyService(apiService: api);

      final callback = service.createAuthCallback('AB12CD', pendingTokenMap());
      await callback(ably.TokenParams());
      await callback(ably.TokenParams());
      expect(service.hasPublishCapability, isTrue);

      final renewed = await callback(ably.TokenParams()) as ably.TokenDetails;
      expect(api.requestedCodes, ['AB12CD', 'AB12CD']);
      expect(renewed.token, 'app.bootstrap-token');
      expect(renewed.expires, bootstrapExpires);
      expect(service.hasPublishCapability, isFalse);
    });

    test('failed or empty refresh throws and preserves fail-closed capability',
        () async {
      final api = _QueuedTokenApi()
        ..enqueue({'success': true, 'token': null, 'locationCapabilities': ['subscribe', 'publish']})
        ..enqueueHandler((_) async => throw const ApiException('Forbidden', statusCode: 403));
      final service = AblyService(apiService: api);
      service.setBootstrapPublishCapability(false);

      final callback = service.createAuthCallback('AB12CD', pendingTokenMap());
      await callback(ably.TokenParams());

      await expectLater(() => callback(ably.TokenParams()), throwsException);
      expect(service.hasPublishCapability, isFalse);

      await expectLater(
        () => callback(ably.TokenParams()),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 403)),
      );
      expect(service.hasPublishCapability, isFalse);
    });

    test('concurrent calls only consume the bootstrap token once', () async {
      final releaseRefresh = Completer<Map<String, dynamic>>();
      final api = _QueuedTokenApi()
        ..enqueueHandler((_) => releaseRefresh.future);
      final service = AblyService(apiService: api);

      final callback = service.createAuthCallback('AB12CD', pendingTokenMap());
      final f1 = callback(ably.TokenParams());
      final f2 = callback(ably.TokenParams());

      final first = await f1 as ably.TokenDetails;
      expect(first.token, 'app.bootstrap-token');
      expect(api.requestedCodes, ['AB12CD']);

      releaseRefresh.complete(approvedTokenMap(token: 'app.concurrent-fresh'));
      final second = await f2 as ably.TokenDetails;
      expect(second.token, 'app.concurrent-fresh');
      expect(service.hasPublishCapability, isTrue);
    });
  });
}
