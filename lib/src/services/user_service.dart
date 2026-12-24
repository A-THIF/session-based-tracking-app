import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import '../models/user_model.dart';
import '../config/constants.dart'; // Make sure this matches your config path
import 'package:flutter/foundation.dart'; // 🟢 This defines debugPrint
import 'secure_store.dart';

class UserService {
  UserService({http.Client? client, SecureStore? secureStore})
      : _client = client ?? http.Client(),
        _store = secureStore ?? SecureStore.instance;

  final http.Client _client;
  final SecureStore _store;

  // Use your backend URL from AppConfig
  final String _baseUrl = AppConfig.baseUrl;

  // Server-issued proof of identity ownership (TRC-03). Returned once on
  // first registration; the server stores only its hash.
  static const _identityTokenKey = 'identity_token';

  Future<UserProfile?> getUserProfile() async {
    // F-05: profile (UUID + trace id) is stored in secure storage.
    final stored = await _store.read('user_profile');
    if (stored == null) return null;
    return UserProfile.fromJson(jsonDecode(stored));
  }

  Future<List<String>> fetchUsernameSuggestions() async {
  try {
    // 🟢 CHANGED: Removed /username/ from the path to match your backend routes
    final response = await _client.get(
      Uri.parse('$_baseUrl/user/suggestions'), 
    ).timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      return List<String>.from(data['suggestions']);
    }
    return [];
  } catch (e) {
    debugPrint("Shuffle error: $e");
    return [];
  }
}

  // lib/src/services/user_service.dart

Future<UserProfile> claimIdentity(String username) async {
  // 1. Get or Create UUID (F-05: stored in secure storage)
  String? uuid = await _store.read('user_uuid');
  if (uuid == null) {
    uuid = const Uuid().v4();
    await _store.write('user_uuid', uuid);
  }

  final storedIdentityToken = await _store.read(_identityTokenKey);

  // 2. Make the request. Updates to an existing identity must carry the
  // identity token issued at first registration; the UUID alone is public.
  final response = await _client.post(
    Uri.parse('$_baseUrl/user/identity'),
    headers: {
      'Content-Type': 'application/json',
      if (storedIdentityToken != null && storedIdentityToken.isNotEmpty)
        'x-identity-token': storedIdentityToken,
    },
    body: jsonEncode({'uuid': uuid, 'username': username}),
  ).timeout(const Duration(seconds: 10));

  final Map<String, dynamic> data;
  try {
    data = jsonDecode(response.body) as Map<String, dynamic>;
  } catch (_) {
    throw Exception('CLAIM_FAILED');
  }

  // 3. Check for Success
  if (response.statusCode == 200 && data['success'] == true) {
    final userMap = data['user'];
    final issuedToken = data['identityToken'];
    if (issuedToken is String && issuedToken.isNotEmpty) {
      await _store.write(_identityTokenKey, issuedToken);
    }

    // 🟢 CRITICAL CHANGE HERE: 
    // Your log says the backend returns 'id'. We must map it to 'uuid'.
    final profile = UserProfile(
      uuid: userMap['id'],         // Log shows: id: 'f817ec31...'
      username: userMap['username'],
      traceId: userMap['trace_id'],
    );

    // 4. Save and return
    await _store.write('user_profile', jsonEncode(profile.toJson()));
    return profile;
  } else {
    // This helps debug exactly what went wrong if it fails again
    debugPrint("Backend Error: status=${response.statusCode}");
    if (response.statusCode == 409) {
      throw Exception('USERNAME_TAKEN');
    }
    throw Exception('CLAIM_FAILED');
  }
}

  Future<void> sendPulse() async {
    final uuid = await _store.read('user_uuid');
    if (uuid == null) return;

    await _client.post(
      Uri.parse('$_baseUrl/user/pulse'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'uuid': uuid}),
    );
  }

  /// Deletes the user's identity on the backend first, then clears local
  /// secure storage. If the backend call fails, local credentials are kept.
  Future<void> resetIdentity() async {
    final profile = await getUserProfile();
    final uuid = await _store.read('user_uuid') ?? profile?.uuid;
    final token = await _store.read(_identityTokenKey);

    if (uuid == null || uuid.isEmpty) {
      await _clearLocalIdentity();
      return;
    }

    final response = await _client
        .delete(
          Uri.parse('$_baseUrl/user/identity'),
          headers: {
            'Content-Type': 'application/json',
            if (token != null && token.isNotEmpty) 'x-identity-token': token,
          },
          body: jsonEncode({'uuid': uuid}),
        )
        .timeout(const Duration(seconds: 10));

    Map<String, dynamic> data = const {};
    try {
      final parsed = jsonDecode(response.body);
      if (parsed is Map<String, dynamic>) data = parsed;
    } catch (_) {}

    if (response.statusCode == 200 && data['success'] == true) {
      await _clearLocalIdentity();
      return;
    }

    final serverMsg = data['error']?.toString();
    throw Exception(
      (serverMsg != null && serverMsg.isNotEmpty)
          ? serverMsg
          : 'Could not reset identity (HTTP ${response.statusCode})',
    );
  }

  Future<void> _clearLocalIdentity() async {
    await _store.delete('user_profile');
    await _store.delete('user_uuid');
    await _store.delete(_identityTokenKey);
  }
}
