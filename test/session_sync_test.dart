import 'dart:async';
import 'dart:convert';

import 'package:ably_flutter/ably_flutter.dart' as ably;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:session_based_tracking_app/src/models/session_model.dart';
import 'package:session_based_tracking_app/src/providers/session_provider.dart';
import 'package:session_based_tracking_app/src/services/ably_service.dart';
import 'package:session_based_tracking_app/src/services/api_service.dart';
import 'package:session_based_tracking_app/src/services/background_tracking.dart';
import 'package:session_based_tracking_app/src/services/notification_service.dart';

class _SyncFakeApi extends ApiService {
  String deviceId = 'guest-1';
  String joinStatus = 'pending';
  bool joinSessionStarted = false;
  int joinCalls = 0;
  int statusCalls = 0;
  String? resyncStatus;
  bool? resyncSessionStarted;
  Completer<void>? statusGate;
  int reconnectCalls = 0;
  Completer<void>? reconnectGate;
  Map<String, dynamic> reconnectResponse = {
    'success': true,
    'status': 'approved',
    'sessionStarted': false,
  };
  int startStatusCode = 200;
  String? startError;

  @override
  Future<String> getDeviceId() async => deviceId;

  @override
  Future<Session> joinSession(String code, String deviceId) async {
    joinCalls++;
    return Session(
      code: code.toUpperCase(),
      participantStatus: joinStatus,
      sessionStarted: joinSessionStarted,
    );
  }

  @override
  Future<Map<String, dynamic>> getSessionStatus(
    String code,
    String deviceId,
  ) async {
    statusCalls++;
    final gate = statusGate;
    if (gate != null) await gate.future;
    return {
      'success': true,
      'status': resyncStatus ?? joinStatus,
      'sessionStarted': resyncSessionStarted ?? joinSessionStarted,
    };
  }

  @override
  Future<Map<String, dynamic>> reconnectSession(
    String code,
    String deviceId,
  ) async {
    reconnectCalls++;
    final gate = reconnectGate;
    if (gate != null) await gate.future;
    return Map<String, dynamic>.from(reconnectResponse);
  }

  @override
  Future<({bool ok, int? statusCode, String? error, bool notified})>
      startSessionDetailed(String code) async {
    if (startStatusCode == 200) {
      return (ok: true, statusCode: 200, error: null, notified: true);
    }
    return (
      ok: false,
      statusCode: startStatusCode,
      error: startError,
      notified: false,
    );
  }
}

class _SyncFakeAbly extends AblyService {
  final StreamController<ably.Message> messages =
      StreamController<ably.Message>.broadcast();
  bool _initialized = false;
  bool _canPublish = false;
  bool failInit = false;
  Object initError = const ApiException(
    'Participant access not authorized',
    statusCode: 403,
  );
  int upgradeCalls = 0;
  bool upgradeSucceeds = true;
  String? lastInitCode;

  @override
  bool get isInitialized => _initialized;

  @override
  bool get hasPublishCapability => _canPublish;

  @override
  Future<void> initAbly(String sessionCode, String deviceId) async {
    lastInitCode = sessionCode;
    if (failInit) throw initError;
    _initialized = true;
  }

  @override
  Future<void> enterPresence(String deviceName) async {}

  @override
  Future<List<ably.PresenceMessage>> getPresentMembers() async => const [];

  @override
  StreamSubscription<ably.PresenceMessage>? subscribeToPresence(
    Function(ably.PresenceMessage) callback,
  ) =>
      null;

  @override
  Stream<ably.Message> subscribeToChannelMessages() => messages.stream;

  @override
  Future<bool> upgradeToken(String sessionCode) async {
    upgradeCalls++;
    if (!upgradeSucceeds) {
      throw const ApiException('Upgrade denied', statusCode: 403);
    }
    _canPublish = true;
    return true;
  }

  void setPublishCapability(bool value) => _canPublish = value;

  int disposeCalls = 0;

  @override
  void dispose() {
    disposeCalls++;
    _initialized = false;
    _canPublish = false;
  }

  void emitMessage(String name, Map<String, dynamic> data) {
    messages.add(ably.Message(name: name, data: data));
  }
}

Future<void> _pumpEvents() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'user_profile': jsonEncode({
        'uuid': 'guest-1',
        'username': 'Tester',
        'trace_id': 'TRACE-1',
      }),
    });
  });

  group('Guest Ably sync, capability upgrade, and start transitions', () {
    test('auth failure during join sets error instead of waiting', () async {
      final api = _SyncFakeApi();
      final ablyService = _SyncFakeAbly()..failInit = true;
      final container = ProviderContainer(
        overrides: [
          ablyServiceProvider.overrideWithValue(ablyService),
          sessionProvider.overrideWith((ref) => SessionNotifier(api, ref)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sessionProvider.notifier).joinSession('abc123');
      final state = container.read(sessionProvider);

      expect(state.status, SessionStatus.error);
      expect(state.errorMessage, 'Participant access not authorized');
      expect(ablyService.lastInitCode, 'ABC123');
    });

    test('approval upgrades token then host start transitions guest to tracking',
        () async {
      final api = _SyncFakeApi();
      final ablyService = _SyncFakeAbly();
      final container = ProviderContainer(
        overrides: [
          ablyServiceProvider.overrideWithValue(ablyService),
          sessionProvider.overrideWith((ref) => SessionNotifier(api, ref)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sessionProvider.notifier).joinSession('abc123');
      expect(container.read(sessionProvider).status, SessionStatus.waiting);
      expect(ablyService.hasPublishCapability, isFalse);

      // Host approves guest (case-insensitive deviceId match).
      ablyService.emitMessage('participant_status', {
        'deviceId': 'GUEST-1',
        'name': 'Tester',
        'status': 'approved',
      });
      await _pumpEvents();

      expect(container.read(sessionProvider).participantStatus, 'approved');
      expect(ablyService.upgradeCalls, 1);
      expect(ablyService.hasPublishCapability, isTrue);
      expect(container.read(sessionProvider).status, SessionStatus.waiting);

      // Host starts tracking.
      ablyService.emitMessage('session_state', {'state': 'started'});
      await _pumpEvents();

      expect(container.read(sessionProvider).sessionStarted, isTrue);
      expect(container.read(sessionProvider).status, SessionStatus.tracking);
    });

    test('start before approval waits for approval and token upgrade', () async {
      final api = _SyncFakeApi();
      final ablyService = _SyncFakeAbly();
      final container = ProviderContainer(
        overrides: [
          ablyServiceProvider.overrideWithValue(ablyService),
          sessionProvider.overrideWith((ref) => SessionNotifier(api, ref)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sessionProvider.notifier).joinSession('ABC123');

      ablyService.emitMessage('session_state', {'state': 'started'});
      await _pumpEvents();
      expect(container.read(sessionProvider).sessionStarted, isTrue);
      expect(container.read(sessionProvider).status, SessionStatus.waiting);

      ablyService.emitMessage('participant_status', {
        'deviceId': 'guest-1',
        'name': 'Tester',
        'status': 'approved',
      });
      await _pumpEvents();

      expect(ablyService.upgradeCalls, 1);
      expect(ablyService.hasPublishCapability, isTrue);
      expect(container.read(sessionProvider).status, SessionStatus.tracking);
    });

    test('join resync recovers approval and start missed while Ably attached',
        () async {
      final api = _SyncFakeApi()
        ..joinStatus = 'pending'
        ..resyncStatus = 'approved'
        ..resyncSessionStarted = true;
      final ablyService = _SyncFakeAbly();
      final container = ProviderContainer(
        overrides: [
          ablyServiceProvider.overrideWithValue(ablyService),
          sessionProvider.overrideWith((ref) => SessionNotifier(api, ref)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sessionProvider.notifier).joinSession('abc123');
      await _pumpEvents();
      await _pumpEvents();

      final state = container.read(sessionProvider);
      // Exactly one join request plus one read-only status sync.
      expect(api.joinCalls, 1);
      expect(api.statusCalls, 1);
      expect(state.participantStatus, 'approved');
      expect(state.sessionStarted, isTrue);
      expect(ablyService.upgradeCalls, 1);
      expect(ablyService.hasPublishCapability, isTrue);
      expect(state.status, SessionStatus.tracking);
    });

    test('join performs exactly one join request and one read-only status read',
        () async {
      final api = _SyncFakeApi();
      final ablyService = _SyncFakeAbly();
      final container = ProviderContainer(
        overrides: [
          ablyServiceProvider.overrideWithValue(ablyService),
          sessionProvider.overrideWith((ref) => SessionNotifier(api, ref)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sessionProvider.notifier).joinSession('abc123');

      expect(api.joinCalls, 1);
      expect(api.statusCalls, 1);
    });

    test('reconnect success uses reconnect endpoint without extra join', () async {
      final api = _SyncFakeApi()
        ..reconnectResponse = {
          'success': true,
          'status': 'approved',
          'sessionStarted': true,
        };
      final ablyService = _SyncFakeAbly();
      final container = ProviderContainer(
        overrides: [
          ablyServiceProvider.overrideWithValue(ablyService),
          sessionProvider.overrideWith((ref) => SessionNotifier(api, ref)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sessionProvider.notifier).joinSession('ABC123');
      final reconnected =
          await container.read(sessionProvider.notifier).reconnectSession();

      expect(reconnected, isTrue);
      expect(api.reconnectCalls, 1);
      expect(api.joinCalls, 1, reason: 'only the initial join should happen');
      expect(api.statusCalls, 2);
    });

    test('stale pending status read cannot overwrite a newer approved event',
        () async {
      final api = _SyncFakeApi()
        ..joinStatus = 'pending'
        ..resyncStatus = 'pending';
      final releaseStatus = Completer<void>();
      api.statusGate = releaseStatus;
      final ablyService = _SyncFakeAbly();
      final container = ProviderContainer(
        overrides: [
          ablyServiceProvider.overrideWithValue(ablyService),
          sessionProvider.overrideWith((ref) => SessionNotifier(api, ref)),
        ],
      );
      addTearDown(container.dispose);

      final joinFuture =
          container.read(sessionProvider.notifier).joinSession('abc123');

      // Wait until the status read is in flight.
      for (var i = 0; i < 50 && api.statusCalls == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(api.statusCalls, 1);

      // Approval arrives over Ably while the HTTP status read is still pending.
      ablyService.emitMessage('participant_status', {
        'deviceId': 'guest-1',
        'name': 'Tester',
        'status': 'approved',
      });
      await _pumpEvents();
      expect(container.read(sessionProvider).participantStatus, 'approved');

      // Now the stale HTTP response (still pending) resolves.
      releaseStatus.complete();
      await joinFuture;
      await _pumpEvents();

      final state = container.read(sessionProvider);
      expect(state.participantStatus, 'approved');
      expect(ablyService.hasPublishCapability, isTrue);
    });

    test('stale reconnect pending response cannot overwrite approved', () async {
      final api = _SyncFakeApi();
      final ablyService = _SyncFakeAbly();
      final container = ProviderContainer(
        overrides: [
          ablyServiceProvider.overrideWithValue(ablyService),
          sessionProvider.overrideWith((ref) => SessionNotifier(api, ref)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sessionProvider.notifier).joinSession('ABC123');
      ablyService.emitMessage('participant_status', {
        'deviceId': 'guest-1',
        'name': 'Tester',
        'status': 'approved',
      });
      await _pumpEvents();
      ablyService.emitMessage('session_state', {'state': 'started'});
      await _pumpEvents();
      expect(container.read(sessionProvider).status, SessionStatus.tracking);

      // Disconnect and make token upgrade fail so a newer approved event while
      // reconnecting does not immediately move out of `disconnected`.
      ablyService.setPublishCapability(false);
      ablyService.upgradeSucceeds = false;
      ablyService.onConnectionStateChanged?.call(
        ably.ConnectionState.disconnected,
      );
      await _pumpEvents();
      expect(container.read(sessionProvider).status, SessionStatus.disconnected);

      final releaseReconnect = Completer<void>();
      api.reconnectGate = releaseReconnect;
      api.reconnectResponse = {
        'success': true,
        'status': 'pending',
        'sessionStarted': false,
      };

      ablyService.onConnectionStateChanged?.call(ably.ConnectionState.connected);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(api.reconnectCalls, 1);

      // A newer realtime approval arrives before the stale HTTP response.
      ablyService.emitMessage('participant_status', {
        'deviceId': 'guest-1',
        'name': 'Tester',
        'status': 'approved',
      });
      await _pumpEvents();
      expect(container.read(sessionProvider).participantStatus, 'approved');

      releaseReconnect.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final state = container.read(sessionProvider);
      expect(state.participantStatus, 'approved');
      expect(state.sessionStarted, isTrue);
    });

    test('server-driven rejection still overrides approved state', () async {
      final api = _SyncFakeApi();
      final ablyService = _SyncFakeAbly();
      final container = ProviderContainer(
        overrides: [
          ablyServiceProvider.overrideWithValue(ablyService),
          sessionProvider.overrideWith((ref) => SessionNotifier(api, ref)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sessionProvider.notifier).joinSession('ABC123');
      ablyService.emitMessage('participant_status', {
        'deviceId': 'guest-1',
        'name': 'Tester',
        'status': 'approved',
      });
      await _pumpEvents();
      expect(container.read(sessionProvider).participantStatus, 'approved');

      ablyService.emitMessage('participant_status', {
        'deviceId': 'guest-1',
        'name': 'Tester',
        'status': 'rejected',
      });
      await _pumpEvents();
      expect(container.read(sessionProvider).participantStatus, 'rejected');
    });

    test('temporary disconnect restores approved identity and publish rights',
        () async {
      final api = _SyncFakeApi();
      final ablyService = _SyncFakeAbly();
      final container = ProviderContainer(
        overrides: [
          ablyServiceProvider.overrideWithValue(ablyService),
          sessionProvider.overrideWith((ref) => SessionNotifier(api, ref)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sessionProvider.notifier).joinSession('ABC123');
      ablyService.emitMessage('participant_status', {
        'deviceId': 'guest-1',
        'name': 'Tester',
        'status': 'approved',
      });
      await _pumpEvents();
      ablyService.emitMessage('session_state', {'state': 'started'});
      await _pumpEvents();
      expect(container.read(sessionProvider).status, SessionStatus.tracking);

      // Simulate an outage: token renewal came back restricted because the
      // presence webhook marked this guest disconnected server-side.
      ablyService.setPublishCapability(false);
      ablyService.onConnectionStateChanged?.call(
        ably.ConnectionState.disconnected,
      );
      await _pumpEvents();
      expect(container.read(sessionProvider).status, SessionStatus.disconnected);

      api.reconnectResponse = {
        'success': true,
        'status': 'approved',
        'sessionStarted': true,
      };
      ablyService.onConnectionStateChanged?.call(ably.ConnectionState.connected);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final state = container.read(sessionProvider);
      expect(api.reconnectCalls, 1);
      expect(state.participantStatus, 'approved');
      expect(state.sessionStarted, isTrue);
      expect(ablyService.hasPublishCapability, isTrue);
      expect(state.status, SessionStatus.tracking);
    });

    test('reconnect to a purged session terminates instead of tracking',
        () async {
      final api = _SyncFakeApi();
      final ablyService = _SyncFakeAbly();
      final container = ProviderContainer(
        overrides: [
          ablyServiceProvider.overrideWithValue(ablyService),
          sessionProvider.overrideWith((ref) => SessionNotifier(api, ref)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sessionProvider.notifier).joinSession('ABC123');
      ablyService.onConnectionStateChanged?.call(
        ably.ConnectionState.disconnected,
      );
      await _pumpEvents();

      api.reconnectResponse = {
        'success': false,
        'statusCode': 410,
        'error': 'Session is no longer active',
      };
      ablyService.onConnectionStateChanged?.call(ably.ConnectionState.connected);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(container.read(sessionProvider).status, SessionStatus.terminated);
    });
  });

  group('F-02 revocation stops publishing immediately', () {
    test('guest rejected while tracking stops background GPS and Ably', () async {
      final api = _SyncFakeApi();
      final ablyService = _SyncFakeAbly();
      final backgroundCommands = <String>[];
      final background = BackgroundTracking(
        send: (method, [args]) => backgroundCommands.add(method),
      );
      final container = ProviderContainer(
        overrides: [
          ablyServiceProvider.overrideWithValue(ablyService),
          backgroundTrackingProvider.overrideWithValue(background),
          sessionProvider.overrideWith((ref) => SessionNotifier(api, ref)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sessionProvider.notifier).joinSession('ABC123');
      ablyService.emitMessage('participant_status', {
        'deviceId': 'guest-1',
        'name': 'Tester',
        'status': 'approved',
      });
      ablyService.emitMessage('session_state', {'state': 'started'});
      await _pumpEvents();
      expect(container.read(sessionProvider).status, SessionStatus.tracking);

      ablyService.emitMessage('participant_status', {
        'deviceId': 'guest-1',
        'name': 'Tester',
        'status': 'rejected',
      });
      await _pumpEvents();

      final state = container.read(sessionProvider);
      expect(state.participantStatus, 'rejected');
      expect(state.status, SessionStatus.terminated);
      expect(backgroundCommands, contains('stopService'));
      expect(ablyService.disposeCalls, greaterThan(0));
    });

    test('rejection addressed to another device does not stop this guest',
        () async {
      final api = _SyncFakeApi();
      final ablyService = _SyncFakeAbly();
      final backgroundCommands = <String>[];
      final background = BackgroundTracking(
        send: (method, [args]) => backgroundCommands.add(method),
      );
      final container = ProviderContainer(
        overrides: [
          ablyServiceProvider.overrideWithValue(ablyService),
          backgroundTrackingProvider.overrideWithValue(background),
          sessionProvider.overrideWith((ref) => SessionNotifier(api, ref)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sessionProvider.notifier).joinSession('ABC123');
      ablyService.emitMessage('participant_status', {
        'deviceId': 'guest-1',
        'name': 'Tester',
        'status': 'approved',
      });
      ablyService.emitMessage('session_state', {'state': 'started'});
      await _pumpEvents();
      expect(container.read(sessionProvider).status, SessionStatus.tracking);

      ablyService.emitMessage('participant_status', {
        'deviceId': 'someone-else',
        'name': 'Other',
        'status': 'rejected',
      });
      await _pumpEvents();

      expect(container.read(sessionProvider).status, SessionStatus.tracking);
      expect(backgroundCommands, isEmpty);
      expect(ablyService.disposeCalls, 0);
    });
  });

  group('ApiService error preservation & background token forwarding', () {
    test('getAblyToken preserves HTTP 403 and backend message', () async {
      final api = ApiService(
        client: MockClient((_) async => http.Response(
              jsonEncode({
                'success': false,
                'message': 'Participant access not authorized',
              }),
              403,
            )),
      );

      await expectLater(
        () => api.getAblyToken('ABC123'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 403)
              .having((e) => e.message, 'message',
                  'Participant access not authorized'),
        ),
      );
    });

    test('startSessionDetailed preserves HTTP status and error message',
        () async {
      SharedPreferences.setMockInitialValues({
        'session_token_ABC123': 'host-token',
      });
      final api = ApiService(
        client: MockClient((_) async => http.Response(
              jsonEncode({'error': 'Session is no longer active'}),
              410,
            )),
      );

      final result = await api.startSessionDetailed('ABC123');
      expect(result.ok, isFalse);
      expect(result.statusCode, 410);
      expect(result.error, 'Session is no longer active');
    });

    test('joinSession preserves HTTP status and backend message', () async {
    SharedPreferences.setMockInitialValues({});
    final api = ApiService(
      client: MockClient((_) async => http.Response(
            jsonEncode({
              'success': false,
              'message': 'This device has already joined this session',
            }),
            403,
          )),
    );

    await expectLater(
      () => api.joinSession('ABC123', 'device-1'),
      throwsA(
        isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', 403)
            .having((e) => e.message, 'message',
                'This device has already joined this session'),
      ),
    );
  });

    test('getSessionStatus uses a read-only GET with the session credential',
        () async {
      SharedPreferences.setMockInitialValues({
        'session_token_ABC123': 'guest-token',
      });
      late http.Request captured;
      final api = ApiService(
        client: MockClient((request) async {
          captured = request;
          return http.Response(
            jsonEncode({
              'success': true,
              'status': 'pending',
              'sessionStarted': false,
            }),
            200,
          );
        }),
      );

      final data = await api.getSessionStatus('ABC123', 'device-1');

      expect(captured.method, 'GET');
      expect(captured.url.path, '/session/status');
      expect(captured.headers['x-session-token'], 'guest-token');
      expect(captured.url.queryParameters['code'], 'ABC123');
      expect(captured.url.queryParameters['deviceId'], 'device-1');
      expect(data['success'], isTrue);
      expect(data['status'], 'pending');
    });

    test('BackgroundTracking forwards sessionToken to isolate', () async {
      Map<String, dynamic>? captured;
      final tracking = BackgroundTracking(
        send: (method, [args]) {
          if (method == 'startTracking') captured = args;
        },
      );

      await tracking.start(
        sessionCode: 'ABC123',
        deviceId: 'device-1',
        backendUrl: 'https://example.test',
        sessionToken: 'secret-token',
      );

      expect(captured?['sessionToken'], 'secret-token');
    });
  });

  group('Role-specific guest status notifications', () {
    Future<void> showForStatus(WidgetTester tester, String status) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => NotificationService()
                    .showGuestStatusNotification(context: context, status: status),
                child: const Text('Trigger'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Trigger'));
      await tester.pump();
    }

    testWidgets('rejected shows Request Denied', (tester) async {
      await showForStatus(tester, 'rejected');
      expect(find.text('Request Denied'), findsOneWidget);
    });

    testWidgets('approved shows Approved!', (tester) async {
      await showForStatus(tester, 'approved');
      expect(find.text('Approved!'), findsOneWidget);
      expect(find.text('Request Denied'), findsNothing);
    });

    testWidgets('disconnected shows Disconnected, not Request Denied',
        (tester) async {
      await showForStatus(tester, 'disconnected');
      expect(find.text('Disconnected'), findsOneWidget);
      expect(find.text('Request Denied'), findsNothing);
    });

    testWidgets('left shows Left Session, not Request Denied', (tester) async {
      await showForStatus(tester, 'left');
      expect(find.text('Left Session'), findsOneWidget);
      expect(find.text('Request Denied'), findsNothing);
    });

    testWidgets('pending and none show no rejection toast', (tester) async {
      await showForStatus(tester, 'pending');
      expect(find.text('Request Denied'), findsNothing);
      await showForStatus(tester, 'none');
      expect(find.text('Request Denied'), findsNothing);
    });
  });
}
