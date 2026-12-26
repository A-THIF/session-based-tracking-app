import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import '../models/session_model.dart';
import '../providers/session_provider.dart';
import '../providers/tracking_provider.dart';
import '../providers/map_navigation_provider.dart';
import '../providers/map_theme_provider.dart';
import '../providers/user_provider.dart';
import '../services/api_service.dart';
import '../services/background_tracking.dart';
import '../services/notification_service.dart';
import '../widgets/tracking/map_view_widget.dart';
import '../widgets/tracking/tracking_status_banners.dart';
import '../widgets/proximity_info_widget.dart';
import '../widgets/recenter_fab.dart';
import '../widgets/end_session_button.dart';
import '../widgets/leave_session_button.dart';
import '../widgets/participant_management_panel.dart';
import '../theme/trace_colors.dart';
import 'spotlight_screen.dart';
import '../config/constants.dart';

class TrackingScreen extends ConsumerStatefulWidget {
  const TrackingScreen({super.key});
  @override
  ConsumerState<TrackingScreen> createState() => _TrackingScreenState();
}

class _TrackingScreenState extends ConsumerState<TrackingScreen>
    with WidgetsBindingObserver {
  BackgroundTracking? _backgroundTracking;
  StreamSubscription<Map<String, dynamic>?>? _bgPosSub;
  LatLng? _lastBgPos;
  double? _lastBgAccuracy;
  DateTime? _lastBackPress;

  /// Monotonic counter invalidating superseded foreground/background handovers.
  int _lifecycleSeq = 0;

  /// Pending rejoin requests already surfaced to the host this screen.
  final Set<String> _shownRequests = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _backgroundTracking = ref.read(backgroundTrackingProvider);
    _bgPosSub =
        FlutterBackgroundService().on('lastAcceptedPosition').listen((event) {
      if (event == null) return;
      final lat = (event['lat'] as num?)?.toDouble();
      final lng = (event['lng'] as num?)?.toDouble();
      final acc = (event['accuracy'] as num?)?.toDouble();
      if (lat != null && lng != null) {
        _lastBgPos = LatLng(lat, lng);
        _lastBgAccuracy = acc;
      }
    });
    Future.microtask(_ensureInitialPublisherOwner);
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
    _lifecycleSeq++;
    _bgPosSub?.cancel();
    _bgPosSub = null;
    WidgetsBinding.instance.removeObserver(this);
    // Safety net: whatever route change tore this screen down, this device
    // must not keep collecting or publishing session locations afterwards.
    _backgroundTracking?.stop();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    switch (state) {
      case AppLifecycleState.resumed:
        _activateForegroundPublisher();
        break;
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _activateBackgroundPublisher();
        break;
      case AppLifecycleState.inactive:
        // Transient (notification shade / app switcher); keep current owner.
        break;
    }
  }

  Future<void> _ensureInitialPublisherOwner() async {
    if (!mounted) return;
    // Android 12/14+: start the foreground service while the app is visible
    // (in standby, not publishing) so pausing never throws
    // ForegroundServiceStartNotAllowedException.
    await _backgroundTracking?.ensureStarted();
    if (!mounted) return;
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      await _activateBackgroundPublisher();
    } else {
      await _activateForegroundPublisher();
    }
  }

  /// Ensures foreground is the sole publisher: pauses background publishing
  /// (keeping the Android 12/14+ service alive in standby), then enables
  /// foreground publishing seeded with the background's last accepted fix.
  Future<void> _activateForegroundPublisher() async {
    final seq = ++_lifecycleSeq;
    await _backgroundTracking?.pause();
    if (!mounted || seq != _lifecycleSeq) return;
    if (ref.read(sessionProvider).status != SessionStatus.tracking) return;
    ref.read(liveTrackingProvider.notifier).setForegroundPublishing(
          true,
          seedPosition: _lastBgPos,
          seedAccuracy: _lastBgAccuracy,
        );
  }

  /// Ensures background is the sole publisher: stops foreground first, then
  /// tells the already-running background service to publish, seeded with
  /// the foreground's last accepted fix.
  Future<void> _activateBackgroundPublisher() async {
    final seq = ++_lifecycleSeq;
    final lastData = ref.read(liveTrackingProvider).valueOrNull;
    final seedPos = lastData?.myPos;
    final seedAcc = lastData?.myAccuracy;
    ref.read(liveTrackingProvider.notifier).setForegroundPublishing(false);

    final session = ref.read(sessionProvider);
    if (session.status != SessionStatus.tracking ||
        session.deviceId == null ||
        session.session == null) {
      return;
    }
    final code = session.session!.code;
    final deviceId = session.deviceId!;
    final token = await ApiService().getSessionToken(code);
    if (!mounted || seq != _lifecycleSeq) return;
    final current = ref.read(sessionProvider);
    if (current.status != SessionStatus.tracking) return;
    await _backgroundTracking?.start(
      sessionCode: code,
      deviceId: deviceId,
      backendUrl: AppConfig.baseUrl,
      sessionToken: token,
      initialLat: seedPos?.latitude,
      initialLng: seedPos?.longitude,
      initialAccuracy: seedAcc,
    );
  }

  /// Host-only: ask for approval/denial of a guest who (re)joined mid-session.
  Future<void> _showApprovalDialog(Participant participant) async {
    if (!mounted) return;
    if (ref.read(sessionProvider).isApproving(participant.deviceId)) return;

    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ParticipantApprovalDialog(participant: participant),
    );
    if (ok == false && mounted) {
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
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0F172A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => ParticipantManagementSheet(
        onActionError: () {
          if (!mounted) return;
          ScaffoldMessenger.of(this.context).showSnackBar(
            const SnackBar(
              content: Text('Could not update the participant status.'),
              backgroundColor: Color(0xFF1E293B),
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
    final myDisplayName =
        ref.watch(userProvider).valueOrNull?.username ??
        session.username ??
        'Me';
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
            content: Text(
              next.participantStatus == 'rejected'
                  ? 'The host has removed you from this tracking session.'
                  : 'The host has ended this tracking session.',
              style: const TextStyle(color: Color(0xFF7A9BC0), fontSize: 13),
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
      
      // Connection-state transitions: distinct offline / back-online notices.
      if (previous != null &&
          next.session != null &&
          next.status != SessionStatus.terminated) {
        if (previous.status != SessionStatus.disconnected &&
            next.status == SessionStatus.disconnected) {
          notificationService.showNetworkNotification(
            context: context,
            isConnected: false,
          );
        } else if (previous.status == SessionStatus.disconnected &&
            (next.status == SessionStatus.tracking ||
                next.status == SessionStatus.waiting)) {
          notificationService.showNetworkNotification(
            context: context,
            isConnected: true,
          );
        }
      }

      // Participant status changes for guests (distinct messages per status)
      if (!next.isHost &&
          previous?.participantStatus != next.participantStatus &&
          next.status != SessionStatus.terminated) {
        notificationService.showGuestStatusNotification(
          context: context,
          status: next.participantStatus,
        );
      }

      // Surface connection / token upgrade / lifecycle errors explicitly
      if (next.errorMessage != null &&
          next.errorMessage != previous?.errorMessage &&
          mounted) {
        notificationService.showErrorNotification(
          context: context,
          message: next.errorMessage!,
        );
        ref.read(sessionProvider.notifier).clearError();
      }

      // Host notifications for participant events
      if (next.isHost) {
        final prevParticipants = previous?.participants ?? [];
        final currParticipants = next.participants;

        // Allow a guest who left and later re-joins (now pending again) to
        // surface a fresh join request dialog.
        _shownRequests.removeWhere(
          (id) => !currParticipants.any((p) => p.deviceId == id && p.isPending),
        );

        for (final curr in currParticipants) {
          Participant? prev;
          for (final p in prevParticipants) {
            if (p.deviceId == curr.deviceId) {
              prev = p;
              break;
            }
          }

          final becamePending =
              curr.isPending && (prev == null || !prev.isPending);
          if (becamePending) {
            notificationService.showJoinNotification(
              context: context,
              participantName: curr.displayName,
            );
            if (_shownRequests.add(curr.deviceId)) {
              _showApprovalDialog(curr);
            }
          } else if (prev == null && curr.isApproved) {
            notificationService.showRejoinNotification(
              context: context,
              participantName: curr.displayName,
            );
          } else if (prev != null && prev.status != curr.status) {
            if (curr.status == 'disconnected') {
              notificationService.showDisconnectNotification(
                context: context,
                participantName: curr.displayName,
              );
            } else if (curr.status == 'left') {
              notificationService.showLeaveNotification(
                context: context,
                participantName: curr.displayName,
              );
            } else if (curr.status == 'approved' &&
                prev.status == 'disconnected') {
              notificationService.showRejoinNotification(
                context: context,
                participantName: curr.displayName,
              );
            }
          }
        }

        // A pending request rejected/denied disappears from the list; that is
        // not a participant "leaving", so only notify for non-pending removals.
        for (final prev in prevParticipants) {
          if (prev.status == 'pending') continue;
          if (!currParticipants.any((p) => p.deviceId == prev.deviceId)) {
            notificationService.showLeaveNotification(
              context: context,
              participantName: prev.displayName,
            );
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
          final selectedPeer = data.selectedPeerId != null
              ? data.peers[data.selectedPeerId]
              : null;
          final displayPeerName = selectedPeer?.name ??
              (data.peers.isNotEmpty ? 'Select a person' : peerName);
          return Scaffold(
            backgroundColor: const Color(0xFF0F172A),
            body: Stack(
              children: [
                // 1. MAP
                MapViewWidget(
                  myPos: data.myPos,
                  myAccuracy: data.myAccuracy,
                  peerPos: data.peerPos,
                  peers: data.peers,
                  selectedPeerId: data.selectedPeerId,
                  myHeading: data.myHeading,
                  peerHeading: data.peerHeading,
                  mySpeedKmh: data.mySpeedKmh,
                  peerSpeedKmh: data.peerSpeedKmh,
                  routePoints: data.routePoints,
                  routeIsFallback: data.isRouteFallback,
                  peerTimeout: data.isPeerTimeout,
                  isGpsLost: data.isGpsLost,
                  myUsername: myDisplayName,
                  peerName: displayPeerName,
                  onPeerTap: (deviceId) => ref
                      .read(liveTrackingProvider.notifier)
                      .selectPeer(deviceId),
                  onGesture: () => ref
                      .read(mapNavigationProvider.notifier)
                      .resetToOverview(byGesture: true),
                ),

                // 2. PROXIMITY CARD (+ peer name list for overlapping markers)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 28,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (data.peers.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: data.peers.values.map((peer) {
                                final isSelected =
                                    peer.deviceId == data.selectedPeerId;
                                final dotColor = Color(peer.colorValue);
                                return Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: ChoiceChip(
                                    avatar: CircleAvatar(
                                      backgroundColor: dotColor,
                                      radius: 6,
                                    ),
                                    label: Text(
                                      peer.name,
                                      style: TextStyle(
                                        color: isSelected
                                            ? Colors.white
                                            : const Color(0xFFC1C6D5),
                                        fontWeight: isSelected
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        fontSize: 12,
                                      ),
                                    ),
                                    selected: isSelected,
                                    selectedColor:
                                        dotColor.withValues(alpha: 0.35),
                                    backgroundColor: const Color(0xFF1E293B),
                                    side: BorderSide(
                                      color: isSelected
                                          ? Colors.white
                                          : const Color(0xFF334155),
                                    ),
                                    onSelected: (_) => ref
                                        .read(liveTrackingProvider.notifier)
                                        .selectPeer(peer.deviceId),
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                        ),
                      ProximityInfoWidget(
                        distance: data.distanceLabel,
                        eta: data.etaLabel,
                        myName: myDisplayName,
                        peerName: displayPeerName,
                    mySpeed: data.mySpeedKmh,
                    peerSpeed: data.peerSpeedKmh,
                    peerConnected: !data.isPeerTimeout,
                    travelMode: data.travelMode,
                    onTravelModeChanged: (mode) => ref
                        .read(liveTrackingProvider.notifier)
                        .setTravelMode(mode),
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
                            username: myDisplayName,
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
                    ],
                  ),
                ),

                // 3. RECENTER FAB — always above non-blocking banners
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

                // 6. NON-BLOCKING STATUS BANNERS — positioned below top
                // controls and wrapped in IgnorePointer so the map and all
                // session/recenter/participant controls stay accessible.
                TrackingStatusOverlays(
                  isDisconnected: session.status == SessionStatus.disconnected,
                  myPos: data.myPos,
                  peerPos: data.peerPos,
                  routePoints: data.routePoints,
                  peerName: peerName,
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

/// Reactive modal bottom sheet body for [TrackingScreen] participant controls.
///
/// Watches [sessionProvider] directly so participant status updates and
/// in-flight approval spinners update while the sheet remains open.
class ParticipantManagementSheet extends ConsumerWidget {
  final VoidCallback? onActionError;

  const ParticipantManagementSheet({super.key, this.onActionError});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    return DraggableScrollableSheet(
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
                    participants: session.participants,
                    presentMembers: session.presentMembers,
                    isHost: session.isHost,
                    approvingDeviceIds: session.approvingDeviceIds,
                    onParticipantAction: (deviceId, approve) async {
                      final ok = await ref
                          .read(sessionProvider.notifier)
                          .approveParticipant(deviceId, approve: approve);
                      if (!ok) onActionError?.call();
                    },
                    isCompact: true,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Approval dialog that reflects in-flight approval state reactively and
/// disables both actions while a request for the same device is pending.
class ParticipantApprovalDialog extends ConsumerStatefulWidget {
  final Participant participant;

  const ParticipantApprovalDialog({super.key, required this.participant});

  @override
  ConsumerState<ParticipantApprovalDialog> createState() =>
      _ParticipantApprovalDialogState();
}

class _ParticipantApprovalDialogState
    extends ConsumerState<ParticipantApprovalDialog> {
  bool _submitting = false;
  bool? _pendingAction;

  Future<void> _submit(bool approve) async {
    final deviceId = widget.participant.deviceId;
    if (_submitting || ref.read(sessionProvider).isApproving(deviceId)) return;

    setState(() {
      _submitting = true;
      _pendingAction = approve;
    });

    final ok = await ref
        .read(sessionProvider.notifier)
        .approveParticipant(deviceId, approve: approve);

    if (!mounted) return;
    Navigator.pop(context, ok);
  }

  @override
  Widget build(BuildContext context) {
    final isApproving = ref.watch(
      sessionProvider.select((s) => s.isApproving(widget.participant.deviceId)),
    );
    final isBusy = _submitting || isApproving;

    return AlertDialog(
      backgroundColor: const Color(0xFF1E293B),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
      ),
      title: const Text(
        'Join request',
        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
      ),
      content: Text(
        '${widget.participant.displayName} wants to join this session.',
        style: const TextStyle(color: Color(0xFF7A9BC0), fontSize: 13),
      ),
      actions: [
        TextButton(
          onPressed: isBusy ? null : () => _submit(false),
          child: isBusy && _pendingAction == false
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.redAccent,
                  ),
                )
              : Text(
                  'Deny',
                  style: TextStyle(
                    color: isBusy ? Colors.grey : Colors.redAccent,
                  ),
                ),
        ),
        TextButton(
          onPressed: isBusy ? null : () => _submit(true),
          child: isBusy && (_pendingAction == true || _pendingAction == null)
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Color(0xFF00E676),
                  ),
                )
              : Text(
                  'Approve',
                  style: TextStyle(
                    color: isBusy ? Colors.grey : const Color(0xFF00E676),
                  ),
                ),
        ),
      ],
    );
  }
}
