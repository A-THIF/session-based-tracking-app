// test/secure_store_test.dart
//
// F-05: credentials must be stored in Keystore-backed secure storage, legacy
// plaintext values must migrate and be removed, and the Android manifest must
// disable backups.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:session_based_tracking_app/src/services/api_service.dart';
import 'package:session_based_tracking_app/src/services/secure_store.dart';
import 'package:session_based_tracking_app/src/services/user_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('F-05 SecureStore', () {
    test('write and read use secure storage, never SharedPreferences', () async {
      final store = SecureStore();
      await store.write('session_token_ABC123', 'secret-token');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('session_token_ABC123'), isNull);
      expect(await store.read('session_token_ABC123'), 'secret-token');

      const storage = FlutterSecureStorage();
      expect(
        await storage.read(key: 'session_token_ABC123'),
        'secret-token',
      );
    });

    test('legacy plaintext values migrate to secure storage and are removed',
        () async {
      SharedPreferences.setMockInitialValues({
        'session_token_ABC123': 'legacy-token',
        'user_uuid': 'legacy-uuid',
        'identity_token': 'legacy-identity',
      });

      final store = SecureStore();
      expect(await store.read('session_token_ABC123'), 'legacy-token');
      expect(await store.read('user_uuid'), 'legacy-uuid');
      expect(await store.read('identity_token'), 'legacy-identity');

      final prefs = await SharedPreferences.getInstance();
      const storage = FlutterSecureStorage();
      for (final key in ['session_token_ABC123', 'user_uuid', 'identity_token']) {
        expect(prefs.getString(key), isNull, reason: '$key plaintext remains');
        expect(await storage.read(key: key), isNotNull,
            reason: '$key was not migrated');
      }
    });

    test('delete removes both secure and legacy copies', () async {
      SharedPreferences.setMockInitialValues({'user_uuid': 'legacy-uuid'});
      final store = SecureStore();
      await store.write('extra', 'value');

      await store.delete('user_uuid');
      await store.delete('extra');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('user_uuid'), isNull);
      const storage = FlutterSecureStorage();
      expect(await storage.read(key: 'user_uuid'), isNull);
      expect(await storage.read(key: 'extra'), isNull);
      expect(await store.read('user_uuid'), isNull);
    });

    test('missing keys return null and empty legacy values are cleaned up',
        () async {
      SharedPreferences.setMockInitialValues({'empty_key': ''});
      final store = SecureStore();
      expect(await store.read('empty_key'), isNull);
      expect(await store.read('never_written'), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('empty_key'), isFalse);
    });
  });

  group('F-05 credentials in ApiService and UserService', () {
    test('session token is written to secure storage and cleared on end',
        () async {
      final api = ApiService(
        client: MockClient((request) async {
          if (request.url.path.endsWith('/session/create')) {
            return http.Response(
              jsonEncode({'sessionCode': 'ABC123', 'token': 'host-token'}),
              201,
            );
          }
          return http.Response(jsonEncode({'success': true}), 200);
        }),
      );

      await api.createSession(60);
      final prefs = await SharedPreferences.getInstance();
      const storage = FlutterSecureStorage();
      expect(prefs.getString('session_token_ABC123'), isNull);
      expect(
        await storage.read(key: 'session_token_ABC123'),
        'host-token',
      );

      await api.clearSessionToken('ABC123');
      expect(await storage.read(key: 'session_token_ABC123'), isNull);
      expect(await api.getSessionToken('ABC123'), isNull);
    });

    test('identity token, UUID and profile are only in secure storage',
        () async {
      const uuid = '11111111-1111-4111-8111-111111111111';
      final service = UserService(
        client: MockClient((request) async => http.Response(
              jsonEncode({
                'success': true,
                'user': {
                  'id': uuid,
                  'username': 'bravo.tiger',
                  'trace_id': 'TR-123-ABC',
                },
                'identityToken': 'issued-identity-token',
              }),
              200,
            )),
      );

      await service.claimIdentity('bravo.tiger');

      final prefs = await SharedPreferences.getInstance();
      const storage = FlutterSecureStorage();
      for (final key in ['user_uuid', 'identity_token', 'user_profile']) {
        expect(prefs.getString(key), isNull, reason: '$key leaked to prefs');
        expect(await storage.read(key: key), isNotNull,
            reason: '$key missing from secure storage');
      }
      final profile = await service.getUserProfile();
      expect(profile?.username, 'bravo.tiger');
    });
  });

  group('F-05 Android backup policy', () {
    test('manifest disables backups and full backup content', () {
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      expect(manifest, contains('android:allowBackup="false"'));
      expect(manifest, contains('android:fullBackupContent="false"'));
    });
  });
}
