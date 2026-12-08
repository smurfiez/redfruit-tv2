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

import '../../core/bridge.dart';
import '../../core/codec_probe.dart';
import '../../core/favorite_revision.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/player/player_controller.dart';
import '../../core/player/player_factory.dart';
import '../../core/session.dart';
import '../../data/settings_store.dart' hide AspectMode;
import '../../design/liquid_glass.dart';
import '../../design/proxy_image.dart';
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

/// Height the global frame-stats badge occupies at the top-left (10 dp inset
/// plus its ~16 dp pill), so HUD chrome can step below it.
const double _badgeClearance = 26;

class _PlayerScreenState extends ConsumerState<PlayerScreen> {
  late final PlayerViewModel _viewModel;
  final FocusNode _rootFocus = FocusNode(debugLabel: 'player-root');
  final FocusNode _hudPlayFocus = FocusNode(debugLabel: 'player-hud-play');
  final FocusNode _hudEpisodesFocus = FocusNode(
    debugLabel: 'player-hud-episodes',
  );
  final FocusNode _hudFavoriteFocus = FocusNode(
    debugLabel: 'player-hud-favorite',
  );
  final FocusNode _hudRelatedFocus = FocusNode(
    debugLabel: 'player-hud-related',
  );
  final FocusNode _hudSpeedFocus = FocusNode(debugLabel: 'player-hud-speed');
  final FocusNode _hudQualityFocus = FocusNode(
    debugLabel: 'player-hud-quality',
  );
  final FocusNode _hudDanmakuFocus = FocusNode(
    debugLabel: 'player-hud-danmaku',
  );
  final FocusNode _hudCommentsFocus = FocusNode(
    debugLabel: 'player-hud-comments',
  );
  final FocusNode _hudSettingsFocus = FocusNode(
    debugLabel: 'player-hud-settings',
  );
  final FocusScopeNode _drawerScopeNode = FocusScopeNode(
    debugLabel: 'player-drawer-scope',
  );
  final FocusScopeNode _trayScopeNode = FocusScopeNode(
    debugLabel: 'player-tray-scope',
  );
  final FocusScopeNode _errorScopeNode = FocusScopeNode(
    debugLabel: 'player-error-scope',
  );
  final FocusNode _errorRetryFocus = FocusNode(
    debugLabel: 'player-error-retry',
  );
  bool _hudWasVisible = false;
  bool _trayWasOpen = false;
  bool _hadError = false;
  PlayerViewState? _lastState;
  PlayerDrawerTab? _lastDrawerTab;
  FocusNode? _lastHudFocusBeforeOverlay;

  /// Re-entrancy guard so a rapid double-Back cannot pop twice.
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    // A cold start or a deep link straight into the player has not read the
    // keystore yet; without this the favourite stays local-only.
    unawaited(ref.read(sessionProvider.notifier).restore());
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
      credentialsProvider: () => ref.read(sessionProvider).credentialsJson,
    )..addListener(_onViewModelChanged);
    _lastState = _viewModel.state;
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
    _hudEpisodesFocus.dispose();
    _hudFavoriteFocus.dispose();
    _hudRelatedFocus.dispose();
    _hudSpeedFocus.dispose();
    _hudQualityFocus.dispose();
    _hudDanmakuFocus.dispose();
    _hudCommentsFocus.dispose();
    _hudSettingsFocus.dispose();
    _drawerScopeNode.dispose();
    _trayScopeNode.dispose();
    _errorScopeNode.dispose();
    _errorRetryFocus.dispose();
    super.dispose();
  }

  void _onViewModelChanged() {
    if (!mounted) return;
    final state = _viewModel.state;
    if (state == _lastState) return;
    _lastState = state;
    final hudVisible = state.hudVisible;
    final hudChanged = hudVisible != _hudWasVisible;
    final drawerTab = state.drawerTab;
    final drawerOpened = drawerTab != null && _lastDrawerTab == null;
    final drawerClosed = drawerTab == null && _lastDrawerTab != null;
    final trayOpen = state.trayOpen;
    final trayOpened = trayOpen && !_trayWasOpen;
    final trayClosed = !trayOpen && _trayWasOpen;
    final hasError = state.hasError;
    final errorOpened = hasError && !_hadError;
    final errorClosed = !hasError && _hadError;
    if (drawerOpened || trayOpened) {
      // Remember which HUD control opened the overlay so BACK restores it.
      // Capture synchronously before setState() mounts the overlay and its
      // autofocus steals primaryFocus.
      final current = FocusManager.instance.primaryFocus;
      if (current != null &&
          (current.debugLabel?.startsWith('player-hud-') ?? false)) {
        _lastHudFocusBeforeOverlay = current;
      }
    }
    setState(() {});
    _hudWasVisible = hudVisible;
    _lastDrawerTab = drawerTab;
    _trayWasOpen = trayOpen;
    _hadError = hasError;
    if (!hudChanged &&
        !drawerOpened &&
        !drawerClosed &&
        !trayOpened &&
        !trayClosed &&
        !errorOpened &&
        !errorClosed) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (errorOpened) {
        // Autofocus alone cannot steal focus from the already-focused root
        // node, so move it onto the Retry button explicitly; the scope is the
        // fallback when the button is not focusable yet.
        if (_errorRetryFocus.canRequestFocus) {
          _errorRetryFocus.requestFocus();
        } else {
          _focusOverlayScope(_errorScopeNode);
        }
        return;
      }
      if (drawerOpened || trayOpened) {
        _focusOverlayScope(drawerOpened ? _drawerScopeNode : _trayScopeNode);
        return;
      }
      if (drawerClosed || trayClosed) {
        final restore = _lastHudFocusBeforeOverlay;
        _lastHudFocusBeforeOverlay = null;
        if (!state.hudVisible) {
          if (_rootFocus.canRequestFocus) _rootFocus.requestFocus();
          return;
        }
        if (restore != null && restore.canRequestFocus) {
          restore.requestFocus();
        } else if (trayClosed && _hudEpisodesFocus.canRequestFocus) {
          _hudEpisodesFocus.requestFocus();
        } else if (_hudPlayFocus.canRequestFocus) {
          _hudPlayFocus.requestFocus();
        } else if (_rootFocus.canRequestFocus) {
          _rootFocus.requestFocus();
        }
        return;
      }
      if (errorClosed) {
        // The card cleared without another overlay taking over (e.g. Retry
        // succeeded); give focus back to the HUD Play button or the root.
        if (state.hudVisible) {
          if (_hudPlayFocus.canRequestFocus) _hudPlayFocus.requestFocus();
        } else if (_rootFocus.canRequestFocus) {
          _rootFocus.requestFocus();
        }
        return;
      }
      // HUD-only visibility change: focus the Play button on show, the root
      // on hide — but never move focus while an error card is up, so HUD
      // churn underneath it (e.g. the inactivity timer firing after a fatal
      // error) cannot steal focus from the Retry button.
      if (hudVisible) {
        if (!state.hasError && _hudPlayFocus.canRequestFocus) {
          _hudPlayFocus.requestFocus();
        }
      } else if (!state.hasError && _rootFocus.canRequestFocus) {
        _rootFocus.requestFocus();
      }
    });
  }

  /// Focuses an overlay scope as a fallback when nothing inside it autofocuses.
  ///
  /// Runs one frame after the open so the drawer pill / episode cell autofocus
  /// has been applied first; a scope-level `requestFocus` in the same frame
  /// would otherwise steal focus back from the autofocus node.
  void _focusOverlayScope(FocusScopeNode scope) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || scope.hasFocus) return;
        scope.requestFocus();
      });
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
    final hudLayersOpen =
        state.hudVisible || state.trayOpen || state.drawerTab != null;
    final interactiveOverlayOpen = hudLayersOpen || state.hasError;
    if (hudLayersOpen) _viewModel.bumpHudInactivity();

    switch (action) {
      case RemoteAction.activate:
        // With a layer open the focused control handles OK itself.
        if (interactiveOverlayOpen) return KeyEventResult.ignored;
        unawaited(_viewModel.handleActivate());
        return KeyEventResult.handled;
      case RemoteAction.menu:
        // MENU must not open the HUD underneath the error card.
        if (state.hasError) return KeyEventResult.handled;
        _viewModel.toggleHud();
        return KeyEventResult.handled;
      case RemoteAction.back:
        unawaited(_handleBack());
        return KeyEventResult.handled;
      case RemoteAction.left:
        if (interactiveOverlayOpen) return KeyEventResult.ignored;
        unawaited(_viewModel.replayTen());
        return KeyEventResult.handled;
      case RemoteAction.right:
        if (interactiveOverlayOpen) return KeyEventResult.ignored;
        unawaited(_viewModel.forwardTen());
        return KeyEventResult.handled;
      case RemoteAction.up:
        if (interactiveOverlayOpen) return KeyEventResult.ignored;
        unawaited(_viewModel.previousEpisode());
        return KeyEventResult.handled;
      case RemoteAction.down:
        if (interactiveOverlayOpen) return KeyEventResult.ignored;
        unawaited(_viewModel.nextEpisode());
        return KeyEventResult.handled;
      case RemoteAction.playPause:
        unawaited(_viewModel.togglePlayFromHud());
        return KeyEventResult.handled;
      case RemoteAction.play:
        unawaited(_viewModel.play());
        return KeyEventResult.handled;
      case RemoteAction.pause:
        unawaited(_viewModel.pause());
        return KeyEventResult.handled;
      case RemoteAction.fastForward:
        unawaited(_viewModel.forwardTen());
        return KeyEventResult.handled;
      case RemoteAction.rewind:
        unawaited(_viewModel.replayTen());
        return KeyEventResult.handled;
      case RemoteAction.nextTrack:
        unawaited(_viewModel.nextEpisode());
        return KeyEventResult.handled;
      case RemoteAction.prevTrack:
        unawaited(_viewModel.previousEpisode());
        return KeyEventResult.handled;
    }
  }

  /// `BACK` peels exactly one layer, then saves and leaves.
  Future<void> _handleBack() async {
    if (_leaving) return;
    _leaving = true;
    try {
      final dismissed = await _viewModel.handleBack();
      if (dismissed || !mounted) return;
      await _viewModel.exit();
      if (!mounted) return;
      if (context.canPop()) {
        context.pop();
      } else {
        context.go('/home');
      }
    } finally {
      _leaving = false;
    }
  }

  /// Leaves the player for a franchise sibling picked in the Related drawer.
  Future<void> _openRelated(RelatedWorkDto work) async {
    if (_leaving) return;
    _leaving = true;
    try {
      await _viewModel.exit();
      if (!mounted) return;
      context.pushReplacement('/detail/${work.series.id}');
    } finally {
      _leaving = false;
    }
  }

  /// Toggles the favourite and tells the other screens to re-read it.
  Future<void> _toggleFavorite() async {
    await _viewModel.toggleFavorite();
    if (!mounted) return;
    ref.read(favoriteRevisionProvider.notifier).state++;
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
      (AppSettings? previous, AppSettings next) =>
          _viewModel.applySettings(next),
    );
    final state = _viewModel.state;
    final player = ref.read(playerControllerProvider);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        unawaited(_handleBack());
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF000000),
        body: Focus(
          focusNode: _rootFocus,
          // The root node spans the whole route: if directional traversal is
          // allowed to target it, its centre is "to the right" of the early
          // HUD buttons and steals RIGHT presses from the button row. It is
          // only ever focused explicitly (HUD hidden / overlay closed).
          skipTraversal: true,
          autofocus: true,
          onKeyEvent: _onKeyEvent,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              _VideoLayer(
                player: player,
                rotation: state.rotation,
                aspect: state.aspect,
                coverUrl: state.coverUrl,
                videoSize: state.snapshot.videoSize,
                showSurface:
                    !state.loading &&
                    state.snapshot.state != PlayerLifecycle.loading &&
                    state.snapshot.state != PlayerLifecycle.idle,
              ),
              if (settings.danmakuEnabled && state.episodes.isNotEmpty)
                DanmakuOverlay(
                  seriesId: state.seriesId,
                  episodeId: state.episodeId,
                  playback: _viewModel.playback,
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
                    playback: _viewModel.playback,
                  ),
                ),
              if (state.hudVisible)
                PlayerHud(
                  title: state.title,
                  episodeNumber: state.episodeNumber,
                  totalEpisodes: state.totalEpisodes,
                  qualityLabel:
                      '${state.qualityLabel.toUpperCase()} · ${state.codecLabel}',
                  playback: _viewModel.playback,
                  speed: state.speed,
                  playing: state.playing,
                  danmakuEnabled: settings.danmakuEnabled,
                  trayOpen: state.trayOpen,
                  favorite: state.favorite,
                  episodes: state.episodes,
                  episodeIndex: state.episodeIndex,
                  // The global frame-stats badge sits at (10, 10) on every
                  // route; keep the title out from under it when it is on.
                  topInset: settings.showFpsCounter ? _badgeClearance : 0,
                  playFocusNode: _hudPlayFocus,
                  episodesFocusNode: _hudEpisodesFocus,
                  favoriteFocusNode: _hudFavoriteFocus,
                  relatedFocusNode: _hudRelatedFocus,
                  speedFocusNode: _hudSpeedFocus,
                  qualityFocusNode: _hudQualityFocus,
                  danmakuFocusNode: _hudDanmakuFocus,
                  commentsFocusNode: _hudCommentsFocus,
                  settingsFocusNode: _hudSettingsFocus,
                  trayScopeNode: _trayScopeNode,
                  onInteraction: _viewModel.bumpHudInactivity,
                  onPlayPause: () => unawaited(_viewModel.togglePlayFromHud()),
                  onEpisodes: _viewModel.toggleTray,
                  onFavorite: () => unawaited(_toggleFavorite()),
                  onRelated: () =>
                      _viewModel.openDrawer(PlayerDrawerTab.related),
                  onSpeed: () =>
                      _viewModel.openDrawer(PlayerDrawerTab.settings),
                  onQuality: () =>
                      _viewModel.openDrawer(PlayerDrawerTab.settings),
                  onDanmaku: () => unawaited(
                    _viewModel.setDanmakuEnabled(!settings.danmakuEnabled),
                  ),
                  onComments: () =>
                      _viewModel.openDrawer(PlayerDrawerTab.comments),
                  onSettings: () =>
                      _viewModel.openDrawer(PlayerDrawerTab.settings),
                  onScrub: (Duration target) =>
                      unawaited(_viewModel.seekTo(target)),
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
                    focusScopeNode: _drawerScopeNode,
                    onSwitchTab: _viewModel.openDrawer,
                    onSelectRelated: (RelatedWorkDto work) =>
                        unawaited(_openRelated(work)),
                  ),
                ),
              if (state.episodeBannerVisible && !state.hudVisible)
                Positioned(
                  top: 24,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: ExcludeFocus(
                      child: Center(
                        child: LiquidGlassSurface(
                          key: const ValueKey<String>('player-episode-banner'),
                          variant: GlassVariant.clear,
                          borderRadius: const BorderRadius.all(
                            Radius.circular(24),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 22,
                            vertical: 12,
                          ),
                          child: Text(
                            '${l10n.playerEpisodeBanner(state.episodeNumber, state.totalEpisodes)} · ${state.title}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: RedfruitTokens.tvBodyMedium,
                              fontWeight: FontWeight.w500,
                              color: RedfruitTokens.mediaHudLabel,
                            ),
                          ),
                        ),
                      ),
                    ),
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
                  focusScopeNode: _errorScopeNode,
                  retryFocusNode: _errorRetryFocus,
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
                  upcoming:
                      state.nextSeason!.upcoming ||
                      state.nextSeason!.series.upcoming,
                  onPlay: () => unawaited(_viewModel.playNextSeason()),
                ),
            ],
          ),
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
///
/// The stack is ordered so a stale frame can never leak: pure black at the
/// bottom, then (portrait content only) the series cover filling the pillarbox
/// bars, then the picture on top. While the player has not rendered its first
/// frame it paints opaque black over both, so neither a stale surface frame nor
/// a backdrop from the previous episode shows through.
class _VideoLayer extends StatelessWidget {
  const _VideoLayer({
    required this.player,
    required this.rotation,
    required this.aspect,
    required this.coverUrl,
    required this.videoSize,
    required this.showSurface,
  });

  final PlayerController player;
  final int rotation;
  final AspectMode aspect;
  final String coverUrl;
  final Size videoSize;
  final bool showSurface;

  /// The display aspect ratio of the rotated picture, or `null` while the
  /// decoder has not reported its size yet.
  static double? _pictureAspect(Size size, int rotation) {
    if (size.width <= 0 || size.height <= 0) return null;
    return rotation % 180 == 0
        ? size.width / size.height
        : size.height / size.width;
  }

  @override
  Widget build(BuildContext context) {
    // `BoxFit.contain` leaves bars only when the picture is narrower than the
    // viewport; nothing narrower than a landscape viewport is hardcoded here.
    final double? pictureAspect = _pictureAspect(videoSize, rotation);
    final bool pillarboxed = showSurface &&
        aspect == AspectMode.fit &&
        pictureAspect != null &&
        pictureAspect < MediaQuery.sizeOf(context).aspectRatio &&
        coverUrl.isNotEmpty;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        const ColoredBox(color: Color(0xFF000000)),
        if (pillarboxed) _PosterBackdrop(coverUrl: coverUrl),
        if (showSurface)
          player.buildVideoSurface(context)
        else
          const SizedBox.expand(),
        SizedBox.shrink(key: ValueKey<String>('player-surface-$rotation')),
      ],
    );
  }
}

/// Static, low-resolution series cover filling the pillarbox bars.
///
/// The decode is capped at 240 px wide and upscaled bilinearly with
/// `FilterQuality.low`; a blurred backdrop is therefore free and this widget
/// costs one image decode at mount, never a per-frame filter. Deliberately no
/// `BackdropFilter`/`ImageFiltered`: a full-screen blur per video frame is the
/// most expensive thing available on this hardware.
class _PosterBackdrop extends StatelessWidget {
  const _PosterBackdrop({required this.coverUrl});

  final String coverUrl;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            ProxyImage(
              key: const ValueKey<String>('player-poster-backdrop'),
              rawUrl: coverUrl,
              fit: BoxFit.cover,
              cacheWidth: 240,
              filterQuality: FilterQuality.low,
              placeholder: (_) => const ColoredBox(color: Color(0xFF000000)),
            ),
            // Dim toward the edges so the contained picture keeps the eye.
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: <Color>[
                    Color(0xE6000000),
                    Color(0x66000000),
                    Color(0x66000000),
                    Color(0xE6000000),
                  ],
                  stops: <double>[0.0, 0.3, 0.7, 1.0],
                ),
              ),
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    Color(0x99000000),
                    Color(0x33000000),
                    Color(0x99000000),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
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
              fontSize: RedfruitTokens.tvBodySmall,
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
    required this.focusScopeNode,
    required this.retryFocusNode,
    required this.onRetry,
    required this.onSwitchQuality,
    required this.onBackToEpisodes,
  });

  final AppLocalizations l10n;
  final RedfruitTokens tokens;
  final String message;
  final FocusScopeNode focusScopeNode;
  final FocusNode retryFocusNode;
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
          // Traps D-pad traversal strictly inside the error card so it cannot
          // wander into the HUD behind it.
          child: FocusScope(
            node: widget.focusScopeNode,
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
                      fontSize: RedfruitTokens.tvBodyMedium,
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
                        autofocus: true,
                        focusNode: widget.retryFocusNode,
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
    this.autofocus = false,
    this.focusNode,
  });

  final IconData icon;
  final String label;
  final VoidCallback onSelect;
  final bool autofocus;

  /// Externally owned focus node; when omitted the button owns its own node.
  final FocusNode? focusNode;

  @override
  State<_ErrorButton> createState() => _ErrorButtonState();
}

class _ErrorButtonState extends State<_ErrorButton> {
  FocusNode? _ownedNode;
  bool _focused = false;

  @override
  void dispose() {
    _ownedNode?.dispose();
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
    final FocusNode node = widget.focusNode ?? (_ownedNode ??= FocusNode());
    return Focus(
      focusNode: node,
      autofocus: widget.autofocus,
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
                  fontSize: RedfruitTokens.tvLabelLarge,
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
                      fontSize: RedfruitTokens.tvBodySmall,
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
                      autofocus: true,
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
