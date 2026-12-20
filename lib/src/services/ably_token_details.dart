// lib/src/services/ably_token_details.dart
//
// Converts the backend `/auth` JSON payload into `ably.TokenDetails` while
// preserving Ably's documented metadata contract (epoch milliseconds for
// `expires`/`issued`, JSON-encoded string for `capability`, optional
// `clientId`). Shared by foreground and background Ably clients.

import 'dart:convert';
import 'package:ably_flutter/ably_flutter.dart' as ably;

int? _readPositiveEpochMs(Object? value) {
  if (value is int && value > 0) return value;
  if (value is num && value.isFinite && value > 0) return value.toInt();
  return null;
}

String? _readNonEmptyString(Object? value) {
  if (value is String && value.isNotEmpty) return value;
  return null;
}

String? _readCapabilityJson(Object? value) {
  if (value is String && value.isNotEmpty) return value;
  if (value is Map) return jsonEncode(value);
  return null;
}

/// Builds an [ably.TokenDetails] from the backend `/auth` response map.
///
/// Omits invalid/zero timestamps rather than sending `0` across the platform
/// channel (which Android's `AblyMessageCodec` would leave as primitive `0L`).
ably.TokenDetails buildAblyTokenDetails(Map<String, dynamic> tokenMap) {
  final token = _readNonEmptyString(tokenMap['token']);
  if (token == null) {
    throw Exception('Ably token is null or empty from API');
  }

  return ably.TokenDetails(
    token,
    expires: _readPositiveEpochMs(tokenMap['expires']),
    issued: _readPositiveEpochMs(tokenMap['issued']),
    capability: _readCapabilityJson(tokenMap['capability']),
    clientId: _readNonEmptyString(tokenMap['clientId']),
  );
}
