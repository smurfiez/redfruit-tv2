// SPDX-License-Identifier: GPL-3.0-only
// Discover: server-defined genre bar, collapsible filter rows and a paged grid.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/bridge.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../core/focus/tv_focus_scope.dart';
import '../../design/theme_tokens.dart';
import '../../design/tv_focus_card.dart';
import '../../l10n/app_localizations.dart';
import '../app_shell.dart';
import '../search/search_controller.dart';
import 'discover_controller.dart';

/// The Discover tab: browse server-defined filters over a poster grid.
class DiscoverScreen extends ConsumerStatefulWidget {
  const DiscoverScreen({super.key, this.initialTag});

  /// A detail-page tag deep link (`/discover?tag=…`); applied once the filter
  /// taxonomy is known and turned into a search when no row matches.
  final String? initialTag;

  @override
  ConsumerState<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends ConsumerState<DiscoverScreen> {
  late final DiscoverController _controller;
  final List<FocusNode> _genreNodes = <FocusNode>[];
  final ScrollController _gridScrollController = ScrollController();

  /// Ancestor of the genre rail and the action chips, so Back can tell whether
  /// the header already owns focus.
  final FocusNode _headerNode = FocusNode(
    debugLabel: 'discover-header',
    skipTraversal: true,
  );
  final FocusNode _filtersToggleNode = FocusNode(
    debugLabel: 'discover-filters-toggle',
  );
  final FocusNode _resetNode = FocusNode(debugLabel: 'discover-reset');
  final FocusNode _refreshNode = FocusNode(debugLabel: 'discover-refresh');

  /// Measures the chrome above the grid so the short-page check keeps the same
  /// 200 px slack it had when the grid owned the whole viewport.
  final GlobalKey _headerKey = GlobalKey(debugLabel: 'discover-header-size');
  final GlobalKey _panelKey = GlobalKey(debugLabel: 'discover-panel-size');
  final GlobalKey _summaryKey = GlobalKey(debugLabel: 'discover-summary-size');

  AppShellFocus? _shellFocus;
  bool _disposing = false;

  /// Trimmed deep-linked tag while its filter selection is still settling.
  String? _tag;
  bool _tagHandled = false;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(discoverControllerProvider.notifier);
    _gridScrollController.addListener(_onGridScroll);
    _controller.attach();
    final tag = widget.initialTag?.trim();
    _tag = (tag == null || tag.isEmpty) ? null : tag;
    _controller.applyTag(_tag);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shellFocus = AppShellFocus.maybeOf(context);
    _shellFocus?.registerBackHandler(_handleBack);
  }

  @override
  void didUpdateWidget(DiscoverScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTag != widget.initialTag) {
      final tag = widget.initialTag?.trim();
      _tag = (tag == null || tag.isEmpty) ? null : tag;
      _tagHandled = false;
      _controller.applyTag(_tag);
    }
  }

  @override
  void dispose() {
    _disposing = true;
    _shellFocus?.registerBackHandler(null);
    _gridScrollController.removeListener(_onGridScroll);
    _gridScrollController.dispose();
    _controller.detach();
    for (final node in _genreNodes) {
      node.dispose();
    }
    _genreNodes.clear();
    _headerNode.dispose();
    _filtersToggleNode.dispose();
    _resetNode.dispose();
    _refreshNode.dispose();
    super.dispose();
  }

  /// Back inside the tab returns to the header before the shell can leave it.
  bool _handleBack() {
    if (_disposing) return false;
    final offset = _gridScrollController.hasClients
        ? _gridScrollController.offset
        : 0.0;
    if (offset <= 8 && _isHeaderFocused()) return false;
    _resetGridScroll();
    final state = ref.read(discoverControllerProvider);
    final selected = state.selectedOption('genre');
    final options =
        state.genreGroup?.options ?? const <DiscoverFilterOptionDto>[];
    var index = 0;
    if (selected != null) {
      final at = options.indexWhere(
        (DiscoverFilterOptionDto option) => option.id == selected,
      );
      if (at >= 0) index = at + 1;
    }
    _genreNode(index).requestFocus();
    return true;
  }

  bool _isHeaderFocused() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return false;
    return primary == _headerNode || primary.ancestors.contains(_headerNode);
  }

  void _onGridScroll() {
    if (_disposing || !_gridScrollController.hasClients) return;
    if (_gridScrollController.position.extentAfter >= 1400) return;
    final state = ref.read(discoverControllerProvider);
    if (state.status != DiscoverStatus.ready ||
        !state.hasMore ||
        state.loadingMore ||
        state.loadMoreFailed) {
      return;
    }
    unawaited(_controller.loadMore());
  }

  void _resetGridScroll() {
    if (_gridScrollController.hasClients) {
      _gridScrollController.jumpTo(0);
    }
  }

  FocusNode _genreNode(int index) {
    while (_genreNodes.length <= index) {
      _genreNodes.add(FocusNode(debugLabel: 'discover-genre-$index'));
    }
    return _genreNodes[index];
  }

  /// Index of the right-most genre chip (`All` plus every genre option).
  int _lastGenreIndex(DiscoverState state) =>
      (state.genreGroup?.options.length ?? 0);

  /// Moves focus to an explicit target; a missing target is a no-op and lets
  /// the caller report the arrow as unhandled.
  void _moveGenre(FocusNode? target) {
    if (_disposing) return;
    if (target == null || !target.canRequestFocus) return;
    target.requestFocus();
  }

  void _selectFilter(String groupType, String? optionId) {
    _resetGridScroll();
    unawaited(_controller.selectFilter(groupType, optionId));
  }

  /// Turns a pending tag into the matching filter selection, or routes the miss
  /// to search. Runs once per deep link, after the taxonomy is known.
  void _handleDeepLinkTag(DiscoverState state) {
    final tag = _tag;
    if (tag == null || _tagHandled) return;
    if (state.groups.isEmpty || state.status == DiscoverStatus.loading) return;
    if (state.unmatchedTag == tag) {
      _tagHandled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_disposing || !mounted) return;
        // Seed the single search entry point before navigating: the route
        // param is gone, so the submit is what actually runs the lookup.
        //
        // `searchControllerProvider` is autoDispose and a `.notifier` read
        // schedules its disposal, while SearchScreen only subscribes once it
        // builds. Listening here keeps the seeded controller alive across the
        // route swap; the subscription closes with this screen.
        ref.listenManual(searchControllerProvider, (
          SearchState? previous,
          SearchState next,
        ) {});
        ref.read(searchControllerProvider.notifier).setQuery(tag);
        unawaited(
          ref.read(searchControllerProvider.notifier).submit(query: tag),
        );
        context.go('/search');
      });
      return;
    }
    final group = _tagGroupOf(state, tag);
    if (group == null) return;
    _tagHandled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposing) return;
      if (group == 'genre') {
        // The genre bar is always on screen, so the selected chip already shows
        // what the deep link applied; only a detail row is folded away.
        final index = _genreOptionIndex(state, tag);
        if (index >= 0) {
          _genreNode(index + 1).requestFocus();
          return;
        }
      } else {
        _controller.expandFilters();
      }
      _filtersToggleNode.requestFocus();
    });
  }

  String? _tagGroupOf(DiscoverState state, String tag) {
    final needle = tag.toLowerCase();
    for (final String groupType in DiscoverController.tagGroupPriority) {
      for (final DiscoverFilterGroupDto group in state.groups) {
        if (group.groupType != groupType) continue;
        for (final DiscoverFilterOptionDto option in group.options) {
          if (option.label.trim().toLowerCase() == needle) return groupType;
        }
      }
    }
    return null;
  }

  int _genreOptionIndex(DiscoverState state, String tag) {
    final options =
        state.genreGroup?.options ?? const <DiscoverFilterOptionDto>[];
    final needle = tag.toLowerCase();
    for (var index = 0; index < options.length; index++) {
      if (options[index].label.trim().toLowerCase() == needle) return index;
    }
    return -1;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(discoverControllerProvider);
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    _handleDeepLinkTag(state);
    // Reset only exists while filters are active; never strand focus when the
    // focused chip disappears.
    if (!state.hasActiveFilters && _resetNode.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposing && mounted) _filtersToggleNode.requestFocus();
      });
    }

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            return CustomScrollView(
              controller: _gridScrollController,
              slivers: <Widget>[
                // The whole header band scrolls away with the grid; only the
                // pill navigation floats (owned by the shell).
                SliverToBoxAdapter(child: _headerBar(context, state, l10n)),
                SliverToBoxAdapter(child: _filterPanel(context, state, l10n)),
                SliverToBoxAdapter(child: _summaryStrip(context, state, l10n)),
                ..._gridSlivers(
                  context,
                  state,
                  l10n,
                  width: constraints.maxWidth,
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Genre rail on the left, compact actions on the right.
  Widget _headerBar(
    BuildContext context,
    DiscoverState state,
    AppLocalizations l10n,
  ) {
    return Focus(
      focusNode: _headerNode,
      canRequestFocus: false,
      skipTraversal: true,
      child: Padding(
        key: _headerKey,
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(child: _genreBar(context, state, l10n)),
            const SizedBox(width: 12),
            _actions(state, l10n),
          ],
        ),
      ),
    );
  }

  Widget _genreBar(
    BuildContext context,
    DiscoverState state,
    AppLocalizations l10n,
  ) {
    final options = state.genreGroup?.options ?? const <DiscoverFilterOptionDto>[];
    final lastIndex = options.length;
    return _EdgeFade(
      key: const ValueKey<String>('discover-fade-genre'),
      height: 54,
      builder: (ScrollController controller) => SingleChildScrollView(
        controller: controller,
        scrollDirection: Axis.horizontal,
        child: Row(
          children: <Widget>[
            _TvChip(
              key: const ValueKey<String>('discover-genre-all'),
              label: l10n.discoverAllTypes,
              selected: state.selectedOption('genre') == null,
              autofocus: state.selectedOption('genre') == null,
              focusNode: _genreNode(0),
              onSelect: () => _selectFilter('genre', null),
              onMoveRight: () => _moveGenre(
                lastIndex > 0 ? _genreNode(1) : _filtersToggleNode,
              ),
            ),
            for (var index = 0; index < options.length; index++)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: _TvChip(
                  key: ValueKey<String>('discover-genre-${options[index].id}'),
                  label: options[index].label,
                  selected: state.selectedOption('genre') == options[index].id,
                  autofocus:
                      state.selectedOption('genre') == options[index].id,
                  focusNode: _genreNode(index + 1),
                  onSelect: () =>
                      _selectFilter('genre', options[index].id),
                  onMoveLeft: () => _moveGenre(_genreNode(index)),
                  onMoveRight: () => _moveGenre(
                    index + 2 <= lastIndex
                        ? _genreNode(index + 2)
                        : _filtersToggleNode,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _actions(DiscoverState state, AppLocalizations l10n) {
    final hasReset = state.hasActiveFilters;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _TvChip(
          key: const ValueKey<String>('discover-filters-toggle'),
          label: state.filtersExpanded
              ? l10n.discoverHideFilters
              : l10n.discoverShowFilters,
          icon: state.filtersExpanded
              ? Icons.expand_less_rounded
              : Icons.tune_rounded,
          selected: state.filtersExpanded,
          compact: true,
          focusNode: _filtersToggleNode,
          onSelect: _controller.toggleFilters,
          onMoveLeft: () => _moveGenre(
            _genreNode(_lastGenreIndex(state)),
          ),
          onMoveRight: () =>
              _moveGenre(hasReset ? _resetNode : _refreshNode),
        ),
        if (hasReset)
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: _TvChip(
              key: const ValueKey<String>('discover-reset'),
              label: l10n.discoverReset,
              icon: Icons.restart_alt_rounded,
              selected: false,
              compact: true,
              focusNode: _resetNode,
              onSelect: () {
                _resetGridScroll();
                unawaited(_controller.resetFilters());
              },
              onMoveLeft: () => _moveGenre(_filtersToggleNode),
              onMoveRight: () => _moveGenre(_refreshNode),
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(left: 8),
          child: _TvChip(
            key: const ValueKey<String>('discover-refresh'),
            label: l10n.commonRefresh,
            icon: Icons.refresh_rounded,
            selected: false,
            compact: true,
            focusNode: _refreshNode,
            onSelect: _controller.refresh,
            onMoveLeft: () =>
                _moveGenre(hasReset ? _resetNode : _filtersToggleNode),
          ),
        ),
      ],
    );
  }

  /// One scrollable strip per non-genre filter row, capped at 42% of the
  /// viewport so the poster grid always keeps its rows.
  Widget _filterPanel(
    BuildContext context,
    DiscoverState state,
    AppLocalizations l10n,
  ) {
    if (!state.filtersExpanded || state.detailGroups.isEmpty) {
      return const SizedBox.shrink();
    }
    final viewportHeight = MediaQuery.sizeOf(context).height;
    final maxHeight = math.min(260.0, viewportHeight * 0.42);
    return Padding(
      key: _panelKey,
      padding: const EdgeInsets.fromLTRB(18, 6, 18, 2),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (final group in state.detailGroups)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      SizedBox(
                        width: 52,
                        child: Text(
                          group.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: RedfruitTokens.tvLabelMedium,
                            color: RedfruitTokens.of(context).labelSecondary,
                          ),
                        ),
                      ),
                      Expanded(
                        child: _EdgeFade(
                          key: ValueKey<String>(
                            'discover-fade-${group.groupType}',
                          ),
                          height: 44,
                          builder: (ScrollController controller) => ListView(
                            controller: controller,
                            scrollDirection: Axis.horizontal,
                            children: <Widget>[
                              _TvChip(
                                key: ValueKey<String>(
                                  'discover-filter-${group.groupType}-all',
                                ),
                                label: l10n.discoverAll,
                                selected:
                                    state.selectedOption(group.groupType) ==
                                    null,
                                compact: true,
                                onSelect: () =>
                                    _selectFilter(group.groupType, null),
                              ),
                              for (final option in group.options)
                                Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: _TvChip(
                                    key: ValueKey<String>(
                                      'discover-filter-${group.groupType}-${option.id}',
                                    ),
                                    label: option.label,
                                    selected:
                                        state.selectedOption(group.groupType) ==
                                        option.id,
                                    compact: true,
                                    onSelect: () => _selectFilter(
                                      group.groupType,
                                      option.id,
                                    ),
                                  ),
                                ),
                            ],
                          ),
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

  Widget _summaryStrip(
    BuildContext context,
    DiscoverState state,
    AppLocalizations l10n,
  ) {
    return Padding(
      key: _summaryKey,
      padding: const EdgeInsets.fromLTRB(20, 2, 20, 2),
      child: Text(
        '${state.summaryText(l10n.discoverAll)}  ·  ${state.items.length}',
        key: const ValueKey<String>('discover-summary'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: RedfruitTokens.tvLabelMedium,
          color: RedfruitTokens.of(context).labelSecondary,
        ),
      ),
    );
  }

  /// The poster grid as slivers: one sliver per state, so the header above it
  /// stays part of the same scroll position.
  List<Widget> _gridSlivers(
    BuildContext context,
    DiscoverState state,
    AppLocalizations l10n, {
    required double width,
  }) {
    final cards = state.items;
    if (cards.isEmpty) {
      return <Widget>[
        SliverFillRemaining(
          hasScrollBody: false,
          child: _emptyBody(context, state, l10n),
        ),
      ];
    }

    final columns = width >= 1080 ? 5 : 4;
    const double spacing = 6;
    const double sidePadding = 18;
    final available = math.max(width - sidePadding * 2, 120.0);
    final cellWidth = (available - spacing * (columns - 1)) / columns;
    final cellHeight = cellWidth / 0.72;
    // AppleTvFocusCard reserves 10 px of breathing room on every side.
    final cardWidth = math.max(cellWidth - 20, 40.0);
    final cardHeight = math.max(cellHeight - 20, 40.0);
    final showLoadMore = state.loadMoreFailed || state.loadingMore;
    final itemCount = cards.length + (showLoadMore ? 1 : 0);

    // A first page shorter than the viewport never scrolls, so the scroll
    // listener never fires; top the grid up from a post-frame check. The
    // header is a sliver now, so the grid's visible height shrinks by exactly
    // the chrome above it: adding that chrome back preserves the old 200 px
    // slack the check used when the grid owned the whole viewport.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposing || !_gridScrollController.hasClients) return;
      if (state.status != DiscoverStatus.ready) return;
      final position = _gridScrollController.position;
      final chrome = (_headerKey.currentContext?.size?.height ?? 0) +
          (_panelKey.currentContext?.size?.height ?? 0) +
          (_summaryKey.currentContext?.size?.height ?? 0);
      if (position.maxScrollExtent > chrome + 200) return;
      unawaited(_controller.ensureViewportFilled());
    });

    return <Widget>[
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(sidePadding, 6, sidePadding, 24),
        sliver: SliverGrid(
          key: const ValueKey<String>('discover-grid'),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: spacing,
            crossAxisSpacing: spacing,
            childAspectRatio: cellWidth / cellHeight,
          ),
          delegate: SliverChildBuilderDelegate(
            (BuildContext context, int index) {
              if (index >= cards.length) {
                return _LoadMoreCard(
                  key: const ValueKey<String>('discover-load-more'),
                  width: cardWidth,
                  height: cardHeight,
                  label: state.loadMoreFailed
                      ? l10n.errorRetry
                      : l10n.commonLoading,
                  busy: state.loadingMore,
                  onSelect: state.loadingMore
                      ? null
                      : () => state.loadMoreFailed
                          ? _controller.retry()
                          : _controller.loadMore(),
                );
              }
              final card = cards[index];
              return AppleTvFocusCard(
                key: ValueKey<String>('discover-card-${card.id}'),
                width: cardWidth,
                height: cardHeight,
                imageUrl: card.coverUrl,
                title: card.title,
                badge: card.badge.isEmpty ? null : card.badge,
                onSelect: () => context.push('/detail/${card.id}'),
                onFocused: () => _controller.onCardFocused(index, columns),
              );
            },
            childCount: itemCount,
          ),
        ),
      ),
    ];
  }

  Widget _emptyBody(
    BuildContext context,
    DiscoverState state,
    AppLocalizations l10n,
  ) {
    if (state.status == DiscoverStatus.loading) {
      return Center(
        child: Text(
          l10n.commonLoading,
          key: const ValueKey<String>('discover-loading'),
          style: TextStyle(
            fontSize: RedfruitTokens.tvBodyMedium,
            color: RedfruitTokens.of(context).labelSecondary,
          ),
        ),
      );
    }
    if (state.status == DiscoverStatus.error) {
      return Center(
        child: _TvChip(
          key: const ValueKey<String>('discover-retry'),
          label: l10n.errorRetry,
          icon: Icons.refresh_rounded,
          autofocus: true,
          selected: false,
          onSelect: _controller.retry,
        ),
      );
    }
    return Center(
      child: Text(
        l10n.commonEmpty,
        style: TextStyle(
          fontSize: RedfruitTokens.tvBodyMedium,
          color: RedfruitTokens.of(context).labelSecondary,
        ),
      ),
    );
  }
}

/// Trailing-edge gradient over a horizontal chip strip.
///
/// A plain gradient rect, not a `ShaderMask`: a shader mask would force a
/// `saveLayer`, which is the cost class this screen is trying to shed. It only
/// paints while the strip can still scroll, so a strip that fits never dims its
/// last chip, and it is 40 dp wide so it stays clear of the 2 px focus rim.
class _EdgeFade extends StatefulWidget {
  const _EdgeFade({super.key, required this.height, required this.builder});

  final double height;

  /// Builds the strip; the controller must be handed to its scroll view.
  final Widget Function(ScrollController controller) builder;

  @override
  State<_EdgeFade> createState() => _EdgeFadeState();
}

class _EdgeFadeState extends State<_EdgeFade> {
  static const double _fadeWidth = 40;
  static const double _endSlack = 1;

  final ScrollController _controller = ScrollController();
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_sync);
  }

  @override
  void dispose() {
    _controller.removeListener(_sync);
    _controller.dispose();
    super.dispose();
  }

  /// Runs on every scroll tick, but only a visibility flip rebuilds, so the
  /// strip itself is never rebuilt by scrolling.
  void _sync() {
    if (!mounted || !_controller.hasClients) return;
    final position = _controller.position;
    final visible =
        position.maxScrollExtent > 0 && position.extentAfter > _endSlack;
    if (visible == _visible) return;
    setState(() => _visible = visible);
  }

  @override
  Widget build(BuildContext context) {
    // `maxScrollExtent` is only known after layout, and the chip list changes
    // with the selection and with the server taxonomy, so re-measure once per
    // build instead of trusting the last scroll event.
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
    final tokens = RedfruitTokens.of(context);
    return SizedBox(
      height: widget.height,
      child: Stack(
        children: <Widget>[
          widget.builder(_controller),
          if (_visible)
            Positioned(
              top: 0,
              bottom: 0,
              right: 0,
              width: _fadeWidth,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    // The strip sits straight on the Scaffold's bgBase, so the
                    // fade needs no backdrop to sample.
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: <Color>[
                        tokens.bgBase.withValues(alpha: 0),
                        tokens.bgBase,
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A glassy selectable chip with an explicit focus rim and remote activation.
class _TvChip extends StatefulWidget {
  const _TvChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelect,
    this.icon,
    this.focusNode,
    this.autofocus = false,
    this.compact = false,
    this.onMoveLeft,
    this.onMoveRight,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelect;
  final IconData? icon;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool compact;
  final VoidCallback? onMoveLeft;
  final VoidCallback? onMoveRight;

  @override
  State<_TvChip> createState() => _TvChipState();
}

class _TvChipState extends State<_TvChip> {
  late final FocusNode _node = widget.focusNode ?? FocusNode();
  late final bool _ownsNode = widget.focusNode == null;
  bool _focused = false;

  @override
  void dispose() {
    if (_ownsNode) _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final action = remoteActionFor(event.logicalKey);
    if (action == null) return KeyEventResult.ignored;
    switch (action) {
      case RemoteAction.activate:
        widget.onSelect();
        return KeyEventResult.handled;
      case RemoteAction.left:
        if (widget.onMoveLeft == null) return KeyEventResult.ignored;
        widget.onMoveLeft!.call();
        return KeyEventResult.handled;
      case RemoteAction.right:
        if (widget.onMoveRight == null) return KeyEventResult.ignored;
        widget.onMoveRight!.call();
        return KeyEventResult.handled;
      case RemoteAction.up:
      case RemoteAction.down:
      case RemoteAction.back:
      case RemoteAction.menu:
      case RemoteAction.playPause:
      case RemoteAction.play:
      case RemoteAction.pause:
      case RemoteAction.fastForward:
      case RemoteAction.rewind:
      case RemoteAction.nextTrack:
      case RemoteAction.prevTrack:
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final foreground = widget.selected
        ? tokens.labelPrimary
        : tokens.labelSecondary;

    return Focus(
      focusNode: _node,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      onFocusChange: (focused) {
        setState(() => _focused = focused);
        if (focused) ensureFocusVisible(context);
      },
      child: Semantics(
        button: true,
        selected: widget.selected,
        label: widget.label,
        child: GestureDetector(
          onTap: widget.onSelect,
          child: AnimatedContainer(
            duration: disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 150),
            padding: widget.compact
                ? const EdgeInsets.symmetric(horizontal: 12, vertical: 8)
                : const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            decoration: BoxDecoration(
              color: widget.selected
                  ? tokens.accent.withValues(alpha: 0.22)
                  : tokens.bgElevated.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(26),
              border: Border.all(
                color: _focused
                    ? tokens.focusRim
                    : widget.selected
                    ? tokens.accent
                    : tokens.glassBorder,
                width: 2,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (widget.icon != null) ...<Widget>[
                  Icon(widget.icon, size: 18, color: foreground),
                  const SizedBox(width: 8),
                ],
                Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: RedfruitTokens.tvLabelMedium,
                    fontWeight: FontWeight.w600,
                    color: foreground,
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

/// Manual pagination control shown as the last grid cell.
class _LoadMoreCard extends StatefulWidget {
  const _LoadMoreCard({
    super.key,
    required this.width,
    required this.height,
    required this.label,
    required this.busy,
    required this.onSelect,
  });

  final double width;
  final double height;
  final String label;
  final bool busy;
  final VoidCallback? onSelect;

  @override
  State<_LoadMoreCard> createState() => _LoadMoreCardState();
}

class _LoadMoreCardState extends State<_LoadMoreCard> {
  final FocusNode _node = FocusNode(debugLabel: 'discover-load-more');
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (remoteActionFor(event.logicalKey) != RemoteAction.activate) {
      return KeyEventResult.ignored;
    }
    widget.onSelect?.call();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Focus(
        focusNode: _node,
        canRequestFocus: widget.onSelect != null,
        onKeyEvent: _onKey,
        onFocusChange: (focused) {
          setState(() => _focused = focused);
          if (focused) ensureFocusVisible(context);
        },
        child: GestureDetector(
          onTap: widget.onSelect,
          child: AnimatedContainer(
            duration: disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 160),
            width: widget.width,
            height: widget.height,
            decoration: BoxDecoration(
              color: tokens.bgElevated.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: _focused ? tokens.focusRim : tokens.glassBorder,
                width: 2,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(
                  widget.busy ? Icons.hourglass_empty : Icons.expand_more,
                  size: 26,
                  color: tokens.labelSecondary,
                ),
                const SizedBox(height: 10),
                Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: RedfruitTokens.tvLabelMedium,
                    fontWeight: FontWeight.w500,
                    color: tokens.labelSecondary,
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
