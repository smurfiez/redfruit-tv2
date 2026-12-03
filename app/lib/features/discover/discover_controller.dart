// SPDX-License-Identifier: GPL-3.0-only
// Discover catalog state: category tabs, topic filters and the paged grid.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../di.dart';

/// Lifecycle of the current category page.
enum DiscoverStatus { loading, ready, error }

/// Fallback genre filters shown when the upstream category endpoint returns
/// no server-defined `topics` (merged with tags extracted from loaded cards).
const List<String> defaultDiscoverGenres = <String>[
  '都市',
  '重生',
  '古代',
  '现代',
  '喜剧',
  '甜宠',
  '逆袭',
  '大女主',
  '悬疑',
  '成长',
];

/// Everything the Discover screen renders.
@immutable
class DiscoverState {
  const DiscoverState({
    this.categories = const <CategoryTabDto>[],
    this.categoryId,
    this.topicId,
    this.filtersExpanded = false,
    this.items = const <SeriesCardDto>[],
    this.page = 0,
    this.cursor,
    this.hasMore = false,
    this.status = DiscoverStatus.loading,
    this.loadingMore = false,
    this.loadMoreFailed = false,
    this.errorMessage,
  });

  final List<CategoryTabDto> categories;

  /// Selected category; `null` until the tab list arrives.
  final String? categoryId;

  /// Selected topic inside [categoryId], `null` means "all topics".
  final String? topicId;

  /// Genre chips are folded by default so the poster grid keeps its rows.
  final bool filtersExpanded;

  final List<SeriesCardDto> items;
  final int page;
  final String? cursor;
  final bool hasMore;
  final DiscoverStatus status;
  final bool loadingMore;
  final bool loadMoreFailed;
  final String? errorMessage;

  CategoryTabDto? get category {
    for (final tab in categories) {
      if (tab.id == categoryId) return tab;
    }
    return null;
  }

  /// True when the loaded category carries its own server-side topic chips.
  bool get usesServerTopics => category?.topics.isNotEmpty ?? false;

  /// Topic chips for the filters drawer.
  ///
  /// Server-defined topics win untouched. When upstream returns none, the
  /// chips are derived from the loaded cards' genre tags (most frequent first)
  /// and topped up with [defaultDiscoverGenres] so the drawer is never blank,
  /// even before the first page arrives.
  List<TopicChipDto> get topics {
    final serverTopics = category?.topics;
    if (serverTopics != null && serverTopics.isNotEmpty) return serverTopics;
    final counts = <String, int>{};
    final firstSeen = <String, int>{};
    for (final item in items) {
      for (final tag in item.tags) {
        if (tag.isEmpty) continue;
        if (!counts.containsKey(tag)) firstSeen[tag] = firstSeen.length;
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
    }
    final dynamicTags = counts.keys.toList(growable: false)
      ..sort((String a, String b) {
        final byCount = counts[b]!.compareTo(counts[a]!);
        if (byCount != 0) return byCount;
        return firstSeen[a]!.compareTo(firstSeen[b]!);
      });
    final merged = <String>[...dynamicTags.take(16)];
    for (final genre in defaultDiscoverGenres) {
      if (!merged.contains(genre)) merged.add(genre);
    }
    return merged
        .map((String tag) => TopicChipDto(id: tag, label: tag))
        .toList(growable: false);
  }

  /// Cards the grid renders: server-filtered [items] as-is, or a client-side
  /// genre filter over the already-loaded page when topics are local.
  List<SeriesCardDto> get visibleItems {
    final query = topicId;
    if (query == null || usesServerTopics) return items;
    return items
        .where(
          (SeriesCardDto card) => card.tags.any(
            (String tag) =>
                tag == query || tag.contains(query) || query.contains(tag),
          ),
        )
        .toList(growable: false);
  }

  DiscoverState copyWith({
    List<CategoryTabDto>? categories,
    String? categoryId,
    bool clearCategory = false,
    String? topicId,
    bool clearTopic = false,
    bool? filtersExpanded,
    List<SeriesCardDto>? items,
    int? page,
    String? cursor,
    bool clearCursor = false,
    bool? hasMore,
    DiscoverStatus? status,
    bool? loadingMore,
    bool? loadMoreFailed,
    String? errorMessage,
    bool clearError = false,
  }) {
    return DiscoverState(
      categories: categories ?? this.categories,
      categoryId: clearCategory ? null : (categoryId ?? this.categoryId),
      topicId: clearTopic ? null : (topicId ?? this.topicId),
      filtersExpanded: filtersExpanded ?? this.filtersExpanded,
      items: items ?? this.items,
      page: page ?? this.page,
      cursor: clearCursor ? null : (cursor ?? this.cursor),
      hasMore: hasMore ?? this.hasMore,
      status: status ?? this.status,
      loadingMore: loadingMore ?? this.loadingMore,
      loadMoreFailed: loadMoreFailed ?? this.loadMoreFailed,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiscoverState &&
          listEquals(other.categories, categories) &&
          other.categoryId == categoryId &&
          other.topicId == topicId &&
          other.filtersExpanded == filtersExpanded &&
          listEquals(other.items, items) &&
          other.page == page &&
          other.cursor == cursor &&
          other.hasMore == hasMore &&
          other.status == status &&
          other.loadingMore == loadingMore &&
          other.loadMoreFailed == loadMoreFailed &&
          other.errorMessage == errorMessage;

  @override
  int get hashCode => Object.hash(
        Object.hashAll(categories),
        categoryId,
        topicId,
        filtersExpanded,
        Object.hashAll(items),
        page,
        cursor,
        hasMore,
        status,
        loadingMore,
        loadMoreFailed,
        errorMessage,
      );
}

/// Loads categories, then one filtered page at a time.
///
/// Switching category or topic always resets items, page and cursor before the
/// next page-1 request, and stale answers are dropped by generation id.
class DiscoverController extends StateNotifier<DiscoverState> {
  /// A client-side topic filter must leave at least this many visible cards
  /// (3 full 5-column TV rows) or the grid looks starved and focus stalls.
  static const int _minFilteredVisible = 15;

  /// Bounded auto-fill: at most this many chained pages are pulled for one
  /// sparse filter before the user must scroll (or refocus) to ask for more.
  static const int _maxAutoFillPages = 5;

  /// Consecutive pages that appended zero new cards before `hasMore` is
  /// flipped off, guarding against a server cursor that never advances.
  static const int _maxEmptyAppends = 2;

  DiscoverController(this._ref) : super(const DiscoverState());

  final Ref _ref;

  Bridge get _bridge => _ref.read(bridgeProvider);

  int _generation = 0;
  int _emptyAppendStreak = 0;
  bool _disposed = false;
  bool _attached = false;

  void attach() {
    _disposed = false;
    if (_attached) return;
    _attached = true;
    // Deferred so the first publish never runs inside a widget life-cycle.
    Future<void>.microtask(() {
      if (_disposed) return;
      unawaited(_loadCategories());
    });
  }

  void detach() {
    _disposed = true;
    _attached = false;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _publish(DiscoverState next) {
    if (_disposed) return;
    state = next;
  }

  Future<void> _loadCategories() async {
    _publish(state.copyWith(status: DiscoverStatus.loading, clearError: true));
    List<CategoryTabDto> categories;
    try {
      categories = await _bridge.discoverCategories();
    } catch (error) {
      if (_disposed) return;
      _publish(
        state.copyWith(
          status: DiscoverStatus.error,
          errorMessage: error.toString(),
        ),
      );
      return;
    }
    if (_disposed) return;
    final selected = state.categoryId ??
        (categories.isEmpty ? null : categories.first.id);
    _publish(
      state.copyWith(
        categories: categories,
        categoryId: selected,
        clearCategory: selected == null,
      ),
    );
    if (selected == null) {
      _publish(state.copyWith(status: DiscoverStatus.ready));
      return;
    }
    await _reload();
  }

  /// Reloads page 1 for the current category/topic after resetting the cursor.
  Future<void> _reload() async {
    final categoryId = state.categoryId;
    if (categoryId == null) return;
    final generation = ++_generation;
    _emptyAppendStreak = 0;
    _publish(
      state.copyWith(
        items: const <SeriesCardDto>[],
        page: 1,
        clearCursor: true,
        hasMore: false,
        loadingMore: false,
        loadMoreFailed: false,
        status: DiscoverStatus.loading,
        clearError: true,
      ),
    );
    try {
      final page = await _bridge.discoverFeed(
        categoryId: categoryId,
        topicId: state.topicId,
        page: 1,
        cursor: null,
      );
      if (_disposed || generation != _generation) return;
      _publish(
        state.copyWith(
          items: page.items,
          page: 1,
          cursor: page.nextCursor,
          clearCursor: page.nextCursor == null,
          hasMore: page.hasMore,
          status: DiscoverStatus.ready,
        ),
      );
    } catch (error) {
      if (_disposed || generation != _generation) return;
      _publish(
        state.copyWith(
          status: DiscoverStatus.error,
          errorMessage: error.toString(),
        ),
      );
    }
  }

  /// Switches tab and reloads from page 1; topics belong to their category.
  Future<void> selectCategory(String categoryId) async {
    _publish(
      state.copyWith(
        categoryId: categoryId,
        clearTopic: true,
      ),
    );
    await _reload();
  }

  /// Picks a topic (or `null` for all topics).
  ///
  /// Server topics re-query page 1; local genre tags filter the loaded page
  /// client-side, pulling another page when the filter leaves the grid sparse.
  Future<void> selectTopic(String? topicId) async {
    if (state.topicId == topicId) return;
    _publish(
      state.copyWith(topicId: topicId, clearTopic: topicId == null),
    );
    if (state.usesServerTopics) {
      await _reload();
      return;
    }
    if (!state.usesServerTopics &&
        topicId != null &&
        state.visibleItems.length < _minFilteredVisible &&
        state.hasMore &&
        !state.loadingMore) {
      unawaited(loadMore(autoFillDepth: 0));
    }
  }

  void toggleFilters() =>
      _publish(state.copyWith(filtersExpanded: !state.filtersExpanded));

  /// Fetches the next page, keeping the cursor returned by the previous one.
  ///
  /// While a client-side topic filter leaves the grid sparse
  /// ([_minFilteredVisible] visible cards), further pages are chained
  /// automatically — but never more than [_maxAutoFillPages] beyond the
  /// triggering call, so the loop is always bounded.
  Future<void> loadMore({int autoFillDepth = 0}) async {
    final categoryId = state.categoryId;
    if (categoryId == null) return;
    if (state.status != DiscoverStatus.ready) return;
    if (!state.hasMore || state.loadingMore) return;
    final generation = _generation;
    final nextPage = state.page + 1;
    _publish(state.copyWith(loadingMore: true, loadMoreFailed: false));
    try {
      final page = await _bridge.discoverFeed(
        categoryId: categoryId,
        topicId: state.topicId,
        page: nextPage,
        cursor: state.cursor,
      );
      if (_disposed || generation != _generation) return;
      final known = state.items.map((SeriesCardDto card) => card.id).toSet();
      final appended = page.items
          .where((SeriesCardDto card) => known.add(card.id))
          .toList(growable: false);
      _emptyAppendStreak = appended.isEmpty ? _emptyAppendStreak + 1 : 0;
      final stuckCursor = _emptyAppendStreak >= _maxEmptyAppends;
      _publish(
        state.copyWith(
          items: <SeriesCardDto>[...state.items, ...appended],
          page: nextPage,
          cursor: page.nextCursor,
          clearCursor: page.nextCursor == null,
          hasMore: stuckCursor ? false : page.hasMore,
          loadingMore: false,
        ),
      );
      // Sparse local genre filter: keep pulling until the filtered grid is
      // no longer starved (bounded by _maxAutoFillPages per triggering call).
      if (state.topicId != null &&
          !state.usesServerTopics &&
          state.hasMore &&
          state.visibleItems.length < _minFilteredVisible &&
          autoFillDepth < _maxAutoFillPages) {
        unawaited(loadMore(autoFillDepth: autoFillDepth + 1));
      }
    } catch (_) {
      if (_disposed || generation != _generation) return;
      _publish(state.copyWith(loadingMore: false, loadMoreFailed: true));
    }
  }

  /// Tops the grid up when it does not yet fill the viewport, so a short
  /// first page or a sparse filter never dead-ends focus at the bottom.
  Future<void> ensureViewportFilled() {
    if (state.status != DiscoverStatus.ready) return Future<void>.value();
    if (!state.hasMore || state.loadingMore || state.loadMoreFailed) {
      return Future<void>.value();
    }
    return loadMore();
  }

  /// Paginates automatically once focus reaches within 5 rows of the bottom,
  /// or as soon as the grid is small enough that focus could stall.
  void onCardFocused(int index, int columns) {
    if (state.status != DiscoverStatus.ready) return;
    if (!state.hasMore || state.loadingMore || state.loadMoreFailed) return;
    final int count = state.visibleItems.length;
    if (index < count - columns * 5 && count > columns * 4) return;
    unawaited(loadMore());
  }

  /// Retries whatever failed: the tab list, page 1, or the manual load-more.
  Future<void> retry() async {
    if (state.categories.isEmpty) {
      await _loadCategories();
      return;
    }
    if (state.loadMoreFailed) {
      _publish(state.copyWith(loadMoreFailed: false));
      await loadMore();
      return;
    }
    await _reload();
  }
}

/// Discover screen state; created once per screen and detached on dispose.
final discoverControllerProvider =
    StateNotifierProvider<DiscoverController, DiscoverState>(
  (Ref ref) => DiscoverController(ref),
);
