// SPDX-License-Identifier: GPL-3.0-only
// Phone catalog screens: Discover, Rankings and Search against FakeBridge.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/bridge/dto.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/core/form_factor.dart';
import 'package:redfruit_tv/features/discover/discover_controller.dart';
import 'package:redfruit_tv/features/mobile/discover/mobile_discover_screen.dart';
import 'package:redfruit_tv/features/mobile/ranking/mobile_ranking_screen.dart';
import 'package:redfruit_tv/features/mobile/search/mobile_search_screen.dart';
import 'package:redfruit_tv/features/ranking/ranking_controller.dart';
import 'package:redfruit_tv/features/search/search_controller.dart';

import 'support/harness.dart';

SeriesCardDto _card(int n) => SeriesCardDto(
  id: 's$n',
  title: 'Drama $n',
  coverUrl: 'https://cdn.test/s$n.jpg',
  badge: '',
  tags: const <String>['drama'],
  episodeCount: 1,
  score: '9.$n',
  firstEpisodeId: 's$n-e1',
  synopsis: 'The $n fake synopsis.',
  upcoming: false,
);

List<SeriesCardDto> _cards(int count) => <SeriesCardDto>[
  for (int i = 1; i <= count; i++) _card(i),
];

/// FakeBridge that pages instead of answering every page with the catalog.
class _PagedBridge extends FakeBridge {
  _PagedBridge({
    required super.catalog,
    this.feedPageSize = 12,
    this.rankingPageSize = 9,
  });

  final int feedPageSize;
  final int rankingPageSize;

  CatalogPageDto _slice(int page, int size) {
    final int start = (page - 1) * size;
    final List<SeriesCardDto> items = catalog.skip(start).take(size).toList();
    return CatalogPageDto(
      items: items,
      page: page,
      hasMore: start + items.length < catalog.length,
    );
  }

  @override
  Future<DiscoverFilteredPageDto> discoverFiltered({
    required List<DiscoverFilterSelectionDto> selections,
    required int page,
    String? cursor,
    bool forceRefresh = false,
  }) async {
    final CatalogPageDto slice = _slice(page, feedPageSize);
    return DiscoverFilteredPageDto(
      items: slice.items,
      groups: discoverFilterGroups,
      page: page,
      hasMore: slice.hasMore,
    );
  }

  @override
  Future<CatalogPageDto> ranking({
    required String board,
    String? subBoard,
    required int page,
  }) async => _slice(page, rankingPageSize);
}

Future<TestHarness> _pump(
  WidgetTester tester,
  Widget screen, {
  FakeBridge? bridge,
  TestHarness? harness,
  Future<void> Function(TestHarness harness)? seed,
}) async {
  final TestHarness test =
      harness ?? TestHarness(bridge: bridge, formFactor: AppFormFactor.mobile);
  if (seed != null) await seed(test);
  await test.pumpMobile(tester, screen);
  return test;
}

Finder _gridCard(String prefix, String id) =>
    find.byKey(ValueKey<String>('$prefix-$id'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('mobile discover', () {
    testWidgets('renders genre and detail filter rails over the poster grid', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(tester, const MobileDiscoverScreen());

      expect(find.text('Discover'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('mobile-discover-genre-all')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('mobile-discover-genre-drama')),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const ValueKey<String>('mobile-discover-filter-category_dim_theme-sweet'),
        ),
        findsOneWidget,
      );
      expect(find.text('复仇'), findsOneWidget);
      expect(find.text('甜宠'), findsOneWidget);

      expect(
        find.byKey(const ValueKey<String>('mobile-discover-grid')),
        findsOneWidget,
      );
      expect(_gridCard('mobile-discover-card', 's1'), findsOneWidget);
      expect(_gridCard('mobile-discover-card', 's3'), findsOneWidget);

      final DiscoverState state = harness.container.read(
        discoverControllerProvider,
      );
      expect(state.items, hasLength(3));
      expect(state.genreGroup?.groupType, 'genre');
      expect(state.detailGroups, hasLength(4));
    });

    testWidgets('a genre chip re-queries page one with the selection', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(tester, const MobileDiscoverScreen());

      await tester.tap(
        find.byKey(const ValueKey<String>('mobile-discover-genre-variety')),
      );
      await tester.pumpAndSettle();

      final DiscoverState state = harness.container.read(
        discoverControllerProvider,
      );
      expect(state.selectedOption('genre'), 'variety');
      final call = harness.bridge.callsTo('discoverFiltered').last;
      expect(
        (call.args['selections'] as List<DiscoverFilterSelectionDto>).single
            .optionId,
        'variety',
      );
      expect(call.args['page'], 1);
      expect(_gridCard('mobile-discover-card', 's3'), findsOneWidget);
    });

    testWidgets('a detail chip combines with the current genre', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(tester, const MobileDiscoverScreen());

      await tester.tap(
        find.byKey(const ValueKey<String>('mobile-discover-genre-drama')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          const ValueKey<String>('mobile-discover-filter-sort-hot'),
        ),
      );
      await tester.pumpAndSettle();

      final DiscoverState state = harness.container.read(
        discoverControllerProvider,
      );
      expect(state.selectedOption('genre'), 'drama');
      expect(state.selectedOption('sort'), 'hot');
      expect(harness.bridge.callCount('discoverFiltered'), 3);
    });

    testWidgets('refresh bypasses the cache with forceRefresh', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(tester, const MobileDiscoverScreen());

      // Pull-to-refresh is exercised through the controller seam the header
      // and RefreshIndicator both call.
      await harness.container
          .read(discoverControllerProvider.notifier)
          .refresh();
      await tester.pumpAndSettle();

      final calls = harness.bridge.callsTo('discoverFiltered').toList();
      expect(calls, hasLength(2));
      expect(calls.last.args['forceRefresh'], isTrue);
    });

    testWidgets('scrolling near the end appends the next page', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(
        tester,
        const MobileDiscoverScreen(),
        bridge: _PagedBridge(catalog: _cards(30), feedPageSize: 24),
      );
      expect(
        harness.container.read(discoverControllerProvider).items,
        hasLength(24),
      );

      await tester.drag(
        find.byKey(const ValueKey<String>('mobile-discover-grid')),
        const Offset(0, -1600),
      );
      await tester.pumpAndSettle();

      final DiscoverState state = harness.container.read(
        discoverControllerProvider,
      );
      expect(state.items, hasLength(30));
      expect(state.hasMore, isFalse);
    });

    testWidgets('tapping a poster pushes the detail route', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(tester, const MobileDiscoverScreen());

      await tester.tap(_gridCard('mobile-discover-card', 's2'));
      await tester.pumpAndSettle();

      expect(harness.lastPath, '/detail/s2');
    });
  });

  group('mobile ranking', () {
    testWidgets('renders both board rails and the top-3 podium', (
      WidgetTester tester,
    ) async {
      await _pump(tester, const MobileRankingScreen());

      expect(find.text('Rankings'), findsOneWidget);
      expect(find.text('全部'), findsOneWidget);
      expect(find.text('真人剧'), findsOneWidget);
      expect(find.text('推荐榜'), findsOneWidget);
      expect(find.text('热播榜'), findsOneWidget);

      expect(
        find.byKey(const ValueKey<String>('mobile-ranking-podium-s1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('mobile-ranking-podium-s3')),
        findsOneWidget,
      );
      expect(find.text('#1'), findsOneWidget);
      expect(find.text('#3'), findsOneWidget);
      // Only three catalog items, so nothing overflows into the grid.
      expect(
        find.byKey(const ValueKey<String>('mobile-ranking-grid')),
        findsNothing,
      );
    });

    testWidgets('switching the outer board reloads its inner rail', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(tester, const MobileRankingScreen());

      await tester.tap(find.text('真人剧'));
      await tester.pumpAndSettle();

      final RankingState state = harness.container.read(
        rankingControllerProvider,
      );
      expect(state.board, 'human');
      expect(state.subBoard, 'human_hot_sc');
      expect(
        harness.bridge.callsTo('ranking_boards').last.args['outer'],
        'human',
      );
      expect(harness.bridge.callsTo('ranking').last.args['board'], 'human');
    });

    testWidgets('the grid continues the ranking after the podium', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(
        tester,
        const MobileRankingScreen(),
        bridge: FakeBridge(catalog: _cards(6)),
      );

      expect(
        harness.container.read(rankingControllerProvider).items,
        hasLength(6),
      );
      await tester.drag(
        find.byKey(const ValueKey<String>('mobile-ranking-scroll')),
        const Offset(0, -320),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('mobile-ranking-grid')),
        findsOneWidget,
      );
      expect(find.text('#4'), findsOneWidget);
      expect(_gridCard('mobile-ranking-card', 's6'), findsOneWidget);
    });

    testWidgets('pagination appends further ranked cards', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(
        tester,
        const MobileRankingScreen(),
        bridge: _PagedBridge(catalog: _cards(24), rankingPageSize: 18),
      );
      expect(
        harness.container.read(rankingControllerProvider).items,
        hasLength(18),
      );

      await tester.drag(
        find.byKey(const ValueKey<String>('mobile-ranking-scroll')),
        const Offset(0, -1400),
      );
      await tester.pumpAndSettle();

      final RankingState state = harness.container.read(
        rankingControllerProvider,
      );
      expect(state.items, hasLength(24));
      expect(state.hasMore, isFalse);
    });

    testWidgets('tapping a podium card pushes the detail route', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(tester, const MobileRankingScreen());

      await tester.tap(
        find.byKey(const ValueKey<String>('mobile-ranking-podium-s2')),
      );
      await tester.pumpAndSettle();

      expect(harness.lastPath, '/detail/s2');
    });
  });

  group('mobile search', () {
    testWidgets('the native field submits on the search action', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(tester, const MobileSearchScreen());
      final Finder field = find.byKey(
        const ValueKey<String>('mobile-search-field'),
      );

      expect(field, findsOneWidget);
      await tester.enterText(field, 'Fake');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('mobile-search-grid')),
        findsOneWidget,
      );
      expect(_gridCard('mobile-search-card', 's1'), findsOneWidget);
      expect(harness.bridge.callsTo('search').last.args['query'], 'Fake');
      expect(
        harness.container.read(searchControllerProvider).submittedQuery,
        'Fake',
      );
      // History is recorded for the recent chips.
      expect(await harness.database.recentSearches(), contains('Fake'));
    });

    testWidgets('typing shows suggestions and a tap searches immediately', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(tester, const MobileSearchScreen());
      final Finder field = find.byKey(
        const ValueKey<String>('mobile-search-field'),
      );

      await tester.enterText(field, 'fake');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('mobile-search-suggestions')),
        findsOneWidget,
      );
      expect(find.text('fake drama'), findsOneWidget);
      expect(find.text('fake variety'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('mobile-search-suggestion-0')),
      );
      await tester.pumpAndSettle();

      final SearchState state = harness.container.read(
        searchControllerProvider,
      );
      expect(state.submittedQuery, 'fake drama');
      expect(state.results, hasLength(2));
      expect(_gridCard('mobile-search-card', 's1'), findsOneWidget);
      expect(harness.bridge.callsTo('search').last.args['query'], 'fake drama');
    });

    testWidgets('a recent chip submits that query', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(
        tester,
        const MobileSearchScreen(),
        seed: (TestHarness harness) =>
            harness.database.recordSearch('fake variety'),
      );

      expect(find.text('Recent searches'), findsOneWidget);
      final Finder chip = find.byKey(
        const ValueKey<String>('mobile-search-recent-0'),
      );
      expect(chip, findsOneWidget);

      await tester.tap(chip);
      await tester.pumpAndSettle();

      expect(
        harness.container.read(searchControllerProvider).submittedQuery,
        'fake variety',
      );
      expect(_gridCard('mobile-search-card', 's3'), findsOneWidget);
    });

    testWidgets('a query without matches shows the empty state', (
      WidgetTester tester,
    ) async {
      await _pump(tester, const MobileSearchScreen());
      final Finder field = find.byKey(
        const ValueKey<String>('mobile-search-field'),
      );

      await tester.enterText(field, 'zzz');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(find.text('No results found'), findsOneWidget);
      expect(find.text('Try a different keyword'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('mobile-search-grid')),
        findsNothing,
      );
    });

    testWidgets('the clear-history button wipes the recent chips', (
      WidgetTester tester,
    ) async {
      final harness = await _pump(
        tester,
        const MobileSearchScreen(),
        seed: (TestHarness harness) async {
          await harness.database.recordSearch('fake drama');
          await harness.database.recordSearch('fake variety');
        },
      );
      expect(
        find.byKey(const ValueKey<String>('mobile-search-recent-0')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('mobile-search-clear-history')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('mobile-search-recent-0')),
        findsNothing,
      );
      expect(await harness.database.recentSearches(), isEmpty);
    });
  });
}
