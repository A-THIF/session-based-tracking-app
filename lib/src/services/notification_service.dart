// lib/src/services/notification_service.dart
//
// Real-time participant event notification system.
// Provides toast notifications for participant lifecycle events.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  /// Shows a participant event notification
  void showParticipantNotification({
    required BuildContext context,
    required String title,
    required String message,
    required NotificationType type,
    Duration duration = const Duration(seconds: 3),
  }) {
    if (!context.mounted) return;

    final color = _getColorForType(type);
    final icon = _getIconForType(type);

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: color,
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                  Text(
                    message,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF1E293B),
        duration: duration,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      ),
    );
  }

  /// Shows a network status notification
  void showNetworkNotification({
    required BuildContext context,
    required bool isConnected,
  }) {
    if (!context.mounted) return;

    final title = isConnected ? 'Connected' : 'Disconnected';
    final message = isConnected 
        ? 'You are back online'
        : 'You lost connection. Reconnecting...';
    final type = isConnected ? NotificationType.connected : NotificationType.disconnected;

    showParticipantNotification(
      context: context,
      title: title,
      message: message,
      type: type,
      duration: const Duration(seconds: 2),
    );
  }

  /// Shows a participant join notification
  void showJoinNotification({
    required BuildContext context,
    required String participantName,
  }) {
    showParticipantNotification(
      context: context,
      title: 'Participant Joined',
      message: '$participantName joined the session',
      type: NotificationType.join,
    );
  }

  /// Shows a participant leave notification
  void showLeaveNotification({
    required BuildContext context,
    required String participantName,
  }) {
    showParticipantNotification(
      context: context,
      title: 'Participant Left',
      message: '$participantName left the session',
      type: NotificationType.leave,
    );
  }

  /// Shows a participant rejoin notification
  void showRejoinNotification({
    required BuildContext context,
    required String participantName,
  }) {
    showParticipantNotification(
      context: context,
      title: 'Participant Rejoined',
      message: '$participantName reconnected to the session',
      type: NotificationType.rejoin,
    );
  }

  /// Shows an approval notification
  void showApprovalNotification({
    required BuildContext context,
    required bool isApproved,
  }) {
    final title = isApproved ? 'Approved!' : 'Request Denied';
    final message = isApproved 
        ? 'You can now participate in the session'
        : 'Your join request was denied';
    final type = isApproved ? NotificationType.approved : NotificationType.rejected;

    showParticipantNotification(
      context: context,
      title: title,
      message: message,
      type: type,
      duration: const Duration(seconds: 4),
    );
  }

  /// Shows a session notification
  void showSessionNotification({
    required BuildContext context,
    required String title,
    required String message,
    required NotificationType type,
  }) {
    showParticipantNotification(
      context: context,
      title: title,
      message: message,
      type: type,
      duration: const Duration(seconds: 4),
    );
  }

  Color _getColorForType(NotificationType type) {
    switch (type) {
      case NotificationType.join:
        return const Color(0xFF4ECDC4);
      case NotificationType.leave:
        return const Color(0xFFFF8C42);
      case NotificationType.rejoin:
        return const Color(0xFF00E676);
      case NotificationType.approved:
        return const Color(0xFF00E676);
      case NotificationType.rejected:
        return Colors.redAccent;
      case NotificationType.disconnected:
        return const Color(0xFFFFB74D);
      case NotificationType.connected:
        return const Color(0xFF00E676);
      case NotificationType.error:
        return Colors.redAccent;
      case NotificationType.info:
        return const Color(0xFF7A9BC0);
    }
  }

  IconData _getIconForType(NotificationType type) {
    switch (type) {
      case NotificationType.join:
        return Icons.person_add_rounded;
      case NotificationType.leave:
        return Icons.person_remove_rounded;
      case NotificationType.rejoin:
        return Icons.refresh_rounded;
      case NotificationType.approved:
        return Icons.verified_rounded;
      case NotificationType.rejected:
        return Icons.block_rounded;
      case NotificationType.disconnected:
        return Icons.wifi_off_rounded;
      case NotificationType.connected:
        return Icons.wifi_rounded;
      case NotificationType.error:
        return Icons.error_rounded;
      case NotificationType.info:
        return Icons.info_rounded;
    }
  }
}

enum NotificationType {
  join,
  leave,
  rejoin,
  approved,
  rejected,
  disconnected,
  connected,
  error,
  info,
}

/// Provider for notification service
final notificationServiceProvider = Provider<NotificationService>((ref) {
  return NotificationService();
});