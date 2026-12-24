import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:session_based_tracking_app/src/services/api_service.dart';

/// Captures the requests the client makes so the credential plumbing can be
/// asserted without a live backend.
class _Recorder {
  final List<http.Request> requests = [];

  MockClient get client => MockClient((request) async {
    requests.add(request);
    final path = request.url.path;

    if (path.endsWith('/session/create')) {
      return http.Response(
        jsonEncode({'sessionCode': 'ABC123', 'token': 'host-token'}),
        201,
      );
    }
    if (path.endsWith('/session/join')) {
      return http.Response(
        jsonEncode({
          'success': true,
          'session': {'code': 'ABC123', 'id': 1},
          'token': 'guest-token',
          'status': 'pending',
          'sessionStarted': true,
        }),
        200,
      );
    }
    if (path.endsWith('/session/approve') || path.endsWith('/session/start')) {
      return http.Response(jsonEncode({'success': true}), 200);
    }
    if (path.endsWith('/participants')) {
      return http.Response(
        jsonEncode({
          'success': true,
          'sessionStarted': true,
          'participants': [
            {'deviceId': 'd-1', 'name': 'Asha', 'status': 'pending'},
            {'deviceId': 'd-2', 'name': 'Ravi', 'status': 'approved'},
          ],
        }),
        200,
      );
    }
    if (path.endsWith('/session/end')) {
      return http.Response(jsonEncode({'success': true}), 200);
    }
    if (path.endsWith('/auth')) {
      return http.Response(
        jsonEncode({'success': true, 'token': 'ably-token'}),
        200,
      );
    }
    if (path.contains('/session/')) {
      return http.Response(
        jsonEncode({
          'session': {'code': 'ABC123'},
          'path': <dynamic>[],
        }),
        200,
      );
    }
    return http.Response(jsonEncode({'error': 'unexpected'}), 404);
  });

  http.Request requestTo(String suffix) =>
      requests.lastWhere((r) => r.url.path.endsWith(suffix));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Recorder recorder;
  late ApiService api;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    recorder = _Recorder();
    api = ApiService(client: recorder.client);
  });

  test('creating a session stores the host credential', () async {
    final data = await api.createSession(60);

    expect(data['token'], 'host-token');
    expect(await api.getSessionToken('ABC123'), 'host-token');
    // The credential must never be sent to another participant, only to the
    // backend that issued it.
    expect(recorder.requestTo('/session/create').headers.containsKey('x-session-token'), isFalse);
  });

  test('joining a session stores the guest credential', () async {
    final session = await api.joinSession('ABC123', 'device-1');

    expect(session.code, 'ABC123');
    expect(session.participantStatus, 'pending');
    expect(session.sessionStarted, isTrue);
    expect(await api.getSessionToken('ABC123'), 'guest-token');
  });

  test('host approval endpoints send the credential', () async {
    await api.joinSession('ABC123', 'device-1');
    recorder.requests.clear();

    expect(await api.approveParticipant('ABC123', 'd-1'), isTrue);
    final approveReq = recorder.requestTo('/session/approve');
    expect(approveReq.headers['x-session-token'], 'guest-token');
    expect(jsonDecode(approveReq.body)['approve'], isTrue);

    expect(await api.startSession('ABC123'), isTrue);
    expect(
      recorder.requestTo('/session/start').headers['x-session-token'],
      'guest-token',
    );

    final participants = await api.getParticipants('ABC123');
    expect(participants['sessionStarted'], isTrue);
    expect((participants['participants'] as List), hasLength(2));
    expect(
      recorder.requestTo('/ABC123/participants').headers['x-session-token'],
      'guest-token',
    );
  });

  test('ending a session sends the credential and then drops it', () async {
    await api.joinSession('ABC123', 'device-1');
    recorder.requests.clear();

    final ok = await api.endSession('ABC123', 'device-1');

    expect(ok, isTrue);
    expect(
      recorder.requestTo('/session/end').headers['x-session-token'],
      'guest-token',
    );
    expect(await api.getSessionToken('ABC123'), isNull);
  });

  test('ending a session without a credential does not hit the network',
      () async {
    final ok = await api.endSession('ABC123', 'device-1');

    expect(ok, isFalse);
    expect(recorder.requests, isEmpty);
  });

  test('Ably token and session details carry the credential', () async {
    await api.joinSession('ABC123', 'device-1');
    recorder.requests.clear();

    await api.getAblyToken('ABC123');
    expect(
      recorder.requestTo('/auth').headers['x-session-token'],
      'guest-token',
    );

    await api.getSessionDetails('ABC123');
    expect(
      recorder.requestTo('/ABC123').headers['x-session-token'],
      'guest-token',
    );
  });

  test('an unreachable backend returns an error instead of throwing', () async {
    final failing = ApiService(
      client: MockClient((_) async => throw Exception('offline')),
    );

    final data = await failing.createSession(60);
    expect(data['success'], isFalse);
  });
}
