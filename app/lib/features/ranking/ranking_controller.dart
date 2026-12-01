// SPDX-License-Identifier: GPL-3.0-only
// Ranking boards: board switching, pagination and retry over Bridge.ranking.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../di.dart';

/// The four boards the Rust engine's `RankBoard::from_slug` accepts.
enum RankingBoard {
  all('hot-drama'),
  real('real'),
  comic('comic'),
  ai('ai');

  const RankingBoard(this.slug);

  /// Exact slug sent to `Bridge.ranking`.
  final String slug;
}

/// Immutable snapshot of one ranking board.
@immutable
class RankingState {
  const RankingState({
    this.board = RankingBoard.all,
    this.items = const <SeriesCardDto>[],
    this.page = 0,
    this.hasMore = true,
    this.loading = false,
    this.loadingMore = false,
    this.error,
    this.loadMoreError,
  });

  /// The board currently shown.
  final RankingBoard board;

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
    RankingBoard? board,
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
    unawaited(_loadFirstPage());
  }

  final Bridge _bridge;

  Future<void> _loadFirstPage() async {
    final RankingBoard board = state.board;
    state = state.copyWith(
      items: const <SeriesCardDto>[],
      page: 0,
      hasMore: true,
      loading: true,
      loadingMore: false,
      clearError: true,
      clearLoadMoreError: true,
    );
    try {
      final CatalogPageDto page = await _bridge.ranking(
        board: board.slug,
        page: 1,
      );
      if (!mounted || state.board != board) return;
      state = state.copyWith(
        items: page.items,
        page: page.page,
        hasMore: page.hasMore,
        loading: false,
      );
    } catch (error) {
      if (!mounted || state.board != board) return;
      state = state.copyWith(loading: false, error: error);
    }
  }

  /// Appends the next page; a no-op while a request is in flight or at the end.
  Future<void> loadMore() async {
    if (state.loading || state.loadingMore || !state.hasMore) return;
    final RankingBoard board = state.board;
    final int nextPage = state.page + 1;
    state = state.copyWith(loadingMore: true, clearLoadMoreError: true);
    try {
      final CatalogPageDto page = await _bridge.ranking(
        board: board.slug,
        page: nextPage,
      );
      if (!mounted || state.board != board) return;
      state = state.copyWith(
        items: <SeriesCardDto>[...state.items, ...page.items],
        page: page.page,
        hasMore: page.hasMore,
        loadingMore: false,
      );
    } catch (error) {
      if (!mounted || state.board != board) return;
      state = state.copyWith(loadingMore: false, loadMoreError: error);
    }
  }

  /// Resets items and page to 1, then reloads.
  void selectBoard(RankingBoard board) {
    if (board == state.board) return;
    state = RankingState(board: board, loading: true);
    unawaited(_loadFirstPage());
  }

  /// Repeats whichever request failed.
  Future<void> retry() async {
    if (state.items.isEmpty) return _loadFirstPage();
    return loadMore();
  }
}

/// One controller per ranking screen; disposed with the screen.
final rankingControllerProvider =
    StateNotifierProvider.autoDispose<RankingController, RankingState>(
      (ref) => RankingController(ref.watch(bridgeProvider)),
    );
