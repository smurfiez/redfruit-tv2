// SPDX-License-Identifier: GPL-3.0-only
// Typed settings backed by SharedPreferences (or an in-memory fake in tests).

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../design/liquid_glass.dart';
import '../design/theme_tokens.dart';
import '../core/player/player_controller.dart' show PlayerBackend, DecodeMode;

export '../core/player/player_controller.dart' show PlayerBackend, DecodeMode;

/// Player picture fitting modes.
enum AspectMode { fit, zoom, fill }

/// One immutable snapshot of every user-visible setting.
@immutable
class AppSettings {
  const AppSettings({
    this.themePreset = AppThemePreset.midnight,
    this.glassFidelity = GlassFidelity.liquidGlass,
    this.localeOverride,
    this.defaultQuality = 1080,
    this.autoDowngradeQuality = true,
    this.homeAutoPlay = true,
    this.autoNextEpisode = true,
    this.crossSeasonAutoPlay = false,
    this.defaultSpeed = 1.0,
    this.rotationDegrees = 0,
    this.aspectMode = AspectMode.fit,
    this.persistentProgressStrip = false,
    this.autoPip = true,
    this.danmakuEnabled = true,
    this.danmakuOpacity = 0.8,
    this.danmakuFontScale = 1.0,
    this.danmakuMaxLanes = 4,
    this.searchUseSystemIme = false,
    this.showFpsCounter = false,
    this.playerBackend = PlayerBackend.exo,
    this.decodeMode = DecodeMode.auto,
  });

  final AppThemePreset themePreset;
  final GlassFidelity glassFidelity;

  /// `null` means "follow the system locale"; otherwise `zh` or `en`.
  final String? localeOverride;

  /// `0` = auto, otherwise one of 480 / 720 / 1080.
  final int defaultQuality;
  final bool autoDowngradeQuality;
  final bool homeAutoPlay;
  final bool autoNextEpisode;
  final bool crossSeasonAutoPlay;
  final double defaultSpeed;
  final int rotationDegrees;
  final AspectMode aspectMode;
  final bool persistentProgressStrip;

  /// iOS only: swiping Home during playback enters Picture in Picture.
  final bool autoPip;
  final bool danmakuEnabled;
  final double danmakuOpacity;
  final double danmakuFontScale;
  final int danmakuMaxLanes;
  final bool searchUseSystemIme;

  /// Overlay a live rendered-FPS badge on the player and Home preview.
  final bool showFpsCounter;

  /// Android playback engine (`exo` / `mpv`); ignored on iOS.
  final PlayerBackend playerBackend;

  /// Android decoder path (`auto` / `hardware` / `software`); ignored on iOS.
  final DecodeMode decodeMode;

  AppSettings copyWith({
    AppThemePreset? themePreset,
    GlassFidelity? glassFidelity,
    String? localeOverride,
    bool clearLocaleOverride = false,
    int? defaultQuality,
    bool? autoDowngradeQuality,
    bool? homeAutoPlay,
    bool? autoNextEpisode,
    bool? crossSeasonAutoPlay,
    double? defaultSpeed,
    int? rotationDegrees,
    AspectMode? aspectMode,
    bool? persistentProgressStrip,
    bool? autoPip,
    bool? danmakuEnabled,
    double? danmakuOpacity,
    double? danmakuFontScale,
    int? danmakuMaxLanes,
    bool? searchUseSystemIme,
    bool? showFpsCounter,
    PlayerBackend? playerBackend,
    DecodeMode? decodeMode,
  }) {
    return AppSettings(
      themePreset: themePreset ?? this.themePreset,
      glassFidelity: glassFidelity ?? this.glassFidelity,
      localeOverride: clearLocaleOverride
          ? null
          : (localeOverride ?? this.localeOverride),
      defaultQuality: defaultQuality ?? this.defaultQuality,
      autoDowngradeQuality: autoDowngradeQuality ?? this.autoDowngradeQuality,
      homeAutoPlay: homeAutoPlay ?? this.homeAutoPlay,
      autoNextEpisode: autoNextEpisode ?? this.autoNextEpisode,
      crossSeasonAutoPlay: crossSeasonAutoPlay ?? this.crossSeasonAutoPlay,
      defaultSpeed: defaultSpeed ?? this.defaultSpeed,
      rotationDegrees: rotationDegrees ?? this.rotationDegrees,
      aspectMode: aspectMode ?? this.aspectMode,
      persistentProgressStrip:
          persistentProgressStrip ?? this.persistentProgressStrip,
      autoPip: autoPip ?? this.autoPip,
      danmakuEnabled: danmakuEnabled ?? this.danmakuEnabled,
      danmakuOpacity: danmakuOpacity ?? this.danmakuOpacity,
      danmakuFontScale: danmakuFontScale ?? this.danmakuFontScale,
      danmakuMaxLanes: danmakuMaxLanes ?? this.danmakuMaxLanes,
      searchUseSystemIme: searchUseSystemIme ?? this.searchUseSystemIme,
      showFpsCounter: showFpsCounter ?? this.showFpsCounter,
      playerBackend: playerBackend ?? this.playerBackend,
      decodeMode: decodeMode ?? this.decodeMode,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AppSettings &&
        other.themePreset == themePreset &&
        other.glassFidelity == glassFidelity &&
        other.localeOverride == localeOverride &&
        other.defaultQuality == defaultQuality &&
        other.autoDowngradeQuality == autoDowngradeQuality &&
        other.homeAutoPlay == homeAutoPlay &&
        other.autoNextEpisode == autoNextEpisode &&
        other.crossSeasonAutoPlay == crossSeasonAutoPlay &&
        other.defaultSpeed == defaultSpeed &&
        other.rotationDegrees == rotationDegrees &&
        other.aspectMode == aspectMode &&
        other.persistentProgressStrip == persistentProgressStrip &&
        other.autoPip == autoPip &&
        other.danmakuEnabled == danmakuEnabled &&
        other.danmakuOpacity == danmakuOpacity &&
        other.danmakuFontScale == danmakuFontScale &&
        other.danmakuMaxLanes == danmakuMaxLanes &&
        other.searchUseSystemIme == searchUseSystemIme &&
        other.showFpsCounter == showFpsCounter &&
        other.playerBackend == playerBackend &&
        other.decodeMode == decodeMode;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    themePreset,
    glassFidelity,
    localeOverride,
    defaultQuality,
    autoDowngradeQuality,
    homeAutoPlay,
    autoNextEpisode,
    crossSeasonAutoPlay,
    defaultSpeed,
    rotationDegrees,
    aspectMode,
    persistentProgressStrip,
    autoPip,
    danmakuEnabled,
    danmakuOpacity,
    danmakuFontScale,
    danmakuMaxLanes,
    searchUseSystemIme,
    showFpsCounter,
    playerBackend,
    decodeMode,
  ]);
}

/// Storage seam so tests never touch platform channels.
abstract class SettingsPersistence {
  Object? get(String key);
  Future<void> set(String key, Object? value);

  static const String themeKey = 'theme_preset';
  static const String glassKey = 'glass_fidelity';
  static const String localeKey = 'locale_override';
  static const String qualityKey = 'default_quality';
  static const String autoDowngradeKey = 'auto_downgrade_quality';
  static const String homeAutoplayKey = 'home_auto_play';
  static const String autoNextKey = 'auto_next_episode';
  static const String crossSeasonKey = 'cross_season_auto_play';
  static const String speedKey = 'default_speed';
  static const String rotationKey = 'rotation_degrees';
  static const String aspectKey = 'aspect_mode';
  static const String progressStripKey = 'persistent_progress_strip';
  static const String autoPipKey = 'player.auto_pip';
  static const String danmakuKey = 'danmaku_enabled';
  static const String danmakuOpacityKey = 'danmaku_opacity';
  static const String danmakuFontKey = 'danmaku_font_scale';
  static const String danmakuLanesKey = 'danmaku_max_lanes';
  static const String searchUseSystemImeKey = 'search_use_system_ime';
  static const String showFpsCounterKey = 'show_fps_counter';
  static const String playerBackendKey = 'player_backend';
  static const String decodeModeKey = 'decode_mode';
}

/// SharedPreferences-backed persistence used by the app.
class SharedPreferencesPersistence implements SettingsPersistence {
  SharedPreferencesPersistence(this._prefs);

  final SharedPreferences _prefs;

  @override
  Object? get(String key) => _prefs.get(key);

  @override
  Future<void> set(String key, Object? value) async {
    if (value == null) {
      await _prefs.remove(key);
      return;
    }
    if (value is bool) await _prefs.setBool(key, value);
    if (value is int) await _prefs.setInt(key, value);
    if (value is double) await _prefs.setDouble(key, value);
    if (value is String) await _prefs.setString(key, value);
  }
}

/// In-memory persistence for tests and previews.
class MapSettingsPersistence implements SettingsPersistence {
  MapSettingsPersistence([Map<String, Object>? values])
    : values = values ?? <String, Object>{};

  final Map<String, Object> values;

  @override
  Object? get(String key) => values[key];

  @override
  Future<void> set(String key, Object? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

/// ABIs that own a 32-bit Skia GLES path (Mali-450 / T720 boxes); these cannot
/// afford a real `BackdropFilter` blur even when the ROM reports a newer API.
const Set<String> legacyGlassAbis = <String>{
  'armeabi-v7a',
  'armeabi',
  'x86',
};

/// Default glass tier for the hardware a `CodecProbeResult` describes.
///
/// This fails **safe**: `apiLevel <= 0` is what a failed or malformed platform
/// probe reports (`CodecProbeResult.unavailable`), so unknown hardware gets the
/// cheap tier instead of the ~15 fps `BackdropFilter` path. The gate also
/// covers Android 7-and-earlier kernels and 32-bit ABIs, which the old
/// API-only check let through on an API 29+ `armeabi-v7a` device.
GlassFidelity defaultGlassFidelityForApiLevel(int apiLevel, {String abi = ''}) {
  final bool unknown = apiLevel <= 0;
  final bool legacyApi = apiLevel <= 28;
  final bool legacyAbi = legacyGlassAbis.contains(abi);
  return unknown || legacyApi || legacyAbi
      ? GlassFidelity.frostedLite
      : GlassFidelity.liquidGlass;
}

/// Whether [defaultGlassFidelityForApiLevel] still allows the full blur tier.
bool supportsLiquidGlass(int apiLevel, {String abi = ''}) =>
    defaultGlassFidelityForApiLevel(apiLevel, abi: abi) ==
    GlassFidelity.liquidGlass;

/// Reads and writes [AppSettings], clamping every value to its legal range.
class SettingsStore {
  SettingsStore(
    this._persistence, {
    this.defaultGlassFidelity = GlassFidelity.liquidGlass,
  });

  final SettingsPersistence _persistence;
  final GlassFidelity defaultGlassFidelity;

  AppSettings load() {
    final defaults = const AppSettings();
    final locale = _persistence.get(SettingsPersistence.localeKey);
    return AppSettings(
      themePreset: _enumByName(
        AppThemePreset.values,
        _persistence.get(SettingsPersistence.themeKey),
        defaults.themePreset,
      ),
      glassFidelity: _enumByName(
        GlassFidelity.values,
        _persistence.get(SettingsPersistence.glassKey),
        defaultGlassFidelity,
      ),
      localeOverride: locale == 'zh' || locale == 'en'
          ? locale as String
          : null,
      defaultQuality: _intIn(
        _persistence.get(SettingsPersistence.qualityKey),
        const <int>[0, 480, 720, 1080],
        defaults.defaultQuality,
      ),
      autoDowngradeQuality: _bool(
        _persistence.get(SettingsPersistence.autoDowngradeKey),
        defaults.autoDowngradeQuality,
      ),
      homeAutoPlay: _bool(
        _persistence.get(SettingsPersistence.homeAutoplayKey),
        defaults.homeAutoPlay,
      ),
      autoNextEpisode: _bool(
        _persistence.get(SettingsPersistence.autoNextKey),
        defaults.autoNextEpisode,
      ),
      crossSeasonAutoPlay: _bool(
        _persistence.get(SettingsPersistence.crossSeasonKey),
        defaults.crossSeasonAutoPlay,
      ),
      defaultSpeed: _doubleIn(
        _persistence.get(SettingsPersistence.speedKey),
        0.75,
        2.0,
        defaults.defaultSpeed,
      ),
      rotationDegrees: _intIn(
        _persistence.get(SettingsPersistence.rotationKey),
        const <int>[0, 90, 180, 270],
        defaults.rotationDegrees,
      ),
      aspectMode: _enumByName(
        AspectMode.values,
        _persistence.get(SettingsPersistence.aspectKey),
        defaults.aspectMode,
      ),
      persistentProgressStrip: _bool(
        _persistence.get(SettingsPersistence.progressStripKey),
        defaults.persistentProgressStrip,
      ),
      autoPip: _bool(
        _persistence.get(SettingsPersistence.autoPipKey),
        defaults.autoPip,
      ),
      danmakuEnabled: _bool(
        _persistence.get(SettingsPersistence.danmakuKey),
        defaults.danmakuEnabled,
      ),
      danmakuOpacity: _doubleIn(
        _persistence.get(SettingsPersistence.danmakuOpacityKey),
        0.3,
        1.0,
        defaults.danmakuOpacity,
      ),
      danmakuFontScale: _doubleIn(
        _persistence.get(SettingsPersistence.danmakuFontKey),
        0.8,
        1.4,
        defaults.danmakuFontScale,
      ),
      danmakuMaxLanes: _intIn(
        _persistence.get(SettingsPersistence.danmakuLanesKey),
        const <int>[2, 3, 4, 5, 6],
        defaults.danmakuMaxLanes,
      ),
      searchUseSystemIme: _bool(
        _persistence.get(SettingsPersistence.searchUseSystemImeKey),
        defaults.searchUseSystemIme,
      ),
      showFpsCounter: _bool(
        _persistence.get(SettingsPersistence.showFpsCounterKey),
        defaults.showFpsCounter,
      ),
      playerBackend: _enumByName(
        PlayerBackend.values,
        _persistence.get(SettingsPersistence.playerBackendKey),
        defaults.playerBackend,
      ),
      decodeMode: _enumByName(
        DecodeMode.values,
        _persistence.get(SettingsPersistence.decodeModeKey),
        defaults.decodeMode,
      ),
    );
  }

  Future<void> save(AppSettings settings) async {
    await _persistence.set(
      SettingsPersistence.themeKey,
      settings.themePreset.name,
    );
    await _persistence.set(
      SettingsPersistence.glassKey,
      settings.glassFidelity.name,
    );
    await _persistence.set(
      SettingsPersistence.localeKey,
      settings.localeOverride,
    );
    await _persistence.set(
      SettingsPersistence.qualityKey,
      settings.defaultQuality,
    );
    await _persistence.set(
      SettingsPersistence.autoDowngradeKey,
      settings.autoDowngradeQuality,
    );
    await _persistence.set(
      SettingsPersistence.homeAutoplayKey,
      settings.homeAutoPlay,
    );
    await _persistence.set(
      SettingsPersistence.autoNextKey,
      settings.autoNextEpisode,
    );
    await _persistence.set(
      SettingsPersistence.crossSeasonKey,
      settings.crossSeasonAutoPlay,
    );
    await _persistence.set(SettingsPersistence.speedKey, settings.defaultSpeed);
    await _persistence.set(
      SettingsPersistence.rotationKey,
      settings.rotationDegrees,
    );
    await _persistence.set(
      SettingsPersistence.aspectKey,
      settings.aspectMode.name,
    );
    await _persistence.set(
      SettingsPersistence.progressStripKey,
      settings.persistentProgressStrip,
    );
    await _persistence.set(SettingsPersistence.autoPipKey, settings.autoPip);
    await _persistence.set(
      SettingsPersistence.danmakuKey,
      settings.danmakuEnabled,
    );
    await _persistence.set(
      SettingsPersistence.danmakuOpacityKey,
      settings.danmakuOpacity,
    );
    await _persistence.set(
      SettingsPersistence.danmakuFontKey,
      settings.danmakuFontScale,
    );
    await _persistence.set(
      SettingsPersistence.danmakuLanesKey,
      settings.danmakuMaxLanes,
    );
    await _persistence.set(
      SettingsPersistence.searchUseSystemImeKey,
      settings.searchUseSystemIme,
    );
    await _persistence.set(
      SettingsPersistence.showFpsCounterKey,
      settings.showFpsCounter,
    );
    await _persistence.set(
      SettingsPersistence.playerBackendKey,
      settings.playerBackend.name,
    );
    await _persistence.set(
      SettingsPersistence.decodeModeKey,
      settings.decodeMode.name,
    );
  }

  static bool _bool(Object? raw, bool fallback) => raw is bool ? raw : fallback;

  static int _intIn(Object? raw, List<int> allowed, int fallback) =>
      raw is int && allowed.contains(raw) ? raw : fallback;

  static double _doubleIn(
    Object? raw,
    double min,
    double max,
    double fallback,
  ) {
    final value = raw is num ? raw.toDouble() : null;
    if (value == null || value < min || value > max) return fallback;
    return value;
  }

  static T _enumByName<T extends Enum>(
    List<T> values,
    Object? raw,
    T fallback,
  ) {
    if (raw is! String) return fallback;
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return fallback;
  }
}

/// Overridden in `main.dart` and in tests; never throws for a default value.
final settingsStoreProvider = Provider<SettingsStore>(
  (ref) => throw UnimplementedError(
    'settingsStoreProvider must be overridden with a SettingsStore',
  ),
);

/// Live settings state; every `update` persists before notifying listeners.
class SettingsController extends StateNotifier<AppSettings> {
  SettingsController(this._store) : super(_store.load());

  final SettingsStore _store;

  Future<void> update(AppSettings Function(AppSettings) change) async {
    final next = change(state);
    state = next;
    await _store.save(next);
  }

  Future<void> setTheme(AppThemePreset preset) =>
      update((s) => s.copyWith(themePreset: preset));

  Future<void> setGlassFidelity(GlassFidelity fidelity) =>
      update((s) => s.copyWith(glassFidelity: fidelity));

  Future<void> setLocale(String? locale) => update(
    (s) => locale == null
        ? s.copyWith(clearLocaleOverride: true)
        : s.copyWith(localeOverride: locale),
  );

  Future<void> setPlayerBackend(PlayerBackend backend) =>
      update((s) => s.copyWith(playerBackend: backend));

  Future<void> setDecodeMode(DecodeMode mode) =>
      update((s) => s.copyWith(decodeMode: mode));
}

final settingsProvider = StateNotifierProvider<SettingsController, AppSettings>(
  (ref) => SettingsController(ref.watch(settingsStoreProvider)),
);
