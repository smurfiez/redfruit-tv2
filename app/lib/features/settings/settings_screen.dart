// SPDX-License-Identifier: GPL-3.0-only
// Apple-TV two-column settings: rail of sections, grouped live-preview cards.

import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../core/codec_probe.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/focus/tv_focus_scope.dart';
import '../../data/settings_store.dart';
import '../../design/liquid_glass.dart';
import '../../design/theme_tokens.dart';
import '../../di.dart';
import '../../l10n/app_localizations.dart';
import 'diagnostics_panel.dart';

/// One entry in the left rail.
enum _Section { appearance, playback, danmaku, language, search, storage, diagnostics, about }

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  _Section _section = _Section.appearance;

  /// `null` until the platform channel answers; an unavailable probe reports
  /// `apiLevel: 0`, which the glass gate already treats as unknown hardware.
  CodecProbeResult? _probe;

  @override
  void initState() {
    super.initState();
    unawaited(_loadProbe());
  }

  Future<void> _loadProbe() async {
    CodecProbeResult result;
    try {
      result = await ref.read(codecProbeProvider).probe();
    } catch (_) {
      result = CodecProbeResult.unavailable;
    }
    if (!mounted) return;
    setState(() => _probe = result);
  }

  void _select(_Section section) => setState(() => _section = section);

  @override
  Widget build(BuildContext context) {
    final AppSettings settings = ref.watch(settingsProvider);
    final String? locale = settings.localeOverride;

    // The screen repaints itself through the preset and locale it writes, so a
    // tap applies immediately even before the app root rebuilds.
    Widget content = Builder(
      builder: (BuildContext inner) => _buildScaffold(inner, settings),
    );
    if (locale != null) {
      content = Localizations(
        locale: Locale(locale),
        delegates: AppLocalizations.localizationsDelegates,
        child: content,
      );
    }
    return Theme(
      data: RedfruitTokens.themeData(settings.themePreset),
      child: content,
    );
  }

  Widget _buildScaffold(BuildContext context, AppSettings settings) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 18, 32, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                l10n.navSettings,
                style: TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.w600,
                  color: tokens.labelPrimary,
                ),
              ),
              const SizedBox(height: 16),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    SizedBox(
                      key: const ValueKey<String>('settings-rail'),
                      width: 296,
                      child: _rail(context, l10n),
                    ),
                    const SizedBox(width: 24),
                    Expanded(
                      child: SingleChildScrollView(
                        key: const ValueKey<String>('settings-detail'),
                        padding: const EdgeInsets.only(right: 6, bottom: 16),
                        child: _pane(context, l10n, settings),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Rail
  // -------------------------------------------------------------------------

  Widget _rail(BuildContext context, AppLocalizations l10n) {
    return ListView(
      padding: const EdgeInsets.only(right: 4),
      children: <Widget>[
        _railItem(
          section: _Section.appearance,
          label: l10n.settingsAppearance,
          icon: Icons.palette_outlined,
        ),
        _railItem(
          section: _Section.playback,
          label: l10n.settingsPlayback,
          icon: Icons.play_circle_outline_rounded,
        ),
        _railItem(
          section: _Section.danmaku,
          label: l10n.settingsDanmaku,
          icon: Icons.subtitles_outlined,
        ),
        _railItem(
          section: _Section.language,
          label: l10n.settingsLanguage,
          icon: Icons.translate_rounded,
        ),
        _railItem(
          section: _Section.search,
          label: l10n.settingsSearch,
          icon: Icons.search_rounded,
        ),
        _railItem(
          section: _Section.storage,
          label: l10n.settingsStorageCache,
          icon: Icons.sd_storage_outlined,
        ),
        _railItem(
          section: _Section.diagnostics,
          label: l10n.settingsDiagnostics,
          icon: Icons.monitor_heart_outlined,
        ),
        _railItem(
          section: _Section.about,
          label: l10n.settingsAbout,
          icon: Icons.info_outline_rounded,
        ),
      ],
    );
  }

  Widget _railItem({
    required _Section section,
    required String label,
    required IconData icon,
  }) {
    return _RailItem(
      key: ValueKey<String>('settings-section-${section.name}'),
      label: label,
      icon: icon,
      selected: _section == section,
      autofocus: section == _Section.appearance,
      onSelect: () => _select(section),
    );
  }

  // -------------------------------------------------------------------------
  // Detail panes
  // -------------------------------------------------------------------------

  Widget _pane(BuildContext context, AppLocalizations l10n, AppSettings settings) {
    switch (_section) {
      case _Section.appearance:
        return _appearancePane(context, l10n, settings);
      case _Section.playback:
        return _playbackPane(context, l10n, settings);
      case _Section.danmaku:
        return _danmakuPane(l10n, settings);
      case _Section.language:
        return _languagePane(l10n, settings);
      case _Section.search:
        return _searchPane(context, l10n, settings);
      case _Section.storage:
        return const ImageCachePane();
      case _Section.diagnostics:
        return const DiagnosticsPanel();
      case _Section.about:
        return const _AboutPane();
    }
  }

  Widget _appearancePane(
    BuildContext context,
    AppLocalizations l10n,
    AppSettings settings,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SettingsCard(
          title: _themeCardTitle,
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              for (final AppThemePreset preset in AppThemePreset.values)
                _OptionChip(
                  key: ValueKey<String>('settings-theme-${preset.name}'),
                  label: _themeLabel(l10n, preset),
                  selected: settings.themePreset == preset,
                  onSelect: () => unawaited(
                    ref.read(settingsProvider.notifier).setTheme(preset),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _glassCard(context, l10n, settings),
      ],
    );
  }

  /// Glass tier picker, filtered by what the hardware can actually render.
  ///
  /// A device that cannot run [GlassFidelity.liquidGlass] never offers it, so a
  /// persisted `liquidGlass` from an older install cannot be re-selected on a
  /// cheap GPU. The stored value itself is kept (never clamped here): if it is
  /// the active tier it stays visible, disabled, so the user can see what is on.
  Widget _glassCard(
    BuildContext context,
    AppLocalizations l10n,
    AppSettings settings,
  ) {
    final tokens = RedfruitTokens.of(context);
    final CodecProbeResult? probe = _probe;
    final bool blurSupported =
        probe != null &&
        supportsLiquidGlass(probe.apiLevel, abi: probe.abi);
    return SettingsCard(
      title: _glassCardTitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              for (final GlassFidelity fidelity in GlassFidelity.values)
                if (fidelity != GlassFidelity.liquidGlass ||
                    blurSupported ||
                    settings.glassFidelity == fidelity)
                  _OptionChip(
                    key: ValueKey<String>('settings-glass-${fidelity.name}'),
                    label: _glassLabel(l10n, fidelity),
                    selected: settings.glassFidelity == fidelity,
                    enabled:
                        fidelity != GlassFidelity.liquidGlass || blurSupported,
                    onSelect: () => unawaited(
                      ref
                          .read(settingsProvider.notifier)
                          .setGlassFidelity(fidelity),
                    ),
                  ),
            ],
          ),
          if (probe != null && !blurSupported)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                _glassUnavailableHint,
                key: const ValueKey<String>('settings-glass-unavailable'),
                style: TextStyle(
                  fontSize: RedfruitTokens.tvBodySmall,
                  fontWeight: FontWeight.w400,
                  color: tokens.labelTertiary,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _playbackPane(
    BuildContext context,
    AppLocalizations l10n,
    AppSettings settings,
  ) {
    final SettingsController controller = ref.read(settingsProvider.notifier);
    final tokens = RedfruitTokens.of(context);
    return SettingsCard(
      title: l10n.settingsPlayback,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (defaultTargetPlatform != TargetPlatform.iOS) ...<Widget>[
            _ChipRow(
              label: l10n.settingsPlayerBackend,
              children: <Widget>[
                for (final PlayerBackend backend in PlayerBackend.values)
                  _OptionChip(
                    key: ValueKey<String>(
                      'settings-player-backend-${backend.name}',
                    ),
                    label: _backendLabel(l10n, backend),
                    selected: settings.playerBackend == backend,
                    onSelect: () =>
                        unawaited(controller.setPlayerBackend(backend)),
                  ),
              ],
            ),
            _ChipRow(
              label: l10n.settingsDecodeMode,
              children: <Widget>[
                for (final DecodeMode mode in DecodeMode.values)
                  _OptionChip(
                    key: ValueKey<String>(
                      'settings-decode-mode-${mode.name}',
                    ),
                    label: _decodeLabel(l10n, mode),
                    selected: settings.decodeMode == mode,
                    onSelect: () =>
                        unawaited(controller.setDecodeMode(mode)),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(
                left: 180,
                top: 2,
                bottom: 4,
                right: 14,
              ),
              child: Text(
                l10n.decodeModeHint,
                style: TextStyle(
                  fontSize: RedfruitTokens.tvBodySmall,
                  fontWeight: FontWeight.w400,
                  color: tokens.labelTertiary,
                ),
              ),
            ),
            _Divider(),
          ],
          _ChipRow(
            label: l10n.playerQuality,
            children: <Widget>[
              for (final int quality in const <int>[0, 480, 720, 1080])
                _OptionChip(
                  key: ValueKey<String>('settings-quality-$quality'),
                  label: quality == 0 ? _qualityAutoLabel : '${quality}p',
                  selected: settings.defaultQuality == quality,
                  onSelect: () => unawaited(
                    controller.update((AppSettings s) => s.copyWith(
                          defaultQuality: quality,
                        )),
                  ),
                ),
            ],
          ),
          _Divider(),
          _ToggleRow(
            toggleKey: const ValueKey<String>('settings-toggle-auto-downgrade'),
            label: l10n.playerAutoDowngrade,
            value: settings.autoDowngradeQuality,
            onChanged: (bool value) => unawaited(
              controller.update((AppSettings s) => s.copyWith(
                    autoDowngradeQuality: value,
                  )),
            ),
          ),
          _ToggleRow(
            toggleKey: const ValueKey<String>('settings-toggle-home-autoplay'),
            label: _homeAutoplayLabel,
            value: settings.homeAutoPlay,
            onChanged: (bool value) => unawaited(
              controller.update((AppSettings s) => s.copyWith(
                    homeAutoPlay: value,
                  )),
            ),
          ),
          _ToggleRow(
            toggleKey: const ValueKey<String>('settings-toggle-auto-next'),
            label: l10n.playerNextEpisode,
            value: settings.autoNextEpisode,
            onChanged: (bool value) => unawaited(
              controller.update((AppSettings s) => s.copyWith(
                    autoNextEpisode: value,
                  )),
            ),
          ),
          _ToggleRow(
            toggleKey: const ValueKey<String>('settings-toggle-cross-season'),
            label: l10n.playerCrossSeason,
            value: settings.crossSeasonAutoPlay,
            onChanged: (bool value) => unawaited(
              controller.update((AppSettings s) => s.copyWith(
                    crossSeasonAutoPlay: value,
                  )),
            ),
          ),
          _ToggleRow(
            toggleKey: const ValueKey<String>('settings-toggle-progress-strip'),
            label: l10n.playerPersistentProgress,
            value: settings.persistentProgressStrip,
            onChanged: (bool value) => unawaited(
              controller.update((AppSettings s) => s.copyWith(
                    persistentProgressStrip: value,
                  )),
            ),
          ),
          _ToggleRow(
            toggleKey: const ValueKey<String>('settings-toggle-fps-counter'),
            label: _fpsCounterLabel,
            value: settings.showFpsCounter,
            onChanged: (bool value) => unawaited(
              controller.update((AppSettings s) => s.copyWith(
                    showFpsCounter: value,
                  )),
            ),
          ),
          _Divider(),
          _ChipRow(
            label: l10n.playerSpeed,
            children: <Widget>[
              for (final double speed in const <double>[0.75, 1, 1.25, 1.5, 2])
                _OptionChip(
                  key: ValueKey<String>('settings-speed-$speed'),
                  label: '${_speedLabel(speed)}×',
                  selected: settings.defaultSpeed == speed,
                  onSelect: () => unawaited(
                    controller.update((AppSettings s) => s.copyWith(
                          defaultSpeed: speed,
                        )),
                  ),
                ),
            ],
          ),
          _ChipRow(
            label: l10n.playerRotation,
            children: <Widget>[
              for (final int degrees in const <int>[0, 90, 180, 270])
                _OptionChip(
                  key: ValueKey<String>('settings-rotation-$degrees'),
                  label: '$degrees°',
                  selected: settings.rotationDegrees == degrees,
                  onSelect: () => unawaited(
                    controller.update((AppSettings s) => s.copyWith(
                          rotationDegrees: degrees,
                        )),
                  ),
                ),
            ],
          ),
          _ChipRow(
            label: l10n.playerAspect,
            children: <Widget>[
              for (final AspectMode mode in AspectMode.values)
                _OptionChip(
                  key: ValueKey<String>('settings-aspect-${mode.name}'),
                  label: _aspectLabel(mode),
                  selected: settings.aspectMode == mode,
                  onSelect: () => unawaited(
                    controller.update((AppSettings s) => s.copyWith(
                          aspectMode: mode,
                        )),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _danmakuPane(AppLocalizations l10n, AppSettings settings) {
    final SettingsController controller = ref.read(settingsProvider.notifier);
    return SettingsCard(
      title: l10n.settingsDanmaku,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _ToggleRow(
            toggleKey: const ValueKey<String>('settings-toggle-danmaku'),
            label: l10n.settingsDanmaku,
            value: settings.danmakuEnabled,
            onChanged: (bool value) => unawaited(
              controller.update((AppSettings s) => s.copyWith(
                    danmakuEnabled: value,
                  )),
            ),
          ),
          _Divider(),
          _ChipRow(
            label: l10n.playerDanmakuOpacity,
            children: <Widget>[
              for (final double opacity in const <double>[0.4, 0.6, 0.8, 1])
                _OptionChip(
                  key: ValueKey<String>('settings-danmaku-opacity-$opacity'),
                  label: '${(opacity * 100).round()}%',
                  selected: settings.danmakuOpacity == opacity,
                  onSelect: () => unawaited(
                    controller.update((AppSettings s) => s.copyWith(
                          danmakuOpacity: opacity,
                        )),
                  ),
                ),
            ],
          ),
          _ChipRow(
            label: l10n.playerDanmakuFontScale,
            children: <Widget>[
              for (final double scale in const <double>[0.8, 1, 1.2, 1.4])
                _OptionChip(
                  key: ValueKey<String>('settings-danmaku-font-$scale'),
                  label: '${(scale * 100).round()}%',
                  selected: settings.danmakuFontScale == scale,
                  onSelect: () => unawaited(
                    controller.update((AppSettings s) => s.copyWith(
                          danmakuFontScale: scale,
                        )),
                  ),
                ),
            ],
          ),
          _ChipRow(
            label: l10n.playerDanmakuLanes,
            children: <Widget>[
              for (final int lanes in const <int>[2, 3, 4, 5, 6])
                _OptionChip(
                  key: ValueKey<String>('settings-danmaku-lanes-$lanes'),
                  label: '$lanes',
                  selected: settings.danmakuMaxLanes == lanes,
                  onSelect: () => unawaited(
                    controller.update((AppSettings s) => s.copyWith(
                          danmakuMaxLanes: lanes,
                        )),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _languagePane(AppLocalizations l10n, AppSettings settings) {
    final SettingsController controller = ref.read(settingsProvider.notifier);
    final bool followsSystem = settings.localeOverride == null;
    return SettingsCard(
      title: l10n.settingsLanguage,
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        children: <Widget>[
          _OptionChip(
            key: const ValueKey<String>('settings-locale-system'),
            label: l10n.settingsFollowSystem,
            selected: followsSystem,
            onSelect: () => unawaited(controller.setLocale(null)),
          ),
          _OptionChip(
            key: const ValueKey<String>('settings-locale-zh'),
            label: l10n.settingsChinese,
            selected: settings.localeOverride == 'zh',
            onSelect: () => unawaited(controller.setLocale('zh')),
          ),
          _OptionChip(
            key: const ValueKey<String>('settings-locale-en'),
            label: l10n.settingsEnglish,
            selected: settings.localeOverride == 'en',
            onSelect: () => unawaited(controller.setLocale('en')),
          ),
        ],
      ),
    );
  }

  Widget _searchPane(
    BuildContext context,
    AppLocalizations l10n,
    AppSettings settings,
  ) {
    final SettingsController controller = ref.read(settingsProvider.notifier);
    final tokens = RedfruitTokens.of(context);
    return SettingsCard(
      title: l10n.settingsSearch,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _ToggleRow(
            toggleKey: const ValueKey<String>('settings-toggle-search-system-ime'),
            label: l10n.settingsSearchSystemIme,
            value: settings.searchUseSystemIme,
            onChanged: (bool value) => unawaited(
              controller.update((AppSettings s) => s.copyWith(
                    searchUseSystemIme: value,
                  )),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Text(
              l10n.settingsSearchSystemImeHint,
              style: TextStyle(
                fontSize: RedfruitTokens.tvBodySmall,
                fontWeight: FontWeight.w400,
                color: tokens.labelTertiary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Labels
  // -------------------------------------------------------------------------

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

  String _aspectLabel(AspectMode mode) {
    switch (mode) {
      case AspectMode.fit:
        return _aspectFitLabel;
      case AspectMode.zoom:
        return _aspectZoomLabel;
      case AspectMode.fill:
        return _aspectFillLabel;
    }
  }

  String _speedLabel(double speed) =>
      speed == speed.roundToDouble() ? speed.toStringAsFixed(1) : '$speed';
}

// ---------------------------------------------------------------------------
// About
// ---------------------------------------------------------------------------

class _AboutPane extends ConsumerStatefulWidget {
  const _AboutPane();

  @override
  ConsumerState<_AboutPane> createState() => _AboutPaneState();
}

class _AboutPaneState extends ConsumerState<_AboutPane> {
  String? _version;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    String? version;
    try {
      final DiagnosticsDto snapshot =
          await ref.read(bridgeProvider).diagnosticsSnapshot();
      version = snapshot.appVersion;
    } catch (_) {
      version = null;
    }
    if (!mounted) return;
    setState(() {
      _version = version;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);
    return SettingsCard(
      title: l10n.settingsAbout,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SettingsInfoRow(
            label: l10n.aboutVersion,
            value: _loading
                ? l10n.commonLoading
                : (_version ?? l10n.diagnosticsNotDetected),
          ),
          const SizedBox(height: 12),
          Text(
            _gplNotice,
            style: TextStyle(
              fontSize: RedfruitTokens.tvBodySmall,
              fontWeight: FontWeight.w500,
              color: tokens.labelSecondary,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            l10n.disclaimer,
            key: const ValueKey<String>('settings-disclaimer'),
            style: TextStyle(
              fontSize: RedfruitTokens.tvBodyMedium,
              fontWeight: FontWeight.w400,
              color: tokens.labelPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Rail item
// ---------------------------------------------------------------------------

class _RailItem extends StatefulWidget {
  const _RailItem({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onSelect,
    this.autofocus = false,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onSelect;
  final bool autofocus;

  @override
  State<_RailItem> createState() => _RailItemState();
}

class _RailItemState extends State<_RailItem> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onSelect();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final Color foreground =
        widget.selected ? tokens.labelPrimary : tokens.labelSecondary;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Focus(
        focusNode: _node,
        autofocus: widget.autofocus,
        onKeyEvent: _onKey,
        onFocusChange: (bool focused) => setState(() => _focused = focused),
        child: GestureDetector(
          onTap: widget.onSelect,
          child: AnimatedContainer(
            duration: disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 150),
            height: 52,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: widget.selected ? tokens.bgElevated : Colors.transparent,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: _focused ? tokens.focusRim : Colors.transparent,
                width: 2,
              ),
            ),
            child: Row(
              children: <Widget>[
                Icon(widget.icon, size: 20, color: foreground),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight:
                          widget.selected ? FontWeight.w600 : FontWeight.w500,
                      color: foreground,
                    ),
                  ),
                ),
                if (widget.selected)
                  Icon(Icons.chevron_right_rounded, size: 20, color: foreground),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Controls
// ---------------------------------------------------------------------------

class _OptionChip extends StatefulWidget {
  const _OptionChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelect,
    this.enabled = true,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelect;

  /// A disabled chip stays visible (so an imported selection is not hidden) but
  /// cannot be tapped or reached with the remote.
  final bool enabled;

  @override
  State<_OptionChip> createState() => _OptionChipState();
}

class _OptionChipState extends State<_OptionChip> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!widget.enabled) return KeyEventResult.ignored;
    if (event is KeyDownEvent &&
        remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onSelect();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final Color fill = !widget.enabled
        ? tokens.bgGrouped
        : (widget.selected ? tokens.accent : tokens.bgGrouped);
    final Color labelColor = !widget.enabled
        ? tokens.labelTertiary
        : (widget.selected ? tokens.accentOnFill : tokens.labelPrimary);
    return Focus(
      focusNode: _node,
      canRequestFocus: widget.enabled,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) {
        setState(() => _focused = focused);
        if (focused) ensureFocusVisible(context);
      },
      child: GestureDetector(
        onTap: widget.enabled ? widget.onSelect : null,
        child: AnimatedContainer(
          duration:
              disableAnimations ? Duration.zero : const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: _focused ? tokens.focusRim : tokens.separator,
              width: 2,
            ),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: labelColor,
            ),
          ),
        ),
      ),
    );
  }
}

class _ToggleRow extends StatefulWidget {
  const _ToggleRow({
    required this.toggleKey,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final Key toggleKey;
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  State<_ToggleRow> createState() => _ToggleRowState();
}

class _ToggleRowState extends State<_ToggleRow> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onChanged(!widget.value);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Focus(
        key: widget.toggleKey,
        focusNode: _node,
        onKeyEvent: _onKey,
        onFocusChange: (bool focused) {
          setState(() => _focused = focused);
          if (focused) ensureFocusVisible(context);
        },
        child: Semantics(
          toggled: widget.value,
          label: widget.label,
          child: GestureDetector(
            onTap: () {
              _node.requestFocus();
              widget.onChanged(!widget.value);
            },
            child: AnimatedContainer(
              duration: disableAnimations
                  ? Duration.zero
                  : const Duration(milliseconds: 150),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: _focused
                    ? tokens.bgElevated.withValues(alpha: 0.72)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: _focused ? tokens.focusRim : Colors.transparent,
                  width: 2,
                ),
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      widget.label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: RedfruitTokens.tvBodyMedium,
                        fontWeight: FontWeight.w500,
                        color: _focused
                            ? tokens.labelPrimary
                            : tokens.labelSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  AnimatedContainer(
                    duration: disableAnimations
                        ? Duration.zero
                        : const Duration(milliseconds: 150),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: widget.value ? tokens.accent : tokens.bgGrouped,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: tokens.separator, width: 1.5),
                    ),
                    child: Text(
                      widget.value ? l10n.commonOn : l10n.commonOff,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: widget.value
                            ? tokens.accentOnFill
                            : tokens.labelPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChipRow extends StatelessWidget {
  const _ChipRow({required this.label, required this.children});

  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          SizedBox(
            width: 168,
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: RedfruitTokens.tvBodyMedium,
                fontWeight: FontWeight.w500,
                color: tokens.labelSecondary,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Wrap(spacing: 10, runSpacing: 10, children: children),
          ),
        ],
      ),
    );
  }
}

class _Divider extends StatelessWidget {
  const _Divider();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Divider(height: 1, color: RedfruitTokens.of(context).separator),
    );
  }
}

// ---------------------------------------------------------------------------
// Strings the catalogue does not carry yet
// ---------------------------------------------------------------------------

const String _themeCardTitle = 'Theme';
const String _glassCardTitle = 'Glass';
const String _glassUnavailableHint =
    'Liquid Glass is unavailable on this device '
    '(needs API 29+ and a 64-bit CPU).';
const String _homeAutoplayLabel = 'Home Autoplay';
const String _fpsCounterLabel = 'Performance Overlay';
const String _qualityAutoLabel = 'Auto';
const String _aspectFitLabel = 'Fit';
const String _aspectZoomLabel = 'Zoom';
const String _aspectFillLabel = 'Fill';
const String _gplNotice =
    'Redfruit TV2 is free software, licensed under the GNU GPL v3.0 only.';
