import 'dart:async';
import 'dart:convert';
import 'package:ably_flutter/ably_flutter.dart' as ably;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/session_model.dart';
import '../services/api_service.dart';
import '../services/ably_service.dart';
import '../services/background_tracking.dart';

enum SessionStatus { idle, loading, waiting, tracking, error, terminated, disconnected }

class SessionState {
  final Session? session;
  final SessionStatus status;
  final String? deviceId;
  final bool isHost;
  final String? errorMessage;
  final List<String> presentMembers;
  final String? username; // 🟢 Add this line

  /// Host: 'host'. Guest: 'pending' | 'approved' | 'rejected' | 'left' | 'disconnected' | 'none'.
  final String participantStatus;

  /// True once the backend has marked the session started.
  final bool sessionStarted;

  /// Host-side list of participants with approval status. Populated from the
  /// participants endpoint and kept live by `participant_status` events.
  final List<Participant> participants;

  const SessionState({
    this.session,
    this.status = SessionStatus.idle,
    this.deviceId,
    this.isHost = false,
    this.errorMessage,
    this.presentMembers = const [],
    this.username, // 🟢 Add this line
    this.participantStatus = 'none',
    this.sessionStarted = false,
    this.participants = const [],
  });

  bool get isApprovedGuest => !isHost && participantStatus == 'approved';

  SessionState copyWith({
    Session? session,
    SessionStatus? status,
    String? deviceId,
    bool? isHost,
    String? errorMessage,
    List<String>? presentMembers,
    String? username, // 🟢 Add this parameter
    String? participantStatus,
    bool? sessionStarted,
    List<Participant>? participants,
  }) {
    return SessionState(
      session: session ?? this.session,
      status: status ?? this.status,
      deviceId: deviceId ?? this.deviceId,
      isHost: isHost ?? this.isHost,
      errorMessage: errorMessage ?? this.errorMessage,
      presentMembers: presentMembers ?? this.presentMembers,
      username: username ?? this.username, // 🟢 Add this line
      participantStatus: participantStatus ?? this.participantStatus,
      sessionStarted: sessionStarted ?? this.sessionStarted,
      participants: participants ?? this.participants,
    );
  }
}

class SessionNotifier extends StateNotifier<SessionState> {
  final ApiService _api;
  final Ref _ref;
  bool _isProcessing = false; // guards against duplicate network calls
  StreamSubscription<ably.Message>? _channelSub;

  SessionNotifier(this._api, this._ref) : super(const SessionState());

  String _normalizeDeviceId(String id) => id.trim().toLowerCase();

  // Get UUID from storage — this is now the deviceId
  // Replace _getUuid() with:
  Future<String> _getUuid() async {
    return await _api.getDeviceId();
  }

  // Get username for presence display
  Future<String> _getDisplayName() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString('user_profile');
    if (stored == null) return 'unknown';
    try {
      final json = jsonDecode(stored);
      return json['username'] as String? ?? 'unknown';
    } catch (_) {
      return 'unknown';
    }
  }

  // ── Session persistence (rejoin support) ─────────────────────────────────

  static const _kActiveSessionKey = 'active_session_code';

  Future<void> _saveActiveSession(String code) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kActiveSessionKey, code);
  }

  Future<void> _clearActiveSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kActiveSessionKey);
  }

  static Future<String?> readSavedSessionCode() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kActiveSessionKey);
  }

  // ── Community 1: Home actions ────────────────────────────────────────────

  Future<void> startNewSession() async {
    if (_isProcessing) return;
    _isProcessing = true;
    state = state.copyWith(status: SessionStatus.loading);
    try {
      final id = await _getUuid();
      final data = await _api.createSession(60);
      final session = Session(
        code: data['sessionCode'] as String,
        participantStatus: 'approved',
      );

      state = state.copyWith(
        session: session,
        deviceId: id,
        status: SessionStatus.waiting,
        isHost: true,
        participantStatus: 'host',
        sessionStarted: false,
        participants: const [],
      );
      await _initAbly(session.code, id);
    } catch (e) {
      // Startup failed — make sure no background tracking survives it.
      await _stopBackgroundTracking();
      _api.sendRemoteLog("SESSION_CREATE_FAIL", "N/A", e.toString());
      state = state.copyWith(
        status: SessionStatus.error,
        errorMessage: _friendlyError(e.toString()),
      );
    } finally {
      _isProcessing = false;
    }
  }

  Future<void> joinSession(String code) async {
    if (_isProcessing) return;
    _isProcessing = true;
    state = state.copyWith(status: SessionStatus.loading);
    try {
      final id = await _getUuid();
      final session = await _api.joinSession(code, id);

      // Guests enter the waiting room as `pending`; the host must approve
      // them before they can track, even when rejoining a running session.
      state = state.copyWith(
        session: session,
        deviceId: id,
        status: SessionStatus.waiting,
        isHost: false,
        participantStatus: session.participantStatus,
        sessionStarted: session.sessionStarted,
        participants: const [],
      );
      await _saveActiveSession(code);
      await _initAbly(code, id);
    } catch (e) {
      // Startup failed — make sure no background tracking survives it.
      await _stopBackgroundTracking();
      state = state.copyWith(
        status: SessionStatus.error,
        errorMessage: _friendlyError(e.toString()),
      );
    } finally {
      _isProcessing = false;
    }
  }

  // ── Community 2: Sole owner of Ably init ─────────────────────────────────

  Future<void> _initAbly(String code, String deviceId) async {
    final ablyService = _ref.read(ablyServiceProvider);

    await ablyService.initAbly(code, deviceId);

    // In both startNewSession() and joinSession(), after _initAbly:
    final displayName = await _getDisplayName();
    state = state.copyWith(username: displayName);
    await ablyService.enterPresence(displayName);

    // Fix: single clean block, no duplicate variable
    final existingMembers = await ablyService.getPresentMembers();
    if (mounted) {
      state = state.copyWith(
        presentMembers: existingMembers
            .where(
              (m) =>
                  _normalizeDeviceId(m.clientId ?? '') !=
                  _normalizeDeviceId(deviceId),
            )
            .map((m) => m.data?.toString() ?? m.clientId ?? 'Unknown')
            .toList(),
      );
    }

    ablyService.subscribeToPresence((msg) async {
      if (!mounted) return;
      final name = msg.data?.toString() ?? msg.clientId ?? 'Unknown';
      final clientId = msg.clientId ?? '';

      if (_normalizeDeviceId(clientId) == _normalizeDeviceId(deviceId)) return;

      if (msg.action == ably.PresenceAction.enter ||
          msg.action == ably.PresenceAction.present) {
        final current = List<String>.from(state.presentMembers);
        if (!current.any(
          (m) => _normalizeDeviceId(m) == _normalizeDeviceId(name),
        )) {
          current.add(name);
          state = state.copyWith(presentMembers: current);
        }
      } else if (msg.action == ably.PresenceAction.leave) {
        state = state.copyWith(
          presentMembers: List<String>.from(state.presentMembers)
            ..removeWhere(
              (m) => _normalizeDeviceId(m) == _normalizeDeviceId(name),
            ),
        );
      }
    });

    _channelSub?.cancel();
    _channelSub = ablyService.subscribeToChannelMessages().listen(
      _onChannelMessage,
    );

    // Host seeds approval state from the backend (covers requests sent while
    // this client was not listening).
    if (state.isHost) {
      await refreshParticipants();
    }
  }

  void _onChannelMessage(ably.Message message) {
    if (!mounted) return;
    final data = message.data is Map
        ? Map<String, dynamic>.from(message.data as Map)
        : null;

    if (message.name == 'session_state') {
      final eventState = data?['state'];
      if (eventState == 'started') {
        _handleSessionStarted();
      } else if (eventState == 'ended' && !state.isHost) {
        // Only guests react to the remote kill signal.
        // Hosts triggered this themselves via cancelSession().
        _handleRemoteTermination();
      }
      return;
    }

    if (message.name == 'participant_status' && data != null) {
      _handleParticipantStatus(data);
    }
  }

  void _handleSessionStarted() {
    if (state.isHost) {
      if (state.status != SessionStatus.tracking) {
        state = state.copyWith(
          sessionStarted: true,
          status: SessionStatus.tracking,
        );
      } else {
        state = state.copyWith(sessionStarted: true);
      }
      return;
    }

    // Guests only start tracking once the host has approved them.
    final approved = state.participantStatus == 'approved';
    state = state.copyWith(
      sessionStarted: true,
      status: approved ? SessionStatus.tracking : state.status,
    );
  }

  void _handleParticipantStatus(Map<String, dynamic> data) {
    final deviceId = (data['deviceId'] ?? '').toString();
    final status = (data['status'] ?? '').toString();
    final name = (data['name'] ?? '').toString();
    if (deviceId.isEmpty || status.isEmpty) return;

    if (state.isHost) {
      _upsertParticipant(
        deviceId,
        name: name,
        status: status,
        remove: status == 'rejected',
      );
      return;
    }

    // Guest: only events addressed to this device matter.
    if (deviceId != state.deviceId) return;

    if (status == 'approved') {
      final started = state.sessionStarted;
      state = state.copyWith(
        participantStatus: 'approved',
        status: started ? SessionStatus.tracking : state.status,
      );
    } else if (status == 'rejected') {
      state = state.copyWith(participantStatus: 'rejected');
    } else {
      state = state.copyWith(participantStatus: status);
    }
  }

  void _upsertParticipant(
    String deviceId, {
    String? name,
    required String status,
    bool remove = false,
  }) {
    final list = List<Participant>.from(state.participants);
    final index = list.indexWhere((p) => p.deviceId == deviceId);
    if (remove) {
      if (index >= 0) list.removeAt(index);
    } else if (index >= 0) {
      final existing = list[index];
      list[index] = existing.copyWith(
        name: (name != null && name.isNotEmpty) ? name : existing.name,
        status: status,
      );
    } else {
      list.add(
        Participant(deviceId: deviceId, name: name ?? '', status: status),
      );
    }
    state = state.copyWith(participants: list);
  }

  /// Host-only: fetch the authoritative participant list from the backend.
  Future<void> refreshParticipants() async {
    final code = state.session?.code;
    if (code == null || !state.isHost) return;
    final data = await _api.getParticipants(code);
    if (!mounted) return;
    final raw = data['participants'];
    if (raw is! List) return;
    final list = <Participant>[];
    for (final item in raw) {
      if (item is Map) {
        list.add(Participant.fromJson(Map<String, dynamic>.from(item)));
      }
    }
    state = state.copyWith(
      participants: list,
      sessionStarted: data['sessionStarted'] == true
          ? true
          : state.sessionStarted,
    );
  }

  /// Host-only: approve or reject a waiting participant request.
  Future<bool> approveParticipant(
    String deviceId, {
    bool approve = true,
  }) async {
    final code = state.session?.code;
    if (code == null || !state.isHost) return false;
    final ok = await _api.approveParticipant(code, deviceId, approve: approve);
    if (!ok || !mounted) return false;
    _upsertParticipant(
      deviceId,
      status: approve ? 'approved' : 'rejected',
      remove: !approve,
    );
    return true;
  }

  // ── Community 2 → 3 transition ───────────────────────────────────────────

  /// Host-only: asks the backend to start the session. The backend stamps
  /// `started_at` and broadcasts `session_state: started` itself; guests
  /// only move to tracking from that broadcast once approved.
  Future<bool> beginTracking() async {
    final code = state.session?.code;
    if (code == null || !state.isHost) return false;
    final ok = await _api.startSession(code);
    if (!ok || !mounted) {
      if (mounted) {
        state = state.copyWith(
          errorMessage: 'Could not start. Approve a participant first.',
        );
      }
      return false;
    }
    state = state.copyWith(
      sessionStarted: true,
      status: SessionStatus.tracking,
    );
    return true;
  }

  // ── Cancel / leave session ────────────────────────────────────────────────

  /// Stops the background GPS/Ably publisher for this device.
  ///
  /// Called on every exit path. Never throws: stopping an already-stopped
  /// service is a no-op.
  Future<void> _stopBackgroundTracking() async {
    try {
      await _ref.read(backgroundTrackingProvider).stop();
    } catch (e) {
      debugPrint('[Session] stop background tracking failed: $e');
    }
  }

  /// Removes the stored session credential once the session is over.
  Future<void> _clearSessionToken(String? code) async {
    if (code == null || code.isEmpty) return;
    try {
      await _api.clearSessionToken(code);
    } catch (e) {
      debugPrint('[Session] clear credential failed: $e');
    }
  }

  /// Host path: fires HTTP end + Ably broadcast before clearing local state.
  /// Guest path: just disposes Ably and resets state.
  Future<void> cancelSession() async {
    // Stop publishing immediately — before any network teardown.
    await _stopBackgroundTracking();

    final sessionCode = state.session?.code;
    final wasHost = state.isHost;

    if (wasHost && sessionCode != null) {
      try {
        // The host credential is what the backend verifies. It is cleared by
        // a successful end, so a failed attempt can still be retried.
        final deviceId = state.deviceId ?? await _getUuid();
        _ref.read(ablyServiceProvider).publishSessionEnded();
        await _api.endSession(sessionCode, deviceId);
      } catch (e) {
        debugPrint('[Session] endSession HTTP failed: $e');
      }
    } else {
      await _clearSessionToken(sessionCode);
    }

    await _channelSub?.cancel();
    _channelSub = null;
    _ref.read(ablyServiceProvider).dispose();
    await _clearActiveSession();
    state = const SessionState();
  }

  /// Guest path: explicitly leaves the session and notifies the backend.
  /// The session stays alive for the host.
  Future<void> leaveSession() async {
    final sessionCode = state.session?.code;
    final deviceId = state.deviceId;
    
    if (sessionCode == null || deviceId == null) {
      // Fallback to local cleanup if we don't have session info
      await _stopBackgroundTracking();
      await _clearSessionToken(sessionCode);
      await _clearActiveSession();
      await _channelSub?.cancel();
      _channelSub = null;
      _ref.read(ablyServiceProvider).dispose();
      state = const SessionState();
      return;
    }

    try {
      // Notify the backend about the explicit leave
      final success = await _api.leaveSession(sessionCode, deviceId);
      if (success) {
        // Update local state to reflect the leave
        state = state.copyWith(
          participantStatus: 'left',
          status: SessionStatus.idle,
        );
      }
    } catch (e) {
      debugPrint('[Session] leaveSession backend call failed: $e');
      // Continue with local cleanup even if backend call fails
    }

    // Always clean up local state
    await _stopBackgroundTracking();
    await _clearSessionToken(sessionCode);
    await _clearActiveSession();
    await _channelSub?.cancel();
    _channelSub = null;
    _ref.read(ablyServiceProvider).dispose();
    state = const SessionState();
  }

  /// Reconnect after temporary disconnect: preserves approval status.
  /// Returns true if rejoin succeeded.
  Future<bool> reconnectSession() async {
    final sessionCode = state.session?.code;
    if (sessionCode == null) return false;
    
    state = state.copyWith(status: SessionStatus.loading);
    try {
      final deviceId = state.deviceId ?? await _getUuid();
      
      // First try to reconnect (preserves approval status)
      try {
        final reconnectData = await _api.reconnectSession(sessionCode, deviceId);
        if (reconnectData['success'] == true) {
          // Reconnection successful - restore previous status
          state = state.copyWith(
            session: state.session?.copyWith(
              participantStatus: reconnectData['status'] as String,
            ),
            deviceId: deviceId,
            status: SessionStatus.waiting,
            isHost: false,
            participantStatus: reconnectData['status'] as String,
            sessionStarted: state.sessionStarted,
            participants: const [],
          );
          await _initAbly(sessionCode, deviceId);
          return true;
        }
      } catch (e) {
        debugPrint('[Session] reconnectSession failed: $e');
        // Fall back to regular join if reconnection fails
      }

      // Fallback to regular join if reconnection fails
      final session = await _api.joinSession(sessionCode, deviceId);
      state = state.copyWith(
        session: session,
        deviceId: deviceId,
        status: SessionStatus.waiting,
        isHost: false,
        participantStatus: session.participantStatus,
        sessionStarted: session.sessionStarted,
        participants: const [],
      );
      await _initAbly(sessionCode, deviceId);
      return true;
    } catch (e) {
      // Room is gone — clear stale key and drop back to idle.
      await _clearSessionToken(sessionCode);
      await _clearActiveSession();
      state = state.copyWith(
        status: SessionStatus.idle,
        errorMessage: _friendlyError(e.toString()),
      );
      return false;
    }
  }

  /// Handle network disconnect events
  void _handleDisconnect() {
    if (!state.isHost) {
      state = state.copyWith(status: SessionStatus.disconnected);
    }
  }

  /// Handle network reconnect events
  void _handleReconnect() {
    if (!state.isHost) {
      state = state.copyWith(status: SessionStatus.waiting);
    }
  }

  /// Crash-recovery rejoin: validates the room is still alive. Returns true
  /// if rejoin succeeded so the UI can navigate to the waiting room — a
  /// rejoining guest is `pending` again until the host approves them.
  Future<bool> rejoinSession(String code) async {
    state = state.copyWith(status: SessionStatus.loading);
    try {
      final id = await _getUuid();
      final session = await _api.joinSession(code, id);

      state = state.copyWith(
        session: session,
        deviceId: id,
        status: SessionStatus.waiting,
        isHost: false,
        participantStatus: session.participantStatus,
        sessionStarted: session.sessionStarted,
        participants: const [],
      );
      await _initAbly(code, id);
      return true;
    } catch (e) {
      // Room is gone — clear stale key and drop back to idle.
      await _clearSessionToken(code);
      await _clearActiveSession();
      state = state.copyWith(
        status: SessionStatus.idle,
        errorMessage: _friendlyError(e.toString()),
      );
      return false;
    }
  }

  /// Called by the Ably listener when a guest receives 'ended' from the host.
  /// Sets status to [SessionStatus.terminated] so the UI can show a dialog
  /// before navigating away — keeps BuildContext out of this notifier.
  void _handleRemoteTermination() {
    // The host is gone — this device must stop publishing immediately, even
    // before the guest dismisses the "Session Ended" dialog.
    final sessionCode = state.session?.code;
    unawaited(_stopBackgroundTracking());
    unawaited(_clearSessionToken(sessionCode));
    _ref.read(ablyServiceProvider).dispose();
    state = state.copyWith(status: SessionStatus.terminated);
  }

  // ── Utility ───────────────────────────────────────────────────────────────

  Future<Map<String, dynamic>> loadSessionDetails(String code) {
    return _api.getSessionDetails(code);
  }

  String _friendlyError(String raw) {
    if (raw.contains('SocketException') || raw.contains('Failed host lookup')) {
      return 'No internet connection. Check your Wi-Fi or data.';
    }
    if (raw.contains('TimeoutException')) {
      return 'Server is waking up. Please try again in 10 seconds.';
    }
    if (raw.contains('404') || raw.contains('Invalid session')) {
      return 'Session code not found. Check the code and try again.';
    }
    return 'Something went wrong. Please try again.';
  }

  @override
  void dispose() {
    _channelSub?.cancel();
    _channelSub = null;
    super.dispose();
  }
}

final sessionProvider = StateNotifierProvider<SessionNotifier, SessionState>((
  ref,
) {
  return SessionNotifier(ApiService(), ref);
});
