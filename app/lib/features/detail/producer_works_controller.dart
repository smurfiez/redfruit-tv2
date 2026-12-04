// SPDX-License-Identifier: GPL-3.0-only
// Paginated producer catalogue shared by the detail rail and the producer drawer.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge.dart';
import '../../di.dart';

/// Immutable snapshot of one producer's paginated works.
@immutable
class ProducerWorksState {
  const ProducerWorksState({
    this.items = const <SeriesCardDto>[],
    this.loading = true,
    this.loadingMore = false,
    this.failed = false,
    this.hasMore = false,
    this.page = 1,
  });

  final List<SeriesCardDto> items;

  /// `true` while page 1 is in flight.
  final bool loading;

  /// `true` while an appended page is in flight.
  final bool loadingMore;

  /// `true` when the last request (page 1 or an append) failed.
  final bool failed;
  final bool hasMore;

  /// Last successfully loaded page.
  final int page;

  ProducerWorksState copyWith({
    List<SeriesCardDto>? items,
    bool? loading,
    bool? loadingMore,
    bool? failed,
    bool? hasMore,
    int? page,
  }) {
    return ProducerWorksState(
      items: items ?? this.items,
      loading: loading ?? this.loading,
      loadingMore: loadingMore ?? this.loadingMore,
      failed: failed ?? this.failed,
      hasMore: hasMore ?? this.hasMore,
      page: page ?? this.page,
    );
  }
}

/// Loads a producer's catalogue one page at a time.
///
/// Mirrors the drawer's original request logic: [load] fetches page 1 once,
/// [loadMore] appends, and [retry] re-runs the page that failed.
class ProducerWorksController extends StateNotifier<ProducerWorksState> {
  ProducerWorksController({
    required this.producerId,
    required this.producerName,
    required this.bridge,
  }) : super(const ProducerWorksState());

  final String producerId;
  final String producerName;
  final Bridge bridge;

  int _generation = 0;
  bool _loadedOnce = false;
  bool _inFlight = false;

  /// Fetches page 1. Both the rail and the drawer call this, but only the first
  /// call reaches the bridge, so opening the drawer never duplicates the fetch.
  Future<void> load() async {
    if (_loadedOnce) return;
    _loadedOnce = true;
    await _fetch(page: 1, append: false);
  }

  /// Appends the next page when the vendor still has rows.
  Future<void> loadMore() async {
    if (_inFlight || state.loading || state.loadingMore || !state.hasMore) {
      return;
    }
    await _fetch(page: state.page + 1, append: true);
  }

  /// Re-runs the failed page: page 1 when nothing loaded yet, otherwise the
  /// page an append was trying to fetch.
  Future<void> retry() async {
    if (_inFlight) return;
    if (state.items.isEmpty) {
      await _fetch(page: 1, append: false);
    } else {
      await _fetch(page: state.page + 1, append: true);
    }
  }

  Future<void> _fetch({required int page, required bool append}) async {
    final generation = ++_generation;
    _inFlight = true;
    // `load()` is also called from `initState`, where Riverpod forbids a
    // synchronous state write; yield once so the write lands after the build.
    await null;
    if (!mounted || generation != _generation) return;
    state = append
        ? state.copyWith(loadingMore: true, failed: false)
        : state.copyWith(loading: true, loadingMore: false, failed: false);
    try {
      final result = await bridge.producerWorks(
        producerId: producerId,
        producerName: producerName,
        page: page,
      );
      if (!mounted || generation != _generation) return;
      _inFlight = false;
      state = ProducerWorksState(
        items: append
            ? <SeriesCardDto>[...state.items, ...result.items]
            : List<SeriesCardDto>.of(result.items),
        loading: false,
        loadingMore: false,
        failed: false,
        hasMore: result.hasMore,
        page: page,
      );
    } catch (_) {
      if (!mounted || generation != _generation) return;
      _inFlight = false;
      state = append
          ? state.copyWith(loadingMore: false, failed: true)
          : state.copyWith(loading: false, failed: true);
    }
  }
}

/// One producer catalogue per `(producerId, producerName)`, disposed when no
/// detail surface watches it. The name is part of the vendor request, so it is
/// part of the key.
final producerWorksProvider = StateNotifierProvider.autoDispose.family<
    ProducerWorksController, ProducerWorksState, (String, String)>((ref, key) {
  return ProducerWorksController(
    producerId: key.$1,
    producerName: key.$2,
    bridge: ref.watch(bridgeProvider),
  );
});
