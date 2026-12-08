// SPDX-License-Identifier: GPL-3.0-only
// Discover widget tests: filter rows, selection semantics, cache and dedupe.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/bridge.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';
import 'package:redfruit_tv/features/discover/discover_controller.dart';
import 'package:redfruit_tv/features/discover/discover_screen.dart';
import 'package:redfruit_tv/features/search/search_controller.dart';

import 'support/harness.dart';

SeriesCardDto _card(String id) => SeriesCardDto(
      id: id,
      title: id,
      coverUrl: 'https://cdn.test/$id.jpg',
      badge: '',
      tags: const <String>[],
      episodeCount: 1,
      upcoming: false,
    );

Map<String, String> _selections(BridgeCall call) {
  final selections = <String, String>{};
  final sent = call.args['selections'] as List<DiscoverFilterSelectionDto>?;
  if (sent != null) {
    for (final DiscoverFilterSelectionDto selection in sent) {
      selections[selection.groupType] = selection.optionId;
    }
  }
  return selections;
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  final Finder finder = find.byKey(ValueKey<String>(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// Answers with a page that repeats ids inside page 1.
class _DuplicatePageOneBridge extends FakeBridge {
  @override
  Future<DiscoverFilteredPageDto> discoverFiltered({
    required List<DiscoverFilterSelectionDto> selections,
    required int page,
    String? cursor,
    bool forceRefresh = false,
  }) {
    respond(
      'discoverFiltered',
      DiscoverFilteredPageDto(
        items: <SeriesCardDto>[
          _card('s1'),
          _card('s1'),
          _card('s2'),
          _card('s3'),
          _card('s2'),
        ],
        groups: discoverFilterGroups,
        page: page,
        hasMore: false,
      ),
    );
    return super.discoverFiltered(
      selections: selections,
      page: page,
      cursor: cursor,
      forceRefresh: forceRefresh,
    );
  }
}

/// Twenty cards on page 1 (so no post-frame top-up), then a page 2 that
/// repeats two of them before adding five fresh ones.
class _OverlappingPagesBridge extends FakeBridge {
  @override
  Future<DiscoverFilteredPageDto> discoverFiltered({
    required List<DiscoverFilterSelectionDto> selections,
    required int page,
    String? cursor,
    bool forceRefresh = false,
  }) {
    respond(
      'discoverFiltered',
      DiscoverFilteredPageDto(
        items: page == 1
            ? <SeriesCardDto>[
                for (var i = 0; i < 20; i++) _card('p1-$i'),
                _card('p1-0'),
              ]
            : <SeriesCardDto>[
                _card('p1-18'),
                _card('p1-19'),
                for (var i = 0; i < 5; i++) _card('p2-$i'),
              ],
        groups: discoverFilterGroups,
        page: page,
        nextCursor: page == 1 ? 'c1' : null,
        hasMore: page == 1,
      ),
    );
    return super.discoverFiltered(
      selections: selections,
      page: page,
      cursor: cursor,
      forceRefresh: forceRefresh,
    );
  }
}

/// Page 2 and beyond keep returning the same ids with an unchanged cursor:
/// two consecutive empty appends must turn `hasMore` off.
class _StuckCursorBridge extends FakeBridge {
  static const List<String> _ids = <String>['stuck-1', 'stuck-2', 'stuck-3'];

  @override
  Future<DiscoverFilteredPageDto> discoverFiltered({
    required List<DiscoverFilterSelectionDto> selections,
    required int page,
    String? cursor,
    bool forceRefresh = false,
  }) {
    respond(
      'discoverFiltered',
      DiscoverFilteredPageDto(
        items: <SeriesCardDto>[
          for (var i = 0; i < 20; i++) _card('filler-$i'),
          for (final id in _ids) _card(id),
        ],
        groups: discoverFilterGroups,
        page: page,
        nextCursor: 'same:cursor',
        hasMore: true,
      ),
    );
    return super.discoverFiltered(
      selections: selections,
      page: page,
      cursor: cursor,
      forceRefresh: forceRefresh,
    );
  }
}

/// A full grid page (four rows at 1280x720) so the scroll view really scrolls.
class _TallGridBridge extends FakeBridge {
  @override
  Future<DiscoverFilteredPageDto> discoverFiltered({
    required List<DiscoverFilterSelectionDto> selections,
    required int page,
    String? cursor,
    bool forceRefresh = false,
  }) {
    respond(
      'discoverFiltered',
      DiscoverFilteredPageDto(
        items: <SeriesCardDto>[
          for (var i = 0; i < 20; i++) _card('tall-$i'),
        ],
        groups: discoverFilterGroups,
        page: page,
        hasMore: false,
      ),
    );
    return super.discoverFiltered(
      selections: selections,
      page: page,
      cursor: cursor,
      forceRefresh: forceRefresh,
    );
  }
}

/// Live-shaped taxonomy: 都市 is a genre label, 逆袭 a theme label.
class _TagTaxonomyBridge extends FakeBridge {
  _TagTaxonomyBridge()
      : super(
          discoverFilterGroups: const <DiscoverFilterGroupDto>[
            DiscoverFilterGroupDto(
              groupType: 'genre',
              label: '类型',
              options: <DiscoverFilterOptionDto>[
                DiscoverFilterOptionDto(id: 'urban', label: '都市'),
                DiscoverFilterOptionDto(id: 'costume', label: '古装'),
              ],
            ),
            DiscoverFilterGroupDto(
              groupType: 'category_dim_theme',
              label: '主题',
              options: <DiscoverFilterOptionDto>[
                DiscoverFilterOptionDto(id: 'comeback', label: '逆袭'),
              ],
            ),
          ],
        );

  @override
  Future<DiscoverFilteredPageDto> discoverFiltered({
    required List<DiscoverFilterSelectionDto> selections,
    required int page,
    String? cursor,
    bool forceRefresh = false,
  }) {
    respond(
      'discoverFiltered',
      DiscoverFilteredPageDto(
        items: <SeriesCardDto>[_card('tagged-1')],
        groups: discoverFilterGroups,
        page: page,
        hasMore: false,
      ),
    );
    return super.discoverFiltered(
      selections: selections,
      page: page,
      cursor: cursor,
      forceRefresh: forceRefresh,
    );
  }
}

String? _focusLabel(WidgetTester tester) =>
    tester.binding.focusManager.primaryFocus?.debugLabel;

FocusNode _chipNode(WidgetTester tester, String key) => tester
    .widget<Focus>(
      find
          .descendant(
            of: find.byKey(ValueKey<String>(key)),
            matching: find.byType(Focus),
          )
          .first,
    )
    .focusNode!;

Future<void> _focusChip(WidgetTester tester, String key) async {
  _chipNode(tester, key).requestFocus();
  await tester.pumpAndSettle();
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('discover renders the genre bar and collapsible detail rows', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const DiscoverScreen());

    expect(find.byKey(const ValueKey<String>('discover-genre-all')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('discover-genre-drama')),
      findsOneWidget,
    );
    expect(find.text('主题'), findsNothing);
    // Filters start collapsed: the genre bar, summary and grid own the viewport.
    expect(
      find.byKey(
        const ValueKey<String>('discover-filter-category_dim_theme-revenge'),
      ),
      findsNothing,
    );
    expect(find.byKey(const ValueKey<String>('discover-summary')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('discover-grid')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('discover-card-s1')),
      findsOneWidget,
    );

    await _tapKey(tester, 'discover-filters-toggle');
    expect(find.text('主题'), findsOneWidget);
    expect(find.text('受众'), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey<String>('discover-filter-category_dim_theme-revenge'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('discover-filter-sort-hot')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('discover-genre-drama')),
      findsOneWidget,
    );

    await _tapKey(tester, 'discover-filters-toggle');
    expect(
      find.byKey(
        const ValueKey<String>('discover-filter-category_dim_theme-revenge'),
      ),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('discover-genre-drama')),
      findsOneWidget,
    );
  });

  testWidgets('discover genre clears other dimensions and detail rows combine', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const DiscoverScreen());
    await _tapKey(tester, 'discover-filters-toggle');

    await _tapKey(tester, 'discover-filter-category_dim_theme-revenge');
    DiscoverState state = harness.container.read(discoverControllerProvider);
    expect(state.selections, <String, String>{'category_dim_theme': 'revenge'});

    await _tapKey(tester, 'discover-genre-drama');
    state = harness.container.read(discoverControllerProvider);
    expect(state.selections, <String, String>{'genre': 'drama'});
    expect(state.selectedOption('category_dim_theme'), isNull);

    await _tapKey(tester, 'discover-filter-sort-hot');
    state = harness.container.read(discoverControllerProvider);
    expect(
      state.selections,
      <String, String>{'genre': 'drama', 'sort': 'hot'},
    );
    expect(state.hasActiveFilters, isTrue);
    expect(state.summaryText('All'), '短剧 · 热门');
  });

  testWidgets('discover A-B-A hits cache and refresh forces a new call', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const DiscoverScreen());
    expect(harness.bridge.callCount('discoverFiltered'), 1);

    await _tapKey(tester, 'discover-genre-drama');
    await _tapKey(tester, 'discover-genre-variety');
    await _tapKey(tester, 'discover-genre-drama');

    final calls = harness.bridge.callsTo('discoverFiltered').toList();
    expect(calls, hasLength(3));
    expect(
      calls.where((BridgeCall call) => _selections(call)['genre'] == 'drama'),
      hasLength(1),
    );
    final cached = harness.container.read(discoverControllerProvider);
    expect(cached.items.map((SeriesCardDto card) => card.id), contains('s1'));
    expect(cached.items.map((SeriesCardDto card) => card.id), isNot(contains('s3')));

    await _tapKey(tester, 'discover-refresh');
    final refreshed = harness.bridge.callsTo('discoverFiltered').toList();
    expect(refreshed, hasLength(4));
    expect(refreshed.last.args['forceRefresh'], isTrue);
    expect(_selections(refreshed.last), <String, String>{'genre': 'drama'});

    // Both selections are freshly cached now; neither switch fetches again.
    await _tapKey(tester, 'discover-genre-variety');
    await _tapKey(tester, 'discover-genre-drama');
    expect(harness.bridge.callCount('discoverFiltered'), 4);
  });

  testWidgets('discover dedupes repeated ids on page one', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness(bridge: _DuplicatePageOneBridge());
    await harness.pump(tester, const DiscoverScreen());

    final DiscoverState state = harness.container.read(discoverControllerProvider);
    expect(
      state.items.map((SeriesCardDto card) => card.id),
      <String>['s1', 's2', 's3'],
    );
    expect(
      find.byKey(const ValueKey<String>('discover-card-s1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('discover-card-s2')),
      findsOneWidget,
    );
  });

  testWidgets('discover load-more drops ids already shown', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness(bridge: _OverlappingPagesBridge());
    await harness.pump(tester, const DiscoverScreen());

    DiscoverState state = harness.container.read(discoverControllerProvider);
    expect(state.items, hasLength(20));

    await harness.container.read(discoverControllerProvider.notifier).loadMore();
    await tester.pumpAndSettle();

    state = harness.container.read(discoverControllerProvider);
    expect(state.items, hasLength(25));
    final ids = state.items.map((SeriesCardDto card) => card.id).toList();
    expect(ids, contains('p2-4'));
    for (final id in ids) {
      expect(ids.where((String other) => other == id), hasLength(1));
    }
  });

  testWidgets('discover stops paging after two empty appends', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness(bridge: _StuckCursorBridge());
    await harness.pump(tester, const DiscoverScreen());
    final DiscoverController controller =
        harness.container.read(discoverControllerProvider.notifier);

    await controller.loadMore();
    await tester.pumpAndSettle();
    expect(
      harness.container.read(discoverControllerProvider).hasMore,
      isTrue,
    );

    await controller.loadMore();
    await tester.pumpAndSettle();
    expect(
      harness.container.read(discoverControllerProvider).hasMore,
      isFalse,
    );
  });

  testWidgets('discover reset clears all selections through the cache', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const DiscoverScreen());
    await _tapKey(tester, 'discover-filters-toggle');

    await _tapKey(tester, 'discover-genre-drama');
    await _tapKey(tester, 'discover-filter-category_dim_theme-sweet');
    DiscoverState state = harness.container.read(discoverControllerProvider);
    expect(state.selections, hasLength(2));
    expect(find.byKey(const ValueKey<String>('discover-reset')), findsOneWidget);

    await _tapKey(tester, 'discover-reset');
    state = harness.container.read(discoverControllerProvider);
    expect(state.selections, isEmpty);
    expect(state.hasActiveFilters, isFalse);
    expect(find.byKey(const ValueKey<String>('discover-reset')), findsNothing);
    expect(state.items.map((SeriesCardDto card) => card.id), contains('s3'));
    // The unfiltered entry cached by the first load is still fresh.
    expect(harness.bridge.callCount('discoverFiltered'), 3);
  });

  testWidgets('discover header scrolls away with the grid', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness(bridge: _TallGridBridge());
    await harness.pump(tester, const DiscoverScreen());
    expect(
      tester.getTopLeft(
        find.byKey(const ValueKey<String>('discover-genre-all')),
      ).dy,
      greaterThanOrEqualTo(0),
    );

    await tester.drag(
      find.byType(CustomScrollView),
      const Offset(0, -600),
    );
    await tester.pumpAndSettle();

    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    expect(scroll.offset, greaterThan(0));
    // No fixed band: the header is gone from the viewport (and its sliver child
    // is offstage/unmounted) once the grid scrolls up.
    expect(
      find.byKey(const ValueKey<String>('discover-genre-all')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey<String>('discover-summary')), findsNothing);

    // Scrolling back restores it.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 900));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('discover-genre-all')),
      findsOneWidget,
    );
  });

  testWidgets('discover D-pad walks the genre rail into the actions', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const DiscoverScreen());

    await _focusChip(tester, 'discover-genre-all');
    expect(_focusLabel(tester), 'discover-genre-0');

    final genreCount = harness.container
        .read(discoverControllerProvider)
        .genreGroup!
        .options
        .length;
    expect(genreCount, 4);
    for (var index = 1; index <= genreCount; index++) {
      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(_focusLabel(tester), 'discover-genre-$index');
    }
    // RIGHT from the last genre chip enters the action row.
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focusLabel(tester), 'discover-filters-toggle');
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focusLabel(tester), 'discover-refresh');
    // Nothing sits right of refresh.
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focusLabel(tester), 'discover-refresh');

    // LEFT retraces the same path back to the rail.
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(_focusLabel(tester), 'discover-filters-toggle');
    for (var index = genreCount; index > 0; index--) {
      await _press(tester, LogicalKeyboardKey.arrowLeft);
      expect(_focusLabel(tester), 'discover-genre-$index');
    }
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(_focusLabel(tester), 'discover-genre-0');
    // All is the leftmost chip.
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(_focusLabel(tester), 'discover-genre-0');
  });

  testWidgets('discover reset and refresh are reachable and active', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(tester, const DiscoverScreen());
    await _tapKey(tester, 'discover-genre-drama');
    expect(harness.bridge.callCount('discoverFiltered'), 2);

    await _focusChip(tester, 'discover-filters-toggle');
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focusLabel(tester), 'discover-reset');
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focusLabel(tester), 'discover-refresh');
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(_focusLabel(tester), 'discover-reset');

    // Activate resets through the cache instead of a fresh fetch.
    await _press(tester, LogicalKeyboardKey.select);
    DiscoverState state = harness.container.read(discoverControllerProvider);
    expect(state.selections, isEmpty);
    expect(find.byKey(const ValueKey<String>('discover-reset')), findsNothing);
    // The focused chip vanished, so focus falls back to the toggle.
    expect(_focusLabel(tester), 'discover-filters-toggle');

    final before = harness.bridge.callCount('discoverFiltered');
    await _focusChip(tester, 'discover-refresh');
    await _press(tester, LogicalKeyboardKey.select);
    expect(harness.bridge.callCount('discoverFiltered'), before + 1);
    expect(
      harness.bridge.callsTo('discoverFiltered').last.args['forceRefresh'],
      isTrue,
    );
  });

  testWidgets('discover ?tag= preselects the genre and shows it in summary', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness(bridge: _TagTaxonomyBridge());
    await harness.pump(tester, const DiscoverScreen(initialTag: '都市'));

    DiscoverState state = harness.container.read(discoverControllerProvider);
    expect(state.selectedOption('genre'), 'urban');
    expect(state.unmatchedTag, isNull);
    final summary = tester.widget<Text>(
      find.byKey(const ValueKey<String>('discover-summary')),
    );
    expect(summary.data, contains('都市'));
    // One unfiltered load, one filtered: the tag never refetches in a loop.
    expect(
      harness.bridge.callCount('discoverFiltered'),
      lessThanOrEqualTo(2),
    );
    expect(harness.navigations, isEmpty);
    expect(_focusLabel(tester), 'discover-genre-1');
  });

  testWidgets('discover unmatched tag falls back to search', (
    WidgetTester tester,
  ) async {
    final harness = TestHarness();
    await harness.pump(
      tester,
      const DiscoverScreen(initialTag: '不存在'),
      settle: false,
    );
    // The harness renders a stub for `/search`, so nothing there takes over the
    // auto-dispose controller the deep link seeds. Hold a listener to model the
    // real search screen subscribing to it.
    final search = harness.container.listen(
      searchControllerProvider,
      (SearchState? previous, SearchState next) {},
    );
    addTearDown(search.close);
    await tester.pumpAndSettle();

    expect(harness.lastPath, '/search');
    // The deep link seeds the one search entry point, so the query is in the
    // box, submitted, and the search actually ran.
    final SearchState state = harness.container.read(searchControllerProvider);
    expect(state.query, '不存在');
    expect(state.submittedQuery, '不存在');
    expect(
      harness.bridge.callsTo('search').map(
        (BridgeCall call) => call.args['query'],
      ),
      contains('不存在'),
    );
    expect(
      harness.container.read(discoverControllerProvider).unmatchedTag,
      '不存在',
    );
  });
}
