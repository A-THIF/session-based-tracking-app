// lib/src/services/session_control.dart
//
// F-02: pure helpers for authoritative lifecycle control events.
//
// Lifecycle events (`session_state`, `participant_status`) are published only
// by the backend (TRC-01). Both the UI isolate and the background location
// isolate must treat them as stop signals so a rejected/left guest or an
// ended session stops GPS publishing immediately instead of waiting for the
// short-lived Ably token to expire.

/// Participant statuses that permanently revoke access for this session.
const Set<String> terminalParticipantStatuses = {'rejected', 'left'};

/// Returns true when a backend lifecycle message means this device must stop
/// publishing and tear down realtime tracking immediately.
bool isTerminalLifecycleMessage({
  required String? name,
  required Object? data,
  required String deviceId,
}) {
  if (data is! Map) return false;

  if (name == 'session_state') {
    return data['state'] == 'ended';
  }

  if (name == 'participant_status') {
    final self = deviceId.trim().toLowerCase();
    if (self.isEmpty) return false;
    final target = (data['deviceId'] ?? '').toString().trim().toLowerCase();
    if (target != self) return false;
    final status = (data['status'] ?? '').toString().trim().toLowerCase();
    return terminalParticipantStatuses.contains(status);
  }

  return false;
}

/// HTTP statuses from `/auth` that prove this device's access is gone
/// (removed participant, left participant, ended/expired session). Transient
/// failures (network errors, 5xx, 429) must not stop tracking by themselves.
bool isPermanentAuthDeniedStatus(int statusCode) =>
    statusCode == 401 ||
    statusCode == 403 ||
    statusCode == 404 ||
    statusCode == 410;

/// Thrown inside the background isolate when `/auth` denies this device
/// permanently, so token renewal stops GPS/Ably instead of retrying forever.
class BackgroundAuthDenied implements Exception {
  final int statusCode;

  const BackgroundAuthDenied(this.statusCode);

  @override
  String toString() => 'BackgroundAuthDenied(HTTP $statusCode)';
}
