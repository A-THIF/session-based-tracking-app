import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:maplibre/maplibre.dart';

import '../../config/constants.dart';
import '../../providers/map_navigation_provider.dart';
import '../../providers/map_theme_provider.dart';
import '../../providers/tracking_provider.dart';
import 'map_marker_animator.dart';
import 'navigation_pointer.dart';
import '../route_polyline_widget.dart';

// ── MapViewWidget ─────────────────────────────────────────────────────────────

/// Renders the live tracking map with MapLibre over Geoapify vector tiles.
///
/// The style comes from our backend (`/map/style`), which keeps the Geoapify
/// key server-side and proxies the vector tiles. Labels appear progressively
/// as you zoom in because they are part of that vector style.
///
/// Camera ownership: this widget is the only owner of the camera.
/// - GPS updates only animate the markers, never the camera.
/// - The camera fits once when both positions are first known.
/// - Afterwards the camera moves only on explicit user actions: the FAB
///   (overview ↔ guided toggle), a recenter request, or compass heading
///   rotation while guided. A map drag exits guided mode without moving the
///   camera back.
class MapViewWidget extends ConsumerStatefulWidget {
  final LatLng? myPos;
  final double myAccuracy;
  final LatLng? peerPos;
  final Map<String, PeerState> peers;
  final String? selectedPeerId;
  final double myHeading;
  final double peerHeading;
  final double mySpeedKmh;
  final double peerSpeedKmh;
  final List<LatLng> routePoints;
  final bool routeIsFallback;
  final bool peerTimeout;
  final bool isGpsLost;
  final String myUsername;
  final String peerName;
  final VoidCallback onGesture;
  final ValueChanged<String>? onPeerTap;

  const MapViewWidget({
    super.key,
    required this.myPos,
    this.myAccuracy = 0,
    required this.peerPos,
    this.peers = const {},
    this.selectedPeerId,
    required this.myHeading,
    required this.peerHeading,
    this.mySpeedKmh = 0,
    this.peerSpeedKmh = 0,
    required this.routePoints,
    this.routeIsFallback = false,
    required this.peerTimeout,
    required this.isGpsLost,
    required this.myUsername,
    required this.peerName,
    required this.onGesture,
    this.onPeerTap,
  });

  @override
  ConsumerState<MapViewWidget> createState() => _MapViewWidgetState();
}

class _MapViewWidgetState extends ConsumerState<MapViewWidget>
    with TickerProviderStateMixin {
  MarkerAnimState? _myAnim;
  MarkerAnimState? _peerAnim;
  final Map<String, MarkerAnimState> _peerAnims = {};
  final Map<String, LatLng> _lastPeerPositions = {};

  LatLng? _lastMyPos;
  LatLng? _lastPeerPos;

  MapController? _controller;

  /// The initial fit runs exactly once per map instance.
  bool _initialFitDone = false;

  /// Last compass bearing pushed to the camera, to skip duplicate updates.
  double _lastAppliedRotation = 0;

  /// Converts the app's latlong2 coordinate to MapLibre's (longitude, latitude).
  Geographic _geo(LatLng pos) =>
      Geographic(lon: pos.longitude, lat: pos.latitude);

  @override
  void didUpdateWidget(covariant MapViewWidget oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.myPos != null) {
      if (_myAnim == null) {
        _myAnim = MarkerAnimState(vsync: this, initial: widget.myPos!);
        _lastMyPos = widget.myPos;
      } else if (widget.myPos != _lastMyPos) {
        _myAnim!.animateTo(widget.myPos!);
        _lastMyPos = widget.myPos;
      }
    }

    if (widget.peerPos != null) {
      if (_peerAnim == null) {
        _peerAnim = MarkerAnimState(vsync: this, initial: widget.peerPos!);
        _lastPeerPos = widget.peerPos;
      } else if (widget.peerPos != _lastPeerPos) {
        _peerAnim!.animateTo(widget.peerPos!);
        _lastPeerPos = widget.peerPos;
      }
    }

    // Sync per-peer marker animators for multi-user sessions.
    final activeIds = widget.peers.keys.toSet();
    final removedIds =
        _peerAnims.keys.where((id) => !activeIds.contains(id)).toList();
    for (final id in removedIds) {
      _peerAnims.remove(id)?.dispose();
      _lastPeerPositions.remove(id);
    }
    for (final entry in widget.peers.entries) {
      final id = entry.key;
      final pos = entry.value.position;
      if (!_peerAnims.containsKey(id)) {
        _peerAnims[id] = MarkerAnimState(vsync: this, initial: pos);
        _lastPeerPositions[id] = pos;
      } else if (_lastPeerPositions[id] != pos) {
        _peerAnims[id]!.animateTo(pos);
        _lastPeerPositions[id] = pos;
      }
    }

    // First moment both ends are known: fit the camera once. GPS updates
    // after this only animate markers.
    _maybeInitialFit();
  }

  @override
  void dispose() {
    _myAnim?.dispose();
    _peerAnim?.dispose();
    for (final anim in _peerAnims.values) {
      anim.dispose();
    }
    _peerAnims.clear();
    super.dispose();
  }

  /// Fits the camera to show both participants and the route between them.
  /// Accounts for the bottom info panel and top controls with appropriate
  /// padding.
  void _fitCameraToAll(LatLng myPos, LatLng? peerPos, List<LatLng> routePoints) {
    final controller = _controller;
    if (controller == null) return;

    final points = <Geographic>[
      _geo(myPos),
      if (peerPos != null) _geo(peerPos),
      ...widget.peers.values.map((p) => _geo(p.position)),
      ...routePoints.map(_geo),
    ];

    controller.moveCamera(
      CameraUpdate.points(
        points,
        padding: const EdgeInsets.only(
          top: 100, // top controls (recenter FAB, session button)
          bottom: 240, // bottom proximity card
          left: 40,
          right: 40,
        ),
        maxZoom: 18, // Don't zoom in too far
      ),
    );
  }

  /// Centers the camera on a single position (used when only one participant is available).
  void _centerOn(LatLng pos) {
    _controller?.moveCamera(
      CameraUpdate.position(center: _geo(pos), zoom: 17),
    );
  }

  /// Guided mode entry / recenter: lock the camera to self with the current
  /// navigation bearing, tilt and zoom.
  void _moveToGuided(MapNavigationState nav, LatLng myPos) {
    final controller = _controller;
    if (controller == null) return;
    controller.moveCamera(
      CameraUpdate.position(
        center: _geo(myPos),
        zoom: nav.zoom,
        bearing: nav.rotation,
        pitch: nav.tilt,
        // Keep the self puck clear of the bottom proximity card.
        padding: const EdgeInsets.only(bottom: 180),
      ),
    );
  }

  void _maybeInitialFit() {
    if (_initialFitDone) return;
    final controller = _controller;
    final my = widget.myPos;
    final peer = widget.peerPos;
    if (controller == null || my == null || (peer == null && widget.peers.isEmpty)) {
      return;
    }
    _initialFitDone = true;
    _fitCameraToAll(my, peer, widget.routePoints);
  }

  @override
  Widget build(BuildContext context) {
    // 1. Watch navigation state (rotation/tilt/zoom) and the map theme.
    final nav = ref.watch(mapNavigationProvider);
    final theme = ref.watch(mapThemeProvider);

    // 2. Camera moves only for explicit commands (FAB toggle / recenter), or
    //    for compass heading rotation while guided. Nothing here listens to
    //    GPS updates — those only animate markers via didUpdateWidget.
    ref.listen(mapNavigationProvider, (prev, next) {
      if (!mounted || prev == null) return;
      final controller = _controller;
      if (controller == null) return;

      final explicit =
          next.cameraCommand != prev.cameraCommand ||
          next.recenterTrigger != prev.recenterTrigger;

      if (explicit) {
        final selectedPeer = widget.selectedPeerId != null
            ? widget.peers[widget.selectedPeerId]
            : null;
        final guidedTarget = selectedPeer?.position ?? widget.peerPos ?? widget.myPos;
        if (next.cameraMode == CameraMode.guided && guidedTarget != null) {
          _moveToGuided(next, guidedTarget);
        } else if (widget.myPos != null &&
            (widget.peerPos != null || widget.peers.isNotEmpty)) {
          _fitCameraToAll(widget.myPos!, widget.peerPos, widget.routePoints);
        } else if (widget.myPos != null) {
          _centerOn(widget.myPos!);
        }
        _lastAppliedRotation = next.rotation;
        return;
      }

      // Compass-driven rotation: guided mode only, bearing change only.
      // A gesture-triggered overview reset never reaches this branch because
      // it does not increment cameraCommand and also switches the mode.
      if (next.cameraMode == CameraMode.guided &&
          next.isHeadingUp &&
          next.rotation != _lastAppliedRotation) {
        _lastAppliedRotation = next.rotation;
        controller.moveCamera(
          CameraUpdate.position(bearing: next.rotation),
        );
      }
    });

    final initialCenter =
        widget.myPos ?? widget.peerPos ?? const LatLng(13.0827, 80.2707);

    return MapLibreMap(
      // A theme switch swaps the style URL; keying the map forces a clean
      // style reload instead of mutating the old style in place.
      key: ValueKey(theme),
      options: MapOptions(
        style: MapStyle.url(AppConfig.mapStyleUrlForTheme(theme)),
        initCamera: CameraUpdate.position(center: _geo(initialCenter), zoom: 17),
        maxZoom: 20,
      ),
      onMapCreated: (controller) {
        _controller = controller;
        _initialFitDone = false;
        _lastAppliedRotation = 0;
        WidgetsBinding.instance.addPostFrameCallback((_) => _maybeInitialFit());
      },
      onCameraMoveStart: (event) {
        // A user gesture drops the camera out of guided mode; the gesture
        // owns the camera, so no camera command is issued.
        if (event.reason == CameraChangeReason.gesture) {
          widget.onGesture();
        }
      },
      layers: [
        if (widget.myPos != null && widget.myAccuracy > 0)
          CircleLayer(
            points: [
              Feature(
                geometry: Point(_geo(widget.myPos!)),
              ),
            ],
            color: Literal(const Color(0xFF4ECDC4).withValues(alpha: 0.14)),
            radius: Literal(widget.myAccuracy.clamp(6.0, 60.0).toDouble()),
            strokeColor: Literal(const Color(0xFF4ECDC4).withValues(alpha: 0.45)),
            strokeWidth: const Literal(1.5),
          ),
        if (widget.selectedPeerId != null && widget.routePoints.isNotEmpty)
          ...buildRoutePolylineLayers(
            widget.routePoints,
            isFallback: widget.routeIsFallback,
          ),
      ],
      children: [
        // Markers are Flutter widgets projected onto the map, so the existing
        // animated pucks keep working unchanged.
        AnimatedBuilder(
          animation: Listenable.merge([
            if (_myAnim != null) _myAnim!.controller,
            if (_peerAnim != null) _peerAnim!.controller,
            ..._peerAnims.values.map((a) => a.controller),
          ]),
          builder: (context, _) {
            return WidgetLayer(
              markers: [
                if (_myAnim != null)
                  _buildMarker(
                    pos: _myAnim!.animation.value,
                    type: PuckType.self,
                    label: widget.myUsername,
                    heading: nav.isHeadingUp ? 0 : widget.myHeading,
                    speedKmh: widget.mySpeedKmh,
                    // Task 12: isTimeout drives grey color on self-marker
                    isTimeout: widget.isGpsLost,
                  ),
                if (widget.peers.isNotEmpty)
                  ...widget.peers.values.map((peer) {
                    final anim = _peerAnims[peer.deviceId];
                    final pos = anim?.animation.value ?? peer.position;
                    return _buildMarker(
                      pos: pos,
                      type: PuckType.peer,
                      label: peer.name,
                      heading: peer.heading,
                      speedKmh: peer.speedKmh,
                      isTimeout: peer.isTimeout,
                      isSelected: peer.deviceId == widget.selectedPeerId,
                      customColor: Color(peer.colorValue),
                      onTap: widget.onPeerTap == null
                          ? null
                          : () => widget.onPeerTap!(peer.deviceId),
                    );
                  })
                else if (_peerAnim != null)
                  _buildMarker(
                    pos: _peerAnim!.animation.value,
                    type: PuckType.peer,
                    label: widget.peerName,
                    heading: widget.peerHeading,
                    speedKmh: widget.peerSpeedKmh,
                    isTimeout: widget.peerTimeout,
                  ),
              ],
            );
          },
        ),
        // Attribution comes from the style's sources (Geoapify / OSM /
        // OpenMapTiles). Lifted above the bottom proximity card so it stays
        // visible and tappable instead of being hidden underneath it.
        const SourceAttribution(
          keepExpanded: false,
          alignment: Alignment.bottomRight,
          padding: EdgeInsets.only(right: 10, bottom: 246),
        ),
      ],
    );
  }

  Marker _buildMarker({
    required LatLng pos,
    required PuckType type,
    required String label,
    required double heading,
    required double speedKmh,
    required bool isTimeout,
    bool isSelected = false,
    Color? customColor,
    VoidCallback? onTap,
  }) {
    final height = type == PuckType.peer ? 100.0 : 80.0;

    final puck = NavigationPuck(
      type: type,
      label: label,
      bearing: heading,
      isTimeout: isTimeout,
      speedKmh: speedKmh,
      isSelected: isSelected,
      customColor: customColor,
    );

    final widget = type == PuckType.peer
        ? AnimatedOpacity(
            duration: const Duration(milliseconds: 600),
            opacity: isTimeout ? 0.35 : 1.0,
            child: puck,
          )
        : puck;

    return Marker(
      point: _geo(pos),
      size: Size(80, height),
      // bottomCenter pins the tip of the peer pin to the exact coordinate.
      // self puck is a directional arrow — center anchor is correct for it.
      alignment: type == PuckType.peer
          ? Alignment.bottomCenter
          : Alignment.center,
      // Ghost effect: peer fades to 0.35 opacity when their signal times out.
      child: onTap != null
          ? GestureDetector(onTap: onTap, child: widget)
          : widget,
    );
  }
}
