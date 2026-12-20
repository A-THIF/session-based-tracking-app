import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/session_model.dart';
import '../providers/session_provider.dart';
import '../providers/tracking_provider.dart';
import '../providers/map_navigation_provider.dart';
import '../providers/map_theme_provider.dart';
import '../services/background_tracking.dart';
import '../services/notification_service.dart';
import '../widgets/tracking/map_view_widget.dart';
import '../widgets/proximity_info_widget.dart';
import '../widgets/recenter_fab.dart';
import '../widgets/end_session_button.dart';
import '../widgets/leave_session_button.dart';
import '../widgets/participant_management_panel.dart';
import '../theme/trace_colors.dart';
import '../theme/trace_typography.dart';
import 'spotlight_screen.dart';
import '../config/constants.dart';

class TrackingScreen extends ConsumerStatefulWidget {
  const TrackingScreen({super.key});
  @override
  ConsumerState<TrackingScreen> createState() => _TrackingScreenState();
}

class _TrackingScreenState extends ConsumerState<TrackingScreen> {
  BackgroundTracking? _backgroundTracking;
  bool _backgroundStarted = false;
  DateTime? _lastBackPress;

  /// Pending rejoin requests already surfaced to the host this screen.
  final Set<String> _shownRequests = {};

  @override
  void initState() {
    super.initState();
    Future.microtask(_maybeStartBackgroundService);
    Future.microtask(_refreshHostParticipants);
  }

  Future<void> _refreshHostParticipants() async {
    final session = ref.read(sessionProvider);
    if (session.isHost && session.status == SessionStatus.tracking) {
      await ref.read(sessionProvider.notifier).refreshParticipants();
    }
  }

  @override
  void dispose() {
    // Safety net: whatever route change tore this screen down, this device
    // must not keep collecting or publishing session locations afterwards.
    _backgroundTracking?.stop();
    super.dispose();
  }

  void _maybeStartBackgroundService() {
    final session = ref.read(sessionProvider);
    if (session.status == SessionStatus.tracking &&
        session.deviceId != null &&
        session.session != null &&
        !_backgroundStarted) {
      _backgroundStarted = true;
      _backgroundTracking = ref.read(backgroundTrackingProvider);
      _backgroundTracking!.start(
        sessionCode: session.session!.code,
        deviceId: session.deviceId!,
        backendUrl: AppConfig.baseUrl, // 🟢 Use the actual config
      );
    }
  }

  /// Host-only: ask for approval/denial of a guest who (re)joined mid-session.
  Future<void> _showApprovalDialog(Participant participant) async {
    if (!mounted) return;
    final approved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
        title: const Text(
          'Join request',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
        ),
        content: Text(
          '${participant.displayName} wants to join this session.',
          style: const TextStyle(color: Color(0xFF7A9BC0), fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              'Deny',
              style: TextStyle(color: Colors.redAccent),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Approve',
              style: TextStyle(color: Color(0xFF00E676)),
            ),
          ),
        ],
      ),
    );
    if (approved == null) return;
    final ok = await ref
        .read(sessionProvider.notifier)
        .approveParticipant(participant.deviceId, approve: approved);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not update the join request.'),
          backgroundColor: Color(0xFF1E293B),
        ),
      );
    }
  }

  /// Shows the participant management panel as a bottom sheet.
  void _showParticipantManagementPanel(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0F172A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.7,
        minChildSize: 0.5,
        maxChildSize: 0.9,
        expand: false,
        builder: (context, scrollController) {
          return Container(
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                Row(
                  children: [
                    const Text(
                      'Participants',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Color(0xFF7A9BC0),
                        size: 24,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: SingleChildScrollView(
                    controller: scrollController,
                    child: ParticipantManagementPanel(
                      participants: ref.read(sessionProvider).participants,
                      presentMembers: ref.read(sessionProvider).presentMembers,
                      isHost: ref.read(sessionProvider).isHost,
                      onParticipantAction: (deviceId, approve) {
                        ref.read(sessionProvider.notifier).approveParticipant(deviceId, approve: approve);
                      },
                      isCompact: true,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<bool> _onWillPop() async {
    final now = DateTime.now();
    if (_lastBackPress == null ||
        now.difference(_lastBackPress!) > const Duration(seconds: 2)) {
      _lastBackPress = now;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Press back again to exit')));
      return false;
    }
    ref.read(sessionProvider.notifier).cancelSession();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final trackingAsync = ref.watch(liveTrackingProvider);
    final peerName = session.presentMembers.isNotEmpty
        ? session.presentMembers.first
        : 'Peer';

    // Guest intercept: host killed the session remotely.
    ref.listen<SessionState>(sessionProvider, (_, next) {
      if (next.status == SessionStatus.terminated && mounted) {
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            backgroundColor: const Color(0xFF1E293B),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            title: const Text(
              'Session Ended',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
            ),
            content: const Text(
              'The host has ended this tracking session.',
              style: TextStyle(color: Color(0xFF7A9BC0), fontSize: 13),
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  Navigator.pop(ctx); // dismiss dialog first
                  await ref.read(sessionProvider.notifier).cancelSession();
                  if (context.mounted) {
                    ref.invalidate(liveTrackingProvider);
                    Navigator.of(context).popUntil((route) => route.isFirst);
                  }
                },
                child: const Text(
                  'OK',
                  style: TextStyle(color: TraceColors.neonTeal),
                ),
              ),
            ],
          ),
        );
      }
    });

    // Listen for participant events and show notifications
    ref.listen<SessionState>(sessionProvider, (previous, next) {
      final notificationService = ref.read(notificationServiceProvider);
      
      // Participant status changes for guests
      if (!next.isHost && previous?.participantStatus != next.participantStatus) {
        notificationService.showApprovalNotification(
          context: context,
          isApproved: next.participantStatus == 'approved',
        );
      }

      // Host notifications for participant events
      if (next.isHost) {
        final prevParticipants = previous?.participants ?? [];
        final currParticipants = next.participants;
        final prevMembers = previous?.presentMembers ?? [];
        final currMembers = next.presentMembers;

        // Check for new participants
        for (final curr in currParticipants) {
          if (!prevParticipants.any((p) => p.deviceId == curr.deviceId)) {
            if (curr.status == 'pending') {
              notificationService.showJoinNotification(
                context: context,
                participantName: curr.displayName,
              );
            } else if (curr.status == 'approved') {
              notificationService.showRejoinNotification(
                context: context,
                participantName: curr.displayName,
              );
            }
          }
        }

        // Check for participants who left
        for (final prev in prevParticipants) {
          if (!currParticipants.any((p) => p.deviceId == prev.deviceId)) {
            notificationService.showLeaveNotification(
              context: context,
              participantName: prev.displayName,
            );
          }
        }

        // Check for member disconnections
        if (currMembers.length < prevMembers.length && mounted) {
          notificationService.showLeaveNotification(
            context: context,
            participantName: 'A participant',
          );
        }

        // Show approval dialogs for pending requests
        for (final p in next.participants) {
          if (p.isPending && _shownRequests.add(p.deviceId)) {
            _showApprovalDialog(p);
          }
        }
      }
    });

    // Task 13: one-shot low battery snackbar.
    ref.listen<AsyncValue<TrackingData>>(liveTrackingProvider, (_, next) {
      final data = next.valueOrNull;
      if (data == null || !data.showBatteryWarning || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Low battery: Location updates slowed to conserve power.',
          ),
          backgroundColor: Color(0xFF1E293B),
          duration: Duration(seconds: 5),
        ),
      );
      // Clear the flag immediately so it only fires once.
      ref
          .read(liveTrackingProvider.notifier)
          .clearBatteryWarning();
    });

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final shouldPop = await _onWillPop();
        if (shouldPop && mounted) Navigator.of(context).pop();
      },
      child: trackingAsync.when(
        loading: () =>
            const Scaffold(body: Center(child: CircularProgressIndicator())),
        error: (err, _) => Scaffold(body: Center(child: Text('Error: $err'))),
        data: (data) {
          final theme = ref.watch(mapThemeProvider);
          return Scaffold(
            backgroundColor: const Color(0xFF0F172A),
            body: Stack(
              children: [
                // 1. MAP
                MapViewWidget(
                  myPos: data.myPos,
                  peerPos: data.peerPos,
                  myHeading: data.myHeading,
                  peerHeading: data.peerHeading,
                  mySpeedKmh: data.mySpeedKmh,
                  peerSpeedKmh: data.peerSpeedKmh,
                  routePoints: data.routePoints,
                  routeIsFallback: data.isRouteFallback,
                  peerTimeout: data.isPeerTimeout,
                  isGpsLost: data.isGpsLost,
                  myUsername: session.username ?? 'Me',
                  peerName: peerName,
                  onGesture: () => ref
                      .read(mapNavigationProvider.notifier)
                      .resetToOverview(byGesture: true),
                ),

                // 2. PROXIMITY CARD
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 28,
                  child: ProximityInfoWidget(
                    distance: data.distanceLabel,
                    eta: data.etaLabel,
                    myName: session.username ?? 'Me',
                    peerName: peerName,
                    mySpeed: data.mySpeedKmh,
                    peerSpeed: data.peerSpeedKmh,
                    peerConnected: !data.isPeerTimeout,
                    isSpotlightActive:
                        data.isSpotlightActive, // 🟢 From Provider
                    onSpotlightToggle: () async {
                      // Trigger Ably via Provider
                      ref.read(liveTrackingProvider.notifier).toggleSpotlight();

                      if (!context.mounted) return;
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => SpotlightScreen(
                            color: const Color(0xFF4ECDC4),
                            username: session.username ?? 'Me',
                            distanceMeters: data.roadDistance,
                            isSelf: true,
                            onCancel: () {
                              ref
                                  .read(liveTrackingProvider.notifier)
                                  .toggleSpotlight();
                              Navigator.pop(context);
                            },
                            onFoundYou: () {},
                          ),
                        ),
                      );
                    },
                  ),
                ),

                // 3. ROUTE LOADING OVERLAY — Positioned.fill keeps it below FABs
                // IgnorePointer stops it eating touches once route arrives.
                Positioned.fill(
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 500),
                    opacity: data.routePoints.isEmpty ? 1.0 : 0.0,
                    child: IgnorePointer(
                      ignoring: data.routePoints.isNotEmpty,
                      child: Container(
                        color: Colors.black87,
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const CircularProgressIndicator(
                                color: TraceColors.neonTeal,
                                strokeWidth: 2.5,
                              ),
                              const SizedBox(height: 16),
                              Text(
                                'Calculating route...',
                                style: TraceTypography.bodyMedium.copyWith(
                                  color: Colors.white70,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

                // 4. RECENTER FAB — always above overlay
                const Positioned(
                  top: 52,
                  right: 16,
                  child: RecenterFab(),
                ),

                // 4b. MAP THEME TOGGLE — dark/light Geoapify style
                Positioned(
                  top: 112,
                  right: 16,
                  child: GestureDetector(
                    onTap: () => ref.read(mapThemeProvider.notifier).toggle(),
                    child: Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: TraceColors.neonTeal.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Icon(
                        theme == MapTheme.dark
                            ? Icons.light_mode_rounded
                            : Icons.dark_mode_rounded,
                        color: TraceColors.neonTeal,
                        size: 22,
                      ),
                    ),
                  ),
                ),

                // 4c. ROUTE FALLBACK NOTICE — visible when the line is only
                // a straight-line estimate, so it is never mistaken for a road.
                if (data.isRouteFallback && data.routePoints.isNotEmpty)
                  Positioned(
                    top: 116,
                    left: 16,
                    right: 76,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: const Color(0xFFFFB74D).withValues(alpha: 0.6),
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.warning_amber_rounded,
                              color: Color(0xFFFFB74D), size: 16),
                          SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              'Road route unavailable — showing straight-line estimate',
                              style: TextStyle(
                                color: Color(0xFFFFB74D),
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                // 5. ROLE-BASED SESSION BUTTON — always above overlay
                Positioned(
                  top: 52,
                  left: 16,
                  child: session.isHost
                      ? const EndSessionButton()
                      : const LeaveSessionButton(),
                ),

                // 5b. PARTICIPANT MANAGEMENT BUTTON — always above overlay
                Positioned(
                  top: 52,
                  right: 76,
                  child: FloatingActionButton.small(
                    onPressed: () {
                      _showParticipantManagementPanel(context);
                    },
                    backgroundColor: const Color(0xFF1E293B),
                    foregroundColor: const Color(0xFF4ECDC4),
                    child: const Icon(
                      Icons.people_alt_rounded,
                      size: 16,
                    ),
                  ),
                ),

                // 6. WAITING UI
                if (data.peerPos == null)
                  Positioned.fill(
                    child: Container(
                      color: Colors.black45,
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E293B),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: const Color(
                                0xFF4ECDC4,
                              ).withValues(alpha: 0.3),
                            ),
                          ),
                          child: Text(
                            'Waiting for $peerName signal...',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                // 7. PEER SPOTLIGHT OVERLAY
                if (data.isPeerSpotlighting)
                  Positioned.fill(
                    child: SpotlightScreen(
                      username: peerName,
                      color: const Color(0xFFFF8C42),
                      distanceMeters: data.roadDistance,
                      isSelf: false,
                      onCancel: () {},
                      onFoundYou: () => ref
                          .read(liveTrackingProvider.notifier)
                          .dismissPeerSpotlight(),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
