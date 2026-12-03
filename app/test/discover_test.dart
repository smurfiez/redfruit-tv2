// SPDX-License-Identifier: GPL-3.0-only
// Discover widget tests: category resets and the collapsible topic filters.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/bridge.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/features/discover/discover_screen.dart';

import 'support/harness.dart';

class _PagedDiscoverBridge extends FakeBridge {
  int page2Failures = 0;

  @override
  Future<CatalogPageDto> discoverFeed({
    required String categoryId,
    String? topicId,
    required int page,
    String? cursor,
  }) {
    if (!failures.containsKey('discover_feed')) {
      if (page == 2 && page2Failures > 0) {
        page2Failures -= 1;
        failWith('discover_feed', StateError('page 2 failed'));
      } else {
        final start = (page - 1) * 20;
        respond(
          'discover_feed',
          CatalogPageDto(
            items: <SeriesCardDto>[
              for (var i = 0; i < 20; i++)
                SeriesCardDto(
                  id: 'disc-${start + i}',
                  title: 'Discover ${start + i}',
                  coverUrl: 'https://cdn.test/${start + i}.jpg',
                  badge: '10 ep',
                  tags: const <String>[],
                  episodeCount: 10,
                  upcoming: false,
                ),
            ],
            page: page,
            nextCursor: '${page * 20}:sess',
            hasMore: page < 3,
          ),
        );
      }
    }
    return super.discoverFeed(
      categoryId: categoryId,
      topicId: topicId,
      page: page,
      cursor: cursor,
    );
  }
}

/// A small feed with more pages: one 都市-tagged card on page 1 makes the
/// client-side genre filter sparse enough to auto-paginate.
class _SparseGenreBridge extends FakeBridge {
  @override
  Future<CatalogPageDto> discoverFeed({
    required String categoryId,
    String? topicId,
    required int page,
    String? cursor,
  }) {
    if (!failures.containsKey('discover_feed')) {
      respond(
        'discover_feed',
        CatalogPageDto(
          items: page == 1
              ? const <SeriesCardDto>[
                  SeriesCardDto(
                    id: 'sparse-p1',
                    title: '都市初页',
                    coverUrl: 'https://cdn.test/p1.jpg',
                    badge: '10 ep',
                    tags: <String>['都市'],
                    episodeCount: 10,
                    upcoming: false,
                  ),
                ]
              : const <SeriesCardDto>[
                  SeriesCardDto(
                    id: 'sparse-p2-urban',
                    title: '都市次页',
                    coverUrl: 'https://cdn.test/p2a.jpg',
                    badge: '10 ep',
                    tags: <String>['都市', '重生'],
                    episodeCount: 10,
                    upcoming: false,
                  ),
                  SeriesCardDto(
                    id: 'sparse-p2-comedy',
                    title: '喜剧次页',
                    coverUrl: 'https://cdn.test/p2b.jpg',
                    badge: '10 ep',
                    tags: <String>['喜剧'],
                    episodeCount: 10,
                    upcoming: false,
                  ),
                ],
          page: page,
          nextCursor: page == 1 ? '1:sess' : null,
          hasMore: page == 1,
        ),
      );
    }
    return super.discoverFeed(
      categoryId: categoryId,
      topicId: topicId,
      page: page,
      cursor: cursor,
    );
  }
}

void main() {
  testWidgets('discover_category_switch_resets_cursor_and_reloads', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const DiscoverScreen());

    final firstPage = harness.bridge.callsTo('discover_feed').toList();
    expect(firstPage, hasLength(1));
    expect(firstPage.single.args['categoryId'], 'cat-hot');
    expect(firstPage.single.args['page'], 1);
    expect(firstPage.single.args['cursor'], isNull);

    // The active tab is autofocused; RIGHT then OK activates "New".
    await harness.press(tester, LogicalKeyboardKey.arrowRight);
    await harness.press(tester, LogicalKeyboardKey.select);
    await harness.advance(tester, const Duration(milliseconds: 50));

    final calls = harness.bridge.callsTo('discover_feed').toList();
    expect(calls, hasLength(2));
    expect(calls.last.args['categoryId'], 'cat-new');
    expect(calls.last.args['page'], 1);
    expect(calls.last.args['cursor'], isNull);
  });

  testWidgets('discover_filters_start_collapsed_and_toggle_open', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const DiscoverScreen());

    expect(find.text('Revenge'), findsNothing);
    expect(find.byKey(const ValueKey<String>('discover-topic-all')), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey<String>('discover-filters-toggle')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Revenge'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('discover-topic-all')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('discover-filters-toggle')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Revenge'), findsNothing);
  });

  testWidgets(
    'discover_prefetches_three_rows_before_bottom_and_hides_load_more_until_error',
    (tester) async {
      final bridge = _PagedDiscoverBridge();
      final harness = TestHarness(bridge: bridge);
      await harness.pump(tester, const DiscoverScreen());

      // Normal infinite scroll never renders the fallback Load More tile.
      expect(find.byKey(const ValueKey<String>('discover-load-more')), findsNothing);
      expect(bridge.callsTo('discover_feed'), hasLength(1));

      // Focus row 2 (index 5 of 20 in a 5-col grid >= 20 - 15) -> prefetches page 2.
      final card5Focus = tester
          .widget<Focus>(
            find
                .descendant(
                  of: find.byKey(const ValueKey<String>('discover-card-disc-5')),
                  matching: find.byType(Focus),
                )
                .first,
          )
          .focusNode!;
      card5Focus.requestFocus();
      await tester.pumpAndSettle();

      final calls = bridge.callsTo('discover_feed').toList();
      expect(calls.length, greaterThanOrEqualTo(2));
      expect(calls[1].args['page'], 2);
      expect(calls[1].args['cursor'], '20:sess');
      expect(find.byKey(const ValueKey<String>('discover-load-more')), findsNothing);

      // Simulate page 3 failure -> fallback Retry tile appears.
      bridge.page2Failures = 0;
      bridge.failWith('discover_feed');
      final gridScrollable = find.descendant(
        of: find.byKey(const ValueKey<String>('discover-grid')),
        matching: find.byType(Scrollable),
      );
      final card25 = find.byKey(const ValueKey<String>('discover-card-disc-25'));
      await tester.scrollUntilVisible(card25, 300, scrollable: gridScrollable);
      tester
          .widget<Focus>(
            find
                .descendant(of: card25, matching: find.byType(Focus))
                .first,
          )
          .focusNode!
          .requestFocus();
      await tester.pumpAndSettle();

      final loadMoreFinder = find.byKey(
        const ValueKey<String>('discover-load-more'),
      );
      await tester.scrollUntilVisible(
        loadMoreFinder,
        300,
        scrollable: gridScrollable,
      );
      expect(loadMoreFinder, findsOneWidget);
      bridge.failures.remove('discover_feed');
      await tester.tap(loadMoreFinder);
      await tester.pumpAndSettle();
      expect(loadMoreFinder, findsNothing);
    },
  );

  testWidgets(
    'discover_empty_server_topics_shows_default_and_dynamic_tag_filters',
    (tester) async {
      final bridge = FakeBridge(
        catalog: const <SeriesCardDto>[
          SeriesCardDto(
            id: 'urban-love',
            title: '都市爱情剧',
            coverUrl: 'https://cdn.test/urban.jpg',
            badge: '20 ep',
            tags: <String>['都市爱情', '重生'],
            episodeCount: 20,
            upcoming: false,
          ),
          SeriesCardDto(
            id: 'comedy',
            title: '喜剧人生',
            coverUrl: 'https://cdn.test/comedy.jpg',
            badge: '10 ep',
            tags: <String>['喜剧'],
            episodeCount: 10,
            upcoming: false,
          ),
        ],
      );
      // A category without server topics: the drawer must derive chips from the
      // cards' genre tags and top them up with the curated defaults.
      bridge.respond('discover_categories', const <CategoryTabDto>[
        CategoryTabDto(
          id: 'cat-genre',
          label: 'Genre',
          topics: <TopicChipDto>[],
        ),
      ]);
      final harness = TestHarness(bridge: bridge);
      await harness.pump(tester, const DiscoverScreen());

      await tester.tap(
        find.byKey(const ValueKey<String>('discover-filters-toggle')),
      );
      await tester.pumpAndSettle();

      // Dynamic tags from the loaded cards.
      expect(
        find.byKey(const ValueKey<String>('discover-topic-都市爱情')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('discover-topic-重生')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('discover-topic-喜剧')),
        findsOneWidget,
      );
      // Curated defaults fill in genres the page does not mention yet.
      for (final String genre in <String>['都市', '古代', '现代', '悬疑', '成长']) {
        expect(
          find.byKey(ValueKey<String>('discover-topic-$genre')),
          findsOneWidget,
          reason: 'default genre chip $genre missing',
        );
      }

      // A local genre filter narrows the already-loaded page without refetching.
      await tester.tap(find.byKey(const ValueKey<String>('discover-topic-都市')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('discover-card-urban-love')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('discover-card-comedy')),
        findsNothing,
      );
      expect(bridge.callsTo('discover_feed'), hasLength(1));

      // "All" restores every card.
      await tester.tap(
        find.byKey(const ValueKey<String>('discover-topic-all')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('discover-card-urban-love')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('discover-card-comedy')),
        findsOneWidget,
      );
      expect(bridge.callsTo('discover_feed'), hasLength(1));
    },
  );

  testWidgets('discover_sparse_genre_filter_auto_paginates_once', (
    tester,
  ) async {
    final bridge = _SparseGenreBridge();
    bridge.respond('discover_categories', const <CategoryTabDto>[
      CategoryTabDto(id: 'cat-genre', label: 'Genre', topics: <TopicChipDto>[]),
    ]);
    final harness = TestHarness(bridge: bridge);
    await harness.pump(tester, const DiscoverScreen());

    expect(
      find.byKey(const ValueKey<String>('discover-card-sparse-p1')),
      findsOneWidget,
    );
    expect(bridge.callsTo('discover_feed'), hasLength(1));

    await tester.tap(
      find.byKey(const ValueKey<String>('discover-filters-toggle')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('discover-topic-都市')));
    await tester.pumpAndSettle();

    // The sparse filter pulled exactly one extra page.
    final calls = bridge.callsTo('discover_feed').toList();
    expect(calls, hasLength(2));
    expect(calls.last.args['page'], 2);
    expect(calls.last.args['cursor'], '1:sess');
    // Local genre chips are labels, and the controller forwards them verbatim
    // as the topic id for subsequent pages (the engine ignores topic_id today).
    expect(calls.last.args['topicId'], '都市');

    // Only the newly appended 都市 card joins the filtered grid.
    expect(
      find.byKey(const ValueKey<String>('discover-card-sparse-p1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('discover-card-sparse-p2-urban')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('discover-card-sparse-p2-comedy')),
      findsNothing,
    );
  });

  testWidgets('discover_unmatched_genre_filter_keeps_paging_affordance', (
    tester,
  ) async {
    final bridge = _SparseGenreBridge();
    bridge.respond('discover_categories', const <CategoryTabDto>[
      CategoryTabDto(id: 'cat-genre', label: 'Genre', topics: <TopicChipDto>[]),
    ]);
    final harness = TestHarness(bridge: bridge);
    await harness.pump(tester, const DiscoverScreen());

    await tester.tap(
      find.byKey(const ValueKey<String>('discover-filters-toggle')),
    );
    await tester.pumpAndSettle();
    // Slow the next page so the intermediate "nothing matched yet" frame can
    // be inspected: it must stay paginatable instead of dead-ending.
    bridge.delays['discover_feed'] = const Duration(milliseconds: 100);

    await tester.tap(find.byKey(const ValueKey<String>('discover-topic-甜宠')));
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('discover-load-more')),
      findsOneWidget,
      reason: 'a filtered-empty page with more pages must expose paging',
    );

    await tester.pumpAndSettle();

    // Page 2 has no 甜宠 card either: only now is the grid truly empty.
    expect(
      find.byKey(const ValueKey<String>('discover-load-more')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('discover-card-sparse-p1')),
      findsNothing,
    );
    expect(bridge.callsTo('discover_feed'), hasLength(2));
  });
}
