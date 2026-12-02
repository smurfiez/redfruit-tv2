// SPDX-License-Identifier: GPL-3.0-only
// Home: live-preview hero carousel with a glass action capsule.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/bridge.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/player/player_controller.dart';
import '../../core/player/player_factory.dart';
import '../../data/settings_store.dart';
import '../../design/theme_tokens.dart';
import '../../l10n/app_localizations.dart';
import '../app_shell.dart';
import 'home_action_capsule.dart';
import 'home_controller.dart';
import 'home_hero_card.dart';

/// The Home tab: hero carousel, resume, related works and live preview.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  late final HomeController _controller;
  final FocusNode _heroNode = FocusNode(debugLabel: 'home-hero');
  final FocusNode _primaryNode = FocusNode(debugLabel: 'home-action-primary');
  final FocusNode _retryNode = FocusNode(debugLabel: 'home-retry');

  AppShellFocus? _shellFocus;
  bool _disposing = false;
  bool _heroFocused = false;
  bool _hasFocusedOnce = false;
  int? _lastIndex;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(homeControllerProvider.notifier);
    _controller.attach();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shellFocus = AppShellFocus.maybeOf(context);
    _shellFocus?.registerContentFocus(_heroNode);
  }

  @override
  void dispose() {
    _shellFocus?.registerContentFocus(null);
    if (!_disposing) {
      _disposing = true;
      // Stops the player listener, the timers and the proxy before the last
      // checkpoint is written, so leaving Home can never re-enter this screen.
      _controller.detach();
    }
    _heroNode.dispose();
    _primaryNode.dispose();
    _retryNode.dispose();
    super.dispose();
  }

  void _onControllerChanged(HomeState state) {
    if (_disposing || !mounted) return;
    if (state.status != HomeFeedStatus.ready) return;
    final indexChanged = state.index != _lastIndex;
    _lastIndex = state.index;
    if (!_hasFocusedOnce || (indexChanged && _heroFocused)) {
      _requestHeroFocus();
    }
  }

  void _requestHeroFocus() {
    _hasFocusedOnce = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _disposing) return;
      if (_primaryNode.hasFocus) return;
      _heroNode.requestFocus();
    });
  }

  // ---------------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------------

  String _primaryLabel(AppLocalizations l10n, HomeState state) {
    final resume = state.resume;
    if (resume != null) return l10n.actionContinueEp(resume.episodeIndex);
    return l10n.homePlayEp1;
  }

  void _openPrimary() {
    final state = ref.read(homeControllerProvider);
    final card = state.current;
    if (card == null) return;
    // The preview player never gates this: the primary pill always navigates.
    unawaited(_controller.flushProgress());
    final resume = state.resume;
    if (resume != null) {
      context.push(
        '/player/${card.id}/${resume.episodeId}?startMs=${resume.positionMs}',
      );
      return;
    }
    final episodeId = card.firstEpisodeId;
    if (episodeId == null || episodeId.isEmpty) {
      context.push('/detail/${card.id}');
      return;
    }
    context.push('/player/${card.id}/$episodeId');
  }

  void _openEpisodes() {
    final card = ref.read(homeControllerProvider).current;
    if (card == null) return;
    unawaited(_controller.flushProgress());
    context.push('/detail/${card.id}');
  }

  void _openRelated() {
    final related = ref.read(homeControllerProvider).related;
    if (related.status == HomeRelatedStatus.error) {
      _controller.retryRelated();
      return;
    }
    if (related.items.isEmpty) return;
    unawaited(_controller.flushProgress());
    context.push('/detail/${related.items.first.series.id}');
  }

  void _onHeroActivate() {
    final player = ref.read(playerControllerProvider);
    switch (player.current.state) {
      case PlayerLifecycle.playing:
        unawaited(player.pause());
      case PlayerLifecycle.paused:
        unawaited(player.play());
      case PlayerLifecycle.loading:
      case PlayerLifecycle.buffering:
        break;
      case PlayerLifecycle.completed:
      case PlayerLifecycle.idle:
      case PlayerLifecycle.error:
        unawaited(_controller.activatePreview());
    }
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    ref.listen<HomeState>(homeControllerProvider, (previous, next) {
      _onControllerChanged(next);
    });
    final state = ref.watch(homeControllerProvider);
    final player = ref.watch(playerControllerProvider);
    final settings = ref.watch(settingsProvider);
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          _HomeBackdrop(card: state.current, tokens: tokens),
          SafeArea(child: _body(context, state, player, settings, tokens, l10n)),
        ],
      ),
    );
  }

  Widget _body(
    BuildContext context,
    HomeState state,
    PlayerController player,
    AppSettings settings,
    RedfruitTokens tokens,
    AppLocalizations l10n,
  ) {
    if (state.items.isEmpty) {
      if (state.status == HomeFeedStatus.error) {
        return _FeedError(
          message: l10n.errorTitle,
          retryLabel: l10n.errorRetry,
          details: state.errorMessage,
          focusNode: _retryNode,
          onRetry: () => unawaited(_controller.retryFeed()),
        );
      }
      return Center(
        child: Text(
          l10n.commonLoading,
          key: const ValueKey<String>('home-loading'),
          style: TextStyle(fontSize: 16, color: tokens.labelSecondary),
        ),
      );
    }

    final playing = state.playerState == PlayerLifecycle.playing;
    final card = state.current;

    return Column(
      children: <Widget>[
        const SizedBox(height: 8),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final available = math.max(constraints.maxHeight - 8, 160.0);
              final heroHeight = math.min(
                available,
                constraints.maxWidth * 9 / 16 * 0.66,
              );
              final heroWidth = heroHeight * 16 / 9;
              return RepaintBoundary(
                child: _stage(
                  context,
                  state,
                  player,
                  settings,
                  heroWidth: heroWidth,
                  heroHeight: heroHeight,
                ),
              );
            },
          ),
        ),
        _SynopsisOverlay(card: card, visible: !playing, tokens: tokens),
        Padding(
          padding: const EdgeInsets.only(left: 24, right: 24, bottom: 18),
          child: RepaintBoundary(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: HomeActionCapsule(
              primaryLabel: _primaryLabel(l10n, state),
              onPrimary: card == null ? null : _openPrimary,
              onEpisodes: card == null ? null : _openEpisodes,
              favoriteLabel: state.favorite
                  ? l10n.homeUnfavorite
                  : l10n.actionFavorite,
              onFavorite: card == null
                  ? null
                  : () => unawaited(_controller.toggleFavorite()),
              favorite: state.favorite,
              relatedLabel: l10n.actionRelatedCount(state.related.items.length),
              onRelated:
                  card != null &&
                      (state.related.items.isNotEmpty ||
                          state.related.status == HomeRelatedStatus.error)
                  ? _openRelated
                  : null,
              relatedRetry: state.related.status == HomeRelatedStatus.error,
              primaryFocusNode: _primaryNode,
              onExit: () => _heroNode.requestFocus(),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _stage(
    BuildContext context,
    HomeState state,
    PlayerController player,
    AppSettings settings, {
    required double heroWidth,
    required double heroHeight,
  }) {
    final card = state.current;
    if (card == null) return const SizedBox.shrink();
    final previous = state.previousDrama;
    final next = state.nextDrama;
    final showVideo =
        state.previewOpened &&
        state.playerState != PlayerLifecycle.idle &&
        state.playerState != PlayerLifecycle.loading &&
        state.playerState != PlayerLifecycle.error;
    final video = showVideo ? player.buildVideoSurface(context) : null;

    return ClipRect(
      child: OverflowBox(
        minWidth: 0,
        maxWidth: double.infinity,
        minHeight: 0,
        maxHeight: double.infinity,
        alignment: Alignment.center,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            // Reserve the neighbour slot even when the neighbour is missing so the
            // hero stays exactly centred: without this, the first drama (no
            // previous card) is pushed off the left edge and its title is clipped.
            if (previous != null) ...<Widget>[
              HomeHeroNeighbour(
                key: const ValueKey<String>('home-hero-prev'),
                card: previous,
                width: heroWidth,
                height: heroHeight,
              ),
              const SizedBox(width: 22),
            ] else ...<Widget>[
              SizedBox(width: heroWidth),
              const SizedBox(width: 22),
            ],
            HomeHeroCard(
              key: const ValueKey<String>('home-hero'),
              card: card,
              width: heroWidth,
              height: heroHeight,
              video: video,
              hidePoster: state.previewOpened &&
                  state.playerState == PlayerLifecycle.playing,
              showPlayHint: !state.previewOpened && !settings.homeAutoPlay,
              focusNode: _heroNode,
              onLeft: _controller.previousDrama,
              onRight: _controller.nextDrama,
              onActivate: _onHeroActivate,
              onUp: () => AppShellFocus.maybeOf(context)?.focusNavBar(),
              onDown: _primaryNode.requestFocus,
              onFocusChange: (focused) => _heroFocused = focused,
            ),
            if (next != null) ...<Widget>[
              const SizedBox(width: 22),
              HomeHeroNeighbour(
                key: const ValueKey<String>('home-hero-next'),
                card: next,
                width: heroWidth,
                height: heroHeight,
              ),
            ] else ...<Widget>[
              const SizedBox(width: 22),
              SizedBox(width: heroWidth),
            ],
          ],
        ),
      ),
    );
  }
}

/// Full-bleed darkened backdrop derived from the focused drama's poster.
class _HomeBackdrop extends StatelessWidget {
  const _HomeBackdrop({required this.card, required this.tokens});

  final SeriesCardDto? card;
  final RedfruitTokens tokens;

  @override
  Widget build(BuildContext context) {
    final rawUrl = card?.coverUrl;
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (rawUrl != null && rawUrl.isNotEmpty)
            HomeProxyImage(
              rawUrl: rawUrl,
              cacheWidth: 320,
              cacheHeight: 180,
              opacity: 0.55,
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  tokens.bgBase.withValues(alpha: 0.74),
                  tokens.bgBase.withValues(alpha: 0.96),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Synopsis above the capsule: fades out while the preview is playing.
class _SynopsisOverlay extends StatelessWidget {
  const _SynopsisOverlay({
    required this.card,
    required this.visible,
    required this.tokens,
  });

  final SeriesCardDto? card;
  final bool visible;
  final RedfruitTokens tokens;

  @override
  Widget build(BuildContext context) {
    final text = card?.synopsis ?? '';
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return SizedBox(
      height: 92,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(40, 8, 40, 8),
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: disableAnimations
              ? Duration.zero
              : const Duration(milliseconds: 260),
          child: IgnorePointer(
            ignoring: !visible,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w400,
                  height: 1.4,
                  color: tokens.labelSecondary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// First-page failure: a single focused retry control.
class _FeedError extends StatelessWidget {
  const _FeedError({
    required this.message,
    required this.retryLabel,
    required this.focusNode,
    required this.onRetry,
    this.details,
  });

  final String message;
  final String retryLabel;
  final FocusNode focusNode;
  final VoidCallback onRetry;

  /// Technical reason, shown small so a field failure is diagnosable.
  final String? details;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 64),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w600,
                color: tokens.labelPrimary,
              ),
            ),
            if (details != null && details!.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              Text(
                details!,
                key: const ValueKey<String>('home-error-details'),
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w400,
                  color: tokens.labelTertiary,
                ),
              ),
            ],
            const SizedBox(height: 18),
            _RetryButton(
              focusNode: focusNode,
              label: retryLabel,
              onSelect: onRetry,
              disableAnimations: disableAnimations,
              tokens: tokens,
            ),
          ],
        ),
      ),
    );
  }
}

class _RetryButton extends StatefulWidget {
  const _RetryButton({
    required this.focusNode,
    required this.label,
    required this.onSelect,
    required this.disableAnimations,
    required this.tokens,
  });

  final FocusNode focusNode;
  final String label;
  final VoidCallback onSelect;
  final bool disableAnimations;
  final RedfruitTokens tokens;

  @override
  State<_RetryButton> createState() => _RetryButtonState();
}

class _RetryButtonState extends State<_RetryButton> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: widget.focusNode,
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            remoteActionFor(event.logicalKey) == RemoteAction.activate) {
          widget.onSelect();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: GestureDetector(
        key: const ValueKey<String>('home-retry'),
        onTap: widget.onSelect,
        child: AnimatedContainer(
          duration: widget.disableAnimations
              ? Duration.zero
              : const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 14),
          decoration: BoxDecoration(
            color: widget.tokens.bgElevated,
            borderRadius: BorderRadius.circular(28),
            border: Border.all(
              color: _focused ? widget.tokens.focusRim : Colors.transparent,
              width: 2,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.refresh_rounded,
                size: 22,
                color: widget.tokens.labelPrimary,
              ),
              const SizedBox(width: 10),
              Text(
                widget.label,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: widget.tokens.labelPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
