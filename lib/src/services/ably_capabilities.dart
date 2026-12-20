// lib/src/services/ably_capabilities.dart
//
// Pure parsing helpers for Ably token capability data. Kept separate from the
// Ably plugin so tests and both isolates (UI + background) share the exact
// same fail-closed authorization rules.

/// Returns true only when the token response explicitly grants location
/// channel subscribe + publish capabilities.
///
/// Missing, malformed or incomplete capability data fails CLOSED: an older
/// backend that omits the field, a pending/disconnected guest whose
/// `locationCapabilities` is null/absent, or a malformed list all return false.
bool locationPublishAuthorizedFromToken(Map<String, dynamic> tokenData) {
  final raw = tokenData['locationCapabilities'];
  if (raw is! List) return false;
  if (raw.any((capability) => capability is! String)) return false;
  final caps = raw.cast<String>().toSet();
  return caps.contains('subscribe') && caps.contains('publish');
}
