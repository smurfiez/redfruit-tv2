// SPDX-License-Identifier: GPL-3.0-only
// Ranking screen: segmented board switcher over a ranked poster grid.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/bridge.dart';
import '../../core/focus/remote_key_handler.dart';
import '../../design/theme_tokens.dart';
import '../../design/tv_focus_card.dart';
import '../../l10n/app_localizations.dart';
import 'ranking_controller.dart';

/// Ranked boards with a crisp `#1`–`#3` pill and paginated tail.
class RankingScreen extends ConsumerStatefulWidget {
  const RankingScreen({super.key});

  static const int _columns = 5;
  static const double _gap = 12;

  @override
  ConsumerState<RankingScreen> createState() => _RankingScreenState();
}

class _RankingScreenState extends ConsumerState<RankingScreen> {
  final ScrollController _gridScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _gridScrollController.addListener(_onGridScroll);
  }

  @override
  void dispose() {
    _gridScrollController.removeListener(_onGridScroll);
    _gridScrollController.dispose();
    super.dispose();
  }

  void _onGridScroll() {
    if (!mounted || !_gridScrollController.hasClients) return;
    if (_gridScrollController.position.extentAfter >= 1000) return;
    final RankingState state = ref.read(rankingControllerProvider);
    if (state.loading ||
        state.loadingMore ||
        !state.hasMore ||
        state.loadMoreError != null) {
      return;
    }
    unawaited(ref.read(rankingControllerProvider.notifier).loadMore());
  }

  void _resetGridScroll() {
    if (_gridScrollController.hasClients) {
      _gridScrollController.jumpTo(0);
    }
  }

  static String _fallbackLabel(AppLocalizations l10n, String id) {
    if (id == RankingBoard.all.slug) return l10n.rankingBoardAll;
    if (id == RankingBoard.real.slug) return l10n.rankingBoardReal;
    if (id == RankingBoard.comic.slug) return l10n.rankingBoardComic;
    if (id == RankingBoard.ai.slug) return l10n.rankingBoardAi;
    return id;
  }

  @override
  Widget build(BuildContext context) {
    final RedfruitTokens tokens = RedfruitTokens.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final RankingState state = ref.watch(rankingControllerProvider);
    final List<RankBoardDto> outerBoards = state.outerBoards.isNotEmpty
        ? state.outerBoards
        : <RankBoardDto>[
            for (final RankingBoard board in RankingBoard.values)
              RankBoardDto(
                id: board.slug,
                label: _fallbackLabel(l10n, board.slug),
                selected: board.slug == state.board,
              ),
          ];

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text(
                    l10n.navRankings,
                    style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w600,
                      color: tokens.labelPrimary,
                    ),
                  ),
                  const SizedBox(width: 24),
                  Expanded(
                    child: FocusTraversalGroup(
                      policy: WidgetOrderTraversalPolicy(),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: <Widget>[
                            for (int i = 0; i < outerBoards.length; i++)
                              Padding(
                                padding: EdgeInsets.only(
                                  right: i == outerBoards.length - 1 ? 0 : 10,
                                ),
                                child: _BoardPill(
                                  key: ValueKey<String>(
                                    'ranking-board-${outerBoards[i].id}',
                                  ),
                                  label: outerBoards[i].label.isNotEmpty
                                      ? outerBoards[i].label
                                      : _fallbackLabel(l10n, outerBoards[i].id),
                                  selected: outerBoards[i].id == state.board,
                                  onSelect: () {
                                    _resetGridScroll();
                                    ref
                                        .read(rankingControllerProvider.notifier)
                                        .selectOuterBoard(outerBoards[i].id);
                                  },
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (state.innerBoards.isNotEmpty) ...<Widget>[
                const SizedBox(height: 10),
                FocusTraversalGroup(
                  policy: WidgetOrderTraversalPolicy(),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: <Widget>[
                        for (int i = 0; i < state.innerBoards.length; i++)
                          Padding(
                            padding: EdgeInsets.only(
                              right: i == state.innerBoards.length - 1 ? 0 : 8,
                            ),
                            child: _BoardPill(
                              key: ValueKey<String>(
                                'ranking-sub-board-${state.innerBoards[i].id}',
                              ),
                              label: state.innerBoards[i].label.isNotEmpty
                                  ? state.innerBoards[i].label
                                  : state.innerBoards[i].id,
                              selected: state.subBoard != null
                                  ? state.innerBoards[i].id == state.subBoard
                                  : state.innerBoards[i].selected,
                              compact: true,
                              onSelect: () {
                                _resetGridScroll();
                                ref
                                    .read(rankingControllerProvider.notifier)
                                    .selectInnerBoard(state.innerBoards[i].id);
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Expanded(
                child: FocusTraversalGroup(
                  child: _body(context, l10n, tokens, state),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(
    BuildContext context,
    AppLocalizations l10n,
    RedfruitTokens tokens,
    RankingState state,
  ) {
    if (state.error != null && state.items.isEmpty) {
      return _CenteredNote(
        icon: Icons.wifi_off_rounded,
        text: l10n.errorTitle,
        actionKey: const ValueKey<String>('ranking-retry'),
        actionLabel: l10n.errorRetry,
        onAction: () =>
            unawaited(ref.read(rankingControllerProvider.notifier).retry()),
      );
    }
    if (state.loading && state.items.isEmpty) {
      return _CenteredNote(
        icon: Icons.leaderboard_outlined,
        text: l10n.commonLoading,
      );
    }
    if (state.items.isEmpty) {
      return _CenteredNote(
        icon: Icons.leaderboard_outlined,
        text: l10n.commonEmpty,
      );
    }
    return _grid(context, l10n, state);
  }

  Widget _grid(
    BuildContext context,
    AppLocalizations l10n,
    RankingState state,
  ) {
    final bool showMore = state.loadMoreError != null;
    final int itemCount = state.items.length + (showMore ? 1 : 0);

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double cellWidth =
            (constraints.maxWidth - RankingScreen._gap * (RankingScreen._columns - 1)) /
            RankingScreen._columns;
        // AppleTvFocusCard reserves 10 px on each side for its focus scale.
        final double cardWidth = cellWidth - 20;
        final double cardHeight = cardWidth * 1.5;

        return GridView.builder(
          key: const ValueKey<String>('ranking-grid'),
          controller: _gridScrollController,
          padding: EdgeInsets.zero,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: RankingScreen._columns,
            crossAxisSpacing: RankingScreen._gap,
            mainAxisSpacing: RankingScreen._gap,
            mainAxisExtent: cardHeight + 20,
          ),
          itemCount: itemCount,
          itemBuilder: (BuildContext context, int index) {
            if (index >= state.items.length) {
              return _LoadMoreCard(
                key: const ValueKey<String>('ranking-load-more'),
                width: cardWidth,
                height: cardHeight,
                label: l10n.errorRetry,
                busy: state.loadingMore,
                onSelect: () => unawaited(
                  ref.read(rankingControllerProvider.notifier).retry(),
                ),
              );
            }

            final SeriesCardDto card = state.items[index];
            return AppleTvFocusCard(
              key: ValueKey<String>('ranking-item-${card.id}'),
              width: cardWidth,
              height: cardHeight,
              imageUrl: card.coverUrl,
              title: card.title,
              subtitle: card.score,
              badge: card.badge.isEmpty ? null : card.badge,
              rank: index + 1,
              // Reaching 3 rows before the bottom pulls the next page early.
              onFocused: index >= state.items.length - RankingScreen._columns * 3
                  ? () {
                      final RankingState current = ref.read(
                        rankingControllerProvider,
                      );
                      if (current.loadingMore ||
                          !current.hasMore ||
                          current.loadMoreError != null) {
                        return;
                      }
                      unawaited(
                        ref.read(rankingControllerProvider.notifier).loadMore(),
                      );
                    }
                  : null,
              onSelect: () => context.push('/detail/${card.id}'),
            );
          },
        );
      },
    );
  }
}

/// Segmented board pill; the selected board is filled, the focused one rimmed.
class _BoardPill extends StatefulWidget {
  const _BoardPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelect,
    this.compact = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelect;
  final bool compact;

  @override
  State<_BoardPill> createState() => _BoardPillState();
}

class _BoardPillState extends State<_BoardPill> {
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
    final RedfruitTokens tokens = RedfruitTokens.of(context);
    final bool disableAnimations = MediaQuery.disableAnimationsOf(context);
    final double height = widget.compact ? 34 : 38;

    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) {
        setState(() => _focused = focused);
        if (focused && mounted) {
          unawaited(
            Scrollable.ensureVisible(
              context,
              alignment: 0.5,
              duration: disableAnimations
                  ? Duration.zero
                  : const Duration(milliseconds: 140),
            ),
          );
        }
      },
      child: GestureDetector(
        onTap: () {
          _node.requestFocus();
          widget.onSelect();
        },
        child: AnimatedContainer(
          duration: disableAnimations
              ? Duration.zero
              : const Duration(milliseconds: 140),
          height: height,
          padding: EdgeInsets.symmetric(horizontal: widget.compact ? 14 : 16),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: widget.selected ? tokens.bgElevated : Colors.transparent,
            borderRadius: BorderRadius.circular(height / 2),
            border: Border.all(
              color: _focused ? tokens.focusRim : tokens.separator,
              width: _focused ? 2 : 1,
            ),
          ),
          child: Text(
            widget.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: RedfruitTokens.tvLabelMedium,
              fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w500,
              color: widget.selected
                  ? tokens.labelPrimary
                  : tokens.labelSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// The pagination tile that closes the grid.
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
  final VoidCallback onSelect;

  @override
  State<_LoadMoreCard> createState() => _LoadMoreCardState();
}

class _LoadMoreCardState extends State<_LoadMoreCard> {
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
    final RedfruitTokens tokens = RedfruitTokens.of(context);

    return Padding(
      padding: const EdgeInsets.all(10),
      child: Focus(
        focusNode: _node,
        onKeyEvent: _onKey,
        onFocusChange: (bool focused) => setState(() => _focused = focused),
        child: GestureDetector(
          onTap: () {
            _node.requestFocus();
            widget.onSelect();
          },
          child: Container(
            width: widget.width,
            height: widget.height,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: tokens.bgGrouped,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: _focused ? tokens.focusRim : tokens.separator,
                width: _focused ? 2 : 1,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  widget.busy
                      ? Icons.hourglass_bottom_rounded
                      : Icons.expand_more_rounded,
                  size: 26,
                  color: tokens.labelSecondary,
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    widget.label,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: RedfruitTokens.tvLabelMedium,
                      fontWeight: FontWeight.w500,
                      color: tokens.labelPrimary,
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

/// Centred loading / empty / error note with an optional call-to-action.
class _CenteredNote extends StatelessWidget {
  const _CenteredNote({
    required this.icon,
    required this.text,
    this.actionKey,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String text;
  final ValueKey<String>? actionKey;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final RedfruitTokens tokens = RedfruitTokens.of(context);
    final String? label = actionLabel;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 34, color: tokens.labelTertiary),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: tokens.labelPrimary,
            ),
          ),
          if (label != null && onAction != null) ...<Widget>[
            const SizedBox(height: 16),
            _ActionButton(key: actionKey, label: label, onSelect: onAction!),
          ],
        ],
      ),
    );
  }
}

/// One focusable action pill.
class _ActionButton extends StatefulWidget {
  const _ActionButton({super.key, required this.label, required this.onSelect});

  final String label;
  final VoidCallback onSelect;

  @override
  State<_ActionButton> createState() => _ActionButtonState();
}

class _ActionButtonState extends State<_ActionButton> {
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
    final RedfruitTokens tokens = RedfruitTokens.of(context);

    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: (bool focused) => setState(() => _focused = focused),
      child: GestureDetector(
        onTap: () {
          _node.requestFocus();
          widget.onSelect();
        },
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: tokens.accent,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: _focused ? tokens.focusRim : Colors.transparent,
              width: 2,
            ),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: RedfruitTokens.tvLabelLarge,
              fontWeight: FontWeight.w500,
              color: tokens.accentOnFill,
            ),
          ),
        ),
      ),
    );
  }
}
