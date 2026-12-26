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
import '../services/secure_store.dart';
import 'map_theme_provider.dart';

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

  /// Normalized device IDs with an approve/deny HTTP request currently in
  /// flight so every approval UI reflects loading state reactively.
  final Set<String> approvingDeviceIds;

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
    this.approvingDeviceIds = const {},
  });

  bool get isApprovedGuest => !isHost && participantStatus == 'approved';

  bool isApproving(String deviceId) =>
      approvingDeviceIds.contains(deviceId.trim().toLowerCase());

  SessionState copyWith({
    Session? session,
    SessionStatus? status,
    String? deviceId,
    bool? isHost,
    String? errorMessage,
    bool clearError = false,
    List<String>? presentMembers,
    String? username, // 🟢 Add this parameter
    String? participantStatus,
    bool? sessionStarted,
    List<Participant>? participants,
    Set<String>? approvingDeviceIds,
  }) {
    return SessionState(
      session: session ?? this.session,
      status: status ?? this.status,
      deviceId: deviceId ?? this.deviceId,
      isHost: isHost ?? this.isHost,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      presentMembers: presentMembers ?? this.presentMembers,
      username: username ?? this.username, // 🟢 Add this line
      participantStatus: participantStatus ?? this.participantStatus,
      sessionStarted: sessionStarted ?? this.sessionStarted,
      participants: participants ?? this.participants,
      approvingDeviceIds: approvingDeviceIds ?? this.approvingDeviceIds,
    );
  }
}

class SessionNotifier extends StateNotifier<SessionState> {
  final ApiService _api;
  final Ref _ref;
  bool _isProcessing = false; // guards against duplicate network calls
  final Set<String> _approvalsInFlight = {};
  StreamSubscription<ably.Message>? _channelSub;
  StreamSubscription<ably.PresenceMessage>? _presenceSub;
  Future<void>? _tokenUpgradeInFlight;

  /// Monotonic counter bumped whenever a lifecycle event (participant status /
  /// session start) is applied from the realtime channel. Async HTTP reads
  /// capture this before awaiting and discard stale values if it changed, so a
  /// slow `pending` response can never overwrite a newer `approved` event.
  int _participantRevision = 0;

  SessionNotifier(this._api, this._ref) : super(const SessionState());

  String _normalizeDeviceId(String id) => id.trim().toLowerCase();

  // Get UUID from storage — this is now the deviceId
  // Replace _getUuid() with:
  Future<String> _getUuid() async {
    return await _api.getDeviceId();
  }

  // Get username for presence display
  Future<String> _getDisplayName() async {
    // F-05: the profile lives in secure storage, not SharedPreferences.
    final stored = await SecureStore.instance.read('user_profile');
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

  /// Clears a saved rejoin session code and its stored token from disk.
  static Future<void> discardSavedSession() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_kActiveSessionKey);
    if (saved != null && saved.trim().isNotEmpty) {
      await ApiService().clearSessionToken(saved.trim().toUpperCase());
    }
    await prefs.remove(_kActiveSessionKey);
  }

  /// Checks whether [sessionState] is active or has a still-valid rejoinable
  /// session on disk. If a saved rejoin code is found while [sessionState] is
  /// idle/terminated/error, validates it with the backend and clears the stale
  /// key when the session has ended or expired (404/410/403).
  static Future<bool> hasActiveOrValidRejoinSession(
    SessionState sessionState, {
    Future<String?> Function()? readSavedCode,
    Future<void> Function(String code)? clearSavedCode,
    Future<String> Function()? readDeviceId,
    Future<Map<String, dynamic>> Function(String code, String deviceId)?
        fetchSessionStatus,
  }) async {
    if (sessionState.status == SessionStatus.waiting ||
        sessionState.status == SessionStatus.tracking ||
        sessionState.status == SessionStatus.loading ||
        sessionState.status == SessionStatus.disconnected) {
      return true;
    }

    final savedCode = await (readSavedCode ?? readSavedSessionCode)();
    if (savedCode == null || savedCode.trim().isEmpty) {
      return false;
    }
    final normalized = savedCode.trim().toUpperCase();

    final api = ApiService();
    final clearFn = clearSavedCode ??
        (String code) async {
          await api.clearSessionToken(code);
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove(_kActiveSessionKey);
        };

    try {
      final deviceId = await (readDeviceId ?? api.getDeviceId)();
      final statusRes = await (fetchSessionStatus ?? api.getSessionStatus)(
        normalized,
        deviceId,
      );
      final codeNum = statusRes['statusCode'];
      if (statusRes['success'] == true) {
        return true;
      }
      if (codeNum == 404 || codeNum == 410) {
        await clearFn(normalized);
        return false;
      }
      // Auth (401/403), 5xx, or transient network errors: keep the rejoin code.
      return true;
    } catch (_) {
      return true;
    }
  }

  // ── Community 1: Home actions ────────────────────────────────────────────

  Future<void> startNewSession() async {
    if (_isProcessing) return;
    _isProcessing = true;
    state = state.copyWith(status: SessionStatus.loading, clearError: true);
    try {
      final id = await _getUuid();
      final data = await _api.createSession(60);
      final rawCode = data['sessionCode'];
      if (rawCode is! String || rawCode.isEmpty) {
        throw ApiException(
          (data['error'] ?? data['message'] ?? 'Could not create session')
              .toString(),
        );
      }
      final normalizedCode = rawCode.trim().toUpperCase();
      final session = Session(
        code: normalizedCode,
        participantStatus: 'approved',
      );

      state = state.copyWith(
        session: session,
        deviceId: id,
        isHost: true,
        participantStatus: 'host',
        sessionStarted: false,
        participants: const [],
        clearError: true,
      );
      await _initAbly(normalizedCode, id);
      if (mounted) {
        state = state.copyWith(status: SessionStatus.waiting, clearError: true);
      }
    } catch (e) {
      // Startup failed — make sure no background tracking survives it.
      await _stopBackgroundTracking();
      _api.sendRemoteLog("SESSION_CREATE_FAIL", "N/A", e.toString());
      state = state.copyWith(
        status: SessionStatus.error,
        errorMessage: _friendlyError(e),
      );
    } finally {
      _isProcessing = false;
    }
  }

  Future<void> joinSession(String code) async {
    if (_isProcessing) return;
    _isProcessing = true;
    state = state.copyWith(status: SessionStatus.loading, clearError: true);
    try {
      final id = await _getUuid();
      final normalizedInput = code.trim().toUpperCase();
      final session = await _api.joinSession(normalizedInput, id);
      final normalizedCode = session.code.trim().toUpperCase();

      // Store session identity while keeping `loading` until Ably connects,
      // so a token/connection failure surfaces cleanly on HomeScreen instead
      // of stranding the guest in WaitingRoomScreen with no listener.
      state = state.copyWith(
        session: session.copyWith(code: normalizedCode),
        deviceId: id,
        isHost: false,
        participantStatus: session.participantStatus,
        sessionStarted: session.sessionStarted,
        participants: const [],
        clearError: true,
      );
      await _saveActiveSession(normalizedCode);
      await _initAbly(normalizedCode, id);
      if (!mounted) return;
      // Reconcile with the backend after subscribing: an approval/start
      // broadcast sent while the Ably channel was still attaching would
      // otherwise be lost and strand the guest in the Waiting Room.
      await _syncGuestStatus(normalizedCode, id);
      if (!mounted) return;
      final ablyService = _ref.read(ablyServiceProvider);
      final isApproved = state.participantStatus == 'approved';
      final canStartNow = isApproved &&
          state.sessionStarted &&
          ablyService.hasPublishCapability;
      state = state.copyWith(
        status: canStartNow ? SessionStatus.tracking : SessionStatus.waiting,
        clearError: true,
      );
      if (isApproved && !ablyService.hasPublishCapability) {
        unawaited(_upgradeGuestTokenIfNeeded(normalizedCode));
      }
    } catch (e) {
      // Startup failed — make sure no background tracking survives it.
      await _stopBackgroundTracking();
      state = state.copyWith(
        status: SessionStatus.error,
        errorMessage: _friendlyError(e),
      );
    } finally {
      _isProcessing = false;
    }
  }

  // ── Community 2: Sole owner of Ably init ─────────────────────────────────

  Future<void> _initAbly(String code, String deviceId) async {
    final ablyService = _ref.read(ablyServiceProvider);

    // Connection-loss / recovery transitions surface as SessionStatus changes
    // so screens can show distinct disconnection and reconnection messages.
    ablyService.onConnectionStateChanged = _onAblyConnectionStateChanged;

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

    await _presenceSub?.cancel();
    _presenceSub = ablyService.subscribeToPresence((msg) async {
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

    await _channelSub?.cancel();
    _channelSub = ablyService.subscribeToChannelMessages().listen(
      _onChannelMessage,
      onError: (Object err) {
        debugPrint('[Session] Channel subscription error: $err');
        if (mounted) {
          state = state.copyWith(
            errorMessage: 'Realtime connection error. Please check your internet.',
          );
        }
      },
      onDone: () {
        debugPrint('[Session] Channel subscription closed.');
      },
    );

    // Host seeds approval state from the backend (covers requests sent while
    // this client was not listening).
    if (state.isHost) {
      await refreshParticipants();
    }
  }

  /// Ask the backend for this guest's authoritative status and whether the
  /// session has started using the read-only status endpoint.
  ///
  /// This never mutates the participant row, never rotates the credential and
  /// never emits join/rejoin events (so an already-running background isolate
  /// keeps a valid session token). A revision guard prevents a stale HTTP
  /// response from overwriting a newer realtime lifecycle event.
  Future<void> _syncGuestStatus(String sessionCode, String deviceId) async {
    final revisionBefore = _participantRevision;
    try {
      final data = await _api.getSessionStatus(sessionCode, deviceId);
      if (!mounted) return;
      if (data['success'] != true) return;

      final stale = _participantRevision != revisionBefore;
      final reported = data['status']?.toString();
      final started = data['sessionStarted'] == true;
      state = state.copyWith(
        participantStatus: !stale && reported != null && reported.isNotEmpty
            ? reported
            : state.participantStatus,
        sessionStarted: started || state.sessionStarted,
      );
    } catch (e) {
      debugPrint('[Session] Guest status resync failed: $e');
    }
  }

  void _onChannelMessage(ably.Message message) {
    if (!mounted) return;
    final data = message.data is Map
        ? Map<String, dynamic>.from(message.data as Map)
        : null;

    debugPrint(
      '[Session] Received event=${message.name} isHost=${state.isHost} data=$data',
    );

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
          clearError: true,
        );
      } else {
        state = state.copyWith(sessionStarted: true);
      }
      return;
    }

    // Guests only start tracking once approved AND holding publish capability.
    final approved = state.participantStatus == 'approved';
    final ablyService = _ref.read(ablyServiceProvider);
    final canPublish = !ablyService.isInitialized || ablyService.hasPublishCapability;

    if (approved && !canPublish) {
      state = state.copyWith(sessionStarted: true);
      final code = state.session?.code;
      if (code != null) {
        unawaited(_upgradeGuestTokenIfNeeded(code));
      }
      return;
    }

    state = state.copyWith(
      sessionStarted: true,
      status: approved ? SessionStatus.tracking : state.status,
      clearError: approved,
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
    if (_normalizeDeviceId(deviceId) !=
        _normalizeDeviceId(state.deviceId ?? '')) {
      return;
    }

    // Realtime lifecycle events are authoritative and newer than any HTTP
    // status read already in flight.
    _participantRevision++;

    if (status == 'approved') {
      final started = state.sessionStarted;
      final ablyService = _ref.read(ablyServiceProvider);
      final needsUpgrade =
          ablyService.isInitialized && !ablyService.hasPublishCapability;

      if (needsUpgrade) {
        state = state.copyWith(participantStatus: 'approved', clearError: true);
        final code = state.session?.code;
        if (code != null) {
          unawaited(_upgradeGuestTokenIfNeeded(code));
        }
        return;
      }

      state = state.copyWith(
        participantStatus: 'approved',
        status: started ? SessionStatus.tracking : state.status,
        clearError: true,
      );
    } else if (status == 'rejected' || status == 'left') {
      // F-02: the backend revoked this device's access. Stop GPS publishing
      // immediately — in this isolate and in the background location
      // isolate — and drop credentials instead of waiting for the Ably token
      // to expire.
      final sessionCode = state.session?.code;
      final wasTracking =
          state.status == SessionStatus.tracking ||
          state.status == SessionStatus.disconnected;
      unawaited(_stopBackgroundTracking());
      unawaited(_clearSessionToken(sessionCode));
      _ref.read(ablyServiceProvider).dispose();
      state = state.copyWith(
        participantStatus: status,
        status: wasTracking ? SessionStatus.terminated : state.status,
      );
    } else {
      state = state.copyWith(participantStatus: status);
    }
  }

  /// Refreshes the guest's Ably token after approval so the connection gains
  /// `publish` + `history` capabilities before entering TrackingScreen.
  Future<void> _upgradeGuestTokenIfNeeded(String sessionCode) {
    final existing = _tokenUpgradeInFlight;
    if (existing != null) return existing;

    final future = () async {
      final ablyService = _ref.read(ablyServiceProvider);
      bool upgraded = false;
      Object? lastError;

      for (int attempt = 0; attempt < 2; attempt++) {
        try {
          upgraded = await ablyService.upgradeToken(sessionCode);
          if (upgraded) break;
        } catch (e) {
          lastError = e;
        }
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      }

      if (!mounted || state.isHost || state.participantStatus != 'approved') {
        return;
      }

      if (!upgraded) {
        debugPrint(
          '[Session] Guest token upgrade failed for $sessionCode: $lastError',
        );
        state = state.copyWith(
          errorMessage:
              'Approved, but could not enable live location sharing. Please try reconnecting.',
        );
        return;
      }

      if (state.sessionStarted && state.status != SessionStatus.tracking) {
        state = state.copyWith(status: SessionStatus.tracking, clearError: true);
      }
    }().whenComplete(() => _tokenUpgradeInFlight = null);

    _tokenUpgradeInFlight = future;
    return future;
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
  ///
  /// Enforces a synchronous per-device in-flight guard so concurrent taps
  /// across any approval UI cannot send duplicate POST requests for the same
  /// participant.
  Future<bool> approveParticipant(
    String deviceId, {
    bool approve = true,
  }) async {
    final code = state.session?.code;
    final normalizedId = _normalizeDeviceId(deviceId);
    if (code == null || !state.isHost || normalizedId.isEmpty) return false;
    if (!_approvalsInFlight.add(normalizedId)) return false;

    state = state.copyWith(
      approvingDeviceIds: Set<String>.unmodifiable(_approvalsInFlight),
    );
    try {
      final ok = await _api.approveParticipant(code, deviceId, approve: approve);
      if (!ok || !mounted) return false;
      _upsertParticipant(
        deviceId,
        status: approve ? 'approved' : 'rejected',
        remove: !approve,
      );
      return true;
    } finally {
      _approvalsInFlight.remove(normalizedId);
      if (mounted) {
        state = state.copyWith(
          approvingDeviceIds: Set<String>.unmodifiable(_approvalsInFlight),
        );
      }
    }
  }

  // ── Community 2 → 3 transition ───────────────────────────────────────────

  /// Host-only: asks the backend to start the session. The backend stamps
  /// `started_at` and broadcasts `session_state: started` itself; guests
  /// only move to tracking from that broadcast once approved.
  Future<bool> beginTracking() async {
    final code = state.session?.code;
    if (code == null || !state.isHost) return false;
    final result = await _api.startSessionDetailed(code);
    if (!result.ok || !mounted) {
      if (mounted) {
        final message = switch (result.statusCode) {
          409 => 'Approve at least one participant before starting.',
          401 || 403 => 'Host authorization failed. Please recreate the session.',
          404 || 410 => 'This session is no longer active.',
          _ => result.error ?? 'Could not start session. Please try again.',
        };
        state = state.copyWith(errorMessage: message);
      }
      return false;
    }
    state = state.copyWith(
      sessionStarted: true,
      status: SessionStatus.tracking,
      clearError: true,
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
        // The backend itself broadcasts `session_state: ended` after the
        // purge commits (TRC-01); clients no longer publish lifecycle events.
        final deviceId = state.deviceId ?? await _getUuid();
        await _api.endSession(sessionCode, deviceId);
      } catch (e) {
        debugPrint('[Session] endSession HTTP failed: $e');
      }
    } else {
      await _clearSessionToken(sessionCode);
    }

    await _presenceSub?.cancel();
    _presenceSub = null;
    await _channelSub?.cancel();
    _channelSub = null;
    _ref.read(ablyServiceProvider).dispose();
    await _clearActiveSession();
    _ref.read(mapThemeProvider.notifier).clearOverride();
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
      await _presenceSub?.cancel();
      _presenceSub = null;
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
    await _presenceSub?.cancel();
    _presenceSub = null;
    await _channelSub?.cancel();
    _channelSub = null;
    _ref.read(ablyServiceProvider).dispose();
    _ref.read(mapThemeProvider.notifier).clearOverride();
    state = const SessionState();
  }

  /// Reconnect after temporary disconnect: preserves approval status.
  /// Returns true if rejoin succeeded.
  Future<bool> reconnectSession() async {
    final sessionCode = state.session?.code;
    if (sessionCode == null) return false;
    final normalizedCode = sessionCode.trim().toUpperCase();

    state = state.copyWith(status: SessionStatus.loading, clearError: true);
    try {
      final deviceId = state.deviceId ?? await _getUuid();

      // First try to reconnect (preserves approval status)
      try {
        final reconnectData = await _api.reconnectSession(normalizedCode, deviceId);
        if (reconnectData['success'] == true) {
          final restoredStatus = (reconnectData['status'] ?? 'pending').toString();
          state = state.copyWith(
            session: state.session?.copyWith(
              code: normalizedCode,
              participantStatus: restoredStatus,
            ),
            deviceId: deviceId,
            isHost: false,
            participantStatus: restoredStatus,
            sessionStarted: state.sessionStarted,
            participants: const [],
            clearError: true,
          );
          await _initAbly(normalizedCode, deviceId);
          if (!mounted) return false;
          await _syncGuestStatus(normalizedCode, deviceId);
          if (!mounted) return false;
          final ablyService = _ref.read(ablyServiceProvider);
          final canStartNow = state.participantStatus == 'approved' &&
              state.sessionStarted &&
              ablyService.hasPublishCapability;
          state = state.copyWith(
            status: canStartNow ? SessionStatus.tracking : SessionStatus.waiting,
          );
          if (state.participantStatus == 'approved' &&
              !ablyService.hasPublishCapability) {
            unawaited(_upgradeGuestTokenIfNeeded(normalizedCode));
          }
          return true;
        }
      } catch (e) {
        debugPrint('[Session] reconnectSession failed: $e');
        // Fall back to regular join if reconnection fails
      }

      // Fallback to regular join if reconnection fails
      final session = await _api.joinSession(normalizedCode, deviceId);
      final resolvedCode = session.code.trim().toUpperCase();
      state = state.copyWith(
        session: session.copyWith(code: resolvedCode),
        deviceId: deviceId,
        isHost: false,
        participantStatus: session.participantStatus,
        sessionStarted: session.sessionStarted,
        participants: const [],
        clearError: true,
      );
      await _initAbly(resolvedCode, deviceId);
      if (!mounted) return false;
      await _syncGuestStatus(resolvedCode, deviceId);
      if (!mounted) return false;
      final ablyService = _ref.read(ablyServiceProvider);
      final canStartNow = state.participantStatus == 'approved' &&
          state.sessionStarted &&
          ablyService.hasPublishCapability;
      state = state.copyWith(
        status: canStartNow ? SessionStatus.tracking : SessionStatus.waiting,
      );
      if (state.participantStatus == 'approved' &&
          !ablyService.hasPublishCapability) {
        unawaited(_upgradeGuestTokenIfNeeded(resolvedCode));
      }
      return true;
    } catch (e) {
      // Room is gone — clear stale key and drop back to idle.
      await _clearSessionToken(normalizedCode);
      await _clearActiveSession();
      state = state.copyWith(
        status: SessionStatus.idle,
        errorMessage: _friendlyError(e),
      );
      return false;
    }
  }

  void _onAblyConnectionStateChanged(ably.ConnectionState connectionState) {
    if (!mounted) return;
    switch (connectionState) {
      case ably.ConnectionState.disconnected:
      case ably.ConnectionState.suspended:
      case ably.ConnectionState.failed:
        _handleDisconnect();
        break;
      case ably.ConnectionState.connected:
        unawaited(_handleReconnect());
        break;
      default:
        break;
    }
  }

  /// Handle network disconnect events
  void _handleDisconnect() {
    if (state.session == null) return;
    if (state.status == SessionStatus.waiting ||
        state.status == SessionStatus.tracking) {
      state = state.copyWith(status: SessionStatus.disconnected);
    }
  }

  /// Handle network reconnect events.
  ///
  /// A temporary transport drop must preserve the guest's approved identity.
  /// If the backend presence webhook marked this guest `disconnected` during
  /// the outage, `POST /session/reconnect` restores `approved` (it only
  /// restores approval when the last disconnect came from `approved`; left
  /// participants stay blocked). We also pick up `sessionStarted` in case the
  /// host started while we were offline, and re-authorize the Ably token if
  /// the renewal during the outage came back restricted.
  Future<void> _handleReconnect() async {
    if (!mounted || state.status != SessionStatus.disconnected) return;

    final code = state.session?.code;
    final deviceId = state.deviceId;
    if (code == null || deviceId == null) return;

    if (state.isHost) {
      state = state.copyWith(
        status: state.sessionStarted
            ? SessionStatus.tracking
            : SessionStatus.waiting,
      );
      return;
    }

    String restoredStatus = state.participantStatus;
    bool started = state.sessionStarted;
    final revisionBefore = _participantRevision;

    try {
      final data = await _api.reconnectSession(code, deviceId);
      if (!mounted || state.status != SessionStatus.disconnected) return;

      final statusCode = data['statusCode'];
      if (statusCode == 404 || statusCode == 410) {
        _handleRemoteTermination();
        return;
      }
      if (statusCode == 401 || statusCode == 403) {
        state = state.copyWith(
          status: SessionStatus.waiting,
          errorMessage:
              'Reconnection failed. Please leave and rejoin the session.',
        );
        return;
      }

      if (data['success'] == true) {
        final stale = _participantRevision != revisionBefore;
        if (stale) {
          // A newer realtime event arrived while the HTTP call was in flight:
          // keep its participant status and only merge sessionStarted forward.
          restoredStatus = state.participantStatus;
          started = state.sessionStarted || data['sessionStarted'] == true;
          state = state.copyWith(sessionStarted: started);
        } else {
          final reported = data['status']?.toString();
          if (reported != null && reported.isNotEmpty) {
            restoredStatus = reported;
          }
          if (data['sessionStarted'] == true) started = true;
          state = state.copyWith(
            participantStatus: restoredStatus,
            sessionStarted: started,
          );
        }
      }
    } catch (e) {
      debugPrint('[Session] Reconnect status restore failed: $e');
    }

    if (!mounted || state.status != SessionStatus.disconnected) return;

    // Re-read current state: lifecycle events may have arrived during the
    // HTTP call or token upgrade.
    if (state.participantStatus == 'approved' &&
        !_ref.read(ablyServiceProvider).hasPublishCapability) {
      await _upgradeGuestTokenIfNeeded(code);
      if (!mounted || state.status != SessionStatus.disconnected) return;
    }

    final ablyService = _ref.read(ablyServiceProvider);
    final canTrack = state.participantStatus == 'approved' &&
        state.sessionStarted &&
        ablyService.hasPublishCapability;
    state = state.copyWith(
      status: canTrack ? SessionStatus.tracking : SessionStatus.waiting,
      clearError: canTrack,
    );
  }

  /// Crash-recovery rejoin: validates the room is still alive. Returns true
  /// if rejoin succeeded so the UI can navigate to the waiting room — a
  /// rejoining guest is `pending` again until the host approves them.
  Future<bool> rejoinSession(String code) async {
    final normalizedInput = code.trim().toUpperCase();
    state = state.copyWith(status: SessionStatus.loading, clearError: true);
    try {
      final id = await _getUuid();
      final session = await _api.joinSession(normalizedInput, id);
      final normalizedCode = session.code.trim().toUpperCase();

      state = state.copyWith(
        session: session.copyWith(code: normalizedCode),
        deviceId: id,
        isHost: false,
        participantStatus: session.participantStatus,
        sessionStarted: session.sessionStarted,
        participants: const [],
        clearError: true,
      );
      await _initAbly(normalizedCode, id);
      if (!mounted) return false;
      await _syncGuestStatus(normalizedCode, id);
      if (!mounted) return false;
      final ablyService = _ref.read(ablyServiceProvider);
      final canStartNow = state.participantStatus == 'approved' &&
          state.sessionStarted &&
          ablyService.hasPublishCapability;
      state = state.copyWith(
        status: canStartNow ? SessionStatus.tracking : SessionStatus.waiting,
      );
      if (state.participantStatus == 'approved' &&
          !ablyService.hasPublishCapability) {
        unawaited(_upgradeGuestTokenIfNeeded(normalizedCode));
      }
      return true;
    } catch (e) {
      // Room is gone — clear stale key and drop back to idle.
      await _clearSessionToken(normalizedInput);
      await _clearActiveSession();
      state = state.copyWith(
        status: SessionStatus.idle,
        errorMessage: _friendlyError(e),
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
    unawaited(_clearActiveSession());
    _ref.read(ablyServiceProvider).dispose();
    _ref.read(mapThemeProvider.notifier).clearOverride();
    state = state.copyWith(status: SessionStatus.terminated);
  }

  // ── Utility ───────────────────────────────────────────────────────────────

  void clearError() {
    if (state.errorMessage != null) {
      state = state.copyWith(clearError: true);
    }
  }

  Future<Map<String, dynamic>> loadSessionDetails(String code) {
    return _api.getSessionDetails(code);
  }

  String _friendlyError(Object err) {
    if (err is ApiException) {
      switch (err.statusCode) {
        case 401:
          return 'Session authorization failed. Please rejoin the session.';
        case 403:
          return err.message.isNotEmpty
              ? err.message
              : 'You do not have permission to access this session.';
        case 404:
          return 'Session code not found. Check the code and try again.';
        case 410:
          return 'This session is no longer active.';
      }
      if (err.message.isNotEmpty) return err.message;
    }
    final raw = err.toString();
    if (raw.contains('SocketException') || raw.contains('Failed host lookup')) {
      return 'No internet connection. Check your Wi-Fi or data.';
    }
    if (raw.contains('TimeoutException')) {
      return 'Server is waking up. Please try again in 10 seconds.';
    }
    if (raw.contains('404') || raw.contains('Invalid session')) {
      return 'Session code not found. Check the code and try again.';
    }
    return 'Connection failed. Please try again.';
  }

  @override
  void dispose() {
    _presenceSub?.cancel();
    _presenceSub = null;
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
