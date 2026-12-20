// lib/src/widgets/participant_management_panel.dart
//
// Reusable participant management component for both Waiting Room and Tracking Screen.
// Shows participant list with approval controls and real-time status updates.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/session_model.dart';
import '../providers/session_provider.dart';

class ParticipantManagementPanel extends ConsumerWidget {
  final List<Participant> participants;
  final List<String> presentMembers;
  final bool isHost;
  final Function(String, bool) onParticipantAction;
  final bool isCompact;
  final Set<String>? approvingDeviceIds;

  const ParticipantManagementPanel({
    super.key,
    required this.participants,
    required this.presentMembers,
    required this.isHost,
    required this.onParticipantAction,
    this.isCompact = false,
    this.approvingDeviceIds,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Set<String> watchedInFlight = ref.watch(
      sessionProvider.select<Set<String>>((s) => s.approvingDeviceIds),
    );
    final inFlightIds = (approvingDeviceIds ?? watchedInFlight)
        .map((id) => id.trim().toLowerCase())
        .toSet();
    final pending = participants.where((p) => p.isPending).toList();
    final approved = participants.where((p) => p.isApproved).toList();
    final left = participants.where((p) => p.isLeft).toList();
    final disconnected = participants.where((p) => p.isDisconnected).toList();

    return Container(
      padding: EdgeInsets.all(isCompact ? 12 : 16),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF1E3A5F)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Row(
            children: [
              Icon(
                Icons.people_alt_rounded,
                color: const Color(0xFF7A9BC0),
                size: 16,
              ),
              const SizedBox(width: 8),
              Text(
                'Participants',
                style: TextStyle(
                  color: const Color(0xFF7A9BC0),
                  fontSize: isCompact ? 12 : 14,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1,
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF4ECDC4).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${participants.length}',
                  style: TextStyle(
                    color: const Color(0xFF4ECDC4),
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),

          if (!isCompact) const SizedBox(height: 16),

          // Status sections
          if (isHost && pending.isNotEmpty) ...[
            _buildPendingSection(pending, inFlightIds, context),
            if (approved.isNotEmpty || left.isNotEmpty || disconnected.isNotEmpty)
              const SizedBox(height: 12),
          ] else if (!isHost) ...[
            _buildGuestStatus(context, ref),
            const SizedBox(height: 12),
          ],

          if (approved.isNotEmpty) ...[
            _buildApprovedSection(approved, presentMembers, isCompact),
            if (left.isNotEmpty || disconnected.isNotEmpty)
              const SizedBox(height: 12),
          ],

          if (disconnected.isNotEmpty) ...[
            _buildDisconnectedSection(disconnected, isCompact),
            if (left.isNotEmpty)
              const SizedBox(height: 12),
          ],

          if (left.isNotEmpty) ...[
            _buildLeftSection(left, isCompact),
          ],

          // Connected peers section
          if (presentMembers.isNotEmpty && !isCompact) ...[
            const SizedBox(height: 16),
            _buildConnectedPeers(presentMembers),
          ],
        ],
      ),
    );
  }

  Widget _buildPendingSection(
    List<Participant> pending,
    Set<String> inFlightIds,
    BuildContext context,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.hourglass_top_rounded,
              color: const Color(0xFFFFB74D),
              size: 14,
            ),
            const SizedBox(width: 6),
            Text(
              'Pending Approval',
              style: TextStyle(
                color: const Color(0xFFFFB74D),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...pending.map((p) => _buildPendingParticipant(p, inFlightIds, context)),
      ],
    );
  }

  Widget _buildPendingParticipant(
    Participant participant,
    Set<String> inFlightIds,
    BuildContext context,
  ) {
    final isInFlight =
        inFlightIds.contains(participant.deviceId.trim().toLowerCase());
    
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: const Color(0xFFFFB74D).withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.person_add_alt_1_rounded,
              color: const Color(0xFFFFB74D),
              size: 14,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              participant.displayName,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ActionChip(
                label: 'Deny',
                color: Colors.redAccent,
                onTap: isInFlight ? null : () => onParticipantAction(participant.deviceId, false),
                isLoading: isInFlight,
              ),
              const SizedBox(width: 6),
              _ActionChip(
                label: 'Approve',
                color: const Color(0xFF00E676),
                onTap: isInFlight ? null : () => onParticipantAction(participant.deviceId, true),
                isLoading: isInFlight,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildApprovedSection(
    List<Participant> approved,
    List<String> presentMembers,
    bool isCompact,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.check_circle_rounded,
              color: const Color(0xFF00E676),
              size: 14,
            ),
            const SizedBox(width: 6),
            Text(
              'Approved',
              style: TextStyle(
                color: const Color(0xFF00E676),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...approved.map((p) => _buildApprovedParticipant(p, presentMembers, isCompact)),
      ],
    );
  }

  Widget _buildApprovedParticipant(
    Participant participant,
    List<String> presentMembers,
    bool isCompact,
  ) {
    final isOnline = presentMembers.any((m) => m.contains(participant.displayName));
    
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Container(
            width: isCompact ? 24 : 28,
            height: isCompact ? 24 : 28,
            decoration: BoxDecoration(
              color: isOnline 
                  ? const Color(0xFF00E676).withValues(alpha: 0.12)
                  : const Color(0xFF7A9BC0).withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(
              isOnline ? Icons.check_rounded : Icons.person_outline_rounded,
              color: isOnline ? const Color(0xFF00E676) : const Color(0xFF7A9BC0),
              size: isCompact ? 12 : 14,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              participant.displayName,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white,
                fontSize: isCompact ? 11 : 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (!isCompact)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: isOnline
                    ? const Color(0xFF00E676).withValues(alpha: 0.1)
                    : const Color(0xFF7A9BC0).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                isOnline ? 'ONLINE' : 'OFFLINE',
                style: TextStyle(
                  color: isOnline ? const Color(0xFF00E676) : const Color(0xFF7A9BC0),
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.5,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildDisconnectedSection(List<Participant> disconnected, bool isCompact) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.wifi_off_rounded,
              color: const Color(0xFFFF8C42),
              size: 14,
            ),
            const SizedBox(width: 6),
            Text(
              'Disconnected',
              style: TextStyle(
                color: const Color(0xFFFF8C42),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...disconnected.map((p) => _buildDisconnectedParticipant(p, isCompact)),
      ],
    );
  }

  Widget _buildDisconnectedParticipant(Participant participant, bool isCompact) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Container(
            width: isCompact ? 24 : 28,
            height: isCompact ? 24 : 28,
            decoration: BoxDecoration(
              color: const Color(0xFFFF8C42).withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.wifi_off_rounded,
              color: const Color(0xFFFF8C42),
              size: isCompact ? 12 : 14,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              participant.displayName,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white70,
                fontSize: isCompact ? 11 : 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Text(
            'Reconnecting...',
            style: TextStyle(
              color: const Color(0xFFFF8C42),
              fontSize: isCompact ? 9 : 10,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLeftSection(List<Participant> left, bool isCompact) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.logout_rounded,
              color: const Color(0xFF9CA3AF),
              size: 14,
            ),
            const SizedBox(width: 6),
            Text(
              'Left',
              style: TextStyle(
                color: const Color(0xFF9CA3AF),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...left.map((p) => _buildLeftParticipant(p, isCompact)),
      ],
    );
  }

  Widget _buildLeftParticipant(Participant participant, bool isCompact) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Container(
            width: isCompact ? 24 : 28,
            height: isCompact ? 24 : 28,
            decoration: BoxDecoration(
              color: const Color(0xFF9CA3AF).withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.logout_rounded,
              color: const Color(0xFF9CA3AF),
              size: isCompact ? 12 : 14,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              participant.displayName,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white54,
                fontSize: isCompact ? 11 : 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGuestStatus(BuildContext context, WidgetRef ref) {
    final session = ref.read(sessionProvider);
    String statusText = '';
    Color statusColor = const Color(0xFF7A9BC0);
    IconData statusIcon = Icons.info_rounded;

    if (session.participantStatus == 'approved') {
      statusText = 'Approved';
      statusColor = const Color(0xFF00E676);
      statusIcon = Icons.verified_rounded;
    } else if (session.participantStatus == 'pending') {
      statusText = 'Waiting for approval';
      statusColor = const Color(0xFFFFB74D);
      statusIcon = Icons.hourglass_top_rounded;
    } else if (session.participantStatus == 'rejected') {
      statusText = 'Rejected';
      statusColor = Colors.redAccent;
      statusIcon = Icons.block_rounded;
    } else if (session.participantStatus == 'left') {
      statusText = 'Left';
      statusColor = const Color(0xFF9CA3AF);
      statusIcon = Icons.logout_rounded;
    } else if (session.participantStatus == 'disconnected') {
      statusText = 'Disconnected';
      statusColor = const Color(0xFFFF8C42);
      statusIcon = Icons.wifi_off_rounded;
    }

    return Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: statusColor.withValues(alpha: 0.12),
            shape: BoxShape.circle,
          ),
          child: Icon(statusIcon, color: statusColor, size: 16),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Your Status',
                style: TextStyle(
                  color: const Color(0xFF7A9BC0),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                statusText,
                style: TextStyle(
                  color: statusColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildConnectedPeers(List<String> presentMembers) {
    return Row(
      children: [
        Icon(
          Icons.wifi_rounded,
          color: const Color(0xFF4ECDC4),
          size: 14,
        ),
        const SizedBox(width: 6),
        Text(
          '${presentMembers.length} connected',
          style: TextStyle(
            color: const Color(0xFF4ECDC4),
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _ActionChip extends StatelessWidget {
  final String label;
  final Color color;
  final VoidCallback? onTap;
  final bool isLoading;

  const _ActionChip({
    required this.label,
    required this.color,
    this.onTap,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: isLoading ? null : onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: (isLoading ? Colors.grey : color).withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: (isLoading ? Colors.grey : color).withValues(alpha: 0.4)),
        ),
        child: isLoading
            ? SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(color),
                ),
              )
            : Text(
                label,
                style: TextStyle(
                  color: color,
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.5,
                ),
              ),
      ),
    );
  }
}