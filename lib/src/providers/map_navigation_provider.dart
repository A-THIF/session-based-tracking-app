import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_compass/flutter_compass.dart';

// ── Camera mode ───────────────────────────────────────────────────────────────

enum CameraMode {
  /// Both users visible — crosshair icon, camera fits both markers.
  overview,

  /// Locked to self — compass icon, heading-up rotation when a compass exists.
  guided,
}

// ── State ─────────────────────────────────────────────────────────────────────

class MapNavigationState {
  final double rotation;
  final double tilt;
  final double zoom;
  final bool isHeadingUp;
  final CameraMode cameraMode;
  final int recenterTrigger; // Incremented to request a recenter

  /// Incremented only for explicit user camera commands (FAB toggle / recenter).
  /// The map moves its camera for those, never because of a gesture reset.
  final int cameraCommand;

  /// False when the device has no compass stream. Guided mode then locks to
  /// self without faking a heading-up rotation.
  final bool compassAvailable;

  MapNavigationState({
    this.rotation = 0.0,
    this.tilt = 0.0,
    this.zoom = 17.0,
    this.isHeadingUp = false,
    this.cameraMode = CameraMode.overview,
    this.recenterTrigger = 0,
    this.cameraCommand = 0,
    this.compassAvailable = true,
  });

  MapNavigationState copyWith({
    double? rotation,
    double? tilt,
    double? zoom,
    bool? isHeadingUp,
    CameraMode? cameraMode,
    int? recenterTrigger,
    int? cameraCommand,
    bool? compassAvailable,
  }) {
    return MapNavigationState(
      rotation: rotation ?? this.rotation,
      tilt: tilt ?? this.tilt,
      zoom: zoom ?? this.zoom,
      isHeadingUp: isHeadingUp ?? this.isHeadingUp,
      cameraMode: cameraMode ?? this.cameraMode,
      recenterTrigger: recenterTrigger ?? this.recenterTrigger,
      cameraCommand: cameraCommand ?? this.cameraCommand,
      compassAvailable: compassAvailable ?? this.compassAvailable,
    );
  }
}

// ── Notifier ──────────────────────────────────────────────────────────────────

class MapNavigationNotifier extends StateNotifier<MapNavigationState> {
  final Ref ref;
  StreamSubscription? _compassSub;
  int _lastCompassEmitMs = 0;

  MapNavigationNotifier(this.ref) : super(MapNavigationState());

  /// Called when the user drags the map manually (camera gesture).
  ///
  /// Exits guided mode but must NOT move the camera: the user's drag owns the
  /// camera now, so [cameraCommand] is left untouched.
  void resetToOverview({bool byGesture = false}) {
    if (state.cameraMode == CameraMode.overview) return;
    _stopCompassListener();
    state = state.copyWith(
      cameraMode: CameraMode.overview,
      isHeadingUp: false,
      rotation: 0.0,
      tilt: 0.0,
      zoom: 17.0,
      cameraCommand: byGesture ? state.cameraCommand : state.cameraCommand + 1,
    );
  }

  // FAB tap — toggle between overview and guided.
  void toggleCameraMode() {
    if (state.cameraMode == CameraMode.overview) {
      final canCompass = FlutterCompass.events != null;
      state = state.copyWith(
        cameraMode: CameraMode.guided,
        isHeadingUp: canCompass,
        compassAvailable: canCompass,
        tilt: canCompass ? 35.0 : 0.0,
        zoom: 18.0,
        cameraCommand: state.cameraCommand + 1,
      );
      if (canCompass) _startCompassListener();
    } else {
      _stopCompassListener();
      state = state.copyWith(
        cameraMode: CameraMode.overview,
        isHeadingUp: false,
        rotation: 0.0,
        tilt: 0.0,
        zoom: 17.0,
        cameraCommand: state.cameraCommand + 1,
      );
    }
  }

  // Recenter button pressed — request a camera fit to both users (or self).
  void recenter() {
    state = state.copyWith(recenterTrigger: state.recenterTrigger + 1);
  }

  void _startCompassListener() {
    _stopCompassListener();
    final events = FlutterCompass.events;
    if (events == null) {
      state = state.copyWith(
        compassAvailable: false,
        isHeadingUp: false,
        rotation: 0.0,
        tilt: 0.0,
      );
      return;
    }
    _compassSub = events.listen(
      _onCompassEvent,
      onError: (_) {
        if (!mounted) return;
        state = state.copyWith(
          compassAvailable: false,
          isHeadingUp: false,
          rotation: 0.0,
          tilt: 0.0,
        );
        _stopCompassListener();
      },
      cancelOnError: false,
    );
  }

  void _onCompassEvent(CompassEvent event) {
    final rawHeading = event.heading;
    if (!mounted || rawHeading == null || !rawHeading.isFinite) return;
    if (state.cameraMode != CameraMode.guided || !state.isHeadingUp) return;

    // MapLibre's camera bearing is the direction the camera faces, clockwise
    // from north. Setting bearing = device heading puts the travel direction
    // at the top of the screen (previous code negated it, so east showed as
    // west and the map rotated the wrong way).
    final target = ((rawHeading % 360) + 360) % 360;
    final current = state.rotation;
    // Shortest-path delta in (-180, 180].
    final diff = (target - current + 540) % 360 - 180;
    if (diff.abs() < 0.5) return;

    // Compass sensors fire far faster than the map needs redrawing; throttle
    // emitted camera updates to ~12 Hz so smoothing never floods the camera.
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastCompassEmitMs < 80) return;
    _lastCompassEmitMs = now;

    // Low-pass filter: 15% smoothing toward the target bearing.
    final next = ((current + diff * 0.15) % 360 + 360) % 360;
    state = state.copyWith(rotation: next, compassAvailable: true);
  }

  void _stopCompassListener() {
    _compassSub?.cancel();
    _compassSub = null;
  }

  @override
  void dispose() {
    _stopCompassListener();
    super.dispose();
  }
}

// ── Provider ──────────────────────────────────────────────────────────────────

final mapNavigationProvider =
    StateNotifierProvider<MapNavigationNotifier, MapNavigationState>(
      (ref) => MapNavigationNotifier(ref),
    );
