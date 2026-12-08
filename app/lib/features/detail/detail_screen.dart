// SPDX-License-Identifier: GPL-3.0-only
// Series detail screen: hero, grouped episodes, related and producer drawers.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/bridge.dart';
import '../../core/cover_image_cache.dart';
import '../../core/favorite_revision.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/focus/tv_focus_scope.dart';
import '../../core/session.dart';
import '../../design/liquid_glass.dart';
import '../../design/theme_tokens.dart';
import '../../di.dart';
import '../../l10n/app_localizations.dart';
import 'detail_controller.dart';
import 'detail_rails.dart';
import 'episode_grid.dart';
import 'producer_drawer.dart';
import 'producer_works_controller.dart';
import 'related_drawer.dart';

/// One right-edge drawer; only one can be open at a time.
enum _DetailDrawer { related, producer }

/// Series detail: hero metadata, resume CTA, grouped episodes and glass drawers.
class DetailScreen extends ConsumerStatefulWidget {
  const DetailScreen({super.key, required this.seriesId});

  final String seriesId;

  @override
  ConsumerState<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends ConsumerState<DetailScreen> {
  final FocusNode _titleNode = FocusNode(debugLabel: 'detail-title');
  final FocusNode _favoriteNode = FocusNode(debugLabel: 'detail-favorite');
  final FocusNode _reserveNode = FocusNode(debugLabel: 'detail-reserve');
  final FocusNode _relatedNode = FocusNode(debugLabel: 'detail-related');
  final FocusNode _producerNode = FocusNode(debugLabel: 'detail-producer');
  final FocusScopeNode _drawerScopeNode = FocusScopeNode(
    debugLabel: 'detail-drawer-scope',
  );

  /// One node per tag pill, grown lazily because tags arrive with the detail.
  final List<FocusNode> _tagNodes = <FocusNode>[];

  _DetailDrawer? _drawer;
  bool _titleFocused = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(detailControllerProvider(widget.seriesId).notifier).load();
    });
  }

  @override
  void dispose() {
    _titleNode.dispose();
    _favoriteNode.dispose();
    _reserveNode.dispose();
    _relatedNode.dispose();
    _producerNode.dispose();
    _drawerScopeNode.dispose();
    for (final FocusNode node in _tagNodes) {
      node.dispose();
    }
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Behaviour
  // ---------------------------------------------------------------------------

  void _reload() {
    ref.read(detailControllerProvider(widget.seriesId).notifier).reload();
  }

  void _toggleFavorite() {
    ref
        .read(detailControllerProvider(widget.seriesId).notifier)
        .toggleFavorite();
  }

  Future<void> _reserve() async {
    if (!ref.read(sessionProvider).signedIn) {
      context.go('/account');
      return;
    }
    await ref.read(detailControllerProvider(widget.seriesId).notifier).reserve();
  }

  void _openDrawer(_DetailDrawer drawer) {
    setState(() => _drawer = drawer);
    // Fallback entry point: the drawer's own autofocus (applied in the
    // microtask after post-frame callbacks) normally lands on the close pill,
    // so this request cannot steal it. It only matters when the drawer renders
    // an empty box (no focusable child), where focus would otherwise stay on
    // the now-excluded background.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _drawer == null) return;
      if (!_drawerScopeNode.hasFocus) {
        _drawerScopeNode.requestFocus();
      }
    });
  }

  void _closeDrawer() {
    final closed = _drawer;
    if (closed == null) return;
    setState(() => _drawer = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      switch (closed) {
        case _DetailDrawer.related:
          _relatedNode.requestFocus();
        case _DetailDrawer.producer:
          _producerNode.requestFocus();
      }
    });
  }

  void _playPrimary(DetailSnapshot state, SeriesDetailDto detail) {
    final resume = state.resume;
    if (resume != null) {
      context.push(
        '/player/${widget.seriesId}/${resume.episodeId}'
        '?startMs=${resume.positionMs}',
      );
      return;
    }
    if (detail.episodes.isEmpty) return;
    context.push('/player/${widget.seriesId}/${detail.episodes.first.id}');
  }

  Future<void> _showFullTitle() async {
    final detail = ref.read(detailControllerProvider(widget.seriesId)).detail;
    if (detail == null) return;
    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => _FullTitleDialog(title: detail.title),
    );
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _titleNode.requestFocus();
    });
  }

  KeyEventResult _onRouteKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_drawer != null &&
        remoteActionFor(event.logicalKey) == RemoteAction.back) {
      _closeDrawer();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Keeps D-pad focus from escaping the right-edge drawer: when traversal in
  /// a direction finds no node inside the drawer, the press is swallowed, and
  /// BACK closes the drawer (restoring the pill that opened it).
  KeyEventResult _onDrawerScopeKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final action = remoteActionFor(event.logicalKey);
    if (action == RemoteAction.back) {
      _closeDrawer();
      return KeyEventResult.handled;
    }
    final TraversalDirection? direction = switch (action) {
      RemoteAction.left => TraversalDirection.left,
      RemoteAction.right => TraversalDirection.right,
      RemoteAction.up => TraversalDirection.up,
      RemoteAction.down => TraversalDirection.down,
      _ => null,
    };
    if (direction == null) return KeyEventResult.ignored;
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null || !focus.ancestors.contains(node)) {
      return KeyEventResult.ignored;
    }
    // `focusInDirection` already moved focus on success, so the event must be
    // consumed either way: returning `ignored` here would bubble up to the
    // MaterialApp shortcuts and traverse a SECOND time (one press, two moves),
    // and a `false` return (no in-drawer neighbour) must be swallowed so focus
    // never escapes the drawer to the detail body behind it.
    focus.focusInDirection(direction);
    return KeyEventResult.handled;
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(detailControllerProvider(widget.seriesId));
    // A favourite toggled in the player HUD (or anywhere else) refreshes the
    // pill without reloading the whole screen.
    ref.listen<int>(
      favoriteRevisionProvider,
      (int? previous, int next) =>
          ref.read(detailControllerProvider(widget.seriesId).notifier)
              .refreshFavorite(),
    );
    final tokens = RedfruitTokens.of(context);

    return PopScope(
      canPop: _drawer == null,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        if (_drawer != null) _closeDrawer();
      },
      child: Scaffold(
        backgroundColor: tokens.bgBase,
        body: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _onRouteKey,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              // The synopsis is static, so the hero has exactly one height.
              final heroHeight = math.max(340.0, constraints.maxHeight * 0.44);
              return Stack(
                children: <Widget>[
                  Positioned.fill(
                    child: ExcludeFocus(
                      excluding: _drawer != null,
                      child: _buildBody(state, heroHeight),
                    ),
                  ),
                  if (_drawer != null)
                    Positioned.fill(
                      child: _buildDrawerLayer(constraints, state),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildBody(DetailSnapshot state, double heroHeight) {
    if (state.detail == null) {
      if (state.loading) return const _DetailSkeleton();
      return _DetailError(onRetry: _reload);
    }
    final detail = state.detail!;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            height: heroHeight,
            child: _buildHero(state, detail),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 2, 24, 8),
            child: EpisodeGrid(
              seriesId: widget.seriesId,
              episodes: detail.episodes,
              resumeEpisodeId: state.resume?.episodeId,
              resumeEpisodeNumber: state.resume?.episodeNumber,
              resumePositionMs: state.resume?.positionMs ?? 0,
              showJumpToEpisode: true,
            ),
          ),
          _buildRelatedSection(state),
          if (detail.producer != null)
            _ProducerRailSection(
              producer: detail.producer!,
              onViewAll: () => _openDrawer(_DetailDrawer.producer),
            ),
        ],
      ),
    );
  }

  /// Related works as a poster rail; the paginated drawer stays the full list.
  Widget _buildRelatedSection(DetailSnapshot state) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);
    final works = state.relatedWorks;
    if (works.isEmpty && !state.relatedFailed) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                l10n.actionRelatedWorks,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: tokens.labelPrimary,
                ),
              ),
              const SizedBox(width: 10),
              DetailMetaPill(label: l10n.actionRelatedCount(state.relatedCount)),
              const Spacer(),
              DetailPill(
                key: const ValueKey<String>('detail-related-view-all'),
                label: l10n.discoverAll,
                icon: Icons.view_list_rounded,
                compact: true,
                onActivate: () => _openDrawer(_DetailDrawer.related),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (state.relatedFailed)
            DetailPill(
              key: const ValueKey<String>('detail-related-retry'),
              label: l10n.errorRetry,
              icon: Icons.refresh_rounded,
              compact: true,
              onActivate: _reload,
            ),
          if (works.isNotEmpty)
            DetailPosterRail(
              keyPrefix: 'detail-related',
              items: <DetailRailItem>[
                for (final RelatedWorkDto work in works)
                  DetailRailItem(
                    id: work.series.id,
                    title: work.series.title,
                    coverUrl: work.series.coverUrl,
                    badge: _relatedBadge(l10n, work),
                    onSelect: () => context.push('/detail/${work.series.id}'),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  String? _relatedBadge(AppLocalizations l10n, RelatedWorkDto work) {
    if (work.upcoming) return l10n.detailUpcoming;
    final season = work.seasonNumber;
    return season == null ? null : l10n.detailSeasonNumber(season);
  }

  Widget _buildHero(DetailSnapshot state, SeriesDetailDto detail) {
    final tokens = RedfruitTokens.of(context);

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        _HeroBackdrop(coverUrl: detail.coverUrl),
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 14, 32, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _HeroPoster(coverUrl: detail.coverUrl),
              const SizedBox(width: 28),
              Expanded(
                child: SingleChildScrollView(
                  physics: const NeverScrollableScrollPhysics(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _buildTitle(detail, tokens),
                      const SizedBox(height: 8),
                      _buildMetaPills(detail, tokens),
                      const SizedBox(height: 10),
                      _buildSynopsis(detail, tokens),
                      const SizedBox(height: 12),
                      _buildActions(state, detail),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTitle(SeriesDetailDto detail, RedfruitTokens tokens) {
    final l10n = AppLocalizations.of(context);
    return Focus(
      key: const ValueKey<String>('detail-title'),
      focusNode: _titleNode,
      onKeyEvent: (FocusNode node, KeyEvent event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (remoteActionFor(event.logicalKey) == RemoteAction.menu) {
          _showFullTitle();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      onFocusChange: (bool focused) {
        setState(() => _titleFocused = focused);
        if (focused) ensureFocusVisible(context, alignment: 0.2);
      },
      child: GestureDetector(
        onTap: _showFullTitle,
        onLongPress: _showFullTitle,
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: _titleFocused ? tokens.bgGrouped : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _titleFocused ? tokens.focusRim : Colors.transparent,
              width: 2,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Flexible(
                child: Text(
                  detail.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w600,
                    height: 1.2,
                    color: tokens.labelPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Semantics(
                label: l10n.actionViewFullTitle,
                child: Icon(
                  Icons.open_in_full_rounded,
                  size: 16,
                  color: _titleFocused ? tokens.labelPrimary : tokens.labelTertiary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMetaPills(SeriesDetailDto detail, RedfruitTokens tokens) {
    final l10n = AppLocalizations.of(context);
    final producer = detail.producer;
    return FocusTraversalGroup(
      policy: WidgetOrderTraversalPolicy(),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          DetailMetaPill(label: detail.statusLabel),
          DetailMetaPill(label: l10n.detailTotalEpisodes(detail.totalEpisodes)),
          for (int i = 0; i < detail.tags.length; i++)
            DetailPill(
              key: ValueKey<String>('detail-tag-$i'),
              label: detail.tags[i],
              compact: true,
              focusNode: _tagNode(i),
              onActivate: () {
                final tag = Uri.encodeComponent(detail.tags[i]);
                // `go` keeps the tab bar on Discover and Back inside the shell.
                context.go('/discover?tag=$tag');
              },
            ),
          if (producer != null)
            DetailPill(
              key: const ValueKey<String>('detail-producer'),
              label: l10n.detailProducer(producer.name),
              icon: Icons.apartment_outlined,
              compact: true,
              focusNode: _producerNode,
              onActivate: () => _openDrawer(_DetailDrawer.producer),
            ),
        ],
      ),
    );
  }

  /// Grows one FocusNode per tag pill; disposed with the screen.
  FocusNode _tagNode(int index) {
    while (_tagNodes.length <= index) {
      _tagNodes.add(
        FocusNode(debugLabel: 'detail-tag-${_tagNodes.length}'),
      );
    }
    return _tagNodes[index];
  }

  Widget _buildSynopsis(SeriesDetailDto detail, RedfruitTokens tokens) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          l10n.detailSynopsis,
          style: TextStyle(
            fontSize: RedfruitTokens.tvLabelMedium,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.6,
            color: tokens.labelTertiary,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          detail.description,
          key: const ValueKey<String>('detail-synopsis'),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: RedfruitTokens.tvBodyLarge,
            height: 1.3,
            color: tokens.labelSecondary,
          ),
        ),
      ],
    );
  }

  Widget _buildActions(DetailSnapshot state, SeriesDetailDto detail) {
    final l10n = AppLocalizations.of(context);
    final signedIn = ref.watch(sessionProvider).signedIn;
    final resume = state.resume;
    final canPlay = detail.episodes.isNotEmpty || resume != null;
    final reserveLabel = state.reserved
        ? l10n.detailReserved
        : (signedIn ? l10n.detailReserve : l10n.detailSignInToReserve);

    return Wrap(
      spacing: 10,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        if (canPlay)
          DetailPill(
            key: const ValueKey<String>('detail-primary'),
            label: resume == null
                ? l10n.homePlayEp1
                : l10n.actionContinueEp(resume.episodeNumber),
            icon: Icons.play_arrow_rounded,
            accent: true,
            autofocus: true,
            onActivate: () => _playPrimary(state, detail),
          ),
        DetailPill(
          key: const ValueKey<String>('detail-favorite'),
          label: state.favorite ? l10n.homeUnfavorite : l10n.actionFavorite,
          icon: state.favorite ? Icons.favorite : Icons.favorite_border,
          focusNode: _favoriteNode,
          onActivate: _toggleFavorite,
        ),
        if (detail.upcoming)
          DetailPill(
            key: const ValueKey<String>('detail-reserve'),
            label: reserveLabel,
            icon: Icons.notifications_none_rounded,
            focusNode: _reserveNode,
            onActivate: _reserve,
          ),
        DetailPill(
          key: const ValueKey<String>('detail-related'),
          label: l10n.actionRelatedCount(state.relatedCount),
          icon: Icons.layers_outlined,
          focusNode: _relatedNode,
          onActivate: () => _openDrawer(_DetailDrawer.related),
        ),
      ],
    );
  }

  Widget _buildDrawerLayer(BoxConstraints constraints, DetailSnapshot state) {
    final producer = state.detail?.producer;
    final drawer = _drawer;
    // A platform BACK must always peel the drawer first. `BackButtonListener`
    // handles it before the route pops, so the detail route stays mounted; the
    // enclosing PopScope remains the fallback path.
    return BackButtonListener(
      onBackButtonPressed: () async {
        _closeDrawer();
        return true;
      },
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: GestureDetector(
              onTap: _closeDrawer,
              child: const ColoredBox(color: Color(0x73000000)),
            ),
          ),
          Positioned(
            top: 12,
            right: 12,
            bottom: 12,
            child: FocusScope(
              node: _drawerScopeNode,
              autofocus: true,
              onKeyEvent: _onDrawerScopeKey,
              child: FocusTraversalGroup(
                policy: ReadingOrderTraversalPolicy(),
                child: SizedBox(
                  width: math.min(460.0, constraints.maxWidth - 80),
                  child: switch (drawer) {
                    _DetailDrawer.related => RelatedDrawer(
                        seriesId: widget.seriesId,
                        onClose: _closeDrawer,
                      ),
                    _DetailDrawer.producer => producer == null
                        ? const SizedBox.shrink()
                        : ProducerDrawer(
                            producerId: producer.id,
                            producerName: producer.name,
                            onClose: _closeDrawer,
                          ),
                    null => const SizedBox.shrink(),
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Producer row on the detail page: the live rail plus a "view all" pill that
/// opens the paginated drawer over the same provider.
class _ProducerRailSection extends ConsumerStatefulWidget {
  const _ProducerRailSection({required this.producer, required this.onViewAll});

  final ProducerInfoDto producer;
  final VoidCallback onViewAll;

  @override
  ConsumerState<_ProducerRailSection> createState() =>
      _ProducerRailSectionState();
}

class _ProducerRailSectionState extends ConsumerState<_ProducerRailSection> {
  late final (String, String) _key = (
    widget.producer.id,
    widget.producer.name,
  );

  @override
  void initState() {
    super.initState();
    // Page 1 is fetched once for both this rail and the drawer.
    ref.read(producerWorksProvider(_key).notifier).load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tokens = RedfruitTokens.of(context);
    final state = ref.watch(producerWorksProvider(_key));
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Flexible(
                child: Text(
                  l10n.detailProducer(widget.producer.name),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: tokens.labelPrimary,
                  ),
                ),
              ),
              const Spacer(),
              DetailPill(
                key: const ValueKey<String>('detail-producer-view-all'),
                label: l10n.discoverAll,
                icon: Icons.view_list_rounded,
                compact: true,
                onActivate: widget.onViewAll,
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (state.failed && state.items.isEmpty)
            DetailPill(
              key: const ValueKey<String>('detail-producer-rail-retry'),
              label: l10n.errorRetry,
              icon: Icons.refresh_rounded,
              compact: true,
              onActivate: () =>
                  ref.read(producerWorksProvider(_key).notifier).retry(),
            )
          else if (state.loading && state.items.isEmpty)
            Text(
              l10n.commonLoading,
              style: TextStyle(
                fontSize: RedfruitTokens.tvLabelMedium,
                color: tokens.labelTertiary,
              ),
            )
          else
            DetailPosterRail(
              keyPrefix: 'detail-producer',
              items: <DetailRailItem>[
                for (final SeriesCardDto work in state.items)
                  DetailRailItem(
                    id: work.id,
                    title: work.title,
                    coverUrl: work.coverUrl,
                    badge: work.badge.isNotEmpty
                        ? work.badge
                        : (work.upcoming ? l10n.detailUpcoming : null),
                    onSelect: () => context.push('/detail/${work.id}'),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Scrollable modal with the complete, untruncated title.
class _FullTitleDialog extends StatelessWidget {
  const _FullTitleDialog({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    return Dialog(
      key: const ValueKey<String>('detail-full-title-dialog'),
      backgroundColor: tokens.bgElevated,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 420),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                l10n.detailFullTitle,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  color: tokens.labelPrimary,
                ),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w400,
                      height: 1.35,
                      color: tokens.labelSecondary,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: DetailPill(
                  key: const ValueKey<String>('detail-full-title-close'),
                  label: l10n.commonClose,
                  autofocus: true,
                  onActivate: () => Navigator.of(context).pop(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Full-bleed blurred poster under a theme scrim.
///
/// The blur is applied to the poster image itself — never to the backdrop — so
/// [`LiquidGlassSurface`] stays the only backdrop-blurring surface on screen.
class _HeroBackdrop extends ConsumerStatefulWidget {
  const _HeroBackdrop({required this.coverUrl});

  final String coverUrl;

  @override
  ConsumerState<_HeroBackdrop> createState() => _HeroBackdropState();
}

class _HeroBackdropState extends ConsumerState<_HeroBackdrop> {
  String? _resolvedUrl;

  @override
  void initState() {
    super.initState();
    _syncUrl();
  }

  @override
  void didUpdateWidget(covariant _HeroBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coverUrl != widget.coverUrl) _syncUrl();
  }

  void _syncUrl() {
    final bridge = ref.read(bridgeProvider);
    final cached = CoverImageCache.peek(bridge, widget.coverUrl);
    if (cached != null && cached.isNotEmpty) {
      _resolvedUrl = cached;
      return;
    }
    _resolvedUrl = null;
    unawaited(_resolve(bridge, widget.coverUrl));
  }

  Future<void> _resolve(Bridge bridge, String raw) async {
    try {
      final url = await CoverImageCache.resolve(bridge, raw);
      if (url.isEmpty) return;
      if (!mounted || widget.coverUrl != raw) return;
      setState(() => _resolvedUrl = url);
    } catch (_) {
      // Leave the solid placeholder when proxy resolution fails.
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final url = _resolvedUrl;
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (url != null && url.isNotEmpty)
            // Blur is applied to a 240px-wide decode and then scaled up by
            // FittedBox, so the expensive filter runs at thumbnail resolution
            // instead of full screen. A full-resolution 42-sigma blur saturates
            // the raster thread on API 24 TV hardware and freezes remote input.
            Positioned.fill(
              child: RepaintBoundary(
                child: FittedBox(
                  fit: BoxFit.cover,
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 6, sigmaY: 6),
                    child: Image.network(
                      url,
                      width: 240,
                      fit: BoxFit.cover,
                      cacheWidth: 240,
                      filterQuality: FilterQuality.low,
                      errorBuilder: (BuildContext _, Object _, StackTrace? _) =>
                          const ColoredBox(color: Color(0xFF1E2028)),
                    ),
                  ),
                ),
              ),
            )
          else
            const ColoredBox(color: Color(0xFF1E2028)),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: <Color>[
                  tokens.bgBase.withValues(alpha: 0.94),
                  tokens.bgBase.withValues(alpha: 0.76),
                  tokens.bgBase.withValues(alpha: 0.32),
                ],
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  tokens.bgBase.withValues(alpha: 0.45),
                  Colors.transparent,
                  tokens.bgBase,
                ],
                stops: const <double>[0, 0.55, 1],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 2:3 poster at exactly 200x300 dp, loaded through the Rust image proxy.
class _HeroPoster extends ConsumerStatefulWidget {
  const _HeroPoster({required this.coverUrl});

  final String coverUrl;

  @override
  ConsumerState<_HeroPoster> createState() => _HeroPosterState();
}

class _HeroPosterState extends ConsumerState<_HeroPoster> {
  String? _resolvedUrl;

  @override
  void initState() {
    super.initState();
    _syncUrl();
  }

  @override
  void didUpdateWidget(covariant _HeroPoster oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coverUrl != widget.coverUrl) _syncUrl();
  }

  void _syncUrl() {
    final bridge = ref.read(bridgeProvider);
    final cached = CoverImageCache.peek(bridge, widget.coverUrl);
    if (cached != null && cached.isNotEmpty) {
      _resolvedUrl = cached;
      return;
    }
    _resolvedUrl = null;
    unawaited(_resolve(bridge, widget.coverUrl));
  }

  Future<void> _resolve(Bridge bridge, String raw) async {
    try {
      final url = await CoverImageCache.resolve(bridge, raw);
      if (url.isEmpty) return;
      if (!mounted || widget.coverUrl != raw) return;
      setState(() => _resolvedUrl = url);
    } catch (_) {
      // Leave the skeleton visible when proxy resolution fails.
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final url = _resolvedUrl;
    return SizedBox(
      width: 200,
      height: 300,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.bgElevated,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: tokens.separator),
          boxShadow: const <BoxShadow>[
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 24,
              offset: Offset(0, 12),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(15),
          child: RepaintBoundary(
            child: url == null || url.isEmpty
                ? const _PosterSkeleton()
                : Image.network(
                    url,
                    fit: BoxFit.cover,
                    cacheWidth: 400,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.low,
                    errorBuilder:
                        (BuildContext _, Object _, StackTrace? _) =>
                            const _PosterSkeleton(),
                    loadingBuilder: (
                      BuildContext _,
                      Widget child,
                      ImageChunkEvent? progress,
                    ) =>
                        progress == null ? child : const _PosterSkeleton(),
                  ),
          ),
        ),
      ),
    );
  }
}

class _PosterSkeleton extends StatelessWidget {
  const _PosterSkeleton();

  @override
  Widget build(BuildContext context) => const ColoredBox(
        color: Color(0xFF1E2028),
        child: SizedBox.expand(),
      );
}

/// Calm, animation-free placeholder so `pumpAndSettle` never spins forever.
class _DetailSkeleton extends StatelessWidget {
  const _DetailSkeleton();

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    Widget bar(double width, double height) => Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: tokens.bgGrouped,
            borderRadius: BorderRadius.circular(8),
          ),
        );
    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 24, 32, 24),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Container(
              width: 200,
              height: 300,
              decoration: BoxDecoration(
                color: tokens.bgGrouped,
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            const SizedBox(width: 28),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  bar(420, 32),
                  const SizedBox(height: 14),
                  bar(560, 18),
                  const SizedBox(height: 24),
                  bar(700, 14),
                  const SizedBox(height: 8),
                  bar(680, 14),
                  const SizedBox(height: 8),
                  bar(420, 14),
                  const SizedBox(height: 26),
                  bar(220, 44),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailError extends StatelessWidget {
  const _DetailError({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    return Center(
      child: LiquidGlassSurface(
        borderRadius: const BorderRadius.all(Radius.circular(24)),
        padding: const EdgeInsets.fromLTRB(28, 22, 28, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              l10n.errorTitle,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w600,
                color: tokens.labelPrimary,
              ),
            ),
            const SizedBox(height: 14),
            DetailPill(
              key: const ValueKey<String>('detail-error-retry'),
              label: l10n.errorRetry,
              icon: Icons.refresh_rounded,
              accent: true,
              autofocus: true,
              onActivate: onRetry,
            ),
          ],
        ),
      ),
    );
  }
}
