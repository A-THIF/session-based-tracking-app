// lib/src/views/waiting_room_screen.dart
//
// Community 2 (Waiting): pure observer — zero Ably init here.
// SessionNotifier is the sole owner of the connection.
// Presence widgets live in lib/src/widgets/presence_status_widgets.dart.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/session_model.dart';
import '../providers/session_provider.dart';
import '../widgets/radar_animation_widget.dart';
import '../widgets/session_code_card.dart';
import '../widgets/start_tracking_button.dart';
import '../widgets/participant_management_panel.dart';
import '../services/notification_service.dart';
import 'tracking_screen.dart';

class WaitingRoomScreen extends ConsumerStatefulWidget {
  const WaitingRoomScreen({super.key});

  @override
  ConsumerState<WaitingRoomScreen> createState() => _WaitingRoomScreenState();
}

class _WaitingRoomScreenState extends ConsumerState<WaitingRoomScreen> {
  bool _hasNavigated = false;

  @override
  void initState() {
    super.initState();
    // Direct-entry paths (crash-recovery rejoin of an approved guest whose
    // session already started) can arrive here with tracking already active;
    // the ref.listen below only fires on future changes, so catch that here.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(sessionProvider).status == SessionStatus.tracking) {
        _navigateToTracking();
      }
    });
  }

  void _navigateToTracking() {
    if (_hasNavigated) return;
    _hasNavigated = true;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (_) => const TrackingScreen()),
    );
  }

  Future<void> _cancel(BuildContext context) async {
    final session = ref.read(sessionProvider);
    final notifier = ref.read(sessionProvider.notifier);
    if (session.isHost) {
      await notifier.cancelSession();
    } else {
      // Explicitly leave so the backend marks the request `left` and clears
      // the stored credential hash; otherwise this device could never prove
      // membership to rejoin the same session again.
      await notifier.leaveSession();
    }
    if (mounted) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final isHost = session.isHost;
    final code = session.session?.code ?? '------';
    final members = session.presentMembers;
    final approved = session.participants.where((p) => p.isApproved).toList();
    final hasApprovedPeer = approved.isNotEmpty;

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
            (next.status == SessionStatus.waiting ||
                next.status == SessionStatus.tracking)) {
          notificationService.showNetworkNotification(
            context: context,
            isConnected: true,
          );
        }
      }

      // Participant status changes (distinct messages; never map non-approved to Denied)
      if (previous?.participantStatus != next.participantStatus &&
          !next.isHost &&
          next.status != SessionStatus.terminated) {
        notificationService.showGuestStatusNotification(
          context: context,
          status: next.participantStatus,
        );
      }

      // Surface connection / start / upgrade errors explicitly
      if (next.errorMessage != null &&
          next.errorMessage != previous?.errorMessage) {
        notificationService.showErrorNotification(
          context: context,
          message: next.errorMessage!,
        );
        ref.read(sessionProvider.notifier).clearError();
      }

      // Participant notifications for host
      if (next.isHost) {
        final prevParticipants = previous?.participants ?? [];
        final currParticipants = next.participants;

        // New join requests, re-join requests (pending) and status transitions.
        for (final curr in currParticipants) {
          Participant? prev;
          for (final p in prevParticipants) {
            if (p.deviceId == curr.deviceId) {
              prev = p;
              break;
            }
          }
          if (prev == null) {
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
          } else if (prev.status != curr.status) {
            if (curr.status == 'pending') {
              notificationService.showJoinNotification(
                context: context,
                participantName: curr.displayName,
              );
            } else if (curr.status == 'disconnected') {
              notificationService.showDisconnectNotification(
                context: context,
                participantName: curr.displayName,
              );
            } else if (curr.status == 'left') {
              notificationService.showLeaveNotification(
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

      // Navigation and session termination
      if (next.status == SessionStatus.tracking) {
        _navigateToTracking();
      } else if (next.status == SessionStatus.terminated) {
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
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
              ),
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
                    Navigator.of(context).popUntil((route) => route.isFirst);
                  }
                },
                child: const Text(
                  'OK',
                  style: TextStyle(color: Color(0xFF4ECDC4)),
                ),
              ),
            ],
          ),
        );
      }
    });

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ── Top bar ────────────────────────────────────────────────
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'WAITING ROOM',
                    style: TextStyle(
                      color: Color(0xFF7A9BC0),
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 2,
                    ),
                  ),
                  GestureDetector(
                    onTap: () => _cancel(context),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.redAccent.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: Colors.redAccent.withValues(alpha: 0.4),
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.close_rounded,
                              color: Colors.redAccent, size: 14),
                          SizedBox(width: 5),
                          Text(
                            'CANCEL',
                            style: TextStyle(
                              color: Colors.redAccent,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 32),

              // ── Session code card ──────────────────────────────────────
              SessionCodeCard(code: code),

              const SizedBox(height: 28),

              // ── Radar animation ────────────────────────────────────────
              const SizedBox(height: 180, child: RadarAnimationWidget()),

              const SizedBox(height: 28),

              // ── Participant management ───────────────────────────────
              ParticipantManagementPanel(
                participants: session.participants,
                presentMembers: members,
                isHost: isHost,
                onParticipantAction: (deviceId, approve) => ref
                    .read(sessionProvider.notifier)
                    .approveParticipant(deviceId, approve: approve),
                isCompact: false,
              ),

              const SizedBox(height: 28),

              // ── Host: START TRACKING button ────────────────────────────
              if (isHost)
                StartTrackingButton(
                  hasPeer: hasApprovedPeer,
                  onTap: hasApprovedPeer
                      ? () => ref.read(sessionProvider.notifier).beginTracking()
                      : null,
                ),

              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }
}
