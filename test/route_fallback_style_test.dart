import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:maplibre/maplibre.dart';
import 'package:session_based_tracking_app/src/widgets/route_polyline_widget.dart';

void main() {
  const points = [LatLng(12.90, 80.20), LatLng(12.95, 80.25), LatLng(13.0, 80.3)];

  test('road route layers are solid neon lines without dashes', () {
    final layers = buildRoutePolylineLayers(points);
    expect(layers, hasLength(3));
    for (final layer in layers) {
      expect(layer, isA<PolylineLayer>());
      expect((layer as PolylineLayer).dashArray, isNull);
    }
  });

  test('fallback straight-line layers are dashed and visually distinct', () {
    final road = buildRoutePolylineLayers(points);
    final fallback = buildRoutePolylineLayers(points, isFallback: true);
    expect(fallback, hasLength(3));
    final core = fallback[2] as PolylineLayer;
    expect(core.dashArray, isNotNull);
    expect(core.color, isNot(equals((road[2] as PolylineLayer).color)));
    expect(fallback.first.id, road.first.id);
  });
}
