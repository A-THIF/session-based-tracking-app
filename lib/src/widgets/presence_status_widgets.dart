// lib/src/widgets/presence_status_widgets.dart
//
// Presence status panels for WaitingRoomScreen.
//   HostMemberSection  — member list with green checkmarks + READY badges
//   GuestStatusSection — "Connected. Waiting for [host]…" with host tile

import 'package:flutter/material.dart';
import '../models/session_model.dart';

// ── HostApprovalSection ──────────────────────────────────────────────────────
// Shown on the host's waiting room: incoming requests with Approve / Deny
// actions, plus already-approved participants.

class HostApprovalSection extends StatelessWidget {
  final List<Participant> participants;
  final ValueChanged<String> onApprove;
  final ValueChanged<String> onReject;

  const HostApprovalSection({
    super.key,
    required this.participants,
    required this.onApprove,
    required this.onReject,
  });

  @override
  Widget build(BuildContext context) {
    final pending = participants.where((p) => p.isPending).toList();
    final approved = participants.where((p) => p.isApproved).toList();

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF1E3A5F)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.how_to_reg_rounded,
                  color: Color(0xFF7A9BC0), size: 16),
              SizedBox(width: 8),
              Text(
                'Join requests',
                style: TextStyle(
                  color: Color(0xFF7A9BC0),
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (pending.isEmpty && approved.isEmpty)
            const Text(
              'No one has joined yet.',
              style: TextStyle(color: Color(0xFF7A9BC0), fontSize: 13),
            ),
          ...pending.map(
            (p) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFB74D).withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.person_add_alt_1_rounded,
                        color: Color(0xFFFFB74D), size: 17),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      p.displayName,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  _ApprovalButton(
                    label: 'DENY',
                    color: Colors.redAccent,
                    onTap: () => onReject(p.deviceId),
                  ),
                  const SizedBox(width: 8),
                  _ApprovalButton(
                    label: 'APPROVE',
                    color: const Color(0xFF00E676),
                    onTap: () => onApprove(p.deviceId),
                  ),
                ],
              ),
            ),
          ),
          if (approved.isNotEmpty) ...[
            if (pending.isNotEmpty) const SizedBox(height: 6),
            ...approved.map(
              (p) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: const Color(0xFF00C853).withValues(alpha: 0.12),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.check_rounded,
                          color: Color(0xFF00E676), size: 18),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        p.displayName,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: const Color(0xFF00C853).withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'APPROVED',
                        style: TextStyle(
                          color: Color(0xFF00E676),
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ApprovalButton extends StatelessWidget {
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _ApprovalButton({
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.5)),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.8,
          ),
        ),
      ),
    );
  }
}

// ── GuestApprovalBanner ──────────────────────────────────────────────────────

class GuestApprovalBanner extends StatelessWidget {
  /// pending | approved | rejected | none
  final String status;

  const GuestApprovalBanner({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
    final rejected = status == 'rejected';
    final approved = status == 'approved';
    final color = rejected
        ? Colors.redAccent
        : approved
            ? const Color(0xFF00E676)
            : const Color(0xFFFFB74D);
    final icon = rejected
        ? Icons.block_rounded
        : approved
            ? Icons.verified_rounded
            : Icons.hourglass_top_rounded;
    final message = rejected
        ? 'The host declined your join request.'
        : approved
            ? 'You are approved. Waiting for the host to start tracking…'
            : 'Waiting for the host to approve you…';

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── HostMemberSection ─────────────────────────────────────────────────────────

class HostMemberSection extends StatelessWidget {
  final List<String> members;

  const HostMemberSection({super.key, required this.members});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF1E3A5F)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Header count ───────────────────────────────────────────────
          Row(
            children: [
              const Icon(
                Icons.people_alt_rounded,
                color: Color(0xFF7A9BC0),
                size: 16,
              ),
              const SizedBox(width: 8),
              Text(
                members.isEmpty
                    ? 'No one has joined yet'
                    : '${members.length} peer${members.length > 1 ? 's' : ''} connected',
                style: const TextStyle(
                  color: Color(0xFF7A9BC0),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),

          // ── Member rows ────────────────────────────────────────────────
          if (members.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Divider(color: Color(0xFF1E3A5F), height: 1),
            const SizedBox(height: 14),
            ...members.map(
              (name) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    // Green checkmark avatar
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: const Color(0xFF00C853).withValues(alpha: 0.12),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.check_rounded,
                        color: Color(0xFF00E676),
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        name,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    // READY badge
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF00C853).withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'READY',
                        style: TextStyle(
                          color: Color(0xFF00E676),
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ── GuestStatusSection ────────────────────────────────────────────────────────

class GuestStatusSection extends StatelessWidget {
  /// Other members visible to the guest — first entry is treated as the host.
  final List<String> members;

  const GuestStatusSection({super.key, required this.members});

  @override
  Widget build(BuildContext context) {
    final hostName = members.isNotEmpty ? members.first : null;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: const Color(0xFF4ECDC4).withValues(alpha: 0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Connected pill ─────────────────────────────────────────────
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: const BoxDecoration(
                  color: Color(0xFF00E676),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
              const Text(
                'Connected.',
                style: TextStyle(
                  color: Color(0xFF00E676),
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // ── Status message ─────────────────────────────────────────────
          Text(
            hostName != null
                ? 'Waiting for $hostName to start tracking…'
                : 'Waiting for the Host to start tracking…',
            style: const TextStyle(
              color: Color(0xFF7A9BC0),
              fontSize: 13,
              height: 1.5,
            ),
          ),

          // ── Host tile ──────────────────────────────────────────────────
          if (hostName != null) ...[
            const SizedBox(height: 14),
            const Divider(color: Color(0xFF1E3A5F), height: 1),
            const SizedBox(height: 14),
            Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: const Color(0xFF5AB9EA).withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.person_rounded,
                    color: Color(0xFF5AB9EA),
                    size: 18,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    hostName,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                // HOST badge
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF5AB9EA).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    'HOST',
                    style: TextStyle(
                      color: Color(0xFF5AB9EA),
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
