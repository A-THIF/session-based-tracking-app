import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../config/constants.dart';

/// Selected map theme. The backend maps `dark` / `light` to the configured
/// Geoapify style names and proxies the tiles; the key stays server-side.
class MapThemeNotifier extends StateNotifier<MapTheme> {
  MapThemeNotifier() : super(MapTheme.dark);

  void toggle() {
    state = state == MapTheme.dark ? MapTheme.light : MapTheme.dark;
  }

  void set(MapTheme theme) {
    state = theme;
  }
}

final mapThemeProvider = StateNotifierProvider<MapThemeNotifier, MapTheme>(
  (ref) => MapThemeNotifier(),
);
