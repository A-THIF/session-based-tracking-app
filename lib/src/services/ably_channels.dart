// lib/src/services/ably_channels.dart
//
// Central channel naming + access helpers so lifecycle traffic and peer
// location traffic can never be confused.
//
// - Lifecycle channel: `session_<code>` carries `session_state` and
//   `participant_status` events plus presence. Pending guests may subscribe
//   here so they can react to approval/start.
// - Location channel: `session_<code>_location` carries `location_update`
//   and `spotlight` events. Only hosts and approved guests hold capabilities
//   for it; pending/disconnected guests receive no capability from the
//   backend token, and the client also refuses to touch this channel unless
//   it holds publish access.

const String locationChannelSuffix = '_location';

String lifecycleChannelName(String sessionCode) => 'session_$sessionCode';

String locationChannelName(String sessionCode) =>
    'session_$sessionCode$locationChannelSuffix';

/// Returns the location channel name only when this client is allowed to use
/// it (host/approved with publish capability). Pending or disconnected guests
/// get null so they neither subscribe to nor publish on the location channel.
String? locationChannelForAccess(
  String sessionCode, {
  required bool canPublish,
}) {
  if (!canPublish) return null;
  return locationChannelName(sessionCode);
}
