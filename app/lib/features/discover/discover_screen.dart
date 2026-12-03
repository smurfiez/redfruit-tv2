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
import 'discover_controller.dart';

/// The Discover tab: browse server-defined filters over a poster grid.
class DiscoverScreen extends ConsumerStatefulWidget {
  const DiscoverScreen({super.key});

  @override
  ConsumerState<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends ConsumerState<DiscoverScreen> {
  late final DiscoverController _controller;
  final List<FocusNode> _genreNodes = <FocusNode>[];
  final ScrollController _gridScrollController = ScrollController();
  bool _disposing = false;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(discoverControllerProvider.notifier);
    _gridScrollController.addListener(_onGridScroll);
    _controller.attach();
  }

  @override
  void dispose() {
    _disposing = true;
    _gridScrollController.removeListener(_onGridScroll);
    _gridScrollController.dispose();
    _controller.detach();
    for (final node in _genreNodes) {
      node.dispose();
    }
    _genreNodes.clear();
    super.dispose();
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

  void _moveGenre(int from, int delta) {
    final target = from + delta;
    final count = (ref.read(discoverControllerProvider).genreGroup?.options.length ?? 0) + 1;
    if (_disposing || target < 0 || target >= count) return;
    _genreNode(target).requestFocus();
  }

  void _selectFilter(String groupType, String? optionId) {
    _resetGridScroll();
    unawaited(_controller.selectFilter(groupType, optionId));
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(discoverControllerProvider);
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _headerBar(context, state, l10n),
            _filterPanel(context, state, l10n),
            _summaryStrip(context, state, l10n),
            Expanded(child: _grid(context, state, l10n)),
          ],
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Expanded(child: _genreBar(context, state, l10n)),
          const SizedBox(width: 12),
          _actions(state, l10n),
        ],
      ),
    );
  }

  Widget _genreBar(
    BuildContext context,
    DiscoverState state,
    AppLocalizations l10n,
  ) {
    final options = state.genreGroup?.options ?? const <DiscoverFilterOptionDto>[];
    return SizedBox(
      height: 54,
      child: SingleChildScrollView(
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
              onMoveRight: () => _moveGenre(0, 1),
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
                  onMoveLeft: () => _moveGenre(index + 1, -1),
                  onMoveRight: () => _moveGenre(index + 1, 1),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _actions(DiscoverState state, AppLocalizations l10n) {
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
          onSelect: _controller.toggleFilters,
        ),
        if (state.hasActiveFilters)
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: _TvChip(
              key: const ValueKey<String>('discover-reset'),
              label: l10n.discoverReset,
              icon: Icons.restart_alt_rounded,
              selected: false,
              compact: true,
              onSelect: () {
                _resetGridScroll();
                unawaited(_controller.resetFilters());
              },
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
            onSelect: _controller.refresh,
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
                            fontSize: 13,
                            color: RedfruitTokens.of(context).labelSecondary,
                          ),
                        ),
                      ),
                      Expanded(
                        child: SizedBox(
                          height: 44,
                          child: ListView(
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
      padding: const EdgeInsets.fromLTRB(20, 2, 20, 2),
      child: Text(
        '${state.summaryText(l10n.discoverAll)}  ·  ${state.items.length}',
        key: const ValueKey<String>('discover-summary'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 13,
          color: RedfruitTokens.of(context).labelSecondary,
        ),
      ),
    );
  }

  Widget _grid(
    BuildContext context,
    DiscoverState state,
    AppLocalizations l10n,
  ) {
    final cards = state.items;
    if (cards.isEmpty) {
      if (state.status == DiscoverStatus.loading) {
        return Center(
          child: Text(
            l10n.commonLoading,
            key: const ValueKey<String>('discover-loading'),
            style: TextStyle(
              fontSize: 16,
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
            fontSize: 16,
            color: RedfruitTokens.of(context).labelSecondary,
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 1080 ? 5 : 4;
        const double spacing = 6;
        const double sidePadding = 18;
        final available = math.max(
          constraints.maxWidth - sidePadding * 2,
          120.0,
        );
        final cellWidth = (available - spacing * (columns - 1)) / columns;
        final cellHeight = cellWidth / 0.72;
        // AppleTvFocusCard reserves 10 px of breathing room on every side.
        final cardWidth = math.max(cellWidth - 20, 40.0);
        final cardHeight = math.max(cellHeight - 20, 40.0);
        final showLoadMore =
            state.loadMoreFailed || state.loadingMore;
        final itemCount = cards.length + (showLoadMore ? 1 : 0);

        // A first page shorter than the viewport never scrolls, so the scroll
        // listener never fires; top the grid up from a post-frame check.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_disposing || !_gridScrollController.hasClients) return;
          if (state.status != DiscoverStatus.ready) return;
          if (_gridScrollController.position.maxScrollExtent > 200) return;
          unawaited(_controller.ensureViewportFilled());
        });

        return GridView.builder(
          key: const ValueKey<String>('discover-grid'),
          controller: _gridScrollController,
          padding: const EdgeInsets.fromLTRB(sidePadding, 6, sidePadding, 24),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: spacing,
            crossAxisSpacing: spacing,
            childAspectRatio: cellWidth / cellHeight,
          ),
          itemCount: itemCount,
          itemBuilder: (context, index) {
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
        );
      },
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
                    fontSize: widget.compact ? 13 : 15,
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
                    fontSize: 14,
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
