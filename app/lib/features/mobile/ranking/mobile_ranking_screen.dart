// SPDX-License-Identifier: GPL-3.0-only
// Phone Rankings: two board rails over a podium plus a ranked poster grid.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/bridge.dart';
import '../../../core/haptics.dart';
import '../../../design/mobile/mobile_poster_card.dart';
import '../../../design/theme_tokens.dart';
import '../../../l10n/app_localizations.dart';
import '../../home/home_hero_card.dart';
import '../../ranking/ranking_controller.dart';

/// The Rankings branch of the phone shell.
class MobileRankingScreen extends ConsumerStatefulWidget {
  const MobileRankingScreen({super.key});

  @override
  ConsumerState<MobileRankingScreen> createState() =>
      _MobileRankingScreenState();
}

class _MobileRankingScreenState extends ConsumerState<MobileRankingScreen> {
  /// Distance from the end of the list that triggers the next page.
  static const double _loadMoreThreshold = 400;

  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  RankingController get _controller =>
      ref.read(rankingControllerProvider.notifier);

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    if (position.maxScrollExtent - position.pixels > _loadMoreThreshold) return;
    final RankingState state = ref.read(rankingControllerProvider);
    if (state.loading || state.loadingMore || !state.hasMore) return;
    unawaited(_controller.loadMore());
  }

  /// Deferred check so a short page still paginates without a scroll gesture.
  bool _loadMoreScheduled = false;

  void _scheduleLoadMoreIfNeeded(int index, int count) {
    if (index < count - 3 || _loadMoreScheduled) return;
    _loadMoreScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadMoreScheduled = false;
      if (!mounted) return;
      _onScroll();
    });
  }

  void _selectOuter(String id) {
    AppHaptics.selection();
    _controller.selectOuterBoard(id);
  }

  void _selectInner(String id) {
    AppHaptics.selection();
    _controller.selectInnerBoard(id);
  }

  void _openDetail(SeriesCardDto card) {
    AppHaptics.light();
    context.push('/detail/${card.id}');
  }

  @override
  Widget build(BuildContext context) {
    final RankingState state = ref.watch(rankingControllerProvider);
    final tokens = RedfruitTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final items = state.items;

    return Scaffold(
      backgroundColor: tokens.bgBase,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _RankingHeader(
              title: l10n.navRankings,
              state: state,
              onSelectOuter: _selectOuter,
              onSelectInner: _selectInner,
            ),
            Expanded(
              child: RefreshIndicator(
                color: tokens.accent,
                backgroundColor: tokens.bgElevated,
                onRefresh: _controller.retry,
                child: CustomScrollView(
                  key: const ValueKey<String>('mobile-ranking-scroll'),
                  controller: _scroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: <Widget>[
                    if (state.loading && items.isEmpty)
                      const SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (state.error != null && items.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: _RankingNote(
                          title: l10n.errorTitle,
                          body: state.error.toString(),
                          actionLabel: l10n.errorRetry,
                          actionKey: const ValueKey<String>(
                            'mobile-ranking-retry',
                          ),
                          onAction: () => unawaited(_controller.retry()),
                        ),
                      )
                    else if (items.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: _RankingNote(title: l10n.commonEmpty),
                      )
                    else ...<Widget>[
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                        sliver: SliverList(
                          delegate: SliverChildBuilderDelegate((
                            BuildContext context,
                            int index,
                          ) {
                            final SeriesCardDto card = items[index];
                            _scheduleLoadMoreIfNeeded(
                              index,
                              items.length < 3 ? items.length : 3,
                            );
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: _PodiumCard(
                                key: ValueKey<String>(
                                  'mobile-ranking-podium-${card.id}',
                                ),
                                card: card,
                                rank: index + 1,
                                onTap: () => _openDetail(card),
                              ),
                            );
                          }, childCount: items.length < 3 ? items.length : 3),
                        ),
                      ),
                      if (items.length > 3)
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                          sliver: SliverGrid(
                            key: const ValueKey<String>('mobile-ranking-grid'),
                            gridDelegate:
                                const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 3,
                                  childAspectRatio: 0.56,
                                  crossAxisSpacing: 10,
                                  mainAxisSpacing: 14,
                                ),
                            delegate: SliverChildBuilderDelegate((
                              BuildContext context,
                              int index,
                            ) {
                              final SeriesCardDto card = items[index + 3];
                              _scheduleLoadMoreIfNeeded(
                                index,
                                items.length - 3,
                              );
                              // See MobileDiscoverScreen: the 0.56 cell is
                              // slightly shorter than the poster card needs.
                              return MobilePosterCard(
                                key: ValueKey<String>(
                                  'mobile-ranking-card-${card.id}',
                                ),
                                card: card,
                                rank: index + 4,
                                onTap: () => _openDetail(card),
                              );
                            }, childCount: items.length - 3),
                          ),
                        ),
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            16,
                            18,
                            16,
                            bottomInset + 96,
                          ),
                          child: _TrailingState(
                            loading: state.loadingMore,
                            failed: state.loadMoreError != null,
                            label: l10n.errorRetry,
                            onRetry: () => unawaited(_controller.loadMore()),
                          ),
                        ),
                      ),
                    ],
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

/// Large title plus the outer content rail and the inner board rail.
class _RankingHeader extends StatelessWidget {
  const _RankingHeader({
    required this.title,
    required this.state,
    required this.onSelectOuter,
    required this.onSelectInner,
  });

  final String title;
  final RankingState state;
  final ValueChanged<String> onSelectOuter;
  final ValueChanged<String> onSelectInner;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final outer = state.outerBoards.isNotEmpty
        ? state.outerBoards
        : _fallbackOuterBoards(context, state.board);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.bgBase,
        border: Border(bottom: BorderSide(color: tokens.separator)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text(
              title,
              key: const ValueKey<String>('mobile-ranking-title'),
              style: TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
                color: tokens.labelPrimary,
              ),
            ),
          ),
          _BoardRail(
            children: <Widget>[
              for (final RankBoardDto board in outer)
                _BoardPill(
                  key: ValueKey<String>('mobile-ranking-board-${board.id}'),
                  label: board.label,
                  selected: board.id == state.board,
                  onTap: () => onSelectOuter(board.id),
                ),
            ],
          ),
          if (state.innerBoards.isNotEmpty)
            _BoardRail(
              children: <Widget>[
                for (final RankBoardDto board in state.innerBoards)
                  _BoardPill(
                    key: ValueKey<String>(
                      'mobile-ranking-sub-board-${board.id}',
                    ),
                    label: board.label,
                    selected: board.id == state.subBoard,
                    onTap: () => onSelectInner(board.id),
                    compact: true,
                  ),
              ],
            ),
        ],
      ),
    );
  }

  /// Server selector absent: mirror the legacy enum so the rail is never empty.
  List<RankBoardDto> _fallbackOuterBoards(BuildContext context, String board) {
    final l10n = AppLocalizations.of(context);
    String labelFor(RankingBoard value) {
      switch (value) {
        case RankingBoard.all:
          return l10n.rankingBoardAll;
        case RankingBoard.real:
          return l10n.rankingBoardReal;
        case RankingBoard.comic:
          return l10n.rankingBoardComic;
        case RankingBoard.ai:
          return l10n.rankingBoardAi;
      }
    }

    return <RankBoardDto>[
      for (final RankingBoard value in RankingBoard.values)
        RankBoardDto(
          id: value.slug,
          label: labelFor(value),
          selected: board == value.slug,
        ),
    ];
  }
}

class _BoardRail extends StatelessWidget {
  const _BoardRail({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        children: <Widget>[
          for (int i = 0; i < children.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(width: 8),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _BoardPill extends StatelessWidget {
  const _BoardPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
          alignment: Alignment.center,
          padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 16),
          decoration: BoxDecoration(
            color: selected ? tokens.accent : tokens.bgGrouped,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: selected ? tokens.accent : tokens.separator,
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: compact ? 13 : 14,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? tokens.accentOnFill : tokens.labelSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// Horizontal "featured" card for ranks 1-3: poster left, copy right.
class _PodiumCard extends StatefulWidget {
  const _PodiumCard({
    super.key,
    required this.card,
    required this.rank,
    required this.onTap,
  });

  final SeriesCardDto card;
  final int rank;
  final VoidCallback onTap;

  @override
  State<_PodiumCard> createState() => _PodiumCardState();
}

class _PodiumCardState extends State<_PodiumCard> {
  bool _pressed = false;

  static const List<Color> _metals = <Color>[
    Color(0xFFE8C25A),
    Color(0xFFC9CCD1),
    Color(0xFFC98A5B),
  ];

  Color get _metal => _metals[(widget.rank - 1).clamp(0, 2)];

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final card = widget.card;
    final subtitle = <String>[
      if (card.score != null && card.score!.trim().isNotEmpty)
        '★ ${card.score!.trim()}',
      ...card.tags.take(2),
    ].join(' · ');

    return Semantics(
      container: true,
      button: true,
      label: card.title,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed && !reduceMotion ? 0.98 : 1.0,
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: tokens.bgElevated,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: 84,
                  height: 118,
                  child: Stack(
                    children: <Widget>[
                      Positioned.fill(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: ColoredBox(
                            color: tokens.bgGrouped,
                            child: HomeProxyImage(
                              rawUrl: card.coverUrl,
                              fit: BoxFit.cover,
                              cacheWidth: 240,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 6,
                        left: 6,
                        child: _RankBadge(rank: widget.rank, color: _metal),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        card.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                          color: tokens.labelPrimary,
                        ),
                      ),
                      if (subtitle.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 4),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: tokens.labelSecondary,
                          ),
                        ),
                      ],
                      if (card.synopsis != null &&
                          card.synopsis!.trim().isNotEmpty) ...<Widget>[
                        const SizedBox(height: 6),
                        Text(
                          card.synopsis!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.3,
                            color: tokens.labelTertiary,
                          ),
                        ),
                      ],
                    ],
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

class _RankBadge extends StatelessWidget {
  const _RankBadge({required this.rank, required this.color});

  final int rank;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: ValueKey<String>('mobile-ranking-badge-$rank'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        '#$rank',
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: Color(0xFF1C1C1E),
        ),
      ),
    );
  }
}

class _TrailingState extends StatelessWidget {
  const _TrailingState({
    required this.loading,
    required this.failed,
    required this.label,
    required this.onRetry,
  });

  final bool loading;
  final bool failed;
  final String label;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    if (failed) {
      return SizedBox(
        height: 44,
        child: Center(
          child: TextButton(
            key: const ValueKey<String>('mobile-ranking-load-more'),
            onPressed: onRetry,
            child: Text(label),
          ),
        ),
      );
    }
    if (!loading) return const SizedBox.shrink();
    return SizedBox(
      height: 44,
      child: Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: tokens.accent,
          ),
        ),
      ),
    );
  }
}

class _RankingNote extends StatelessWidget {
  const _RankingNote({
    required this.title,
    this.body,
    this.actionLabel,
    this.actionKey,
    this.onAction,
  });

  final String title;
  final String? body;
  final String? actionLabel;
  final Key? actionKey;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final tokens = RedfruitTokens.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: tokens.labelPrimary,
              ),
            ),
            if (body != null && body!.trim().isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                body!,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, color: tokens.labelSecondary),
              ),
            ],
            if (onAction != null) ...<Widget>[
              const SizedBox(height: 18),
              SizedBox(
                height: 44,
                child: FilledButton(
                  key: actionKey,
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.accent,
                    foregroundColor: tokens.accentOnFill,
                    minimumSize: const Size(44, 44),
                  ),
                  onPressed: onAction,
                  child: Text(actionLabel ?? ''),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
