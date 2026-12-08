// SPDX-License-Identifier: GPL-3.0-only
// Discover catalog state: server-defined filter rows, paged grid and a small
// per-selection cache that makes switching back to a previous filter instant.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../di.dart';

/// Lifecycle of the current filtered page.
enum DiscoverStatus { loading, ready, error }

/// Everything the Discover screen renders.
@immutable
class DiscoverState {
  const DiscoverState({
    this.groups = const <DiscoverFilterGroupDto>[],
    this.selections = const <String, String>{},
    this.filtersExpanded = false,
    this.items = const <SeriesCardDto>[],
    this.page = 0,
    this.cursor,
    this.hasMore = false,
    this.status = DiscoverStatus.loading,
    this.loadingMore = false,
    this.loadMoreFailed = false,
    this.errorMessage,
    this.unmatchedTag,
  });

  /// Server-defined selector rows, in upstream order. `genre` is the top bar,
  /// every other non-empty row becomes a collapsible detail strip.
  final List<DiscoverFilterGroupDto> groups;

  /// `groupType -> optionId` for every active filter; an absent type is "all".
  final Map<String, String> selections;

  /// Whether the detail rows are open. Defaults to collapsed, which
  /// deliberately diverges from upstream `DiscoveryBrowserState.expanded`: the
  /// panel caps at 42% of the viewport (260 dp of 720 dp), which with the genre
  /// bar and summary strip in place pushed the first poster row roughly 44% of
  /// the way down a 720 dp screen. The always-visible toggle chip keeps the
  /// affordance, and an expanding deep link reopens the panel.
  final bool filtersExpanded;

  /// Already server-filtered and deduplicated by `id`.
  final List<SeriesCardDto> items;
  final int page;
  final String? cursor;
  final bool hasMore;
  final DiscoverStatus status;
  final bool loadingMore;
  final bool loadMoreFailed;
  final String? errorMessage;

  /// A deep-linked tag (`/discover?tag=…`) that matches no filter option.
  /// The screen turns this into a `/search?q=` fallback.
  final String? unmatchedTag;

  /// The content-type row that owns the top chip bar.
  DiscoverFilterGroupDto? get genreGroup {
    for (final group in groups) {
      if (group.groupType == 'genre') return group;
    }
    return null;
  }

  /// Every non-genre row that actually has options to show.
  List<DiscoverFilterGroupDto> get detailGroups => groups
      .where(
        (DiscoverFilterGroupDto group) =>
            group.groupType != 'genre' && group.options.isNotEmpty,
      )
      .toList(growable: false);

  String? selectedOption(String groupType) => selections[groupType];

  bool get hasActiveFilters => selections.isNotEmpty;

  /// Label of the chosen option in [groupType], or `null` when unavailable.
  String? selectedOptionLabel(String groupType) {
    final id = selections[groupType];
    if (id == null) return null;
    for (final group in groups) {
      if (group.groupType != groupType) continue;
      for (final option in group.options) {
        if (option.id == id) return option.label;
      }
    }
    return null;
  }

  /// One-line description of the active filters, or [allLabel] when none.
  String summaryText(String allLabel) {
    if (selections.isEmpty) return allLabel;
    final labels = <String>[];
    for (final group in groups) {
      final label = selectedOptionLabel(group.groupType);
      if (label != null) labels.add(label);
    }
    if (labels.isEmpty) return allLabel;
    return labels.join(' · ');
  }

  List<SeriesCardDto> get visibleItems => items;

  DiscoverState copyWith({
    List<DiscoverFilterGroupDto>? groups,
    Map<String, String>? selections,
    bool clearSelections = false,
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
    String? unmatchedTag,
    bool clearUnmatchedTag = false,
  }) {
    return DiscoverState(
      groups: groups ?? this.groups,
      selections: clearSelections
          ? const <String, String>{}
          : (selections ?? this.selections),
      filtersExpanded: filtersExpanded ?? this.filtersExpanded,
      items: items ?? this.items,
      page: page ?? this.page,
      cursor: clearCursor ? null : (cursor ?? this.cursor),
      hasMore: hasMore ?? this.hasMore,
      status: status ?? this.status,
      loadingMore: loadingMore ?? this.loadingMore,
      loadMoreFailed: loadMoreFailed ?? this.loadMoreFailed,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      unmatchedTag:
          clearUnmatchedTag ? null : (unmatchedTag ?? this.unmatchedTag),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiscoverState &&
          listEquals(other.groups, groups) &&
          mapEquals(other.selections, selections) &&
          other.filtersExpanded == filtersExpanded &&
          listEquals(other.items, items) &&
          other.page == page &&
          other.cursor == cursor &&
          other.hasMore == hasMore &&
          other.status == status &&
          other.loadingMore == loadingMore &&
          other.loadMoreFailed == loadMoreFailed &&
          other.errorMessage == errorMessage &&
          other.unmatchedTag == unmatchedTag;

  @override
  int get hashCode => Object.hash(
        Object.hashAll(groups),
        Object.hashAllUnordered(selections.entries),
        filtersExpanded,
        Object.hashAll(items),
        page,
        cursor,
        hasMore,
        status,
        loadingMore,
        loadMoreFailed,
        errorMessage,
        unmatchedTag,
      );
}

/// One cached answer for a canonical selection key.
class _CachedDiscoverEntry {
  const _CachedDiscoverEntry({
    required this.groups,
    required this.items,
    required this.page,
    this.cursor,
    required this.hasMore,
    required this.cachedAt,
  });

  final List<DiscoverFilterGroupDto> groups;
  final List<SeriesCardDto> items;
  final int page;
  final String? cursor;
  final bool hasMore;
  final DateTime cachedAt;
}

/// Loads one filtered page at a time and caches fresh answers by selection.
///
/// Selecting a genre starts from an empty selection map (each content type has
/// its own filter taxonomy); other rows add to the current selection. A fresh
/// cache hit is published immediately, with no spinner and no network call.
class DiscoverController extends StateNotifier<DiscoverState> {
  DiscoverController(this._ref) : super(const DiscoverState());

  /// Freshness window for a cached selection.
  static const Duration cacheTtl = Duration(minutes: 5);

  /// Upper bound on cached selections; the least-recently-used is evicted.
  static const int maxCacheEntries = 24;

  /// Consecutive pages that appended zero new cards before `hasMore` is
  /// flipped off, guarding against a server cursor that never advances.
  static const int _maxEmptyAppends = 2;

  final Ref _ref;

  Bridge get _bridge => _ref.read(bridgeProvider);

  final Map<String, _CachedDiscoverEntry> _cache =
      <String, _CachedDiscoverEntry>{};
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
      unawaited(_reload(forceRefresh: false));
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

  /// Canonical `type=id&type=id` key; order must not affect cache identity.
  String _cacheKey(Map<String, String> selections) {
    final parts = <String>[
      for (final MapEntry<String, String> entry in selections.entries)
        '${entry.key}=${entry.value}',
    ]..sort();
    return parts.join('&');
  }

  _CachedDiscoverEntry? _freshEntry(String key) {
    final entry = _cache.remove(key);
    if (entry == null) return null;
    if (DateTime.now().difference(entry.cachedAt) >= cacheTtl) return null;
    // Re-insert so eviction follows least-recent use.
    _cache[key] = entry;
    return entry;
  }

  void _putCache(String key, _CachedDiscoverEntry entry) {
    _cache.remove(key);
    _cache[key] = entry;
    while (_cache.length > maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  List<SeriesCardDto> _dedupe(List<SeriesCardDto> cards) {
    final seen = <String>{};
    return cards
        .where((SeriesCardDto card) => seen.add(card.id))
        .toList(growable: false);
  }

  List<DiscoverFilterSelectionDto> _selections(
    Map<String, String> selected,
  ) =>
      <DiscoverFilterSelectionDto>[
        for (final MapEntry<String, String> entry in selected.entries)
          DiscoverFilterSelectionDto(
            groupType: entry.key,
            optionId: entry.value,
          ),
      ];

  void _publishCached(
    _CachedDiscoverEntry entry,
    Map<String, String> selections,
  ) {
    _publish(
      state.copyWith(
        selections: selections,
        groups: entry.groups.isNotEmpty ? entry.groups : state.groups,
        items: entry.items,
        page: entry.page,
        cursor: entry.cursor,
        clearCursor: entry.cursor == null,
        hasMore: entry.hasMore,
        status: DiscoverStatus.ready,
        loadingMore: false,
        loadMoreFailed: false,
        clearError: true,
      ),
    );
    _resolvePendingTag();
  }

  /// Group types a deep-linked tag may match, most specific first.
  static const List<String> tagGroupPriority = <String>[
    'genre',
    'category_dim_theme',
    'category_dim_role',
    'category_dim_epoch',
    'gender',
    'online_time',
    'creation_status',
  ];

  String? _pendingTag;

  /// Remembers a deep-linked tag; resolved as soon as the filter taxonomy is
  /// known. Explains the one loading frame before a tag selects a filter.
  void applyTag(String? label) {
    final tag = label?.trim();
    if (tag == null || tag.isEmpty) return;
    _pendingTag = tag;
    _resolvePendingTag();
  }

  /// Selects the filter whose option label equals the pending tag, matching in
  /// [_tagGroupPriority] order. A miss leaves selections alone and publishes
  /// [DiscoverState.unmatchedTag] so the screen can fall back to search.
  void _resolvePendingTag() {
    final tag = _pendingTag;
    if (_disposed || tag == null) return;
    if (state.groups.isEmpty) return;
    final needle = tag.toLowerCase();
    for (final String groupType in tagGroupPriority) {
      for (final DiscoverFilterGroupDto group in state.groups) {
        if (group.groupType != groupType) continue;
        for (final DiscoverFilterOptionDto option in group.options) {
          if (option.label.trim().toLowerCase() != needle) continue;
          _pendingTag = null;
          if (state.unmatchedTag != null) {
            _publish(state.copyWith(clearUnmatchedTag: true));
          }
          unawaited(selectFilter(group.groupType, option.id));
          return;
        }
      }
    }
    _pendingTag = null;
    _publish(state.copyWith(unmatchedTag: tag));
  }

  /// Picks an option (or `null` for "all") in one filter row.
  ///
  /// Genre changes reset every other dimension: content types have independent
  /// taxonomies. A fresh cached answer is shown instantly instead of fetched.
  Future<void> selectFilter(String groupType, String? optionId) async {
    final next = <String, String>{
      if (groupType != 'genre') ...state.selections,
    };
    if (optionId != null) next[groupType] = optionId;
    if (mapEquals(next, state.selections)) return;
    _publish(state.copyWith(selections: next));
    await _reload(selections: next, forceRefresh: false);
  }

  /// Clears every selection, reusing the fresh unfiltered answer if possible.
  Future<void> resetFilters() async {
    if (state.selections.isEmpty) return;
    await _reload(selections: const <String, String>{}, forceRefresh: false);
  }

  /// Re-fetches the current selection, bypassing and replacing the cache.
  Future<void> refresh() => _reload(forceRefresh: true);

  void toggleFilters() =>
      _publish(state.copyWith(filtersExpanded: !state.filtersExpanded));

  /// Opens the detail rows. Used by the deep-link path so an applied tag is
  /// visible instead of folded away in the collapsed panel.
  void expandFilters() {
    if (state.filtersExpanded) return;
    _publish(state.copyWith(filtersExpanded: true));
  }

  Future<void> _reload({
    Map<String, String>? selections,
    required bool forceRefresh,
  }) async {
    final selected = selections ?? state.selections;
    final key = _cacheKey(selected);
    if (!forceRefresh) {
      final cached = _freshEntry(key);
      if (cached != null) {
        _publishCached(cached, selected);
        return;
      }
    }
    final generation = ++_generation;
    _emptyAppendStreak = 0;
    _publish(
      state.copyWith(
        selections: selected,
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
      final page = await _bridge.discoverFiltered(
        selections: _selections(selected),
        page: 1,
        cursor: null,
        forceRefresh: forceRefresh,
      );
      if (_disposed || generation != _generation) return;
      final items = _dedupe(page.items);
      final groups = page.groups.isNotEmpty ? page.groups : state.groups;
      _putCache(
        key,
        _CachedDiscoverEntry(
          groups: groups,
          items: items,
          page: 1,
          cursor: page.nextCursor,
          hasMore: page.hasMore,
          cachedAt: DateTime.now(),
        ),
      );
      _publish(
        state.copyWith(
          groups: groups,
          items: items,
          page: 1,
          cursor: page.nextCursor,
          clearCursor: page.nextCursor == null,
          hasMore: page.hasMore,
          status: DiscoverStatus.ready,
        ),
      );
      _resolvePendingTag();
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

  /// Appends the next page, dropping ids already present and keeping the cache
  /// in sync. Two consecutive empty pages turn `hasMore` off (stuck cursor).
  Future<void> loadMore() async {
    if (state.status != DiscoverStatus.ready) return;
    if (!state.hasMore || state.loadingMore) return;
    final generation = _generation;
    final selected = state.selections;
    final nextPage = state.page + 1;
    _publish(state.copyWith(loadingMore: true, loadMoreFailed: false));
    try {
      final page = await _bridge.discoverFiltered(
        selections: _selections(selected),
        page: nextPage,
        cursor: state.cursor,
        forceRefresh: false,
      );
      if (_disposed || generation != _generation) return;
      final known = state.items.map((SeriesCardDto card) => card.id).toSet();
      final appended = page.items
          .where((SeriesCardDto card) => known.add(card.id))
          .toList(growable: false);
      _emptyAppendStreak = appended.isEmpty ? _emptyAppendStreak + 1 : 0;
      final hasMore = _emptyAppendStreak >= _maxEmptyAppends
          ? false
          : page.hasMore;
      final items = <SeriesCardDto>[...state.items, ...appended];
      final groups = page.groups.isNotEmpty ? page.groups : state.groups;
      _putCache(
        _cacheKey(selected),
        _CachedDiscoverEntry(
          groups: groups,
          items: items,
          page: nextPage,
          cursor: page.nextCursor,
          hasMore: hasMore,
          cachedAt: DateTime.now(),
        ),
      );
      _publish(
        state.copyWith(
          groups: groups,
          items: items,
          page: nextPage,
          cursor: page.nextCursor,
          clearCursor: page.nextCursor == null,
          hasMore: hasMore,
          loadingMore: false,
        ),
      );
    } catch (_) {
      if (_disposed || generation != _generation) return;
      _publish(state.copyWith(loadingMore: false, loadMoreFailed: true));
    }
  }

  /// Tops the grid up when a short first page cannot scroll to a load-more tile.
  Future<void> ensureViewportFilled() {
    if (state.status != DiscoverStatus.ready) return Future<void>.value();
    if (!state.hasMore || state.loadingMore || state.loadMoreFailed) {
      return Future<void>.value();
    }
    return loadMore();
  }

  /// Paginates automatically once focus reaches within five rows of the end.
  void onCardFocused(int index, int columns) {
    if (state.status != DiscoverStatus.ready) return;
    if (!state.hasMore || state.loadingMore || state.loadMoreFailed) return;
    final int count = state.items.length;
    if (index < count - columns * 5 && count > columns * 4) return;
    unawaited(loadMore());
  }

  /// Retries whatever failed: the first page, or the manual load-more.
  Future<void> retry() async {
    if (state.loadMoreFailed) {
      _publish(state.copyWith(loadMoreFailed: false));
      await loadMore();
      return;
    }
    await _reload(forceRefresh: true);
  }
}

/// Discover screen state; created once per screen and detached on dispose.
final discoverControllerProvider =
    StateNotifierProvider<DiscoverController, DiscoverState>(
  (Ref ref) => DiscoverController(ref),
);
