import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import '../services/ably_service.dart';
import '../services/location_message_validator.dart';
import '../services/routing_service.dart';
import 'session_provider.dart';
import 'settings_provider.dart';
import '../utils/navigation_utils.dart';
import '../utils/kalman_filter.dart';
import '../utils/route_metrics.dart';
import '../utils/route_snapper.dart';

const int _kPacketTimeoutMs = 7000;

// Battery level below which GPS polling is throttled (0–100).
const int _kLowBatteryThreshold = 15;

class TrackingData {
  final LatLng? myPos;
  final LatLng? peerPos;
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
    this.peerPos,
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
    LatLng? peerPos,
    double? myHeading,
    double? peerHeading,
    List<LatLng>? myPath,
    List<LatLng>? peerPath,
    List<LatLng>? routePoints,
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
      peerPos: peerPos ?? this.peerPos,
      myHeading: myHeading ?? this.myHeading,
      peerHeading: peerHeading ?? this.peerHeading,
      myPath: myPath ?? this.myPath,
      peerPath: peerPath ?? this.peerPath,
      routePoints: routePoints ?? this.routePoints,
      distanceLabel: distanceLabel ?? this.distanceLabel,
      etaLabel: etaLabel ?? this.etaLabel,
      isPeerTimeout: isPeerTimeout ?? this.isPeerTimeout,
      roadDistance: roadDistance ?? this.roadDistance,
      roadDuration: roadDuration ?? this.roadDuration,
      targetBearing: targetBearing ?? this.targetBearing,
      isCompassMode: isCompassMode ?? this.isCompassMode,
      mySpeedKmh: mySpeedKmh ?? this.mySpeedKmh,
      peerSpeedKmh: peerSpeedKmh ?? this.peerSpeedKmh,
      isSpotlightActive: isSpotlightActive ?? this.isSpotlightActive,
      isPeerSpotlighting: isPeerSpotlighting ?? this.isPeerSpotlighting,
      isGpsLost: isGpsLost ?? this.isGpsLost,
      showBatteryWarning: showBatteryWarning ?? this.showBatteryWarning,
      isRouteFallback: isRouteFallback ?? this.isRouteFallback,
      travelMode: travelMode ?? this.travelMode,
    );
  }
}

/// Guards against stale route responses overwriting newer travel-mode picks.
class RouteRequestTracker {
  int _seq = 0;
  TravelMode activeMode;

  RouteRequestTracker({this.activeMode = TravelMode.walking});

  ({int seq, TravelMode mode}) startRequest() =>
      (seq: ++_seq, mode: activeMode);

  void switchMode(TravelMode next) {
    activeMode = next;
    _seq++;
  }

  bool isCurrent(int seq, TravelMode mode) =>
      seq == _seq && mode == activeMode;
}

class LiveTrackingNotifier extends AutoDisposeAsyncNotifier<TrackingData> {
  StreamSubscription<Position>? _gpsSub;
  StreamSubscription? _ablySub;
  Timer? _watchdog;
  Timer? _batteryTimer;
  bool _started = false;
  bool _isBatteryLow = false;
  bool _batteryWarningShown = false;
  bool _gpsRetryPending = false; // Fix 2.2: prevents stacked retry timers
  bool _stopped = false; // set once teardown starts; blocks late GPS packets

  final RoutingService _routingService = RoutingService();
  final RouteRequestTracker _routeTracker = RouteRequestTracker();
  bool _batteryAwareEnabled = true;

  DateTime? _lastRouteFetch;
  LatLng? _lastRoutePos;
  LatLng? _lastRoutePeer;
  bool _routeFetchInFlight = false;
  String? _currentSessionCode;
  DateTime _lastPeerPacket = DateTime.fromMillisecondsSinceEpoch(0);

  // 🟢 FIXED: Class-level Filter Declarations
  final KalmanFilter _myLatFilter = KalmanFilter(q: 0.0001, r: 0.001);
  final KalmanFilter _myLngFilter = KalmanFilter(q: 0.0001, r: 0.001);
  KalmanFilter? _peerLatFilter;
  KalmanFilter? _peerLngFilter;
  bool _filtersInitialized = false;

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
            if (_started && !_stopped) {
              _startGpsPublisher(ablyService, myDeviceId);
            }
          }
        } else if (_started && !_stopped) {
          _startBatteryMonitor(ablyService, myDeviceId);
        }
      },
    );

    final initialPaths = await _loadHistory(_currentSessionCode!);

    _startGpsPublisher(ablyService, myDeviceId);
    _startPeerListener(ablyService, myDeviceId);
    _startWatchdog(_currentSessionCode!);
    if (_batteryAwareEnabled) {
      _startBatteryMonitor(ablyService, myDeviceId);
    }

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

  // ── Task 12 & 13: GPS publisher with error handling + battery throttle ───

  void _startGpsPublisher(AblyService ablyService, String myDeviceId) {
    _gpsSub?.cancel();

    final interval = _isBatteryLow
        ? const Duration(seconds: 5)   // Task 13: throttled
        : const Duration(seconds: 1);  // normal 1Hz

    _gpsSub = Geolocator.getPositionStream(
      locationSettings: _locationSettings(interval),
    ).listen(
      (pos) {
        // Late packet after teardown — must never publish.
        if (_stopped) return;

        // Recover from GPS loss if it was previously flagged
        final current = state.valueOrNull ?? const TrackingData();
        final wasLost = current.isGpsLost;

        if (!_filtersInitialized) {
          _myLatFilter.reset(pos.latitude);
          _myLngFilter.reset(pos.longitude);
          _filtersInitialized = true;
        }

        final smoothLat = _myLatFilter.filter(pos.latitude);
        final smoothLng = _myLngFilter.filter(pos.longitude);
        final rawMe = LatLng(smoothLat, smoothLng);

        LatLng me = rawMe;
        if (current.routePoints.isNotEmpty) {
          me = RouteSnapper.snapToRoute(rawMe, current.routePoints);
        }

        ablyService.publishLocation(
          myDeviceId,
          smoothLat,
          smoothLng,
          heading: pos.heading,
          speed: pos.speed,
        );

        final speedKmh = (pos.speed < 0 ? 0.0 : pos.speed) * 3.6;
        state = AsyncData(
          _recalc(
            current.copyWith(
              myPos: me,
              myHeading: pos.heading,
              mySpeedKmh: speedKmh,
              // Clear GPS lost flag now that we have a fix
              isGpsLost: wasLost ? false : current.isGpsLost,
            ),
          ),
        );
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
              if (_started && !_stopped) {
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
    _batteryTimer = Timer.periodic(const Duration(seconds: 60), (_) async {
      try {
        final int level = await _getBatteryLevel();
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
        // Peer filter initialization using reset()
        if (_peerLatFilter == null || _peerLngFilter == null) {
          _peerLatFilter = KalmanFilter(q: 0.0001, r: 0.001);
          _peerLngFilter = KalmanFilter(q: 0.0001, r: 0.001);
          _peerLatFilter!.reset(rawLat);
          _peerLngFilter!.reset(rawLng);
        }

        final peer = LatLng(
          _peerLatFilter!.filter(rawLat),
          _peerLngFilter!.filter(rawLng),
        );

        _lastPeerPacket = DateTime.now();
        final current = state.valueOrNull ?? const TrackingData();

        if (_currentSessionCode != null) {
          _maybeUpdateRoute(current.myPos, peer);
        }

        state = AsyncData(
          current.copyWith(
            peerPos: peer,
            peerHeading: rawHeading,
            peerSpeedKmh: peerSpeedKmh,
            isPeerTimeout: false,
          ),
        );

        debugPrint('[LiveTracking] Peer updated: $senderId');
      },
      onError: (err) {
        debugPrint('[PeerListener] Stream error: $err');
      },
    );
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
    if (myPos == null || _stopped) return;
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

    // Refresh when either end of the route has meaningfully moved. Tracking
    // only self-movement meant the route (and its ETA) stayed stale whenever
    // the peer was the one moving. 15s is the floor, so a 1 Hz packet stream
    // cannot hammer the routing provider.
    final needsFetch =
        force ||
        elapsed == null ||
        (elapsed.inSeconds > 60 && distanceMoved > 200) ||
        (elapsed.inSeconds > 15 && peerMoved > 150);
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
      if (_stopped || !_routeTracker.isCurrent(req.seq, req.mode)) return;

      final current = state.valueOrNull;
      if (current == null) return;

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
      if (!_stopped && _routeTracker.isCurrent(req.seq, req.mode)) {
        final fallback = RoadRoute.fallback(myPos, peerPos);
        final current = state.valueOrNull;
        if (current != null) {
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
      if (_routeTracker.isCurrent(req.seq, req.mode)) {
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
    _gpsSub?.cancel();
    _gpsSub = null;
    _ablySub?.cancel();
    _ablySub = null;
    _watchdog?.cancel();
    _watchdog = null;
    _batteryTimer?.cancel();
    _batteryTimer = null;
    _gpsRetryPending = false;
    _started = false;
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
