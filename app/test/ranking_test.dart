// SPDX-License-Identifier: GPL-3.0-only
// Ranking boards: two-level outer + inner switching and empty-selector fallback.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/bridge.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/features/ranking/ranking_controller.dart';
import 'package:redfruit_tv/features/ranking/ranking_screen.dart';

import 'support/harness.dart';

class _PagedRankingBridge extends FakeBridge {
  bool failNext = false;

  @override
  Future<CatalogPageDto> ranking({
    required String board,
    String? subBoard,
    required int page,
  }) {
    if (!failures.containsKey('ranking')) {
      if (failNext) {
        failNext = false;
        failWith('ranking', StateError('ranking page $page failed'));
      } else {
        final start = (page - 1) * 20;
        respond(
          'ranking',
          CatalogPageDto(
            items: <SeriesCardDto>[
              if (page == 2)
                // Overlapping id from page 1 must be deduplicated cleanly.
                const SeriesCardDto(
                  id: 'rank-0',
                  title: 'Rank 0',
                  coverUrl: 'https://cdn.test/0.jpg',
                  badge: '10 ep',
                  tags: <String>[],
                  episodeCount: 10,
                  score: '9.0',
                  upcoming: false,
                ),
              for (var i = 0; i < 20; i++)
                SeriesCardDto(
                  id: 'rank-${start + i}',
                  title: 'Rank ${start + i}',
                  coverUrl: 'https://cdn.test/${start + i}.jpg',
                  badge: '10 ep',
                  tags: const <String>[],
                  episodeCount: 10,
                  score: '9.0',
                  upcoming: false,
                ),
            ],
            page: page,
            hasMore: page < 4,
          ),
        );
      }
    }
    return super.ranking(board: board, subBoard: subBoard, page: page);
  }
}

/// Simulates the upstream bug where the ranking envelope carries no usable
/// `page` field: every response echoes page 1 while still serving fresh pages.
class _EchoPageOneRankingBridge extends FakeBridge {
  int requests = 0;

  @override
  Future<CatalogPageDto> ranking({
    required String board,
    String? subBoard,
    required int page,
  }) {
    if (!failures.containsKey('ranking')) {
      requests += 1;
      final int start = (requests - 1) * 20;
      respond(
        'ranking',
        CatalogPageDto(
          items: <SeriesCardDto>[
            for (var i = 0; i < 20; i++)
              SeriesCardDto(
                id: 'echo-${start + i}',
                title: 'Echo ${start + i}',
                coverUrl: 'https://cdn.test/${start + i}.jpg',
                badge: '10 ep',
                tags: const <String>[],
                episodeCount: 10,
                score: '9.0',
                upcoming: false,
              ),
          ],
          page: 1,
          hasMore: requests < 3,
        ),
      );
    }
    return super.ranking(board: board, subBoard: subBoard, page: page);
  }
}

void main() {
  testWidgets('ranking_board_switch_reloads_and_renders_rank_badges', (
    tester,
  ) async {
    final TestHarness h = TestHarness();
    await h.pump(tester, const RankingScreen());

    final Map<String, Object?> firstSelector = h.bridge
        .callsTo('ranking_boards')
        .first
        .args;
    expect(firstSelector['outer'], 'all');

    final Map<String, Object?> first = h.bridge.callsTo('ranking').first.args;
    expect(first['board'], 'all');
    expect(first['subBoard'], 'ranklist_hot_sc');
    expect(first['page'], 1);

    expect(find.text('#1'), findsOneWidget);
    expect(find.text('#2'), findsOneWidget);
    expect(find.text('#3'), findsOneWidget);

    // Switch inner board under the active outer row (`all`).
    await tester.tap(
      find.byKey(const ValueKey<String>('ranking-sub-board-ranklist_hot_play_sc')),
    );
    await tester.pumpAndSettle();

    final Map<String, Object?> innerSwitch = h.bridge
        .callsTo('ranking')
        .last
        .args;
    expect(innerSwitch['board'], 'all');
    expect(innerSwitch['subBoard'], 'ranklist_hot_play_sc');
    expect(innerSwitch['page'], 1);

    // Switch outer content row (`comic_series_rank`), refreshing inner boards.
    await tester.tap(
      find.byKey(const ValueKey<String>('ranking-board-comic_series_rank')),
    );
    await tester.pumpAndSettle();

    final Map<String, Object?> lastSelector = h.bridge
        .callsTo('ranking_boards')
        .last
        .args;
    expect(lastSelector['outer'], 'comic_series_rank');

    final Map<String, Object?> last = h.bridge.callsTo('ranking').last.args;
    expect(last['board'], 'comic_series_rank');
    expect(last['subBoard'], 'comic_series_hot_sc');
    expect(last['page'], 1);

    expect(
      find.byKey(const ValueKey<String>('ranking-sub-board-comic_series_hot_play')),
      findsOneWidget,
    );
    expect(find.text('#1'), findsOneWidget);
    expect(find.text('#2'), findsOneWidget);
    expect(find.text('#3'), findsOneWidget);

    await h.show(tester, const SizedBox.shrink());
  });

  testWidgets('ranking_empty_selector_falls_back_to_default_pills', (
    tester,
  ) async {
    final FakeBridge bridge = FakeBridge(
      rankSelectors: const <String, RankSelectorDto>{
        'all': RankSelectorDto(
          outerSelectedId: '',
          outer: <RankBoardDto>[],
          inner: <RankBoardDto>[],
        ),
      },
    );
    final TestHarness h = TestHarness(bridge: bridge);
    await h.pump(tester, const RankingScreen());

    expect(find.byKey(const ValueKey<String>('ranking-board-all')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('ranking-board-human')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('ranking-board-comic_series_rank')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('ranking-board-ai_playlet')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('ranking-sub-board-ranklist_hot_sc')),
      findsNothing,
    );

    final Map<String, Object?> first = h.bridge.callsTo('ranking').first.args;
    expect(first['board'], 'all');
    expect(first['subBoard'], isNull);

    await tester.tap(
      find.byKey(const ValueKey<String>('ranking-board-human')),
    );
    await tester.pumpAndSettle();

    final Map<String, Object?> switched = h.bridge.callsTo('ranking').last.args;
    expect(switched['board'], 'human');
    expect(switched['subBoard'], isNull);

    await h.show(tester, const SizedBox.shrink());
  });

  testWidgets(
    'ranking_prefetches_early_deduplicates_and_shows_load_more_only_on_error',
    (tester) async {
      final _PagedRankingBridge bridge = _PagedRankingBridge();
      final TestHarness h = TestHarness(bridge: bridge);
      await h.pump(tester, const RankingScreen());

      // Load More tile stays hidden during normal infinite scroll.
      expect(find.byKey(const ValueKey<String>('ranking-load-more')), findsNothing);
      expect(bridge.callsTo('ranking'), hasLength(1));

      // Focus row 2 (index 5 of 20): the widened 1000px scroll threshold
      // requests page 2 at once, and the still-animating focus scroll rides
      // the threshold to pull page 3 with it. Duplicate rank-0 from page 2
      // is deduplicated (20 + 20 + 20 = 60 unique items).
      tester
          .widget<Focus>(
            find
                .descendant(
                  of: find.byKey(const ValueKey<String>('ranking-item-rank-5')),
                  matching: find.byType(Focus),
                )
                .first,
          )
          .focusNode!
          .requestFocus();
      await tester.pumpAndSettle();

      final calls = bridge.callsTo('ranking').toList();
      expect(calls.length, greaterThanOrEqualTo(2));
      expect(calls[1].args['page'], 2);
      expect(h.container.read(rankingControllerProvider).items, hasLength(60));
      expect(find.byKey(const ValueKey<String>('ranking-load-more')), findsNothing);

      // Page 4 failure surfaces the fallback Retry tile; tapping retries.
      bridge.failNext = true;
      final gridScrollable = find.descendant(
        of: find.byKey(const ValueKey<String>('ranking-grid')),
        matching: find.byType(Scrollable),
      );
      final item45 = find.byKey(const ValueKey<String>('ranking-item-rank-45'));
      await tester.scrollUntilVisible(item45, 300, scrollable: gridScrollable);
      tester
          .widget<Focus>(
            find
                .descendant(of: item45, matching: find.byType(Focus))
                .first,
          )
          .focusNode!
          .requestFocus();
      await tester.pumpAndSettle();

      final loadMore = find.byKey(const ValueKey<String>('ranking-load-more'));
      await tester.scrollUntilVisible(
        loadMore,
        300,
        scrollable: gridScrollable,
      );
      expect(loadMore, findsOneWidget);
      bridge.failures.remove('ranking');
      await tester.tap(loadMore);
      await tester.pumpAndSettle();
      expect(loadMore, findsNothing);

      await h.show(tester, const SizedBox.shrink());
    },
  );

  testWidgets(
    'ranking_requested_page_advances_even_when_upstream_echoes_page_1',
    (tester) async {
      final _EchoPageOneRankingBridge bridge = _EchoPageOneRankingBridge();
      final TestHarness h = TestHarness(bridge: bridge);
      await h.pump(tester, const RankingScreen());

      final RankingController controller = h.container.read(
        rankingControllerProvider.notifier,
      );
      // Page 1 is loaded by the screen; upstream echoed page 1 while serving
      // fresh pages, so the requested page — not the echo — must advance.
      await controller.loadMore();
      await controller.loadMore();

      final calls = bridge.callsTo('ranking').toList();
      expect(calls.map((BridgeCall call) => call.args['page']), <Object>[
        1,
        2,
        3,
      ]);
      final RankingState state = h.container.read(rankingControllerProvider);
      expect(state.page, 3);
      expect(state.items, hasLength(60));
      expect(state.hasMore, isFalse);

      // Past the last page, loadMore is a no-op.
      await controller.loadMore();
      expect(h.bridge.callCount('ranking'), 3);

      await h.show(tester, const SizedBox.shrink());
    },
  );

  testWidgets('ranking_outer_all_human_all_serves_all_from_cache', (
    tester,
  ) async {
    final TestHarness h = TestHarness();
    await h.pump(tester, const SizedBox.shrink());
    final RankingController controller = h.container.read(
      rankingControllerProvider.notifier,
    );
    await tester.pumpAndSettle();

    expect(h.bridge.callCount('ranking_boards'), 1);
    expect(h.bridge.callCount('ranking'), 1);
    expect(
      h.container.read(rankingControllerProvider).subBoard,
      'ranklist_hot_sc',
    );

    controller.selectOuterBoard('human');
    await tester.pumpAndSettle();
    expect(h.container.read(rankingControllerProvider).board, 'human');

    controller.selectOuterBoard('all');
    await tester.pumpAndSettle();

    final RankingState back = h.container.read(rankingControllerProvider);
    expect(back.board, 'all');
    expect(back.subBoard, 'ranklist_hot_sc');
    expect(back.loading, isFalse);
    expect(h.bridge.callCount('ranking'), 2);
    expect(h.bridge.callCount('ranking_boards'), 2);
    expect(
      h.bridge.callsTo('ranking').where((BridgeCall call) {
        return call.args['board'] == 'all';
      }),
      hasLength(1),
    );
  });

  testWidgets('ranking_inner_a_b_a_serves_a_from_cache', (tester) async {
    final TestHarness h = TestHarness();
    await h.pump(tester, const SizedBox.shrink());
    final RankingController controller = h.container.read(
      rankingControllerProvider.notifier,
    );
    await tester.pumpAndSettle();

    final List<SeriesCardDto> firstItems =
        h.container.read(rankingControllerProvider).items;
    expect(firstItems, isNotEmpty);
    expect(h.bridge.callCount('ranking'), 1);

    controller.selectInnerBoard('ranklist_hot_play_sc');
    await tester.pumpAndSettle();
    expect(
      h.container.read(rankingControllerProvider).subBoard,
      'ranklist_hot_play_sc',
    );
    expect(h.bridge.callCount('ranking'), 2);

    controller.selectInnerBoard('ranklist_hot_sc');
    await tester.pumpAndSettle();

    final RankingState back = h.container.read(rankingControllerProvider);
    expect(back.subBoard, 'ranklist_hot_sc');
    expect(back.loading, isFalse);
    expect(back.items, firstItems);
    expect(h.bridge.callCount('ranking'), 2);
  });

  testWidgets('ranking_return_after_load_more_preserves_all_pages', (
    tester,
  ) async {
    final _PagedRankingBridge bridge = _PagedRankingBridge();
    final TestHarness h = TestHarness(bridge: bridge);
    await h.pump(tester, const SizedBox.shrink());
    final RankingController controller = h.container.read(
      rankingControllerProvider.notifier,
    );
    await tester.pumpAndSettle();

    await controller.loadMore();
    await tester.pumpAndSettle();
    final RankingState loaded = h.container.read(rankingControllerProvider);
    expect(loaded.items, hasLength(40));
    expect(loaded.page, 2);
    expect(loaded.hasMore, isTrue);

    controller.selectOuterBoard('human');
    await tester.pumpAndSettle();
    controller.selectOuterBoard('all');
    await tester.pumpAndSettle();

    final RankingState back = h.container.read(rankingControllerProvider);
    expect(back.board, 'all');
    expect(back.loading, isFalse);
    expect(back.items, hasLength(40));
    expect(back.items.map((SeriesCardDto card) => card.id), contains('rank-0'));
    expect(back.items.map((SeriesCardDto card) => card.id), contains('rank-39'));
    expect(back.page, 2);
    expect(back.hasMore, isTrue);
    expect(
      bridge.callsTo('ranking').where((BridgeCall call) {
        return call.args['board'] == 'all';
      }),
      hasLength(2),
    );
  });

  testWidgets('ranking_expired_cache_refetches_from_bridge', (tester) async {
    final FakeBridge bridge = FakeBridge();
    DateTime now = DateTime(2026, 12, 4, 9, 0);
    final TestHarness h = TestHarness(
      bridge: bridge,
      extraOverrides: <Override>[
        rankingControllerProvider.overrideWith(
          (Ref ref) => RankingController(bridge, clock: () => now),
        ),
      ],
    );
    await h.pump(tester, const SizedBox.shrink());
    final RankingController controller = h.container.read(
      rankingControllerProvider.notifier,
    );
    await tester.pumpAndSettle();
    expect(bridge.callCount('ranking'), 1);

    bridge.reset();
    now = now.add(RankingController.cacheTtl + const Duration(seconds: 1));

    controller.selectOuterBoard('human');
    await tester.pumpAndSettle();
    controller.selectOuterBoard('all');
    await tester.pumpAndSettle();

    expect(
      bridge.callsTo('ranking').map((BridgeCall call) => call.args['board']),
      contains('all'),
    );
    expect(bridge.callCount('ranking'), 2);
    expect(bridge.callCount('ranking_boards'), 2);
    expect(h.container.read(rankingControllerProvider).board, 'all');
  });
}
