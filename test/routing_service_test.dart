import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:session_based_tracking_app/src/services/routing_service.dart';

const _start = LatLng(12.90, 80.20);
const _end = LatLng(13.05, 80.30);

RoutingService serviceReturning(
  int status,
  Object body, {
  void Function(http.Request request)? onRequest,
}) {
  return RoutingService(
    client: MockClient((request) async {
      onRequest?.call(request);
      return http.Response(
        body is String ? body : jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
      );
    }),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('routing response parsing', () {
    test('reads provider points, distance and duration', () {
      final route = RoadRoute.tryParse({
        'provider': 'stadia',
        'points': [
          {'latitude': 12.90, 'longitude': 80.20},
          {'latitude': 12.95, 'longitude': 80.25},
        ],
        'distanceMeters': 8400.5,
        'durationSeconds': 900,
      }, _start, _end);

      expect(route, isNotNull);
      expect(route!.points, hasLength(2));
      expect(route.distanceMeters, 8400.5);
      expect(route.durationSeconds, 900);
      expect(route.isFallback, isFalse);
    });

    test('rejects payloads with fewer than two usable points', () {
      expect(
        RoadRoute.tryParse({
          'points': [
            {'latitude': 12.90, 'longitude': 80.20},
          ],
          'distanceMeters': 10,
          'durationSeconds': 10,
        }, _start, _end),
        isNull,
      );

      expect(
        RoadRoute.tryParse({
          'points': [
            {'latitude': 'oops', 'longitude': 80.20},
            {'latitude': 13.05, 'longitude': 80.30},
          ],
          'distanceMeters': 10,
          'durationSeconds': 10,
        }, _start, _end),
        isNull,
      );

      expect(RoadRoute.tryParse({'points': 'nope'}, _start, _end), isNull);
      expect(RoadRoute.tryParse(null, _start, _end), isNull);
    });

    test('missing metrics produce real numbers, never zeros', () {
      // This is exactly what the backend's straight-line fallback used to
      // return: valid points, null metrics.
      final route = RoadRoute.tryParse({
        'provider': 'fallback',
        'points': [
          {'latitude': 12.90, 'longitude': 80.20},
          {'latitude': 13.05, 'longitude': 80.30},
        ],
        'distanceMeters': null,
        'durationSeconds': null,
      }, _start, _end);

      expect(route, isNotNull);
      expect(route!.isFallback, isTrue);
      expect(route.distanceMeters, greaterThan(1000));
      expect(route.durationSeconds, greaterThan(0));
    });

    test('preserves the backend provider and fallback flag', () {
      final road = RoadRoute.tryParse({
        'provider': 'ors',
        'isFallback': false,
        'points': [
          {'latitude': 12.90, 'longitude': 80.20},
          {'latitude': 13.05, 'longitude': 80.30},
        ],
        'distanceMeters': 15000,
        'durationSeconds': 1200,
      }, _start, _end);
      expect(road!.provider, 'ors');
      expect(road.isFallback, isFalse);

      final fallback = RoadRoute.tryParse({
        'provider': 'fallback',
        'isFallback': true,
        'points': [
          {'latitude': 12.90, 'longitude': 80.20},
          {'latitude': 13.05, 'longitude': 80.30},
        ],
        'distanceMeters': 15000,
        'durationSeconds': 1200,
      }, _start, _end);
      expect(fallback!.provider, 'fallback');
      expect(fallback.isFallback, isTrue);
    });
  });

  group('getWaterfallRoute', () {
    test('requests the backend route endpoint with both endpoints', () async {
      Uri? requested;
      final service = serviceReturning(
        200,
        {
          'points': [
            {'latitude': 12.90, 'longitude': 80.20},
            {'latitude': 13.05, 'longitude': 80.30},
          ],
          'distanceMeters': 15000,
          'durationSeconds': 1200,
        },
        onRequest: (request) => requested = request.url,
      );

      final route = await service.getWaterfallRoute(_start, _end);

      expect(requested, isNotNull);
      expect(requested!.path, endsWith('/session/route/path'));
      expect(requested!.queryParameters['startLat'], '12.9');
      expect(requested!.queryParameters['endLng'], '80.3');
      expect(route.distanceMeters, 15000);
      expect(route.points, hasLength(2));
    });

    test('sends session credential, session code, device and mode', () async {
      // F-05: the routing service reads the credential from secure storage.
      FlutterSecureStorage.setMockInitialValues({
        'session_token_ABC123': 'route-token',
      });
      http.Request? captured;
      final service = serviceReturning(
        200,
        {
          'points': [
            {'latitude': 12.90, 'longitude': 80.20},
            {'latitude': 13.05, 'longitude': 80.30},
          ],
          'distanceMeters': 15000,
          'durationSeconds': 1200,
        },
        onRequest: (request) => captured = request,
      );

      await service.getWaterfallRoute(
        _start,
        _end,
        sessionCode: 'ABC123',
        deviceId: 'device-1',
        mode: 'driving',
      );

      expect(captured, isNotNull);
      expect(captured!.headers['x-session-token'], 'route-token');
      expect(captured!.url.queryParameters['sessionCode'], 'ABC123');
      expect(captured!.url.queryParameters['deviceId'], 'device-1');
      expect(captured!.url.queryParameters['mode'], 'driving');
    });

    test('non-200 responses fall back to a straight line', () async {
      final service = serviceReturning(502, {'error': 'upstream'});

      final route = await service.getWaterfallRoute(_start, _end);

      expect(route.isFallback, isTrue);
      expect(route.points, hasLength(2));
      expect(route.distanceMeters, greaterThan(1000));
      expect(route.durationSeconds, greaterThan(0));
    });

    test('unparseable bodies fall back instead of throwing', () async {
      final service = serviceReturning(200, 'not json at all');

      final route = await service.getWaterfallRoute(_start, _end);

      expect(route.isFallback, isTrue);
      expect(route.distanceMeters, greaterThan(0));
    });
  });
}
