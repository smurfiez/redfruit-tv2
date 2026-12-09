// SPDX-License-Identifier: GPL-3.0-only
// Phone Settings: an iOS inset-grouped list over the same `settingsProvider`
// the player and the TV screen read, plus cache and diagnostics utilities.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/bridge.dart';
import '../../../core/codec_probe.dart';
import '../../../core/haptics.dart';
import '../../../design/liquid_glass.dart';
import '../../../design/mobile/mobile_bottom_sheet.dart';
import '../../../design/theme_tokens.dart';
import '../../../di.dart';
import '../../../l10n/app_localizations.dart';
import '../../../data/settings_store.dart';

/// Strings the catalogue does not carry yet.
const String _gplNotice =
    'Redfruit TV2 is free software, licensed under the GNU GPL v3.0 only.';

/// The pushed settings page.
class MobileSettingsScreen extends ConsumerStatefulWidget {
  const MobileSettingsScreen({super.key});

  @override
  ConsumerState<MobileSettingsScreen> createState() =>
      _MobileSettingsScreenState();
}

class _MobileSettingsScreenState extends ConsumerState<MobileSettingsScreen> {
  CodecProbeResult? _probe;
  DiagnosticsDto? _diagnostics;
  int _cacheBytes = 0;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSystem());
  }

  Future<void> _loadSystem() async {
    CodecProbeResult? probe;
    DiagnosticsDto? diagnostics;
    try {
      probe = await ref.read(codecProbeProvider).probe();
    } catch (_) {
      probe = null;
    }
    try {
      diagnostics = await ref.read(bridgeProvider).diagnosticsSnapshot();
    } catch (_) {
      diagnostics = null;
    }
    if (!mounted) return;
    setState(() {
      _probe = probe;
      _diagnostics = diagnostics;
      _cacheBytes = diagnostics?.cacheBytes ?? 0;
    });
  }

  void _back() => Navigator.of(context).maybePop();

  void _update(AppSettings Function(AppSettings settings) change) {
    unawaited(ref.read(settingsProvider.notifier).update(change));
  }

  // ---------------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------------

  Future<void> _clearCache() async {
    if (_clearing) return;
    setState(() => _clearing = true);
    try {
      await ref.read(bridgeProvider).clearImageCache();
    } catch (_) {
      // The cache is best effort; the row still shows the live number.
    }
    AppHaptics.heavy();
    if (!mounted) return;
    setState(() => _cacheBytes = 0);
    await _loadSystem();
    if (!mounted) return;
    setState(() => _clearing = false);
  }

  Future<void> _reregister() async {
    try {
      await ref.read(bridgeProvider).resetDeviceIdentity();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    AppHaptics.medium();
    await _loadSystem();
  }

  Future<void> _pickQuality() async {
    final l10n = AppLocalizations.of(context);
    final settings = ref.read(settingsProvider);
    await showMobileSheet<void>(
      context: context,
      title: l10n.playerQuality,
      initialSize: 0.44,
      builder: (BuildContext sheetContext, ScrollController controller) =>
          _OptionSheet(
            controller: controller,
            options: <_SheetOption>[
              for (final int quality in const <int>[0, 480, 720, 1080])
                _SheetOption(
                  key: 'mobile-settings-quality-$quality',
                  label: quality == 0 ? l10n.mobileQualityAuto : '${quality}p',
                  selected: settings.defaultQuality == quality,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _update(
                      (AppSettings s) => s.copyWith(defaultQuality: quality),
                    );
                  },
                ),
            ],
          ),
    );
  }

  Future<void> _pickSpeed() async {
    final l10n = AppLocalizations.of(context);
    final settings = ref.read(settingsProvider);
    await showMobileSheet<void>(
      context: context,
      title: l10n.playerSpeed,
      initialSize: 0.48,
      builder: (BuildContext sheetContext, ScrollController controller) =>
          _OptionSheet(
            controller: controller,
            options: <_SheetOption>[
              for (final double speed in const <double>[0.75, 1, 1.25, 1.5, 2])
                _SheetOption(
                  key: 'mobile-settings-speed-$speed',
                  label: '${_speedLabel(speed)}×',
                  selected: settings.defaultSpeed == speed,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _update((AppSettings s) => s.copyWith(defaultSpeed: speed));
                  },
                ),
            ],
          ),
    );
  }

  Future<void> _pickPlayerBackend() async {
    final l10n = AppLocalizations.of(context);
    final settings = ref.read(settingsProvider);
    await showMobileSheet<void>(
      context: context,
      title: l10n.settingsPlayerBackend,
      initialSize: 0.44,
      builder: (BuildContext sheetContext, ScrollController controller) =>
          _OptionSheet(
            controller: controller,
            options: <_SheetOption>[
              for (final PlayerBackend backend in PlayerBackend.values)
                _SheetOption(
                  key: 'mobile-settings-backend-${backend.name}',
                  label: _backendLabel(l10n, backend),
                  selected: settings.playerBackend == backend,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(
                      ref
                          .read(settingsProvider.notifier)
                          .setPlayerBackend(backend),
                    );
                  },
                ),
            ],
          ),
    );
  }

  Future<void> _pickDecodeMode() async {
    final l10n = AppLocalizations.of(context);
    final settings = ref.read(settingsProvider);
    await showMobileSheet<void>(
      context: context,
      title: l10n.settingsDecodeMode,
      initialSize: 0.48,
      builder: (BuildContext sheetContext, ScrollController controller) =>
          _OptionSheet(
            controller: controller,
            options: <_SheetOption>[
              for (final DecodeMode mode in DecodeMode.values)
                _SheetOption(
                  key: 'mobile-settings-decode-${mode.name}',
                  label: _decodeLabel(l10n, mode),
                  selected: settings.decodeMode == mode,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(
                      ref.read(settingsProvider.notifier).setDecodeMode(mode),
                    );
                  },
                ),
            ],
          ),
    );
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final settings = ref.watch(settingsProvider);

    return Scaffold(
      backgroundColor: tokens.bgGrouped,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
              child: Row(
                children: <Widget>[
                  _GlassCircleButton(
                    buttonKey: const ValueKey<String>('mobile-settings-back'),
                    icon: Icons.arrow_back_ios_new_rounded,
                    label: l10n.commonClose,
                    tokens: tokens,
                    onTap: _back,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      l10n.navSettings,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                        color: tokens.labelPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                key: const ValueKey<String>('mobile-settings-list'),
                padding: const EdgeInsets.only(top: 8, bottom: 32),
                children: <Widget>[
                  _appearance(tokens, l10n, settings),
                  _playback(tokens, l10n, settings),
                  _danmaku(tokens, l10n, settings),
                  _language(tokens, l10n, settings),
                  _storage(tokens, l10n),
                  _diagnosticsSection(tokens, l10n),
                  _about(tokens, l10n),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Appearance
  // ---------------------------------------------------------------------------

  Widget _appearance(
    RedfruitTokens tokens,
    AppLocalizations l10n,
    AppSettings settings,
  ) {
    return _Section(
      title: l10n.settingsAppearance,
      tokens: tokens,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (final AppThemePreset preset in AppThemePreset.values) ...[
                  _ThemeSwatch(
                    swatchKey: ValueKey<String>(
                      'mobile-settings-theme-${preset.name}',
                    ),
                    preset: preset,
                    label: _themeLabel(l10n, preset),
                    selected: settings.themePreset == preset,
                    tokens: tokens,
                    onTap: () {
                      AppHaptics.selection();
                      unawaited(
                        ref.read(settingsProvider.notifier).setTheme(preset),
                      );
                    },
                  ),
                  if (preset != AppThemePreset.values.last)
                    const SizedBox(width: 10),
                ],
              ],
            ),
          ),
        ),
        _RowDivider(tokens: tokens),
        Padding(
          // 44 pt fidelity chips make this block taller; the trimmed padding
          // here, the theme row above and the shorter swatch preview cancel it
          // out so the Playback section stays exactly where it was.
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                l10n.mobileGlass,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: tokens.labelSecondary,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final GlassFidelity fidelity in GlassFidelity.values)
                    // A device that cannot render the blur tier never offers it,
                    // so a persisted `liquidGlass` from an older install cannot
                    // be re-selected. The active value stays visible.
                    if (fidelity != GlassFidelity.liquidGlass ||
                        (settings.glassFidelity == fidelity ||
                            (_probe != null &&
                                supportsLiquidGlass(
                                  _probe!.apiLevel,
                                  abi: _probe!.abi,
                                ))))
                      _PillChoice(
                      pillKey: ValueKey<String>(
                        'mobile-settings-glass-${fidelity.name}',
                      ),
                      label: _glassLabel(l10n, fidelity),
                      selected: settings.glassFidelity == fidelity,
                      tokens: tokens,
                      // Visibility alone is not enough: a persisted
                      // `liquidGlass` from an older install shows its pill on
                      // an unsupported phone, and tapping it would re-commit
                      // the slow tier. Mirror the TV `_OptionChip` guard.
                      onTap: fidelity != GlassFidelity.liquidGlass ||
                              (settings.glassFidelity == fidelity ||
                                  (_probe != null &&
                                      supportsLiquidGlass(
                                        _probe!.apiLevel,
                                        abi: _probe!.abi,
                                      )))
                          ? () {
                              AppHaptics.selection();
                              unawaited(
                                ref
                                    .read(settingsProvider.notifier)
                                    .setGlassFidelity(fidelity),
                              );
                            }
                          : null,
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Playback
  // ---------------------------------------------------------------------------

  Widget _playback(
    RedfruitTokens tokens,
    AppLocalizations l10n,
    AppSettings settings,
  ) {
    return _Section(
      title: l10n.settingsPlayback,
      tokens: tokens,
      children: <Widget>[
        _ValueRow(
          rowKey: const ValueKey<String>('mobile-settings-quality'),
          label: l10n.playerQuality,
          value: settings.defaultQuality == 0
              ? l10n.mobileQualityAuto
              : '${settings.defaultQuality}p',
          tokens: tokens,
          onTap: () => unawaited(_pickQuality()),
        ),
        _RowDivider(tokens: tokens),
        _SwitchRow(
          switchKey: const ValueKey<String>(
            'mobile-settings-toggle-auto-downgrade',
          ),
          label: l10n.playerAutoDowngrade,
          value: settings.autoDowngradeQuality,
          tokens: tokens,
          onChanged: (bool value) => _update(
            (AppSettings s) => s.copyWith(autoDowngradeQuality: value),
          ),
        ),
        _RowDivider(tokens: tokens),
        _SwitchRow(
          switchKey: const ValueKey<String>(
            'mobile-settings-toggle-home-autoplay',
          ),
          label: l10n.mobileHomeAutoplay,
          value: settings.homeAutoPlay,
          tokens: tokens,
          onChanged: (bool value) =>
              _update((AppSettings s) => s.copyWith(homeAutoPlay: value)),
        ),
        _RowDivider(tokens: tokens),
        _SwitchRow(
          switchKey: const ValueKey<String>('mobile-settings-toggle-auto-next'),
          label: l10n.playerNextEpisode,
          value: settings.autoNextEpisode,
          tokens: tokens,
          onChanged: (bool value) =>
              _update((AppSettings s) => s.copyWith(autoNextEpisode: value)),
        ),
        _RowDivider(tokens: tokens),
        _SwitchRow(
          switchKey: const ValueKey<String>(
            'mobile-settings-toggle-cross-season',
          ),
          label: l10n.playerCrossSeason,
          value: settings.crossSeasonAutoPlay,
          tokens: tokens,
          onChanged: (bool value) => _update(
            (AppSettings s) => s.copyWith(crossSeasonAutoPlay: value),
          ),
        ),
        _RowDivider(tokens: tokens),
        _ValueRow(
          rowKey: const ValueKey<String>('mobile-settings-speed'),
          label: l10n.playerSpeed,
          value: '${_speedLabel(settings.defaultSpeed)}×',
          tokens: tokens,
          onTap: () => unawaited(_pickSpeed()),
        ),
        _RowDivider(tokens: tokens),
        _SwitchRow(
          switchKey: const ValueKey<String>('mobile-settings-toggle-auto-pip'),
          label: l10n.mobileAutoPip,
          hint: l10n.mobileAutoPipHint,
          value: settings.autoPip,
          tokens: tokens,
          onChanged: (bool value) =>
              _update((AppSettings s) => s.copyWith(autoPip: value)),
        ),
        _RowDivider(tokens: tokens),
        _SwitchRow(
          switchKey: const ValueKey<String>(
            'mobile-settings-toggle-progress-strip',
          ),
          label: l10n.playerPersistentProgress,
          value: settings.persistentProgressStrip,
          tokens: tokens,
          onChanged: (bool value) => _update(
            (AppSettings s) => s.copyWith(persistentProgressStrip: value),
          ),
        ),
        if (defaultTargetPlatform != TargetPlatform.iOS) ...<Widget>[
          _RowDivider(tokens: tokens),
          _ValueRow(
            rowKey: const ValueKey<String>('mobile-settings-player-backend'),
            label: l10n.settingsPlayerBackend,
            value: _backendLabel(l10n, settings.playerBackend),
            tokens: tokens,
            onTap: () => unawaited(_pickPlayerBackend()),
          ),
          _RowDivider(tokens: tokens),
          _ValueRow(
            rowKey: const ValueKey<String>('mobile-settings-decode-mode'),
            label: l10n.settingsDecodeMode,
            value: _decodeLabel(l10n, settings.decodeMode),
            tokens: tokens,
            onTap: () => unawaited(_pickDecodeMode()),
          ),
        ],
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Danmaku
  // ---------------------------------------------------------------------------

  Widget _danmaku(
    RedfruitTokens tokens,
    AppLocalizations l10n,
    AppSettings settings,
  ) {
    return _Section(
      title: l10n.settingsDanmaku,
      tokens: tokens,
      children: <Widget>[
        _SwitchRow(
          switchKey: const ValueKey<String>('mobile-settings-toggle-danmaku'),
          label: l10n.settingsDanmaku,
          value: settings.danmakuEnabled,
          tokens: tokens,
          onChanged: (bool value) =>
              _update((AppSettings s) => s.copyWith(danmakuEnabled: value)),
        ),
        _RowDivider(tokens: tokens),
        _SliderRow(
          sliderKey: const ValueKey<String>('mobile-settings-danmaku-opacity'),
          label: l10n.playerDanmakuOpacity,
          valueLabel: '${(settings.danmakuOpacity * 100).round()}%',
          value: settings.danmakuOpacity,
          min: 0.2,
          max: 1,
          tokens: tokens,
          onChanged: (double value) =>
              _update((AppSettings s) => s.copyWith(danmakuOpacity: value)),
        ),
        _RowDivider(tokens: tokens),
        _SliderRow(
          sliderKey: const ValueKey<String>('mobile-settings-danmaku-font'),
          label: l10n.playerDanmakuFontScale,
          valueLabel: '${(settings.danmakuFontScale * 100).round()}%',
          value: settings.danmakuFontScale,
          min: 0.8,
          max: 1.6,
          tokens: tokens,
          onChanged: (double value) =>
              _update((AppSettings s) => s.copyWith(danmakuFontScale: value)),
        ),
        _RowDivider(tokens: tokens),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                l10n.playerDanmakuLanes,
                style: TextStyle(fontSize: 14, color: tokens.labelPrimary),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final int lanes in const <int>[2, 3, 4, 5, 6])
                    _PillChoice(
                      pillKey: ValueKey<String>(
                        'mobile-settings-danmaku-lanes-$lanes',
                      ),
                      label: '$lanes',
                      selected: settings.danmakuMaxLanes == lanes,
                      tokens: tokens,
                      onTap: () {
                        AppHaptics.selection();
                        _update(
                          (AppSettings s) => s.copyWith(danmakuMaxLanes: lanes),
                        );
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Language
  // ---------------------------------------------------------------------------

  Widget _language(
    RedfruitTokens tokens,
    AppLocalizations l10n,
    AppSettings settings,
  ) {
    return _Section(
      title: l10n.settingsLanguage,
      tokens: tokens,
      children: <Widget>[
        _RadioRow(
          rowKey: const ValueKey<String>('mobile-settings-locale-system'),
          label: l10n.settingsFollowSystem,
          selected: settings.localeOverride == null,
          tokens: tokens,
          onTap: () =>
              unawaited(ref.read(settingsProvider.notifier).setLocale(null)),
        ),
        _RowDivider(tokens: tokens),
        _RadioRow(
          rowKey: const ValueKey<String>('mobile-settings-locale-zh'),
          label: l10n.settingsChinese,
          selected: settings.localeOverride == 'zh',
          tokens: tokens,
          onTap: () =>
              unawaited(ref.read(settingsProvider.notifier).setLocale('zh')),
        ),
        _RowDivider(tokens: tokens),
        _RadioRow(
          rowKey: const ValueKey<String>('mobile-settings-locale-en'),
          label: l10n.settingsEnglish,
          selected: settings.localeOverride == 'en',
          tokens: tokens,
          onTap: () =>
              unawaited(ref.read(settingsProvider.notifier).setLocale('en')),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Storage
  // ---------------------------------------------------------------------------

  Widget _storage(RedfruitTokens tokens, AppLocalizations l10n) {
    return _Section(
      title: l10n.settingsStorageCache,
      tokens: tokens,
      children: <Widget>[
        _ValueRow(
          rowKey: const ValueKey<String>('mobile-settings-cache-size'),
          label: l10n.diagnosticsCacheSize,
          value: _formatBytes(_cacheBytes),
          tokens: tokens,
        ),
        _RowDivider(tokens: tokens),
        SizedBox(
          height: 46,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey<String>('mobile-settings-clear-cache'),
              onTap: _clearing ? null : () => unawaited(_clearCache()),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.delete_sweep_outlined,
                      size: 17,
                      color: tokens.accent,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      l10n.diagnosticsClearCache,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: tokens.accent,
                      ),
                    ),
                    const Spacer(),
                    if (_clearing)
                      SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            tokens.accent,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Diagnostics
  // ---------------------------------------------------------------------------

  Widget _diagnosticsSection(RedfruitTokens tokens, AppLocalizations l10n) {
    final settings = ref.watch(settingsProvider);
    final probe = _probe;
    final isIos = defaultTargetPlatform == TargetPlatform.iOS;
    final osValue = isIos
        ? Platform.operatingSystemVersion
        : 'API ${probe?.apiLevel ?? 0}';
    final decoders = probe == null || probe.decoders.isEmpty
        ? l10n.diagnosticsNotDetected
        : probe.decoders.join(', ');

    return _Section(
      title: l10n.settingsDiagnostics,
      tokens: tokens,
      children: <Widget>[
        _ValueRow(
          rowKey: const ValueKey<String>('mobile-settings-os-version'),
          label: isIos
              ? l10n.mobileDiagnosticsOsVersion
              : l10n.diagnosticsApiLevel,
          value: osValue,
          tokens: tokens,
        ),
        _RowDivider(tokens: tokens),
        _ValueRow(
          label: l10n.diagnosticsCpuAbi,
          value: probe == null || probe.abi.isEmpty
              ? l10n.diagnosticsNotDetected
              : probe.abi,
          tokens: tokens,
        ),
        _RowDivider(tokens: tokens),
        _ValueRow(
          label: l10n.diagnosticsPlayerBackend,
          value: !isIos
              ? '${settings.playerBackend == PlayerBackend.mpv ? "libmpv" : "Media3 ExoPlayer"} · ${_decodeLabel(l10n, settings.decodeMode)}'
              : (probe == null || probe.playerBackend.isEmpty
                    ? l10n.diagnosticsNotDetected
                    : probe.playerBackend),
          tokens: tokens,
        ),
        _RowDivider(tokens: tokens),
        _ValueRow(
          label: l10n.diagnosticsDecoders,
          value: decoders,
          tokens: tokens,
          maxLines: 2,
        ),
        _RowDivider(tokens: tokens),
        _ValueRow(
          rowKey: const ValueKey<String>('mobile-settings-device-id'),
          label: l10n.diagnosticsDeviceId,
          value: _diagnostics?.deviceId ?? l10n.diagnosticsNotDetected,
          tokens: tokens,
        ),
        _RowDivider(tokens: tokens),
        SizedBox(
          height: 46,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey<String>('mobile-settings-reregister'),
              onTap: () => unawaited(_reregister()),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.sync_rounded, size: 17, color: tokens.accent),
                    const SizedBox(width: 8),
                    Text(
                      l10n.diagnosticsReregister,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: tokens.accent,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // About
  // ---------------------------------------------------------------------------

  Widget _about(RedfruitTokens tokens, AppLocalizations l10n) {
    return _Section(
      title: l10n.settingsAbout,
      tokens: tokens,
      children: <Widget>[
        _ValueRow(
          rowKey: const ValueKey<String>('mobile-settings-version'),
          label: l10n.aboutVersion,
          value: _diagnostics?.appVersion ?? l10n.diagnosticsNotDetected,
          tokens: tokens,
        ),
        _RowDivider(tokens: tokens),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                _gplNotice,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: tokens.labelSecondary,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                l10n.disclaimer,
                key: const ValueKey<String>('mobile-settings-disclaimer'),
                style: TextStyle(
                  fontSize: 13,
                  height: 1.4,
                  color: tokens.labelPrimary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Labels
  // ---------------------------------------------------------------------------

  String _themeLabel(AppLocalizations l10n, AppThemePreset preset) {
    switch (preset) {
      case AppThemePreset.midnight:
        return l10n.themeMidnight;
      case AppThemePreset.daylight:
        return l10n.themeDaylight;
      case AppThemePreset.warmPaper:
        return l10n.themeWarmPaper;
      case AppThemePreset.forest:
        return l10n.themeForest;
      case AppThemePreset.deepSea:
        return l10n.themeDeepSea;
    }
  }

  String _backendLabel(AppLocalizations l10n, PlayerBackend backend) {
    switch (backend) {
      case PlayerBackend.exo:
        return l10n.playerBackendExo;
      case PlayerBackend.mpv:
        return l10n.playerBackendMpv;
    }
  }

  String _decodeLabel(AppLocalizations l10n, DecodeMode mode) {
    switch (mode) {
      case DecodeMode.auto:
        return l10n.decodeModeAuto;
      case DecodeMode.hardware:
        return l10n.decodeModeHardware;
      case DecodeMode.software:
        return l10n.decodeModeSoftware;
    }
  }

  String _glassLabel(AppLocalizations l10n, GlassFidelity fidelity) {
    switch (fidelity) {
      case GlassFidelity.liquidGlass:
        return l10n.glassLiquid;
      case GlassFidelity.frostedLite:
        return l10n.glassFrosted;
      case GlassFidelity.highContrast:
        return l10n.glassHighContrast;
    }
  }
}

// -----------------------------------------------------------------------------
// Grouped-section building blocks
// -----------------------------------------------------------------------------

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.children,
    required this.tokens,
  });

  final String title;
  final List<Widget> children;
  final RedfruitTokens tokens;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
          child: Text(
            title.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.6,
              color: tokens.labelSecondary,
            ),
          ),
        ),
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: tokens.bgElevated,
            borderRadius: BorderRadius.circular(14),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ],
    );
  }
}

class _RowDivider extends StatelessWidget {
  const _RowDivider({required this.tokens});

  final RedfruitTokens tokens;

  @override
  Widget build(BuildContext context) {
    return Divider(
      height: 0.5,
      thickness: 0.5,
      indent: 14,
      color: tokens.separator,
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.switchKey,
    required this.label,
    required this.value,
    required this.tokens,
    required this.onChanged,
    this.hint,
  });

  final Key switchKey;
  final String label;
  final String? hint;
  final bool value;
  final RedfruitTokens tokens;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    label,
                    style: TextStyle(fontSize: 15, color: tokens.labelPrimary),
                  ),
                  if (hint != null) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      hint!,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.3,
                        color: tokens.labelTertiary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            Switch.adaptive(
              key: switchKey,
              value: value,
              onChanged: (bool next) {
                AppHaptics.selection();
                onChanged(next);
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ValueRow extends StatelessWidget {
  const _ValueRow({
    required this.label,
    required this.value,
    required this.tokens,
    this.rowKey,
    this.onTap,
    this.maxLines = 1,
  });

  final String label;
  final String value;
  final RedfruitTokens tokens;
  final Key? rowKey;
  final VoidCallback? onTap;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      child: Row(
        children: <Widget>[
          Text(
            label,
            style: TextStyle(fontSize: 15, color: tokens.labelPrimary),
          ),
          const Spacer(),
          Flexible(
            child: Text(
              value,
              maxLines: maxLines,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 14, color: tokens.labelSecondary),
            ),
          ),
          if (onTap != null) ...<Widget>[
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: tokens.labelTertiary,
            ),
          ],
        ],
      ),
    );
    if (onTap == null) {
      return KeyedSubtree(key: rowKey, child: content);
    }
    return InkWell(key: rowKey, onTap: onTap, child: content);
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.sliderKey,
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.tokens,
    required this.onChanged,
  });

  final Key sliderKey;
  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final RedfruitTokens tokens;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                label,
                style: TextStyle(fontSize: 15, color: tokens.labelPrimary),
              ),
              const Spacer(),
              Text(
                valueLabel,
                style: TextStyle(fontSize: 13, color: tokens.labelSecondary),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
            ),
            child: Slider(
              key: sliderKey,
              value: value.clamp(min, max).toDouble(),
              min: min,
              max: max,
              activeColor: tokens.accent,
              inactiveColor: tokens.separator,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}

class _PillChoice extends StatelessWidget {
  const _PillChoice({
    required this.pillKey,
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final Key pillKey;
  final String label;
  final bool selected;
  final RedfruitTokens tokens;

  /// `null` disables the pill: it stays visible (a persisted value must not
  /// vanish) but cannot re-commit a tier this device cannot render.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        key: pillKey,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: selected ? tokens.accent : tokens.bgGrouped,
            borderRadius: BorderRadius.circular(22),
          ),
          // Intrinsic width: an `alignment` here would stretch every chip into
          // a full row. Center keeps the capsule only as wide as its label.
          child: Center(
            widthFactor: 1,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: selected ? tokens.accentOnFill : tokens.labelSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RadioRow extends StatelessWidget {
  const _RadioRow({
    required this.rowKey,
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final Key rowKey;
  final String label;
  final bool selected;
  final RedfruitTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        key: rowKey,
        onTap: () {
          AppHaptics.selection();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(fontSize: 15, color: tokens.labelPrimary),
                ),
              ),
              if (selected)
                Icon(Icons.check_rounded, size: 18, color: tokens.accent),
            ],
          ),
        ),
      ),
    );
  }
}

class _ThemeSwatch extends StatelessWidget {
  const _ThemeSwatch({
    required this.swatchKey,
    required this.preset,
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final Key swatchKey;
  final AppThemePreset preset;
  final String label;
  final bool selected;
  final RedfruitTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final preview = RedfruitTokens.ofPreset(preset);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        key: swatchKey,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 64,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 64,
                // 76 keeps the Appearance card the same height as before the
                // fidelity chips grew to the 44 pt HIG row height.
                height: 76,
                decoration: BoxDecoration(
                  color: preview.bgBase,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: selected ? tokens.accent : preview.separator,
                    width: selected ? 2 : 1,
                  ),
                ),
                child: Stack(
                  children: <Widget>[
                    Positioned(
                      left: 8,
                      right: 8,
                      top: 10,
                      child: Container(
                        height: 26,
                        decoration: BoxDecoration(
                          color: preview.bgElevated,
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 8,
                      bottom: 10,
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: preview.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    if (selected)
                      Positioned(
                        right: 6,
                        top: 6,
                        child: Icon(
                          Icons.check_circle_rounded,
                          size: 16,
                          color: preview.accent,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  height: 1.2,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? tokens.labelPrimary : tokens.labelSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GlassCircleButton extends StatelessWidget {
  const _GlassCircleButton({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.tokens,
    required this.onTap,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final RedfruitTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: SizedBox(
        key: buttonKey,
        width: 44,
        height: 44,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: LiquidGlassSurface(
              variant: GlassVariant.regular,
              borderRadius: const BorderRadius.all(Radius.circular(22)),
              child: Icon(icon, size: 18, color: tokens.labelPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Option sheet
// -----------------------------------------------------------------------------

class _SheetOption {
  const _SheetOption({
    required this.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String key;
  final String label;
  final bool selected;
  final VoidCallback onTap;
}

class _OptionSheet extends StatelessWidget {
  const _OptionSheet({required this.controller, required this.options});

  final ScrollController controller;
  final List<_SheetOption> options;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return ListView.builder(
      controller: controller,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      itemCount: options.length,
      itemBuilder: (BuildContext context, int index) {
        final option = options[index];
        return SizedBox(
          height: 48,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey<String>(option.key),
              borderRadius: BorderRadius.circular(10),
              onTap: () {
                AppHaptics.selection();
                option.onTap();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        option.label,
                        style: TextStyle(
                          fontSize: 15,
                          color: tokens.labelPrimary,
                        ),
                      ),
                    ),
                    if (option.selected)
                      Icon(Icons.check_rounded, size: 18, color: tokens.accent),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// -----------------------------------------------------------------------------
// Formatting
// -----------------------------------------------------------------------------

String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 MB';
  final double mb = bytes / (1024 * 1024);
  if (mb >= 1) return '${mb.toStringAsFixed(1)} MB';
  return '${(bytes / 1024).toStringAsFixed(0)} KB';
}

String _speedLabel(double speed) =>
    speed == speed.roundToDouble() ? speed.toStringAsFixed(1) : '$speed';
