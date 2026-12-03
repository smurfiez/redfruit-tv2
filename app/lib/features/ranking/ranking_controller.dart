// SPDX-License-Identifier: GPL-3.0-only
// Ranking boards: board switching, pagination and retry over Bridge.ranking.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../di.dart';

/// Ranking content ids published by the upstream `cell_selector` (verified
/// live 2026-12-02). Each pill selects one content dimension; the upstream
/// serves that content's default board (推荐榜). `selected_items` must be one
/// of these server ids — the old string slugs (`hot-drama`/`real`/...) were
/// ignored, so every board collapsed to the default list.
enum RankingBoard {
  all('all'),
  real('human'),
  comic('comic_series_rank'),
  ai('ai_playlet');

  const RankingBoard(this.slug);

  /// Exact slug sent to `Bridge.ranking`.
  final String slug;
}

/// Immutable snapshot of one ranking board.
@immutable
class RankingState {
  const RankingState({
    this.board = 'all',
    this.subBoard,
    this.outerBoards = const <RankBoardDto>[],
    this.innerBoards = const <RankBoardDto>[],
    this.items = const <SeriesCardDto>[],
    this.page = 0,
    this.hasMore = true,
    this.loading = false,
    this.loadingMore = false,
    this.error,
    this.loadMoreError,
  });

  /// Outer content id currently shown (e.g. `all`, `human`, `comic_series_rank`).
  final String board;

  /// Selected inner board id under [board], or `null` for server default.
  final String? subBoard;

  /// Server-published outer content rows; empty falls back to [RankingBoard].
  final List<RankBoardDto> outerBoards;

  /// Server-published inner boards for [board]; empty hides the second row.
  final List<RankBoardDto> innerBoards;

  /// Poster cards of every page loaded so far.
  final List<SeriesCardDto> items;

  /// Highest page loaded; `0` before the first answer.
  final int page;

  /// `Bridge.ranking` reported another page.
  final bool hasMore;

  /// The first page is in flight (board switch or retry).
  final bool loading;

  /// A follow-up page is in flight.
  final bool loadingMore;

  /// The first page failed.
  final Object? error;

  /// A follow-up page failed; the trail card becomes a retry.
  final Object? loadMoreError;

  RankingState copyWith({
    String? board,
    String? subBoard,
    bool clearSubBoard = false,
    List<RankBoardDto>? outerBoards,
    List<RankBoardDto>? innerBoards,
    List<SeriesCardDto>? items,
    int? page,
    bool? hasMore,
    bool? loading,
    bool? loadingMore,
    Object? error,
    Object? loadMoreError,
    bool clearError = false,
    bool clearLoadMoreError = false,
  }) {
    return RankingState(
      board: board ?? this.board,
      subBoard: clearSubBoard ? null : (subBoard ?? this.subBoard),
      outerBoards: outerBoards ?? this.outerBoards,
      innerBoards: innerBoards ?? this.innerBoards,
      items: items ?? this.items,
      page: page ?? this.page,
      hasMore: hasMore ?? this.hasMore,
      loading: loading ?? this.loading,
      loadingMore: loadingMore ?? this.loadingMore,
      error: clearError ? null : (error ?? this.error),
      loadMoreError: clearLoadMoreError
          ? null
          : (loadMoreError ?? this.loadMoreError),
    );
  }
}

/// Loads board entries page by page and survives board switches mid-flight.
class RankingController extends StateNotifier<RankingState> {
  RankingController(this._bridge) : super(const RankingState(loading: true)) {
    unawaited(_loadFirstPage(fetchSelector: true));
  }

  final Bridge _bridge;
  int _generation = 0;

  static String? _selectedInnerId(
    List<RankBoardDto> inner,
    String? preferred,
  ) {
    if (inner.isEmpty) return null;
    if (preferred != null && inner.any((RankBoardDto b) => b.id == preferred)) {
      return preferred;
    }
    final RankBoardDto selected = inner.firstWhere(
      (RankBoardDto b) => b.selected,
      orElse: () => inner.first,
    );
    return selected.id.isEmpty ? null : selected.id;
  }

  Future<void> _loadFirstPage({required bool fetchSelector}) async {
    final int gen = ++_generation;
    final String board = state.board;
    String? subBoard = state.subBoard;
    state = state.copyWith(
      items: const <SeriesCardDto>[],
      page: 0,
      hasMore: true,
      loading: true,
      loadingMore: false,
      clearError: true,
      clearLoadMoreError: true,
    );

    if (fetchSelector) {
      try {
        final RankSelectorDto selector = await _bridge.rankingBoards(
          outer: board,
        );
        if (!mounted || gen != _generation) return;
        if (selector.outer.isNotEmpty) {
          subBoard = _selectedInnerId(selector.inner, subBoard);
          state = state.copyWith(
            outerBoards: selector.outer,
            innerBoards: selector.inner,
            subBoard: subBoard,
            clearSubBoard: subBoard == null,
          );
        } else {
          subBoard = null;
          state = state.copyWith(
            outerBoards: const <RankBoardDto>[],
            innerBoards: const <RankBoardDto>[],
            clearSubBoard: true,
          );
        }
      } catch (_) {
        // Degrade gracefully to the default outer pills if selector lookup fails.
        if (!mounted || gen != _generation) return;
        if (state.outerBoards.isEmpty) {
          subBoard = null;
          state = state.copyWith(
            innerBoards: const <RankBoardDto>[],
            clearSubBoard: true,
          );
        }
      }
    }

    try {
      final CatalogPageDto page = await _bridge.ranking(
        board: board,
        subBoard: subBoard,
        page: 1,
      );
      if (!mounted || gen != _generation) return;
      state = state.copyWith(
        items: page.items,
        page: page.page,
        hasMore: page.hasMore,
        loading: false,
      );
    } catch (error) {
      if (!mounted || gen != _generation) return;
      state = state.copyWith(loading: false, error: error);
    }
  }

  /// Appends the next page; a no-op while a request is in flight or at the end.
  Future<void> loadMore() async {
    if (state.loading || state.loadingMore || !state.hasMore) return;
    final int gen = _generation;
    final String board = state.board;
    final String? subBoard = state.subBoard;
    final int nextPage = state.page + 1;
    state = state.copyWith(loadingMore: true, clearLoadMoreError: true);
    try {
      final CatalogPageDto page = await _bridge.ranking(
        board: board,
        subBoard: subBoard,
        page: nextPage,
      );
      if (!mounted || gen != _generation) return;
      final Set<String> known = state.items
          .map((SeriesCardDto card) => card.id)
          .toSet();
      final List<SeriesCardDto> appended = page.items
          .where((SeriesCardDto card) => known.add(card.id))
          .toList(growable: false);
      // Upstream carries no usable `page` echo, so the requested page — not
      // the echoed one — must advance the cursor, or page 2 is re-fetched
      // forever. A duplicate-only page that upstream calls final is the end.
      final bool endOfList =
          appended.isEmpty && (!page.hasMore || page.items.isEmpty);
      state = state.copyWith(
        items: <SeriesCardDto>[...state.items, ...appended],
        page: nextPage,
        hasMore: endOfList ? false : page.hasMore,
        loadingMore: false,
      );
    } catch (error) {
      if (!mounted || gen != _generation) return;
      state = state.copyWith(loadingMore: false, loadMoreError: error);
    }
  }

  /// Switches the outer content row, refreshes its inner boards, and reloads.
  void selectOuterBoard(String boardId) {
    if (boardId == state.board) return;
    state = RankingState(
      board: boardId,
      outerBoards: state.outerBoards,
      loading: true,
    );
    unawaited(_loadFirstPage(fetchSelector: true));
  }

  /// Switches the inner board under the active outer content row and reloads.
  void selectInnerBoard(String subBoardId) {
    if (subBoardId == state.subBoard) return;
    state = RankingState(
      board: state.board,
      subBoard: subBoardId,
      outerBoards: state.outerBoards,
      innerBoards: state.innerBoards,
      loading: true,
    );
    unawaited(_loadFirstPage(fetchSelector: false));
  }

  /// Convenience wrapper for the fallback [RankingBoard] enum.
  void selectBoard(RankingBoard board) => selectOuterBoard(board.slug);

  /// Repeats whichever request failed.
  Future<void> retry() async {
    if (state.items.isEmpty) {
      return _loadFirstPage(fetchSelector: state.outerBoards.isEmpty);
    }
    return loadMore();
  }
}

/// One controller per ranking screen. Kept alive across tab switches so
/// returning to Rankings preserves the loaded boards and grid without
/// refetching (matches homeControllerProvider / discoverControllerProvider).
final rankingControllerProvider =
    StateNotifierProvider<RankingController, RankingState>(
      (ref) => RankingController(ref.watch(bridgeProvider)),
    );
