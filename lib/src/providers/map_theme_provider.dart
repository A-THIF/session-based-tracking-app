import 'dart:ui';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../config/constants.dart';
import 'settings_provider.dart';

/// Selected map theme. The backend maps `dark` / `light` to the configured
/// Geoapify style names and proxies the tiles; the key stays server-side.
///
/// Follows [settingsProvider]'s `mapThemePreference` (`dark` by default on
/// first launch, or `light`, or `system` which tracks [WidgetsBindingObserver]
/// platform brightness changes). [toggle] applies a temporary session-only
/// override without modifying the saved preference.
class MapThemeNotifier extends StateNotifier<MapTheme>
    with WidgetsBindingObserver {
  final Brightness Function() _readBrightness;
  MapThemePreference _preference;
  MapTheme? _temporaryOverride;
  bool _observing = false;

  MapThemeNotifier({
    MapThemePreference initialPreference = MapThemePreference.dark,
    Brightness Function()? readBrightness,
    bool observePlatformBrightness = true,
  })  : _preference = initialPreference,
        _readBrightness =
            readBrightness ?? (() => PlatformDispatcher.instance.platformBrightness),
        super(_resolve(initialPreference, readBrightness)) {
    if (observePlatformBrightness) {
      try {
        WidgetsBinding.instance.addObserver(this);
        _observing = true;
      } catch (_) {
        // Safe in pure unit tests without WidgetsBinding initialized.
      }
    }
  }

  static MapTheme _resolve(
    MapThemePreference pref,
    Brightness Function()? readBrightness,
  ) {
    switch (pref) {
      case MapThemePreference.light:
        return MapTheme.light;
      case MapThemePreference.dark:
        return MapTheme.dark;
      case MapThemePreference.system:
        final b =
            (readBrightness ?? () => PlatformDispatcher.instance.platformBrightness)();
        return b == Brightness.light ? MapTheme.light : MapTheme.dark;
    }
  }

  void updatePreference(MapThemePreference pref) {
    _preference = pref;
    _temporaryOverride = null;
    state = _resolve(_preference, _readBrightness);
  }

  /// Temporary override for the current map view; does NOT change saved pref.
  void toggle() {
    final next = state == MapTheme.dark ? MapTheme.light : MapTheme.dark;
    _temporaryOverride = next;
    state = next;
  }

  /// Clears any temporary map override so [state] returns to the saved pref.
  void clearOverride() {
    if (_temporaryOverride == null) return;
    _temporaryOverride = null;
    state = _resolve(_preference, _readBrightness);
  }

  void set(MapTheme theme) {
    _temporaryOverride = theme;
    state = theme;
  }

  @override
  void didChangePlatformBrightness() {
    if (_preference == MapThemePreference.system &&
        _temporaryOverride == null) {
      state = _resolve(_preference, _readBrightness);
    }
  }

  @override
  void dispose() {
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
    super.dispose();
  }
}

final mapThemeProvider = StateNotifierProvider<MapThemeNotifier, MapTheme>((ref) {
  final initialPref = ref.read(settingsProvider).mapThemePreference;
  final notifier = MapThemeNotifier(initialPreference: initialPref);
  ref.listen<MapThemePreference>(
    settingsProvider.select((s) => s.mapThemePreference),
    (_, next) => notifier.updatePreference(next),
  );
  return notifier;
});
