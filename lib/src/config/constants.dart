import 'env.dart';

enum MapTheme { dark, light }

class AppConfig {
  // 🟢 FIXED: Use the obfuscated Env variable, don't hardcode!
  static final String baseUrl = Env.backendUrl;
  // F-11: provider API keys stay on the backend only; nothing client-side.

  /// Geoapify map style served by our backend.
  ///
  /// The backend holds the Geoapify key and proxies the style + vector tiles,
  /// so no map provider key ever ships inside the app.
  static final String mapStyleUrl =
      '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/map/style';

  /// Style endpoint for a specific theme. The backend chooses the configured
  /// light/dark Geoapify style name; the client only selects the theme.
  static String mapStyleUrlForTheme(MapTheme theme) =>
      '$mapStyleUrl?theme=${theme.name}';

  static const int routeUpdateIntervalSeconds = 60;
  static const int routeUpdateDistanceMeters = 200;
}
