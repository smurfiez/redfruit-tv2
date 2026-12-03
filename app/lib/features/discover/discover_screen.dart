// SPDX-License-Identifier: GPL-3.0-only
// Discover: category tabs, collapsible topic filters and a paged poster grid.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/focus/remote_key_handler.dart';
import '../../core/focus/tv_focus_scope.dart';
import '../../design/theme_tokens.dart';
import '../../design/tv_focus_card.dart';
import '../../l10n/app_localizations.dart';
import 'discover_controller.dart';

/// The Discover tab: browse by category, topic and poster grid.
class DiscoverScreen extends ConsumerStatefulWidget {
  const DiscoverScreen({super.key});

  @override
  ConsumerState<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends ConsumerState<DiscoverScreen> {
  late final DiscoverController _controller;
  final List<FocusNode> _categoryNodes = <FocusNode>[];
  final FocusNode _filtersNode = FocusNode(debugLabel: 'discover-filters');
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
    for (final node in _categoryNodes) {
      node.dispose();
    }
    _categoryNodes.clear();
    _filtersNode.dispose();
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

  FocusNode _categoryNode(int index) {
    while (_categoryNodes.length <= index) {
      _categoryNodes.add(FocusNode(debugLabel: 'discover-category-$index'));
    }
    return _categoryNodes[index];
  }

  void _moveCategory(int from, int delta) {
    final target = from + delta;
    final count = ref.read(discoverControllerProvider).categories.length;
    if (_disposing || target < 0 || target >= count) return;
    _categoryNode(target).requestFocus();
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
            const SizedBox(height: 10),
            _categoryBar(context, state),
            _filterBar(context, state, l10n),
            Expanded(child: _grid(context, state, l10n)),
          ],
        ),
      ),
    );
  }

  Widget _categoryBar(BuildContext context, DiscoverState state) {
    return SizedBox(
      height: 54,
      child: state.categories.isEmpty
          ? const SizedBox.shrink()
          : SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                children: <Widget>[
                  for (var index = 0; index < state.categories.length; index++)
                    Padding(
                      padding: EdgeInsets.only(
                        right: index == state.categories.length - 1 ? 0 : 10,
                      ),
                      child: _TvChip(
                        key: ValueKey<String>(
                          'discover-category-${state.categories[index].id}',
                        ),
                        label: state.categories[index].label,
                        selected:
                            state.categories[index].id == state.categoryId,
                        autofocus:
                            state.categories[index].id == state.categoryId,
                        focusNode: _categoryNode(index),
                        onSelect: () {
                          _resetGridScroll();
                          unawaited(
                            _controller.selectCategory(
                              state.categories[index].id,
                            ),
                          );
                        },
                        onMoveLeft: () => _moveCategory(index, -1),
                        onMoveRight: () => _moveCategory(index, 1),
                      ),
                    ),
                ],
              ),
            ),
    );
  }

  Widget _filterBar(
    BuildContext context,
    DiscoverState state,
    AppLocalizations l10n,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _TvChip(
            key: const ValueKey<String>('discover-filters-toggle'),
            label: l10n.discoverFilters,
            icon: state.filtersExpanded
                ? Icons.expand_less_rounded
                : Icons.tune_rounded,
            selected: state.filtersExpanded,
            focusNode: _filtersNode,
            onSelect: _controller.toggleFilters,
          ),
          if (state.filtersExpanded)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  _TvChip(
                    key: const ValueKey<String>('discover-topic-all'),
                    label: l10n.discoverAll,
                    selected: state.topicId == null,
                    onSelect: () {
                      _resetGridScroll();
                      unawaited(_controller.selectTopic(null));
                    },
                  ),
                  for (final topic in state.topics)
                    _TvChip(
                      key: ValueKey<String>('discover-topic-${topic.id}'),
                      label: topic.label,
                      selected: state.topicId == topic.id,
                      onSelect: () {
                        _resetGridScroll();
                        unawaited(_controller.selectTopic(topic.id));
                      },
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _grid(
    BuildContext context,
    DiscoverState state,
    AppLocalizations l10n,
  ) {
    final cards = state.visibleItems;
    // A local genre filter can leave zero visible cards while the feed still
    // has pages: that is a pagination state, not an empty catalog, so only show
    // the empty text when nothing more can arrive.
    final exhausted = cards.isEmpty && !state.hasMore;
    if (state.items.isEmpty || exhausted) {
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
            onSelect: () => _controller.retry(),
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
        // A filtered page that matched nothing still needs a way to reach the
        // next page, so the tile doubles as that affordance; while auto-fill
        // is running it also doubles as the visible progress indicator.
        final showLoadMore =
            state.loadMoreFailed ||
            state.loadingMore ||
            (cards.isEmpty && state.hasMore);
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
                    : state.loadingMore
                    ? l10n.commonLoading
                    : l10n.commonLoadMore,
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
    this.onMoveLeft,
    this.onMoveRight,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelect;
  final IconData? icon;
  final FocusNode? focusNode;
  final bool autofocus;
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
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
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
                    fontSize: 15,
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
