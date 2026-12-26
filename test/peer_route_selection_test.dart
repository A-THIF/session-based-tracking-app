import 'dart:async';

import 'package:ably_flutter/ably_flutter.dart' as ably;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:session_based_tracking_app/src/models/session_model.dart';
import 'package:session_based_tracking_app/src/providers/session_provider.dart';
import 'package:session_based_tracking_app/src/providers/tracking_provider.dart';
import 'package:session_based_tracking_app/src/services/ably_service.dart';
import 'package:session_based_tracking_app/src/services/api_service.dart';
import 'package:session_based_tracking_app/src/services/routing_service.dart';

class _FakeSessionNotifier extends SessionNotifier {
  _FakeSessionNotifier(Ref ref) : super(ApiService(), ref) {
    state = SessionState(
      session: Session(code: 'SEL123'),
      status: SessionStatus.tracking,
      deviceId: 'me',
      isHost: true,
      participants: const [
        Participant(deviceId: 'peer-a', name: 'Alice', status: 'approved'),
        Participant(deviceId: 'peer-b', name: 'Bob', status: 'approved'),
      ],
    );
  }

  @override
  Future<Map<String, dynamic>> loadSessionDetails(String code) async =>
      {'path': <dynamic>[]};
}

class _FakeAblyService extends AblyService {
  final locationController = StreamController<ably.Message>.broadcast();
  final presenceController = StreamController<ably.PresenceMessage>.broadcast();

  @override
  bool get isInitialized => true;

  @override
  Stream<ably.Message> getLocationStream() => locationController.stream;

  @override
  Future<List<ably.PresenceMessage>> getLocationPresenceMembers() async =>
      const [];

  @override
  StreamSubscription<ably.PresenceMessage>? subscribeToLocationPresence(
    Function(ably.PresenceMessage) callback,
  ) =>
      presenceController.stream.listen(callback);

  @override
  void publishLocation(
    String deviceId,
    double lat,
    double lng, {
    double heading = 0,
    double speed = 0,
  }) {}

  @override
  Future<void> updatePresenceLocation({
    required double lat,
    required double lng,
    required double accuracy,
  }) async {}

  @override
  void disposeStreams() {}
}

class _FakeGeolocator extends GeolocatorPlatform {
  final _controller = StreamController<Position>.broadcast();

  void emit(double lat, double lng) {
    _controller.add(
      Position(
        latitude: lat,
        longitude: lng,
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
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) =>
      _controller.stream;

  @override
  double distanceBetween(
    double startLatitude,
    double startLongitude,
    double endLatitude,
    double endLongitude,
  ) =>
      const Distance().as(
        LengthUnit.Meter,
        LatLng(startLatitude, startLongitude),
        LatLng(endLatitude, endLongitude),
      );
}

class _ControllableRoutingService extends RoutingService {
  final List<({LatLng end, Completer<RoadRoute> completer})> requests = [];

  @override
  Future<RoadRoute> getWaterfallRoute(
    LatLng start,
    LatLng end, {
    String? sessionCode,
    String? deviceId,
    String mode = 'walking',
  }) {
    final completer = Completer<RoadRoute>();
    requests.add((end: end, completer: completer));
    return completer.future;
  }
}

Future<void> _settle(ProviderContainer container) async {
  await Future<void>.delayed(Duration.zero);
  await container.pump();
}

void main() {
  late _FakeGeolocator geolocator;
  late _FakeAblyService ablyService;
  late _ControllableRoutingService routing;

  ProviderContainer makeContainer() {
    return ProviderContainer(
      overrides: [
        ablyServiceProvider.overrideWithValue(ablyService),
        routingServiceProvider.overrideWithValue(routing),
        sessionProvider.overrideWith((ref) => _FakeSessionNotifier(ref)),
      ],
    );
  }

  setUp(() {
    geolocator = _FakeGeolocator();
    GeolocatorPlatform.instance = geolocator;
    ablyService = _FakeAblyService();
    routing = _ControllableRoutingService();
  });

  void emitPeer(String id, double lat, double lng) {
    ablyService.locationController.add(
      ably.Message(
        name: 'location_update',
        clientId: id,
        data: {'lat': lat, 'lng': lng, 'heading': 0.0, 'speed': 0.0},
      ),
    );
  }

  test('no selection shows no route; select, switch, deselect, and leave behave cleanly', () async {
    final container = makeContainer();
    addTearDown(container.dispose);

    final sub = container.listen(liveTrackingProvider, (_, _) {});
    addTearDown(sub.close);
    await container.read(liveTrackingProvider.future);
    final notifier = container.read(liveTrackingProvider.notifier);

    // Self fix + two peers arrive — NO auto-selection, NO route drawn.
    geolocator.emit(12.900, 80.200);
    emitPeer('peer-a', 12.910, 80.210);
    emitPeer('peer-b', 12.920, 80.220);
    await _settle(container);

    var data = container.read(liveTrackingProvider).requireValue;
    expect(data.selectedPeerId, isNull);
    expect(data.routePoints, isEmpty);
    expect(routing.requests, isEmpty);

    // 1. SELECT peer-a
    notifier.selectPeer('peer-a');
    await _settle(container);
    expect(routing.requests, hasLength(1));
    final routeA = [const LatLng(12.900, 80.200), const LatLng(12.910, 80.210)];
    routing.requests[0].completer.complete(
      RoadRoute(
        points: routeA,
        distanceMeters: 1500,
        durationSeconds: 900,
        provider: 'ors',
      ),
    );
    await _settle(container);

    data = container.read(liveTrackingProvider).requireValue;
    expect(data.selectedPeerId, 'peer-a');
    expect(data.routePoints, routeA);

    // 2. SWITCH to peer-b — old route is cleared BEFORE peer-b's route resolves.
    notifier.selectPeer('peer-b');
    await _settle(container);
    data = container.read(liveTrackingProvider).requireValue;
    expect(data.selectedPeerId, 'peer-b');
    expect(data.routePoints, isEmpty);
    expect(routing.requests, hasLength(2));

    final routeB = [const LatLng(12.900, 80.200), const LatLng(12.920, 80.220)];
    routing.requests[1].completer.complete(
      RoadRoute(
        points: routeB,
        distanceMeters: 3000,
        durationSeconds: 1800,
        provider: 'ors',
      ),
    );
    await _settle(container);

    data = container.read(liveTrackingProvider).requireValue;
    expect(data.selectedPeerId, 'peer-b');
    expect(data.routePoints, routeB);

    // 3. DESELECT by tapping peer-b again — clears selection and route.
    notifier.selectPeer('peer-b');
    await _settle(container);
    data = container.read(liveTrackingProvider).requireValue;
    expect(data.selectedPeerId, isNull);
    expect(data.peerPos, isNull);
    expect(data.routePoints, isEmpty);

    // 4. SELECTED PEER LEAVING clears selection & route (no auto-switch to peer-a).
    notifier.selectPeer('peer-b');
    await _settle(container);
    routing.requests[2].completer.complete(
      RoadRoute(
        points: routeB,
        distanceMeters: 3000,
        durationSeconds: 1800,
        provider: 'ors',
      ),
    );
    await _settle(container);
    expect(container.read(liveTrackingProvider).requireValue.routePoints, routeB);

    ablyService.presenceController.add(
      ably.PresenceMessage(
        clientId: 'peer-b',
        action: ably.PresenceAction.leave,
      ),
    );
    await _settle(container);

    data = container.read(liveTrackingProvider).requireValue;
    expect(data.selectedPeerId, isNull);
    expect(data.peerPos, isNull);
    expect(data.routePoints, isEmpty);
    expect(data.peers.containsKey('peer-b'), isFalse);
    expect(data.peers.containsKey('peer-a'), isTrue);
  });

  test('late route response for a previously selected peer is ignored', () async {
    final container = makeContainer();
    addTearDown(container.dispose);

    final sub = container.listen(liveTrackingProvider, (_, _) {});
    addTearDown(sub.close);
    await container.read(liveTrackingProvider.future);
    final notifier = container.read(liveTrackingProvider.notifier);

    geolocator.emit(12.900, 80.200);
    emitPeer('peer-a', 12.910, 80.210);
    emitPeer('peer-b', 12.920, 80.220);
    await _settle(container);

    // Start slow route request for peer-a (do NOT complete yet).
    notifier.selectPeer('peer-a');
    await _settle(container);
    final staleReqA = routing.requests[0].completer;

    // Immediately switch to peer-b and complete peer-b's route first.
    notifier.selectPeer('peer-b');
    await _settle(container);
    final routeB = [const LatLng(12.900, 80.200), const LatLng(12.920, 80.220)];
    routing.requests[1].completer.complete(
      RoadRoute(
        points: routeB,
        distanceMeters: 3000,
        durationSeconds: 1800,
        provider: 'ors',
      ),
    );
    await _settle(container);

    // Now peer-a's late response finally arrives — must be ignored!
    staleReqA.complete(
      const RoadRoute(
        points: [LatLng(12.900, 80.200), LatLng(12.910, 80.210)],
        distanceMeters: 1500,
        durationSeconds: 900,
        provider: 'ors',
      ),
    );
    await _settle(container);

    final data = container.read(liveTrackingProvider).requireValue;
    expect(data.selectedPeerId, 'peer-b');
    expect(data.routePoints, routeB);
  });
}
