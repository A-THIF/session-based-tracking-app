// lib/src/services/routing_service.dart

import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/constants.dart';
import '../utils/route_metrics.dart';

/// Road route response model.
class RoadRoute {
  final List<LatLng> points;
  final double distanceMeters;
  final int durationSeconds;

  /// True when the line is a straight-line estimate rather than a road route.
  /// Set either by the backend (`isFallback` / `provider: 'fallback'`) or
  /// locally when routing failed or returned unusable data.
  final bool isFallback;

  /// Which provider produced the geometry: `stadia`, `ors`, `fallback` or
  /// `local` when this client synthesised the straight line.
  final String provider;

  const RoadRoute({
    required this.points,
    required this.distanceMeters,
    required this.durationSeconds,
    this.isFallback = false,
    this.provider = 'unknown',
  });

  /// Straight line between the two points with honest, non-zero metrics.
  ///
  /// The previous fallback returned `0` for both distance and duration, which
  /// the tracking card rendered as "0 m" and "0s" — indistinguishable from
  /// being on top of the peer.
  factory RoadRoute.fallback(
    LatLng start,
    LatLng end, {
    List<LatLng>? points,
  }) {
    final distance = const Distance().as(LengthUnit.Meter, start, end);
    return RoadRoute(
      points: points ?? [start, end],
      distanceMeters: distance,
      durationSeconds: RouteMetrics.walkingSeconds(distance),
      isFallback: true,
      provider: 'local',
    );
  }

  /// Parses one backend/provider payload, or returns null when the payload is
  /// unusable (missing/!finite points, or no positive metrics).
  static RoadRoute? tryParse(dynamic data, LatLng start, LatLng end) {
    if (data is! Map) return null;

    final rawPoints = data['points'];
    if (rawPoints is! List) return null;

    final points = <LatLng>[];
    for (final raw in rawPoints) {
      if (raw is! Map) continue;
      final lat = raw['latitude'];
      final lng = raw['longitude'];
      if (lat is! num || lng is! num) continue;
      if (!lat.isFinite || !lng.isFinite) continue;
      if (lat < -90 || lat > 90 || lng < -180 || lng > 180) continue;
      points.add(LatLng(lat.toDouble(), lng.toDouble()));
    }
    if (points.length < 2) return null;

    final providerRaw = data['provider'];
    final provider = providerRaw is String && providerRaw.isNotEmpty
        ? providerRaw
        : 'unknown';
    final backendFallback = data['isFallback'] == true || provider == 'fallback';

    final distance = (data['distanceMeters'] as num?)?.toDouble();
    final duration = (data['durationSeconds'] as num?)?.toInt();

    // The backend's own straight-line fallback omits metrics. Keep the shape
    // it returned, but compute real numbers instead of showing zeros — and
    // keep it flagged as a fallback.
    if (distance == null ||
        distance <= 0 ||
        duration == null ||
        duration <= 0) {
      return RoadRoute.fallback(start, end, points: points);
    }

    return RoadRoute(
      points: points,
      distanceMeters: distance,
      durationSeconds: duration,
      isFallback: backendFallback,
      provider: provider,
    );
  }
}

class RoutingService {
  RoutingService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  /// Reads the per-session credential saved by [ApiService] so the backend
  /// routing endpoint can authorize the calling member.
  Future<String?> _sessionToken(String? code) async {
    if (code == null || code.isEmpty) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString('session_token_$code');
    } catch (_) {
      return null;
    }
  }

  /// Fetches road-snapped route from backend.
  ///
  /// When [sessionCode] is supplied the request carries its session
  /// credential. Authorization/validation failures and network errors return a
  /// straight-line [RoadRoute] flagged `isFallback: true` so the UI can say so.
  Future<RoadRoute> getWaterfallRoute(
    LatLng start,
    LatLng end, {
    String? sessionCode,
    String? deviceId,
    String mode = 'walking',
  }) async {
    final query = {
      'startLat': start.latitude.toString(),
      'startLng': start.longitude.toString(),
      'endLat': end.latitude.toString(),
      'endLng': end.longitude.toString(),
      'mode': mode,
      if (sessionCode != null && sessionCode.isNotEmpty)
        'sessionCode': sessionCode,
      if (deviceId != null && deviceId.isNotEmpty) 'deviceId': deviceId,
    };
    final url = Uri.parse(
      '${AppConfig.baseUrl}/session/route/path',
    ).replace(queryParameters: query);

    final token = await _sessionToken(sessionCode);

    try {
      final response = await _client
          .get(
            url,
            headers: {
              if (token != null && token.isNotEmpty) 'x-session-token': token,
            },
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final parsed = RoadRoute.tryParse(
          jsonDecode(response.body),
          start,
          end,
        );
        if (parsed != null) return parsed;
        debugPrint('[RoutingService] Unusable response, using straight line.');
      } else {
        debugPrint(
          '[RoutingService] HTTP ${response.statusCode}, using straight line.',
        );
      }
    } catch (e) {
      debugPrint('[RoutingService] Error: $e');
    }

    return RoadRoute.fallback(start, end);
  }
}
