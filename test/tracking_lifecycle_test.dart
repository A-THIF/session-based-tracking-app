import 'dart:async';

import 'package:ably_flutter/ably_flutter.dart' as ably;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:session_based_tracking_app/src/models/session_model.dart';
import 'package:session_based_tracking_app/src/providers/session_provider.dart';
import 'package:session_based_tracking_app/src/providers/tracking_provider.dart';
import 'package:session_based_tracking_app/src/services/ably_service.dart';
import 'package:session_based_tracking_app/src/services/api_service.dart';

/// A session that is already tracking, so [liveTrackingProvider] can start
/// without touching the network or SharedPreferences.
class _FakeSessionNotifier extends SessionNotifier {
  _FakeSessionNotifier(Ref ref) : super(ApiService(), ref) {
    state = SessionState(
      session: Session(code: 'ABC123'),
      status: SessionStatus.tracking,
      deviceId: 'device-1',
      isHost: true,
    );
  }

  @override
  Future<Map<String, dynamic>> loadSessionDetails(String code) async {
    return {'path': <dynamic>[]};
  }

  /// Simulates host end / guest leave / remote termination.
  void endForTest() {
    state = state.copyWith(status: SessionStatus.idle);
  }
}

/// Records publishes instead of hitting Ably.
class _FakeAblyService extends AblyService {
  final List<Map<String, dynamic>> published = [];
  final _peerController = StreamController<ably.Message>.broadcast();
  int disposeStreamsCalls = 0;

  @override
  bool get isInitialized => true;

  @override
  Stream<ably.Message> getLocationStream() => _peerController.stream;

  @override
  void publishLocation(
    String deviceId,
    double lat,
    double lng, {
    double heading = 0,
    double speed = 0,
  }) {
    published.add({'deviceId': deviceId, 'lat': lat, 'lng': lng});
  }

  @override
  void disposeStreams() {
    disposeStreamsCalls++;
  }
}

/// Fake GPS source: lets the test emit positions and observe cancellation.
class _FakeGeolocator extends GeolocatorPlatform {
  late final StreamController<Position> _controller =
      StreamController<Position>.broadcast(onCancel: () => cancelCount++);

  int cancelCount = 0;

  void emit({required double latitude, required double longitude}) {
    _controller.add(
      Position(
        latitude: latitude,
        longitude: longitude,
        timestamp: DateTime.now(),
        accuracy: 5,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: 0,
        speedAccuracy: 0,
      ),
    );
  }

  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) {
    return _controller.stream;
  }

  @override
  double distanceBetween(
    double startLatitude,
    double startLongitude,
    double endLatitude,
    double endLongitude,
  ) {
    return 0;
  }
}

/// Lets stream events and Riverpod's scheduler settle.
Future<void> _settle(ProviderContainer container) async {
  await Future<void>.delayed(Duration.zero);
  await container.pump();
}

void main() {
  late _FakeGeolocator geolocator;
  late _FakeAblyService ably;

  ProviderContainer createContainer() {
    return ProviderContainer(
      overrides: [
        ablyServiceProvider.overrideWithValue(ably),
        sessionProvider.overrideWith((ref) => _FakeSessionNotifier(ref)),
      ],
    );
  }

  setUp(() {
    geolocator = _FakeGeolocator();
    GeolocatorPlatform.instance = geolocator;
    ably = _FakeAblyService();
  });

  test('session ending cancels the GPS stream and stops publishing', () async {
    final container = createContainer();
    addTearDown(container.dispose);

    final listener = container.listen(liveTrackingProvider, (_, _) {});
    await container.read(liveTrackingProvider.future);

    // Active session: a GPS packet is published.
    geolocator.emit(latitude: 12.90, longitude: 80.20);
    await _settle(container);
    expect(ably.published, hasLength(1));

    // Host ends the session (or guest leaves): status leaves `tracking`.
    (container.read(sessionProvider.notifier) as _FakeSessionNotifier)
        .endForTest();
    await _settle(container);

    expect(geolocator.cancelCount, 1,
        reason: 'GPS subscription must be cancelled on session teardown');

    // A position arriving after termination must never be published.
    geolocator.emit(latitude: 12.95, longitude: 80.25);
    await _settle(container);
    expect(ably.published, hasLength(1));

    listener.close();
  });

  test('disposing the tracking screen tears the notifier down', () async {
    final container = createContainer();
    addTearDown(container.dispose);

    final listener = container.listen(liveTrackingProvider, (_, _) {});
    await container.read(liveTrackingProvider.future);

    geolocator.emit(latitude: 12.90, longitude: 80.20);
    await _settle(container);
    expect(ably.published, hasLength(1));

    // Screen popped (back-press, popUntil, route replacement).
    listener.close();
    await _settle(container);

    expect(container.exists(liveTrackingProvider), isFalse);
    expect(geolocator.cancelCount, 1);
    expect(ably.disposeStreamsCalls, 1);

    geolocator.emit(latitude: 12.95, longitude: 80.25);
    await _settle(container);
    expect(ably.published, hasLength(1));
  });

  test('a new session tracks normally after teardown', () async {
    final container = createContainer();
    addTearDown(container.dispose);

    final first = container.listen(liveTrackingProvider, (_, _) {});
    await container.read(liveTrackingProvider.future);
    geolocator.emit(latitude: 12.90, longitude: 80.20);
    await _settle(container);
    expect(ably.published, hasLength(1));

    first.close();
    await _settle(container);
    expect(container.exists(liveTrackingProvider), isFalse);

    // Next session mounts the tracking screen again.
    final second = container.listen(liveTrackingProvider, (_, _) {});
    await container.read(liveTrackingProvider.future);
    geolocator.emit(latitude: 12.99, longitude: 80.29);
    await _settle(container);

    expect(ably.published, hasLength(2));
    second.close();
  });

  test('foreground publishing handover pauses and resumes without overlap', () async {
    final container = createContainer();
    addTearDown(container.dispose);

    final listener = container.listen(liveTrackingProvider, (_, _) {});
    await container.read(liveTrackingProvider.future);
    final notifier = container.read(liveTrackingProvider.notifier);

    expect(notifier.isForegroundPublishing, isTrue);

    // Move to background: foreground stops publishing and cancels GPS stream.
    notifier.setForegroundPublishing(false);
    await _settle(container);
    expect(notifier.isForegroundPublishing, isFalse);
    expect(geolocator.cancelCount, 1);

    geolocator.emit(latitude: 12.91, longitude: 80.21);
    await _settle(container);
    expect(ably.published, isEmpty);

    // Resume to foreground: foreground resumes publishing.
    notifier.setForegroundPublishing(true);
    await _settle(container);
    expect(notifier.isForegroundPublishing, isTrue);

    geolocator.emit(latitude: 12.92, longitude: 80.22);
    await _settle(container);
    expect(ably.published, hasLength(1));

    // Leaving session cancels foreground publishing permanently.
    (container.read(sessionProvider.notifier) as _FakeSessionNotifier)
        .endForTest();
    await _settle(container);
    expect(notifier.isForegroundPublishing, isFalse);
    expect(geolocator.cancelCount, 2);

    listener.close();
  });
}
