// SPDX-License-Identifier: GPL-3.0-only
// Phone Home: a full-bleed vertical reels feed over the shared preview player.
//
// Ownership rule: the Home preview may only make noise while Home is both the
// selected shell branch AND the top route, so a pushed detail/player (and the
// iOS app switcher) always silence it.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/bridge.dart';
import '../../../core/haptics.dart';
import '../../../core/player/player_controller.dart';
import '../../../core/player/player_factory.dart';
import '../../../design/liquid_glass.dart';
import '../../../design/mobile/mobile_bottom_sheet.dart';
import '../../../design/theme_tokens.dart';
import '../../../di.dart';
import '../../../l10n/app_localizations.dart';
import '../../home/home_controller.dart';
import '../../home/home_hero_card.dart';
import '../mobile_app_shell.dart';
import '../mobile_favorites_provider.dart';

/// The Home branch of the phone shell: one drama per vertical page.
class MobileHomeScreen extends ConsumerStatefulWidget {
  const MobileHomeScreen({super.key});

  @override
  ConsumerState<MobileHomeScreen> createState() => _MobileHomeScreenState();
}

class _MobileHomeScreenState extends ConsumerState<MobileHomeScreen>
    with WidgetsBindingObserver {
  late final HomeController _controller = ref.read(
    homeControllerProvider.notifier,
  );
  final PageController _pageController = PageController();

  AppLifecycleState _lifecycle = AppLifecycleState.resumed;
  bool _attached = false;
  int? _pageIndex;
  bool _muted = false;
  bool _synopsisExpanded = false;
  bool _showSwipeHint = true;
  bool _favoritePop = false;
  Timer? _popTimer;

  /// The root GoRouter, watched so a pushed cover route is noticed even though
  /// Home's nearest `ModalRoute` is the always-current IndexedStack branch.
  GoRouter? _router;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Re-runs whenever the shell branch changes; the router listener below
    // covers pushed cover routes (which never change this branch's ModalRoute).
    final router = GoRouter.maybeOf(context);
    if (!identical(router, _router)) {
      _router?.routerDelegate.removeListener(_onRouteChanged);
      _router = router;
      router?.routerDelegate.addListener(_onRouteChanged);
    }
    _syncVisibility();
  }

  void _onRouteChanged() {
    if (!mounted) return;
    _syncVisibility();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle = state;
    _syncVisibility();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _router?.routerDelegate.removeListener(_onRouteChanged);
    _router = null;
    _popTimer?.cancel();
    _popTimer = null;
    _pageController.dispose();
    if (_attached) {
      _attached = false;
      _controller.detach();
    }
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Visibility / audio ownership
  // ---------------------------------------------------------------------------

  /// `false` while a detail/player/account/settings page sits above the shell.
  ///
  /// `ModalRoute.of(context).isCurrent` cannot see this: Home's nearest route is
  /// the per-branch IndexedStack route, which stays current while a root-level
  /// cover route is pushed. The root router's current location is the truth.
  bool get _isTopRoute {
    final router = _router;
    if (router == null) return true;
    final matches = router.routerDelegate.currentConfiguration.matches;
    if (matches.isEmpty) return true;
    final path = matches.last.matchedLocation;
    return !(path.startsWith('/detail') ||
        path.startsWith('/player') ||
        path == '/account' ||
        path == '/settings');
  }

  void _syncVisibility() {
    if (!mounted) return;
    final visible =
        MobileActiveBranchScope.isHomeActive(context) &&
        _isTopRoute &&
        _lifecycle == AppLifecycleState.resumed;
    if (visible == _attached) return;
    _attached = visible;
    if (visible) {
      // The fullscreen player may have toggled mute; keep the rail honest.
      final caps = _capabilities();
      if (caps != null && caps.muted != _muted) {
        setState(() => _muted = caps.muted);
      }
      _controller.attach();
      _holdAutoPipOff();
    } else {
      // `detach()` pauses the preview, cancels the timers and releases the
      // stream proxy before it writes the last checkpoint.
      _controller.detach();
    }
  }

  /// Home never wants PiP: swiping the app to the background from the reels must
  /// not leave a floating window behind.
  void _holdAutoPipOff() {
    final caps = _capabilities();
    if (caps != null) unawaited(caps.setAutoPip(false));
  }

  /// The active backend, when it supports the iOS media capabilities.
  MobileMediaCapabilities? _capabilities() {
    final player = ref.read(playerControllerProvider);
    return player is MobileMediaCapabilities
        ? player as MobileMediaCapabilities
        : null;
  }

  // ---------------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------------

  void _onPageChanged(int index) {
    _pageIndex = index;
    AppHaptics.medium();
    _controller.selectIndex(index);
    if (_showSwipeHint) setState(() => _showSwipeHint = false);
  }

  void _onStateChanged(HomeState next) {
    if (next.status != HomeFeedStatus.ready) return;
    if (_pageIndex == next.index) return;
    _pageIndex = next.index;
    // Only reachable on an external index change (a feed refresh reset it to 0).
    if (!_pageController.hasClients) return;
    if (_pageController.page?.round() == next.index) return;
    _pageController.jumpToPage(next.index);
  }

  Future<void> _openPlayer(
    SeriesCardDto card, {
    String? episodeId,
    int? startMs,
  }) async {
    final target = episodeId ?? card.firstEpisodeId;
    if (target == null || target.isEmpty) {
      _openDetails(card);
      return;
    }
    await _controller.flushProgress();
    if (!mounted) return;
    final query = startMs == null ? '' : '?startMs=$startMs';
    context.push('/player/${card.id}/$target$query');
  }

  Future<void> _openPrimary() async {
    final state = ref.read(homeControllerProvider);
    final card = state.current;
    if (card == null) return;
    final resume = state.resume;
    if (resume != null) {
      await _openPlayer(
        card,
        episodeId: resume.episodeId,
        startMs: resume.positionMs,
      );
      return;
    }
    await _openPlayer(card);
  }

  void _openDetails(SeriesCardDto card) {
    context.push('/detail/${card.id}');
  }

  void _toggleFavorite(SeriesCardDto card) {
    AppHaptics.light();
    if (!MediaQuery.disableAnimationsOf(context)) {
      _popTimer?.cancel();
      setState(() => _favoritePop = true);
      _popTimer = Timer(const Duration(milliseconds: 160), () {
        if (mounted) setState(() => _favoritePop = false);
      });
    }
    unawaited(ref.read(mobileFavoritesProvider.notifier).toggle(card));
  }

  void _toggleMute() {
    final next = !_muted;
    setState(() => _muted = next);
    final caps = _capabilities();
    if (caps != null) unawaited(caps.setMuted(next));
  }

  void _toggleSynopsis() {
    setState(() => _synopsisExpanded = !_synopsisExpanded);
  }

  Future<void> _openEpisodes(SeriesCardDto card) {
    final l10n = AppLocalizations.of(context);
    return showMobileSheet<void>(
      context: context,
      title: l10n.actionEpisodes,
      initialSize: 0.52,
      builder: (BuildContext sheetContext, ScrollController controller) =>
          _EpisodesSheetBody(
            seriesId: card.id,
            controller: controller,
            onSelect: (String episodeId) {
              Navigator.of(sheetContext).pop();
              unawaited(_openPlayer(card, episodeId: episodeId));
            },
          ),
    );
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    ref.listen<HomeState>(homeControllerProvider, (previous, next) {
      _onStateChanged(next);
    });
    final state = ref.watch(homeControllerProvider);
    final player = ref.watch(playerControllerProvider);
    final favorites = ref.watch(mobileFavoritesProvider);
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: _body(state, player, favorites, tokens, l10n),
    );
  }

  Widget _body(
    HomeState state,
    PlayerController player,
    Set<String> favorites,
    RedfruitTokens tokens,
    AppLocalizations l10n,
  ) {
    if (state.items.isEmpty) {
      if (state.status == HomeFeedStatus.error) {
        return _HomeError(
          retryLabel: l10n.errorRetry,
          message: l10n.errorTitle,
          onRetry: () => unawaited(_controller.retryFeed()),
        );
      }
      return const _HomeSkeleton();
    }

    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        RefreshIndicator(
          color: tokens.accent,
          backgroundColor: tokens.bgElevated,
          onRefresh: () => _controller.refreshFeed(),
          // Pull-to-refresh belongs to the first reel only; deeper pages must
          // keep their vertical drag for paging.
          notificationPredicate: (notification) =>
              state.index == 0 && notification.depth == 0,
          child: PageView.builder(
            key: const ValueKey<String>('mobile-home-reels'),
            controller: _pageController,
            scrollDirection: Axis.vertical,
            itemCount: state.items.length,
            onPageChanged: _onPageChanged,
            itemBuilder: (BuildContext context, int index) {
              final page = state.items[index];
              final active = index == state.index;
              return _ReelPage(
                card: page,
                active: active,
                state: state,
                player: player,
                favorited: favorites.contains(page.id),
                muted: _muted,
                synopsisExpanded: _synopsisExpanded,
                favoritePop: _favoritePop,
                disableAnimations: disableAnimations,
                bottomInset: bottomInset,
                tokens: tokens,
                l10n: l10n,
                onTap: () => unawaited(_controller.togglePreviewPlayPause()),
                onToggleSynopsis: _toggleSynopsis,
                onWatch: () => unawaited(_openPrimary()),
                onFavorite: () => _toggleFavorite(page),
                onEpisodes: () => unawaited(_openEpisodes(page)),
                onDetails: () => _openDetails(page),
                onMute: _toggleMute,
              );
            },
          ),
        ),
        if (_showSwipeHint && state.items.length > 1) _SwipeHint(l10n: l10n),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// One reel
// -----------------------------------------------------------------------------

class _ReelPage extends StatelessWidget {
  const _ReelPage({
    required this.card,
    required this.active,
    required this.state,
    required this.player,
    required this.favorited,
    required this.muted,
    required this.synopsisExpanded,
    required this.favoritePop,
    required this.disableAnimations,
    required this.bottomInset,
    required this.tokens,
    required this.l10n,
    required this.onTap,
    required this.onToggleSynopsis,
    required this.onWatch,
    required this.onFavorite,
    required this.onEpisodes,
    required this.onDetails,
    required this.onMute,
  });

  final SeriesCardDto card;
  final bool active;
  final HomeState state;
  final PlayerController player;
  final bool favorited;
  final bool muted;
  final bool synopsisExpanded;
  final bool favoritePop;
  final bool disableAnimations;
  final double bottomInset;
  final RedfruitTokens tokens;
  final AppLocalizations l10n;
  final VoidCallback onTap;
  final VoidCallback onToggleSynopsis;
  final VoidCallback onWatch;
  final VoidCallback onFavorite;
  final VoidCallback onEpisodes;
  final VoidCallback onDetails;
  final VoidCallback onMute;

  static const Color _favoriteRed = Color(0xFFFF375F);

  bool get _videoVisible =>
      state.playerState == PlayerLifecycle.playing ||
      state.playerState == PlayerLifecycle.paused;

  bool get _paused =>
      active &&
      state.previewOpened &&
      state.playerState == PlayerLifecycle.paused;

  @override
  Widget build(BuildContext context) {
    final resume = active ? state.resume : null;
    final resumeLabel = resume == null
        ? l10n.homePlayEp1
        : l10n.actionContinueEp(resume.episodeIndex);

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // Poster and video share one tap surface so a tap anywhere on the frame
        // toggles the preview instead of fighting the page gesture.
        Semantics(
          button: true,
          label: state.playerState == PlayerLifecycle.playing
              ? l10n.playerPause
              : l10n.playerPlay,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                ColoredBox(
                  color: const Color(0xFF0B0C0F),
                  child: HomeProxyImage(
                    rawUrl: card.coverUrl,
                    fit: BoxFit.cover,
                  ),
                ),
                if (active && state.previewOpened)
                  AnimatedOpacity(
                    // Fading the surface in over the poster is what removes the
                    // black flash between the still and the first video frame.
                    opacity: _videoVisible ? 1 : 0,
                    duration: disableAnimations
                        ? Duration.zero
                        : const Duration(milliseconds: 220),
                    child: player.buildVideoSurface(context),
                  ),
                const _ReelScrims(),
              ],
            ),
          ),
        ),
        if (_paused)
          Center(
            child: IgnorePointer(
              child: Container(
                key: const ValueKey<String>('mobile-home-paused-badge'),
                width: 72,
                height: 72,
                decoration: const BoxDecoration(
                  color: Color(0x66000000),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.play_arrow_rounded,
                  size: 44,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        Positioned(
          left: 16,
          right: 84,
          bottom: bottomInset + 84,
          child: _metadata(resume, resumeLabel),
        ),
        Positioned(right: 12, bottom: bottomInset + 88, child: _actionRail()),
      ],
    );
  }

  Widget _metadata(HomeResumePoint? resume, String resumeLabel) {
    final synopsis = card.synopsis ?? '';
    final pills = <Widget>[
      _MetaPill(text: l10n.detailTotalEpisodes(card.episodeCount)),
      for (final tag in card.tags.take(2)) _MetaPill(text: tag),
      if (resume != null)
        _MetaPill(
          text: l10n.actionContinueEp(resume.episodeIndex),
          highlighted: true,
          color: tokens.accent,
        ),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          card.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            height: 1.2,
            color: Colors.white,
          ),
        ),
        if (pills.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: pills),
        ],
        if (synopsis.isNotEmpty) ...<Widget>[
          const SizedBox(height: 10),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onToggleSynopsis,
            // Two lines of 13 pt text are 36 pt tall; pad the hit region to the
            // 44 pt HIG minimum without moving the glyphs.
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  synopsis,
                  key: const ValueKey<String>('mobile-home-synopsis'),
                  maxLines: synopsisExpanded ? 6 : 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    color: Color(0xE6FFFFFF),
                  ),
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        _WatchCta(label: resumeLabel, tokens: tokens, onTap: onWatch),
      ],
    );
  }

  Widget _actionRail() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _RailButton(
          key: const ValueKey<String>('mobile-home-favorite'),
          icon: favorited
              ? Icons.favorite_rounded
              : Icons.favorite_border_rounded,
          iconColor: favorited ? _favoriteRed : Colors.white,
          label: favorited ? l10n.homeUnfavorite : l10n.actionFavorite,
          scale: favoritePop && !disableAnimations ? 1.18 : 1.0,
          disableAnimations: disableAnimations,
          onTap: onFavorite,
        ),
        const SizedBox(height: 14),
        _RailButton(
          key: const ValueKey<String>('mobile-home-episodes'),
          icon: Icons.format_list_bulleted_rounded,
          label: l10n.actionEpisodes,
          disableAnimations: disableAnimations,
          onTap: onEpisodes,
        ),
        const SizedBox(height: 14),
        _RailButton(
          key: const ValueKey<String>('mobile-home-details'),
          icon: Icons.info_outline_rounded,
          label: l10n.mobileDetails,
          disableAnimations: disableAnimations,
          onTap: onDetails,
        ),
        const SizedBox(height: 14),
        _RailButton(
          key: const ValueKey<String>('mobile-home-mute'),
          icon: muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
          label: muted ? l10n.mobileUnmute : l10n.mobileMute,
          disableAnimations: disableAnimations,
          onTap: onMute,
        ),
      ],
    );
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({required this.text, this.highlighted = false, this.color});

  final String text;
  final bool highlighted;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: highlighted
            ? (color ?? Colors.white).withValues(alpha: 0.22)
            : const Color(0x33FFFFFF),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          color: Colors.white,
        ),
      ),
    );
  }
}

class _WatchCta extends StatelessWidget {
  const _WatchCta({
    required this.label,
    required this.tokens,
    required this.onTap,
  });

  final String label;
  final RedfruitTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: Material(
        color: tokens.accent,
        borderRadius: BorderRadius.circular(22),
        child: InkWell(
          key: const ValueKey<String>('mobile-home-watch-cta'),
          borderRadius: BorderRadius.circular(22),
          onTap: () {
            AppHaptics.selection();
            onTap();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.play_arrow_rounded,
                  size: 20,
                  color: tokens.accentOnFill,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: tokens.accentOnFill,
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

class _RailButton extends StatelessWidget {
  const _RailButton({
    super.key,
    required this.icon,
    required this.label,
    required this.disableAnimations,
    required this.onTap,
    this.iconColor = Colors.white,
    this.scale = 1.0,
  });

  final IconData icon;
  final String label;
  final bool disableAnimations;
  final VoidCallback onTap;
  final Color iconColor;
  final double scale;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            AnimatedScale(
              scale: scale,
              duration: disableAnimations
                  ? Duration.zero
                  : const Duration(milliseconds: 140),
              curve: Curves.easeOutBack,
              child: LiquidGlassSurface(
                variant: GlassVariant.clear,
                borderRadius: BorderRadius.circular(24),
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: Icon(icon, size: 22, color: iconColor),
                ),
              ),
            ),
            const SizedBox(height: 4),
            SizedBox(
              width: 56,
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: Colors.white,
                  shadows: <Shadow>[
                    Shadow(color: Color(0x99000000), blurRadius: 4),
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

/// Top and bottom scrims keep white labels legible over bright frames.
class _ReelScrims extends StatelessWidget {
  const _ReelScrims();

  @override
  Widget build(BuildContext context) {
    return const IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              Color(0x99000000),
              Color(0x00000000),
              Color(0x00000000),
              Color(0xE6000000),
            ],
            stops: <double>[0.0, 0.22, 0.48, 1.0],
          ),
        ),
      ),
    );
  }
}

/// First-run hint shown once per screen: the feed is vertical.
class _SwipeHint extends StatelessWidget {
  const _SwipeHint({required this.l10n});

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return IgnorePointer(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          // Sits just above the floating glass tab bar (62 pt + 8 pt band).
          padding: EdgeInsets.only(bottom: bottomInset + 78),
          child: Text(
            l10n.mobileSwipeNextHint,
            key: const ValueKey<String>('mobile-home-swipe-hint'),
            style: const TextStyle(fontSize: 11, color: Color(0x80FFFFFF)),
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Loading / error
// -----------------------------------------------------------------------------

/// Dark skeleton matching the reel geometry while page 1 resolves.
class _HomeSkeleton extends StatefulWidget {
  const _HomeSkeleton();

  @override
  State<_HomeSkeleton> createState() => _HomeSkeletonState();
}

class _HomeSkeletonState extends State<_HomeSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    // One sweep, never `repeat()`: a looping animation would keep widget tests
    // from ever settling.
    _controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduce Motion: land on the final sweep frame instead of shimmering.
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return ColoredBox(
      color: const Color(0xFF0B0C0F),
      child: AnimatedBuilder(
        animation: _controller,
        builder: (BuildContext context, Widget? child) {
          final t = Curves.easeInOut.transform(_controller.value);
          return Stack(
            fit: StackFit.expand,
            children: <Widget>[
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[
                      const Color(0xFF15171C),
                      Color.lerp(
                        const Color(0xFF1D2027),
                        const Color(0xFF2A2E37),
                        t,
                      )!,
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 16,
                right: 84,
                bottom: bottomInset + 84,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _skeletonBar(width: 210, height: 20, t: t),
                    const SizedBox(height: 12),
                    _skeletonBar(width: 130, height: 12, t: t),
                    const SizedBox(height: 12),
                    _skeletonBar(width: double.infinity, height: 12, t: t),
                    const SizedBox(height: 6),
                    _skeletonBar(width: 180, height: 12, t: t),
                    const SizedBox(height: 16),
                    _skeletonBar(width: 128, height: 44, radius: 22, t: t),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _skeletonBar({
    required double width,
    required double height,
    required double t,
    double radius = 6,
  }) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: Color.lerp(const Color(0xFF23262D), const Color(0xFF31353E), t),
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

/// First-page failure: one prominent 44 pt retry control.
class _HomeError extends StatelessWidget {
  const _HomeError({
    required this.message,
    required this.retryLabel,
    required this.onRetry,
  });

  final String message;
  final String retryLabel;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return ColoredBox(
      color: tokens.bgBase,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.cloud_off_rounded,
                size: 40,
                color: tokens.labelTertiary,
              ),
              const SizedBox(height: 12),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: tokens.labelPrimary,
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 44,
                child: Material(
                  color: tokens.accent,
                  borderRadius: BorderRadius.circular(22),
                  child: InkWell(
                    key: const ValueKey<String>('mobile-home-retry'),
                    borderRadius: BorderRadius.circular(22),
                    onTap: onRetry,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Center(
                        child: Text(
                          retryLabel,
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
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Episodes sheet
// -----------------------------------------------------------------------------

/// Fetches the episode list only when the sheet actually opens.
class _EpisodesSheetBody extends ConsumerStatefulWidget {
  const _EpisodesSheetBody({
    required this.seriesId,
    required this.controller,
    required this.onSelect,
  });

  final String seriesId;
  final ScrollController controller;
  final ValueChanged<String> onSelect;

  @override
  ConsumerState<_EpisodesSheetBody> createState() => _EpisodesSheetBodyState();
}

class _EpisodesSheetBodyState extends ConsumerState<_EpisodesSheetBody> {
  late Future<SeriesDetailDto> _future = _load();

  Future<SeriesDetailDto> _load() =>
      ref.read(bridgeProvider).seriesDetail(seriesId: widget.seriesId);

  void _retry() {
    setState(() {
      _future = _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    return FutureBuilder<SeriesDetailDto>(
      future: _future,
      builder: (BuildContext context, AsyncSnapshot<SeriesDetailDto> snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(
            key: ValueKey<String>('mobile-home-episodes-loading'),
            child: SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 2.4),
            ),
          );
        }
        final detail = snapshot.data;
        if (detail == null || snapshot.hasError) {
          return Center(
            key: const ValueKey<String>('mobile-home-episodes-error'),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  l10n.errorTitle,
                  style: TextStyle(fontSize: 15, color: tokens.labelPrimary),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 44,
                  child: TextButton(
                    onPressed: _retry,
                    child: Text(l10n.errorRetry),
                  ),
                ),
              ],
            ),
          );
        }
        final episodes = detail.episodes;
        if (episodes.isEmpty) {
          return Center(
            child: Text(
              l10n.detailTotalEpisodes(0),
              style: TextStyle(fontSize: 14, color: tokens.labelSecondary),
            ),
          );
        }
        return ListView.separated(
          controller: widget.controller,
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          itemCount: episodes.length,
          separatorBuilder: (BuildContext context, int index) =>
              Divider(height: 1, color: tokens.separator),
          itemBuilder: (BuildContext context, int index) {
            final episode = episodes[index];
            return ListTile(
              key: ValueKey<String>('mobile-home-episode-${episode.id}'),
              minVerticalPadding: 12,
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              title: Text(
                episode.title.isEmpty
                    ? l10n.actionContinueEp(episode.number)
                    : episode.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 15, color: tokens.labelPrimary),
              ),
              subtitle: episode.durationMs == null
                  ? null
                  : Text(
                      _formatDuration(episode.durationMs!),
                      style: TextStyle(
                        fontSize: 12,
                        color: tokens.labelSecondary,
                      ),
                    ),
              trailing: Icon(
                Icons.play_circle_outline_rounded,
                color: tokens.labelSecondary,
              ),
              onTap: () => widget.onSelect(episode.id),
            );
          },
        );
      },
    );
  }

  static String _formatDuration(int milliseconds) {
    final total = Duration(milliseconds: milliseconds);
    final minutes = total.inMinutes;
    final seconds = total.inSeconds.remainder(60);
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}
