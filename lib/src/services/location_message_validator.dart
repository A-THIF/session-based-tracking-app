// lib/src/services/location_message_validator.dart
//
// TRC-05: Sender identity for location updates comes from Ably's
// authenticated `msg.clientId` (bound to the per-member Ably token), never
// from the payload's `deviceId` field, which any publisher can set.
//
// Pure Dart so the validation rules are unit-testable without Ably.

/// Validated inbound `location_update` packet.
class ValidatedLocationUpdate {
  /// Authenticated Ably clientId of the publisher.
  final String senderId;
  final double latitude;
  final double longitude;
  final double heading;
  final double speed;

  const ValidatedLocationUpdate({
    required this.senderId,
    required this.latitude,
    required this.longitude,
    required this.heading,
    required this.speed,
  });
}

const int _maxDeviceIdLength = 100;

/// Trims a clientId and rejects empty/overlong values (participants.device_id
/// is VARCHAR(100)). Returns '' when unusable.
String normalizeLocationSenderId(String? raw) {
  if (raw is! String) return '';
  final id = raw.trim();
  if (id.isEmpty || id.length > _maxDeviceIdLength) return '';
  return id;
}

/// Normalizes member ids for case-insensitive membership checks.
Set<String> normalizeMemberIds(Iterable<String> ids) => ids
    .map((id) => id.trim().toLowerCase())
    .where((id) => id.isNotEmpty)
    .toSet();

double? _finiteNumber(Object? value) {
  if (value is! num) return null;
  final number = value.toDouble();
  return number.isFinite ? number : null;
}

/// Missing optional numeric fields default to 0; present-but-malformed
/// values reject the whole packet.
double? _optionalFiniteNumber(Map<dynamic, dynamic> data, String key) {
  if (!data.containsKey(key) || data[key] == null) return 0.0;
  return _finiteNumber(data[key]);
}

/// Validates an inbound location update.
///
/// Returns null (reject) when:
/// - the authenticated sender identity is missing/malformed;
/// - the sender is this device (own echo);
/// - [authorizedMemberIds] is supplied and does not contain the sender;
/// - the payload is not a map or coordinates are missing/out of range;
/// - heading/speed are present but not finite numbers;
/// - the payload claims a `deviceId` that does not match the authenticated
///   sender (forged/mismatched identity).
ValidatedLocationUpdate? validateLocationUpdateMessage({
  required String? authenticatedClientId,
  required Object? data,
  required String selfDeviceId,
  Set<String>? authorizedMemberIds,
}) {
  final senderId = normalizeLocationSenderId(authenticatedClientId);
  if (senderId.isEmpty) return null;

  final normalizedSender = senderId.toLowerCase();
  if (normalizedSender == selfDeviceId.trim().toLowerCase()) return null;

  if (authorizedMemberIds != null &&
      !authorizedMemberIds.contains(normalizedSender)) {
    return null;
  }

  if (data is! Map) return null;

  // The payload's own deviceId is untrusted. If supplied it must agree with
  // the authenticated Ably clientId; a mismatch is a spoofing attempt.
  final claimedDeviceId = data['deviceId'];
  if (claimedDeviceId != null) {
    if (claimedDeviceId is! String) return null;
    final claimed = claimedDeviceId.trim();
    if (claimed.isNotEmpty && claimed.toLowerCase() != normalizedSender) {
      return null;
    }
  }

  final lat = _finiteNumber(data['lat']);
  final lng = _finiteNumber(data['lng']);
  if (lat == null || lng == null) return null;
  if (lat < -90 || lat > 90) return null;
  if (lng < -180 || lng > 180) return null;

  final heading = _optionalFiniteNumber(data, 'heading');
  final speed = _optionalFiniteNumber(data, 'speed');
  if (heading == null || speed == null) return null;

  return ValidatedLocationUpdate(
    senderId: senderId,
    latitude: lat,
    longitude: lng,
    heading: heading,
    speed: speed,
  );
}
