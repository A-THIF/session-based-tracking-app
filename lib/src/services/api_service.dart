import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/session_model.dart';
import '../config/constants.dart';
import 'user_service.dart';

class ApiService {
  ApiService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  final String _baseUrl = AppConfig.baseUrl;
  final UserService _userService = UserService();

  // The per-device session credential. Returned once by /session/create and
  // /session/join and never sent to other participants. Stored per session
  // code so the separate ApiService instances (session + Ably) agree.
  static const _tokenKeyPrefix = 'session_token_';

  // --- Identity Helpers ----------------------------------------------------

  Future<String> getDeviceId() async {
    // Returns the persistent UUID from storage
    final profile = await _userService.getUserProfile();
    return profile?.uuid ?? 'unknown_device';
  }

  Future<String> getDisplayName() async {
    final profile = await _userService.getUserProfile();
    return profile?.username ?? 'Guest';
  }

  // --- Session Credential --------------------------------------------------

  Future<String?> getSessionToken(String code) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString('$_tokenKeyPrefix$code');
    } catch (e) {
      debugPrint('Read session token failed: $e');
      return null;
    }
  }

  Future<void> _saveSessionToken(String code, String? token) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = '$_tokenKeyPrefix$code';
      if (token == null || token.isEmpty) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, token);
      }
    } catch (e) {
      debugPrint('Save session token failed: $e');
    }
  }

  /// Drops the credential for a finished session.
  Future<void> clearSessionToken(String code) => _saveSessionToken(code, null);

  Future<Map<String, String>> _headers(String code) async {
    final token = await getSessionToken(code);
    return {
      'Content-Type': 'application/json',
      if (token != null && token.isNotEmpty) 'x-session-token': token,
    };
  }

  // --- Session Management --------------------------------------------------

  Future<Map<String, dynamic>> createSession(int duration) async {
    try {
      final deviceId = await getDeviceId();
      final response = await _client.post(
        Uri.parse('$_baseUrl/session/create'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'duration': duration, 'deviceId': deviceId}),
      );
      final data = jsonDecode(response.body) as Map<String, dynamic>;

      final code = data['sessionCode'];
      final token = data['token'];
      if (code is String && token is String) {
        await _saveSessionToken(code, token);
      }
      return data;
    } catch (e) {
      debugPrint('Create Session Error: $e');
      return {'success': false, 'error': 'Connection failed'};
    }
  }

  Future<Session> joinSession(String code, String deviceId) async {
    final response = await _client.post(
      Uri.parse('$_baseUrl/session/join'),
      // A rejoin must present the credential already held for this session,
      // otherwise the backend refuses to rotate another device's token.
      headers: await _headers(code),
      body: jsonEncode({'code': code, 'deviceId': deviceId}),
    );

    final data = jsonDecode(response.body);

    if (response.statusCode == 200) {
      final token = data['token'];
      if (token is String) await _saveSessionToken(code, token);
      return Session.fromJson(data['session']);
    }

    throw Exception(data['error'] ?? data['message'] ?? 'Join failed');
  }

  Future<bool> endSession(String code, String deviceId) async {
    try {
      final headers = await _headers(code);
      if (!headers.containsKey('x-session-token')) {
        // Without the host credential the backend will (correctly) refuse,
        // so don't burn a request.
        debugPrint('End session skipped: no session credential');
        return false;
      }

      final response = await _client.post(
        Uri.parse('$_baseUrl/session/end'),
        headers: headers,
        body: jsonEncode({'code': code, 'deviceId': deviceId}),
      );
      if (response.statusCode == 200) {
        await clearSessionToken(code);
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('End session failed: $e');
      return false;
    }
  }

  // --- Tracking & Real-time ------------------------------------------------

  Future<Map<String, dynamic>> getAblyToken(String code) async {
    final deviceId = await getDeviceId();
    final headers = await _headers(code);

    final response = await _client.get(
      Uri.parse('$_baseUrl/auth?sessionCode=$code&clientId=$deviceId'),
      headers: headers,
    );

    final data = jsonDecode(response.body);

    if (data['success'] == true || data['token'] != null) {
      return data;
    }

    throw Exception("Ably Token generation failed");
  }

  // --- Session Details -----------------------------------------------------

  /// History is member-only: the request carries this device's UUID for
  /// scoping and the session credential for authorization.
  Future<Map<String, dynamic>> getSessionDetails(String code) async {
    try {
      final deviceId = await getDeviceId();
      final headers = await _headers(code);
      final uri = Uri.parse('$_baseUrl/session/$code').replace(
        queryParameters: {'deviceId': deviceId},
      );
      final response = await _client.get(uri, headers: headers);
      return jsonDecode(response.body);
    } catch (e) {
      debugPrint('Get session details failed: $e');
      return {'success': false, 'error': 'Could not fetch session info'};
    }
  }

  // --- Utility & Logging ---------------------------------------------------

  Future<void> sendRemoteLog(
    String event,
    String sessionId,
    String message,
  ) async {
    try {
      await _client.post(
        Uri.parse('$_baseUrl/session/audit/log'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'event': event,
          'session': sessionId,
          'message': message,
          'device': await getDeviceId(),
          'timestamp': DateTime.now().toIso8601String(),
        }),
      );
    } catch (e) {
      debugPrint('Remote log failed: $e');
    }
  }
}
