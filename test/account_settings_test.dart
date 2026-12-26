import 'dart:convert';
import 'dart:ui';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:session_based_tracking_app/src/config/constants.dart';
import 'package:session_based_tracking_app/src/providers/map_theme_provider.dart';
import 'package:session_based_tracking_app/src/providers/session_provider.dart';
import 'package:session_based_tracking_app/src/providers/settings_provider.dart';
import 'package:session_based_tracking_app/src/providers/tracking_provider.dart';
import 'package:session_based_tracking_app/src/services/secure_store.dart';
import 'package:session_based_tracking_app/src/services/user_service.dart';

class _MemorySecureStorage extends FlutterSecureStorage {
  final Map<String, String> data = {};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => data[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    data.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Settings persistence & MapThemeNotifier', () {
    test('defaults to Dark, Walking, battery-aware on first launch and persists changes', () async {
      SharedPreferences.setMockInitialValues({});
      final notifier = SettingsNotifier(loadOnInit: false);
      await notifier.load();
      expect(notifier.state.mapThemePreference, MapThemePreference.dark);
      expect(notifier.state.defaultTravelMode, TravelMode.walking);
      expect(notifier.state.batteryAwarePolling, true);

      await notifier.setMapThemePreference(MapThemePreference.system);
      await notifier.setDefaultTravelMode(TravelMode.driving);
      await notifier.setBatteryAwarePolling(false);

      final reloaded = SettingsNotifier(loadOnInit: false);
      await reloaded.load();
      expect(reloaded.state.mapThemePreference, MapThemePreference.system);
      expect(reloaded.state.defaultTravelMode, TravelMode.driving);
      expect(reloaded.state.batteryAwarePolling, false);
    });

    test('System map theme updates with platform brightness and temporary toggle does not overwrite pref', () {
      var brightness = Brightness.dark;
      final themeNotifier = MapThemeNotifier(
        initialPreference: MapThemePreference.system,
        readBrightness: () => brightness,
        observePlatformBrightness: false,
      );
      expect(themeNotifier.state, MapTheme.dark);

      brightness = Brightness.light;
      themeNotifier.didChangePlatformBrightness();
      expect(themeNotifier.state, MapTheme.light);

      // Temporary override on map
      themeNotifier.toggle();
      expect(themeNotifier.state, MapTheme.dark);

      // Clearing override restores live system brightness
      themeNotifier.clearOverride();
      expect(themeNotifier.state, MapTheme.light);
    });
  });

  group('RouteRequestTracker & driving fallback ETA (reqs 7 & 8)', () {
    test('ignores late route responses from previous travel mode', () {
      final tracker = RouteRequestTracker(
        activeMode: TravelMode.walking,
        activePeerId: 'peer-1',
      );
      final walkingReq = tracker.startRequest();
      expect(
        tracker.isCurrent(walkingReq.seq, walkingReq.mode, walkingReq.peerId),
        true,
      );

      // User quickly switches to driving and fires a new request
      tracker.switchMode(TravelMode.driving);
      final drivingReq = tracker.startRequest();

      // Late walking response arrives
      expect(
        tracker.isCurrent(walkingReq.seq, walkingReq.mode, walkingReq.peerId),
        false,
      );
      // Current driving response is accepted
      expect(
        tracker.isCurrent(drivingReq.seq, drivingReq.mode, drivingReq.peerId),
        true,
      );
    });

    test('driving mode with straight-line fallback shows ETA unavailable', () {
      expect(
        LiveTrackingNotifier.etaLabelForRoute(
          mode: TravelMode.driving,
          isFallback: true,
          distanceMeters: 2000,
          durationSeconds: 1428,
        ),
        'ETA unavailable',
      );
      expect(
        LiveTrackingNotifier.etaLabelForRoute(
          mode: TravelMode.driving,
          isFallback: false,
          distanceMeters: 2000,
          durationSeconds: 240,
        ),
        '4m',
      );
    });
  });

  group('Stale rejoin code does not lock Settings forever (req 5)', () {
    test('clears expired/ended rejoin code (410/404) and unlocks settings', () async {
      String? saved = 'ABC123';
      String? clearedCode;

      final locked = await SessionNotifier.hasActiveOrValidRejoinSession(
        const SessionState(status: SessionStatus.idle),
        readSavedCode: () async => saved,
        readDeviceId: () async => '11111111-1111-4111-8111-111111111111',
        fetchSessionStatus: (_, _) async => {'success': false, 'statusCode': 410},
        clearSavedCode: (code) async {
          clearedCode = code;
          saved = null;
        },
      );

      expect(locked, false);
      expect(clearedCode, 'ABC123');
      expect(saved, isNull);
    });

    test('keeps settings locked when session is active or rejoin is still valid', () async {
      expect(
        await SessionNotifier.hasActiveOrValidRejoinSession(
          const SessionState(status: SessionStatus.tracking),
        ),
        true,
      );

      final locked = await SessionNotifier.hasActiveOrValidRejoinSession(
        const SessionState(status: SessionStatus.idle),
        readSavedCode: () async => 'XYZ789',
        readDeviceId: () async => '11111111-1111-4111-8111-111111111111',
        fetchSessionStatus: (_, _) async => {'success': true, 'statusCode': 200},
        clearSavedCode: (_) async => fail('Should not clear valid rejoin code'),
      );
      expect(locked, true);
    });

    test('keeps rejoin code on 401, 403, 500, and network errors', () async {
      for (final code in [401, 403, 500]) {
        String? saved = 'KEEP12';
        final locked = await SessionNotifier.hasActiveOrValidRejoinSession(
          const SessionState(status: SessionStatus.idle),
          readSavedCode: () async => saved,
          readDeviceId: () async => '11111111-1111-4111-8111-111111111111',
          fetchSessionStatus: (_, _) async =>
              {'success': false, 'statusCode': code},
          clearSavedCode: (_) async =>
              fail('Should not clear rejoin code on HTTP $code'),
        );
        expect(locked, true);
        expect(saved, 'KEEP12');
      }

      String? saved = 'KEEP12';
      final lockedOnErr = await SessionNotifier.hasActiveOrValidRejoinSession(
        const SessionState(status: SessionStatus.idle),
        readSavedCode: () async => saved,
        readDeviceId: () async => '11111111-1111-4111-8111-111111111111',
        fetchSessionStatus: (_, _) async => throw Exception('SocketException'),
        clearSavedCode: (_) async =>
            fail('Should not clear rejoin code on network error'),
      );
      expect(lockedOnErr, true);
      expect(saved, 'KEEP12');
    });
  });

  group('UserService.resetIdentity (req 3)', () {
    test('keeps local identity on backend failure and clears on 200 retry', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = _MemorySecureStorage();
      final store = SecureStore(storage: storage);
      await store.write('user_uuid', '11111111-1111-4111-8111-111111111111');
      await store.write('identity_token', 'tok-123');
      await store.write(
        'user_profile',
        jsonEncode({
          'uuid': '11111111-1111-4111-8111-111111111111',
          'username': 'alex',
          'trace_id': 'TR-100-ABC',
        }),
      );

      final failingService = UserService(
        secureStore: store,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({'success': false, 'error': 'Active session'}),
            409,
          ),
        ),
      );
      await expectLater(failingService.resetIdentity(), throwsException);
      expect(await store.read('user_uuid'), isNotNull);
      expect(await store.read('identity_token'), isNotNull);
      expect(await store.read('user_profile'), isNotNull);

      final retrySuccessService = UserService(
        secureStore: store,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({'success': true, 'deleted': false}),
            200,
          ),
        ),
      );
      await retrySuccessService.resetIdentity();
      expect(await store.read('user_uuid'), isNull);
      expect(await store.read('identity_token'), isNull);
      expect(await store.read('user_profile'), isNull);
    });
  });
}
