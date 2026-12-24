import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../models/session_model.dart';
import '../config/constants.dart';
import 'secure_store.dart';
import 'user_service.dart';

/// Preserves HTTP status and server message so callers can map auth/state
/// failures accurately instead of collapsing every error to one message.
class ApiException implements Exception {
  final String message;
  final int? statusCode;

  const ApiException(this.message, {this.statusCode});

  @override
  String toString() =>
      statusCode != null ? 'ApiException($statusCode): $message' : message;
}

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
      // F-05: credentials live in Keystore-backed secure storage, never
      // plaintext SharedPreferences.
      return await SecureStore.instance.read('$_tokenKeyPrefix$code');
    } catch (e) {
      debugPrint('Read session token failed: $e');
      return null;
    }
  }

  Future<void> _saveSessionToken(String code, String? token) async {
    try {
      final key = '$_tokenKeyPrefix$code';
      if (token == null || token.isEmpty) {
        await SecureStore.instance.delete(key);
      } else {
        await SecureStore.instance.write(key, token);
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
    final displayName = await getDisplayName();
    final response = await _client.post(
      Uri.parse('$_baseUrl/session/join'),
      // A rejoin must present the credential already held for this session,
      // otherwise the backend refuses to rotate another device's token.
      headers: await _headers(code),
      body: jsonEncode({
        'code': code,
        'deviceId': deviceId,
        'name': displayName,
      }),
    );

    final data = jsonDecode(response.body);

    if (response.statusCode == 200) {
      final token = data['token'];
      if (token is String) await _saveSessionToken(code, token);
      final sessionJson = Map<String, dynamic>.from(data['session'] as Map);
      return Session(
        code: sessionJson['code'] as String? ?? code,
        expiresAt: sessionJson['expiresAt'] != null
            ? DateTime.tryParse(sessionJson['expiresAt'].toString())
            : null,
        participantStatus: (data['status'] ?? 'pending').toString(),
        sessionStarted: data['sessionStarted'] == true,
      );
    }

    throw ApiException(
      (data['error'] ?? data['message'] ?? 'Join failed').toString(),
      statusCode: response.statusCode,
    );
  }

  /// Host-only: approve or reject a participant request.
  Future<bool> approveParticipant(
    String code,
    String deviceId, {
    bool approve = true,
  }) async {
    try {
      final headers = await _headers(code);
      if (!headers.containsKey('x-session-token')) return false;
      final response = await _client.post(
        Uri.parse('$_baseUrl/session/approve'),
        headers: headers,
        body: jsonEncode({
          'code': code,
          'deviceId': deviceId,
          'approve': approve,
        }),
      );
      return response.statusCode == 200;
    } catch (e) {
      debugPrint('Approve participant failed: $e');
      return false;
    }
  }

  /// Host-only: start the session after at least one participant is approved.
  /// Returns structured status/error details so callers can show exact reasons.
  Future<({bool ok, int? statusCode, String? error, bool notified})>
      startSessionDetailed(String code) async {
    try {
      final headers = await _headers(code);
      if (!headers.containsKey('x-session-token')) {
        return (
          ok: false,
          statusCode: 401,
          error: 'Missing host session credential.',
          notified: false,
        );
      }
      final response = await _client.post(
        Uri.parse('$_baseUrl/session/start'),
        headers: headers,
        body: jsonEncode({'code': code}),
      );
      Map<String, dynamic>? data;
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) data = Map<String, dynamic>.from(decoded);
      } catch (_) {}

      if (response.statusCode == 200) {
        final notified = data?['notified'] != false;
        if (!notified) {
          debugPrint(
            '[ApiService] startSession succeeded but Ably broadcast reported notified=false for $code',
          );
        }
        return (ok: true, statusCode: 200, error: null, notified: notified);
      }
      final serverError =
          (data?['error'] ?? data?['message'])?.toString();
      debugPrint(
        '[ApiService] startSession failed HTTP ${response.statusCode}: $serverError',
      );
      return (
        ok: false,
        statusCode: response.statusCode,
        error: serverError,
        notified: false,
      );
    } catch (e) {
      debugPrint('Start session failed: $e');
      return (
        ok: false,
        statusCode: null,
        error: e.toString(),
        notified: false,
      );
    }
  }

  /// Host-only: start the session after at least one participant is approved.
  Future<bool> startSession(String code) async {
    final result = await startSessionDetailed(code);
    return result.ok;
  }

  /// Host-only: participant list with approval status.
  Future<Map<String, dynamic>> getParticipants(String code) async {
    try {
      final headers = await _headers(code);
      final response = await _client.get(
        Uri.parse('$_baseUrl/session/$code/participants'),
        headers: headers,
      );
      if (response.statusCode != 200) {
        return {'success': false, 'participants': <dynamic>[]};
      }
      return Map<String, dynamic>.from(jsonDecode(response.body) as Map);
    } catch (e) {
      debugPrint('Get participants failed: $e');
      return {'success': false, 'participants': <dynamic>[]};
    }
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

    Map<String, dynamic> data = const {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) data = Map<String, dynamic>.from(decoded);
    } catch (_) {}

    if (response.statusCode == 200 &&
        (data['success'] == true || data['token'] != null)) {
      return data;
    }

    final message = (data['message'] ?? data['error'] ?? 'Ably Token generation failed')
        .toString();
    debugPrint(
      '[ApiService] getAblyToken failed HTTP ${response.statusCode}: $message',
    );
    throw ApiException(message, statusCode: response.statusCode);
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
      final decoded = jsonDecode(response.body);
      if (decoded is Map) {
        final map = Map<String, dynamic>.from(decoded);
        if (response.statusCode != 200) {
          map['success'] = false;
          map['statusCode'] = response.statusCode;
        }
        return map;
      }
      return {
        'success': false,
        'statusCode': response.statusCode,
        'error': 'Invalid session info response',
      };
    } catch (e) {
      debugPrint('Get session details failed: $e');
      return {'success': false, 'error': 'Could not fetch session info'};
    }
  }

  // --- Participant Lifecycle -------------------------------------------------

  /// Explicitly leave the session as a participant.
  Future<bool> leaveSession(String code, String deviceId) async {
    try {
      final headers = await _headers(code);
      if (!headers.containsKey('x-session-token')) return false;
      
      final response = await _client.post(
        Uri.parse('$_baseUrl/session/leave'),
        headers: headers,
        body: jsonEncode({
          'code': code,
          'deviceId': deviceId,
        }),
      );
      
      if (response.statusCode == 200) {
        await clearSessionToken(code);
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('Leave session failed: $e');
      return false;
    }
  }

  /// Reconnect to session after temporary disconnect.
  Future<Map<String, dynamic>> reconnectSession(String code, String deviceId) async {
    try {
      final headers = await _headers(code);
      if (!headers.containsKey('x-session-token')) {
        return {'success': false, 'error': 'No session token'};
      }
      
      final response = await _client.post(
        Uri.parse('$_baseUrl/session/reconnect'),
        headers: headers,
        body: jsonEncode({
          'code': code,
          'deviceId': deviceId,
        }),
      );
      
      Map<String, dynamic> data = {};
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) data = Map<String, dynamic>.from(decoded);
      } catch (_) {}

      if (response.statusCode != 200) {
        data.putIfAbsent('success', () => false);
        data['statusCode'] = response.statusCode;
      }
      return data;
    } catch (e) {
      debugPrint('Reconnect session failed: $e');
      return {'success': false, 'error': 'Reconnection failed'};
    }
  }

  /// Non-mutating status read for the current participant.
  ///
  /// Returns only this participant's own status and whether the session has
  /// started. Never rotates credentials or emits join/rejoin events.
  Future<Map<String, dynamic>> getSessionStatus(
    String code,
    String deviceId,
  ) async {
    try {
      final headers = await _headers(code);
      final uri = Uri.parse('$_baseUrl/session/status').replace(
        queryParameters: {'code': code, 'deviceId': deviceId},
      );
      final response = await _client.get(uri, headers: headers);

      Map<String, dynamic> data = {};
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) data = Map<String, dynamic>.from(decoded);
      } catch (_) {}

      if (response.statusCode != 200) {
        data['success'] = false;
        data['statusCode'] = response.statusCode;
      }
      return data;
    } catch (e) {
      debugPrint('Get session status failed: $e');
      return {'success': false, 'error': 'Status sync failed'};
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
