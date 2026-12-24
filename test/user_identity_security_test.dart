// test/user_identity_security_test.dart
//
// TRC-03: identity registration issues a server token; updates must send it.

import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:session_based_tracking_app/src/services/user_service.dart';

const _uuid = '11111111-1111-4111-8111-111111111111';

http.Response _json(int status, Map<String, dynamic> body) =>
    http.Response(jsonEncode(body), status);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('first-time registration stores the issued identity token', () async {
    SharedPreferences.setMockInitialValues({'user_uuid': _uuid});
    var sawTokenHeader = false;

    final service = UserService(
      client: MockClient((request) async {
        if (request.headers.containsKey('x-identity-token')) {
          sawTokenHeader = true;
        }
        expect(request.method, 'POST');
        expect(request.url.path, '/user/identity');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['uuid'], _uuid);
        expect(body['username'], 'bravo.tiger');
        return _json(200, {
          'success': true,
          'user': {
            'id': _uuid,
            'username': 'bravo.tiger',
            'trace_id': 'TR-123-ABC',
          },
          'identityToken': 'issued-identity-token',
        });
      }),
    );

    final profile = await service.claimIdentity('bravo.tiger');
    expect(profile.uuid, _uuid);
    expect(profile.username, 'bravo.tiger');
    expect(sawTokenHeader, isFalse, reason: 'first registration has no token yet');

    // F-05: the identity token is stored in secure storage, not plaintext.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('identity_token'), isNull);
    const storage = FlutterSecureStorage();
    expect(await storage.read(key: 'identity_token'), 'issued-identity-token');
    expect(prefs.getString('user_uuid'), isNull);
    expect(prefs.getString('user_profile'), isNull);
  });

  test('username update sends the stored identity token', () async {
    SharedPreferences.setMockInitialValues({
      'user_uuid': _uuid,
      'identity_token': 'issued-identity-token',
    });
    String? sentHeader;

    final service = UserService(
      client: MockClient((request) async {
        sentHeader = request.headers['x-identity-token'];
        return _json(200, {
          'success': true,
          'user': {
            'id': _uuid,
            'username': 'renamed.user',
            'trace_id': 'TR-123-ABC',
          },
          'identityToken': 'issued-identity-token',
        });
      }),
    );

    final profile = await service.claimIdentity('renamed.user');
    expect(sentHeader, 'issued-identity-token');
    expect(profile.username, 'renamed.user');
  });

  test('ownership rejection keeps local profile unchanged', () async {
    SharedPreferences.setMockInitialValues({
      'user_uuid': _uuid,
      'identity_token': 'wrong-token',
      'user_profile': jsonEncode({
        'uuid': _uuid,
        'username': 'original',
        'trace_id': 'TR-123-ABC',
      }),
    });

    final service = UserService(
      client: MockClient((request) async {
        return _json(403, {
          'success': false,
          'error': 'Identity could not be verified',
        });
      }),
    );

    await expectLater(
      service.claimIdentity('attacker.name'),
      throwsA(
        predicate((e) => e.toString().contains('CLAIM_FAILED')),
      ),
    );
    final stored = await service.getUserProfile();
    expect(stored?.username, 'original');
  });

  test('username conflict surfaces as USERNAME_TAKEN', () async {
    SharedPreferences.setMockInitialValues({'user_uuid': _uuid});
    final service = UserService(
      client: MockClient((request) async {
        return _json(409, {'success': false, 'error': 'Username taken'});
      }),
    );

    await expectLater(
      service.claimIdentity('taken.name'),
      throwsA(
        predicate((e) => e.toString().contains('USERNAME_TAKEN')),
      ),
    );
  });
}
