import 'dart:async';
import 'dart:ui';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:ably_flutter/ably_flutter.dart' as ably;
import 'ably_channels.dart';
import 'ably_capabilities.dart';
import 'ably_token_details.dart';
import 'session_control.dart';

Future<void> initializeService() async {
  final service = FlutterBackgroundService();

  const AndroidNotificationChannel channel = AndroidNotificationChannel(
    'trace_foreground',
    'Trace Live Tracking',
    description: 'Foreground service for live location tracking',
    importance: Importance.high,
  );

  final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
      FlutterLocalNotificationsPlugin();

  await flutterLocalNotificationsPlugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >()
      ?.createNotificationChannel(channel);

  await service.configure(
    androidConfiguration: AndroidConfiguration(
      onStart: onStart,
      autoStart: false,
      isForegroundMode: true,
      notificationChannelId: 'trace_foreground',
      initialNotificationTitle: 'Trace Active',
      initialNotificationContent: 'Initializing...',
      foregroundServiceTypes: [AndroidForegroundType.location],
    ),
    iosConfiguration: IosConfiguration(autoStart: false, onForeground: onStart),
  );
}

@pragma('vm:entry-point')
void onStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();

  ably.Realtime? realtime;
  ably.RealtimeChannel? channel;
  StreamSubscription<Position>? positionSub;
  StreamSubscription<ably.Message>? lifecycleSub;

  // Bumped by every start/stop. An in-flight start compares its own value
  // against this to detect that it was superseded (stop, or a newer start)
  // and clean up instead of resurrecting tracking.
  int generation = 0;

  Future<void> closeConnection() async {
    channel = null;
    final previous = realtime;
    realtime = null;
    if (previous == null) return;
    try {
      await previous.close();
    } catch (e) {
      debugPrint('[BackgroundService] Ably close failed: $e');
    }
  }

  /// Cancels GPS + Ably publishing and invalidates any pending start.
  Future<void> stopTracking() async {
    generation++;
    await positionSub?.cancel();
    positionSub = null;
    await lifecycleSub?.cancel();
    lifecycleSub = null;
    await closeConnection();
  }

  /// Stops all publishing and tears down the foreground service.
  Future<void> stopAndShutdown() async {
    await stopTracking();
    try {
      await service.stopSelf();
    } catch (e) {
      debugPrint('[BackgroundService] stopSelf failed: $e');
    }
  }

  service.on('stopService').listen((event) async {
    await stopAndShutdown();
  });

  service.on('startTracking').listen((event) async {
    final String? sessionCode = event?['sessionCode'];
    final String? deviceId = event?['deviceId'];
    final String? backendUrl = event?['backendUrl'];
    final String? sessionToken = event?['sessionToken'];

    if (sessionCode == null || deviceId == null || backendUrl == null) return;
    if (sessionToken == null || sessionToken.isEmpty) {
      debugPrint(
        '[BackgroundService] Missing sessionToken for $sessionCode; cannot authenticate /auth.',
      );
      return;
    }

    final int myGeneration = ++generation;

    // Restart safety: drop whatever a previous start left behind so two
    // publishers can never run at the same time.
    await positionSub?.cancel();
    if (myGeneration != generation) return;
    positionSub = null;
    await closeConnection();
    if (myGeneration != generation) return;

    Future<ably.TokenDetails> fetchAblyToken({bool allowRestore = true}) async {
      final tokenResponse = await http.get(
        Uri.parse(
          '$backendUrl/auth?sessionCode=$sessionCode&clientId=$deviceId',
        ),
        headers: {'x-session-token': sessionToken},
      );
      if (tokenResponse.statusCode != 200) {
        // F-02: rejected/left/ended sessions are permanent denials. Signal
        // them distinctly so token renewal stops GPS instead of retrying.
        if (isPermanentAuthDeniedStatus(tokenResponse.statusCode)) {
          throw BackgroundAuthDenied(tokenResponse.statusCode);
        }
        throw Exception(
          'Background /auth failed HTTP ${tokenResponse.statusCode}: ${tokenResponse.body}',
        );
      }
      final tokenData = jsonDecode(tokenResponse.body);
      final Map<String, dynamic> tokenMap = tokenData is Map
          ? Map<String, dynamic>.from(tokenData)
          : <String, dynamic>{};
      final String? tokenString = tokenMap['token'] as String?;
      if (tokenString == null || tokenString.isEmpty) {
        throw Exception('Background /auth returned empty token');
      }

      // Location publishing requires explicit location-channel publish
      // capabilities. Missing/malformed/restricted data fails closed so the
      // isolate never attaches to the location channel or starts GPS.
      if (locationPublishAuthorizedFromToken(tokenMap)) {
        return buildAblyTokenDetails(tokenMap);
      }

      // If a presence-webhook outage marked this approved guest `disconnected`
      // while the app was backgrounded, /auth returns a restricted token.
      // Reconnect with the held credential to restore approval, then refetch
      // once. If access is still insufficient, throw instead of publishing.
      if (!allowRestore) {
        throw const BackgroundAuthDenied(403);
      }

      try {
        final restore = await http.post(
          Uri.parse('$backendUrl/session/reconnect'),
          headers: {
            'Content-Type': 'application/json',
            'x-session-token': sessionToken,
          },
          body: jsonEncode({
            'code': sessionCode,
            'deviceId': deviceId,
          }),
        );
        if (restore.statusCode == 200) {
          final restored = jsonDecode(restore.body);
          if (restored is Map && restored['status'] == 'approved') {
            return await fetchAblyToken(allowRestore: false);
          }
        }
      } catch (e) {
        debugPrint('[BackgroundService] Reconnect restore failed: $e');
      }
      throw const BackgroundAuthDenied(403);
    }

    try {
      // Get Ably token directly in the background isolate with session auth.
      final initialToken = await fetchAblyToken();
      if (myGeneration != generation) return;

      final opts = ably.ClientOptions();
      opts.tokenDetails = initialToken;
      opts.clientId = deviceId;
      opts.authCallback = (ably.TokenParams params) async {
        debugPrint('[BackgroundService] Token renewal triggered');
        try {
          return await fetchAblyToken();
        } on BackgroundAuthDenied catch (err) {
          // Access was revoked (rejected/left/ended): stop publishing now
          // rather than waiting for the failed renewal to unwind.
          debugPrint(
            '[BackgroundService] Token renewal denied (HTTP ${err.statusCode}); stopping tracking',
          );
          unawaited(stopAndShutdown());
          rethrow;
        }
      };

      final ably.Realtime connection = ably.Realtime(options: opts);
      realtime = connection;
      await connection.connect();
      if (myGeneration != generation) {
        await stopTracking();
        return;
      }

      channel = connection.channels.get(locationChannelName(sessionCode));

      // F-02: watch backend-published lifecycle events. Even when the UI
      // isolate is gone, a remote end or this device's rejection stops GPS
      // and Ably immediately instead of publishing until token expiry.
      final lifecycleChannel = connection.channels.get(
        lifecycleChannelName(sessionCode),
      );
      await lifecycleSub?.cancel();
      lifecycleSub = lifecycleChannel.subscribe().listen((message) {
        if (myGeneration != generation) return;
        if (!isTerminalLifecycleMessage(
          name: message.name,
          data: message.data,
          deviceId: deviceId,
        )) {
          return;
        }
        debugPrint(
          '[BackgroundService] Terminal lifecycle event ${message.name}; stopping tracking',
        );
        unawaited(stopAndShutdown());
      });

      debugPrint(
        '[BackgroundService] Connected as $deviceId on ${locationChannelName(sessionCode)}',
      );
    } catch (e) {
      debugPrint('[BackgroundService] Ably setup failed: $e');
      // Never leave a half-open connection or a stale channel behind.
      if (myGeneration == generation) await stopTracking();
      return;
    }

    if (myGeneration != generation) return;

    // Start GPS stream. Apple platforms ignore AndroidSettings, so the
    // settings are chosen per-platform; iOS relies on the `location`
    // background mode declared in Info.plist.
    final LocationSettings locationSettings =
        defaultTargetPlatform == TargetPlatform.iOS
        ? AppleSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 0,
            activityType: ActivityType.otherNavigation,
            pauseLocationUpdatesAutomatically: false,
            showBackgroundLocationIndicator: true,
            allowBackgroundLocationUpdates: true,
          )
        : AndroidSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 0, // 🟢 Set to 0 so we get every single movement
            intervalDuration: const Duration(
              milliseconds: 1000,
            ), // 🟢 1s base interval
            foregroundNotificationConfig: ForegroundNotificationConfig(
              notificationText: "Trace is sharing your location",
              notificationTitle: "Live Tracking Active",
              enableWakeLock: true,
            ),
          );

    int consecutivePublishFailures = 0;
    positionSub =
        Geolocator.getPositionStream(
          locationSettings: locationSettings,
        ).listen((position) {
          // 🟢 LOGIC: Google-style adaptive polling
          // If we are moving fast (> 4m/s or ~15km/h), we ensure Ably fires immediately.
          // The distanceFilter is 0, so we just publish every valid tick.

          // Packet arriving after stop/restart must not be published.
          final ably.RealtimeChannel? current = channel;
          if (current == null || myGeneration != generation) return;

          final publish = current.publish(
            name: 'location_update',
            data: {
              'lat': position.latitude,
              'lng': position.longitude,
              'deviceId': deviceId,
              'heading': position.heading, // 🟢 Added heading
              'speed': position.speed, // 🟢 Added raw speed (m/s)
            },
          );
          publish.then((_) {
            consecutivePublishFailures = 0;
          }).catchError((Object err) {
            consecutivePublishFailures++;
            debugPrint('[BackgroundService] location publish failed: $err');
            final message = err.toString().toLowerCase();
            final permissionDenied =
                message.contains('capabilit') ||
                message.contains('permission') ||
                message.contains('not permitted') ||
                message.contains('not authorized');
            if (permissionDenied || consecutivePublishFailures >= 3) {
              debugPrint(
                '[BackgroundService] stopping GPS/Ably publishing after failure',
              );
              unawaited(stopTracking());
            }
          });
        });
  });
}
