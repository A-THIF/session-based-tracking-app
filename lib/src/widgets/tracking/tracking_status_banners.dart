import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import '../../theme/trace_colors.dart';
import '../../theme/trace_typography.dart';

/// Non-blocking status banners shown on [TrackingScreen] below the top controls.
///
/// Wrapped in [IgnorePointer] with no full-screen scrim so the map, End/Leave
/// session button, Recenter FAB, theme toggle, and participant management
/// controls always remain visible and tappable.
class TrackingStatusOverlays extends StatelessWidget {
  final bool isDisconnected;
  final LatLng? myPos;
  final LatLng? peerPos;
  final List<LatLng> routePoints;
  final String peerName;

  const TrackingStatusOverlays({
    super.key,
    required this.isDisconnected,
    required this.myPos,
    required this.peerPos,
    required this.routePoints,
    required this.peerName,
  });

  bool get showWaitingForPeer => peerPos == null;
  bool get showWaitingForSelfGps =>
      peerPos != null && myPos == null && routePoints.isEmpty;
  bool get showCalculatingRoute =>
      peerPos != null && myPos != null && routePoints.isEmpty;

  @override
  Widget build(BuildContext context) {
    final banners = <Widget>[
      if (isDisconnected)
        const _StatusBanner(
          icon: Icons.wifi_off_rounded,
          accentColor: Color(0xFFFFB74D),
          text: 'Connection lost — reconnecting…',
          showSpinner: false,
        ),
      if (showWaitingForPeer)
        _StatusBanner(
          icon: Icons.radar_rounded,
          accentColor: TraceColors.neonTeal,
          text: 'Waiting for $peerName signal...',
          showSpinner: true,
        )
      else if (showWaitingForSelfGps)
        const _StatusBanner(
          icon: Icons.gps_not_fixed_rounded,
          accentColor: TraceColors.neonTeal,
          text: 'Waiting for your GPS signal...',
          showSpinner: true,
        )
      else if (showCalculatingRoute)
        const _StatusBanner(
          icon: Icons.alt_route_rounded,
          accentColor: TraceColors.neonTeal,
          text: 'Calculating route...',
          showSpinner: true,
        ),
    ];

    if (banners.isEmpty) return const SizedBox.shrink();

    return Positioned(
      top: 172,
      left: 16,
      right: 16,
      child: IgnorePointer(
        ignoring: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < banners.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              banners[i],
            ],
          ],
        ),
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  final IconData icon;
  final Color accentColor;
  final String text;
  final bool showSpinner;

  const _StatusBanner({
    required this.icon,
    required this.accentColor,
    required this.text,
    required this.showSpinner,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xE61E293B),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accentColor.withValues(alpha: 0.55)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showSpinner)
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                color: accentColor,
                strokeWidth: 2,
              ),
            )
          else
            Icon(icon, color: accentColor, size: 16),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              text,
              style: TraceTypography.bodyMedium.copyWith(
                color: showSpinner ? Colors.white : accentColor,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
