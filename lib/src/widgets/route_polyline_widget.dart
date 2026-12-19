import 'dart:ui' show Color;
import 'package:latlong2/latlong.dart';
import 'package:maplibre/maplibre.dart';
import '../theme/trace_colors.dart';

/// Builds the route line as MapLibre style layers.
///
/// Three stacked lines recreate the neon glow for a road route: a wide
/// translucent base, a mid rim and a solid core on top.
///
/// When [isFallback] is true the geometry is only a straight-line estimate, so
/// it is drawn in warning amber with a dashed core — visually distinct from a
/// road route instead of pretending to be one.
List<Layer> buildRoutePolylineLayers(
  List<LatLng> routePoints, {
  bool isFallback = false,
}) {
  if (routePoints.isEmpty) return const [];

  final geometry = LineString.from(
    routePoints
        .map((p) => Geographic(lon: p.longitude, lat: p.latitude))
        .toList(growable: false),
  );
  final Feature<LineString> feature = Feature(geometry: geometry);

  const fallbackColor = Color(0xFFFFB74D);
  final color = isFallback ? fallbackColor : TraceColors.neonTeal;

  return [
    // Layer 1 — Base glow / halo (bottom)
    PolylineLayer(
      id: 'route-glow',
      polylines: [feature],
      color: Expression.literal(
        color.withValues(alpha: isFallback ? 0.14 : 0.2),
      ),
      width: Expression<num>.literal(isFallback ? 9 : 12),
    ),
    // Layer 2 — Outer rim (middle)
    PolylineLayer(
      id: 'route-rim',
      polylines: [feature],
      color: Expression.literal(
        color.withValues(alpha: isFallback ? 0.4 : 0.5),
      ),
      width: Expression<num>.literal(isFallback ? 5 : 7),
      dashArray: isFallback
          ? const Expression<List<num>>.literal([3, 2])
          : null,
    ),
    // Layer 3 — Inner core (top)
    PolylineLayer(
      id: 'route-core',
      polylines: [feature],
      color: Expression.literal(color),
      width: Expression<num>.literal(isFallback ? 2.5 : 3.5),
      dashArray: isFallback
          ? const Expression<List<num>>.literal([2, 2])
          : null,
    ),
  ];
}
