import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:ably_flutter/ably_flutter.dart' as ably;
import '../services/ably_service.dart';
import '../services/location_message_validator.dart';
import '../services/routing_service.dart';
import 'session_provider.dart';
import 'settings_provider.dart';
import '../utils/location_gate.dart';
import '../utils/navigation_utils.dart';
import '../utils/route_metrics.dart';
import '../utils/route_snapper.dart';

const int _kPacketTimeoutMs = 7000;

// Battery level below which GPS polling is throttled (0–100).
const int _kLowBatteryThreshold = 15;

/// Minimum movement (m) by self or selected peer before recalculating a route.
const double kRouteRecalcMoveMeters = 25.0;

/// Minimum time between automatic route recalculations.
const Duration kRouteRecalcMinInterval = Duration(seconds: 10);

/// Injectable routing service so unit tests can simulate delayed responses.
final routingServiceProvider = Provider<RoutingService>((ref) => RoutingService());

const List<int> kPeerColorPalette = [
  0xFFFF8C42,
  0xFF7C4DFF,
  0xFFFF4081,
  0xFFFFD740,
  0xFF40C4FF,
];

class PeerState {
  final String deviceId;
  final String name;
  final LatLng position;
  final double accuracy;
  final double heading;
  final double speedKmh;
  final DateTime lastSeen;
  final int colorValue;
  final bool isTimeout;

  const PeerState({
    required this.deviceId,
    required this.name,
    required this.position,
    this.accuracy = 10.0,
    this.heading = 0.0,
    this.speedKmh = 0.0,
    required this.lastSeen,
    required this.colorValue,
    this.isTimeout = false,
  });

  PeerState copyWith({
    String? name,
    LatLng? position,
    double? accuracy,
    double? heading,
    double? speedKmh,
    DateTime? lastSeen,
    bool? isTimeout,
  }) {
    return PeerState(
      deviceId: deviceId,
      name: name ?? this.name,
      position: position ?? this.position,
      accuracy: accuracy ?? this.accuracy,
      heading: heading ?? this.heading,
      speedKmh: speedKmh ?? this.speedKmh,
      lastSeen: lastSeen ?? this.lastSeen,
      colorValue: colorValue,
      isTimeout: isTimeout ?? this.isTimeout,
    );
  }
}

class TrackingData {
  final LatLng? myPos;
  final double myAccuracy;
  final LatLng? peerPos;
  final Map<String, PeerState> peers;
  final String? selectedPeerId;
  final double myHeading;
  final double peerHeading;
  final double mySpeedKmh;
  final double peerSpeedKmh;
  final bool isSpotlightActive;
  final bool isPeerSpotlighting;
  final bool isGpsLost;         // Task 12: GPS signal lost
  final bool showBatteryWarning; // Task 13: one-shot low-battery snackbar flag

  final List<LatLng> myPath;
  final List<LatLng> peerPath;
  final List<LatLng> routePoints;
  final String distanceLabel;
  final String etaLabel;
  final bool isPeerTimeout;
  final double roadDistance;
  final int roadDuration;
  final double targetBearing;
  final bool isCompassMode;

  /// True when [routePoints] is a straight-line estimate rather than a road
  /// route (routing failed, unauthorized, or timed out).
  final bool isRouteFallback;

  /// Per-user active travel mode (`walking` or `driving`). Never synced to peer.
  final TravelMode travelMode;

  const TrackingData({
    this.myPos,
    this.myAccuracy = 0,
    this.peerPos,
    this.peers = const {},
    this.selectedPeerId,
    this.myHeading = 0,
    this.peerHeading = 0,
    this.myPath = const [],
    this.peerPath = const [],
    this.routePoints = const [],
    this.distanceLabel = '—',
    this.etaLabel = '—',
    this.isPeerTimeout = false,
    this.roadDistance = 0,
    this.roadDuration = 0,
    this.targetBearing = 0,
    this.isCompassMode = false,
    this.mySpeedKmh = 0,
    this.peerSpeedKmh = 0,
    this.isSpotlightActive = false,
    this.isPeerSpotlighting = false,
    this.isGpsLost = false,
    this.showBatteryWarning = false,
    this.isRouteFallback = false,
    this.travelMode = TravelMode.walking,
  });

  TrackingData copyWith({
    LatLng? myPos,
    double? myAccuracy,
    LatLng? peerPos,
    bool clearPeerPos = false,
    Map<String, PeerState>? peers,
    String? selectedPeerId,
    bool clearSelectedPeer = false,
    double? myHeading,
    double? peerHeading,
    List<LatLng>? myPath,
    List<LatLng>? peerPath,
    List<LatLng>? routePoints,
    bool clearRoute = false,
    String? distanceLabel,
    String? etaLabel,
    double? roadDistance,
    int? roadDuration,
    bool? isPeerTimeout,
    double? targetBearing,
    bool? isCompassMode,
    double? mySpeedKmh,
    double? peerSpeedKmh,
    bool? isSpotlightActive,
    bool? isPeerSpotlighting,
    bool? isGpsLost,
    bool? showBatteryWarning,
    bool? isRouteFallback,
    TravelMode? travelMode,
  }) {
    return TrackingData(
      myPos: myPos ?? this.myPos,
      myAccuracy: myAccuracy ?? this.myAccuracy,
      peerPos: clearPeerPos ? null : (peerPos ?? this.peerPos),
      peers: peers ?? this.peers,
      selectedPeerId:
          clearSelectedPeer ? null : (selectedPeerId ?? this.selectedPeerId),
      myHeading: myHeading ?? this.myHeading,
      peerHeading: peerHeading ?? this.peerHeading,
      myPath: myPath ?? this.myPath,
      peerPath: peerPath ?? this.peerPath,
      routePoints: clearRoute ? const [] : (routePoints ?? this.routePoints),
      distanceLabel: clearRoute ? '—' : (distanceLabel ?? this.distanceLabel),
      etaLabel: clearRoute ? '—' : (etaLabel ?? this.etaLabel),
      isPeerTimeout: isPeerTimeout ?? this.isPeerTimeout,
      roadDistance: clearRoute ? 0 : (roadDistance ?? this.roadDistance),
      roadDuration: clearRoute ? 0 : (roadDuration ?? this.roadDuration),
      targetBearing: targetBearing ?? this.targetBearing,
      isCompassMode: isCompassMode ?? this.isCompassMode,
      mySpeedKmh: mySpeedKmh ?? this.mySpeedKmh,
      peerSpeedKmh: peerSpeedKmh ?? this.peerSpeedKmh,
      isSpotlightActive: isSpotlightActive ?? this.isSpotlightActive,
      isPeerSpotlighting: isPeerSpotlighting ?? this.isPeerSpotlighting,
      isGpsLost: isGpsLost ?? this.isGpsLost,
      showBatteryWarning: showBatteryWarning ?? this.showBatteryWarning,
      isRouteFallback:
          clearRoute ? false : (isRouteFallback ?? this.isRouteFallback),
      travelMode: travelMode ?? this.travelMode,
    );
  }
}

/// Guards against stale route responses overwriting newer mode or peer picks.
class RouteRequestTracker {
  int _seq = 0;
  TravelMode activeMode;
  String? activePeerId;

  RouteRequestTracker({
    this.activeMode = TravelMode.walking,
    this.activePeerId,
  });

  ({int seq, TravelMode mode, String? peerId}) startRequest() =>
      (seq: ++_seq, mode: activeMode, peerId: activePeerId);

  void switchMode(TravelMode next) {
    activeMode = next;
    _seq++;
  }

  void selectPeer(String? peerId) {
    activePeerId = peerId;
    _seq++;
  }

  bool isCurrent(int seq, TravelMode mode, String? peerId) =>
      seq == _seq && mode == activeMode && peerId == activePeerId;
}

class LiveTrackingNotifier extends AutoDisposeAsyncNotifier<TrackingData> {
  StreamSubscription<Position>? _gpsSub;
  StreamSubscription? _ablySub;
  StreamSubscription<ably.PresenceMessage>? _presenceSub;
  Timer? _watchdog;
  Timer? _batteryTimer;
  bool _started = false;
  bool _foregroundPublishing = true;
  bool _isBatteryLow = false;
  bool _batteryWarningShown = false;
  bool _gpsRetryPending = false; // Fix 2.2: prevents stacked retry timers
  bool _stopped = false; // set once teardown starts; blocks late GPS packets
  AblyService? _activeAblyService;
  String? _activeDeviceId;

  RoutingService get _routingService => ref.read(routingServiceProvider);
  final RouteRequestTracker _routeTracker = RouteRequestTracker();
  bool _batteryAwareEnabled = true;

  DateTime? _lastRouteFetch;
  LatLng? _lastRoutePos;
  LatLng? _lastRoutePeer;
  bool _routeFetchInFlight = false;
  String? _currentSessionCode;
  DateTime _lastPeerPacket = DateTime.fromMillisecondsSinceEpoch(0);

  final LocationGate _locationGate = LocationGate();

  @override
  Future<TrackingData> build() async {
    _stopped = false;
    ref.onDispose(_dispose);

    // Session lifecycle guard: as soon as the session stops tracking (host
    // ended, guest left, remote termination, startup error) this notifier
    // cancels its GPS stream, timers and Ably listener so nothing keeps
    // publishing while the UI is still unwinding.
    ref.listen<SessionState>(sessionProvider, (previous, next) {
      // A transient Ably disconnect is not a teardown: keep the GPS/Ably
      // publisher alive so publishing resumes when the connection returns.
      if (next.status != SessionStatus.tracking &&
          next.status != SessionStatus.disconnected &&
          next.status != SessionStatus.loading) {
        _stopTrackingResources();
      }
    });

    final session = ref.read(sessionProvider);

    if (session.status != SessionStatus.tracking ||
        session.deviceId == null ||
        session.session == null) {
      return const TrackingData();
    }

    if (_started) {
      debugPrint('[LiveTracking] Already started, skipping duplicate build.');
      return state.valueOrNull ?? const TrackingData();
    }

    _started = true;
    _currentSessionCode = session.session!.code;

    final ablyService = ref.read(ablyServiceProvider);

    int retry = 0;
    while (!ablyService.isInitialized && retry < 20) {
      await Future.delayed(const Duration(milliseconds: 300));
      retry++;
    }

    if (!ablyService.isInitialized) {
      debugPrint('[LiveTracking] Ably never initialized');
      return const TrackingData();
    }

    debugPrint('[LiveTracking] Ably ready, starting tracking...');

    final myDeviceId = session.deviceId!;
    _activeAblyService = ablyService;
    _activeDeviceId = myDeviceId;
    final settings = ref.read(settingsProvider);
    _routeTracker.switchMode(settings.defaultTravelMode);
    _batteryAwareEnabled = settings.batteryAwarePolling;

    ref.listen<bool>(
      settingsProvider.select((s) => s.batteryAwarePolling),
      (_, enabled) {
        _batteryAwareEnabled = enabled;
        if (!enabled) {
          _batteryTimer?.cancel();
          _batteryTimer = null;
          if (_isBatteryLow) {
            _isBatteryLow = false;
            if (_started && !_stopped && _foregroundPublishing) {
              _startGpsPublisher(ablyService, myDeviceId);
            }
          }
        } else if (_started && !_stopped && _foregroundPublishing) {
          _startBatteryMonitor(ablyService, myDeviceId);
        }
      },
    );

    final initialPaths = await _loadHistory(_currentSessionCode!);

    // Check if the app is currently backgrounded; if so, leave publishing to
    // the background service until `setForegroundPublishing(true)` is called.
    AppLifecycleState? lifecycleState;
    try {
      lifecycleState = WidgetsBinding.instance.lifecycleState;
    } catch (_) {
      lifecycleState = null;
    }
    _foregroundPublishing = lifecycleState != AppLifecycleState.paused &&
        lifecycleState != AppLifecycleState.hidden &&
        lifecycleState != AppLifecycleState.detached;

    if (_foregroundPublishing) {
      _startGpsPublisher(ablyService, myDeviceId);
      if (_batteryAwareEnabled) {
        _startBatteryMonitor(ablyService, myDeviceId);
      }
    }
    _startPeerListener(ablyService, myDeviceId);
    _startPresenceRoster(ablyService, myDeviceId);
    _startWatchdog(_currentSessionCode!);

    return TrackingData(
      myPath: initialPaths.$1,
      peerPath: initialPaths.$2,
      travelMode: settings.defaultTravelMode,
    );
  }

  void toggleSpotlight() {
    final current = state.valueOrNull;
    if (current == null) return;

    final newState = !current.isSpotlightActive;
    state = AsyncData(current.copyWith(isSpotlightActive: newState));

    // Notify peer via Ably
    ref.read(ablyServiceProvider).publishSpotlight(newState);
  }

  void dismissPeerSpotlight() {
    final current = state.valueOrNull;
    if (current == null) return;

    // Tell peer we found them — turns off their pulse too
    ref.read(ablyServiceProvider).publishSpotlight(false);
    state = AsyncData(current.copyWith(isPeerSpotlighting: false));
  }

  /// Selects or toggles a peer locally to draw ONE route from me to them.
  /// - Tapping the already-selected peer (or passing null) clears selection & route.
  /// - Switching peers clears the old route before requesting the new one.
  /// - Never broadcasts anything to other participants.
  void selectPeer(String? deviceId) {
    final current = state.valueOrNull;
    if (current == null) return;

    // Deselect
    if (deviceId == null || deviceId == current.selectedPeerId) {
      _routeTracker.selectPeer(null);
      _lastRouteFetch = null;
      _lastRoutePos = null;
      _lastRoutePeer = null;
      _routeFetchInFlight = false;
      state = AsyncData(
        current.copyWith(
          clearSelectedPeer: true,
          clearPeerPos: true,
          clearRoute: true,
        ),
      );
      return;
    }

    final peer = current.peers[deviceId];
    if (peer == null) return;

    // Clear old route immediately before requesting the new one.
    _routeTracker.selectPeer(deviceId);
    _lastRouteFetch = null;
    _lastRoutePos = null;
    _lastRoutePeer = null;
    _routeFetchInFlight = false;

    final nextState = current.copyWith(
      selectedPeerId: deviceId,
      peerPos: peer.position,
      peerHeading: peer.heading,
      peerSpeedKmh: peer.speedKmh,
      isPeerTimeout: peer.isTimeout,
      clearRoute: true,
    );
    state = AsyncData(_recalc(nextState));

    if (_currentSessionCode != null && nextState.myPos != null) {
      _maybeUpdateRoute(nextState.myPos, peer.position, force: true);
    }
  }

  /// Switches this user's travel mode for the current tracking session only.
  /// Does not modify the saved default or notify the peer.
  void setTravelMode(TravelMode mode) {
    final current = state.valueOrNull;
    if (current == null || current.travelMode == mode) return;
    _routeTracker.switchMode(mode);
    _lastRouteFetch = null;
    state = AsyncData(
      current.copyWith(
        travelMode: mode,
        etaLabel: (mode == TravelMode.driving && current.isRouteFallback)
            ? 'ETA unavailable'
            : current.etaLabel,
      ),
    );
    final peerPos = current.peerPos;
    if (_currentSessionCode != null &&
        current.myPos != null &&
        peerPos != null) {
      _maybeUpdateRoute(current.myPos, peerPos, force: true);
    }
  }

  static String etaLabelForRoute({
    required TravelMode mode,
    required bool isFallback,
    required double distanceMeters,
    required int durationSeconds,
  }) {
    if (mode == TravelMode.driving) {
      return isFallback
          ? 'ETA unavailable'
          : RouteMetrics.etaLabel(durationSeconds);
    }
    return RouteMetrics.etaLabel(RouteMetrics.walkingSeconds(distanceMeters));
  }

  /// Called by the UI after showing the low-battery snackbar to reset the flag.
  void clearBatteryWarning() {
    final current = state.valueOrNull;
    if (current != null) {
      state = AsyncData(current.copyWith(showBatteryWarning: false));
    }
  }

  /// Whether the foreground isolate currently owns GPS publishing.
  bool get isForegroundPublishing => _foregroundPublishing && _gpsSub != null;

  /// Hands GPS publishing ownership between foreground and background isolates
  /// so both never run at the same time. When resuming foreground publishing,
  /// [seedPosition] seeds [LocationGate] so a poor first fix (> 30 m) after
  /// handover is rejected.
  void setForegroundPublishing(
    bool enabled, {
    LatLng? seedPosition,
    double? seedAccuracy,
  }) {
    if (!enabled) {
      _foregroundPublishing = false;
      _gpsSub?.cancel();
      _gpsSub = null;
      _batteryTimer?.cancel();
      _batteryTimer = null;
      _gpsRetryPending = false;
      return;
    }

    if (seedPosition != null) {
      _locationGate.seed(
        seedPosition,
        accuracy: seedAccuracy ?? kMinStationaryRadiusMeters,
      );
    }

    if (_foregroundPublishing && _gpsSub != null) return;
    _foregroundPublishing = true;
    final ably = _activeAblyService;
    final deviceId = _activeDeviceId;
    if (_started && !_stopped && ably != null && deviceId != null) {
      _startGpsPublisher(ably, deviceId);
      if (_batteryAwareEnabled) {
        _startBatteryMonitor(ably, deviceId);
      }
    }
  }

  // ── Task 12 & 13: GPS publisher with error handling + battery throttle ───

  void _startGpsPublisher(AblyService ablyService, String myDeviceId) {
    _gpsSub?.cancel();
    _gpsSub = null;
    if (_stopped || !_foregroundPublishing) return;

    final interval = _isBatteryLow
        ? const Duration(seconds: 5)   // Task 13: throttled
        : const Duration(seconds: 1);  // normal 1Hz

    _gpsSub = Geolocator.getPositionStream(
      locationSettings: _locationSettings(interval),
    ).listen(
      (pos) {
        // Late packet after teardown or handover to background — never publish.
        if (_stopped || !_foregroundPublishing) return;

        // Recover from GPS loss if it was previously flagged
        final current = state.valueOrNull ?? const TrackingData();
        final wasLost = current.isGpsLost;

        final gateRes = _locationGate.process(
          latitude: pos.latitude,
          longitude: pos.longitude,
          accuracy: pos.accuracy,
          speedMps: pos.speed,
        );

        if (!gateRes.accepted || gateRes.position == null) {
          if (kDebugMode) {
            debugPrint(
              '[GPS_RAW] time=${pos.timestamp.toIso8601String()} '
              'lat=${pos.latitude.toStringAsFixed(6)} '
              'lng=${pos.longitude.toStringAsFixed(6)} '
              'accuracy=${pos.accuracy.toStringAsFixed(1)}m '
              'speed=${pos.speed.toStringAsFixed(2)}m/s '
              'moved=false (rejected_accuracy)',
            );
          }
          return;
        }

        final prevMe = current.myPos;
        LatLng me = gateRes.position!;
        // Route snapping uses ONLY the currently selected peer's route.
        final hasSelectedRoute =
            current.selectedPeerId != null && current.routePoints.isNotEmpty;
        if (!gateRes.isStationary && hasSelectedRoute) {
          me = RouteSnapper.snapToRoute(me, current.routePoints);
        }

        if (kDebugMode) {
          final moved = prevMe == null ||
              prevMe.latitude != me.latitude ||
              prevMe.longitude != me.longitude;
          debugPrint(
            '[GPS_RAW] time=${pos.timestamp.toIso8601String()} '
            'lat=${pos.latitude.toStringAsFixed(6)} '
            'lng=${pos.longitude.toStringAsFixed(6)} '
            'accuracy=${pos.accuracy.toStringAsFixed(1)}m '
            'speed=${pos.speed.toStringAsFixed(2)}m/s '
            'moved=$moved',
          );
        }

        final headingToPublish =
            gateRes.isStationary ? current.myHeading : pos.heading;
        ablyService.publishLocation(
          myDeviceId,
          me.latitude,
          me.longitude,
          heading: headingToPublish,
          speed: gateRes.isStationary ? 0.0 : pos.speed,
        );
        unawaited(
          ablyService.updatePresenceLocation(
            lat: me.latitude,
            lng: me.longitude,
            accuracy: gateRes.accuracy,
          ),
        );

        final speedKmh =
            gateRes.isStationary ? 0.0 : (pos.speed < 0 ? 0.0 : pos.speed) * 3.6;
        state = AsyncData(
          _recalc(
            current.copyWith(
              myPos: me,
              myAccuracy: gateRes.accuracy,
              myHeading: headingToPublish,
              mySpeedKmh: speedKmh,
              // Clear GPS lost flag now that we have a fix
              isGpsLost: wasLost ? false : current.isGpsLost,
            ),
          ),
        );

        final selectedId = current.selectedPeerId;
        final selectedPeer = selectedId != null ? current.peers[selectedId] : null;
        if (_currentSessionCode != null && selectedPeer != null) {
          _maybeUpdateRoute(me, selectedPeer.position);
        }
      },
      // Fix 2.2: GPS stream error — flag loss and schedule auto-recovery.
      // The stream closes on error so we must restart it explicitly.
      onError: (Object err) {
        debugPrint('[GPS] Stream error: $err');
        final isGpsError = err is LocationServiceDisabledException ||
            err is PermissionDeniedException;
        if (isGpsError) {
          final current = state.valueOrNull;
          if (current != null && !current.isGpsLost) {
            state = AsyncData(current.copyWith(isGpsLost: true));
          }
          // Retry in 10s — once only; if the stream still fails the next
          // onError will schedule another retry, preventing stacking.
          if (!_gpsRetryPending) {
            _gpsRetryPending = true;
            Future.delayed(const Duration(seconds: 10), () {
              _gpsRetryPending = false;
              if (_started && !_stopped && _foregroundPublishing) {
                debugPrint('[GPS] Retrying stream after error...');
                _startGpsPublisher(ablyService, myDeviceId);
              }
            });
          }
        }
      },
    );
  }

  /// Geolocator ignores `AndroidSettings` on Apple platforms, so background
  /// tracking on iOS needs `AppleSettings` plus the `location` background mode
  /// declared in `Info.plist`.
  LocationSettings _locationSettings(Duration interval) {
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return AppleSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: 0,
        activityType: ActivityType.otherNavigation,
        pauseLocationUpdatesAutomatically: false,
        showBackgroundLocationIndicator: true,
        allowBackgroundLocationUpdates: true,
      );
    }
    return AndroidSettings(
      accuracy: LocationAccuracy.best,
      intervalDuration: interval,
      distanceFilter: 0,
    );
  }

  // ── Task 13: Battery monitor — polls every 60s, restarts GPS on change ───
  void _startBatteryMonitor(AblyService ablyService, String myDeviceId) {
    _batteryTimer?.cancel();
    if (_stopped || !_foregroundPublishing) return;
    _batteryTimer = Timer.periodic(const Duration(seconds: 60), (_) async {
      if (_stopped || !_foregroundPublishing) return;
      try {
        final int level = await _getBatteryLevel();
        if (_stopped || !_foregroundPublishing) return;
        final nowLow = level <= _kLowBatteryThreshold;

        if (nowLow != _isBatteryLow) {
          _isBatteryLow = nowLow;
          // Restart GPS stream with the new interval
          _startGpsPublisher(ablyService, myDeviceId);

          if (nowLow && !_batteryWarningShown) {
            _batteryWarningShown = true;
            // Signal the UI to show the snackbar once via state flag
            final current = state.valueOrNull;
            if (current != null) {
              state = AsyncData(current.copyWith(showBatteryWarning: true));
            }
          }
        }
      } catch (_) {
        // Battery check is best-effort; don't crash tracking
      }
    });
  }

  /// Reads battery level (0–100) via the platform channel that ships with
  /// Flutter's services binding. Returns 100 if unavailable so we default
  /// to normal polling — no extra package needed.
  ///
  /// Swap in `battery_plus` by replacing this method body with:
  ///   `return (await Battery().batteryLevel);`
  Future<int> _getBatteryLevel() async {
    try {
      final int level = await const MethodChannel('flutter/battery')
          .invokeMethod<int>('getBatteryLevel') ?? 100;
      return level;
    } catch (_) {
      return 100;
    }
  }

  void disableCompassMode() {
    final current = state.valueOrNull;
    if (current != null) {
      state = AsyncData(current.copyWith(isCompassMode: false));
    }
  }

  void _startPeerListener(AblyService ablyService, String myDeviceId) {
    debugPrint('[LiveTracking] Starting peer listener');

    _ablySub = ablyService.getLocationStream().listen(
      (msg) {
        if (_stopped) return;

        // 🟢 1. Handle spotlight signal FIRST
        if (msg.name == 'spotlight') {
          final raw = Map<String, dynamic>.from(msg.data as Map);
          final isOn = raw['active'] as bool? ?? false;
          final current = state.valueOrNull ?? const TrackingData();
          state = AsyncData(current.copyWith(isPeerSpotlighting: isOn));
          return; // Stop here for spotlight messages
        }
        if (msg.name != 'location_update' || msg.data == null) return;

        // TRC-05: identify the sender from the authenticated Ably clientId
        // (bound to the per-member token), never from payload `deviceId`.
        final update = validateLocationUpdateMessage(
          authenticatedClientId: msg.clientId,
          data: msg.data,
          selfDeviceId: myDeviceId,
          authorizedMemberIds: _authorizedLocationMemberIds(
            ref.read(sessionProvider),
          ),
        );
        if (update == null) {
          debugPrint(
            '[LiveTracking] Rejected location_update '
            '(sender=${msg.clientId ?? 'unknown'})',
          );
          return;
        }

        final senderId = update.senderId;
        final rawLat = update.latitude;
        final rawLng = update.longitude;
        final rawHeading = update.heading;
        final rawSpeed = update.speed;
        final peerSpeedKmh = (rawSpeed < 0 ? 0.0 : rawSpeed) * 3.6;
        // Phase 2: Do not Kalman filter peer positions again; animate only.
        final peer = LatLng(rawLat, rawLng);

        _lastPeerPacket = DateTime.now();
        final current = state.valueOrNull ?? const TrackingData();
        final updatedPeers = Map<String, PeerState>.from(current.peers);
        final existingPeer = updatedPeers[senderId];
        final colorValue = existingPeer?.colorValue ??
            kPeerColorPalette[updatedPeers.length % kPeerColorPalette.length];
        updatedPeers[senderId] = PeerState(
          deviceId: senderId,
          name: existingPeer?.name ?? senderId,
          position: peer,
          accuracy: existingPeer?.accuracy ?? 10.0,
          heading: rawHeading,
          speedKmh: peerSpeedKmh,
          lastSeen: DateTime.now(),
          colorValue: colorValue,
          isTimeout: false,
        );
        final selectedId = current.selectedPeerId;
        final isSelectedSender = selectedId != null && selectedId == senderId;
        final selectedPeer = isSelectedSender ? updatedPeers[selectedId] : null;

        if (_currentSessionCode != null && selectedPeer != null) {
          _maybeUpdateRoute(current.myPos, selectedPeer.position);
        }

        state = AsyncData(
          current.copyWith(
            peers: updatedPeers,
            peerPos: isSelectedSender ? selectedPeer!.position : null,
            peerHeading: isSelectedSender ? selectedPeer!.heading : null,
            peerSpeedKmh: isSelectedSender ? selectedPeer!.speedKmh : null,
            isPeerTimeout: isSelectedSender ? false : null,
          ),
        );

        debugPrint('[LiveTracking] Peer updated: $senderId');
      },
      onError: (err) {
        debugPrint('[PeerListener] Stream error: $err');
      },
    );
  }

  void _startPresenceRoster(AblyService ablyService, String myDeviceId) {
    void applyPresenceMsg(ably.PresenceMessage msg) {
      if (_stopped) return;
      final clientId = msg.clientId;
      if (clientId == null || clientId.isEmpty || clientId == myDeviceId) {
        return;
      }
      final current = state.valueOrNull;
      if (current == null) return;
      final updatedPeers = Map<String, PeerState>.from(current.peers);

      if (msg.action == ably.PresenceAction.leave ||
          msg.action == ably.PresenceAction.absent) {
        updatedPeers.remove(clientId);
      } else if (msg.data is Map) {
        final data = Map<String, dynamic>.from(msg.data as Map);
        final lat = (data['lat'] as num?)?.toDouble();
        final lng = (data['lng'] as num?)?.toDouble();
        final acc = (data['accuracy'] as num?)?.toDouble() ?? 10.0;
        if (lat != null && lng != null) {
          final existing = updatedPeers[clientId];
          final colorValue = existing?.colorValue ??
              kPeerColorPalette[updatedPeers.length % kPeerColorPalette.length];
          updatedPeers[clientId] = PeerState(
            deviceId: clientId,
            name: existing?.name ?? clientId,
            position: LatLng(lat, lng),
            accuracy: acc,
            heading: existing?.heading ?? 0.0,
            speedKmh: existing?.speedKmh ?? 0.0,
            lastSeen: DateTime.now(),
            colorValue: colorValue,
            isTimeout: false,
          );
        }
      }

      final selectedLeft = current.selectedPeerId != null &&
          !updatedPeers.containsKey(current.selectedPeerId);
      if (selectedLeft) {
        _routeTracker.selectPeer(null);
        _lastRouteFetch = null;
        _lastRoutePos = null;
        _lastRoutePeer = null;
        _routeFetchInFlight = false;
        state = AsyncData(
          current.copyWith(
            peers: updatedPeers,
            clearSelectedPeer: true,
            clearPeerPos: true,
            clearRoute: true,
          ),
        );
      } else {
        final selectedId = current.selectedPeerId;
        final active = selectedId != null ? updatedPeers[selectedId] : null;
        state = AsyncData(
          current.copyWith(
            peers: updatedPeers,
            peerPos: active?.position,
            peerHeading: active?.heading ?? current.peerHeading,
            peerSpeedKmh: active?.speedKmh ?? current.peerSpeedKmh,
          ),
        );
      }
    }

    ablyService.getLocationPresenceMembers().then((members) {
      for (final m in members) {
        applyPresenceMsg(m);
      }
    });
    _presenceSub?.cancel();
    _presenceSub = ablyService.subscribeToLocationPresence(applyPresenceMsg);
  }

  /// Member ids allowed to publish locations for this receiver.
  ///
  /// Hosts always hold the authoritative participant list (seeded at init and
  /// kept live by `participant_status` events), so pending/rejected/left
  /// devices are rejected client-side too. Guests do not receive the
  /// host-only participant list and return null here; their protection is
  /// Ably token issuance, which grants location-channel capabilities only to
  /// approved members and binds each token to that member's own clientId.
  Set<String>? _authorizedLocationMemberIds(SessionState session) {
    final allowed = normalizeMemberIds(
      session.participants
          .where(
            (p) => p.status == 'approved' || p.status == 'disconnected',
          )
          .map((p) => p.deviceId),
    );
    if (allowed.isNotEmpty) return allowed;
    return session.isHost ? <String>{} : null;
  }

  void _startWatchdog(String sessionCode) {
    _watchdog = Timer.periodic(const Duration(seconds: 5), (_) {
      final current = state.valueOrNull;

      if (current == null || current.peerPos == null) return;

      final ageMs = DateTime.now().difference(_lastPeerPacket).inMilliseconds;

      if (ageMs > _kPacketTimeoutMs && !current.isPeerTimeout) {
        state = AsyncData(current.copyWith(isPeerTimeout: true));
      }
    });
  }

  void _maybeUpdateRoute(
    LatLng? myPos,
    LatLng peerPos, {
    bool force = false,
  }) async {
    if (myPos == null || _stopped || _routeTracker.activePeerId == null) return;
    if (!force && _routeFetchInFlight) return;

    final now = DateTime.now();

    double distanceMoved = double.infinity;
    if (_lastRoutePos != null) {
      distanceMoved = Geolocator.distanceBetween(
        _lastRoutePos!.latitude,
        _lastRoutePos!.longitude,
        myPos.latitude,
        myPos.longitude,
      );
    }

    double peerMoved = double.infinity;
    if (_lastRoutePeer != null) {
      peerMoved = Geolocator.distanceBetween(
        _lastRoutePeer!.latitude,
        _lastRoutePeer!.longitude,
        peerPos.latitude,
        peerPos.longitude,
      );
    }

    final elapsed = _lastRouteFetch == null
        ? null
        : now.difference(_lastRouteFetch!);

    // Recalculate only when self or selected peer moved > 25 m and at most
    // once every 10 s.
    final needsFetch =
        force ||
        elapsed == null ||
        (elapsed >= kRouteRecalcMinInterval &&
            (distanceMoved > kRouteRecalcMoveMeters ||
                peerMoved > kRouteRecalcMoveMeters));
    if (!needsFetch) return;

    final req = _routeTracker.startRequest();
    _routeFetchInFlight = true;
    _lastRouteFetch = now;
    _lastRoutePos = myPos;
    _lastRoutePeer = peerPos;

    try {
      final routeData = await _routingService.getWaterfallRoute(
        myPos,
        peerPos,
        sessionCode: _currentSessionCode,
        deviceId: ref.read(sessionProvider).deviceId,
        mode: req.mode.name,
      );
      if (_stopped || !_routeTracker.isCurrent(req.seq, req.mode, req.peerId)) {
        return;
      }

      final current = state.valueOrNull;
      if (current == null || current.selectedPeerId != req.peerId) return;

      state = AsyncData(
        _recalc(
          current.copyWith(
            routePoints: routeData.points,
            distanceLabel: RouteMetrics.distanceLabel(
              routeData.distanceMeters,
            ),
            etaLabel: etaLabelForRoute(
              mode: req.mode,
              isFallback: routeData.isFallback,
              distanceMeters: routeData.distanceMeters,
              durationSeconds: routeData.durationSeconds,
            ),
            roadDistance: routeData.distanceMeters,
            roadDuration: routeData.durationSeconds,
            isRouteFallback: routeData.isFallback,
          ),
        ),
      );
    } catch (e) {
      debugPrint('[Routing] Error: $e — using straight-line estimate.');
      if (!_stopped && _routeTracker.isCurrent(req.seq, req.mode, req.peerId)) {
        final fallback = RoadRoute.fallback(myPos, peerPos);
        final current = state.valueOrNull;
        if (current != null && current.selectedPeerId == req.peerId) {
          state = AsyncData(
            _recalc(
              current.copyWith(
                routePoints: fallback.points,
                distanceLabel: RouteMetrics.distanceLabel(
                  fallback.distanceMeters,
                ),
                etaLabel: etaLabelForRoute(
                  mode: req.mode,
                  isFallback: true,
                  distanceMeters: fallback.distanceMeters,
                  durationSeconds: fallback.durationSeconds,
                ),
                roadDistance: fallback.distanceMeters,
                roadDuration: fallback.durationSeconds,
                isRouteFallback: true,
              ),
            ),
          );
        }
      }
    } finally {
      if (_routeTracker.isCurrent(req.seq, req.mode, req.peerId)) {
        _routeFetchInFlight = false;
      }
    }
  }

  TrackingData _recalc(TrackingData data) {
    if (data.myPos == null || data.peerPos == null) return data;

    final straightLine = Geolocator.distanceBetween(
      data.myPos!.latitude,
      data.myPos!.longitude,
      data.peerPos!.latitude,
      data.peerPos!.longitude,
    );

    // 🟢 Haptic Feedback Trigger for proximity
    if (straightLine < 5) {
      HapticFeedback.vibrate();
    }

    // A road route is the better measurement. Only fall back to the
    // straight-line/walking estimate when no route is available — otherwise
    // every GPS tick would overwrite the routed numbers.
    final hasRoadRoute = data.routePoints.length > 1;

    double bearing;
    if (hasRoadRoute) {
      final targetIndex = data.routePoints.length > 5 ? 5 : 1;
      bearing = NavigationUtils.calculateBearing(
        data.myPos!,
        data.routePoints[targetIndex],
      );
    } else {
      bearing = NavigationUtils.calculateBearing(data.myPos!, data.peerPos!);
    }

    return data.copyWith(
      distanceLabel: hasRoadRoute
          ? data.distanceLabel
          : RouteMetrics.distanceLabel(straightLine),
      etaLabel: hasRoadRoute
          ? data.etaLabel
          : (data.travelMode == TravelMode.driving
              ? 'ETA unavailable'
              : RouteMetrics.etaLabel(
                  RouteMetrics.walkingSeconds(straightLine),
                )),
      roadDistance: hasRoadRoute ? data.roadDistance : straightLine,
      targetBearing: bearing,
      isCompassMode: data.isCompassMode || straightLine < 25,
    );
  }

  Future<(List<LatLng>, List<LatLng>)> _loadHistory(String code) async {
    try {
      final details = await ref
          .read(sessionProvider.notifier)
          .loadSessionDetails(code);

      final List<dynamic> path = details['path'] ?? [];
      final myPath = path
          .map(
            (c) => LatLng(
              (c['latitude'] as num).toDouble(),
              (c['longitude'] as num).toDouble(),
            ),
          )
          .toList();

      return (myPath, <LatLng>[]);
    } catch (_) {
      return (<LatLng>[], <LatLng>[]);
    }
  }

  /// Cancels GPS collection, timers and the Ably peer listener.
  ///
  /// Idempotent: safe to call from the session listener, from [dispose], or
  /// more than once. Does not touch the shared [AblyService] connection.
  void _stopTrackingResources() {
    _stopped = true;
    _foregroundPublishing = false;
    _gpsSub?.cancel();
    _gpsSub = null;
    _ablySub?.cancel();
    _ablySub = null;
    _presenceSub?.cancel();
    _presenceSub = null;
    _watchdog?.cancel();
    _watchdog = null;
    _batteryTimer?.cancel();
    _batteryTimer = null;
    _gpsRetryPending = false;
    _started = false;
    _activeAblyService = null;
    _activeDeviceId = null;
    _routeTracker.selectPeer(null);
    _lastRouteFetch = null;
    _lastRoutePos = null;
    _lastRoutePeer = null;
    _routeFetchInFlight = false;
    _locationGate.reset();
    final current = state.valueOrNull;
    if (current != null &&
        (current.selectedPeerId != null || current.routePoints.isNotEmpty)) {
      state = AsyncData(
        current.copyWith(
          clearSelectedPeer: true,
          clearPeerPos: true,
          clearRoute: true,
        ),
      );
    }
  }

  void _dispose() {
    _stopTrackingResources();
    // Detach channel subscriptions so a notifier rebuild doesn't create
    // a second listener on the same channel (Fix 2.1).
    try {
      ref.read(ablyServiceProvider).disposeStreams();
    } catch (_) {
      // provider may already be disposed
    }
  }
}

final liveTrackingProvider =
    AsyncNotifierProvider.autoDispose<LiveTrackingNotifier, TrackingData>(
      LiveTrackingNotifier.new,
    );
