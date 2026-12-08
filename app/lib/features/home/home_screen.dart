// SPDX-License-Identifier: GPL-3.0-only
// Home: live-preview hero carousel with an always-visible synopsis.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/bridge.dart';
import '../../core/favorites.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/player/player_controller.dart';
import '../../core/player/player_factory.dart';
import '../../data/settings_store.dart';
import '../../design/liquid_glass.dart';
import '../../design/theme_tokens.dart';
import '../../l10n/app_localizations.dart';
import '../app_shell.dart';
import 'home_controller.dart';
import 'home_hero_card.dart';

/// The Home tab: hero carousel, resume, synopsis and live preview.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  static const Duration _favoriteToastDuration = Duration(milliseconds: 1800);

  late final HomeController _controller;
  final FocusNode _heroNode = FocusNode(debugLabel: 'home-hero');
  final FocusNode _retryNode = FocusNode(debugLabel: 'home-retry');

  AppShellFocus? _shellFocus;
  GoRouterDelegate? _routerDelegate;
  String? _homeRoutePath;
  bool _attached = false;
  bool _disposing = false;
  bool _heroFocused = false;
  bool _hasFocusedOnce = false;
  int? _lastIndex;
  String? _favoriteToast;
  Timer? _favoriteToastTimer;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(homeControllerProvider.notifier);
    _controller.attach();
    _attached = true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shellFocus = AppShellFocus.maybeOf(context);
    _shellFocus?.registerContentFocus(_heroNode);
    final delegate = GoRouter.maybeOf(context)?.routerDelegate;
    if (!identical(delegate, _routerDelegate)) {
      _routerDelegate?.removeListener(_onRouteChanged);
      _routerDelegate = delegate;
      if (delegate != null) {
        _homeRoutePath ??=
            delegate.currentConfiguration.lastOrNull?.matchedLocation;
        delegate.addListener(_onRouteChanged);
      }
    }
  }

  void _onRouteChanged() {
    if (_disposing || !mounted) return;
    final delegate = _routerDelegate;
    final homePath = _homeRoutePath;
    if (delegate == null || homePath == null) return;
    final currentPath =
        delegate.currentConfiguration.lastOrNull?.matchedLocation;
    final isTopRoute = currentPath == homePath;
    if (!isTopRoute && _attached) {
      _attached = false;
      _controller.detach();
    } else if (isTopRoute && !_attached) {
      _attached = true;
      _controller.attach();
    }
  }

  @override
  void dispose() {
    _favoriteToastTimer?.cancel();
    _routerDelegate?.removeListener(_onRouteChanged);
    _routerDelegate = null;
    _shellFocus?.registerContentFocus(null);
    if (!_disposing) {
      _disposing = true;
      if (_attached) {
        _attached = false;
        // Stops the player listener, the timers and the proxy. The preview
        // never writes history, so leaving Home cannot record a checkpoint.
        _controller.detach();
      }
    }
    _heroNode.dispose();
    _retryNode.dispose();
    super.dispose();
  }

  void _onControllerChanged(HomeState state) {
    if (_disposing || !mounted) return;
    if (state.status != HomeFeedStatus.ready) return;
    final indexChanged = state.index != _lastIndex;
    _lastIndex = state.index;
    if (indexChanged) _clearFavoriteToast();
    if (!_hasFocusedOnce || (indexChanged && _heroFocused)) {
      _requestHeroFocus();
    }
  }

  void _clearFavoriteToast() {
    _favoriteToastTimer?.cancel();
    _favoriteToastTimer = null;
    if (_favoriteToast == null) return;
    setState(() => _favoriteToast = null);
  }

  void _requestHeroFocus() {
    _hasFocusedOnce = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _disposing) return;
      _heroNode.requestFocus();
    });
  }

  // ---------------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------------

  void _openPrimary() {
    final state = ref.read(homeControllerProvider);
    final card = state.current;
    if (card == null) return;
    // The hero press never waits for the preview player: OK always navigates.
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

  void _onHeroActivate() => _openPrimary();

  /// Favourites the focused drama and reports the persisted outcome.
  Future<void> _toggleFavorite(SeriesCardDto card) async {
    await ref.read(favoritesProvider.notifier).toggle(card);
    if (!mounted || _disposing) return;
    // Read after the awaited write so a rolled-back optimistic update reports
    // the true state.
    final favorited = ref.read(favoritesProvider).contains(card.id);
    final l10n = AppLocalizations.of(context);
    final message = favorited
        ? l10n.homeFavoritedToast(card.title)
        : l10n.homeUnfavoritedToast(card.title);
    _favoriteToastTimer?.cancel();
    setState(() => _favoriteToast = message);
    _favoriteToastTimer = Timer(_favoriteToastDuration, () {
      _favoriteToastTimer = null;
      if (!mounted || _disposing) return;
      setState(() => _favoriteToast = null);
    });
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
    final favorites = ref.watch(favoritesProvider);
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          _HomeBackdrop(card: state.current, tokens: tokens),
          SafeArea(
            child: _body(
              context,
              state,
              player,
              settings,
              tokens,
              l10n,
              favorites,
            ),
          ),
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
    Set<String> favorites,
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
          style: TextStyle(
            fontSize: RedfruitTokens.tvBodyMedium,
            color: tokens.labelSecondary,
          ),
        ),
      );
    }

    final card = state.current;
    final bool refreshing = state.status == HomeFeedStatus.loading;

    return Stack(
      children: <Widget>[
        Column(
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
                      favorites: favorites,
                    ),
                  );
                },
              ),
            ),
            // The synopsis is permanent: it stays readable while the inline
            // preview plays, so the hero never loses its only description.
            _SynopsisOverlay(card: card, tokens: tokens),
          ],
        ),
        if (refreshing)
          Positioned(
            left: 0,
            right: 0,
            bottom: 36,
            child: IgnorePointer(
              child: Center(
                child: _RefreshLoaderBanner(
                  key: const ValueKey<String>('home-refresh-loading'),
                  label: l10n.homeLoadingNextBatch,
                ),
              ),
            ),
          ),
        if (_favoriteToast != null)
          Positioned(
            left: 0,
            right: 0,
            bottom: 36,
            child: IgnorePointer(
              child: Center(
                child: _FavoriteToast(
                  key: const ValueKey<String>('home-favorite-toast'),
                  label: _favoriteToast!,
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
    required Set<String> favorites,
  }) {
    final card = state.current;
    if (card == null) return const SizedBox.shrink();
    final previous = state.previousDrama;
    final next = state.nextDrama;
    // Only show the live surface once the preview actually renders pictures:
    // during loading/buffering the reused GL texture would still paint the
    // previous video's last frame, so keep the poster mounted until then.
    final showVideo =
        state.previewOpened &&
        (state.playerState == PlayerLifecycle.playing ||
            state.playerState == PlayerLifecycle.paused);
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
              hidePoster:
                  state.previewOpened &&
                  state.playerState == PlayerLifecycle.playing,
              showPlayHint: !state.previewOpened && !settings.homeAutoPlay,
              favorited: favorites.contains(card.id),
              focusNode: _heroNode,
              onLeft: _controller.previousDrama,
              onRight: _controller.nextDrama,
              onDown: () => unawaited(_controller.refreshFeed()),
              onActivate: _onHeroActivate,
              onLongPress: () => unawaited(_toggleFavorite(card)),
              onUp: () => AppShellFocus.maybeOf(context)?.focusNavBar(),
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

/// Compact glass banner shown while a D-pad Down refresh fetches the next
/// batch. It is wrapped in `IgnorePointer` by the caller, so it never steals
/// touch or focus from the hero.
class _RefreshLoaderBanner extends StatelessWidget {
  const _RefreshLoaderBanner({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return LiquidGlassSurface(
      borderRadius: const BorderRadius.all(Radius.circular(24)),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (disableAnimations)
            Icon(Icons.refresh_rounded, size: 18, color: tokens.accent)
          else
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: tokens.accent,
              ),
            ),
          const SizedBox(width: 10),
          Text(
            label,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: tokens.labelPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

/// Transient glass banner shown after a long-press favourite toggle. Wrapped in
/// `IgnorePointer` by the caller so it never steals touch or focus.
class _FavoriteToast extends StatelessWidget {
  const _FavoriteToast({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return LiquidGlassSurface(
      borderRadius: const BorderRadius.all(Radius.circular(24)),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.favorite_border_rounded, size: 18, color: tokens.accent),
          const SizedBox(width: 10),
          Text(
            label,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: tokens.labelPrimary,
            ),
          ),
        ],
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
            HomeProxyImage(rawUrl: rawUrl, cacheWidth: 320, opacity: 0.55),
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

/// Permanent synopsis under the hero: never hidden by the inline preview.
class _SynopsisOverlay extends StatelessWidget {
  const _SynopsisOverlay({required this.card, required this.tokens});

  final SeriesCardDto? card;
  final RedfruitTokens tokens;

  @override
  Widget build(BuildContext context) {
    final text = card?.synopsis ?? '';
    // Fixed row height (3 lines of 18 px text at height 1.4, plus 10 + 24 px
    // padding) so the hero stage never resizes between dramas on short screens.
    // 3 × 18 × 1.4 = 75.6 → 76 keeps every line inside the box.
    return SizedBox(
      height: 76 + 34,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(40, 10, 40, 24),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            text,
            key: const ValueKey<String>('home-synopsis'),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: RedfruitTokens.tvBodyLarge,
              fontWeight: FontWeight.w400,
              height: 1.4,
              color: tokens.labelSecondary,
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
                  fontSize: RedfruitTokens.tvBodySmall,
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
                  fontSize: RedfruitTokens.tvLabelLarge,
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
