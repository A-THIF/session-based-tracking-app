import 'dart:async';
import 'dart:ui';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:ably_flutter/ably_flutter.dart' as ably;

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
    await closeConnection();
  }

  service.on('stopService').listen((event) async {
    await stopTracking();
    try {
      await service.stopSelf();
    } catch (e) {
      debugPrint('[BackgroundService] stopSelf failed: $e');
    }
  });

  service.on('startTracking').listen((event) async {
    final String? sessionCode = event?['sessionCode'];
    final String? deviceId = event?['deviceId'];
    final String? backendUrl = event?['backendUrl'];

    if (sessionCode == null || deviceId == null || backendUrl == null) return;

    final int myGeneration = ++generation;

    // Restart safety: drop whatever a previous start left behind so two
    // publishers can never run at the same time.
    await positionSub?.cancel();
    if (myGeneration != generation) return;
    positionSub = null;
    await closeConnection();
    if (myGeneration != generation) return;

    try {
      // Get Ably token directly in the background isolate
      final tokenResponse = await http.get(
        Uri.parse(
          '$backendUrl/auth?sessionCode=$sessionCode&clientId=$deviceId',
        ),
      );
      if (myGeneration != generation) return;

      final tokenData = jsonDecode(tokenResponse.body);
      final String? tokenString = tokenData['token'] as String?;

      if (tokenString == null) return;

      final opts = ably.ClientOptions();
      opts.tokenDetails = ably.TokenDetails(tokenString);
      opts.clientId = deviceId;

      final ably.Realtime connection = ably.Realtime(options: opts);
      realtime = connection;
      await connection.connect();
      if (myGeneration != generation) {
        await stopTracking();
        return;
      }

      channel = connection.channels.get('session_$sessionCode');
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

          current.publish(
            name: 'location_update',
            data: {
              'lat': position.latitude,
              'lng': position.longitude,
              'deviceId': deviceId,
              'heading': position.heading, // 🟢 Added heading
              'speed': position.speed, // 🟢 Added raw speed (m/s)
            },
          );
        });
  });
}
