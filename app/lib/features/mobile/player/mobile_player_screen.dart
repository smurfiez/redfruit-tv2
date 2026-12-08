// SPDX-License-Identifier: GPL-3.0-only
// Phone fullscreen player: gesture-first chrome over the shared PlayerViewModel.
//
// Gesture arbitration: the vertical PageView owns episode swipes, the horizontal
// drag owns scrubbing, long-press owns the temporary 2x boost, and the HUD is
// mounted above all three so its buttons always win a tap. The route locks the
// device to portrait for its lifetime and restores the overlays on dispose.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/bridge.dart';
import '../../../core/codec_probe.dart';
import '../../../core/favorite_revision.dart';
import '../../../core/haptics.dart';
import '../../../core/orientation.dart';
import '../../../core/player/player_controller.dart';
import '../../../core/player/player_factory.dart';
import '../../../core/session.dart';
import '../../../data/settings_store.dart' as store;
import '../../../design/liquid_glass.dart';
import '../../../design/theme_tokens.dart';
import '../../../di.dart';
import '../../../l10n/app_localizations.dart';
import '../../home/home_hero_card.dart';
import '../../player/danmaku_overlay.dart';
import '../../player/persistent_progress_strip.dart';
import '../../player/player_viewmodel.dart';
import 'mobile_player_sheets.dart';

/// The phone player: one episode per vertical page, tap for chrome.
class MobilePlayerScreen extends ConsumerStatefulWidget {
  const MobilePlayerScreen({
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
  ConsumerState<MobilePlayerScreen> createState() => _MobilePlayerScreenState();
}

class _MobilePlayerScreenState extends ConsumerState<MobilePlayerScreen> {
  /// A scrub drag covers at most this much of the episode per full screen.
  static const int _scrubSpanMs = 90000;

  /// Now Playing position is only re-published after a jump this large, so a
  /// 4 Hz snapshot stream never turns into a 4 Hz MethodChannel stream.
  static const Duration _nowPlayingStep = Duration(seconds: 10);

  late final PlayerViewModel _viewModel;
  late final Bridge _bridge;
  late final PlayerController _player;

  final PageController _episodePageController = PageController();

  MobileMediaCapabilities? _caps;
  StreamSubscription<PlayerRemoteCommand>? _remoteCommands;

  /// Page the [PageView] is showing; the ViewModel stays the source of truth.
  int _page = 0;
  bool _pageSynced = false;
  bool _programmaticPageJump = false;

  bool _isScrubbing = false;
  double _scrubDeltaMs = 0;
  Duration _scrubTarget = Duration.zero;

  bool _isBoostingSpeed = false;
  double _doubleTapFraction = 0.5;

  bool _episodeBanner = false;
  Timer? _episodeBannerTimer;

  /// Last value pushed to `setAutoPip`; `null` until the first push lands.
  bool? _autoPip;

  /// Mirrors the shared native player's mute flag (the Home reel may have set it).
  bool _muted = false;

  /// Artwork handed to `updateNowPlaying`, resolved once per series cover.
  String? _artworkSource;
  String? _artworkUrl;

  String _nowPlayingSignature = '';
  Duration _nowPlayingPosition = Duration.zero;

  /// Last state that reached [setState]; the playback channel covers the rest.
  PlayerViewState? _lastState;

  /// Re-entrancy guard so a rapid double back cannot pop twice.
  bool _leaving = false;

  /// Localisations captured in [build] for the Now Playing subtitle.
  AppLocalizations? _l10n;

  @override
  void initState() {
    super.initState();
    _bridge = ref.read(bridgeProvider);
    _player = ref.read(playerControllerProvider);
    // `MobileMediaCapabilities` is a sibling interface, so the cast is explicit
    // (same pattern as `PlayerViewModel.exit`).
    final controller = _player;
    _caps = controller is MobileMediaCapabilities
        ? controller as MobileMediaCapabilities
        : null;
    _muted = _caps?.muted ?? false;
    final settings = ref.read(store.settingsProvider);
    // A deep link straight into the player has not read the keystore yet;
    // without this the favourite stays local-only.
    unawaited(ref.read(sessionProvider.notifier).restore());
    _viewModel = PlayerViewModel(
      bridge: _bridge,
      player: _player,
      database: ref.read(databaseProvider),
      codecProbe: ref.read(codecProbeProvider),
      persistSettings: (store.AppSettings Function(store.AppSettings) change) =>
          ref.read(store.settingsProvider.notifier).update(change),
      settings: settings,
      seriesId: widget.seriesId,
      episodeId: widget.episodeId,
      startAt: widget.startAt,
      credentialsProvider: () => ref.read(sessionProvider).credentialsJson,
    )..addListener(_onViewModelChanged);
    _lastState = _viewModel.state;
    _viewModel.playback.addListener(_onPlaybackChanged);
    unawaited(_viewModel.initialize());

    // The player is the only phone screen that turns auto-PiP on; Home forces
    // it back off on every attach.
    final caps = _caps;
    if (caps != null) {
      _autoPip = settings.autoPip;
      unawaited(caps.setAutoPip(settings.autoPip));
      _remoteCommands = caps.remoteCommands.listen(
        (PlayerRemoteCommand command) =>
            unawaited(_viewModel.handleRemoteCommand(command)),
      );
    }

    unawaited(
      SystemChrome.setPreferredOrientations(mobilePortraitOrientations),
    );
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  }

  @override
  void dispose() {
    unawaited(_remoteCommands?.cancel());
    _remoteCommands = null;
    _episodeBannerTimer?.cancel();
    _episodeBannerTimer = null;
    _viewModel.removeListener(_onViewModelChanged);
    _viewModel.playback.removeListener(_onPlaybackChanged);
    // `exit()` saves progress, stops the proxy and clears PiP / Now Playing.
    unawaited(_viewModel.exit());
    _viewModel.dispose();
    _episodePageController.dispose();
    unawaited(
      SystemChrome.setPreferredOrientations(mobilePortraitOrientations),
    );
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // ViewModel → screen synchronisation
  // ---------------------------------------------------------------------------

  void _onViewModelChanged() {
    if (!mounted) return;
    final state = _viewModel.state;
    if (state == _lastState) return;
    _lastState = state;
    _syncEpisodePage(state);
    _syncNowPlaying(state);
    _syncAutoPip(state);
    setState(() {});
  }

  /// 4 Hz playback channel: only the media session moves here, and only when
  /// the 10 s jump gate in [_syncNowPlaying] lets it.
  void _onPlaybackChanged() {
    if (!mounted) return;
    _syncNowPlaying(_viewModel.state);
  }

  /// Mirrors a programmatic episode change into the PageView without letting
  /// `onPageChanged` fire a second `selectEpisode`.
  void _syncEpisodePage(PlayerViewState state) {
    final index = state.episodeIndex;
    if (!_episodePageController.hasClients) return;
    if (!_pageSynced) {
      _pageSynced = true;
      _page = index;
      if (_episodePageController.page?.round() != index) {
        _episodePageController.jumpToPage(index);
      }
      return;
    }
    if (index == _page) return;
    _programmaticPageJump = true;
    _page = index;
    unawaited(
      _episodePageController
          .animateToPage(
            index,
            duration: MediaQuery.maybeDisableAnimationsOf(context) ?? false
                ? Duration.zero
                : const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(() => _programmaticPageJump = false),
    );
  }

  void _syncAutoPip(PlayerViewState state) {
    final caps = _caps;
    if (caps == null) return;
    final wanted = _viewModel.settings.autoPip && state.playing;
    if (wanted == _autoPip) return;
    _autoPip = wanted;
    unawaited(caps.setAutoPip(wanted));
  }

  void _syncNowPlaying(PlayerViewState state) {
    final caps = _caps;
    if (caps == null) return;
    final cover = state.coverUrl;
    if (cover.isNotEmpty && cover != _artworkSource) {
      _artworkSource = cover;
      unawaited(_resolveArtwork(cover));
    }
    final hasNext = state.episodeIndex + 1 < state.episodes.length;
    final hasPrev = state.episodeIndex > 0;
    final signature = <String>[
      state.episodeId,
      state.title,
      state.playing.toString(),
      state.effectiveSpeed.toStringAsFixed(2),
      state.snapshot.duration.inMilliseconds.toString(),
      hasNext.toString(),
      hasPrev.toString(),
      _artworkUrl == null ? 'no-art' : 'art',
    ].join('|');
    final jumped =
        (state.snapshot.position - _nowPlayingPosition).abs() >=
        _nowPlayingStep;
    if (signature == _nowPlayingSignature && !jumped) return;
    _nowPlayingSignature = signature;
    _nowPlayingPosition = state.snapshot.position;
    unawaited(
      caps.updateNowPlaying(
        title: state.title,
        subtitle: _episodeSubtitle(state),
        artworkLocalUrl: _artworkUrl,
        duration: state.snapshot.duration,
        position: state.snapshot.position,
        rate: state.effectiveSpeed,
        playing: state.playing,
        hasNext: hasNext,
        hasPrev: hasPrev,
      ),
    );
  }

  Future<void> _resolveArtwork(String coverUrl) async {
    try {
      final local = await _bridge.imageProxyUrl(rawHttpsUrl: coverUrl);
      if (!mounted || _artworkSource != coverUrl) return;
      _artworkUrl = local;
      // The signature changed: publish the card again with its artwork.
      _syncNowPlaying(_viewModel.state);
    } catch (error) {
      debugPrint('redfruit: now playing artwork failed — $error');
    }
  }

  String _episodeSubtitle(PlayerViewState state) {
    final banner =
        _l10n?.playerEpisodeBanner(state.episodeNumber, state.totalEpisodes) ??
        'Ep ${state.episodeNumber} / ${state.totalEpisodes}';
    final title = state.episode?.title ?? '';
    return title.isEmpty ? banner : '$banner · $title';
  }

  // ---------------------------------------------------------------------------
  // Gestures
  // ---------------------------------------------------------------------------

  void _onEpisodePageChanged(int index) {
    final previous = _page;
    _page = index;
    if (_programmaticPageJump) {
      _programmaticPageJump = false;
      return;
    }
    if (index == previous) return;
    if (_viewModel.state.episodes.isEmpty) return;
    AppHaptics.medium();
    _flashEpisodeBanner();
    unawaited(_viewModel.selectEpisode(index));
  }

  void _flashEpisodeBanner() {
    if (_viewModel.state.hudVisible) return;
    _episodeBannerTimer?.cancel();
    setState(() => _episodeBanner = true);
    _episodeBannerTimer = Timer(PlayerViewModel.episodeBannerDuration, () {
      if (!mounted) return;
      setState(() => _episodeBanner = false);
    });
  }

  void _onTap() {
    _viewModel.toggleHud();
  }

  void _onDoubleTapDown(TapDownDetails details) {
    final width = MediaQuery.sizeOf(context).width;
    if (width <= 0) return;
    _doubleTapFraction = details.localPosition.dx / width;
  }

  void _onDoubleTap() {
    AppHaptics.light();
    if (_doubleTapFraction < 0.30) {
      unawaited(_viewModel.replayTen());
      return;
    }
    if (_doubleTapFraction > 0.70) {
      unawaited(_viewModel.forwardTen());
      return;
    }
    if (_viewModel.state.playing) {
      unawaited(_viewModel.pause());
    } else {
      unawaited(_viewModel.play());
    }
  }

  void _onLongPressStart(LongPressStartDetails details) {
    AppHaptics.medium();
    setState(() => _isBoostingSpeed = true);
    unawaited(_viewModel.setTemporarySpeed(2.0));
  }

  void _endSpeedBoost() {
    if (!_isBoostingSpeed) return;
    setState(() => _isBoostingSpeed = false);
    unawaited(_viewModel.setTemporarySpeed(null));
  }

  void _onHorizontalDragStart(DragStartDetails details) {
    final state = _viewModel.state;
    if (state.snapshot.duration <= Duration.zero) return;
    // The recognizer only wins once the drag is clearly horizontal, and the
    // PageView physics flip to NeverScrollable while this flag is up.
    setState(() {
      _isScrubbing = true;
      _scrubDeltaMs = 0;
      _scrubTarget = state.snapshot.position;
    });
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    if (!_isScrubbing) return;
    final state = _viewModel.state;
    final duration = state.snapshot.duration;
    if (duration <= Duration.zero) return;
    final width = MediaQuery.sizeOf(context).width;
    if (width <= 0) return;
    final span = math.min(duration.inMilliseconds, _scrubSpanMs).toDouble();
    _scrubDeltaMs += (details.delta.dx / width) * span;
    final targetMs = (state.snapshot.position.inMilliseconds + _scrubDeltaMs)
        .clamp(0, duration.inMilliseconds)
        .toDouble();
    setState(() => _scrubTarget = Duration(milliseconds: targetMs.round()));
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    if (!_isScrubbing) return;
    final target = _scrubTarget;
    setState(() => _isScrubbing = false);
    unawaited(_viewModel.seekTo(target));
  }

  void _onHorizontalDragCancel() {
    if (!_isScrubbing) return;
    setState(() => _isScrubbing = false);
  }

  // ---------------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------------

  Future<void> _leave() async {
    if (_leaving) return;
    _leaving = true;
    try {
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

  Future<void> _toggleFavorite() async {
    await _viewModel.toggleFavorite();
    if (!mounted) return;
    ref.read(favoriteRevisionProvider.notifier).state++;
  }

  void _toggleMute() {
    final caps = _caps;
    if (caps == null) return;
    final next = !_muted;
    if (!mounted) return;
    setState(() => _muted = next);
    AppHaptics.light();
    unawaited(caps.setMuted(next));
  }

  Future<void> _openEpisodes() =>
      showMobileEpisodesSheet(context: context, viewModel: _viewModel);

  Future<void> _openComments() => showMobileCommentsSheet(
    context: context,
    bridge: _bridge,
    seriesId: _viewModel.state.seriesId,
    episodeId: _viewModel.state.episodeId,
  );

  Future<void> _openSettings([
    MobilePlaybackSection section = MobilePlaybackSection.all,
  ]) => showMobilePlaybackSettingsSheet(
    context: context,
    viewModel: _viewModel,
    initialSection: section,
  );

  void _enterPip() {
    final caps = _caps;
    if (caps == null) return;
    AppHaptics.light();
    unawaited(caps.enterPip());
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    _l10n = l10n;
    final tokens = RedfruitTokens.of(context);
    final settings = ref.watch(store.settingsProvider);
    ref.listen<store.AppSettings>(store.settingsProvider, (
      store.AppSettings? previous,
      store.AppSettings next,
    ) {
      _viewModel.applySettings(next);
      final caps = _caps;
      if (caps != null &&
          previous != null &&
          previous.autoPip != next.autoPip) {
        _autoPip = next.autoPip && _viewModel.state.playing;
        unawaited(caps.setAutoPip(_autoPip!));
      }
    });
    final state = _viewModel.state;
    if (state.episodeIndex != _page) {
      // First build may land before the PageView has clients.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncEpisodePage(_viewModel.state);
      });
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        unawaited(_leave());
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF000000),
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            _episodePages(state),
            _danmakuLayer(state, settings),
            if (settings.persistentProgressStrip && state.showsProgressStrip)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: PersistentProgressStrip(
                  key: const ValueKey<String>('mobile-player-progress-strip'),
                  playback: _viewModel.playback,
                ),
              ),
            ..._transientBadges(state, l10n),
            _hud(state, settings, tokens, l10n),
            if (state.hasError) _errorCard(state, tokens, l10n),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Layers
  // ---------------------------------------------------------------------------

  Widget _episodePages(PlayerViewState state) {
    final count = math.max(1, state.episodes.length);
    return PageView.builder(
      key: const ValueKey<String>('mobile-player-episodes'),
      controller: _episodePageController,
      scrollDirection: Axis.vertical,
      physics: _isScrubbing || _isBoostingSpeed
          ? const NeverScrollableScrollPhysics()
          : const PageScrollPhysics(),
      itemCount: count,
      onPageChanged: _onEpisodePageChanged,
      itemBuilder: (BuildContext context, int index) {
        final active = state.episodes.isEmpty || index == state.episodeIndex;
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            const ColoredBox(color: Color(0xFF000000)),
            if (active) _videoPage(state),
            _gestureLayer(active),
          ],
        );
      },
    );
  }

  Widget _videoPage(PlayerViewState state) {
    final posterVisible =
        state.loading || state.snapshot.state == PlayerLifecycle.loading;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        KeyedSubtree(
          key: const ValueKey<String>('mobile-player-video'),
          child: _player.buildVideoSurface(context),
        ),
        if (state.coverUrl.isNotEmpty)
          Positioned.fill(
            child: IgnorePointer(
              // The native surface paints black until the first frame lands;
              // the poster sits on top so the switch-in never flashes.
              child: AnimatedOpacity(
                key: const ValueKey<String>('mobile-player-poster'),
                opacity: posterVisible ? 1 : 0,
                duration: MediaQuery.maybeDisableAnimationsOf(context) ?? false
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                child: HomeProxyImage(
                  rawUrl: state.coverUrl,
                  fit: BoxFit.cover,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _gestureLayer(bool active) => Semantics(
    // The invisible frame is the only target that reveals the HUD, so VoiceOver
    // needs a spoken label; without it the surface is an unnamed button.
    label: _viewModel.state.hudVisible
        ? AppLocalizations.of(context).mobilePlayerHideControls
        : AppLocalizations.of(context).mobilePlayerShowControls,
    button: true,
    child: GestureDetector(
      key: active ? const ValueKey<String>('mobile-player-gestures') : null,
      behavior: HitTestBehavior.translucent,
      onTap: _onTap,
      onDoubleTapDown: _onDoubleTapDown,
      onDoubleTap: _onDoubleTap,
      onLongPressStart: _onLongPressStart,
      onLongPressEnd: (LongPressEndDetails details) => _endSpeedBoost(),
      onLongPressCancel: _endSpeedBoost,
      onHorizontalDragStart: _onHorizontalDragStart,
      onHorizontalDragUpdate: _onHorizontalDragUpdate,
      onHorizontalDragEnd: _onHorizontalDragEnd,
      onHorizontalDragCancel: _onHorizontalDragCancel,
      child: const SizedBox.expand(),
    ),
  );

  Widget _danmakuLayer(PlayerViewState state, store.AppSettings settings) {
    if (!settings.danmakuEnabled || state.episodes.isEmpty) {
      return const SizedBox.shrink();
    }
    final size = MediaQuery.sizeOf(context);
    return Positioned(
      top: MediaQuery.paddingOf(context).top,
      left: 0,
      right: 0,
      height: size.height * 0.38,
      child: IgnorePointer(
        child: DanmakuOverlay(
          seriesId: state.seriesId,
          episodeId: state.episodeId,
          playback: _viewModel.playback,
          enabled: settings.danmakuEnabled,
          opacity: settings.danmakuOpacity,
          fontScale: settings.danmakuFontScale,
          maxLanes: settings.danmakuMaxLanes,
        ),
      ),
    );
  }

  List<Widget> _transientBadges(PlayerViewState state, AppLocalizations l10n) {
    final top = MediaQuery.paddingOf(context).top;
    return <Widget>[
      if (_isBoostingSpeed)
        Positioned(
          top: top + 12,
          left: 0,
          right: 0,
          child: IgnorePointer(
            child: Center(
              child: LiquidGlassSurface(
                key: const ValueKey<String>('mobile-player-speed-boost'),
                variant: GlassVariant.clear,
                borderRadius: const BorderRadius.all(Radius.circular(22)),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const Icon(
                      Icons.fast_forward_rounded,
                      size: 18,
                      color: RedfruitTokens.mediaHudLabel,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      l10n.mobileSpeedBoostBadge,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: RedfruitTokens.mediaHudLabel,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      if (state.seekBadgeForward != null)
        Center(
          child: IgnorePointer(
            child: KeyedSubtree(
              key: const ValueKey<String>('mobile-player-seek-badge'),
              child: LiquidGlassSurface(
                variant: GlassVariant.clear,
                borderRadius: const BorderRadius.all(Radius.circular(22)),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      state.seekBadgeForward!
                          ? Icons.fast_forward_rounded
                          : Icons.fast_rewind_rounded,
                      size: 22,
                      color: RedfruitTokens.mediaHudLabel,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      state.seekBadgeForward!
                          ? l10n.playerForward10
                          : l10n.playerReplay10,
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
          ),
        ),
      if (_isScrubbing)
        Center(
          child: IgnorePointer(
            child: KeyedSubtree(
              key: const ValueKey<String>('mobile-player-scrub-badge'),
              child: LiquidGlassSurface(
                variant: GlassVariant.clear,
                borderRadius: const BorderRadius.all(Radius.circular(20)),
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 14,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '${_formatClock(_scrubTarget)} / '
                      '${_formatClock(state.snapshot.duration)}',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        fontFeatures: <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                        color: RedfruitTokens.mediaHudLabel,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _scrubOffsetLabel(_viewModel.playback.value.position),
                      style: TextStyle(
                        fontSize: 13,
                        color: RedfruitTokens.mediaHudLabel.withValues(
                          alpha: 0.7,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      if ((_episodeBanner || state.episodeBannerVisible) && !state.hudVisible)
        Positioned(
          top: top + 16,
          left: 0,
          right: 0,
          child: IgnorePointer(
            child: Center(
              child: LiquidGlassSurface(
                key: const ValueKey<String>('mobile-player-episode-banner'),
                variant: GlassVariant.clear,
                borderRadius: const BorderRadius.all(Radius.circular(22)),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 10,
                ),
                child: Text(
                  l10n.playerEpisodeBanner(
                    state.episodeNumber,
                    state.totalEpisodes,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: RedfruitTokens.mediaHudLabel,
                  ),
                ),
              ),
            ),
          ),
        ),
    ];
  }

  String _scrubOffsetLabel(Duration from) {
    final deltaMs = _scrubTarget.inMilliseconds - from.inMilliseconds;
    final seconds = (deltaMs / 1000).round();
    final sign = seconds >= 0 ? '+' : '';
    return '$sign${seconds}s';
  }

  Widget _hud(
    PlayerViewState state,
    store.AppSettings settings,
    RedfruitTokens tokens,
    AppLocalizations l10n,
  ) {
    final visible = state.hudVisible;
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        key: const ValueKey<String>('mobile-player-hud'),
        opacity: visible ? 1 : 0,
        duration: MediaQuery.maybeDisableAnimationsOf(context) ?? false
            ? Duration.zero
            : const Duration(milliseconds: 180),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _topBar(state, settings, tokens, l10n),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _bottomDeck(state, tokens, l10n),
            ),
          ],
        ),
      ),
    );
  }

  Widget _topBar(
    PlayerViewState state,
    store.AppSettings settings,
    RedfruitTokens tokens,
    AppLocalizations l10n,
  ) {
    final caps = _caps;
    final pip = caps != null && caps.supportsPip;
    return Container(
      padding: EdgeInsets.fromLTRB(
        4,
        MediaQuery.paddingOf(context).top +
            4 +
            // Step below the global frame-stats badge when it is enabled.
            (settings.showFpsCounter ? 26 : 0),
        4,
        16,
      ),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0xCC000000), Color(0x00000000)],
        ),
      ),
      child: Row(
        children: <Widget>[
          _HudIconButton(
            buttonKey: const ValueKey<String>('mobile-player-back'),
            icon: Icons.chevron_left_rounded,
            label: MaterialLocalizations.of(context).backButtonTooltip,
            onTap: () => unawaited(_leave()),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    state.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: RedfruitTokens.mediaHudLabel,
                    ),
                  ),
                  Text(
                    state.totalEpisodes > 0
                        ? l10n.playerEpisodeBanner(
                            state.episodeNumber,
                            state.totalEpisodes,
                          )
                        : '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: RedfruitTokens.mediaHudLabel.withValues(
                        alpha: 0.7,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          _HudIconButton(
            buttonKey: const ValueKey<String>('mobile-player-favorite'),
            icon: state.favorite
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            label: l10n.actionFavorite,
            onTap: () => unawaited(_toggleFavorite()),
          ),
          if (_caps != null)
            _HudIconButton(
              buttonKey: const ValueKey<String>('mobile-player-mute'),
              icon: _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              label: _muted ? l10n.mobileUnmute : l10n.mobileMute,
              onTap: _toggleMute,
            ),
          if (pip)
            _HudIconButton(
              buttonKey: const ValueKey<String>('mobile-player-pip'),
              icon: Icons.picture_in_picture_alt_rounded,
              label: l10n.mobilePip,
              onTap: _enterPip,
            ),
          _HudIconButton(
            buttonKey: const ValueKey<String>('mobile-player-danmaku'),
            icon: settings.danmakuEnabled
                ? Icons.subtitles_rounded
                : Icons.subtitles_off_rounded,
            label: l10n.playerDanmakuSettings,
            onTap: () => unawaited(
              _viewModel.setDanmakuEnabled(!settings.danmakuEnabled),
            ),
          ),
          _HudIconButton(
            buttonKey: const ValueKey<String>('mobile-player-more'),
            icon: Icons.more_horiz_rounded,
            label: l10n.playerMoreSettings,
            onTap: () => unawaited(_openSettings()),
          ),
        ],
      ),
    );
  }

  Widget _bottomDeck(
    PlayerViewState state,
    RedfruitTokens tokens,
    AppLocalizations l10n,
  ) {
    return Container(
      padding: EdgeInsets.fromLTRB(
        16,
        20,
        16,
        MediaQuery.paddingOf(context).bottom + 14,
      ),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: <Color>[Color(0xCC000000), Color(0x00000000)],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _PlayerScrubber(
            playback: _viewModel.playback,
            onSeek: (Duration target) => unawaited(_viewModel.seekTo(target)),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              _HudIconButton(
                buttonKey: const ValueKey<String>('mobile-player-prev-episode'),
                icon: Icons.skip_previous_rounded,
                size: 26,
                label: l10n.playerPrevEpisode,
                onTap: () => unawaited(_viewModel.previousEpisode()),
              ),
              const SizedBox(width: 26),
              _PlayPauseButton(
                playing: state.playing,
                tokens: tokens,
                label: state.playing ? l10n.playerPause : l10n.playerPlay,
                onTap: () => unawaited(_viewModel.togglePlayFromHud()),
              ),
              const SizedBox(width: 26),
              _HudIconButton(
                buttonKey: const ValueKey<String>('mobile-player-next-episode'),
                icon: Icons.skip_next_rounded,
                size: 26,
                label: l10n.playerNextEpisode,
                onTap: () => unawaited(_viewModel.nextEpisode()),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            key: const ValueKey<String>('mobile-player-pill-strip'),
            scrollDirection: Axis.horizontal,
            child: Row(
              children: <Widget>[
                _HudPill(
                  pillKey: const ValueKey<String>('mobile-player-episodes-btn'),
                  icon: Icons.grid_view_rounded,
                  // Compact by design: no localized key for `Ep n/total` yet
                  // (same label the TV HUD uses).
                  label: state.totalEpisodes > 0
                      ? 'Ep ${state.episodeNumber}/${state.totalEpisodes}'
                      : l10n.actionEpisodes,
                  onTap: () => unawaited(_openEpisodes()),
                ),
                const SizedBox(width: 6),
                _HudPill(
                  pillKey: const ValueKey<String>('mobile-player-comments-btn'),
                  icon: Icons.mode_comment_outlined,
                  label: l10n.playerComments,
                  onTap: () => unawaited(_openComments()),
                ),
                const SizedBox(width: 6),
                _HudPill(
                  pillKey: const ValueKey<String>('mobile-player-speed-btn'),
                  icon: Icons.speed_rounded,
                  label: '${_speedLabel(state.speed)}×',
                  onTap: () =>
                      unawaited(_openSettings(MobilePlaybackSection.speed)),
                ),
                const SizedBox(width: 6),
                _HudPill(
                  pillKey: const ValueKey<String>('mobile-player-quality-btn'),
                  icon: Icons.high_quality_rounded,
                  label: state.qualityLabel.isNotEmpty
                      ? state.qualityLabel
                      : (state.quality == 0
                            ? l10n.mobileQualityAuto
                            : '${state.quality}p'),
                  onTap: () =>
                      unawaited(_openSettings(MobilePlaybackSection.quality)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorCard(
    PlayerViewState state,
    RedfruitTokens tokens,
    AppLocalizations l10n,
  ) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: LiquidGlassSurface(
          variant: GlassVariant.regular,
          borderRadius: const BorderRadius.all(Radius.circular(24)),
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.error_outline_rounded,
                size: 28,
                color: tokens.labelSecondary,
              ),
              const SizedBox(height: 10),
              Text(
                state.errorMessage ?? l10n.errorTitle,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, color: tokens.labelPrimary),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: Material(
                  color: tokens.accent,
                  borderRadius: BorderRadius.circular(22),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(22),
                    onTap: () => unawaited(_viewModel.retry()),
                    child: Center(
                      child: Text(
                        l10n.errorRetry,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: tokens.accentOnFill,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              TextButton(
                onPressed: () {
                  _viewModel.backToEpisodes();
                  unawaited(_openEpisodes());
                },
                child: Text(
                  l10n.playerBackToEpisodes,
                  style: TextStyle(fontSize: 14, color: tokens.labelSecondary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _speedLabel(double speed) =>
      speed == speed.roundToDouble() ? speed.toStringAsFixed(1) : '$speed';
}

/// `mm:ss`, or `h:mm:ss` once the episode is an hour long.
String _formatClock(Duration value) {
  final total = value.inSeconds;
  final seconds = (total % 60).toString().padLeft(2, '0');
  final minutes = ((total ~/ 60) % 60).toString().padLeft(2, '0');
  final hours = total ~/ 3600;
  if (hours > 0) return '$hours:$minutes:$seconds';
  return '$minutes:$seconds';
}

/// Buffered-aware scrubber: the value only moves the player on release.
class _PlayerScrubber extends StatefulWidget {
  const _PlayerScrubber({required this.playback, required this.onSeek});

  final ValueListenable<PlayerSnapshot> playback;
  final ValueChanged<Duration> onSeek;

  @override
  State<_PlayerScrubber> createState() => _PlayerScrubberState();
}

class _PlayerScrubberState extends State<_PlayerScrubber> {
  double? _draggingMs;

  @override
  void initState() {
    super.initState();
    widget.playback.addListener(_onPlayback);
  }

  @override
  void didUpdateWidget(_PlayerScrubber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playback != widget.playback) {
      oldWidget.playback.removeListener(_onPlayback);
      widget.playback.addListener(_onPlayback);
    }
  }

  @override
  void dispose() {
    widget.playback.removeListener(_onPlayback);
    super.dispose();
  }

  /// Repaints the slider only; the phone route stays untouched.
  void _onPlayback() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = widget.playback.value;
    final total = snapshot.duration.inMilliseconds.toDouble();
    final max = total <= 0 ? 1.0 : total;
    final value = (_draggingMs ?? snapshot.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final secondary = snapshot.buffered.inMilliseconds.toDouble().clamp(
      0.0,
      max,
    );
    final enabled = total > 0;
    const style = TextStyle(
      fontSize: 12,
      fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      color: RedfruitTokens.mediaHudLabel,
    );
    return Column(
      children: <Widget>[
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            activeTrackColor: RedfruitTokens.mediaHudLabel,
            inactiveTrackColor: RedfruitTokens.mediaHudLabel.withValues(
              alpha: 0.24,
            ),
            secondaryActiveTrackColor: RedfruitTokens.mediaHudLabel.withValues(
              alpha: 0.45,
            ),
            thumbColor: RedfruitTokens.mediaHudLabel,
          ),
          child: Slider(
            key: const ValueKey<String>('mobile-player-scrubber'),
            value: value,
            max: max,
            secondaryTrackValue: secondary,
            onChanged: !enabled
                ? null
                : (double next) => setState(() => _draggingMs = next),
            onChangeEnd: !enabled
                ? null
                : (double next) {
                    setState(() => _draggingMs = null);
                    widget.onSeek(Duration(milliseconds: next.round()));
                  },
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(
              _formatClock(Duration(milliseconds: value.round())),
              style: style,
            ),
            Text(_formatClock(snapshot.duration), style: style),
          ],
        ),
      ],
    );
  }
}

/// 44x44 clear-glass icon button used across the player chrome.
class _HudIconButton extends StatelessWidget {
  const _HudIconButton({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.onTap,
    this.size = 22,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: buttonKey,
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: Icon(
                icon,
                size: size,
                color: RedfruitTokens.mediaHudLabel,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlayPauseButton extends StatelessWidget {
  const _PlayPauseButton({
    required this.playing,
    required this.tokens,
    required this.label,
    required this.onTap,
  });

  final bool playing;
  final RedfruitTokens tokens;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: tokens.accent,
        shape: const CircleBorder(),
        child: InkWell(
          key: const ValueKey<String>('mobile-player-play-pause'),
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 52,
            height: 52,
            child: Icon(
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: 30,
              color: tokens.accentOnFill,
            ),
          ),
        ),
      ),
    );
  }
}

class _HudPill extends StatelessWidget {
  const _HudPill({
    required this.pillKey,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final Key pillKey;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: LiquidGlassSurface(
        variant: GlassVariant.clear,
        borderRadius: const BorderRadius.all(Radius.circular(22)),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: pillKey,
            borderRadius: const BorderRadius.all(Radius.circular(22)),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 11),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(icon, size: 14, color: RedfruitTokens.mediaHudLabel),
                    const SizedBox(width: 5),
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: RedfruitTokens.mediaHudLabel,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
