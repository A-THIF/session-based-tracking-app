import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum MapThemePreference { dark, light, system }

enum TravelMode { walking, driving }

class AppSettings {
  final MapThemePreference mapThemePreference;
  final TravelMode defaultTravelMode;
  final bool batteryAwarePolling;

  const AppSettings({
    this.mapThemePreference = MapThemePreference.dark,
    this.defaultTravelMode = TravelMode.walking,
    this.batteryAwarePolling = true,
  });

  AppSettings copyWith({
    MapThemePreference? mapThemePreference,
    TravelMode? defaultTravelMode,
    bool? batteryAwarePolling,
  }) {
    return AppSettings(
      mapThemePreference: mapThemePreference ?? this.mapThemePreference,
      defaultTravelMode: defaultTravelMode ?? this.defaultTravelMode,
      batteryAwarePolling: batteryAwarePolling ?? this.batteryAwarePolling,
    );
  }
}

class SettingsNotifier extends StateNotifier<AppSettings> {
  static const kMapThemeKey = 'settings_map_theme';
  static const kTravelModeKey = 'settings_travel_mode';
  static const kBatteryPollingKey = 'settings_battery_polling';

  final Future<SharedPreferences> Function() _prefsFactory;

  SettingsNotifier({
    Future<SharedPreferences> Function()? prefsFactory,
    bool loadOnInit = true,
  })  : _prefsFactory = prefsFactory ?? SharedPreferences.getInstance,
        super(const AppSettings()) {
    if (loadOnInit) {
      unawaited(load());
    }
  }

  Future<void> load() async {
    try {
      final prefs = await _prefsFactory();
      final themeRaw = prefs.getString(kMapThemeKey);
      final travelRaw = prefs.getString(kTravelModeKey);
      final battery = prefs.getBool(kBatteryPollingKey);

      state = AppSettings(
        mapThemePreference: _parseTheme(themeRaw),
        defaultTravelMode: _parseTravelMode(travelRaw),
        batteryAwarePolling: battery ?? true,
      );
    } catch (_) {
      // Keep safe defaults if SharedPreferences is unavailable.
    }
  }

  Future<void> setMapThemePreference(MapThemePreference pref) async {
    state = state.copyWith(mapThemePreference: pref);
    try {
      final prefs = await _prefsFactory();
      await prefs.setString(kMapThemeKey, pref.name);
    } catch (_) {}
  }

  Future<void> setDefaultTravelMode(TravelMode mode) async {
    state = state.copyWith(defaultTravelMode: mode);
    try {
      final prefs = await _prefsFactory();
      await prefs.setString(kTravelModeKey, mode.name);
    } catch (_) {}
  }

  Future<void> setBatteryAwarePolling(bool enabled) async {
    state = state.copyWith(batteryAwarePolling: enabled);
    try {
      final prefs = await _prefsFactory();
      await prefs.setBool(kBatteryPollingKey, enabled);
    } catch (_) {}
  }

  static MapThemePreference _parseTheme(String? raw) {
    switch (raw) {
      case 'light':
        return MapThemePreference.light;
      case 'system':
        return MapThemePreference.system;
      case 'dark':
      default:
        return MapThemePreference.dark;
    }
  }

  static TravelMode _parseTravelMode(String? raw) {
    switch (raw) {
      case 'driving':
        return TravelMode.driving;
      case 'walking':
      default:
        return TravelMode.walking;
    }
  }
}

final settingsProvider =
    StateNotifierProvider<SettingsNotifier, AppSettings>(
      (ref) => SettingsNotifier(),
    );
