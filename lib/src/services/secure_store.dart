// lib/src/services/secure_store.dart
//
// F-05: single access point for sensitive TRACE values.
//
// Session bearer tokens, the user UUID, the server-issued identity token and
// the cached profile are stored in Android Keystore-backed secure storage
// (`flutter_secure_storage`) instead of plaintext SharedPreferences. Only
// non-sensitive metadata (for example the active session code used for rejoin)
// stays in SharedPreferences.
//
// Values written by older app versions lived in SharedPreferences under the
// same keys. On first read they are migrated to secure storage and the
// plaintext copy is removed. If secure storage is temporarily unavailable the
// legacy value is still returned (and kept) so the app remains functional
// instead of silently losing access.

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SecureStore {
  SecureStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static final SecureStore instance = SecureStore();

  final FlutterSecureStorage _storage;

  Future<String?> read(String key) async {
    try {
      final value = await _storage.read(key: key);
      if (value != null) {
        // Drop any stale plaintext copy left by an older app version.
        await _removeLegacy(key);
        return value;
      }
    } catch (e) {
      debugPrint('[SecureStore] secure read failed for $key: $e');
    }

    final legacy = await _readLegacy(key);
    if (legacy == null) return null;
    if (legacy.isEmpty) {
      await _removeLegacy(key);
      return null;
    }

    try {
      await _storage.write(key: key, value: legacy);
      await _removeLegacy(key);
    } catch (e) {
      debugPrint('[SecureStore] migration failed for $key: $e');
    }
    return legacy;
  }

  Future<void> write(String key, String value) async {
    await _storage.write(key: key, value: value);
    // Never keep a plaintext duplicate around after a successful write.
    await _removeLegacy(key);
  }

  Future<void> delete(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (e) {
      debugPrint('[SecureStore] secure delete failed for $key: $e');
    }
    await _removeLegacy(key);
  }

  Future<String?> _readLegacy(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(key);
    } catch (_) {
      return null;
    }
  }

  Future<void> _removeLegacy(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.containsKey(key)) {
        await prefs.remove(key);
      }
    } catch (_) {
      // Nothing to clean up.
    }
  }
}
