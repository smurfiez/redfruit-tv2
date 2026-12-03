// SPDX-License-Identifier: GPL-3.0-only
// Search state machine: debounced suggestions, recent queries and result pages.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../data/database.dart';
import '../../di.dart';

/// Immutable snapshot of everything the search surface renders.
@immutable
class SearchState {
  const SearchState({
    this.query = '',
    this.submittedQuery,
    this.suggestions = const <String>[],
    this.recent = const <String>[],
    this.results = const <SeriesCardDto>[],
    this.page = 1,
    this.loading = false,
    this.loadingMore = false,
    this.hasMore = false,
    this.error,
  });

  /// The text currently shown in the search box.
  final String query;

  /// The query whose results are on screen (and what `retry` repeats).
  final String? submittedQuery;

  /// Live autocomplete chips from `Bridge.suggest`.
  final List<String> suggestions;

  /// Drift `search_history`, newest first.
  final List<String> recent;

  /// Cards of the last successful search.
  final List<SeriesCardDto> results;

  /// Page of the last successful search.
  final int page;

  /// A search request is in flight.
  final bool loading;

  /// A follow-up result page is in flight.
  final bool loadingMore;

  /// `Bridge.search` reported another page for [submittedQuery].
  final bool hasMore;

  /// The last search failed.
  final Object? error;

  /// Whether a query has been submitted at least once.
  bool get hasSubmitted => submittedQuery != null;

  /// A successful search that legitimately returned nothing.
  bool get isEmptyResult =>
      hasSubmitted && !loading && error == null && results.isEmpty;

  SearchState copyWith({
    String? query,
    String? submittedQuery,
    List<String>? suggestions,
    List<String>? recent,
    List<SeriesCardDto>? results,
    int? page,
    bool? loading,
    bool? loadingMore,
    bool? hasMore,
    Object? error,
    bool clearError = false,
    bool clearSubmittedQuery = false,
  }) {
    return SearchState(
      query: query ?? this.query,
      submittedQuery: clearSubmittedQuery
          ? null
          : (submittedQuery ?? this.submittedQuery),
      suggestions: suggestions ?? this.suggestions,
      recent: recent ?? this.recent,
      results: results ?? this.results,
      page: page ?? this.page,
      loading: loading ?? this.loading,
      loadingMore: loadingMore ?? this.loadingMore,
      hasMore: hasMore ?? this.hasMore,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// Owns the query text, the debounce timer and the catalog round trip.
///
/// Named `SearchQueryController` to stay clear of Flutter's `SearchController`.
class SearchQueryController extends StateNotifier<SearchState> {
  SearchQueryController(this._bridge, this._database)
    : super(const SearchState()) {
    unawaited(_loadRecent());
  }

  /// Quiet period before `Bridge.suggest` is asked for fresh chips.
  static const Duration suggestDebounce = Duration(milliseconds: 250);

  final Bridge _bridge;
  final AppDatabase _database;

  Timer? _debounce;
  int _suggestSeq = 0;

  Future<void> _loadRecent() async {
    try {
      final List<String> recent = await _database.recentSearches();
      if (!mounted) return;
      state = state.copyWith(recent: recent);
    } catch (_) {
      // History is a convenience: a storage failure must never block search.
    }
  }

  /// Appends exactly one character to the query and re-arms the debounce.
  void appendChar(String char) {
    if (char.isEmpty) return;
    _setQuery(state.query + char);
  }

  /// Removes exactly one character from the query.
  void backspace() {
    final query = state.query;
    if (query.isEmpty) return;
    _setQuery(query.substring(0, query.length - 1));
  }

  /// Empties the query, the suggestions and the result grid.
  void clearQuery() {
    _debounce?.cancel();
    _suggestSeq++;
    state = SearchState(recent: state.recent);
  }

  /// Replaces the query with [value] (phone input, recent chip, ...).
  void setQuery(String value) => _setQuery(value);

  void _setQuery(String value) {
    _debounce?.cancel();
    if (value.trim().isEmpty) {
      _suggestSeq++;
      state = SearchState(query: value, recent: state.recent);
      return;
    }
    state = state.copyWith(query: value);
    final int seq = ++_suggestSeq;
    _debounce = Timer(
      suggestDebounce,
      () => unawaited(_fetchSuggestions(value.trim(), seq)),
    );
  }

  Future<void> _fetchSuggestions(String query, int seq) async {
    try {
      final List<String> items = await _bridge.suggest(query: query);
      if (!mounted || seq != _suggestSeq) return;
      state = state.copyWith(suggestions: items);
    } catch (_) {
      if (!mounted || seq != _suggestSeq) return;
      state = state.copyWith(suggestions: const <String>[]);
    }
  }

  /// Records [query], fetches page 1 and replaces the result grid.
  ///
  /// [query] defaults to the text currently in the box, so the D-pad `Search`
  /// key and a chip tap share one code path.
  Future<void> submit({String? query}) async {
    final String text = (query ?? state.query).trim();
    if (text.isEmpty) return;
    _debounce?.cancel();
    _suggestSeq++;
    state = state.copyWith(
      query: text,
      submittedQuery: text,
      results: const <SeriesCardDto>[],
      page: 1,
      loading: true,
      loadingMore: false,
      hasMore: false,
      clearError: true,
    );
    try {
      await _database.recordSearch(text);
      final CatalogPageDto page = await _bridge.search(query: text, page: 1);
      if (!mounted || state.submittedQuery != text) return;
      state = state.copyWith(
        results: page.items,
        page: page.page,
        loading: false,
        hasMore: page.hasMore,
        clearError: true,
      );
      // Upstream caps short queries at a handful of cards; when page 1 came
      // back with more pages available, pull page 2 immediately so the first
      // screen fills beyond the sparse initial batch.
      if (page.hasMore &&
          page.items.isNotEmpty &&
          page.items.length < 12 &&
          state.submittedQuery == text) {
        unawaited(loadMore());
      }
      await _loadRecent();
    } catch (error) {
      if (!mounted || state.submittedQuery != text) return;
      state = state.copyWith(loading: false, error: error);
    }
  }

  /// Appends the next result page for the query already on screen.
  ///
  /// No-op while a request is in flight or when the last page was reached, so
  /// the phone grid can call it from a scroll listener without guarding.
  Future<void> loadMore() async {
    final String? text = state.submittedQuery;
    if (text == null) return;
    if (state.loading || state.loadingMore || !state.hasMore) return;
    // Upstream echoes no trustworthy `page`, so the requested page — not the
    // echoed one — must advance, or the same page is re-fetched forever.
    final int nextPage = state.page + 1;
    state = state.copyWith(loadingMore: true, clearError: true);
    try {
      final CatalogPageDto page = await _bridge.search(
        query: text,
        page: nextPage,
      );
      if (!mounted || state.submittedQuery != text) return;
      final Set<String> known = state.results
          .map((SeriesCardDto card) => card.id)
          .toSet();
      final List<SeriesCardDto> appended = page.items
          .where((SeriesCardDto card) => known.add(card.id))
          .toList(growable: false);
      // A duplicate-only page means the well is dry regardless of `has_more`.
      state = state.copyWith(
        results: <SeriesCardDto>[...state.results, ...appended],
        page: nextPage,
        loadingMore: false,
        hasMore: appended.isEmpty ? false : page.hasMore,
      );
    } catch (error) {
      if (!mounted || state.submittedQuery != text) return;
      state = state.copyWith(loadingMore: false, error: error);
    }
  }

  /// Wipes the Drift search history and the recent chips in one step.
  Future<void> clearRecent() async {
    try {
      await _database.clearSearchHistory();
    } catch (_) {
      // Storage is a convenience: the chips are cleared in memory regardless.
    }
    if (!mounted) return;
    state = state.copyWith(recent: const <String>[]);
  }

  /// Repeats the last submitted query on the same page.
  Future<void> retry() => submit(query: state.submittedQuery ?? state.query);

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }
}

/// One controller per search screen; disposed with the screen.
final searchControllerProvider =
    StateNotifierProvider.autoDispose<SearchQueryController, SearchState>(
      (ref) => SearchQueryController(
        ref.watch(bridgeProvider),
        ref.watch(databaseProvider),
      ),
    );
