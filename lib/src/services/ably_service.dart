// lib/src/services/ably_service.dart

import 'dart:async';
import 'package:ably_flutter/ably_flutter.dart' as ably;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'api_service.dart';
import 'ably_channels.dart';
import 'ably_capabilities.dart';
import 'ably_token_details.dart';

class AblyService {
  AblyService({ApiService? apiService})
      : _apiService = apiService ?? ApiService();

  final ApiService _apiService;
  ably.Realtime? _realtime;
  ably.RealtimeChannel? _channel;
  ably.RealtimeChannel? _locationChannel;
  StreamSubscription<ably.ConnectionStateChange>? _connectionSub;
  StreamSubscription<ably.ChannelStateChange>? _channelStateSub;

  /// Invoked for every Ably connection state transition so the session layer
  /// can surface disconnection and reconnection to the UI.
  void Function(ably.ConnectionState state)? onConnectionStateChanged;

  bool get isInitialized => _channel != null && _realtime != null;

  String? clientId;
  String? _initializedSessionCode;
  bool _hasPublishCapability = false;

  bool get hasPublishCapability => _hasPublishCapability;

  bool _tokenGrantsPublish(Map<String, dynamic> tokenMap) {
    // Location publishing is authorized only by the explicit
    // `locationCapabilities` array. Missing/malformed data fails closed.
    return locationPublishAuthorizedFromToken(tokenMap);
  }

  /// Builds the `authCallback` used by `ably.ClientOptions`.
  ///
  /// Returns the already-fetched bootstrap token (with full `TokenDetails`
  /// metadata) on its first call, then fetches fresh tokens from the backend
  /// on every subsequent call (`realtime.auth.authorize()` or automatic SDK
  /// renewal). Updates [hasPublishCapability] only after a refreshed token
  /// parses successfully.
  @visibleForTesting
  ably.AuthCallback createAuthCallback(
    String sessionCode,
    Map<String, dynamic> bootstrapTokenMap,
  ) {
    ably.TokenDetails? bootstrapToken =
        buildAblyTokenDetails(bootstrapTokenMap);

    return (ably.TokenParams params) async {
      final pending = bootstrapToken;
      if (pending != null) {
        // Consume synchronously before any await so concurrent calls cannot
        // reuse the bootstrap token.
        bootstrapToken = null;
        debugPrint('[AblyService] Token request — returning bootstrap token');
        return pending;
      }

      debugPrint('[AblyService] Token renewal — fetching fresh token');
      final tokenData = await _apiService.getAblyToken(sessionCode);
      final tokenDetails = buildAblyTokenDetails(tokenData);
      _hasPublishCapability = _tokenGrantsPublish(tokenData);
      return tokenDetails;
    };
  }

  /// Exposed for unit testing of the bootstrap capability state.
  @visibleForTesting
  void setBootstrapPublishCapability(bool value) {
    _hasPublishCapability = value;
  }

  // ── Init ────────────────────────────────────────────────────────────────

  Future<void> initAbly(String sessionCode, String deviceId) async {
    // Guard: skip if already initialized for the same session + device
    if (_channel != null &&
        clientId == deviceId &&
        _initializedSessionCode == sessionCode) {
      debugPrint(
        '[AblyService] Already initialized for $deviceId on $sessionCode, skipping.',
      );
      return;
    }

    // Dispose old connection before re-initializing
    if (_realtime != null) {
      debugPrint('[AblyService] Disposing old connection before re-init.');
      _connectionSub?.cancel();
      _connectionSub = null;
      _channelStateSub?.cancel();
      _channelStateSub = null;
      _realtime!.close();
      _realtime = null;
      _channel = null;
      _locationChannel = null;
      clientId = null;
      _initializedSessionCode = null;
      _hasPublishCapability = false;
    }

    try {
      final tokenMap = await _apiService.getAblyToken(sessionCode);
      final authCallback = createAuthCallback(sessionCode, tokenMap);

      clientId = deviceId;
      _initializedSessionCode = sessionCode;
      _hasPublishCapability = _tokenGrantsPublish(tokenMap);

      final opts = ably.ClientOptions();
      opts.clientId = deviceId;
      opts.echoMessages = false;
      opts.authCallback = authCallback;

      _realtime = ably.Realtime(options: opts);
      _connectionSub = _realtime!.connection.on().listen((stateChange) {
        debugPrint(
          '[AblyService] Connection ${stateChange.previous} -> ${stateChange.current}'
          '${stateChange.reason != null ? ' (${stateChange.reason!.message})' : ''}',
        );
        onConnectionStateChanged?.call(stateChange.current);
      });
      await _realtime!.connect();

      _channel = _realtime!.channels.get(lifecycleChannelName(sessionCode));
      _locationChannel = null;
      _channelStateSub = _channel!.on().listen((stateChange) {
        debugPrint(
          '[AblyService] Channel ${lifecycleChannelName(sessionCode)} ${stateChange.previous} -> ${stateChange.current}'
          '${stateChange.reason != null ? ' (${stateChange.reason!.message})' : ''}',
        );
      });

      debugPrint(
        '[AblyService] Connected as $deviceId on ${lifecycleChannelName(sessionCode)} (publish=$_hasPublishCapability)',
      );
    } catch (e) {
      debugPrint('[AblyService] Init failed: $e');
      clientId = null;
      _initializedSessionCode = null;
      _hasPublishCapability = false;
      rethrow;
    }
  }

  /// Forces Ably to re-authorize via [authCallback] so a newly approved guest
  /// upgrades from subscribe/presence-only to publish/history capabilities
  /// without tearing down existing channel listeners.
  Future<bool> upgradeToken(String sessionCode) async {
    final realtime = _realtime;
    if (realtime == null) {
      debugPrint('[AblyService] upgradeToken skipped: realtime not initialized');
      return false;
    }
    try {
      // Force re-authorization to get updated capabilities from the backend
      await realtime.auth.authorize();
      
      // The authCallback should have been triggered and updated _hasPublishCapability
      // with the new token's location capabilities
      debugPrint(
        '[AblyService] Token upgraded for session_$sessionCode (publish=$_hasPublishCapability)',
      );
      
      // Verify the new token actually grants publish capability
      if (!_hasPublishCapability) {
        debugPrint('[AblyService] Warning: Token upgrade completed but no publish capability');
      }
      
      return _hasPublishCapability;
    } catch (e) {
      debugPrint('[AblyService] Token upgrade failed for $sessionCode: $e');
      rethrow;
    }
  }

  // ── Channels ─────────────────────────────────────────────────────────────

  /// Lazily resolves the location channel. Returns null unless this client is
  /// approved/host and holds publish capability, so pending guests can never
  /// subscribe to or publish peer locations.
  ably.RealtimeChannel? _resolveLocationChannel() {
    final sessionCode = _initializedSessionCode;
    final realtime = _realtime;
    if (sessionCode == null || realtime == null) return null;
    final name = locationChannelForAccess(
      sessionCode,
      canPublish: _hasPublishCapability,
    );
    if (name == null) return null;
    return _locationChannel ??= realtime.channels.get(name);
  }

  // ── Location ─────────────────────────────────────────────────────────────

  void publishLocation(
    String deviceId,
    double lat,
    double lng, {
    double heading = 0,
    double speed = 0, // ADD
  }) {
    // Connection already torn down (session ended / left) or no location
    // permission (pending guest): drop the packet instead of throwing.
    final channel = _resolveLocationChannel();
    if (channel == null) return;

    channel
        .publish(
          name: 'location_update',
          data: {
            'lat': lat,
            'lng': lng,
            'deviceId': deviceId,
            'heading': heading,
            'speed': speed,
          },
        )
        .catchError((Object err) {
          debugPrint('[AblyService] publishLocation failed: $err');
        });
  }

  Stream<ably.Message> getLocationStream() {
    final channel = _resolveLocationChannel();
    if (channel == null) {
      debugPrint('[AblyService] Location stream unavailable (no permission).');
      return const Stream.empty();
    }
    return channel.subscribe();
  }

  // ── Session state ─────────────────────────────────────────────────────────
  //
  // Lifecycle events (`session_state`, `participant_status`) are published
  // exclusively by the backend (POST /session/start, /session/end, /approve,
  // /leave, /reconnect and the signed presence webhook). Clients hold no
  // publish capability on the lifecycle channel, so this service intentionally
  // exposes no way to publish them — it only subscribes and reads history.

  Future<bool> hasSessionStarted() async {
    final history = await getChannelHistory(limit: 1);
    if (history.items.isEmpty) return false;
    final msg = history.items.first;
    final data = msg.data as Map?;
    return msg.name == 'session_state' && data?['state'] == 'started';
  }
  void publishSpotlight(bool isOn) {
    final channel = _resolveLocationChannel();
    if (channel == null) return;
    channel.publish(
      name: 'spotlight',
      data: {'active': isOn},
    );
  }

  // ── Presence ──────────────────────────────────────────────────────────────

  static const Duration _kPresenceLocationInterval = Duration(seconds: 10);
  DateTime? _lastPresenceLocationUpdate;

  Future<void> enterPresence(String deviceName) async {
    await _channel?.presence.enter(deviceName);
  }

  /// Updates this member's last known position in Ably presence data on the
  /// restricted location channel (`session_{code}_location`), throttled to at
  /// most once every 10 seconds so late approved joiners see stationary
  /// members while pending/removed/departed guests cannot read it.
  Future<void> updatePresenceLocation({
    required double lat,
    required double lng,
    required double accuracy,
  }) async {
    final channel = _resolveLocationChannel();
    if (channel == null) return;
    final now = DateTime.now();
    if (_lastPresenceLocationUpdate != null &&
        now.difference(_lastPresenceLocationUpdate!) <
            _kPresenceLocationInterval) {
      return;
    }
    _lastPresenceLocationUpdate = now;
    try {
      await channel.presence.update({
        'lat': lat,
        'lng': lng,
        'accuracy': accuracy,
        'ts': now.millisecondsSinceEpoch,
      });
    } catch (e) {
      debugPrint('[AblyService] Presence location update failed: $e');
    }
  }

  Future<List<ably.PresenceMessage>> getLocationPresenceMembers() async {
    final channel = _resolveLocationChannel();
    if (channel == null) return const [];
    try {
      return await channel.presence.get();
    } catch (_) {
      return const [];
    }
  }

  StreamSubscription<ably.PresenceMessage>? subscribeToLocationPresence(
    Function(ably.PresenceMessage) callback,
  ) {
    final channel = _resolveLocationChannel();
    if (channel == null) return null;
    return channel.presence.subscribe().listen(callback);
  }

  StreamSubscription<ably.PresenceMessage>? subscribeToPresence(
    Function(ably.PresenceMessage) callback,
  ) {
    return _channel?.presence.subscribe().listen(
      (message) {
        callback(message);
      },
      onError: (Object err) {
        debugPrint('[AblyService] Presence stream error: $err');
      },
    );
  }

  Future<List<ably.PresenceMessage>> getPresentMembers() async {
    if (_channel == null) return [];
    return await _channel!.presence.get();
  }

  // ── Generic channel subscription ─────────────────────────────────────────

  Stream<ably.Message> subscribeToChannelMessages() {
    if (_channel == null) return const Stream.empty();
    return _channel!.subscribe();
  }

  Future<ably.PaginatedResult<ably.Message>> getChannelHistory({
    int limit = 1,
  }) async {
    if (_channel == null) throw Exception('Channel not ready');
    return await _channel!.history(ably.RealtimeHistoryParams(limit: limit));
  }

  // ── Cleanup ───────────────────────────────────────────────────────────────

  /// Called from [LiveTrackingNotifier._dispose].
  ///
  /// Intentionally does NOT detach `_channel` because [SessionNotifier] shares
  /// the same channel instance for `session_state` and `participant_status`
  /// events; [LiveTrackingNotifier] already cancels its own stream
  /// subscription. Full teardown happens in [dispose].
  void disposeStreams() {
    debugPrint('[AblyService] disposeStreams called (keeping shared channel attached)');
  }

  void dispose() {
    _connectionSub?.cancel();
    _connectionSub = null;
    _channelStateSub?.cancel();
    _channelStateSub = null;
    _realtime?.close();
    _realtime = null;
    _channel = null;
    _locationChannel = null;
    clientId = null;
    _initializedSessionCode = null;
    _hasPublishCapability = false;
  }
}

final ablyServiceProvider = Provider<AblyService>((ref) {
  final service = AblyService();
  ref.onDispose(() => service.dispose());
  return service;
});
