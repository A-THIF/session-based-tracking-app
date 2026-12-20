import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Single entry point for controlling the background tracking isolate
/// defined in `background_service.dart`.
///
/// Every session exit path (host ends, guest leaves, remote termination,
/// startup failure, screen disposal) must go through [stop] so that the GPS
/// subscription and the Ably publisher inside the isolate are cancelled.
///
/// [stop] is deliberately idempotent and never throws: the plugin's `invoke`
/// is fire-and-forget, and the isolate's own stop handler is safe to run on an
/// already-stopped service.
class BackgroundTracking {
  BackgroundTracking({
    void Function(String method, [Map<String, dynamic>? args])? send,
  }) : _send = send ?? _sendToIsolate;

  static void _sendToIsolate(String method, [Map<String, dynamic>? args]) {
    FlutterBackgroundService().invoke(method, args);
  }

  final void Function(String method, [Map<String, dynamic>? args]) _send;

  Future<void>? _pendingStop;
  bool _running = false;

  /// Whether this isolate believes background tracking is active.
  bool get isRunning => _running;

  /// Tells the background isolate to start pushing GPS updates for [sessionCode].
  Future<void> start({
    required String sessionCode,
    required String deviceId,
    required String backendUrl,
    String? sessionToken,
  }) async {
    _running = true;
    _send('startTracking', {
      'sessionCode': sessionCode,
      'deviceId': deviceId,
      'backendUrl': backendUrl,
      if (sessionToken != null && sessionToken.isNotEmpty)
        'sessionToken': sessionToken,
    });
  }

  /// Stops GPS collection and Ably publishing inside the background isolate.
  ///
  /// Safe when tracking was never started, when the service is already
  /// stopped, or when it is called several times in a row.
  Future<void> stop() {
    final pending = _pendingStop;
    if (pending != null) return pending;

    _running = false;
    final future = Future<void>.sync(() {
      try {
        _send('stopService');
      } catch (e) {
        // The platform channel may be gone (app shutting down). Nothing left
        // to stop in that case, so this must never surface as a crash.
        debugPrint('[BackgroundTracking] stop command failed: $e');
      }
    }).whenComplete(() => _pendingStop = null);

    _pendingStop = future;
    return future;
  }
}

final backgroundTrackingProvider = Provider<BackgroundTracking>((ref) {
  return BackgroundTracking();
});
