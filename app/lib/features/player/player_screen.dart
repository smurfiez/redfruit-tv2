// SPDX-License-Identifier: GPL-3.0-only
// Fullscreen player route: video surface, HUD layers, danmaku and recovery.
//
// The remote-key map and the layer dismissal order port `hongguoTV`
// (`commit 101dc55`) `kotlin-tv/app/src/main/java/com/hongguo/tv/ui/player/
// TvPlayerActivity.kt`.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/codec_probe.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/player/player_controller.dart';
import '../../core/player/player_factory.dart';
import '../../data/settings_store.dart';
import '../../design/liquid_glass.dart';
import '../../design/theme_tokens.dart';
import '../../di.dart';
import '../../l10n/app_localizations.dart';
import 'danmaku_overlay.dart';
import 'persistent_progress_strip.dart';
import 'player_drawer.dart';
import 'player_hud.dart';
import 'player_viewmodel.dart';

/// The one fullscreen player used by every entry point (Home, Detail, tray).
class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({
    super.key,
    required this.seriesId,
    required this.episodeId,
    this.startAt,
  });

  final String seriesId;
  final String episodeId;

  /// Resume point; `null` starts from the first frame.
  final Duration? startAt;

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen> {
  late final PlayerViewModel _viewModel;
  final FocusNode _rootFocus = FocusNode(debugLabel: 'player-root');
  final FocusNode _hudPlayFocus = FocusNode(debugLabel: 'player-hud-play');
  bool _hudWasVisible = false;

  @override
  void initState() {
    super.initState();
    _viewModel = PlayerViewModel(
      bridge: ref.read(bridgeProvider),
      player: ref.read(playerControllerProvider),
      database: ref.read(databaseProvider),
      codecProbe: ref.read(codecProbeProvider),
      persistSettings: (AppSettings Function(AppSettings) change) =>
          ref.read(settingsProvider.notifier).update(change),
      settings: ref.read(settingsProvider),
      seriesId: widget.seriesId,
      episodeId: widget.episodeId,
      startAt: widget.startAt,
    )..addListener(_onViewModelChanged);
    unawaited(_viewModel.initialize());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _rootFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _viewModel.removeListener(_onViewModelChanged);
    unawaited(_viewModel.exit());
    _viewModel.dispose();
    _rootFocus.dispose();
    _hudPlayFocus.dispose();
    super.dispose();
  }

  void _onViewModelChanged() {
    if (!mounted) return;
    final hudVisible = _viewModel.state.hudVisible;
    setState(() {});
    if (hudVisible == _hudWasVisible) return;
    _hudWasVisible = hudVisible;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (hudVisible) {
        if (_hudPlayFocus.canRequestFocus) _hudPlayFocus.requestFocus();
      } else if (_rootFocus.canRequestFocus) {
        _rootFocus.requestFocus();
      }
    });
  }

  // -------------------------------------------------------------------------
  // Remote keys
  // -------------------------------------------------------------------------

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final action = remoteActionFor(event.logicalKey);
    if (action == null) return KeyEventResult.ignored;
    final state = _viewModel.state;
    final layersOpen =
        state.hudVisible || state.trayOpen || state.drawerTab != null;

    switch (action) {
      case RemoteAction.activate:
        unawaited(_viewModel.handleActivate());
        return KeyEventResult.handled;
      case RemoteAction.menu:
        _viewModel.toggleHud();
        return KeyEventResult.handled;
      case RemoteAction.back:
        unawaited(_handleBack());
        return KeyEventResult.handled;
      case RemoteAction.left:
        if (layersOpen) return KeyEventResult.ignored;
        unawaited(_viewModel.replayTen());
        return KeyEventResult.handled;
      case RemoteAction.right:
        if (layersOpen) return KeyEventResult.ignored;
        unawaited(_viewModel.forwardTen());
        return KeyEventResult.handled;
      case RemoteAction.up:
        if (layersOpen) return KeyEventResult.ignored;
        unawaited(_viewModel.previousEpisode());
        return KeyEventResult.handled;
      case RemoteAction.down:
        if (layersOpen) return KeyEventResult.ignored;
        unawaited(_viewModel.nextEpisode());
        return KeyEventResult.handled;
    }
  }

  /// `BACK` peels exactly one layer, then saves and leaves.
  Future<void> _handleBack() async {
    final dismissed = await _viewModel.handleBack();
    if (dismissed || !mounted) return;
    await _viewModel.exit();
    if (!mounted) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/home');
    }
  }

  // -------------------------------------------------------------------------
  // Build
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);
    final settings = ref.watch(settingsProvider);
    ref.listen<AppSettings>(
      settingsProvider,
      (AppSettings? previous, AppSettings next) => _viewModel.applySettings(next),
    );
    final state = _viewModel.state;
    final player = ref.read(playerControllerProvider);

    return Scaffold(
      backgroundColor: const Color(0xFF000000),
      body: Focus(
        focusNode: _rootFocus,
        autofocus: true,
        onKeyEvent: _onKeyEvent,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            _VideoLayer(player: player, rotation: state.rotation),
            if (settings.danmakuEnabled && state.episodes.isNotEmpty)
              DanmakuOverlay(
                seriesId: state.seriesId,
                episodeId: state.episodeId,
                position: state.snapshot.position,
                duration: state.snapshot.duration,
                playing: state.playing,
                enabled: settings.danmakuEnabled,
                opacity: settings.danmakuOpacity,
                fontScale: settings.danmakuFontScale,
                maxLanes: settings.danmakuMaxLanes,
              ),
            if (settings.persistentProgressStrip && state.showsProgressStrip)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: PersistentProgressStrip(
                  key: const ValueKey<String>('player-progress-strip'),
                  position: state.snapshot.position,
                  duration: state.snapshot.duration,
                ),
              ),
            if (state.hudVisible)
              PlayerHud(
                title: state.title,
                episodeNumber: state.episodeNumber,
                totalEpisodes: state.totalEpisodes,
                qualityLabel:
                    '${state.qualityLabel.toUpperCase()} · ${state.codecLabel}',
                snapshot: state.snapshot,
                speed: state.speed,
                playing: state.playing,
                danmakuEnabled: settings.danmakuEnabled,
                trayOpen: state.trayOpen,
                episodes: state.episodes,
                episodeIndex: state.episodeIndex,
                playFocusNode: _hudPlayFocus,
                onPlayPause: () => unawaited(_viewModel.togglePlayFromHud()),
                onEpisodes: _viewModel.toggleTray,
                onSpeed: () => _viewModel.openDrawer(PlayerDrawerTab.settings),
                onQuality: () => _viewModel.openDrawer(PlayerDrawerTab.settings),
                onDanmaku: () => unawaited(
                  _viewModel.setDanmakuEnabled(!settings.danmakuEnabled),
                ),
                onComments: () =>
                    _viewModel.openDrawer(PlayerDrawerTab.comments),
                onSettings: () =>
                    _viewModel.openDrawer(PlayerDrawerTab.settings),
                onScrub: (Duration target) => unawaited(_viewModel.seekTo(target)),
                onSelectEpisode: (int index) =>
                    unawaited(_viewModel.selectEpisode(index)),
              ),
            if (state.drawerTab != null)
              Positioned(
                top: 0,
                right: 0,
                bottom: 0,
                child: PlayerDrawer(
                  viewModel: _viewModel,
                  tab: state.drawerTab!,
                ),
              ),
            if (state.seekBadgeForward != null)
              Center(
                child: _SeekBadge(
                  forward: state.seekBadgeForward!,
                  l10n: l10n,
                ),
              ),
            if (state.loading && !state.hasError) _LoadingPill(l10n: l10n),
            if (state.hasError)
              _ErrorCard(
                l10n: l10n,
                tokens: tokens,
                message: state.errorMessage ?? '',
                onRetry: () => unawaited(_viewModel.retry()),
                onSwitchQuality: () =>
                    unawaited(_viewModel.switchQuality(_nextQuality(state))),
                onBackToEpisodes: _viewModel.backToEpisodes,
              ),
            if (state.nextSeason != null)
              _NextSeasonCard(
                l10n: l10n,
                tokens: tokens,
                title: state.nextSeason!.series.title,
                upcoming: state.nextSeason!.upcoming ||
                    state.nextSeason!.series.upcoming,
                onPlay: () => unawaited(_viewModel.playNextSeason()),
              ),
          ],
        ),
      ),
    );
  }

  static int _nextQuality(PlayerViewState state) {
    final index = PlayerViewModel.qualityLadder.indexOf(state.quality);
    if (index < 0) return 720;
    if (index + 1 >= PlayerViewModel.qualityLadder.length) return state.quality;
    return PlayerViewModel.qualityLadder[index + 1];
  }
}

/// The decoded picture; keeps the native platform view mounted across
/// rotation changes while exposing `player-surface-<rotation>` for tests.
class _VideoLayer extends StatelessWidget {
  const _VideoLayer({required this.player, required this.rotation});

  final PlayerController player;
  final int rotation;

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.expand,
        children: <Widget>[
          player.buildVideoSurface(context),
          SizedBox.shrink(key: ValueKey<String>('player-surface-$rotation')),
        ],
      );
}

class _SeekBadge extends StatelessWidget {
  const _SeekBadge({required this.forward, required this.l10n});

  final bool forward;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: const ValueKey<String>('player-seek-badge'),
      child: LiquidGlassSurface(
        variant: GlassVariant.clear,
        borderRadius: const BorderRadius.all(Radius.circular(24)),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              forward ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
              size: 26,
              color: RedfruitTokens.mediaHudLabel,
            ),
            const SizedBox(width: 10),
            Text(
              forward ? l10n.playerForward10 : l10n.playerReplay10,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: RedfruitTokens.mediaHudLabel,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LoadingPill extends StatelessWidget {
  const _LoadingPill({required this.l10n});

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: KeyedSubtree(
        key: const ValueKey<String>('player-loading'),
        child: LiquidGlassSurface(
          variant: GlassVariant.clear,
          borderRadius: const BorderRadius.all(Radius.circular(20)),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          child: Text(
            l10n.commonLoading,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: RedfruitTokens.mediaHudLabel,
            ),
          ),
        ),
      ),
    );
  }
}

/// Unrecoverable-failure card with a collapsible diagnostics section.
class _ErrorCard extends StatefulWidget {
  const _ErrorCard({
    required this.l10n,
    required this.tokens,
    required this.message,
    required this.onRetry,
    required this.onSwitchQuality,
    required this.onBackToEpisodes,
  });

  final AppLocalizations l10n;
  final RedfruitTokens tokens;
  final String message;
  final VoidCallback onRetry;
  final VoidCallback onSwitchQuality;
  final VoidCallback onBackToEpisodes;

  @override
  State<_ErrorCard> createState() => _ErrorCardState();
}

class _ErrorCardState extends State<_ErrorCard> {
  bool _details = false;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: KeyedSubtree(
        key: const ValueKey<String>('player-error-card'),
        child: SizedBox(
          width: 520,
          child: LiquidGlassSurface(
            variant: GlassVariant.clear,
            borderRadius: const BorderRadius.all(Radius.circular(26)),
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  widget.l10n.errorTitle,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    color: RedfruitTokens.mediaHudLabel,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  widget.message,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    color: widget.tokens.labelSecondary,
                  ),
                ),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: <Widget>[
                    _ErrorButton(
                      key: const ValueKey<String>('player-error-retry'),
                      icon: Icons.refresh_rounded,
                      label: widget.l10n.errorRetry,
                      onSelect: widget.onRetry,
                    ),
                    _ErrorButton(
                      key: const ValueKey<String>('player-error-quality'),
                      icon: Icons.high_quality_outlined,
                      label: widget.l10n.playerSwitchQuality,
                      onSelect: widget.onSwitchQuality,
                    ),
                    _ErrorButton(
                      key: const ValueKey<String>('player-error-episodes'),
                      icon: Icons.grid_view_rounded,
                      label: widget.l10n.playerBackToEpisodes,
                      onSelect: widget.onBackToEpisodes,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                _ErrorButton(
                  key: const ValueKey<String>('player-error-details-toggle'),
                  icon: _details
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  label: widget.l10n.errorDetails,
                  onSelect: () => setState(() => _details = !_details),
                ),
                if (_details)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      widget.message,
                      key: const ValueKey<String>('player-error-details'),
                      style: TextStyle(
                        fontSize: 13,
                        color: widget.tokens.labelTertiary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ErrorButton extends StatefulWidget {
  const _ErrorButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onSelect,
  });

  final IconData icon;
  final String label;
  final VoidCallback onSelect;

  @override
  State<_ErrorButton> createState() => _ErrorButtonState();
}

class _ErrorButtonState extends State<_ErrorButton> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (remoteActionFor(event.logicalKey) == RemoteAction.activate) {
      widget.onSelect();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
      child: GestureDetector(
        onTap: widget.onSelect,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0x22FFFFFF),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: _focused ? tokens.focusRim : Colors.transparent,
              width: 2,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(widget.icon, size: 18, color: RedfruitTokens.mediaHudLabel),
              const SizedBox(width: 8),
              Text(
                widget.label,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: RedfruitTokens.mediaHudLabel,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Cross-season hand-off card shown when the next season is still upcoming.
class _NextSeasonCard extends StatelessWidget {
  const _NextSeasonCard({
    required this.l10n,
    required this.tokens,
    required this.title,
    required this.upcoming,
    required this.onPlay,
  });

  final AppLocalizations l10n;
  final RedfruitTokens tokens;
  final String title;
  final bool upcoming;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.bottomRight,
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: KeyedSubtree(
          key: const ValueKey<String>('player-next-season'),
          child: SizedBox(
            width: 380,
            child: LiquidGlassSurface(
              variant: GlassVariant.clear,
              borderRadius: const BorderRadius.all(Radius.circular(22)),
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: RedfruitTokens.mediaHudLabel,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    upcoming ? l10n.detailUpcoming : l10n.playerNextEpisode,
                    style: TextStyle(
                      fontSize: 14,
                      color: tokens.labelSecondary,
                    ),
                  ),
                  if (!upcoming) ...<Widget>[
                    const SizedBox(height: 12),
                    _ErrorButton(
                      key: const ValueKey<String>('player-next-season-play'),
                      icon: Icons.play_arrow_rounded,
                      label: l10n.playerPlay,
                      onSelect: onPlay,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
